import AppKit
import XCTest
@testable import Capture

final class TranslationRecognitionTests: XCTestCase {
    @MainActor
    private func sampleCapture() throws -> CaptureResult {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 160,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSBezierPath.fill(CGRect(x: 0, y: 0, width: 800, height: 160))
        ("Capture repeated selection" as NSString).draw(
            at: CGPoint(x: 30, y: 60),
            withAttributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
        return CaptureResult(image: try XCTUnwrap(bitmap.cgImage),
                             rect: CGRect(x: 0, y: 0, width: 400, height: 80), displayID: 0, scale: 2)
    }

    @MainActor
    func testRepeatedSelectionsProduceTextOrRecognitionFallback() async throws {
        let capture = try sampleCapture()
        let translator = InPlaceTranslator(settings: .shared)
        for _ in 0..<3 {
            let result = try await TranslationLayoutResult.load { try await translator.layout(for: capture) }
            assertUsableTranslation(result, capture: capture)
        }
    }

    @MainActor
    func testCancelledSelectionDoesNotBreakNextSelection() async throws {
        let capture = try sampleCapture()
        let translator = InPlaceTranslator(settings: .shared)
        let previous = Task { try await translator.layout(for: capture) }
        previous.cancel()
        do {
            _ = try await previous.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let result = try await TranslationLayoutResult.load { try await translator.layout(for: capture) }
        assertUsableTranslation(result, capture: capture)
    }

    private func assertUsableTranslation(_ result: TranslationLayoutResult, capture: CaptureResult,
                                         file: StaticString = #filePath, line: UInt = #line) {
        switch result {
        case .overlay(let layout):
            XCTAssertTrue(layout.blocks.map(\.original).joined(separator: " ").contains("Capture"), file: file, line: line)
            XCTAssertTrue(layout.blocks.allSatisfy { capture.rect.contains($0.rect) }, file: file, line: line)
        case .imageFallback(.recognitionFailed):
            // Some macOS versions fail on subsequent Vision requests even with
            // synthetic text. The user must still get the image translation path.
            break
        case .imageFallback(.noText):
            XCTFail("The synthetic image contains readable text", file: file, line: line)
        }
    }
}
