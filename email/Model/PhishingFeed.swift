import Foundation

/// One public bulk download for all accounts. No sender, URL or lookup term leaves the device.
actor PhishingFeed {
    static let shared = PhishingFeed()
    private let source = URL(string: "https://raw.githubusercontent.com/phishdestroy/destroylist/main/dns/active_domains.json")!
    private let file = URL.cachesDirectory.appending(path: "phishdestroy-active-v1.json")
    private let day: TimeInterval = 86_400
    private var entries: Set<String> = []
    private var loadedAt = Date.distantPast
    private var retryAfter = Date.distantPast
    private var refresh: Task<Void, Never>?

    nonisolated static func parse(_ data: Data) -> Set<String>? {
        guard data.count <= 16_000_000,
              let rows = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        let valid = Set(rows.filter { row in
            row.utf8.count <= 253 && row.contains(".") &&
            row.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }
        })
        return valid.count >= 1000 ? valid : nil
    }

    func domains() async -> Set<String> {
        if loadedAt == .distantPast, let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let date = attrs.contentModificationDate, date <= Date(), -date.timeIntervalSinceNow < 7 * day,
           let data = try? Data(contentsOf: file), let cached = Self.parse(data) {
            entries = cached
            loadedAt = date
        }
        if -loadedAt.timeIntervalSinceNow >= day, Date() >= retryAfter, refresh == nil {
            refresh = Task { await download() }
        }
        if -loadedAt.timeIntervalSinceNow >= 7 * day { await refresh?.value }
        return -loadedAt.timeIntervalSinceNow < 7 * day ? entries : []
    }

    private func download() async {
        defer { refresh = nil }
        retryAfter = Date().addingTimeInterval(3600)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: source, timeoutInterval: 15)
        guard let (temp, response) = try? await session.download(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.url == source,
              let size = try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_000_000,
              let data = try? Data(contentsOf: temp), let verified = Self.parse(data) else { return }
        entries = verified
        loadedAt = Date()
        try? data.write(to: file, options: .atomic)
    }
}
