import SwiftUI
import UIKit

// MARK: - State 1: the fields card

struct ComposeFieldsCard: View {
    @Bindable var model: ComposeModel
    var focus: FocusState<ComposeModel.Field?>.Binding
    let namespace: Namespace.ID

    @Environment(MailStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            row("From") { fromChip }
            rule
            recipientRow("To", field: .to)
            if model.showsRecipientHint && !model.canSend {
                hint(model.draft.hasValidRecipient ? "Write a message or attach a file" : "Add a recipient")
            }
            rule
            if model.showsRecipientRow(.cc) {
                recipientRow("Cc", field: .cc)
                rule
            }
            if model.showsRecipientRow(.bcc) {
                recipientRow("Bcc", field: .bcc)
                rule
            }
            row("Subject") {
                TextField("", text: $model.draft.subject)
                    .textStyle(DS.Compose.fieldText)
                    .foregroundStyle(DS.Color.ink)
                    .frame(minHeight: DS.Size.minHit)
                    .focused(focus, equals: .subject)
                    .submitLabel(.next)
                    .onSubmit { model.editor.focus() }
                    .accessibilityLabel("Subject")
            }
        }
        .background {
            let shape = RoundedRectangle(cornerRadius: DS.Compose.fieldsRadius, style: .continuous)
            shape.fill(DS.Color.card)
                .overlay { shape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                .matchedGeometryEffect(id: "fields", in: namespace)
        }
        .onChange(of: model.draft.subject) { model.subjectChanged() }
    }

    private var rule: some View {
        Rectangle().fill(DS.Color.line).frame(height: DS.Compose.rule)
    }

