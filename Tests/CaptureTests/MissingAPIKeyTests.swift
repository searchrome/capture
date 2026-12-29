import Foundation
import Security
import XCTest
@testable import Capture

final class MissingAPIKeyTests: XCTestCase {
    @MainActor
    func testMissingCreditsTokenCanBeShownInline() async throws {
        AppSettings.shared.apiKeyRequired = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RejectNetworkProtocol.self]
        let client = LLMClient(session: URLSession(configuration: configuration), credits: true, readAPIKey: { nil })
        do {
            let request = ChatRequest(model: "test-feature", messages: [])
            for try await _ in client.stream(request, opensSettings: false) {}
            XCTFail("Expected missing-token setup guidance")
        } catch let error as LLMError {
            XCTAssertTrue(error.needsSettings)
            XCTAssertFalse(AppSettings.shared.apiKeyRequired)
        }
    }

    private func client(readKey: @escaping () throws -> String?) -> LLMClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RejectNetworkProtocol.self]
        return LLMClient(session: URLSession(configuration: configuration), readAPIKey: readKey)
    }

    @MainActor
    func testMissingKeyInChatRequestsSettingsBeforeNetworking() async {
        AppSettings.shared.apiKeyRequired = false
        defer { AppSettings.shared.apiKeyRequired = false }
        do {
            for try await _ in client(readKey: { nil }).stream(ChatRequest(model: "test-model", messages: [])) {}
            XCTFail("Expected a missing-key error")
        } catch LLMError.missingAPIKey {
            XCTAssertTrue(AppSettings.shared.apiKeyRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testWhitespaceKeyInKeyTestRequestsSettingsBeforeNetworking() async {
        AppSettings.shared.apiKeyRequired = false
        defer { AppSettings.shared.apiKeyRequired = false }
        do {
            _ = try await client(readKey: { " \n\t " }).testKey()
            XCTFail("Expected a missing-key error")
        } catch LLMError.missingAPIKey {
            XCTAssertTrue(AppSettings.shared.apiKeyRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    @MainActor
    func testInaccessibleKeyIsNotReportedAsEmpty() async {
        AppSettings.shared.apiKeyRequired = false
        defer { AppSettings.shared.apiKeyRequired = false }
        do {
            for try await _ in client(readKey: { throw Keychain.KeychainError(status: errSecAuthFailed) })
                .stream(ChatRequest(model: "test-model", messages: [])) {}
            XCTFail("Expected a Keychain error")
        } catch let error as Keychain.KeychainError {
            XCTAssertEqual(error.status, errSecAuthFailed)
            XCTAssertFalse(AppSettings.shared.apiKeyRequired)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private final class RejectNetworkProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("A missing or inaccessible key must not make a network request")
        client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
    }
    override func stopLoading() {}
}
