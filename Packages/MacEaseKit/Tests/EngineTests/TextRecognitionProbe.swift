import CoreGraphics
import CoreText
import Foundation
import XCTest

enum TextRecognitionProbe {
    static let timeout: TimeInterval = 120

    static func unavailableReason(
        recognize: @escaping @Sendable (CGImage) async throws -> String
    ) async throws -> String? {
        let word = "Invoice"
        let size = CGSize(width: 400, height: 120)
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: word, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 64, nil)]))
        context.textPosition = CGPoint(x: 20, y: 30)
        CTLineDraw(line, context)
        let image = try XCTUnwrap(context.makeImage())

        let completed = XCTestExpectation(description: "System text recognition returned")
        let request = Task {
            defer { completed.fulfill() }
            return try await recognize(image)
        }
        defer { request.cancel() }
        switch await XCTWaiter.fulfillment(of: [completed], timeout: timeout) {
        case .completed:
            do {
                let transcript = try await request.value
                return transcript.contains(word) ? nil : "Expected '\(word)', received \(transcript.debugDescription)"
            } catch {
                return "System text recognition failed: \(error.localizedDescription)"
            }
        case .timedOut:
            return "System text recognition timed out after \(Int(timeout)) seconds"
        default:
            throw CancellationError()
        }
    }
}
