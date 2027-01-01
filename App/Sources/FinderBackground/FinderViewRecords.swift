import Foundation

/// Finder scripting cannot report an existing background.
enum FinderFolderBackground: Equatable {
    case standard, macEase, other

    /// `issued` lists this folder's saved pictures.
    static func read(of folder: URL, issued: [URL]) throws -> Self {
        let store = folder.deletingLastPathComponent().appending(path: ".DS_Store")
        let contents: Data
        do {
            contents = try Data(contentsOf: store)
        } catch CocoaError.fileReadNoSuchFile {
            return .standard
        }
        return try FinderViewRecords(contents).background(ofFolderNamed: folder.lastPathComponent, issued: issued)
    }
}

/// Read-only parser for Finder's `.DS_Store` layout.
struct FinderViewRecords {
    enum Failure: Error { case malformed }

    private struct Record {
        let name: String
        let code: String
        let content: Data
    }

    private static let headerSize = 4
    private static let addressesPerPage = 256
    private static let maximumDepth = 32
    private let bytes: [UInt8]

    init(_ contents: Data) {
        bytes = [UInt8](contents)
    }

    func background(ofFolderNamed name: String, issued: [URL]) throws -> FinderFolderBackground {
        var result = FinderFolderBackground.standard
        for record in try records() where record.name.compare(name, options: .caseInsensitive) == .orderedSame {
            switch record.code {
            case "icvp":
                guard
                    let options = try PropertyListSerialization.propertyList(from: record.content, format: nil)
                        as? [String: Any], let type = options["backgroundType"] as? Int
                else { throw Failure.malformed }
                guard type != 0 else { continue }
                guard type == 2, let alias = options["backgroundImageAlias"] as? Data,
                    issued.contains(where: { alias.range(of: Self.aliasPath(of: $0)) != nil })
                else { return .other }
                result = .macEase
            case "BKGD" where !record.content.starts(with: Data("DefB".utf8)):
                return .other
            default: continue
            }
        }
        return result
    }

    // The alias stores a length-prefixed volume path.
    static func aliasPath(of picture: URL) -> Data {
        let path = Data(picture.path.dropFirst().utf8)
        let length = UInt16(truncatingIfNeeded: path.count)
        return Data([0, 0x12, UInt8(length >> 8), UInt8(length & 0xFF)]) + path
    }

    private func records() throws -> [Record] {
        guard try text(at: 4, count: 4) == "Bud1" else { throw Failure.malformed }
        var cursor = try integer(at: 8) + Self.headerSize
        let count = try integer(at: cursor)
        cursor += 8
        guard count <= bytes.count / 4 else { throw Failure.malformed }
        let addresses = try (0..<count).map { try integer(at: cursor + 4 * $0) }
        let pages = (count + Self.addressesPerPage - 1) / Self.addressesPerPage
        cursor += 4 * Self.addressesPerPage * pages
        let entries = try integer(at: cursor)
        cursor += 4
        for _ in 0..<entries {
            guard bytes.indices.contains(cursor) else { throw Failure.malformed }
            let length = Int(bytes[cursor])
            let name = try text(at: cursor + 1, count: length)
            let block = try integer(at: cursor + 1 + length)
            cursor += 5 + length
            guard name == "DSDB" else { continue }
            var visited: Set<Int> = []
            var found: [Record] = []
            let root = try integer(at: offset(of: block, in: addresses))
            try collect(root, addresses, depth: 0, visited: &visited, into: &found)
            return found
        }
        throw Failure.malformed
    }

    private func collect(
        _ block: Int, _ addresses: [Int], depth: Int, visited: inout Set<Int>, into found: inout [Record]
    ) throws {
        guard depth < Self.maximumDepth, visited.insert(block).inserted else { throw Failure.malformed }
        var cursor = try offset(of: block, in: addresses)
        let next = try integer(at: cursor)
        let count = try integer(at: cursor + 4)
        cursor += 8
        for _ in 0..<count {
            if next != 0 {
                try collect(
                    try integer(at: cursor), addresses, depth: depth + 1, visited: &visited, into: &found)
                cursor += 4
            }
            let nameSize = try integer(at: cursor) * 2
            guard let name = String(bytes: try slice(at: cursor + 4, count: nameSize), encoding: .utf16BigEndian)
            else { throw Failure.malformed }
            cursor += 4 + nameSize
            let code = try text(at: cursor, count: 4)
            let kind = try text(at: cursor + 4, count: 4)
            cursor += 8
            let size: Int
            switch kind {
            case "bool": size = 1
            case "long", "shor", "type": size = 4
            case "comp", "dutc": size = 8
            case "blob":
                size = try integer(at: cursor)
                cursor += 4
            case "ustr":
                size = try integer(at: cursor) * 2
                cursor += 4
            default: throw Failure.malformed
            }
            found.append(Record(name: name, code: code, content: Data(try slice(at: cursor, count: size))))
            cursor += size
        }
        if next != 0 {
            try collect(next, addresses, depth: depth + 1, visited: &visited, into: &found)
        }
    }

    // The low five bits hold the size.
    private func offset(of block: Int, in addresses: [Int]) throws -> Int {
        guard addresses.indices.contains(block) else { throw Failure.malformed }
        return (addresses[block] & ~0x1F) + Self.headerSize
    }

    private func slice(at offset: Int, count: Int) throws -> ArraySlice<UInt8> {
        guard offset >= 0, count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
            throw Failure.malformed
        }
        return bytes[offset..<offset + count]
    }

    private func integer(at offset: Int) throws -> Int {
        try slice(at: offset, count: 4).reduce(0) { $0 << 8 | Int($1) }
    }

    private func text(at offset: Int, count: Int) throws -> String {
        String(decoding: try slice(at: offset, count: count), as: UTF8.self)
    }
}