    private func row(_ label: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 0) {
            Text(label)
                .textStyle(DS.Compose.fieldLabel)
                .foregroundStyle(DS.Color.muted)
                .frame(width: DS.Compose.labelWidth, alignment: .leading)
                .accessibilityHidden(true)
            content()
        }
        .padding(.horizontal, DS.Compose.rowPadH)
        .frame(minHeight: DS.Compose.rowMinHeight)
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .textStyle(DS.Compose.hint)
            .foregroundStyle(DS.Color.swipeDelete)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, DS.Compose.rowPadH + DS.Compose.labelWidth)
            .padding(.bottom, DS.Compose.rowPadV)
            .transition(.opacity)
    }

    private func recipientRow(_ label: LocalizedStringKey, field: ComposeModel.Field) -> some View {
        VStack(spacing: 0) {
            row(label) {
                RecipientTokens(model: model, field: field, focus: focus)
                    .padding(.vertical, DS.Compose.rowPadV)
                if field == .to {
                    addFieldButton("Cc", field: .cc)
                    addFieldButton("Bcc", field: .bcc)
                }
            }
            if model.invalidFields.contains(field) {
                hint("Check this address")
            }
        }
    }

    @ViewBuilder
    private func addFieldButton(_ title: LocalizedStringKey, field: ComposeModel.Field) -> some View {
        if !model.showsRecipientRow(field) {
            Button {
                focus.wrappedValue = nil
                withAnimation(DS.Compose.animation(reduceMotion: reduceMotion)) {
                    model.commitAllTyping()
                    model.activeField = field
                }
            } label: {
                Text(title)
                    .textStyle(DS.Compose.chipText)
                    .foregroundStyle(DS.Color.link)
                    .frame(minWidth: DS.Size.minHit, minHeight: DS.Size.minHit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(field == .cc ? "Add Cc" : "Add Bcc")
            .transition(.opacity)
        }
    }

    // MARK: From

    private var fromChip: some View {
        let sender = model.sender
        return Menu {
            ForEach(store.connectedAccounts) { account in
                Button {
                    model.setFrom(account)
                } label: {
                    Text(account.name)
                    Text(account.email)
                }
            }
        } label: {
            HStack(spacing: DS.Space.s4) {
                AccountBadge(account: sender?.kind ?? .gmail, diameter: DS.Compose.fromChipBadge)
                Text(sender.map { "\($0.kind.name) · \($0.email)" } ?? "Choose an account")
                    .textStyle(DS.Compose.chipText)
                    .foregroundStyle(DS.Color.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: DS.Icon.inlineChevron, weight: .heavy))
                    .foregroundStyle(DS.Color.ink)
            }
            .padding(.leading, DS.Space.s4)
            .padding(.trailing, DS.Space.s12)
            .frame(height: DS.Compose.fromChipHeight)
            .overlay(Capsule().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
            .frame(minHeight: DS.Size.minHit)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("From \(sender?.email ?? "no account")")
        .accessibilityHint("Choose the account to send from")
    }
}

// MARK: - Recipient tokens

private struct RecipientTokens: View {
    @Bindable var model: ComposeModel
    let field: ComposeModel.Field
    var focus: FocusState<ComposeModel.Field?>.Binding

    var body: some View {
        TokenFlowLayout(spacing: DS.Compose.tokenGap) {
            ForEach(model.recipients(field)) { recipient in
                RecipientToken(
                    recipient: recipient,
                    isSelected: model.selectedToken == recipient.id,
                    onTap: {
                        model.selectedToken = model.selectedToken == recipient.id ? nil : recipient.id
                        model.activeField = field
                    },
                    onEdit: {
                        model.edit(recipient, in: field)
                        model.activeField = field
                    },
                    onRemove: { model.remove(recipient) }
                )
            }
            BackspaceField(
                text: Binding(get: { model.typing[field] ?? "" }, set: { model.typed($0, in: field) }),
                onReturn: {
                    let text = model.typing[field] ?? ""
                    if text.isEmpty {
                        model.activeField = nil
                        focus.wrappedValue = .subject
                    } else {
                        model.commit(text, in: field)
                    }
                },
                onEmptyBackspace: { model.backspaceInEmpty(field) },
                isFocused: model.activeField == field,
                onBegin: {
                    model.activeField = field
                    model.fieldsExpanded = true
                },
                onEnd: {
                    if model.activeField == field { model.activeField = nil }
                    model.commitAllTyping()
                }
            )
            .frame(minWidth: DS.Size.minHit, maxWidth: .infinity)
            .frame(height: DS.Compose.tokenHeight)
            .accessibilityLabel(field == .to ? "To" : field == .cc ? "Cc" : "Bcc")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RecipientToken: View {
    let recipient: Recipient
    let isSelected: Bool
    let onTap: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: DS.Space.s4) {
                Avatar(initials: recipient.initials, email: recipient.email, diameter: DS.Compose.tokenAvatar,
                       initialsSize: DS.Compose.tokenInitials)
                Text(recipient.displayName)
                    .textStyle(DS.Compose.chipText)
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? DS.Color.onPrimary : DS.Color.softInk)
            .padding(.leading, DS.Compose.tokenPadLeading)
            .padding(.trailing, DS.Compose.tokenPadTrailing)
            .frame(height: DS.Compose.tokenHeight)
            .background(isSelected ? DS.Color.primary : DS.Color.soft, in: Capsule())
            .overlay {
                if !recipient.isValid {
                    Capsule().strokeBorder(DS.Color.swipeDelete, lineWidth: DS.Border.hairline)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .contextMenu {
            Button { UIPasteboard.general.string = recipient.email } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button(action: onEdit) { Label("Edit", pm: .compose) }
            Button(role: .destructive, action: onRemove) { Label("Remove", pm: .delete) }
        }
        .accessibilityLabel(recipient.isValid ? recipient.headerValue : "\(recipient.email), check this address")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Remove", onRemove)
    }
}

/// A text field that reports Backspace when it's already empty (to select, then remove, the last token).
private struct BackspaceField: UIViewRepresentable {
    @Binding var text: String
    let onReturn: () -> Void
    let onEmptyBackspace: () -> Void
    /// SwiftUI focus doesn't reach a wrapped UITextField reliably, so the model says who has the keyboard.
    let isFocused: Bool
    let onBegin: () -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> Field {
        let field = Field()
        if let font = UIFont(name: DS.Compose.fieldText.face.rawValue, size: DS.Compose.fieldText.size) {
            field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
            field.adjustsFontForContentSizeCategory = true
        }
        field.textColor = UIColor(DS.Color.ink)
        field.tintColor = UIColor(DS.Color.primary)
        field.keyboardType = .emailAddress
        field.textContentType = .emailAddress
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .next
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        if field.text != text { field.text = text }
        field.onEmptyBackspace = onEmptyBackspace
        context.coordinator.parent = self
        let coordinator = context.coordinator
        if isFocused, !field.isFirstResponder {
            DispatchQueue.main.async { if coordinator.parent.isFocused, field.window != nil { field.becomeFirstResponder() } }
        } else if !isFocused, field.isFirstResponder {
            DispatchQueue.main.async { if !coordinator.parent.isFocused { field.resignFirstResponder() } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Field: UITextField {
        var onEmptyBackspace: (() -> Void)?

        override func deleteBackward() {
            if (text ?? "").isEmpty { onEmptyBackspace?() }
            super.deleteBackward()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: BackspaceField
        init(parent: BackspaceField) { self.parent = parent }

        @objc func changed(_ field: UITextField) { parent.text = field.text ?? "" }

        func textFieldDidBeginEditing(_ textField: UITextField) { parent.onBegin() }
        func textFieldDidEndEditing(_ textField: UITextField) { parent.onEnd() }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onReturn()
            return false
        }
    }
}

// MARK: - Suggestions

struct ComposeSuggestions: View {
    let model: ComposeModel
    let field: ComposeModel.Field
    let items: [Recipient]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s8) {
            Text("Suggestions")
                .textStyle(DS.Compose.suggestionsLabel)
                .foregroundStyle(DS.Color.muted)
                .padding(.leading, DS.Compose.rowPadH)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.email) { index, suggestion in
                    if index > 0 {
                        Rectangle().fill(DS.Color.line).frame(height: DS.Compose.rule)
                            .padding(.leading, DS.Compose.rowPadH + DS.Compose.labelWidth)
                    }
                    Button { model.pick(suggestion, for: field) } label: {
                        HStack(spacing: DS.Compose.suggestionGap) {
                            Avatar(initials: suggestion.initials, email: suggestion.email, diameter: DS.Compose.suggestionAvatar,
                                   initialsSize: DS.Compose.suggestionInitials)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(suggestion.displayName)
                                    .textStyle(DS.Compose.suggestionName)
                                    .foregroundStyle(DS.Color.ink)
                                Text(suggestion.email)
                                    .textStyle(DS.Compose.suggestionAddress)
                                    .foregroundStyle(DS.Color.muted)
                            }
                            .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, DS.Compose.rowPadH)
                        .frame(minHeight: DS.Compose.suggestionRow)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("\(suggestion.displayName), \(suggestion.email)")
                    .accessibilityHint("Adds this recipient")
                }
            }
            .background(DS.Color.card, in: .ds(DS.Compose.fieldsRadius))
            .overlay(RoundedRectangle(cornerRadius: DS.Compose.fieldsRadius, style: .continuous).strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline))
        }
    }
}

// MARK: - State 2: the summary pill

struct ComposeSummaryPill: View {
    let model: ComposeModel
    let namespace: Namespace.ID
    let onTap: () -> Void

    var body: some View {
        let people = model.draft.toList + model.draft.ccList + model.draft.bccList
        Button(action: onTap) {
            HStack(spacing: DS.Space.s12) {
                avatars(people)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title(people))
                        .textStyle(DS.Compose.pillTitle)
                        .foregroundStyle(DS.Color.ink)
                    Text(model.draft.subject.isEmpty ? "No subject" : model.draft.subject)
                        .textStyle(DS.Compose.pillSubject)
                        .foregroundStyle(DS.Color.muted)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: DS.Icon.label, weight: .bold))
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: DS.Compose.pillChevron, height: DS.Compose.pillChevron)
                    .background(DS.Color.sunkenSoft, in: Circle())
            }
            .padding(.horizontal, DS.Compose.pillPad)
            .frame(minHeight: DS.Compose.pillHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: DS.Compose.pillRadius, style: .continuous)
                shape.fill(DS.Color.card)
                    .overlay { shape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
                    .matchedGeometryEffect(id: "fields", in: namespace)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("\(title(people)), \(model.draft.subject)")
        .accessibilityHint("Shows the recipients and subject")
    }

    private func title(_ people: [Recipient]) -> String {
        guard let first = people.first else { return "No recipients" }
        let field = !model.draft.toList.isEmpty ? "To" : (model.draft.ccList.isEmpty ? "Bcc" : "Cc")
        return people.count == 1 ? "\(field) \(first.displayName)" : "\(field) \(first.firstName) + \(people.count - 1)"
    }

    @ViewBuilder
    private func avatars(_ people: [Recipient]) -> some View {
        if people.isEmpty {
            Avatar(initials: "?", diameter: DS.Compose.pillAvatar, initialsSize: DS.Compose.pillInitials)
        } else {
            HStack(spacing: DS.Compose.pillAvatarOverlap) {
                ForEach(people.prefix(DS.Compose.pillAvatarMax)) { person in
                    Avatar(initials: person.initials, email: person.email, diameter: DS.Compose.pillAvatar,
                           initialsSize: DS.Compose.pillInitials)
                        .overlay(Circle().strokeBorder(DS.Color.card, lineWidth: DS.Border.emphasis))
                }
            }
        }
    }
}

// MARK: - Flow layout

/// Tokens wrap onto new lines; the text field takes what's left of the last line.
struct TokenFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(width: width, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        for row in rows {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Item { let index: Int; let x: CGFloat; let size: CGSize }
    private struct Row { var items: [Item] = []; var y: CGFloat = 0; var height: CGFloat = 0; var width: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows = [Row()]
        var x: CGFloat = 0
        for index in subviews.indices {
            let isLast = index == subviews.count - 1
            var size = subviews[index].sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                let y = rows[rows.count - 1].y + rows[rows.count - 1].height + spacing
                rows.append(Row(y: y))
                x = 0
            }
            if isLast { size.width = max(size.width, width - x) }
            rows[rows.count - 1].items.append(Item(index: index, x: x, size: size))
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            x += size.width + spacing
            rows[rows.count - 1].width = x - spacing
        }
        return rows
    }
}
