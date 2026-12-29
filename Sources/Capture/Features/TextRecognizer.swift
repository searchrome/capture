import Foundation
import Vision

/// Keeps recognition from successive captures from running concurrently.
actor TextRecognizer {
    static let shared = TextRecognizer()

    func recognize(_ image: CGImage, usesLanguageCorrection: Bool = true,
                   level: VNRequestTextRecognitionLevel = .accurate) async throws -> [VNRecognizedTextObservation] {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = usesLanguageCorrection
        request.automaticallyDetectsLanguage = true

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try autoreleasepool {
                do {
                    try VNImageRequestHandler(cgImage: image).perform([request])
                    try Task.checkCancellation()
                    return request.results ?? []
                } catch {
                    // Vision may report its own cancellation error. Preserve Swift
                    // cancellation so a closed selection cannot trigger a fallback.
                    try Task.checkCancellation()
                    throw error
                }
            }
        } onCancel: {
            request.cancel()
        }
    }
}
