import SwiftUI

/// Native reader chrome, outside the sender-controlled email.
struct FraudWarning: View {
    let reason: String

    var body: some View {
        // TODO(spec): Confirm the warning treatment in the message design.
        HStack(spacing: DS.Space.inner) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: DS.Icon.buttonIcon, weight: .semibold))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                Text("Likely fraud").textStyle(.cardTitle)
                ViewThatFits(in: .horizontal) {
                    Text(reason).textStyle(.caption).fixedSize(horizontal: true, vertical: true)
                    Text(reason).textStyle(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(DS.Color.onSwipeDelete)
        .padding(.horizontal, DS.Space.screenH)
        .padding(.vertical, DS.Space.inner)
        .background(DS.Color.swipeDelete, in: .ds(DS.Radius.r22))
        .accessibilityElement(children: .combine)
    }
}
