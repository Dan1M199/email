import SwiftUI
import UIKit

// MARK: - Swipe pill

/// One action revealed behind a swiped row (C4.2).
struct SwipePill: Identifiable {
    let id: String
    let title: String
    let icon: Glyph
    let fill: Color
    let foreground: Color
    /// The row slides out when this action commits from a full swipe.
    let removesRow: Bool
    let action: () -> Void
}

// MARK: - SwipeRow

/// Custom swipe row (D1: not `List.swipeActions`, so the pills can be rounded and the card flat).
/// - Short swipe (≥ 25% of the width) rests open on the revealed pills.
/// - Full swipe (≥ 55%) arms the outermost action with a `.selection` tick; releasing runs it.
///   Dragging back under 55% disarms it (another tick).
/// - Only one row rests open at a time: `isOpen` turns false when another row opens.
struct SwipeRow<Content: View>: View {
    let id: String
    /// Revealed by swiping right. The first pill is the full-swipe action.
    var leading: [SwipePill] = []
    /// Revealed by swiping left. The last pill (outermost) is the full-swipe action.
    var trailing: [SwipePill] = []
    /// True while this row rests open; the owner sets it false to close the row.
    @Binding var isOpen: Bool
    var isEnabled = true
    /// Components gallery only: start revealed by this fraction of the row width (negative = swiped left).
    var previewReveal: CGFloat = 0
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat?
    @State private var dragStart: CGFloat = 0
    @State private var isDragging = false
    @State private var width: CGFloat = 0
    @State private var isArmed = false
    @State private var isExiting = false

    /// The card's horizontal offset; starts at `previewReveal` until the row is first touched.
    private var offset: CGFloat {
        get { dragOffset ?? previewReveal * width }
        nonmutating set { dragOffset = newValue }
    }

    var body: some View {
        content()
            .overlay {
                // While open, a tap on the card closes it instead of opening the message.
                if offset != 0 && !isDragging {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { close() }
                        .accessibilityHidden(true)
                }
            }
            .offset(x: offset)
            .opacity(isExiting && reduceMotion ? 0 : 1)
            .background { pills }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(
                HorizontalPanGesture(
                    isEnabled: isEnabled && !isExiting,
                    onBegan: began,
                    onChanged: changed,
                    onEnded: ended
                )
            )
            .sensoryFeedback(.selection, trigger: isArmed)
            .onChange(of: isOpen) { _, open in
                if !open && offset != 0 && !isDragging && !isExiting { close() }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled && offset != 0 { close() }
            }
    }

    // MARK: Pills

    private var side: [SwipePill] { offset > 0 ? leading : trailing }
    private var fullPill: SwipePill? { offset > 0 ? leading.first : trailing.last }
    private var revealsFromLeading: Bool { offset > 0 }

    /// Armed when past the commit threshold. The gallery has no live drag, so it derives it from width.
    private var showsArmed: Bool {
        isArmed || isExiting || (dragOffset == nil && abs(previewReveal) >= DS.Swipe.commitFraction && fullPill != nil)
    }

