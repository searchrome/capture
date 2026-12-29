import AppKit
import CryptoKit
import Network
import Security

@MainActor
final class CreditsAuthorization {
    private let origin = URL(string: "https://cookthisapp.com")!
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var acceptedCallback = false

    func connect(slug: String) async throws -> String {
        let state = try randomValue()
        let verifier = try randomValue()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let (callbacks, events) = AsyncThrowingStream<(String, URL), Error>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(900))
            events.finish(throwing: LLMError.credits("The connection timed out. Connect again to continue."))
        }
        defer {
            timeout.cancel()
            listener.cancel()
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
        }
        listener.stateUpdateHandler = { [weak listener] status in
            MainActor.assumeIsolated {
                switch status {
                case .ready:
                    guard let port = listener?.port, let redirect = self.redirect(port) else {
                        events.finish(throwing: LLMError.credits("Could not start the browser connection."))
                        return
                    }
                    var url = URLComponents(url: self.origin.appendingPathComponent("ai-credits/connect"),
                                            resolvingAgainstBaseURL: false)!
                    url.queryItems = [
                        .init(name: "app", value: slug), .init(name: "redirect_uri", value: redirect.absoluteString),
                        .init(name: "state", value: state), .init(name: "code_challenge", value: challenge),
                        .init(name: "code_challenge_method", value: "S256")
                    ]
                    guard let browserURL = url.url, NSWorkspace.shared.open(browserURL) else {
                        events.finish(throwing: LLMError.credits("Could not open the sign-in page."))
                        return
                    }
                case .failed(let error): events.finish(throwing: error)
                default: break
                }
            }
        }
        listener.newConnectionHandler = { [weak listener] connection in
            MainActor.assumeIsolated {
                guard let port = listener?.port, let redirect = self.redirect(port), self.connections.count < 8 else {
                    connection.cancel()
                    return
                }
                self.connections[ObjectIdentifier(connection)] = connection
                connection.start(queue: .main)
                self.receive(connection, bytes: Data(), redirect: redirect, state: state, events: events)
            }
        }
        try Task.checkCancellation()
        listener.start(queue: .main)
        for try await (code, redirect) in callbacks {
            try Task.checkCancellation()
            listener.cancel()
            return try await exchange(code: code, redirect: redirect, slug: slug, verifier: verifier)
        }
        throw CancellationError()
    }

    private func receive(_ connection: NWConnection, bytes: Data, redirect: URL, state: String,
                         events: AsyncThrowingStream<(String, URL), Error>.Continuation) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, ended, error in
            MainActor.assumeIsolated {
                let request = bytes + (data ?? Data())
                guard error == nil, request.count <= 16_384 else { self.close(connection); return }
                if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                    let line = head.components(separatedBy: "\r\n").first ?? ""
                    let parts = line.split(separator: " ")
                    guard parts.count == 3, parts[0] == "GET",
                          let callback = URLComponents(string: String(parts[1])),
                          callback.path == "/callback", callback.scheme == nil, callback.host == nil,
                          callback.queryItems?.filter({ $0.name == "state" }).map(\.value) == [state],
                          !self.acceptedCallback else {
                        self.respond(connection, status: "400 Bad Request", message: "Invalid callback.")
                        return
                    }
                    self.acceptedCallback = true
                    self.respond(connection, status: "200 OK", message: "Return to Capture.")
                    let query = callback.queryItems ?? []
                    let codes = query.filter { $0.name == "code" }
                    if query.contains(where: { $0.name == "error" }) {
                        let unsupported = query.contains { $0.name == "error_description" && $0.value == "buyer_country_not_supported" }
                        events.finish(throwing: LLMError.credits(
                            unsupported ? "AI Credits are unavailable in your country." : "Connection was not approved."))
                    } else if codes.count == 1,
                              let code = codes.first?.value, !code.isEmpty {
                        events.yield((code, redirect))
                        events.finish()
                    } else {
                        events.finish(throwing: LLMError.credits("CookThisApp did not return a connection code."))
                    }
                } else if !ended {
                    self.receive(connection, bytes: request, redirect: redirect, state: state, events: events)
                } else {
                    self.close(connection)
                }
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, message: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(message.utf8.count)\r\n\r\n\(message)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            MainActor.assumeIsolated { self.close(connection) }
        })
    }

    private func close(_ connection: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(connection))
        connection.cancel()
    }

    private func redirect(_ port: NWEndpoint.Port) -> URL? {
        URL(string: "http://127.0.0.1:\(port.rawValue)/callback")
    }

    private func exchange(code: String, redirect: URL, slug: String, verifier: String) async throws -> String {
        var request = URLRequest(url: LLMClient.creditsURL.appendingPathComponent("oauth/token"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [.init(name: "grant_type", value: "authorization_code"), .init(name: "client_id", value: slug),
                           .init(name: "code", value: code), .init(name: "code_verifier", value: verifier),
                           .init(name: "redirect_uri", value: redirect.absoluteString)]
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        struct Token: Decodable { let access_token: String }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = try? JSONDecoder().decode(Token.self, from: data), !token.access_token.isEmpty else {
            throw LLMError.credits("Could not complete the connection. Please connect again.")
        }
        return token.access_token
    }

    private func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw LLMError.credits("Could not start a secure connection.")
        }
        return base64URL(Data(bytes))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
