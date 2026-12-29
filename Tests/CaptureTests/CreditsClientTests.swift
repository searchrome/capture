import Foundation
import XCTest
@testable import Capture

final class CreditsClientTests: XCTestCase {
    func testCreditsRequestUsesFeatureAndUnwrapsText() async throws {
        let client = makeClient()
        let request = ChatRequest(
            model: "test-feature", messages: [.init(role: .user, content: .text("Read this"))],
            reasoning: ["enabled": .bool(false)]
        )
        var text = ""
        for try await event in client.stream(request) {
            if case .text(let delta) = event { text += delta }
        }
        XCTAssertEqual(text, "Oo0-I1_l")
    }

    func testTruncatedCreditStreamDiscardsText() async throws {
        var request = ChatRequest(model: "truncated", messages: [])
        request.stream = true
        do {
            for try await event in makeClient().stream(request) {
                if case .text = event { XCTFail("An interrupted stream must not publish text") }
            }
            XCTFail("An interrupted stream must fail")
        } catch LLMError.credits(let message) {
            XCTAssertTrue(message.contains("interrupted"))
        }
    }

    func testStructuredTranslationPreservesPlacementJSON() async throws {
        let request = ChatRequest(
            model: "translation-placement",
            messages: [
                .init(role: .system, content: .text("Return JSON with blocks and positions.")),
                .init(role: .user, content: .parts([.imageURL("data:image/jpeg;base64,c2FtcGxl")]))
            ]
        )
        var response = ""
        for try await event in makeClient().stream(request, structuredJSON: true) {
            if case .text(let delta) = event { response += delta }
        }
        let blocks = try InPlaceTranslator.blocks(from: response, size: CGSize(width: 500, height: 200))
        XCTAssertEqual(blocks.first?.translation, "Hello")
        XCTAssertEqual(blocks.first?.rect, CGRect(x: 50, y: 40, width: 250, height: 20))
    }

    private func makeClient() -> LLMClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CreditsProtocol.self]
        return LLMClient(session: URLSession(configuration: configuration), credits: true,
                         readAPIKey: { "test-buyer-token" })
    }
}

private final class CreditsProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        XCTAssertEqual(url.absoluteString, "https://cookthisapp.com/api/llm/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-buyer-token")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        let payload = try? JSONDecoder().decode(ChatRequest.self, from: data)
        XCTAssertNotNil(payload)
        XCTAssertNil(payload?.reasoning)
        if case .text(let instruction) = payload?.messages.first?.content {
            XCTAssertTrue(instruction.contains("JSON"))
        } else {
            XCTFail("Expected a JSON response instruction")
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk: String
        if payload?.model == "translation-placement" {
            XCTAssertEqual(payload?.messages.count, 2, "Structured output uses its own JSON format")
            chunk = #"data: {"choices":[{"delta":{"content":"{\"blocks\":[{\"original\":\"Hallo\",\"translation\":\"Hello\",\"box\":[100,200,600,300]}]}"}}]}"#
        } else {
            chunk = #"data: {"choices":[{"delta":{"content":"{\"text\":\"Oo0-I1_l\"}"}}]}"#
        }
        let terminal = payload?.model == "truncated" ? "" : "data: [DONE]\n\n"
        client?.urlProtocol(self, didLoad: Data((chunk + "\n\n" + terminal).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
