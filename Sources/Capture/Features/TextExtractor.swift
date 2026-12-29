import Foundation

enum TextExtractionUpdate: Equatable {
    case status(String)
    case text(String)
}

@MainActor
struct TextExtractor {
    let settings: AppSettings

    func extract(from capture: CaptureResult, using engine: AppSettings.OCREngine) -> AsyncThrowingStream<TextExtractionUpdate, Error> {
        let preferSpeed = settings.preferFastOCR
        return Self.extract(
            using: engine,
            local: { try await LocalTextProcess().recognize(capture.image, preferSpeed: preferSpeed) },
            ai: {
                ImageTextRequest.stream(capture: capture, settings: settings, prompt: """
                Transcribe the visible text exactly as written. Preserve case, punctuation, and line breaks in codes, tokens, and URLs. Do not autocorrect, complete, or add characters. Output only the transcription. If there is no text, output nothing.
                """, opensSettings: false)
            }
        )
    }

    static func extract(
        using engine: AppSettings.OCREngine,
        local: @escaping () async throws -> String,
        ai: @escaping () -> AsyncThrowingStream<String, Error>
    ) -> AsyncThrowingStream<TextExtractionUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    continuation.yield(.status(engine.workingStatus))
                    switch engine {
                    case .onDevice:
                        let text = try await local()
                        try Task.checkCancellation()
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            throw LocalTextProcess.Failure.noText
                        }
                        continuation.yield(.text(text))
                    case .llm:
                        var foundText = false
                        for try await delta in ai() {
                            try Task.checkCancellation()
                            if !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { foundText = true }
                            continuation.yield(.text(delta))
                        }
                        try Task.checkCancellation()
                        guard foundText else { throw LocalTextProcess.Failure.noText }
                    }
                    continuation.yield(.status(engine.displayName))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}

@MainActor
enum ImageTextRequest {
    static func stream(capture: CaptureResult, settings: AppSettings, prompt: String, opensSettings: Bool = true, structuredJSON: Bool = false, imageData: Data? = nil) -> AsyncThrowingStream<String, Error> {
        let compressed = !settings.useOpenRouter
        let encodedData = imageData ?? capture.llmImage(maxSide: max(1, settings.requestImageSide), compressed: compressed).data
        let mime = compressed ? "image/jpeg" : "image/png"
        let client = settings.aiClient()
        let request = ChatRequest(model: settings.activeVisionModel, messages: [
            ChatMessage(role: .system, content: .text(prompt)),
            ChatMessage(role: .user, content: .parts([.imageURL("data:\(mime);base64,\(encodedData.base64EncodedString())")]))
        ], temperature: 0, reasoning: settings.disableReasoning ? ["enabled": .bool(false)] : nil)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    for try await event in client.stream(request, opensSettings: opensSettings, structuredJSON: structuredJSON) {
                        if case .text(let text) = event { continuation.yield(text) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
