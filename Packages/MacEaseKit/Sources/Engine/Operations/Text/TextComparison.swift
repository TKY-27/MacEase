import Foundation

enum TextComparison {
    private static let contextLines = 3
    private static let lineFeed = UInt8(ascii: "\n")

    private struct Change {
        let old: Range<Int>
        let new: Range<Int>
    }

    static func compare(_ first: URL, _ second: URL, context: ItemContext) throws -> ItemResult {
        let original = try ConversionInput.read(first)
        let revised = try ConversionInput.read(second)
        _ = try TextEncoding.decode(original, allowingAmbiguity: true)
        _ = try TextEncoding.decode(revised, allowingAmbiguity: true)
        guard original != revised else { return .skipped(.identicalFiles) }
        let before = try lines(original, context: context, progress: 0...0.1)
        let after = try lines(revised, context: context, progress: 0.1...0.2)

        let difference = after.difference(from: before) { previous, updated in
            // End Myers' search promptly after cancellation.
            Task.isCancelled || previous == updated
        }
        try Task.checkCancellation()
        context.progress(0.6)

        var removals = Set<Int>()
        for case .remove(let offset, _, _) in difference.removals { removals.insert(offset) }
        var insertions = Set<Int>()
        for case .insert(let offset, _, _) in difference.insertions { insertions.insert(offset) }
        var changes: [Change] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < before.count || newIndex < after.count {
            try Task.checkCancellation()
            let oldStart = oldIndex
            let newStart = newIndex
            while removals.contains(oldIndex) { oldIndex += 1 }
            while insertions.contains(newIndex) { newIndex += 1 }
            if oldStart == oldIndex, newStart == newIndex {
                oldIndex += 1
                newIndex += 1
            } else {
                changes.append(Change(old: oldStart..<oldIndex, new: newStart..<newIndex))
            }
        }

        let file = first.lastPathComponent
        var patch = Data("--- \(headerPath("a/\(file)"))\n+++ \(headerPath("b/\(file)"))\n".utf8)
        func append(_ line: Data, prefix: UInt8) throws {
            try Task.checkCancellation()
            patch.append(prefix)
            patch.append(line)
            if line.last != lineFeed {
                patch.append(contentsOf: "\n\\ No newline at end of file\n".utf8)
            }
        }
        var hunkStart = 0
        while hunkStart < changes.count {
            var hunkEnd = hunkStart
            while hunkEnd + 1 < changes.count,
                changes[hunkEnd + 1].old.lowerBound - changes[hunkEnd].old.upperBound <= 2 * contextLines
            {
                hunkEnd += 1
            }
            let start = changes[hunkStart]
            let end = changes[hunkEnd]
            let leading = min(contextLines, start.old.lowerBound)
            let trailing = min(contextLines, before.count - end.old.upperBound)
            let oldRange = (start.old.lowerBound - leading)..<(end.old.upperBound + trailing)
            let newRange = (start.new.lowerBound - leading)..<(end.new.upperBound + trailing)
            patch.append(contentsOf: "@@ -\(headerRange(oldRange)) +\(headerRange(newRange)) @@\n".utf8)
            oldIndex = oldRange.lowerBound
            for change in changes[hunkStart...hunkEnd] {
                for index in oldIndex..<change.old.lowerBound {
                    try append(before[index], prefix: UInt8(ascii: " "))
                }
                for index in change.old { try append(before[index], prefix: UInt8(ascii: "-")) }
                for index in change.new { try append(after[index], prefix: UInt8(ascii: "+")) }
                oldIndex = change.old.upperBound
            }
            for index in oldIndex..<oldRange.upperBound { try append(before[index], prefix: UInt8(ascii: " ")) }
            hunkStart = hunkEnd + 1
            context.progress(0.6 + 0.4 * Double(hunkStart) / Double(changes.count))
        }

        let name =
            "\(first.deletingPathExtension().lastPathComponent) vs \(second.deletingPathExtension().lastPathComponent).diff"
        let staged = try context.stagingURL(for: first, name: name)
        try patch.write(to: staged)
        return .derived(nextTo: first, outputs: [StagedFile(url: staged, name: name, check: .unifiedDiff)])
    }

    private static func lines(_ bytes: Data, context: ItemContext, progress: ClosedRange<Double>) throws -> [Data] {
        // Patch tools split on LF bytes.
        var lines: [Data] = []
        var start = bytes.startIndex
        for index in bytes.indices {
            if (index - bytes.startIndex).isMultiple(of: StreamingText.chunkBytes) {
                try Task.checkCancellation()
                let fraction = Double(index - bytes.startIndex) / Double(bytes.count)
                context.progress(progress.lowerBound + fraction * (progress.upperBound - progress.lowerBound))
            }
            if bytes[index] == lineFeed {
                lines.append(bytes[start...index])
                start = index + 1
            }
        }
        if start < bytes.endIndex { lines.append(bytes[start...]) }
        return lines
    }

    private static func headerRange(_ range: Range<Int>) -> String {
        let start = range.isEmpty ? range.lowerBound : range.lowerBound + 1
        return "\(start),\(range.count)"
    }

    private static func headerPath(_ path: String) -> String {
        let escapes: [Unicode.Scalar: String] = ["\t": "\\t", "\r": "\\r", "\n": "\\n", "\"": "\\\"", "\\": "\\\\"]
        guard path.unicodeScalars.contains(where: { escapes[$0] != nil }) else { return path + "\t" }
        let quoted = path.unicodeScalars.map { escapes[$0] ?? String($0) }.joined()
        return "\"\(quoted)\""
    }
}
