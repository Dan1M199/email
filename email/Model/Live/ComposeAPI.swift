import Foundation

/// Compose's calls to the backend (C7): send, provider drafts, recent correspondents and Write with AI.
/// Nothing here talks to Gmail, Outlook, iCloud or Anthropic directly (A2, A3).
struct ComposeAPI {
    let api: APIClient

    nonisolated struct AttachmentBody: Encodable, Sendable {
        let filename: String
        let contentType: String
        let data: String
        var contentId: String?
    }

    struct Message: Encodable {
        let accountId: String
        var draftId: String?
        let to: [String]
        let cc: [String]
        let bcc: [String]
        let subject: String
        let body: String
        let html: String?
        let attachments: [AttachmentBody]
        let replyToId: String?
    }

    struct Contact: Decodable, Hashable {
        let name: String
        let email: String
        let score: Double
    }

    enum AIError: LocalizedError, Equatable {
        case notConfigured
        case failed

        var errorDescription: String? {
            switch self {
            case .notConfigured: "AI isn't set up yet"
            case .failed: "Couldn't write that. Try again."
            }
        }
    }

    struct DraftRequest: Encodable {
        let prompt: String
        let tone: String
        let fromAccount: String
        let recipients: [String]
        let subject: String
        let threadMessageIds: [String]
        let existingBody: String
        var refine: String?
        var previousDraft: String?
    }

    // MARK: Calls

    func send(_ message: Message) async throws {
        struct Response: Decodable { let id: String }
        let _: Response = try await api.post("/v1/messages/send", body: message, timeout: 120)
    }

    /// Saves to the provider's Drafts; returns the draft's (possibly new) ID.
    func saveDraft(_ message: Message) async throws -> String {
        struct Response: Decodable { let draftId: String }
        let data = try await raw("PUT", "/v1/drafts", body: message, timeout: 120)
        return try APIClient.decoder.decode(Response.self, from: data).draftId
    }

    func deleteDraft(accountID: String, draftID: String) async throws {
        _ = try await raw("DELETE", "/v1/drafts/\(accountID)", query: ["draft_id": draftID], body: Optional<Message>.none)
    }

    func recentContacts(limit: Int = 100) async throws -> [Contact] {
        try await api.get("/v1/contacts/recent", query: ["limit": String(limit)])
    }

    /// The draft's text as Claude writes it, piece by piece (server-sent events).
    func streamDraft(_ request: DraftRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var urlRequest = try makeRequest("POST", "/v1/compose/draft", query: [:], body: request, timeout: 60)
                    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 503 {
                        continuation.finish(throwing: AIError.notConfigured)
                        return
                    }
                    if status == 401 { api.onUnauthorized() }
                    guard (200..<300).contains(status) else {
                        continuation.finish(throwing: AIError.failed)
                        return
                    }
                    var event = ""
                    for try await line in bytes.lines {
                        if line.hasPrefix("event: ") {
                            event = String(line.dropFirst(7))
                        } else if line.hasPrefix("data: ") {
                            let payload = Data(line.dropFirst(6).utf8)
                            let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
                            switch event {
                            case "delta": if let text = object?["text"] as? String { continuation.yield(text) }
                            case "error":
                                continuation.finish(throwing: AIError.failed)
                                return
                            case "done":
                                continuation.finish()
                                return
                            default: break
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let error as AIError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: AIError.failed)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Plumbing (PUT and DELETE with a query, which APIClient doesn't offer)

    private func makeRequest(
        _ method: String, _ path: String, query: [String: String], body: (some Encodable)?, timeout: TimeInterval
    ) throws -> URLRequest {
        var components = URLComponents(url: api.baseURL.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components?.url else { throw APIError(kind: .server(0), message: "Bad server address") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = api.token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try APIClient.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func raw(
        _ method: String, _ path: String, query: [String: String] = [:], body: (some Encodable)?, timeout: TimeInterval = 30
    ) async throws -> Data {
        let request = try makeRequest(method, path, query: query, body: body, timeout: timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost {
            throw APIError(kind: .offline, message: "You're offline")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError(kind: .offline, message: "Can't reach the server")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
        switch status {
        case 200..<300: return data
        case 401:
            api.onUnauthorized()
            throw APIError(kind: .unauthorized, message: detail ?? "Sign in again")
        case 409 where detail == "needs_reauth":
            throw APIError(kind: .needsReauth, message: "This account needs you to sign in again")
        default:
            throw APIError(kind: .server(status), message: detail ?? "The server had a problem (\(status))")
        }
    }
}
