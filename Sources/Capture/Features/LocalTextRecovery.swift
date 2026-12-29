import CoreGraphics
import Foundation
import os
import VisionKit

enum LocalTextRecovery {
    static func transcript(for image: CGImage, after error: Error) async throws -> String {
        if error is CancellationError { throw error }
        try Task.checkCancellation()
        logFailure(error)

        if ImageAnalyzer.isSupported {
            do {
                let analysis = try await ImageAnalyzer().analyze(
                    image, orientation: .up, configuration: .init(.text))
                try Task.checkCancellation()
                return analysis.transcript
            } catch {
                try Task.checkCancellation()
                logFailure(error)
            }
        }
        throw RecognitionUnavailable()
    }

    private static func logFailure(_ error: Error) {
        let failure = error as NSError
        Logger(subsystem: "com.sozay.capture", category: "LocalText")
            .error("Recognition failed: \(failure.domain, privacy: .public) (\(failure.code))")
    }

    private struct RecognitionUnavailable: LocalizedError {
        var errorDescription: String? {
            "macOS couldn’t read this selection locally. Try selecting a smaller area with clear text. If the original text is selectable, copy it with ⌘C."
        }
    }
}
