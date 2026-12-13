import SwiftUI

extension DS {
    enum Letter {
        static let sendCardWidth: CGFloat = 480
        static let progressHeight = Space.s12
        static let flightHeight: CGFloat = 72
        static let frameInterval = 1.0 / 60
        static let stillFrame: CGFloat = 0.39
        static let badge: CGFloat = 22
        static let seal: CGFloat = 12
        static let badgeOffset = Space.s8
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

/// Paper folds, seals, and follows a curved path into the postbox. The very
/// last frame is still undoable. Only the provider response confirms delivery.
struct SendFlight: View {
    let progress: CGFloat

    var body: some View {
        Canvas { context, size in
            DS.Letter.drawFlight(in: &context, size: size, progress: progress)
        }
        .frame(height: DS.Letter.flightHeight)
        .accessibilityHidden(true)
    }
}

extension DS.Letter {
    /// Artwork coordinates use a 72 pt high canvas and stretch only the flight path.
    static func drawFlight(in context: inout GraphicsContext, size: CGSize, progress: CGFloat) {
        guard size.width >= 88 else { return }
        func phase(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            let t = min(1, max(0, (progress - start) / (end - start)))
            return t * t * (3 - 2 * t)
        }
        func polygon(_ points: [CGPoint]) -> Path {
            Path { p in p.addLines(points); p.closeSubpath() }
        }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius, style: .continuous)
        }
        let fold = phase(0.11, 0.24)
        let seal = phase(0.24, 0.36)
        let fly = phase(0.36, 0.94)
        let mailbox = size.width - 42
        let distance = mailbox - 21
        let arc = 4 * fly * (1 - fly)
        var trail = Path()
        trail.move(to: CGPoint(x: 21, y: 44))
        trail.addQuadCurve(to: CGPoint(x: mailbox, y: 44), control: CGPoint(x: 21 + distance / 2, y: -6))
        context.stroke(trail, with: .color(DS.Color.muted.opacity(0.55)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 6]))
        context.fill(box(mailbox + 16, 48, 7, 22, 2), with: .color(DS.Color.onOatChai))
        context.fill(box(mailbox - 4, 27, 28, 33, 10), with: .color(DS.Color.ink))

        var paper = context
        paper.translateBy(x: 21 + distance * fly, y: 44 - 25 * arc - 6 * (1 - fold))
        paper.rotate(by: .degrees(Double(arc * (2 * fly - 1) * 52)))
        let scale = 1 - 0.62 * phase(0.75, 0.94)
        paper.scaleBy(x: scale, y: scale)
        let sheet = box(-18, -21 + 10 * fold, 36, 42 - 20 * fold, 4)
        paper.fill(sheet, with: .color(DS.Color.oatChai))
        paper.stroke(sheet, with: .color(DS.Color.onOatChai), lineWidth: 1)
        var ink = paper
        ink.opacity = 1 - fold
        for y: CGFloat in [-10, -4, 2] {
            ink.fill(box(-11, y, y == 2 ? 13 : 22, 2, 1), with: .color(DS.Color.onOatChai))
        }
        var pocket = paper
        pocket.opacity = min(1, fold * 2)
        pocket.fill(box(-18, 11 - 22 * fold, 36, 22 * fold, 3), with: .color(DS.Color.primary))
        pocket.fill(polygon([CGPoint(x: -17, y: -10), CGPoint(x: 17, y: -10),
                             CGPoint(x: 0, y: -21 + seal * 25)]), with: .color(DS.Color.oatChai))
        pocket.opacity *= seal
        pocket.fill(Path(ellipseIn: CGRect(x: -3, y: -1, width: 6, height: 6)), with: .color(DS.Color.pop))

        context.fill(box(mailbox + 3, 26, 39, 35, 9), with: .color(DS.Color.fernwood))
        context.fill(box(mailbox + 3, 26, 39, 11, 5), with: .color(DS.Color.primary))
        var flag = context
        flag.translateBy(x: mailbox + 18, y: 43)
        flag.rotate(by: .degrees(Double(-70 * (1 - phase(0.91, 0.99)))))
        flag.fill(box(-1.5, -25, 3, 26, 1), with: .color(DS.Color.onFernwood))
        flag.fill(box(-1.5, -28, 14, 10, 2), with: .color(DS.Color.pop))
    }
}
