import SwiftUI

struct AskField: View {
    @Binding var input: String
    let focus: FocusState<Bool>.Binding
    let question: Bool
    let busy: Bool
    let mic: () -> Void
    let send: () -> Void

    var body: some View {
        let filled = !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: DS.Space.tight) {
            if filled { microphone }
            TextField(text: $input) {
                Text("Ask or search…").foregroundStyle(DS.Color.muted)
            }
            .font(DS.TextStyle.bodyL.font)
            .foregroundStyle(DS.Color.ink)
            .focused(focus)
            .submitLabel(question ? .send : .search)
            .onSubmit(send)
            if filled {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: DS.Icon.small, weight: .bold))
                        .foregroundStyle(DS.Color.onPrimary)
                        .frame(width: DS.Size.buttonXS, height: DS.Size.buttonXS)
                        .background(busy ? DS.Color.muted : DS.Color.primary, in: Circle())
                        .frame(width: DS.Size.minHit, height: DS.Size.minHit)
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(question ? "Submit question" : "Search inbox")
                .disabled(busy)
            } else {
                microphone
            }
        }
        .padding(.leading, filled ? DS.Space.tight : DS.Space.screenH)
        .padding(.trailing, DS.Space.tight)
        .frame(height: DS.Size.fieldAsk)
        .background(DS.Color.card, in: Capsule())
        .overlay { Capsule().strokeBorder(DS.Color.primary, lineWidth: DS.Border.emphasis) }
    }

    private var microphone: some View {
        Button(action: mic) {
            Image(systemName: "mic")
                .font(.system(size: DS.Icon.small, weight: .semibold))
                .foregroundStyle(DS.Color.softInk)
                .frame(width: DS.Size.buttonXS, height: DS.Size.buttonXS)
                .background(DS.Color.soft, in: Circle())
                .frame(width: DS.Size.minHit, height: DS.Size.minHit)
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Voice input")
    }
}

struct AskCompletionMenu: View {
    let options: [AskCompletion]
    let choose: (AskCompletion) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                if option != options.first {
                    Rectangle().fill(DS.Color.line).frame(height: DS.Border.hairline)
                }
                Button { choose(option) } label: {
                    let row = description(option)
                    HStack(spacing: DS.Space.inner) {
                        Image(systemName: row.icon)
                            .font(.system(size: DS.Icon.small, weight: .semibold))
                            .foregroundStyle(DS.Color.link)
                            .frame(width: DS.Icon.buttonIcon)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(row.title).textStyle(DS.TextStyle.label.weight(.bold))
                                .foregroundStyle(DS.Color.ink).lineLimit(1)
                            if let detail = row.detail {
                                Text(detail).textStyle(.caption)
                                    .foregroundStyle(DS.Color.muted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if case .fill = option {
                            Image(systemName: "arrow.up.left")
                                .font(.system(size: DS.Icon.label, weight: .semibold))
                                .foregroundStyle(DS.Color.muted)
                        }
                    }
                    .padding(.vertical, DS.Space.rowGap)
                    .frame(minHeight: DS.Size.minHit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(.horizontal, DS.Space.screenH)
        .padding(.vertical, DS.Space.tight)
        .background(DS.Color.card, in: .ds(DS.Radius.r22))
        .overlay { RoundedRectangle.ds(DS.Radius.r22).strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    private func description(_ option: AskCompletion) -> (icon: String, title: String, detail: String?) {
        switch option {
        case .sender(let name, let address): ("person", "Filter by sender · " + name, address)
        case .subject(let term): ("text.alignleft", "Subject contains “" + term + "”", nil)
        case .search(let term): ("magnifyingglass", "Search inbox for “" + term + "”", nil)
        case .fill(let prompt): ("sparkles", prompt.trimmingCharacters(in: .whitespaces), nil)
        }
    }
}
