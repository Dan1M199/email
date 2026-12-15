import SwiftUI

public enum WidgetDestination: String {
    case unread = "papermail://unread"
    case ask = "papermail://ask"

    public var url: URL { URL(string: rawValue)! }
}

public enum MailboxSnapshot {
    public static let kind = "PaperMailbox"
    private static let key = "mailbox.unread"

    public static var unread: Int? {
        get { Envelope.defaults?.object(forKey: key) as? Int }
        set { Envelope.defaults?.set(newValue, forKey: key) }
    }
}

// TODO(spec): No mailbox mockup yet. Illustration dimensions are in a 160 × 136 artboard.
private extension DS {
    enum Postbox {
        static let board = CGSize(width: 160, height: 136)
        static let body = CGSize(width: 126, height: 82)
        static let opening = CGSize(width: 72, height: 70)
        static let post = CGSize(width: 22, height: 46)
        static let letter = CGSize(width: opening.width - Space.inner, height: 34)
        static let flag = CGSize(width: 25, height: 17)
        static let arm = CGSize(width: 7, height: 48)
        static let pivot: CGFloat = 14
        static let lip = CGSize(width: 88, height: 9)
        static let postCenter = CGPoint(x: 88, y: 113)
        static let bodyCenter = CGPoint(x: 80, y: 64)
        static let openingCenter = CGPoint(x: 59, y: 65)
        static let lipCenter = CGPoint(x: 48, y: 104)
        static let hinge = CGPoint(x: 119, y: 52)
        static let flapInset: CGFloat = 3
        static let flapDepth: CGFloat = 23
        static let foldRadius: CGFloat = 5

        // Leave more of each flap visible when the box is nearly empty.
        // As it fills, compress the stack so it never rises above the arch.
        static func rise(for depth: Int) -> CGFloat {
            let travel = opening.height - letter.height - Space.tight
            let steps = CGFloat(max(1, depth - 1))
            let fullness = steps / CGFloat(layers.count - 1)
            return travel * pow(fullness, 0.75) / steps
        }

        static let mint = Color.tintGreen.mix(with: Color.onFernwood, by: 0.4)
        static let sky = Color.tintBlue.mix(with: Color.onFernwood, by: 0.4)
        static let layers: [(threshold: Int, tilt: Double, paper: SwiftUI.Color)] = [
            (1, 0, Color.onFernwood),
            (2, -5, Color.oatChai),
            (3, 2, mint),
            (5, -1, Color.onFernwood),
            (8, -4, sky),
            (13, 2, Color.oatChai),
            (21, -2, mint),
            (34, 3, sky),
            (55, -2, Color.onFernwood)
        ]
    }
}

public struct MailboxFace: View {
    private typealias Art = DS.Postbox
    private let unread: Int?
    public init(unread: Int?) { self.unread = unread }

    public var body: some View {
        HStack(spacing: DS.Space.inner) {
            VStack(alignment: .leading, spacing: DS.Space.tight) {
                Text("Mailbox").textStyle(.label)
                if let unread, unread > 0 {
                    Text(unread.formatted()).textStyle(.displayXL)
                        .contentTransition(.numericText(value: Double(unread)))
                    Text("unread").textStyle(.bodyStrong)
                } else {
                    Text(unread == nil ? "Open Paper Mail" : "All read").textStyle(.titleS)
                        .lineLimit(2)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(DS.Color.onOatChai)
            .frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { proxy in
                let scale = min(proxy.size.width / Art.board.width, proxy.size.height / Art.board.height)
                illustration
                    .frame(width: Art.board.width, height: Art.board.height)
                    .scaleEffect(scale)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            .aspectRatio(Art.board.width / Art.board.height, contentMode: .fit)
            .frame(maxWidth: Art.board.width, maxHeight: Art.board.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var illustration: some View {
        let count = unread ?? 0
        let depth = Art.layers.prefix { $0.threshold <= count }.count
        let rise = Art.rise(for: depth)
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(width: Art.board.width, height: Art.board.height)
            Capsule().fill(DS.Color.fernwood)
                .frame(width: Art.post.width, height: Art.post.height).position(Art.postCenter)
            arch.fill(DS.Color.primary)
                .frame(width: Art.body.width, height: Art.body.height).position(Art.bodyCenter)
            arch.fill(DS.Color.fernwood)
                .frame(width: Art.opening.width, height: Art.opening.height)
                .overlay {
                    ZStack {
                        ForEach(0..<depth, id: \.self) { index in
                            letter(index)
                                .rotationEffect(.degrees(Art.layers[index].tilt))
                                .offset(y: -CGFloat(index) * rise)
                                .zIndex(-Double(index))
                                .transition(.offset(y: DS.Space.inner).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .clipShape(arch.inset(by: DS.Border.emphasis).offset(y: DS.Border.emphasis))
                }
                .position(Art.openingCenter)
            Capsule().fill(DS.Color.primaryDeep)
                .frame(width: Art.lip.width, height: Art.lip.height).position(Art.lipCenter)
            ZStack(alignment: .topLeading) {
                Capsule().fill(DS.Color.pop).frame(width: Art.arm.width, height: Art.arm.height)
                RoundedRectangle(cornerRadius: DS.Widget.envelopeRadius, style: .continuous)
                    .fill(DS.Color.pop).frame(width: Art.flag.width, height: Art.flag.height)
            }
            .frame(width: Art.arm.width, height: Art.arm.height, alignment: .topLeading)
            .rotationEffect(.degrees(count > 0 ? 0 : 180), anchor: .bottom)
            .position(x: Art.hinge.x, y: Art.hinge.y - Art.arm.height / 2)
            Circle().fill(DS.Color.onPrimary)
                .frame(width: Art.pivot, height: Art.pivot).position(Art.hinge)
        }
        .accessibilityHidden(true)
    }

    private var arch: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: Art.opening.width / 2,
                               bottomLeadingRadius: DS.Widget.envelopeRadius,
                               bottomTrailingRadius: DS.Widget.envelopeRadius,
                               topTrailingRadius: Art.opening.width / 2, style: .continuous)
    }

    private func letter(_ index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Widget.envelopeRadius, style: .continuous)
        return shape.inset(by: DS.Border.hairline / 2).fill(Art.layers[index].paper)
            .overlay {
                if index == 0 { folds }
            }
            .overlay(shape.strokeBorder(DS.Color.fernwood, lineWidth: DS.Border.hairline))
            .frame(width: Art.letter.width, height: Art.letter.height)
    }

    private var folds: some View {
        let w = Art.letter.width, h = Art.letter.height
        let inset = Art.flapInset
        let right = CGPoint(x: w - inset, y: inset)
        return Path { path in
            path.move(to: CGPoint(x: inset, y: inset))
            path.addArc(tangent1End: CGPoint(x: w / 2, y: Art.flapDepth),
                        tangent2End: right, radius: Art.foldRadius)
            path.addLine(to: right)
            path.move(to: CGPoint(x: inset, y: h - inset))
            path.addLine(to: CGPoint(x: w / 3, y: h / 2))
            path.move(to: CGPoint(x: w - inset, y: h - inset))
            path.addLine(to: CGPoint(x: w - w / 3, y: h / 2))
        }
        .stroke(DS.Color.fernwood, style: StrokeStyle(lineWidth: DS.Border.hairline, lineCap: .round))
    }
}
