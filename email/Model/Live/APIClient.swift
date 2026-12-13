import Foundation

// MARK: - Wire types (backend/app/schemas.py)

struct AccountDTO: Codable, Hashable {
    let id: String
    let provider: String
    let email: String
    let label: String
    var nickname: String?
    let status: String
    let lastSyncAt: Date?
}

struct AddressDTO: Codable, Hashable {
    let name: String
    let email: String
}

/// SPEC A3 classification. Null until M5 runs the classifier.
struct ClassificationDTO: Codable, Hashable {
    var category: String?
    var priority: String?
    var needsAction: String?
    var summary: String?
}

struct MessageDTO: Codable, Hashable {
    let id: String
    let accountId: String
    let provider: String
    let threadId: String
    let fromName: String
    let fromEmail: String
    let to: [AddressDTO]
    let cc: [AddressDTO]
    let subject: String
    let snippet: String
    let receivedAt: Date
    var isRead: Bool
    var isPinned: Bool
    let hasAttachments: Bool
    var snoozedUntil: Date?
    let hasListUnsubscribe: Bool
    /// False for mail read from another folder (Sent, Archive, a label…). Missing in older cache rows.
    var inInbox: Bool?
    let classification: ClassificationDTO?
}

struct SyncDTO: Decodable {
    let cursor: Int
    let hasMore: Bool
    let accounts: [AccountDTO]
    let messages: [MessageDTO]
    let removed: [String]
}

struct TokenDTO: Decodable {
    let token: String
    let expiresAt: Date
}

struct ConnectDTO: Decodable {
    let authUrl: String
    let callbackScheme: String
}

struct BodyDTO: Codable {
    let html: String?
    let text: String?
}

// MARK: - Errors

struct APIError: LocalizedError {
    enum Kind: Equatable {
        /// The phone has no internet connection.
        case offline
        /// The internet works but the backend didn't answer: a wrong address, a stopped server or an
        /// expired tunnel (C13). Handled like offline (actions wait in the outbox), worded differently.
        case unreachable
        /// Session expired or revoked; the app signs out.
        case unauthorized
        /// The mail account's grant was revoked; it needs signing in again.
        case needsReauth
        case server(Int)
        case decoding

        /// No answer from the backend, whatever the reason: queue and retry later.
        var isNoConnection: Bool { self == .offline || self == .unreachable }
    }

    let kind: Kind
    let message: String

    var errorDescription: String? { message }
}

// MARK: - Client

/// REST + JSON to the backend (SPEC A2). The app never talks to Gmail directly and never holds
/// provider tokens or the Anthropic key.
struct APIClient {
    let baseURL: URL
    let token: String?
    var onUnauthorized: () -> Void = {}

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(text)"))
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// Python's isoformat: with or without fractional seconds, "Z" or an offset.
    private static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    func get<Response: Decodable>(_ path: String, query: [String: String] = [:], timeout: TimeInterval = 30) async throws -> Response {
        try await decode(send(request("GET", path, query: query, timeout: timeout)))
    }

    func post<Response: Decodable>(_ path: String, body: some Encodable, timeout: TimeInterval = 30) async throws -> Response {
        try await decode(send(request("POST", path, body: body, timeout: timeout)))
    }

    /// For endpoints that answer 204.
    func send(_ method: String, _ path: String, timeout: TimeInterval = 30) async throws {
        _ = try await send(request(method, path, timeout: timeout))
    }

    func post(_ path: String, body: some Encodable) async throws {
        _ = try await send(request("POST", path, body: body, timeout: 30))
    }

    func patch<Response: Decodable>(_ path: String, body: some Encodable) async throws -> Response {
        try await decode(send(request("PATCH", path, body: body, timeout: 30)))
    }

    func delete<Response: Decodable>(_ path: String) async throws -> Response {
        try await decode(send(request("DELETE", path, timeout: 30)))
    }

    // MARK: Plumbing

    private struct Empty: Encodable {}

    private func request(
        _ method: String,
        _ path: String,
        query: [String: String] = [:],
        body: (some Encodable)? = Empty?.none,
        timeout: TimeInterval
    ) throws -> URLRequest {
        var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw APIError(kind: .server(0), message: "Bad server address") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// URLError codes that mean the phone itself has no connection; any other failure to connect means
    /// the internet works and the backend didn't answer.
    private static let noInternet: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive,
    ]

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError where !Self.noInternet.contains(error.code) {
            throw APIError(kind: .unreachable, message: "Can't reach the server")
        } catch {
            throw APIError(kind: .offline, message: "You're offline")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            return data
        case 521, 523, 530:
            // Cloudflare answered for a backend that isn't there (tunnel or origin down).
            throw APIError(kind: .unreachable, message: "Can't reach the server")
        case 401:
            onUnauthorized()
            throw APIError(kind: .unauthorized, message: Self.detail(data) ?? "Sign in again")
        case 409 where Self.detail(data) == "needs_reauth":
            throw APIError(kind: .needsReauth, message: "This account needs you to sign in again")
        default:
            throw APIError(kind: .server(status), message: Self.detail(data) ?? "The server had a problem (\(status))")
        }
    }

    private func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError(kind: .decoding, message: "The server sent something unexpected")
        }
    }

    /// FastAPI errors look like {"detail": "..."}.
    private static func detail(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["detail"] as? String
    }
}
