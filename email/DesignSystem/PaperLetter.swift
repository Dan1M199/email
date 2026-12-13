import SwiftUI

extension DS {
    enum Letter {
        static let badge: CGFloat = 18
        static let seal: CGFloat = 10
        static let badgeOffset = Space.s4
        static let size: CGFloat = 32
        static let capsuleHeight = Size.minHit
        static let refreshSpace = capsuleHeight + Space.s8
        static let bounce = Animation.spring(response: 0.35, dampingFraction: 0.65).delay(0.28)
        static let peek: CGFloat = 0.82
        static let tilt = 7.0

        // Artwork on a 32-point grid. The note slides behind the envelope pocket.
        static func draw(in context: inout GraphicsContext, lift: CGFloat, delivered: Bool) {
            let pocket = CGRect(x: 1, y: 13, width: 30, height: 18)
            let back = Path(roundedRect: pocket, cornerRadius: 4, style: .continuous)
            context.fill(back, with: .color(Color.fernwood))
            context.clip(to: Path(CGRect(x: 0, y: 0, width: size, height: pocket.maxY)))
            let y = 23 - 22 * lift
            let paper = Path(roundedRect: CGRect(x: 5, y: y, width: 22, height: 16),
                             cornerRadius: 3, style: .continuous)
            context.fill(paper, with: .color(Color.oatChai))
            let pen = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
            var mark = Path()
            if delivered {
                mark.move(to: CGPoint(x: 12, y: y + 7))
                mark.addLine(to: CGPoint(x: 15, y: y + 10))
                mark.addLine(to: CGPoint(x: 21, y: y + 4))
            } else {
                for x: CGFloat in [12, 20] {
                    mark.move(to: CGPoint(x: x, y: y + 5))
                    mark.addLine(to: CGPoint(x: x, y: y + 6))
                }
                mark.move(to: CGPoint(x: 14, y: y + 9))
                mark.addQuadCurve(to: CGPoint(x: 18, y: y + 9), control: CGPoint(x: 16, y: y + 12))
            }
            context.stroke(mark, with: .color(Color.onOatChai), style: pen)

            context.clip(to: back)
            var front = Path()
            front.move(to: CGPoint(x: 1, y: 14))
            front.addLine(to: CGPoint(x: 14, y: 22))
            front.addQuadCurve(to: CGPoint(x: 18, y: 22), control: CGPoint(x: 16, y: 23.5))
            front.addLine(to: CGPoint(x: 31, y: 14))
            front.addLine(to: CGPoint(x: 31, y: 31))
            front.addLine(to: CGPoint(x: 1, y: 31))
            front.closeSubpath()
            context.fill(front, with: .color(Color.primary))
            var folds = Path()
            for side: CGFloat in [-1, 1] {
                folds.move(to: CGPoint(x: 16 + side * 5, y: 21))
                folds.addLine(to: CGPoint(x: 16 + side * 15, y: 29))
            }
            context.stroke(folds, with: .color(Color.onPrimarySoft), style: pen)
        }
    }
}

/// The badge occupies the corner of the avatar, keeping the text column steady on read/unread.
struct UnreadBadge: View {
    let selected: Bool

    var body: some View {
        Image(systemName: "envelope.fill")
            .font(.system(size: DS.Letter.seal, weight: .semibold))
            .foregroundStyle(DS.Color.onPrimary)
            .frame(width: DS.Letter.badge, height: DS.Letter.badge)
            .background(DS.Color.primary, in: Circle())
            .padding(DS.Border.emphasis)
            .background(selected ? DS.Color.soft : DS.Color.card, in: Circle())
            .offset(x: DS.Letter.badgeOffset, y: -DS.Letter.badgeOffset)
            .accessibilityHidden(true)
    }
}

struct PaperLetter: View, Animatable {
    var lift: CGFloat
    let delivered: Bool

    var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    var body: some View {
        Canvas { context, _ in
            DS.Letter.draw(in: &context, lift: min(max(lift, 0), 1), delivered: delivered)
        }
        .frame(width: DS.Letter.size, height: DS.Letter.size)
        .accessibilityHidden(true)
    }
}
