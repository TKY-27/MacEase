import CoreGraphics
import CoreImage
import Formats
import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct EditOverlaysTests {
    @Test func overlayModelRoundTripsAndOldImageEditsDecode() throws {
        let legacy = Data(
            #"{"geometry":{"quarterTurns":1,"straighten":0,"flipHorizontal":false,"flipVertical":false,"crop":{"x":0,"y":0,"width":1,"height":1}},"adjustments":{"style":"original","styleIntensity":1,"values":{}},"autoEnhance":false}"#
                .utf8)
        let decodedLegacy = try JSONDecoder().decode(ImageEdit.self, from: legacy)
        #expect(decodedLegacy.overlays.isEmpty)
        #expect(!decodedLegacy.changesColor)
        #expect(decodedLegacy.geometry.quarterTurns == 1)

        var edit = ImageEdit()
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.1, y: 0.2, width: 0.3, height: 0.4), style: .mosaic)),
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.5, y: 0.5, width: 0.2, height: 0.2), style: .blur)),
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.7, y: 0.1, width: 0.2, height: 0.2), style: .solid)),
            EditOverlay(
                mark: .shape(
                    .rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.4, height: 0.3), color: .red, size: .medium)),
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.1, y: 0.2), to: EditPoint(x: 0.8, y: 0.7), arrowhead: true, color: .blue,
                    size: .large)),
            EditOverlay(mark: .text("Hello", at: EditPoint(x: 0.5, y: 0.5), color: .yellow, size: .small)),
            EditOverlay(
                mark: .shape(
                    .ellipse, rect: EditCrop(x: 0.2, y: 0.2, width: 0.3, height: 0.3), color: .green, size: .large)),
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.1, y: 0.9), to: EditPoint(x: 0.9, y: 0.9), arrowhead: false,
                    color: MarkColor(red: 0.1, green: 0.2, blue: 0.3), size: .extraSmall)),
        ]
        #expect(edit.changesColor)
        #expect(!edit.isIdentity)
        let encoded = try JSONEncoder().encode(edit)
        let restored = try JSONDecoder().decode(ImageEdit.self, from: encoded)
        #expect(restored == edit)

        let timed = TimedOverlay(overlay: edit.overlays[0], sourceIndex: 1, start: 0.5, end: 2.5)
        let restoredTimed = try JSONDecoder().decode(TimedOverlay.self, from: JSONEncoder().encode(timed))
        #expect(restoredTimed == timed)
        #expect(restoredTimed.id == edit.overlays[0].id)
    }

    @Test func overlayValidationEnforcesBoundsCountsAndTextRules() throws {
        var valid = ImageEdit()
        valid.overlays = (0..<EditOverlay.maximumCount).map { _ in
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.1, y: 0.1, width: 0.2, height: 0.2), style: .solid))
        }
        try valid.validate()

        var tooMany = valid
        tooMany.overlays.append(
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.1, y: 0.1, width: 0.2, height: 0.2), style: .solid)))
        #expect(throws: EngineError.self) { try tooMany.validate() }

        let duplicateID = UUID()
        var duplicate = ImageEdit()
        duplicate.overlays = [
            EditOverlay(id: duplicateID, mark: .shape(.rectangle, rect: EditCrop(), color: .red, size: .small)),
            EditOverlay(id: duplicateID, mark: .shape(.rectangle, rect: EditCrop(), color: .blue, size: .small)),
        ]
        #expect(throws: EngineError.self) { try duplicate.validate() }

        let invalidMarks: [EditMark] = [
            .redaction(rect: EditCrop(x: 0.9, y: 0, width: 0.2, height: 0.2), style: .mosaic),
            .shape(.rectangle, rect: EditCrop(x: -0.1, y: 0, width: 0.2, height: 0.2), color: .red, size: .small),
            .line(
                from: EditPoint(x: 0.5, y: 0.5), to: EditPoint(x: 0.505, y: 0.505), arrowhead: true, color: .red,
                size: .small),
            .line(
                from: EditPoint(x: 0.5, y: 0.5), to: EditPoint(x: 0.51, y: 0.5), arrowhead: true, color: .red,
                size: .small),
            .line(
                from: EditPoint(x: -0.1, y: 0.5), to: EditPoint(x: 0.5, y: 0.5), arrowhead: true, color: .red,
                size: .small),
            .line(
                from: EditPoint(x: 0.1, y: .nan), to: EditPoint(x: 0.5, y: 0.5), arrowhead: true, color: .red,
                size: .small),
            .text("", at: EditPoint(x: 0.5, y: 0.5), color: .white, size: .medium),
            .text("   \t  ", at: EditPoint(x: 0.5, y: 0.5), color: .white, size: .medium),
            .text("line1\nline2", at: EditPoint(x: 0.5, y: 0.5), color: .white, size: .medium),
            .text(String(repeating: "a", count: 201), at: EditPoint(x: 0.5, y: 0.5), color: .white, size: .medium),
            .text("ok", at: EditPoint(x: 1.1, y: 0.5), color: .white, size: .medium),
        ]
        for mark in invalidMarks {
            var edit = ImageEdit()
            edit.overlays = [EditOverlay(mark: mark)]
            #expect(throws: EngineError.self) { try edit.validate() }
        }

        var boundaryText = ImageEdit()
        boundaryText.overlays = [
            EditOverlay(
                mark: .text(
                    " " + String(repeating: "x", count: 200) + " ",
                    at: EditPoint(x: 0, y: 1), color: .black, size: .large)),
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.5, y: 0.5), to: EditPoint(x: 0.511, y: 0.5), arrowhead: true, color: .green,
                    size: .small)),
        ]
        try boundaryText.validate()
    }

    @Test func geometryPointMappingRoundTripsAcrossAllTransforms() throws {
        let canvas = CGSize(width: 240, height: 160)
        let samples = [
            EditPoint(x: 0.0, y: 0.0),
            EditPoint(x: 1.0, y: 0.0),
            EditPoint(x: 0.0, y: 1.0),
            EditPoint(x: 0.25, y: 0.6),
            EditPoint(x: 0.72, y: 0.31),
        ]
        let crops = [EditCrop(), EditCrop(x: 0.15, y: 0.2, width: 0.55, height: 0.6)]
        let angles = [-32.0, 0.0, 17.5, 45.0]
        for turns in 0...3 {
            for flipHorizontal in [false, true] {
                for flipVertical in [false, true] {
                    for straighten in angles {
                        for crop in crops {
                            for includingCrop in [false, true] {
                                var geometry = EditGeometry()
                                geometry.quarterTurns = turns
                                geometry.flipHorizontal = flipHorizontal
                                geometry.flipVertical = flipVertical
                                geometry.straighten = straighten
                                geometry.crop = crop
                                for point in samples {
                                    let mapped = geometry.outputPoint(
                                        point, canvas: canvas, includingCrop: includingCrop)
                                    let roundTrip = geometry.canvasPoint(
                                        mapped, canvas: canvas, includingCrop: includingCrop)
                                    #expect(abs(roundTrip.x - point.x) < 1e-9)
                                    #expect(abs(roundTrip.y - point.y) < 1e-9)
                                }
                            }
                        }
                    }
                }
            }
        }

        let source = try ImageFixtures.canvas(width: 120, height: 80) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
            context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            context.fill(CGRect(x: 24, y: 54, width: 12, height: 12))
        }
        var geometry = EditGeometry()
        geometry.quarterTurns = 1
        geometry.flipHorizontal = true
        geometry.crop = EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let rendered = try ImagePixels.render(geometry.applying(to: CIImage(cgImage: source)), like: source)
        let mapped = geometry.outputPoint(EditPoint(x: 0.25, y: 0.25), canvas: CGSize(width: 120, height: 80))
        let px = Int((mapped.x * Double(rendered.width)).rounded())
        let py = Int((mapped.y * Double(rendered.height)).rounded())
        let pixel = try ImageFixtures.pixel(rendered, x: px, y: py)
        #expect(pixel[1] > 230 && pixel[0] < 20 && pixel[2] < 20)
    }

    @Test(arguments: RedactionStyle.allCases)
    func redactionsModifyInsideRegionAndPreserveOutsidePixels(style: RedactionStyle) throws {
        let source = try checkerboard(width: 160, height: 120, tile: 4)
        let rect = EditCrop(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var edit = ImageEdit()
        edit.overlays = [EditOverlay(mark: .redaction(rect: rect, style: style))]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)

        var insideDiffCount = 0
        for y in stride(from: 34, to: 86, by: 2) {
            for x in stride(from: 44, to: 116, by: 2) {
                let before = try ImageFixtures.pixel(source, x: x, y: y)
                let after = try ImageFixtures.pixel(rendered, x: x, y: y)
                if style == .solid {
                    #expect(after[0] == 0 && after[1] == 0 && after[2] == 0 && after[3] == 255)
                }
                if zip(before, after).contains(where: { abs(Int($0) - Int($1)) > 20 }) {
                    insideDiffCount += 1
                }
            }
        }
        #expect(insideDiffCount > 50)

        for point in [(4, 4), (155, 4), (4, 115), (155, 115), (20, 60), (140, 60)] {
            let before = try ImageFixtures.pixel(source, x: point.0, y: point.1)
            let after = try ImageFixtures.pixel(rendered, x: point.0, y: point.1)
            #expect(before == after)
        }
    }

    @Test func mosaicAveragesThinDarkTextIntoVisibleGrayBlocks() throws {
        let source = try ImageFixtures.canvas(width: 320, height: 160) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            for x in stride(from: 3, to: 320, by: 4) { context.fill(CGRect(x: x, y: 0, width: 1, height: 160)) }
        }
        let overlays = [EditOverlay(mark: .redaction(rect: EditCrop(), style: .mosaic))]
        let rendered = try ImagePixels.render(overlays.redacting(CIImage(cgImage: source)), like: source)
        let block = 5
        for y in stride(from: 2, to: 158, by: block) {
            for x in stride(from: 2, to: 318, by: block) {
                let pixel = try ImageFixtures.pixel(rendered, x: x, y: y)
                #expect((120...240).contains(pixel[0]), "block at \(x),\(y) is \(pixel[0])")
                #expect(pixel[0] == pixel[1] && pixel[1] == pixel[2])
            }
        }
        let first = try ImageFixtures.pixel(rendered, x: 0, y: 0)
        let sameBlock = try ImageFixtures.pixel(rendered, x: 3, y: 3)
        #expect(first == sameBlock, "a block stays one flat colour")
    }

    @Test(arguments: [1.0, 0.5, 0.25])
    func narrowMosaicAveragesSelectedPixelsAtEveryPreviewScale(scale: Double) throws {
        let size = CGSize(width: 640, height: 480)
        let source = try ImageFixtures.canvas(width: Int(size.width), height: Int(size.height)) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 162, y: 0, width: 4, height: size.height))
        }
        let minimumEditorSide = 0.01
        let rect = EditCrop(x: 0.25, y: 0.25, width: minimumEditorSide, height: 0.5)
        let overlays = [EditOverlay(mark: .redaction(rect: rect, style: .mosaic))]
        let preview = CIImage(cgImage: source).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let reference = try ImageFixtures.canvas(width: Int(size.width * scale), height: Int(size.height * scale)) {
            _ in
        }
        let before = try ImagePixels.render(preview, like: reference)
        let rendered = try ImagePixels.render(overlays.redacting(preview, fullCanvasSize: size), like: reference)
        let center = try ImageFixtures.pixel(rendered, x: Int(164 * scale), y: Int(240 * scale))
        #expect((140...210).contains(center[0]), "scale \(scale): selected half-black region averaged to \(center)")
        let outsideLeft = Int(floor(rect.x * size.width * scale)) - 1
        let outsideRight = Int(ceil((rect.x + rect.width) * size.width * scale))
        for column in [outsideLeft, outsideRight] {
            #expect(
                try ImageFixtures.pixel(rendered, x: column, y: Int(240 * scale))
                    == ImageFixtures.pixel(before, x: column, y: Int(240 * scale)))
        }
        #expect(
            try ImageFixtures.pixel(rendered, x: Int(164 * scale), y: Int(20 * scale))
                == ImageFixtures.pixel(before, x: Int(164 * scale), y: Int(20 * scale)))
    }

    @Test func redactionFollowsSensitiveContentAcrossRotationAndCrop() throws {
        let source = try ImageFixtures.canvas(width: 120, height: 80) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
        }
        var edit = ImageEdit()
        edit.geometry.quarterTurns = 1
        edit.geometry.crop = EditCrop(x: 0, y: 0, width: 1, height: 0.5)
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0, y: 0, width: 0.5, height: 1), style: .solid))
        ]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        let center = try ImageFixtures.pixel(rendered, x: rendered.width / 2, y: rendered.height / 2)
        #expect(center[0] == 0 && center[1] == 0 && center[2] == 0)
    }

    @Test func annotationsIgnoreStylesAndStayUntintedAfterMonochrome() throws {
        let source = try ImageFixtures.canvas(width: 240, height: 160) { context in
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        }
        var edit = ImageEdit()
        edit.adjustments.style = .monochrome
        edit.overlays = [
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.2, y: 0.5), to: EditPoint(x: 0.8, y: 0.5), arrowhead: true, color: .red,
                    size: .large)),
            EditOverlay(
                mark: .shape(
                    .rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.2), color: .blue, size: .large)),
            EditOverlay(mark: .text("TEST", at: EditPoint(x: 0.5, y: 0.8), color: .yellow, size: .large)),
        ]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)

        let arrowPixel = try ImageFixtures.pixel(rendered, x: 120, y: 80)
        #expect(arrowPixel[0] > 200 && arrowPixel[1] < 80 && arrowPixel[2] < 80)

        let boxPixel = try ImageFixtures.pixel(rendered, x: 120, y: 16)
        #expect(boxPixel[2] > 200 && boxPixel[0] < 80)

        var yellowPixels = 0
        for y in 115...145 {
            for x in 80...160 {
                let pixel = try ImageFixtures.pixel(rendered, x: x, y: y)
                if pixel[0] > 200 && pixel[1] > 160 && pixel[2] < 80 { yellowPixels += 1 }
            }
        }
        #expect(yellowPixels > 20)
    }

    @Test func photoPreviewAndExportMatchWithOverlaysAfterDownscaling() async throws {
        let folder = try TestVolume.makeFolder()
        let url = try ImageFixtures.write(
            [try checkerboard(width: 480, height: 320, tile: 8)], as: .png, to: folder.appending(path: "source.png"))
        let source = try await PhotoEditorSource.open(url)
        var edit = ImageEdit()
        edit.geometry.crop = EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        edit.adjustments.style = .monochrome
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.2, y: 0.2, width: 0.25, height: 0.25), style: .solid)),
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.55, y: 0.2, width: 0.25, height: 0.25), style: .mosaic)),
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.2, y: 0.7), to: EditPoint(x: 0.8, y: 0.7), arrowhead: true, color: .red,
                    size: .medium)),
            EditOverlay(
                mark: .shape(
                    .rectangle, rect: EditCrop(x: 0.15, y: 0.55, width: 0.7, height: 0.3), color: .green, size: .medium)
            ),
            EditOverlay(
                mark: .stroke(
                    EditStroke(
                        ink: .pencil, color: .blue, size: .large, opacity: 0.8,
                        points: stride(from: 0.2, through: 0.8, by: 0.02).map {
                            EditPoint(x: $0, y: 0.4 + 0.1 * sin($0 * 12))
                        }))),
        ]
        let preview = try await source.render(edit, maximumDimension: 240)
        let outcome = try await ImageFixtures.run(.imageEdit, .edit(edit), inputs: [url], outputMode: .newFile)
        let output = try ImageFixtures.output(of: outcome)
        let exported = try ImageFixtures.image(output)
        let scaledExport = try ImagePixels.scaled(exported, width: preview.width, height: preview.height)

        var totalError = 0
        var samples = 0
        for y in stride(from: 2, to: preview.height - 2, by: 4) {
            for x in stride(from: 2, to: preview.width - 2, by: 4) {
                let left = try ImageFixtures.pixel(preview, x: x, y: y)
                let right = try ImageFixtures.pixel(scaledExport, x: x, y: y)
                for channel in 0..<3 { totalError += abs(Int(left[channel]) - Int(right[channel])) }
                samples += 3
            }
        }
        #expect(Double(totalError) / Double(samples) < 8)

        // The mean hides a missing mark.
        let pencil = stride(from: 0.2, through: 0.8, by: 0.02).map { EditPoint(x: $0, y: 0.4 + 0.1 * sin($0 * 12)) }
        let arrow = stride(from: 0.25, through: 0.7, by: 0.05).map { EditPoint(x: $0, y: 0.7) }
        let box = stride(from: 0.2, through: 0.8, by: 0.05).map { EditPoint(x: $0, y: 0.85) }
        let marks: [(String, [EditPoint], ([UInt8]) -> Bool)] = [
            ("pencil", pencil, { Int($0[2]) - Int($0[0]) > 40 }),
            ("arrow", arrow, { Int($0[0]) - Int($0[1]) > 60 }),
            ("box", box, { Int($0[1]) - Int($0[0]) > 60 }),
        ]
        for (name, points, isInk) in marks {
            var inkedPreview = 0
            var inkedExport = 0
            var regionError = 0
            var regionSamples = 0
            for point in points {
                let x = Int((point.x - 0.1) / 0.8 * Double(preview.width))
                let y = Int((point.y - 0.1) / 0.8 * Double(preview.height))
                var previewHit = false
                var exportHit = false
                for dy in -2...2 {
                    for dx in -2...2 {
                        let left = try ImageFixtures.pixel(preview, x: x + dx, y: y + dy)
                        let right = try ImageFixtures.pixel(scaledExport, x: x + dx, y: y + dy)
                        previewHit = previewHit || isInk(left)
                        exportHit = exportHit || isInk(right)
                        for channel in 0..<3 { regionError += abs(Int(left[channel]) - Int(right[channel])) }
                        regionSamples += 3
                    }
                }
                if previewHit { inkedPreview += 1 }
                if exportHit { inkedExport += 1 }
            }
            #expect(inkedPreview >= points.count * 9 / 10, "\(name) missing from the preview")
            #expect(inkedExport >= points.count * 9 / 10, "\(name) missing from the export")
            #expect(Double(regionError) / Double(regionSamples) < 24, "\(name) differs around its path")
        }
    }

    @Test func hdrPhotoWithOverlayForcesNewSDRFile() async throws {
        let folder = try TestVolume.makeFolder()
        let url = folder.appending(path: "hdr.heic")
        try ImageGainMapIntegrationTests.fixture(url, variant: .apple, heic: true)
        let original = try Data(contentsOf: url)
        var edit = ImageEdit()
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.2, y: 0.2, width: 0.4, height: 0.4), style: .solid))
        ]
        let outcome = try await ImageFixtures.run(.imageEdit, .edit(edit), inputs: [url], outputMode: .replace)
        let output = try ImageFixtures.output(of: outcome)
        #expect(output != url)
        #expect(try Data(contentsOf: url) == original)
        let decoded = try await ImageDocument.load(output)
        #expect(!decoded.containsHDR)
        let center = try ImageFixtures.pixel(decoded.first, x: decoded.first.width / 2, y: decoded.first.height / 2)
        #expect(center[0] < 10 && center[1] < 10 && center[2] < 10)
    }

    @Test func generatedRedactionsMatchAPaintedSourceAfterGeometry() throws {
        let seed: UInt64 = 10001
        var random = SeededRandom(seed: seed)
        for index in 0..<24 {
            let label: Comment = "seed \(seed) case \(index)"
            let width = index == 1 ? 8 : Int.random(in: 8...38, using: &random)
            let height = index == 1 ? 8 : Int.random(in: 8...38, using: &random)
            let x = Int.random(in: 0..<width - 1, using: &random)
            let y = Int.random(in: 0..<height - 1, using: &random)
            let right = Int.random(in: x + 1..<width, using: &random)
            let bottom = Int.random(in: y + 1..<height, using: &random)
            let rect = EditCrop(
                x: (Double(x) + 0.75) / Double(width), y: (Double(y) + 0.75) / Double(height),
                width: (Double(right - x) - 0.5) / Double(width), height: (Double(bottom - y) - 0.5) / Double(height))
            let rgba = (0..<width * height).flatMap { _ in
                [UInt8.random(in: 80...250, using: &random), 70, 130, 255]
            }
            let pixels = PixelBuffer(width: width, height: height, rgba: rgba)
            var painted = pixels
            for row in y...bottom {
                for column in x...right {
                    let offset = (row * width + column) * 4
                    painted.rgba.replaceSubrange(offset..<offset + 3, with: [0, 0, 0])
                }
            }
            let original = try pixels.makeCGImage()
            let masked = try painted.makeCGImage()
            var edit = ImageEdit()
            edit.geometry.quarterTurns = index % 4
            edit.geometry.flipHorizontal = Bool.random(using: &random)
            edit.geometry.flipVertical = Bool.random(using: &random)
            edit.geometry.straighten = index.isMultiple(of: 2) ? 0 : Double.random(in: -18...18, using: &random)
            edit.geometry.crop = EditCrop(x: 0.1, y: 0.05, width: 0.85, height: 0.9)
            let expected = try ImagePixels.render(
                PhotoEditing.image(masked, edit: edit, automaticFilters: []), like: masked)
            edit.overlays = [EditOverlay(mark: .redaction(rect: rect, style: .solid))]
            let actual = try ImagePixels.render(
                PhotoEditing.image(original, edit: edit, automaticFilters: []), like: original)
            let reference = try PixelBuffer(cgImage: expected)
            let result = try PixelBuffer(cgImage: actual)
            let difference = result.rgba.indices.first { result.rgba[$0] != reference.rgba[$0] }
            #expect(
                difference == nil,
                "seed \(seed) case \(index) \(width)x\(height), mask \(x)...\(right), \(y)...\(bottom), angle \(edit.geometry.straighten)"
            )
            let alternate = try ImagePixels.render(
                PhotoEditing.image(masked, edit: edit, automaticFilters: []), like: masked)
            let concealed = try PixelBuffer(cgImage: alternate)
            let leaked = result.rgba.indices.first { result.rgba[$0] != concealed.rgba[$0] }
            #expect(leaked == nil, label)
        }
    }

    @Test func generatedMosaicBlocksAverageOnlySelectedPixels() throws {
        let seed: UInt64 = 10002
        var random = SeededRandom(seed: seed)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        for index in 0..<24 {
            let side = index == 0 ? 128 : 32 * Int.random(in: 2...5, using: &random)
            let block = side / 32
            let width = index.isMultiple(of: 2) ? block : block - 1
            let x = index == 0 ? 0 : Int.random(in: 0..<side - width, using: &random)
            let y = index == 0 ? 0 : Int.random(in: 0..<side - block, using: &random)
            var rgba = Array(repeating: UInt8(255), count: side * side * 4)
            var sum = 0
            for row in y..<y + block {
                for column in x..<x + width {
                    let level =
                        index == 0
                        ? (row == y && column == x ? UInt8(255) : 0) : UInt8.random(in: 0...255, using: &random)
                    let offset = (row * side + column) * 4
                    rgba.replaceSubrange(offset..<offset + 3, with: [level, level, level])
                    sum += Int(level)
                }
            }
            let canvas = CIImage(
                bitmapData: Data(rgba), bytesPerRow: side * 4, size: CGSize(width: side, height: side),
                format: .RGBA8, colorSpace: nil)
            let size = Double(side)
            let rect = EditCrop(
                x: (Double(x) + 0.125) / size, y: (Double(y) + 0.125) / size,
                width: (Double(width) - 0.25) / size, height: (Double(block) - 0.25) / size)
            let overlay = EditOverlay(mark: .redaction(rect: rect, style: .mosaic))
            let output = try [overlay].redacting(canvas)
            var actual = rgba
            context.render(
                output, toBitmap: &actual, rowBytes: side * 4, bounds: canvas.extent, format: .RGBA8, colorSpace: nil)
            let mean = Int((Double(sum) / Double(width * block)).rounded())
            let matches = (0..<side * side).allSatisfy { pixel in
                let selected = (x..<x + width).contains(pixel % side) && (y..<y + block).contains(pixel / side)
                return selected ? abs(Int(actual[pixel * 4]) - mean) <= 1 : actual[pixel * 4] == rgba[pixel * 4]
            }
            #expect(
                matches,
                "seed \(seed) case \(index), \(width)x\(block), expected \(mean), first pixel \(actual[(y * side + x) * 4])"
            )
        }
    }

    @Test func generatedMosaicGridsAverageEveryPartialBlock() throws {
        let seed: UInt64 = 10003
        var random = SeededRandom(seed: seed)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        for index in 0..<16 {
            let width = Int.random(in: 64...160, using: &random)
            let height = Int.random(in: 64...160, using: &random)
            let rgba = (0..<width * height).flatMap { _ in
                let level = UInt8.random(in: 0...255, using: &random)
                return [level, level, level, 255]
            }
            let left = Int.random(in: 0..<width - 1, using: &random)
            let right = Int.random(in: left + 1...width, using: &random)
            let top = Int.random(in: 0..<height - 1, using: &random)
            let bottom = Int.random(in: top + 1...height, using: &random)
            let rect = EditCrop(
                x: (Double(left) + 0.25) / Double(width), y: (Double(top) + 0.25) / Double(height),
                width: (Double(right - left) - 0.5) / Double(width),
                height: (Double(bottom - top) - 0.5) / Double(height))
            let block = Double(min(width, height)) / 32
            var blocks: [[Int]: [Int]] = [:]
            for row in top..<bottom {
                for column in left..<right {
                    let key = [
                        Int(floor((Double(column) + 0.5 - Double(left)) / block)),
                        Int(floor((Double(height - 1 - row) + 0.5 - Double(height - bottom)) / block)),
                    ]
                    blocks[key, default: []].append(row * width + column)
                }
            }
            let canvas = CIImage(
                bitmapData: Data(rgba), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
                format: .RGBA8, colorSpace: nil)
            let output = try [EditOverlay(mark: .redaction(rect: rect, style: .mosaic))].redacting(canvas)
            var actual = rgba
            context.render(
                output, toBitmap: &actual, rowBytes: width * 4, bounds: canvas.extent, format: .RGBA8, colorSpace: nil)
            var expected = rgba
            for pixels in blocks.values {
                let mean = Double(pixels.reduce(0) { $0 + Int(rgba[$1 * 4]) }) / Double(pixels.count)
                for pixel in pixels { expected[pixel * 4] = UInt8(mean.rounded()) }
            }
            let mismatch = (0..<width * height).first { abs(Int(actual[$0 * 4]) - Int(expected[$0 * 4])) > 1 }
            #expect(
                mismatch == nil,
                "seed \(seed) case \(index) \(width)x\(height), columns \(left)..<\(right), rows \(top)..<\(bottom), pixel \(mismatch ?? -1)"
            )
        }
    }

    @Test func generatedRedactionsLeaveOnlyTheirProcessedPixelsToGeometry() throws {
        let seed: UInt64 = 10004
        var random = SeededRandom(seed: seed)
        for index in 0..<18 {
            let style = RedactionStyle.allCases[index % RedactionStyle.allCases.count]
            let label: Comment = "seed \(seed) case \(index) \(style)"
            let width = Int.random(in: 64...128, using: &random)
            let height = Int.random(in: 64...128, using: &random)
            let rgba = (0..<width * height).flatMap { _ in
                [
                    UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random),
                    UInt8.random(in: 0...255, using: &random), 255,
                ]
            }
            let source = try PixelBuffer(width: width, height: height, rgba: rgba).makeCGImage()
            let x = Double.random(in: 0..<0.8, using: &random)
            let y = Double.random(in: 0..<0.8, using: &random)
            let rect = EditCrop(
                x: x, y: y, width: Double.random(in: 0.05...(1 - x), using: &random),
                height: Double.random(in: 0.05...(1 - y), using: &random))
            let overlays = [EditOverlay(mark: .redaction(rect: rect, style: style))]
            // Straight-alpha sources take unpremultiplied paint.
            let painted = try PixelBuffer(
                cgImage: ImagePixels.render(
                    overlays.redacting(CIImage(cgImage: source)).unpremultiplyingAlpha(), like: source))
            // Uncovered pixels keep their bytes.
            var copied = rgba
            let columns = Int(floor(rect.x * Double(width)))..<Int(ceil((rect.x + rect.width) * Double(width)))
            let rows =
                height - Int(ceil((1 - rect.y) * Double(height)))..<height
                - Int(floor((1 - rect.y - rect.height) * Double(height)))
            for row in rows.clamped(to: 0..<height) {
                for column in columns.clamped(to: 0..<width) {
                    let offset = (row * width + column) * 4
                    copied.replaceSubrange(offset..<offset + 4, with: painted.rgba[offset..<offset + 4])
                }
            }
            let processed = try PixelBuffer(width: width, height: height, rgba: copied).makeCGImage()
            var edit = ImageEdit()
            edit.geometry.quarterTurns = index % 4
            edit.geometry.flipHorizontal = Bool.random(using: &random)
            edit.geometry.flipVertical = Bool.random(using: &random)
            edit.geometry.straighten =
                Double.random(in: 1...18, using: &random) * (Bool.random(using: &random) ? 1 : -1)
            edit.geometry.crop = EditCrop(x: 0.1, y: 0.05, width: 0.85, height: 0.9)
            let expected = try PixelBuffer(
                cgImage: ImagePixels.render(
                    PhotoEditing.image(processed, edit: edit, automaticFilters: []), like: processed))
            edit.overlays = overlays
            let actual = try PixelBuffer(
                cgImage: ImagePixels.render(PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source))
            #expect(actual.rgba == expected.rgba, label)
        }
    }

    @Test func fractionalRedactionsCoverEveryEdgeAndReplaceTranslucentPixels() throws {
        let source = try ImageFixtures.canvas(width: 100, height: 100) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        let cases: [(EditCrop, [(Int, Int)])] = [
            (EditCrop(x: 0.106, y: 0.106, width: 0.2, height: 0.2), [(10, 20), (30, 20), (20, 10), (20, 30)]),
            (EditCrop(x: 0.996, y: 0, width: 0.004, height: 1), [(99, 0), (99, 50), (99, 99)]),
            (EditCrop(x: 0, y: 0, width: 0.004, height: 1), [(0, 0), (0, 50), (0, 99)]),
            (EditCrop(x: 0, y: 0.996, width: 1, height: 0.004), [(0, 99), (50, 99), (99, 99)]),
            (EditCrop(x: 0, y: 0, width: 1, height: 0.004), [(0, 0), (50, 0), (99, 0)]),
        ]
        for (rect, probes) in cases {
            let overlays = [EditOverlay(mark: .redaction(rect: rect, style: .solid))]
            let rendered = try ImagePixels.render(overlays.redacting(CIImage(cgImage: source)), like: source)
            for (x, y) in probes {
                #expect(try ImageFixtures.pixel(rendered, x: x, y: y) == [0, 0, 0, 255])
            }
            #expect(try ImageFixtures.pixel(rendered, x: 50, y: 50) == ImageFixtures.pixel(source, x: 50, y: 50))
        }
    }

    @Test func fractionalCropPointsMatchActualPixelBounds() {
        let canvas = CGSize(width: 101, height: 79)
        var geometry = EditGeometry()
        geometry.crop = EditCrop(x: 0.106, y: 0.117, width: 0.601, height: 0.663)
        let mapped = geometry.outputPoint(EditPoint(x: 11.0 / 101, y: 9.0 / 79), canvas: canvas)
        #expect(abs(mapped.x) < 1e-12)
        #expect(abs(mapped.y) < 1e-12)
        let restored = geometry.canvasPoint(.zero, canvas: canvas)
        #expect(abs(restored.x - 11.0 / 101) < 1e-12)
        #expect(abs(restored.y - 9.0 / 79) < 1e-12)
    }

    @Test func redactionContainsSensitivePixelsAfterStraighten() throws {
        let source = try ImageFixtures.canvas(width: 100, height: 100) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        var edit = ImageEdit()
        edit.geometry.straighten = 23
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.306, y: 0.306, width: 0.4, height: 0.4), style: .solid))
        ]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        for y in stride(from: 0.311, through: 0.701, by: 0.03) {
            for x in stride(from: 0.311, through: 0.701, by: 0.03) {
                let point = edit.geometry.outputPoint(EditPoint(x: x, y: y), canvas: CGSize(width: 100, height: 100))
                let pixel = try ImageFixtures.pixel(rendered, x: Int(point.x * 100), y: Int(point.y * 100))
                #expect(pixel[0] < 8 && pixel[1] < 8 && pixel[2] < 8)
            }
        }
    }

    @Test func smallTextUsesFullResolutionMinimumInNarrowPhotoPreview() async throws {
        let folder = try TestVolume.makeFolder()
        let source = try ImageFixtures.canvas(width: 4000, height: 400) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4000, height: 400))
        }
        let url = try ImageFixtures.write([source], as: .png, to: folder.appending(path: "wide.png"))
        let editor = try await PhotoEditorSource.open(url)
        var edit = ImageEdit()
        edit.overlays = [EditOverlay(mark: .text("SECRET", at: EditPoint(x: 0.5, y: 0.5), color: .white, size: .small))]
        let preview = try await editor.render(edit, maximumDimension: 960)
        let full = try ImagePixels.render(PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        let scaled = try ImagePixels.scaled(full, width: preview.width, height: preview.height)
        for image in [preview, scaled] {
            var rows = Set<Int>()
            for y in 30..<66 {
                for x in 440..<520 {
                    let pixel = try ImageFixtures.pixel(image, x: x, y: y)
                    if pixel[0] > 30 { rows.insert(y) }
                }
            }
            #expect(!rows.isEmpty)
            #expect(rows.count <= 6)
        }
    }

    @Test func blurPreviewUsesFullResolutionRadius() throws {
        let source = try ImageFixtures.canvas(width: 4000, height: 400) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4000, height: 400))
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: 400))
        }
        let overlays = [EditOverlay(mark: .redaction(rect: EditCrop(), style: .blur))]
        let small = try ImagePixels.scaled(source, width: 960, height: 96)
        let preview = try ImagePixels.render(
            overlays.redacting(CIImage(cgImage: small), fullCanvasSize: CGSize(width: 4000, height: 400)), like: small)
        let full = try ImagePixels.render(overlays.redacting(CIImage(cgImage: source)), like: source)
        let scaled = try ImagePixels.scaled(full, width: 960, height: 96)
        for x in 470...490 {
            let actual = try ImageFixtures.pixel(preview, x: x, y: 48)
            let expected = try ImageFixtures.pixel(scaled, x: x, y: 48)
            #expect(abs(Int(actual[0]) - Int(expected[0])) < 8)
        }
    }

    /// ADR 0098: only translucent edges changed.
    @Test func sRGBBlendingKeepsOpaqueMarkPixelsAndSolidRedactions() throws {
        let color = MarkColor(red: 51.0 / 255, green: 153.0 / 255, blue: 204.0 / 255)
        let rendered = try render(
            [
                .shape(
                    .rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8), color: color, size: .extraLarge
                )
            ],
            background: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        let coverage = try #require(
            CGContext(
                data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 200,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        coverage.setStrokeColor(gray: 1, alpha: 1)
        coverage.setLineJoin(.round)
        coverage.setLineWidth(200 * MarkSize.extraLarge.strokeFraction)
        coverage.stroke(CGRect(x: 20, y: 20, width: 160, height: 160))
        let alphas = try #require(coverage.data).assumingMemoryBound(to: UInt8.self)
        let ink: [UInt8] = [51, 153, 204, 255]
        var opaque = 0
        var edges = 0
        for y in 0..<200 {
            for x in 0..<200 {
                let alpha = alphas[y * 200 + x]
                guard alpha > 0 else { continue }
                let pixel = try ImageFixtures.pixel(rendered, x: x, y: y)
                if alpha == 255 {
                    opaque += 1
                    #expect(pixel == ink, "opaque at \(x), \(y)")
                } else {
                    edges += 1
                    let share = Double(alpha) / 255
                    for (channel, value) in zip(pixel.prefix(3), ink) {
                        let blended = Double(value) * share + 255 * (1 - share)
                        #expect(abs(Double(channel) - blended) <= 2, "encoded sRGB edge at \(x), \(y)")
                    }
                }
            }
        }
        #expect(opaque > 1000)
        #expect(edges > 500)

        let translucent = try ImageFixtures.canvas(width: 100, height: 100) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5))
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        var edit = ImageEdit()
        edit.overlays = [
            EditOverlay(mark: .redaction(rect: EditCrop(x: 0.2, y: 0.2, width: 0.6, height: 0.6), style: .solid)),
            EditOverlay(
                mark: .line(
                    from: EditPoint(x: 0.1, y: 0.5), to: EditPoint(x: 0.9, y: 0.5), arrowhead: true, color: .white,
                    size: .large)),
        ]
        let redacted = try ImagePixels.render(
            PhotoEditing.image(translucent, edit: edit, automaticFilters: []), like: translucent)
        var seeThrough = 0
        for y in 20..<80 {
            for x in 20..<80 where try ImageFixtures.pixel(redacted, x: x, y: y)[3] != 255 { seeThrough += 1 }
        }
        #expect(seeThrough == 0)
    }

    @Test func arbitraryMarkColorRendersExactly() throws {
        let color = MarkColor(red: 0.3, green: 0.6, blue: 0.9)
        let rendered = try render(
            [
                .shape(
                    .rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8), color: color, size: .extraLarge
                )
            ],
            background: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let pixel = try ImageFixtures.pixel(rendered, x: 100, y: 20)
        for (channel, expected) in zip(pixel.prefix(3), [color.red, color.green, color.blue]) {
            #expect(abs(Int(channel) - Int((expected * 255).rounded())) <= 1)
        }
    }

    @Test func textOutlineContrastsWithItsFill() {
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        #expect(MarkColor.white.outlineColor == black)
        #expect(MarkColor.yellow.outlineColor == black)
        #expect(MarkColor(red: 0, green: 0, blue: 0.5).outlineColor == white)
        #expect(MarkColor.black.outlineColor == white)
    }

    @Test(arguments: [Double.nan, .infinity, -0.01, 1.01])
    func markColorValidationRejectsOutOfRangeChannels(value: Double) {
        let colors = [
            MarkColor(red: value, green: 0, blue: 0), MarkColor(red: 0, green: value, blue: 0),
            MarkColor(red: 0, green: 0, blue: value),
        ]
        for color in colors {
            var edit = ImageEdit()
            edit.overlays = [EditOverlay(mark: .text("A", at: EditPoint(x: 0.5, y: 0.5), color: color, size: .small))]
            #expect(throws: EngineError.self) { try edit.validate() }
        }
    }

    @Test func markSizesIncreaseInRenderedWidth() throws {
        var widths: [Int] = []
        for size in MarkSize.allCases {
            let rendered = try render(
                [
                    .line(
                        from: EditPoint(x: 0.1, y: 0.5), to: EditPoint(x: 0.9, y: 0.5), arrowhead: true, color: .white,
                        size: size)
                ],
                background: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), width: 2000, height: 2000)
            widths.append(try (0..<2000).count { try ImageFixtures.pixel(rendered, x: 600, y: $0)[0] > 127 })
        }
        #expect(widths == widths.sorted() && Set(widths).count == widths.count, "\(widths)")
    }

    @Test func ellipseStaysInsideItsRectangleAndLeavesCornersUntouched() throws {
        let rendered = try render(
            [.shape(.ellipse, rect: EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8), color: .white, size: .large)],
            background: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        var painted = 0
        for y in 0..<200 {
            for x in 0..<200 where try ImageFixtures.pixel(rendered, x: x, y: y)[0] > 64 {
                painted += 1
                #expect((17...183).contains(x) && (17...183).contains(y))
            }
        }
        #expect(painted > 500)
        for (x, y) in [(22, 22), (178, 22), (22, 178), (178, 178)] {
            #expect(try ImageFixtures.pixel(rendered, x: x, y: y)[0] < 8)
        }
        #expect(try ImageFixtures.pixel(rendered, x: 100, y: 20)[0] > 200)
    }

    @Test func plainLineLeavesTheArrowheadRegionUnpainted() throws {
        func headPixels(arrowhead: Bool) throws -> Int {
            let rendered = try render(
                [
                    .line(
                        from: EditPoint(x: 0.1, y: 0.5), to: EditPoint(x: 0.9, y: 0.5), arrowhead: arrowhead,
                        color: .white, size: .large)
                ], background: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), width: 400, height: 400)
            // Only the head reaches these rows.
            var count = 0
            for y in [Array(188...195), Array(205...212)].joined() {
                for x in 330...362 where try ImageFixtures.pixel(rendered, x: x, y: y)[0] > 127 { count += 1 }
            }
            return count
        }
        #expect(try headPixels(arrowhead: false) == 0)
        #expect(try headPixels(arrowhead: true) > 10)
    }

    @Test(arguments: [
        EditMark.shape(.ellipse, rect: EditCrop(x: 0.05, y: 0.3, width: 0.3, height: 0.4), color: .white, size: .large),
        .line(
            from: EditPoint(x: 0.1, y: 0.5), to: EditPoint(x: 0.4, y: 0.5), arrowhead: false, color: .white,
            size: .large),
    ])
    func shapesAndLinesFollowContentAcrossRotationAndCrop(mark: EditMark) throws {
        var geometry = EditGeometry()
        geometry.quarterTurns = 1
        geometry.crop = EditCrop(x: 0, y: 0, width: 1, height: 0.5)
        let source = try ImageFixtures.canvas(width: 200, height: 100) { context in
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        var edit = ImageEdit()
        edit.geometry = geometry
        edit.overlays = [EditOverlay(mark: mark)]
        let rendered = try ImagePixels.render(
            PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
        let canvas = CGSize(width: 200, height: 100)
        var painted = 0
        for y in 0..<rendered.height {
            for x in 0..<rendered.width where try ImageFixtures.pixel(rendered, x: x, y: y)[0] > 127 {
                painted += 1
                let point = geometry.canvasPoint(
                    CGPoint(
                        x: (Double(x) + 0.5) / Double(rendered.width), y: (Double(y) + 0.5) / Double(rendered.height)),
                    canvas: canvas)
                #expect(point.x < 0.5, "painted outside the left half at \(x), \(y)")
            }
        }
        #expect(painted > 20)
    }

    @Test func photoAnnotationCacheReusesLayerAndMatchesFreshRendersAcrossTransitions() async throws {
        let folder = try TestVolume.makeFolder()
        let url = try ImageFixtures.write(
            [try checkerboard(width: 480, height: 320, tile: 16)], as: .png,
            to: folder.appending(path: "cached-source.png"))
        let cached = try await PhotoEditorSource.open(url)
        let maskID = UUID(uuid: (1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        let pencilID = UUID(uuid: (2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
        let markerID = UUID(uuid: (3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3))
        let alternateMarkerID = UUID(uuid: (4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4))
        let textID = UUID(uuid: (5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5))

        func makeOverlays(maskX: Double, maskStyle: RedactionStyle, opacity: Double, secondID: UUID) -> [EditOverlay] {
            [
                EditOverlay(
                    id: maskID,
                    mark: .redaction(rect: EditCrop(x: maskX, y: 0.1, width: 0.3, height: 0.3), style: maskStyle)),
                EditOverlay(
                    id: pencilID,
                    mark: .stroke(
                        EditStroke(
                            ink: .pencil, color: .red, size: .medium, opacity: opacity,
                            points: (0..<24).map { EditPoint(x: 0.1 + Double($0) * 0.03, y: 0.45) }))),
                EditOverlay(
                    id: secondID,
                    mark: .stroke(
                        EditStroke(
                            ink: .marker, color: .blue, size: .medium, opacity: 0.5,
                            points: (0..<24).map { EditPoint(x: 0.45, y: 0.1 + Double($0) * 0.03) }))),
                EditOverlay(
                    id: textID,
                    mark: .text("Cached", at: EditPoint(x: 0.5, y: 0.75), color: .yellow, size: .small)),
            ]
        }

        func assertMatchesFresh(
            _ edit: ImageEdit, maximumDimension: Int = 320, cropPreview: Bool = false, label: Comment
        ) async throws {
            let actual = try await cached.render(edit, maximumDimension: maximumDimension, cropPreview: cropPreview)
            let fresh = try await PhotoEditorSource.open(url)
            let expected = try await fresh.render(edit, maximumDimension: maximumDimension, cropPreview: cropPreview)
            #expect(actual.width == expected.width && actual.height == expected.height, label)
            #expect(try PixelBuffer(cgImage: actual).rgba == PixelBuffer(cgImage: expected).rgba, label)
        }

        var edit = ImageEdit()
        edit.overlays = makeOverlays(maskX: 0.1, maskStyle: .solid, opacity: 0.5, secondID: markerID)
        let cache = await cached.annotationCache
        try await assertMatchesFresh(edit, label: "initial render")
        #expect(cache.buildCount == 1)
        #expect(cache.entryCount == 1)
        #expect(cache.retainedBytes > 0)

        edit.adjustments[.exposure] = 0.35
        try await assertMatchesFresh(edit, label: "exposure change")
        #expect(cache.buildCount == 1)

        edit.adjustments.style = .dramatic
        edit.autoEnhance = true
        try await assertMatchesFresh(edit, label: "style and auto-enhance")
        #expect(cache.buildCount == 1)

        edit.overlays = makeOverlays(maskX: 0.3, maskStyle: .blur, opacity: 0.5, secondID: markerID)
        try await assertMatchesFresh(edit, label: "moved redaction")
        #expect(cache.buildCount == 1)

        try await assertMatchesFresh(edit, maximumDimension: 160, label: "interactive dimension")
        #expect(cache.buildCount == 2)
        #expect(cache.entryCount == 2)

        edit.adjustments[.exposure] = -0.25
        try await assertMatchesFresh(edit, maximumDimension: 320, label: "settled dimension reuse")
        #expect(cache.buildCount == 2)

        _ = try await cached.thumbnail(edit, maximumDimension: 120)
        #expect(cache.buildCount == 2)
        #expect(cache.entryCount == 2)

        edit.geometry.crop = EditCrop(x: 0.1, y: 0.15, width: 0.75, height: 0.7)
        try await assertMatchesFresh(edit, cropPreview: false, label: "cropped render")
        #expect(cache.buildCount == 3)
        #expect(cache.entryCount == 1)

        try await assertMatchesFresh(edit, cropPreview: true, label: "crop preview render")
        #expect(cache.buildCount == 4)
        #expect(cache.entryCount == 2)

        edit.adjustments[.exposure] = 0.1
        try await assertMatchesFresh(edit, cropPreview: false, label: "cropped reuse after crop preview")
        #expect(cache.buildCount == 4)

        edit.overlays.swapAt(1, 2)
        try await assertMatchesFresh(edit, label: "reordered overlapping translucent strokes")
        #expect(cache.buildCount == 5)
        #expect(cache.entryCount == 1)

        edit.overlays = makeOverlays(maskX: 0.3, maskStyle: .blur, opacity: 0.25, secondID: markerID)
        try await assertMatchesFresh(edit, label: "changed stroke opacity")
        #expect(cache.buildCount == 6)

        edit.overlays = makeOverlays(maskX: 0.3, maskStyle: .blur, opacity: 0.25, secondID: alternateMarkerID)
        try await assertMatchesFresh(edit, label: "changed stroke identifier")
        #expect(cache.buildCount == 7)

        edit.geometry.quarterTurns = 1
        try await assertMatchesFresh(edit, label: "rotated geometry")
        #expect(cache.buildCount == 8)

        edit.geometry.flipHorizontal = true
        try await assertMatchesFresh(edit, label: "flipped geometry")
        #expect(cache.buildCount == 9)

        edit.geometry.straighten = 12
        try await assertMatchesFresh(edit, label: "straightened geometry")
        #expect(cache.buildCount == 10)

        edit.overlays = [
            EditOverlay(
                id: maskID,
                mark: .redaction(rect: EditCrop(x: 0.2, y: 0.2, width: 0.3, height: 0.3), style: .solid))
        ]
        try await assertMatchesFresh(edit, label: "annotations removed")
        #expect(cache.entryCount == 0)
        #expect(cache.retainedBytes == 0)

        edit.overlays = makeOverlays(maskX: 0.1, maskStyle: .solid, opacity: 0.5, secondID: markerID)
        try await assertMatchesFresh(edit, label: "annotations restored")
        #expect(cache.buildCount == 11)
        #expect(cache.entryCount == 1)
    }

    @Test func annotationCacheEnforcesEntryAndByteBudgets() throws {
        let canvas = CGSize(width: 200, height: 200)
        let geometry = EditGeometry()
        let firstMark = [
            EditOverlay(
                id: UUID(uuid: (10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
                mark: .shape(
                    .rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.8, height: 0.8), color: .red, size: .large))
        ]
        let secondMark = [
            EditOverlay(
                id: UUID(uuid: (10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2)),
                mark: .shape(
                    .ellipse, rect: EditCrop(x: 0.2, y: 0.2, width: 0.6, height: 0.6), color: .blue, size: .large))
        ]

        let boundedEntries = EditAnnotationCache(maximumBytes: 4 * 1024 * 1024, maximumEntries: 2)
        for side in [80, 100, 120] {
            let size = CGSize(width: side, height: side)
            let layer = try boundedEntries.layer(
                for: firstMark, size: size, geometry: geometry, canvas: canvas, fullOutputSize: canvas)
            #expect(layer != nil)
        }
        #expect(boundedEntries.buildCount == 3)
        #expect(boundedEntries.entryCount == 2)
        // Oldest 80-pixel layer was evicted.
        _ = try boundedEntries.layer(
            for: firstMark, size: CGSize(width: 100, height: 100), geometry: geometry, canvas: canvas,
            fullOutputSize: canvas)
        #expect(boundedEntries.buildCount == 3)
        _ = try boundedEntries.layer(
            for: firstMark, size: CGSize(width: 80, height: 80), geometry: geometry, canvas: canvas,
            fullOutputSize: canvas)
        #expect(boundedEntries.buildCount == 4)
        #expect(boundedEntries.entryCount == 2)

        let budget: Int64 = 60_000
        let boundedBytes = EditAnnotationCache(maximumBytes: budget, maximumEntries: 2)
        let smallSize = CGSize(width: 100, height: 100)
        let secondSmallSize = CGSize(width: 96, height: 96)
        let oversized = CGSize(width: 200, height: 200)
        #expect(
            try boundedBytes.layer(
                for: firstMark, size: smallSize, geometry: geometry, canvas: canvas, fullOutputSize: canvas) != nil)
        #expect(boundedBytes.entryCount == 1)
        #expect(boundedBytes.retainedBytes > 0 && boundedBytes.retainedBytes <= budget)

        // Two 100-pixel layers exceed the budget.
        #expect(
            try boundedBytes.layer(
                for: firstMark, size: secondSmallSize, geometry: geometry, canvas: canvas, fullOutputSize: canvas)
                != nil)
        #expect(boundedBytes.entryCount == 1)
        #expect(boundedBytes.retainedBytes <= budget)

        let largeLayer = try #require(
            try boundedBytes.layer(
                for: firstMark, size: oversized, geometry: geometry, canvas: canvas, fullOutputSize: canvas))
        let uncachedLarge = try #require(
            try firstMark.annotationLayer(size: oversized, geometry: geometry, canvas: canvas, fullOutputSize: canvas))
        let reference = try ImageFixtures.canvas(width: 200, height: 200) { _ in }
        #expect(
            try PixelBuffer(cgImage: ImagePixels.render(largeLayer, like: reference)).rgba
                == PixelBuffer(cgImage: ImagePixels.render(uncachedLarge, like: reference)).rgba)
        #expect(boundedBytes.retainedBytes <= budget)

        // Content change drops old layers first.
        #expect(
            try boundedBytes.layer(
                for: secondMark, size: oversized, geometry: geometry, canvas: canvas, fullOutputSize: canvas) != nil)
        #expect(boundedBytes.entryCount == 0)
        #expect(boundedBytes.retainedBytes == 0)
    }

    private func render(
        _ marks: [EditMark], background: CGColor, width: Int = 200, height: Int = 200,
        geometry: EditGeometry = EditGeometry()
    ) throws -> CGImage {
        let source = try ImageFixtures.canvas(width: width, height: height) { context in
            context.setFillColor(background)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        var edit = ImageEdit()
        edit.geometry = geometry
        edit.overlays = marks.map { EditOverlay(mark: $0) }
        return try ImagePixels.render(PhotoEditing.image(source, edit: edit, automaticFilters: []), like: source)
    }

    private func checkerboard(width: Int, height: Int, tile: Int) throws -> CGImage {
        try ImageFixtures.canvas(width: width, height: height) { context in
            for row in stride(from: 0, to: height, by: tile) {
                for column in stride(from: 0, to: width, by: tile) {
                    let bright = ((row / tile) + (column / tile)).isMultiple(of: 2)
                    context.setFillColor(
                        bright
                            ? CGColor(srgbRed: 0.95, green: 0.15, blue: 0.15, alpha: 1)
                            : CGColor(srgbRed: 0.1, green: 0.85, blue: 0.9, alpha: 1))
                    context.fill(CGRect(x: column, y: row, width: tile, height: tile))
                }
            }
        }
    }
}
