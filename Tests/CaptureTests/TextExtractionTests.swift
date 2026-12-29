import XCTest
@testable import Capture

final class TextExtractionTests: XCTestCase {
    @MainActor
    func testAISelectionStreamsWithoutStartingOCR() async throws {
        let updates = TextExtractor.extract(using: .llm, local: {
            XCTFail("AI mode must not start local OCR")
            return ""
        }, ai: { Self.reply("AI result") })
        var received: [TextExtractionUpdate] = []
        for try await update in updates { received.append(update) }
        XCTAssertEqual(received, [.status("Using AI provider…"), .text("AI result"), .status("AI provider")])
    }

    @MainActor
    func testOCRSelectionReturnsTextWithoutCallingAI() async throws {
        let updates = TextExtractor.extract(using: .onDevice, local: { "0Ol1" }, ai: {
            XCTFail("OCR mode must not start AI")
            return Self.reply("")
        })
        var received: [TextExtractionUpdate] = []
        for try await update in updates { received.append(update) }
        XCTAssertEqual(received, [.status("Using on-device OCR…"), .text("0Ol1"), .status("On-device OCR")])
    }

    @MainActor
    func testOCRFailureDoesNotSendCaptureToAI() async throws {
        let updates = TextExtractor.extract(using: .onDevice, local: {
            throw LocalTextProcess.Failure.unavailable
        }, ai: {
            XCTFail("An OCR error must not start AI")
            return Self.reply("")
        })
        do {
            for try await _ in updates {}
            XCTFail("Expected the local recognition failure")
        } catch LocalTextProcess.Failure.unavailable {}
    }

    @MainActor
    func testReplacingAIResultCancelsItsStream() async throws {
        let (response, sender) = AsyncThrowingStream<String, Error>.makeStream()
        let terminated = expectation(description: "AI stream cancelled")
        sender.onTermination = { result in
            if case .cancelled = result { terminated.fulfill() }
        }

        let firstResultArrived = expectation(description: "AI request started and produced partial text")
        let updates = TextExtractor.extract(using: .llm, local: { "" }, ai: { response })
        let consumer = Task {
            for try await update in updates {
                if case .text = update { firstResultArrived.fulfill() }
            }
        }
        sender.yield("partial text")
        await fulfillment(of: [firstResultArrived], timeout: 2)
        consumer.cancel()
        _ = await consumer.result
        await fulfillment(of: [terminated], timeout: 2)
    }

    private static func reply(_ text: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(text)
            continuation.finish()
        }
    }
}