    @ViewBuilder
    private var pills: some View {
        let revealed = max(abs(offset) - DS.Swipe.pillGap, 0)
        if revealed > 0, !side.isEmpty {
            Group {
                if showsArmed, let pill = fullPill {
                    // Armed: the full-swipe action's fill runs the whole row width behind the card.
                    pillView(pill, width: width, edgeAligned: true, armed: true)
                        .frame(maxWidth: .infinity, alignment: revealsFromLeading ? .leading : .trailing)
                } else {
                    let count = CGFloat(side.count)
                    let each = (revealed - (count - 1) * DS.Swipe.pillGap) / count
                    HStack(spacing: DS.Swipe.pillGap) {
                        ForEach(side) { pill in
                            pillView(pill, width: max(each, 0), edgeAligned: side.count == 1, armed: false)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: revealsFromLeading ? .leading : .trailing)
                }
            }
            .animation(DS.Motion.resolve(DS.Motion.quick, reduceMotion: reduceMotion), value: showsArmed)
            .accessibilityHidden(true)
        }
    }

    /// A capsule in the action's fill: icon (22) + label (Bitter ExtraBold 15), gap 8.
    /// A lone or armed pill pins its content 20 pt from the edge it was revealed from;
    /// pills sharing the space center theirs. The label hides under 80 pt or when it doesn't fit.
    private func pillView(_ pill: SwipePill, width: CGFloat, edgeAligned: Bool, armed: Bool) -> some View {
        let icon = GlyphView(pill.icon, size: DS.Icon.bar, pmSize: DS.Icon.barAction)
            .contentTransition(.symbolEffect(.replace))
            .scaleEffect(armed && !reduceMotion ? DS.Swipe.armedIconScale : 1)
        let content = ViewThatFits(in: .horizontal) {
            if width >= DS.Swipe.labelMinWidth {
                HStack(spacing: DS.Space.rowGap) {
                    icon
                    Text(pill.title)
                        .textStyle(DS.TextStyle.body.weight(.extraBold))
                        .lineLimit(1)
                }
            }
            icon
        }
        return Button {
            run(pill)
        } label: {
            content
                .foregroundStyle(pill.foreground)
                .padding(.horizontal, edgeAligned ? DS.Swipe.contentInset : DS.Space.rowGap)
                .frame(width: width, alignment: edgeAligned ? (revealsFromLeading ? .leading : .trailing) : .center)
                .frame(maxHeight: .infinity)
                .background(pill.fill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: Gesture

    private var commitDistance: CGFloat { width * DS.Swipe.commitFraction }
    private var revealDistance: CGFloat { width * DS.Swipe.revealFraction }

    private func openWidth(for pills: [SwipePill]) -> CGFloat {
        CGFloat(pills.count) * DS.Swipe.pillWidth + CGFloat(pills.count) * DS.Swipe.pillGap
    }

    private func began() {
        isDragging = true
        dragStart = offset
        isOpen = true
    }

    private func changed(_ translation: CGFloat) {
        var proposed = dragStart + translation
        if proposed > 0 && leading.isEmpty { proposed = 0 }
        if proposed < 0 && trailing.isEmpty { proposed = 0 }
        // The card follows the finger 1:1, but never fully leaves the screen while held.
        offset = min(max(proposed, -width), width)
        let armed = abs(offset) >= commitDistance && fullPill != nil
        if armed != isArmed { isArmed = armed }
    }

    private func ended(velocity: CGFloat, cancelled: Bool) {
        isDragging = false
        if isArmed, !cancelled, let pill = fullPill {
            run(pill)
            return
        }
        isArmed = false
        let movingOpen = offset == 0 || (velocity == 0 ? true : (velocity < 0) == (offset < 0))
        if !cancelled && abs(offset) >= revealDistance && movingOpen {
            settle(offset > 0 ? openWidth(for: leading) : -openWidth(for: trailing))
        } else {
            close()
        }
    }

    // MARK: Actions

    private func settle(_ target: CGFloat) {
        withAnimation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion)) {
            offset = target
        }
        if target == 0, isOpen { isOpen = false }
    }

    private func close() {
        isArmed = false
        settle(0)
    }

    /// Removing actions slide the row out first, then run (the list closes the gap);
    /// in-place actions spring the row back and run right away.
    private func run(_ pill: SwipePill) {
        isArmed = false
        guard pill.removesRow else {
            close()
            pill.action()
            return
        }
        isExiting = true
        let exitX = (offset >= 0 ? 1 : -1) * (width + DS.Space.screenH)
        let exit = reduceMotion ? DS.Motion.reduced : DS.Motion.standard
        withAnimation(exit) {
            if !reduceMotion { offset = exitX }
        } completion: {
            pill.action()
            if isOpen { isOpen = false }
            // If the row is still here (the action didn't remove it), bring it back.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                isExiting = false
                withAnimation(DS.Motion.standard) { offset = 0 }
            }
        }
    }
}

// MARK: - Horizontal pan

/// A pan that only begins on mostly-horizontal movement. The enclosing scroll view waits for it
/// to fail, so vertical scrolls start immediately and horizontal swipes never scroll the list.
struct HorizontalPanGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    var onBegan: () -> Void
    var onChanged: (CGFloat) -> Void
    var onEnded: (_ velocity: CGFloat, _ cancelled: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began:
            onBegan()
            onChanged(translation)
        case .changed:
            onChanged(translation)
        case .ended:
            onEnded(recognizer.velocity(in: recognizer.view).x, false)
        case .cancelled, .failed:
            onEnded(0, true)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.2
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer.view is UIScrollView && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}
