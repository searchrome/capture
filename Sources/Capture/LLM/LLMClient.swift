import Foundation

enum LLMError: LocalizedError {
    case credits(String)
    case creditsSetup(String)
    case missingAPIKey
    case httpStatus(Int, String?)
    case network(Error)
    case stream(String)
    case invalidResponse

    var needsSettings: Bool {
        switch self {
        case .creditsSetup, .missingAPIKey: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .credits(let message), .creditsSetup(let message): return message
        case .missingAPIKey: return "Add your OpenRouter API key in Settings."
        case .httpStatus(let status, let message): return "OpenRouter HTTP \(status)\(message.map { ": \($0)" } ?? "")"
        case .network(let error): return "Network failure: \(error.localizedDescription)"
        case .stream(let message): return "OpenRouter stream error: \(message)"
        case .invalidResponse: return "OpenRouter returned an invalid response."
        }
    }
}

final class LLMClient {
    static let openRouterURL = URL(string: "https://openrouter.ai/api/v1")!
    static let creditsURL = URL(string: "https://cookthisapp.com/api/llm/v1")!
    private let credits: Bool
    private let session: URLSession
    private let readAPIKey: () throws -> String?
    init(session: URLSession = .shared, credits: Bool = false, readAPIKey: (() throws -> String?)? = nil) {
        self.credits = credits
        self.session = session
        self.readAPIKey = readAPIKey ?? { try Keychain.read(credits ? .cookCredits : .openRouter) }
    }

