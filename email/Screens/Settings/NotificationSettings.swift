import SwiftUI
import UserNotifications

struct NotificationSettings: View {
    @Environment(MailStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var push = PushNotifications.shared
    @State private var adding = false
    @State private var address = ""

    private func systemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
    }

    var body: some View {
        @Bindable var push = push
        if push.status == .denied {
            SettingsGroup(label: "Notifications are off for Paper Mail") {
                SettingsRow(title: "Open Settings", action: systemSettings) { PMIconView(.bell) }
            }
        } else if push.status == .notDetermined {
            SettingsGroup(label: "Alerts") {
                SettingsRow(title: "Turn on alerts", action: {
                    if push.preferences.level == "off" { push.preferences.level = "priority" }
                    Task { await push.request() }
                }) { PMIconView(.bell) }
            }
        }
        if let notice = push.notice { Text(notice).textStyle(.caption).foregroundStyle(DS.Color.muted) }
        choices("Notify me about", ["priority", "all", "off"], $push.preferences.level) {
            NotificationLevel(rawValue: $0)?.title ?? "Off"
        }
        SettingsGroup(label: "Accounts") {
            ForEach(store.connectedAccounts) { account in
                Toggle(isOn: Binding(get: { !push.preferences.disabledAccounts.contains(account.id) }, set: { enabled in
                    var disabled = push.preferences.disabledAccounts.filter { $0 != account.id }
                    if !enabled { disabled.append(account.id) }
                    push.preferences.disabledAccounts = disabled
                })) {
                    HStack(spacing: DS.Space.inner) {
                        AccountBadge(account: account.kind, diameter: DS.Size.avatarChip)
                        Text(account.name).textStyle(.bodyStrong)
                    }
                }
                .alertToggle()
            }
        }
        SettingsGroup(label: "VIPs") {
            Toggle("Always notify", isOn: $push.preferences.vipEnabled).alertToggle()
            ForEach(push.preferences.vips, id: \.self) { email in
                HStack {
                    Text(email).textStyle(.body).lineLimit(1)
                    Spacer()
                    Button("Remove") { push.preferences.vips.removeAll { $0 == email } }
                        .foregroundStyle(DS.Color.link).frame(minHeight: DS.Size.minHit)
                }
                .padding(.horizontal, DS.Space.inner)
            }
            SettingsRow(title: "Add VIP", showsChevron: false, action: { address = ""; adding = true }) {
                PMIconView(.vip)
            }
        }
        .alert("Add VIP", isPresented: $adding) {
            TextField("Email address", text: $address).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") { push.preferences.vips.append(normalized) }
                .disabled(!Recipient.isValidAddress(normalized) || push.preferences.vips.contains(normalized))
        }
        SettingsGroup(label: "Focus") {
            Toggle("Time Sensitive for urgent mail", isOn: $push.preferences.timeSensitive).alertToggle()
            Text("Urgent mail can break through Focus.").textStyle(.caption).foregroundStyle(DS.Color.muted)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, DS.Space.inner)
            SettingsRow(title: "Use Focus to set quiet hours", action: systemSettings) { EmptyView() }
        }
        choices("App icon badge", ["needs", "unread", "off"], $push.preferences.badge) {
            ["needs": "Needs you count", "unread": "Unread count"][$0] ?? "Off"
        }
        #if DEBUG
        SettingsGroup(label: "Developer") {
            Menu("Send test notification…") {
                ForEach(MailAlert.allCases, id: \.self) { kind in
                    Button(kind.rawValue) { Task { await push.test(kind) } }
                }
            }
            .frame(maxWidth: .infinity, minHeight: DS.Size.minHit).foregroundStyle(DS.Color.link)
        }
        #endif
    }

    private var normalized: String { address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    private func choices(_ title: LocalizedStringKey, _ items: [String], _ selection: Binding<String>,
                         label: @escaping (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.rowGap) {
            GroupLabel(title: title).padding(.leading, DS.Space.s16)
            FlowChips(options: items, selection: selection, title: label)
        }
    }
}

private extension View {
    func alertToggle() -> some View {
        textStyle(.bodyStrong).tint(DS.Color.primary)
            .padding(.horizontal, DS.Space.inner).frame(minHeight: DS.Size.buttonL)
    }
}
