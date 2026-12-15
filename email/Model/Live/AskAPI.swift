import Foundation

/// Scope is fixed at submission. Date boundaries use the phone's calendar and time zone.
struct AskRequest: Encodable {
    let question: String
    let previous: String
    let cloudAi: Bool
    let tz = TimeZone.current.identifier
    let accounts: [String]
    let categories: [String]
    let show: [String]
    var after: Date?
    var before: Date?

    init(question: String, previous: String?, filter: FilterState, cloudAI: Bool) {
        cloudAi = cloudAI
        self.question = question
        self.previous = previous ?? ""
        accounts = Array(filter.accounts)
        categories = filter.categories.map(\.rawValue)
        show = filter.show.map(\.rawValue)
        let calendar = Calendar.current
        let now = Date.now
        let interval: DateInterval?
        switch filter.date {
        case .any: interval = nil
        case .today: interval = calendar.dateInterval(of: .day, for: now)
        case .yesterday:
            interval = calendar.dateInterval(of: .day, for: calendar.date(byAdding: .day, value: -1, to: now) ?? now)
        case .week: interval = calendar.dateInterval(of: .weekOfYear, for: now)
        case .month: interval = calendar.dateInterval(of: .month, for: now)
        case .older:
            before = calendar.dateInterval(of: .month, for: now)?.start
            return
        }
        after = interval?.start
        before = interval?.end
    }
}

struct AskResult: Decodable {
    struct Source: Decodable {
        let messageId: String
        let quote: String
    }
    struct Item: Decodable {
        let messageId: String
        let amount: String
    }
    let kind: String
    let matches: [String]
    let sources: [Source]?
    let answer: String?
    let explanation: String?
    let items: [Item]?
    let notice: String?

    func turn(for question: String, store: MailStore) -> AskTurn {
        let hits = store.messages(inOrder: matches).map(\.id)
        let ids = sources?.map(\.messageId) ?? []
        let response: AskTurn.Response
        if kind == "answer", let answer, let explanation, !ids.isEmpty,
           ids.allSatisfy(hits.contains), let first = store.mail(id: ids[0]) {
            let name = store.accountName(id: first.accountID)
            let date = first.receivedAt.formatted(date: .abbreviated, time: .omitted)
            var details: [String: String] = [:]
            for source in sources ?? [] { details[source.messageId] = source.quote }
            for item in items ?? [] { details[item.messageId] = item.amount }
            response = .answer(AskQA(question: question, answer: answer, explanation: explanation,
                                    sourceIDs: ids, sourceMeta: "\(name) · \(date)",
                                    action: .init(label: "Open email", type: .open),
                                    matchingIDs: hits, evidence: details))
        } else if kind == "results", !hits.isEmpty {
            response = .results(title: hits.count == 1 ? "1 email" : "\(hits.count) emails", mailIDs: hits)
        } else {
            response = .notFound(closestIDs: Array(hits.prefix(3)))
        }
        return AskTurn(question: question, response: response, notice: notice)
    }
}

extension APIClient {
    /// Only final events contain verified answers. Source previews are search progress.
    @MainActor
    func ask(_ body: AskRequest, onSources: ([String]) -> Void) async throws -> AskResult {
        var request = URLRequest(url: baseURL.appending(path: "/v1/ask"), timeoutInterval: 40)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try Self.encoder.encode(body)
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 401 { onUnauthorized() }
        guard status == 200 else { throw URLError(.badServerResponse) }
        var event = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.hasPrefix("event: ") { event = String(line.dropFirst(7)) }
            guard line.hasPrefix("data: ") else { continue }
            let data = Data(line.dropFirst(6).utf8)
            switch event {
            case "sources":
                struct Candidates: Decodable { let ids: [String] }
                onSources(try Self.decoder.decode(Candidates.self, from: data).ids)
            case "final": return try Self.decoder.decode(AskResult.self, from: data)
            case "error": throw URLError(.badServerResponse)
            default: continue
            }
        }
        throw URLError(.cannotParseResponse)
    }
}
