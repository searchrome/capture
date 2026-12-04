import Foundation
import XCTest
@testable import Capture

final class TranslationFallbackTests: XCTestCase {
    @MainActor
    func testRecognitionFailureUsesImageTranslation() async throws {
        let result = try await TranslationLayoutResult.load {
            throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
        }
        guard case .imageFallback(.recognitionFailed) = result else {
            return XCTFail("Recognition failures should use the existing image translation path")
        }
    }

    @MainActor
    func testEmptyRecognitionKeepsNoTextFallback() async throws {
        let result = try await TranslationLayoutResult.load {
            InPlaceLayout(blocks: [], sourceLanguage: "Original")
        }
        guard case .imageFallback(.noText) = result else {
            return XCTFail("An empty selection should use the no-text fallback")
        }
    }

    @MainActor
    func testCancellationNeverStartsImageTranslation() async throws {
        do {
            _ = try await TranslationLayoutResult.load { throw CancellationError() }
            XCTFail("Cancellation should propagate instead of starting image translation")
        } catch is CancellationError {}
    }

    @MainActor
    func testVisionErrorAfterCancellationDoesNotFallBack() async throws {
        let task = Task {
            try await TranslationLayoutResult.load {
                withUnsafeCurrentTask { $0?.cancel() }
                throw NSError(domain: "TextRecognition.CRImageReaderError", code: 1)
            }
        }
        do {
            _ = try await task.value
            XCTFail("A dismissed selection must not start image translation")
        } catch is CancellationError {}
    }
}
