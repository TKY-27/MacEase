import Foundation
import Testing

@testable import Engine

struct StructuredTextPropertyTests {
    @Test func objectConversionsRejectMissingOrDuplicateColumnNames() throws {
        let seed: UInt64 = 6006
        var random = SeededRandom(seed: seed)
        for index in 0..<24 {
            let label: Comment = "seed \(seed) case \(index)"
            let name = index == 0 ? "a" : "key\(random.next())"
            let position = Int.random(in: 0...1, using: &random)
            var headers = [name, name]
            if index.isMultiple(of: 2) { headers[position] = ["", " ", "　"][(index / 2) % 3] }
            let csv = Data((index == 0 ? "\n1" : headers.joined(separator: ",") + "\n1,2").utf8)
            let reason: InvalidInput =
                index.isMultiple(of: 2)
                ? .blankCSVHeader(column: index == 0 ? 1 : position + 1)
                : .malformed("CSV header repeats column name: \(name)")
            for conversion in [TextConversion.csvToJSON, .csvToXML] {
                #expect(throws: EngineError.invalidInput(reason), label) {
                    try TextConverter.convert(csv, conversion, settings: TextSettings(), title: "Columns")
                }
            }
            let key = index.isMultiple(of: 2) ? "@id" : "#text"
            let duplicate = "{\"\(name)\":{\"\(key)\":\"first\",\"\(key)\":\"second\"}}"
            #expect(
                throws: EngineError.invalidInput(.malformed("Duplicate JSON keys at $.\(name).\(key) are unsupported")),
                label
            ) {
                try TextConverter.convert(Data(duplicate.utf8), .jsonToXML, settings: TextSettings(), title: "Elements")
            }
        }
    }

    @Test func TOMLTreesPreserveNestedContainersAndRejectEscapedNUL() throws {
        let seed: UInt64 = 6001
        var random = SeededRandom(seed: seed)
        for index in 0..<48 {
            let label: Comment = "seed \(seed) case \(index)"
            let key = "a.\"日\(random.next())"
            var tree: NSDictionary = [key: ["1979-05-27", "\tline\n", ""], "empty": [], "table": [:]]
            for depth in 0..<Int.random(in: 0...3, using: &random) { tree = ["depth\(depth)": tree] }
            let input = try JSONSerialization.data(withJSONObject: tree)
            let toml = try TOMLConversion.toml(fromJSON: String(decoding: input, as: UTF8.self))
            let json = try TOMLConversion.json(fromTOML: toml).serialized(indent: nil)
            #expect(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary == tree, label)
            let escape = [#"\x00"#, #"\u0000"#, #"\U00000000"#][index % 3]
            let atom = "\"a\(escape)\(random.next())\""
            let invalid = "[table.inner]\n" + (index.isMultiple(of: 2) ? "\(atom) = 1" : "key = [\(atom)]")
            #expect(throws: EngineError.invalidInput(.malformed("TOML NUL characters are unsupported")), label) {
                try TOMLConversion.json(fromTOML: invalid)
            }
        }
    }

    @Test func delimitedRowsAndSectionNamesPreserveTheirValues() throws {
        let seed: UInt64 = 6002
        var random = SeededRandom(seed: seed)
        for index in 0..<48 {
            let label: Comment = "seed \(seed) case \(index)"
            let delimiter = [",", "\t", ";", "|"][index % 4]
            let encoding: String.Encoding = [.utf8, .utf16, .shiftJIS][index % 3]
            let cells = (0..<Int.random(in: 2...8, using: &random)).map { _ in
                ["文", "\n改行", "a\"b", delimiter, "", "a,b"][Int.random(in: 0..<6, using: &random)]
            }
            let keys = cells.indices.map { "col\($0)" }
            let fields = cells.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let record = keys.joined(separator: delimiter) + "\r\n" + fields.joined(separator: delimiter) + "\r\n"
            let bytes = try #require(record.data(using: encoding), label)
            let json = try TextConverter.convert(bytes, .csvToJSON, settings: TextSettings(), title: "Rows")
            let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]]
            #expect(rows == [Dictionary(uniqueKeysWithValues: zip(keys, cells))], label)
            let section = "section\(random.next())"
            let global = index.isMultiple(of: 2) ? section : "global"
            let ini = Data("\(global)=first\n[\(section)]\nkey=second\n".utf8)
            if global == section {
                #expect(
                    throws: EngineError.invalidInput(.malformed("Duplicate JSON keys at $.\(section) are unsupported")),
                    label
                ) {
                    try TextConverter.convert(ini, .iniToJSON, settings: TextSettings(), title: "Sections")
                }
            } else {
                let converted = try TextConverter.convert(ini, .iniToJSON, settings: TextSettings(), title: "Sections")
                let result = try JSONSerialization.jsonObject(with: Data(converted.utf8)) as? NSDictionary
                #expect(result == [global: "first", section: ["key": "second"]] as NSDictionary, label)
            }
        }
    }

    @Test func settingsAndSharedPropertyListValuesSurviveSerialization() throws {
        let seed: UInt64 = 6003
        var random = SeededRandom(seed: seed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for index in 0..<48 {
            let label: Comment = "seed \(seed) case \(index)"
            let fields = MetadataField.allCases.filter { _ in Bool.random(using: &random) }
            var settings = Settings()
            settings.image.strippedMetadata = Set(fields)
            let first = try encoder.encode(settings)
            settings.image.strippedMetadata = Set(fields.shuffled(using: &random))
            #expect(try encoder.encode(settings) == first, label)
            #expect(try JSONDecoder().decode(Settings.self, from: first) == settings, label)
            let object = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any], label)
            let image = try #require(object["image"] as? [String: Any], label)
            #expect(image["strippedMetadata"] as? [String] == fields.map(\.rawValue).sorted(), label)
            let shared: NSDictionary = [
                "leaf": String(random.next()), "bytes": Data([UInt8(truncatingIfNeeded: random.next())]),
            ]
            let graph = NSArray(array: Array(repeating: shared, count: Int.random(in: 2...12, using: &random)))
            let plist = try PropertyListSerialization.data(fromPropertyList: graph, format: .binary, options: 0)
            let json = try PropertyListConversion.json(from: plist, indent: "")
            let result = try PropertyListConversion.plist(from: json, format: .binary)
            #expect(
                try PropertyListSerialization.propertyList(from: result, options: [], format: nil) as? NSArray == graph,
                label)
        }
    }
}
