import Foundation
import UIKit
import UniformTypeIdentifiers

// MARK: - Draft (C7)

/// One email being written: fields, the formatted body, attachments and the quoted original. Saved on the
/// phone 2 s after each change and to the provider's Drafts every 15 s and on close, so closing, a crash or
/// Undo never loses anything.
nonisolated struct ComposeDraft: Codable, Equatable, Identifiable {
    enum Mode: String, Codable { case new, reply, replyAll, forward }

    var id = UUID()
    var mode = Mode.new
    /// The sending account (`ConnectedAccount.id`); empty until Compose picks one.
    var from = ""
    var toList: [Recipient] = []
    var ccList: [Recipient] = []
    var bccList: [Recipient] = []
    /// Cc and Bcc show as their own rows (tapped open, or a reply all with Cc'd people).
    var showsCcBcc = false
    var subject = ""
    /// The body as an archived NSAttributedString (formatting, signature and expanded quote included).
    var bodyArchive: Data?
    /// The body's text without the signature or quote: what "has content" and the AI's context read.
    var plainText = ""
    var attachments: [ComposeAttachment] = []
    var quoted: QuotedOriginal?
    /// The message this replies to or forwards (threading: In-Reply-To, References, Gmail thread).
    var replyToID: String?
    /// The provider's ID for the copy in Drafts; it may change on each save (Outlook, iCloud).
    var providerDraftID: String?
    /// Still being written: reopened by the next tap on Compose (the app was closed mid-draft).
    var isOpen = true
    var updatedAt = Date.now

    var hasContent: Bool {
        !toList.isEmpty || !ccList.isEmpty || !bccList.isEmpty || !attachments.isEmpty
            || !(subject + plainText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var allRecipients: [Recipient] { toList + ccList + bccList }

    /// At least one valid recipient and none invalid (C7 Send enabled).
    var hasValidRecipient: Bool {
        allRecipients.contains(where: \.isValid)
    }

    var canSend: Bool {
        hasValidRecipient && (!plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    // Kept for the older send path in SyncEngine.
    var to: String { toList.map(\.email).joined(separator: ", ") }
    var body: String { plainText }

    static func == (lhs: ComposeDraft, rhs: ComposeDraft) -> Bool {
        lhs.id == rhs.id && lhs.updatedAt == rhs.updatedAt && lhs.isOpen == rhs.isOpen
            && lhs.providerDraftID == rhs.providerDraftID
    }
}

nonisolated struct Recipient: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var email: String

    var isValid: Bool { Self.isValidAddress(email) }

    /// "Priya Shah", or the address when there's no name.
    var displayName: String { name.isEmpty ? email : name }
    var firstName: String { String(displayName.split(separator: " ").first ?? Substring(displayName)) }
    @MainActor var initials: String { SyncEngine.initials(displayName) }

    /// "Priya Shah <priya@x.com>", or the bare address.
    var headerValue: String { name.isEmpty ? email : "\(name) <\(email)>" }

    static func isValidAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."),
              !parts[1].hasPrefix("."), !parts[1].hasSuffix("."), !text.contains(" ") else { return false }
        return true
    }

    /// Reads "Priya <priya@x.com>" or a bare address.
    static func parse(_ text: String) -> Recipient {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let email = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespaces)
            let name = String(trimmed[..<open]).trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            return Recipient(name: name, email: email)
        }
        return Recipient(name: "", email: trimmed)
    }
}

/// A file in the draft. Its bytes live in the draft's folder on the phone (`ComposeDraftStore`).
nonisolated struct ComposeAttachment: Codable, Hashable, Identifiable {
    enum ImageSize: String, Codable, CaseIterable, Identifiable {
        case small, medium, large, actual

        var id: String { rawValue }

        var title: String {
            switch self {
            case .small: "Small"
            case .medium: "Medium"
            case .large: "Large"
            case .actual: "Actual size"
            }
        }

        /// Longest edge in pixels. TODO(spec): C7 names the sizes, not their pixels; these follow Apple Mail.
        var maxPixels: CGFloat? {
            switch self {
            case .small: 640
            case .medium: 1280
            case .large: 2048
            case .actual: nil
            }
        }
    }

    var id = UUID()
    var filename: String
    var contentType: String
    var byteCount: Int
    /// The file's name inside the draft's folder.
    var storedName: String
    var imageSize = ImageSize.medium
    /// What the image will weigh as sent at `imageSize` (JPEG), once measured.
    var sendBytes: Int?

    var isImage: Bool { UTType(mimeType: contentType)?.conforms(to: .image) ?? false }
    var isPDF: Bool { contentType == "application/pdf" }

    /// Bytes as they'll go out.
    var outgoingBytes: Int { isImage ? (sendBytes ?? byteCount) : byteCount }

    /// "PDF", "DOCX"… for the file tile.
    var typeLabel: String {
        let ext = (filename as NSString).pathExtension.uppercased()
        return ext.isEmpty ? "FILE" : String(ext.prefix(4))
    }
}

