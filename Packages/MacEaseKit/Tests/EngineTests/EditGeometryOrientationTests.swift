import CoreGraphics
import Testing

@testable import Engine

/// Turns and flips act on the display.
@Suite struct EditGeometryOrientationTests {
    enum Operation: CaseIterable {
        case rotateLeft, rotateRight, flipHorizontal, flipVertical

        func apply(to geometry: inout EditGeometry) {
            switch self {
            case .rotateLeft: geometry.rotate(clockwise: false)
            case .rotateRight: geometry.rotate(clockwise: true)
            case .flipHorizontal: geometry.flip(horizontal: true)
            case .flipVertical: geometry.flip(horizontal: false)
            }
        }

        /// The same move on top-down cells.
        func apply(to grid: [[Int]]) -> [[Int]] {
            let rows = grid.count
            let columns = grid[0].count
            switch self {
            case .rotateRight:
                return (0..<columns).map { row in (0..<rows).map { column in grid[rows - 1 - column][row] } }
            case .rotateLeft:
                return (0..<columns).map { row in (0..<rows).map { column in grid[column][columns - 1 - row] } }
            case .flipHorizontal: return grid.map { Array($0.reversed()) }
            case .flipVertical: return grid.reversed()
            }
        }

        /// The same move on a top-down point.
        func apply(to point: CGPoint) -> CGPoint {
            switch self {
            case .rotateRight: CGPoint(x: 1 - point.y, y: point.x)
            case .rotateLeft: CGPoint(x: point.y, y: 1 - point.x)
            case .flipHorizontal: CGPoint(x: 1 - point.x, y: point.y)
            case .flipVertical: CGPoint(x: point.x, y: 1 - point.y)
            }
        }
    }

    static let columns = 6
    static let rows = 4
    static let cell = 8
    /// Cells 1..<5 across and 1..<3 down.
    static let crop = EditCrop(x: 1.0 / 6, y: 1.0 / 4, width: 4.0 / 6, height: 2.0 / 4)

    @Test func renderedPictureCropAndMarkupFollowEverySequence() throws {
        let seed: UInt64 = 20_261_207
        var random = SeededRandom(seed: seed)
        let source = try Self.cells()
        let cropped = (1..<3).map { row in (1..<5).map { row * Self.columns + $0 } }
        for index in 0..<160 {
            let sequence = (0..<Int.random(in: 0...8, using: &random)).map { _ in
                Operation.allCases.randomElement(using: &random) ?? .rotateLeft
            }
            let label = "seed \(seed) case \(index) \(sequence)"
            var edit = ImageEdit()
            edit.geometry.crop = Self.crop
            sequence.forEach { $0.apply(to: &edit.geometry) }
            let expected = sequence.reduce(cropped) { $1.apply(to: $0) }
            let rendered = try ImagePixels.render(
                PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
            #expect(rendered.width == expected[0].count * Self.cell, "\(label)")
            #expect(rendered.height == expected.count * Self.cell, "\(label)")
            guard rendered.width == expected[0].count * Self.cell, rendered.height == expected.count * Self.cell
            else { continue }
            for (row, line) in expected.enumerated() {
                for (column, id) in line.enumerated() {
                    let pixel = try ImageFixtures.pixel(
                        rendered, x: column * Self.cell + Self.cell / 2, y: row * Self.cell + Self.cell / 2)
                    #expect(Self.id(pixel) == id, "\(label) cell \(column),\(row)")
                }
            }
        }
    }

    @Test func markupStaysOnTheSamePictureContentWhenStraightened() {
        let seed: UInt64 = 41_207
        var random = SeededRandom(seed: seed)
        let canvas = CGSize(width: Self.columns * Self.cell, height: Self.rows * Self.cell)
        for index in 0..<200 {
            var geometry = EditGeometry()
            geometry.crop = Self.crop
            geometry.straighten = Double.random(in: -30...30, using: &random)
            let mark = EditPoint(x: Double.random(in: 0.3...0.7, using: &random), y: 0.5)
            let start = geometry.outputPoint(mark, canvas: canvas)
            let sequence = (0..<Int.random(in: 1...8, using: &random)).map { _ in
                Operation.allCases.randomElement(using: &random) ?? .rotateLeft
            }
            sequence.forEach { $0.apply(to: &geometry) }
            let expected = sequence.reduce(start) { $1.apply(to: $0) }
            let actual = geometry.outputPoint(mark, canvas: canvas)
            #expect(
                abs(actual.x - expected.x) < 1e-6 && abs(actual.y - expected.y) < 1e-6,
                "seed \(seed) case \(index) \(sequence) straighten \(geometry.straighten): \(actual) != \(expected)")
        }
    }

    /// Colour encodes column and row.
    static func cells() throws -> CGImage {
        try ImageFixtures.canvas(width: columns * cell, height: rows * cell) { context in
            for row in 0..<rows {
                for column in 0..<columns {
                    context.setFillColor(
                        CGColor(
                            srgbRed: Double(20 + column * 40) / 255, green: Double(20 + row * 60) / 255, blue: 0.8,
                            alpha: 1))
                    context.fill(CGRect(x: column * cell, y: (rows - 1 - row) * cell, width: cell, height: cell))
                }
            }
        }
    }

    static func id(_ pixel: [UInt8]) -> Int {
        let column = Int((Double(pixel[0]) - 20) / 40 + 0.5)
        let row = Int((Double(pixel[1]) - 20) / 60 + 0.5)
        return row * columns + column
    }
}
