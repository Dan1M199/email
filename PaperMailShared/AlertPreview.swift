import SwiftUI
import UserNotifications

/// The content extension and its in-app debug preview use the same view.
public struct AlertPreview: View {
    private let envelope: Envelope
    private let avatar: Data?
    private let date: Date
    private let open: (Int) -> Void
    private let dismiss: () -> Void
    @State private var sending: Int?
    @State private var sent = false
    @State private var failed = false

    public init(envelope: Envelope, avatar: Data?, date: Date, open: @escaping (Int) -> Void, dismiss: @escaping () -> Void) {
        self.envelope = envelope
        self.avatar = avatar
        self.date = date
        self.open = open
        self.dismiss = dismiss
    }

    private var mail: AlertMail { envelope.mail }

    public var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            HStack(spacing: DS.Space.rowGap) {
                Group {
                    if let avatar, let image = UIImage(data: avatar) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Circle().fill(DS.Color.avatarTint(for: mail.email))
                            .overlay { Text(mail.initials).font(DS.Font.initials(DS.Message.pillInitials)).foregroundStyle(DS.Color.onTint) }
                    }
                }
                .frame(width: DS.Alert.avatar, height: DS.Alert.avatar)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 0) {
                    Text(mail.sender).textStyle(.bodyStrong).lineLimit(1)
                    HStack(spacing: 0) {
                        if envelope.kind != .newsletter {
                            Text(mail.others == 0 ? "To you · " : "To you and \(mail.others) \(mail.others == 1 ? "other" : "others") · ")
                        }
                        if abs(date.timeIntervalSinceNow) < 60 { Text("now") }
                        else { Text(date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))) }
                    }
                    .textStyle(DS.TextStyle.caption.weight(.semibold)).foregroundStyle(DS.Color.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(mail.account).textStyle(.micro).foregroundStyle(DS.Color.muted).lineLimit(1)
                    .padding(.horizontal, DS.Space.inner).padding(.vertical, DS.Space.tight)
                    .overlay { Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
            }
            Text(mail.subject).textStyle(DS.Alert.subject).fixedSize(horizontal: false, vertical: true)
            if envelope.kind == .newsletter {
                Text(mail.reason.isEmpty ? mail.summary : mail.reason)
                    .textStyle(.body).foregroundStyle(DS.Color.softInk).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(DS.Alert.summaryPadding)
                    .background(DS.Color.soft, in: .ds(DS.Radius.r22))
            } else if mail.priority || envelope.kind == .needsReply {
                VStack(alignment: .leading, spacing: DS.Space.rowGap) {
                    HStack(spacing: DS.Space.rowGap) {
                        PMIconView(.sparkle, size: DS.Icon.label)
                        Text("Summary").textStyle(.cardTitle)
                    }
                    Text(mail.summary).textStyle(DS.Alert.body).fixedSize(horizontal: false, vertical: true)
                    if !mail.replies.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: DS.Space.rowGap) { buttons }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: DS.Space.rowGap) { buttons }
                        }
                    }
                    if failed { Text("Couldn’t send. Open Paper Mail to try again.").textStyle(.caption) }
                }
                .foregroundStyle(DS.Color.onPrimary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(DS.Alert.summaryPadding)
                .background(DS.Color.primary, in: .ds(DS.Radius.r22))
            }
            if !mail.preview.isEmpty {
                Text(String(mail.preview.prefix(600))).textStyle(DS.Alert.body).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(DS.Color.ink)
        .padding(DS.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.bg, in: .ds(DS.Radius.r28))
    }

    @ViewBuilder private var buttons: some View {
        ForEach(Array(mail.replies.prefix(2).enumerated()), id: \.offset) { index, text in
            Button {
                guard sending == nil else { return }
                guard envelope.sample || Keychain.read("unlocked") != nil else { open(index); return }
                sending = index
                failed = false
                Task {
                    do {
                        if !envelope.sample { try await envelope.reply(text) }
                        sent = true
                        try? await Task.sleep(for: .milliseconds(800))
                        dismiss()
                    } catch {
                        failed = true
                        sending = nil
                    }
                }
            } label: {
                HStack(spacing: DS.Space.tight) {
                    if sending == index && sent { Image(systemName: "checkmark"); Text("Sent") }
                    else if sending == index { ProgressView() }
                    else { Text(text) }
                }
                .textStyle(DS.TextStyle.label.weight(.extraBold))
                .foregroundStyle(index == 0 ? DS.Color.primaryDeep : DS.Color.onPrimary)
                .padding(.horizontal, DS.Space.inner).frame(minHeight: DS.Alert.replyHeight)
                .background(index == 0 ? DS.Color.onPrimary : DS.Color.onPrimarySoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(sending != nil)
        }
    }
}