/// The message a reply or forward is built on, shown collapsed under the signature.
nonisolated struct QuotedOriginal: Codable, Hashable {
    /// "On Tue, Dec 9 at 9:41 AM, Priya Shah <priya@x.com> wrote:" or the forwarded header block.
    var header: String
    var text: String
    var isForward: Bool
    /// Expanded into the body (it's then part of `bodyArchive`).
    var isExpanded = false
}

// MARK: - Store

/// Drafts on the phone: `Application Support/Compose/<draft id>/draft.json` plus each attachment's file.
nonisolated enum ComposeDraftStore {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Compose", directoryHint: .isDirectory)
    }

    static func folder(_ id: UUID) -> URL {
        root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    static func fileURL(_ draftID: UUID, _ attachment: ComposeAttachment) -> URL {
        folder(draftID).appending(path: attachment.storedName)
    }

    static func save(_ draft: ComposeDraft) {
        let folder = folder(draft.id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(draft) else { return }
        try? data.write(to: folder.appending(path: "draft.json"), options: .atomic)
    }

    static func load(_ id: UUID) -> ComposeDraft? {
        guard let data = try? Data(contentsOf: folder(id).appending(path: "draft.json")) else { return nil }
        return try? JSONDecoder().decode(ComposeDraft.self, from: data)
    }

    /// The draft that was still open when the app last closed, if any.
    static func openDraft() -> ComposeDraft? {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders
            .compactMap { UUID(uuidString: $0.lastPathComponent).flatMap(load) }
            .filter { $0.isOpen && $0.hasContent }
            .max { $0.updatedAt < $1.updatedAt }
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Copies a picked file into the draft; returns the attachment.
    static func add(_ data: Data, filename: String, contentType: String, to draftID: UUID) -> ComposeAttachment? {
        let folder = folder(draftID)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stored = UUID().uuidString + "-" + filename.replacingOccurrences(of: "/", with: "-")
        do {
            try data.write(to: folder.appending(path: stored), options: .atomic)
        } catch {
            return nil
        }
        return ComposeAttachment(filename: filename, contentType: contentType, byteCount: data.count, storedName: stored)
    }
}

nonisolated extension ComposeAttachment {
    /// The bytes to send: images become JPEG at the chosen size (HEIC included); other files as they are.
    func outgoingData(draftID: UUID) -> (data: Data, filename: String, contentType: String)? {
        let url = ComposeDraftStore.fileURL(draftID, self)
        guard let original = try? Data(contentsOf: url) else { return nil }
        guard isImage else { return (original, filename, contentType) }
        let isJPEG = contentType == "image/jpeg"
        if imageSize == .actual && isJPEG { return (original, filename, contentType) }
        guard let image = UIImage(data: original) else { return (original, filename, contentType) }
        let resized = imageSize.maxPixels.map { image.scaledDown(maxPixels: $0) } ?? image
        guard let jpeg = resized.jpegData(compressionQuality: 0.8) else { return (original, filename, contentType) }
        let base = (filename as NSString).deletingPathExtension
        return (jpeg, base + ".jpg", "image/jpeg")
    }
}

nonisolated extension UIImage {
    func scaledDown(maxPixels: CGFloat) -> UIImage {
        let pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        let longest = max(pixelSize.width, pixelSize.height)
        guard longest > maxPixels else { return self }
        let ratio = maxPixels / longest
        let target = CGSize(width: (pixelSize.width * ratio).rounded(), height: (pixelSize.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
    }
}

nonisolated extension Int {
    /// "1.2 MB", "640 KB".
    var byteLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file)
    }
}