    func stream(_ request: ChatRequest, opensSettings: Bool = true, structuredJSON: Bool = false) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = request
                    if credits {
                        request.reasoning = nil
                    }
                    if credits && !structuredJSON {
                        request.messages.insert(ChatMessage(role: .system, content: .text(
                            "When replying with text, return a JSON object with one text string field. Put the complete text requested by the other instructions in that field, preserving whitespace. If calling tools, use native tool calls."
                        )), at: 0)
                    }
                    var retried = false
                    while true {
                        var urlRequest = try await authorizedRequest(path: "chat/completions", method: "POST", opensSettings: opensSettings)
                        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        let body = try JSONEncoder().encode(request)
                        if credits && body.count > 1_000_000 {
                            throw LLMError.credits("This request is too large for AI Credits. Try a smaller capture or start a new chat.")
                        }
                        urlRequest.httpBody = body
                        let (bytes, response) = try await session.bytes(for: urlRequest)
                        guard let response = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
                        if response.statusCode == 400 && request.reasoning != nil && !retried {
                            request.reasoning = nil
                            retried = true
                            continue
                        }
                        guard (200..<300).contains(response.statusCode) else {
                            var body = Data()
                            for try await byte in bytes { body.append(byte) }
                            if credits { throw await creditsError(Self.errorDetail(body), status: response.statusCode, opensSettings: opensSettings) }
                            throw LLMError.httpStatus(response.statusCode, Self.errorMessage(body))
                        }
                        var completed = false
                        var answer = ""
                        var toolCalls: [Int: ToolCallDelta] = [:]
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            guard line.hasPrefix("data:") else { continue }
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if payload == "[DONE]" { completed = true; break }
                            if payload.isEmpty { continue }
                            let data = Data(payload.utf8)
                            let chunk: Chunk
                            do { chunk = try JSONDecoder().decode(Chunk.self, from: data) }
                            catch { throw LLMError.stream("Invalid response data: \(error.localizedDescription)") }
                            if let error = chunk.error {
                                if credits { throw await creditsError(error, status: response.statusCode, opensSettings: opensSettings) }
                                throw LLMError.stream(error.message ?? "Unknown error")
                            }
                            for choice in chunk.choices ?? [] {
                                if credits && choice.finishReason == "length" {
                                    throw LLMError.credits("The AI answer was cut off. Try a smaller selection or a shorter question.")
                                }
                                if let text = choice.delta?.content, !text.isEmpty {
                                    if credits { answer += text } else { continuation.yield(.text(text)) }
                                }
                                for fragment in choice.delta?.toolCalls ?? [] {
                                    var call = toolCalls[fragment.index] ?? ToolCallDelta(index: fragment.index)
                                    if let id = fragment.id { call.id += id }
                                    if let name = fragment.function?.name { call.name += name }
                                    if let arguments = fragment.function?.arguments { call.arguments += arguments }
                                    toolCalls[fragment.index] = call
                                    continuation.yield(.toolCall(call))
                                }
                                if let reason = choice.finishReason { continuation.yield(.finishReason(reason)) }
                            }
                            if let usage = chunk.usage { continuation.yield(.usage(usage)) }
                        }
                        if credits {
                            guard completed else { throw LLMError.credits("The AI Credits connection was interrupted. Try again.") }
                            if toolCalls.isEmpty || !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                if structuredJSON {
                                    continuation.yield(.text(answer))
                                } else {
                                    guard let reply = try? JSONDecoder().decode(CreditsAnswer.self, from: Data(answer.utf8)) else {
                                        throw LLMError.credits("AI Credits returned an unreadable answer. Try again.")
                                    }
                                    continuation.yield(.text(reply.text))
                                }
                            }
                            if let balance = response.value(forHTTPHeaderField: "x-cta-balance-usd") {
                                await MainActor.run { AppSettings.shared.creditsBalance = balance }
                            }
                        }
                        continuation.finish()
                        return
                    }
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as LLMError {
                    continuation.finish(throwing: error)
                } catch let error as Keychain.KeychainError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: LLMError.network(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func testKey() async throws -> String {
        do {
            let request = try await authorizedRequest(path: "key", method: "GET")
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
            guard (200..<300).contains(response.statusCode) else {
                throw LLMError.httpStatus(response.statusCode, Self.errorMessage(data))
            }
            let result = try JSONDecoder().decode(KeyResponse.self, from: data)
            let label = result.data.label ?? "Key"
            let usage = result.data.usage.map { String(format: "$%.2f", $0) } ?? "usage unavailable"
            return "OK — \(label) / \(usage)"
        } catch let error as LLMError { throw error }
        catch let error as Keychain.KeychainError { throw error }
        catch { throw LLMError.network(error) }
    }

    private func authorizedRequest(path: String, method: String, opensSettings: Bool = true) async throws -> URLRequest {
        guard let key = try readAPIKey(), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if opensSettings { await MainActor.run { AppSettings.shared.apiKeyRequired = true } }
            if credits { throw LLMError.creditsSetup("Connect with CookThisApp in Settings to use AI Credits.") }
            throw LLMError.missingAPIKey
        }
        var request = URLRequest(url: (credits ? Self.creditsURL : Self.openRouterURL).appendingPathComponent(path), timeoutInterval: credits ? 660 : 60)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("Capture", forHTTPHeaderField: "X-Title")
        return request
    }

    func balance() async throws -> String {
        let request = try await authorizedRequest(path: "key", method: "GET")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw LLMError.invalidResponse }
        guard response.statusCode == 200 else {
            throw await creditsError(Self.errorDetail(data), status: response.statusCode)
        }
        return try JSONDecoder().decode(CreditsBalance.self, from: data).data.balance_usd
    }

    private func creditsError(_ detail: ErrorEnvelope.Detail?, status: Int, opensSettings: Bool = true) async -> LLMError {
        switch detail?.code {
        case "invalid_token":
            await MainActor.run {
                AppSettings.shared.creditsBalance = nil
                if opensSettings { AppSettings.shared.apiKeyRequired = true }
            }
            return .creditsSetup("Reconnect with CookThisApp in Settings to continue.")
        case "insufficient_credits":
            await MainActor.run {
                AppSettings.shared.creditsBalance = "0"
                if opensSettings { AppSettings.shared.apiKeyRequired = true }
            }
            return .creditsSetup("Your AI Credits balance is too low. Choose Buy more in Settings.")
        case "input_too_large":
            return .credits("This request is too large. Try a smaller capture or start a new chat.")
        case "feature_not_found", "unsupported_parameters":
            return .credits("This AI Credits feature needs a compatible model configured on CookThisApp.")
        default:
            return .credits("CookThisApp AI Credits request failed (HTTP \(status), \(detail?.code ?? "unexpected_response")).")
        }
    }

    private struct CreditsAnswer: Decodable { let text: String }
    private struct CreditsBalance: Decodable {
        struct Details: Decodable { let balance_usd: String }
        let data: Details
    }

    private static func errorDetail(_ data: Data) -> ErrorEnvelope.Detail? {
        (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error
    }

    private static func errorMessage(_ data: Data) -> String? {
        (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error.message
    }
    private struct ErrorEnvelope: Decodable { struct Detail: Decodable { let message: String?; let code: String? }; let error: Detail }
    private struct KeyResponse: Decodable {
        struct Details: Decodable { let label: String?; let usage: Double? }
        let data: Details
    }
    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct Tool: Decodable {
                    struct Function: Decodable { let name: String?; let arguments: String? }
                    let index: Int; let id: String?; let function: Function?
                }
                let content: String?; let toolCalls: [Tool]?
                enum CodingKeys: String, CodingKey { case content; case toolCalls = "tool_calls" }
            }
            let delta: Delta?; let finishReason: String?
            enum CodingKeys: String, CodingKey { case delta; case finishReason = "finish_reason" }
        }
        let choices: [Choice]?; let usage: ChatUsage?; let error: ErrorEnvelope.Detail?
    }
}
