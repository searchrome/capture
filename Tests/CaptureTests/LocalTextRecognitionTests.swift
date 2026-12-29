import AppKit
import VisionKit
import XCTest
@testable import Capture

final class LocalTextRecognitionTests: XCTestCase {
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
    func testLocalTextRecoversFromImageReaderError() async throws {
        guard ImageAnalyzer.isSupported else { throw XCTSkip("Live Text is unavailable") }
        let capture = try sampleCapture()
        let failure = NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        let text = try await LocalTextRecovery.transcript(for: capture.image, after: failure)
        XCTAssertTrue(text.contains("Capture repeated selection"))
    }

    @MainActor
    func testLocalTextWorkerReadsSuccessiveCaptures() async throws {
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("Capture")
        let worker = LocalTextProcess(executableURL: executable)
        for _ in 0..<3 {
            let capture = try sampleCapture()
            let text = try await worker.recognize(capture.image)
            XCTAssertTrue(text.contains("Capture repeated selection"))
        }
    }

    @MainActor
    func testFastLocalTextWorkerReadsSyntheticText() async throws {
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("Capture")
        let worker = LocalTextProcess(executableURL: executable)
        let capture = try sampleCapture()
        let text = try await worker.recognize(capture.image, preferSpeed: true)
        XCTAssertTrue(text.contains("Capture repeated selection"))
    }
}
