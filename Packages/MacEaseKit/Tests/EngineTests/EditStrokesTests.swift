import CoreGraphics
import CoreImage
import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct EditStrokesTests {
    private static let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
    private static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    @Test func penStrokePaintsItsPathAndNothingFarAway() throws {
        let stroke = EditStroke(
            ink: .pen, color: MarkColor(red: 1, green: 0, blue: 0), size: .large, opacity: 1,
            points: stride(from: 0.1, through: 0.9, by: 0.05).map { EditPoint(x: $0, y: 0.5) })
        let rendered = try render([.stroke(stroke)], background: Self.white, size: 400)
        let width = 400 * MarkSize.large.strokeFraction
        var onPath = 0
        for x in stride(from: 60, through: 340, by: 20) {
            let pixel = try ImageFixtures.pixel(rendered, x: x, y: 200)
            if pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60 { onPath += 1 }
        }
        #expect(onPath == 15)
        for y in 0..<400 where abs(Double(y) - 200) > 2 * width + 1 {
            for x in stride(from: 0, to: 400, by: 7) {
                let pixel = try ImageFixtures.pixel(rendered, x: x, y: y)
                #expect(pixel[1] > 250, "ink at \(x), \(y)")
            }
        }
    }

    @Test func blackPenStaysBlackRegardlessOfAppearance() throws {
        let stroke = EditStroke(
            ink: .pen, color: .black, size: .extraLarge, opacity: 1,
            points: [EditPoint(x: 0.2, y: 0.5), EditPoint(x: 0.8, y: 0.5)])
        let rendered = try render([.stroke(stroke)], background: Self.white, size: 200)
        let pixel = try ImageFixtures.pixel(rendered, x: 100, y: 100)
        #expect(pixel[0] < 20 && pixel[1] < 20 && pixel[2] < 20)
    }

    @Test func markerIsTranslucentOverDarkContent() throws {
        let source = try ImageFixtures.canvas(width: 200, height: 200) { context in
            context.setFillColor(Self.white)
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
            context.setFillColor(Self.black)
            context.fill(CGRect(x: 100, y: 0, width: 100, height: 200))
        }
        let stroke = EditStroke(
            ink: .marker, color: .yellow, size: .large, opacity: 0.5,
            points: [EditPoint(x: 0.1, y: 0.5), EditPoint(x: 0.9, y: 0.5)])
        var edit = ImageEdit()
        edit.overlays = [EditOverlay(mark: .stroke(stroke))]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        let overWhite = try ImageFixtures.pixel(rendered, x: 50, y: 100)
        let overBlack = try ImageFixtures.pixel(rendered, x: 150, y: 100)
        #expect(overWhite[2] < 200 && overWhite[0] > 200)
        #expect(overBlack[0] < 220 && overBlack[1] < overWhite[1] - 40)
    }

    @Test func strokeFollowsContentAcrossQuarterTurnAndCrop() throws {
        var geometry = EditGeometry()
        geometry.quarterTurns = 1
        geometry.crop = EditCrop(x: 0, y: 0, width: 1, height: 0.5)
        let source = try ImageFixtures.canvas(width: 200, height: 100) { context in
            context.setFillColor(Self.black)
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        let stroke = EditStroke(
            ink: .pen, color: .white, size: .extraLarge, opacity: 1,
            points: [EditPoint(x: 0.1, y: 0.3), EditPoint(x: 0.25, y: 0.6), EditPoint(x: 0.4, y: 0.4)])
        var edit = ImageEdit()
        edit.geometry = geometry
        edit.overlays = [EditOverlay(mark: .stroke(stroke))]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        var painted = 0
        for y in 0..<rendered.height {
            for x in 0..<rendered.width where try ImageFixtures.pixel(rendered, x: x, y: y)[0] > 64 {
                painted += 1
                let point = geometry.canvasPoint(
                    CGPoint(
                        x: (Double(x) + 0.5) / Double(rendered.width), y: (Double(y) + 0.5) / Double(rendered.height)),
                    canvas: CGSize(width: 200, height: 100))
                #expect(point.x < 0.5, "painted outside the stroke's half at \(x), \(y)")
            }
        }
        #expect(painted > 20)
    }

    @Test func pencilGrainIsTheSameOnEveryRedraw() throws {
        let overlay = EditOverlay(
            mark: .stroke(
                EditStroke(
                    ink: .pencil, color: .black, size: .extraLarge, opacity: 1,
                    points: stride(from: 0.1, through: 0.9, by: 0.01).map {
                        EditPoint(x: $0, y: 0.5 + 0.2 * sin($0 * 9))
                    })))
        let renders = try (0..<8).map { _ in try pixelData(render([overlay], background: Self.white, size: 300)) }
        #expect(Set(renders).count == 1)
    }

    @Test func inkPaintsItsDeclaredWidthAndOpacity() throws {
        let side = 1000
        for ink in EditStroke.Ink.allCases {
            for opacity in [1.0, 0.5] {
                let overlay = EditOverlay(
                    mark: .stroke(
                        EditStroke(
                            ink: ink, color: .black, size: .large, opacity: opacity,
                            points: [EditPoint(x: 0.1, y: 0.5), EditPoint(x: 0.9, y: 0.5)])))
                let rendered = try render([overlay], background: Self.white, size: side)
                var coverage = 0.0
                for y in (side / 2 - 40)...(side / 2 + 40) {
                    coverage += 1 - Double(try ImageFixtures.pixel(rendered, x: side / 2, y: y)[0]) / 255
                }
                let width = Double(side) * MarkSize.large.strokeFraction * (ink == .marker ? 3 : 1)
                #expect(
                    abs(coverage / opacity - width) <= width * 0.25,
                    "\(ink) at \(opacity) painted \(coverage / opacity) of \(width)")
                let centre = 1 - Double(try ImageFixtures.pixel(rendered, x: side / 2, y: side / 2)[0]) / 255
                #expect(abs(centre - opacity) <= 0.1, "\(ink) at \(opacity) has alpha \(centre)")
            }
        }
    }

    @Test func strokeLimitsAreEnforced() throws {
        func stroke(points: Int) -> EditOverlay {
            EditOverlay(
                mark: .stroke(
                    EditStroke(
                        ink: .pencil, color: .blue, size: .small, opacity: 1,
                        points: Array(repeating: EditPoint(x: 0.5, y: 0.5), count: points))))
        }
        var edit = ImageEdit()
        edit.overlays = [stroke(points: EditStroke.maximumPoints)]
        try edit.validate()
        for invalid in [0, EditStroke.maximumPoints + 1] {
            edit.overlays = [stroke(points: invalid)]
            #expect(throws: EngineError.self) { try edit.validate() }
        }
        let perStroke = EditOverlay.maximumTotalStrokePoints / 25
        edit.overlays = (0..<25).map { _ in stroke(points: perStroke) }
        try edit.validate()
        edit.overlays.append(stroke(points: 1))
        #expect(throws: EngineError.self) { try edit.validate() }
        edit.overlays = (0...EditOverlay.maximumCount).map { _ in stroke(points: 1) }
        #expect(throws: EngineError.self) { try edit.validate() }

        let base = EditStroke(ink: .pen, color: .red, size: .small, opacity: 1, points: [EditPoint(x: 0.5, y: 0.5)])
        var invalidStrokes = [base, base, base, base]
        invalidStrokes[0].opacity = 0.05
        invalidStrokes[1].opacity = .nan
        invalidStrokes[2].points = [EditPoint(x: 1.2, y: 0.5)]
        invalidStrokes[3].color = MarkColor(red: 2, green: 0, blue: 0)
        for invalid in invalidStrokes {
            edit.overlays = [EditOverlay(mark: .stroke(invalid))]
            #expect(throws: EngineError.self) { try edit.validate() }
        }
    }

    @Test func hdrPhotoWithStrokeForcesNewSDRFile() async throws {
        let folder = try TestVolume.makeFolder()
        let url = folder.appending(path: "hdr.heic")
        try ImageGainMapIntegrationTests.fixture(url, variant: .apple, heic: true)
        var edit = ImageEdit()
        edit.overlays = [
            EditOverlay(
                mark: .stroke(
                    EditStroke(
                        ink: .pen, color: .black, size: .extraLarge, opacity: 1,
                        points: stride(from: 0.4, through: 0.6, by: 0.004).enumerated().map {
                            EditPoint(x: $1, y: $0.isMultiple(of: 2) ? 0.35 : 0.65)
                        })))
        ]
        let outcome = try await ImageFixtures.run(.imageEdit, .edit(edit), inputs: [url], outputMode: .replace)
        let output = try ImageFixtures.output(of: outcome)
        #expect(output != url)
        let decoded = try await ImageDocument.load(output)
        #expect(!decoded.containsHDR)
        let center = try ImageFixtures.pixel(decoded.first, x: decoded.first.width / 2, y: decoded.first.height / 2)
        #expect(center[0] < 30 && center[1] < 30 && center[2] < 30)
    }

    private func render(_ marks: [EditMark], background: CGColor, size: Int) throws -> CGImage {
        try render(marks.map { EditOverlay(mark: $0) }, background: background, size: size)
    }

    private func pixelData(_ image: CGImage) throws -> Data {
        guard let data = image.dataProvider?.data else { throw EngineError.encodeFailed("no pixels") }
        return data as Data
    }

    private func render(_ overlays: [EditOverlay], background: CGColor, size: Int) throws -> CGImage {
        let source = try ImageFixtures.canvas(width: size, height: size) { context in
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        var edit = ImageEdit()
        edit.overlays = overlays
        return try ImagePixels.render(PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
    }
}
