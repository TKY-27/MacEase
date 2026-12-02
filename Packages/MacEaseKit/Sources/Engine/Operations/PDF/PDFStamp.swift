import CoreGraphics
import CoreText
import Foundation
import PDFKit

extension PDFEditing {
    static func stamp(_ url: URL, context: ItemContext, mark: (Int) -> PDFMark) throws -> ItemResult {
        let document = try openForReplacement(url)
        let delegate = PDFMarkDelegate()
        document.delegate = delegate
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let stamped = try page(index, in: document) as? PDFMarkPage, let reference = stamped.pageRef else {
                throw EngineError.decodeFailed("PDF page cannot be stamped")
            }
            stamped.mark = mark(index + 1)
            let crop = stamped.bounds(for: .cropBox)
            let sideways = stamped.rotation % 180 != 0
            let visualBounds = CGRect(
                x: 0, y: 0, width: sideways ? crop.height : crop.width, height: sideways ? crop.width : crop.height)
            stamped.visualBounds = visualBounds
            stamped.visualToPage = reference.getDrawingTransform(
                .cropBox, rect: visualBounds, rotate: 0, preserveAspectRatio: false
            ).inverted()
        }
        let staged = try context.stagingURL(for: url, name: url.lastPathComponent)
        try withExtendedLifetime(delegate) { try write(document, to: staged) }
        return .replace(original: url, output: StagedFile(url: staged, name: url.lastPathComponent, check: .pdf))
    }
}

enum PDFMark {
    case watermark(String)
    case number(String, PDFPageNumberPosition)
}

private final class PDFMarkDelegate: NSObject, PDFDocumentDelegate {
    func classForPage() -> AnyClass { PDFMarkPage.self }
}

private final class PDFMarkPage: PDFPage {
    var mark: PDFMark?
    var visualBounds = CGRect.zero
    var visualToPage = CGAffineTransform.identity

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        guard let mark else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(visualToPage)
        context.clip(to: visualBounds)
        context.textMatrix = .identity

        let shortSide = min(visualBounds.width, visualBounds.height)
        switch mark {
        case .watermark(let text):
            let size = shortSide * 0.14
            var line = textLine(text, size: size)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let limit = hypot(visualBounds.width, visualBounds.height) * 0.75
            if width > limit { line = textLine(text, size: size * limit / width) }
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let fittedWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            context.translateBy(x: visualBounds.midX, y: visualBounds.midY)
            context.rotate(by: atan2(visualBounds.height, visualBounds.width))
            context.setFillColor(gray: 0.35, alpha: 0.32)
            context.textPosition = CGPoint(x: -fittedWidth / 2, y: (descent - ascent) / 2)
            CTLineDraw(line, context)
        case .number(let text, let position):
            let margin = min(24, shortSide * 0.12)
            let line = textLine(text, size: min(12, shortSide * 0.12))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let x = position == .bottomCenter ? visualBounds.midX - width / 2 : visualBounds.maxX - margin - width
            context.setFillColor(gray: 0.25, alpha: 1)
            context.textPosition = CGPoint(x: x, y: margin)
            CTLineDraw(line, context)
        }
    }

    private func textLine(_ text: String, size: CGFloat) -> CTLine {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
