import Foundation
import os

enum TranslationLayoutResult {
    enum FallbackReason: String {
        case noText = "No text found; using image"
        case recognitionFailed = "Local text recognition failed; using image"
    }

    case overlay(InPlaceLayout)
    case imageFallback(FallbackReason)

    @MainActor
    static func load(_ operation: () async throws -> InPlaceLayout) async throws -> Self {
        try Task.checkCancellation()
        do {
            let layout = try await operation()
            try Task.checkCancellation()
            return layout.blocks.isEmpty ? .imageFallback(.noText) : .overlay(layout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A cancelled Vision request can report an NSError instead of
            // CancellationError. Never send a dismissed capture to the LLM.
            try Task.checkCancellation()
            let failure = error as NSError
            Logger(subsystem: "com.sozay.capture", category: "Translation")
                .error("Text recognition failed: \(failure.domain, privacy: .public) (\(failure.code))")
            return .imageFallback(.recognitionFailed)
        }
    }
}
