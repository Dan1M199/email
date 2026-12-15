import SwiftUI

/// The header expands in the layout above the email. The first swipe opens the paper
/// edge to edge, leaving the next gesture to scroll the original web content (B5, C5).
struct MessageView: View {
    let context: [String]
    private let prefill: String?

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var currentID: String
    /// Set when this screen pops itself, so the missing-message fallback doesn't dismiss twice.
    @State private var isLeaving = false
    private enum Presentation { case standard, details, reading }

    @State private var presentation = Presentation.standard
    @State private var keepFullWidth = false
    private var isExpanded: Bool { presentation == .details }
    private var isReading: Bool { presentation == .reading }
    @State private var safariURL: IdentifiedURL?
    @State private var viewport: CGSize = .zero
    @State private var detailsHeight: CGFloat?
    @State private var warning: (id: String, reason: String)?
    @State private var warningHeight: CGFloat = 0
    private var screenWidth: CGFloat { viewport.width }

    private var availableDetailsHeight: CGFloat {
        let chrome = DS.Message.pillTop + DS.Message.pillHeight + DS.Message.chromeGap + DS.Message.barHeight
        let remaining = max(0, viewport.height - chrome - (warning?.id == currentID ? warningHeight : 0))
        return remaining - min(DS.Message.bodyPreview, remaining / 2)
    }
    /// Tracks the two drags without invalidating the entire view on each frame.
    @State private var scroll = MessageScroll()
    @State private var didPrefill = false
    @State private var pageTick = 0
    @State private var endOfListTick = 0

    /// The folder the list it was opened from shows (Archive in Trash means Restore).
    let folder: FolderRef

    init(startID: String, context: [String], prefill: String?, folder: FolderRef = .inbox) {
        self.folder = folder
        self.context = context
        self.prefill = prefill
        _currentID = State(initialValue: startID)
    }

    private var actions: MailActions {
        MailActions(store: store, undo: toasts, router: router, reduceMotion: reduceMotion, folder: folder)
    }

    var body: some View {
        ZStack {
            DS.Color.bg.ignoresSafeArea()
            if let mail = store.mail(id: currentID) {
                content(mail)
            } else {
                // Removed (from More, the Summary card, or elsewhere): next message, or back (C13).
                Color.clear.onAppear(perform: advanceOrLeave)
            }
        }
        // Measured on the full-screen container, never on content sized from it.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        .fullScreenCover(item: $safariURL) { link in
            SafariView(url: link.url).ignoresSafeArea()
        }
        .sensoryFeedback(.selection, trigger: pageTick)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.5), trigger: endOfListTick)
    }

    private func content(_ mail: Mail) -> some View {
        VStack(spacing: 0) {
            if !isReading {
                pill(mail)
                    .layoutPriority(1)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            if let warning, warning.id == mail.id {
                FraudWarning(reason: warning.reason)
                    .padding(.horizontal, DS.Message.chromeSide)
                    .padding(.top, isReading ? DS.Message.pillTop : 0)
                    .padding(.bottom, DS.Message.chromeGap)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { warningHeight = $0 }
                    .layoutPriority(1)
            }
            paper(mail)
        }
        .overlay(alignment: .bottom) {
            if !isReading && toasts.sendDeadline == nil {
                actionBar(mail)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .accessibilityAction(named: isReading ? "Show message controls" : "Read full screen") {
            setReading(!isReading)
        }
        .accessibilityAction(.escape) {
            if presentation == .standard { leave() } else { setReading(false) }
        }
        .animation(DS.Motion.resolve(DS.Motion.quick, reduceMotion: reduceMotion), value: currentID)
        .onChange(of: mail.id, initial: true) { _, id in
            let preview = FraudCheck.Content(text: mail.snippet, links: [], passwordField: false)
            warning = FraudCheck.reason(name: mail.fromName, address: mail.fromEmail,
                                        subject: mail.subject, content: preview).map { (id, $0) }
        }
        .onAppear { store.setUnread(mail.id, false) }
        .onChange(of: currentID) { _, id in
            presentation = .standard
            detailsHeight = nil
            keepFullWidth = false
            store.setUnread(id, false)
            scroll.awayFromTop = false
        }
        .task {
            // Opened via Reply (long-press menu, Drop, Ask): open the compose sheet once the push settles.
            guard let prefill, !didPrefill else { return }
            didPrefill = true
            try? await Task.sleep(for: .milliseconds(450))
            actions.replyInCompose(to: mail, body: prefill)
        }
    }

    private func paper(_ mail: Mail) -> some View {
        ReaderScroll(
            mail: mail, store: store, width: screenWidth, reading: isReading,
            inset: !isReading && !keepFullWidth && !reduceMotion,
            metrics: scroll, enter: { setReading(true) }, reveal: { setReading(false) },
            leave: leave, open: { safariURL = IdentifiedURL(url: $0) },
            onScan: { reason in
                guard currentID == mail.id else { return }
                warning = reason.map { (mail.id, $0) }
            }
        )
        .id(mail.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background {
            if isReading {
                DS.Color.emailPaper.ignoresSafeArea(edges: colorScheme == .dark ? .bottom : .vertical)
            }
        }
    }

    private func setReading(_ reading: Bool) {
        withAnimation(DS.Motion.resolve(DS.Motion.standard, reduceMotion: reduceMotion)) {
            // Scaling a long page around its top would move the current paragraph off screen.
            keepFullWidth = !reading && scroll.awayFromTop
            presentation = reading ? .reading : .standard
        }
    }

    // MARK: - Header pill

    private func pill(_ mail: Mail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow(mail)
            // Measure at the final width while folded, so the first expansion has
            // one target height and never animates through the maximum height.
            ScrollView {
                details(mail)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
            }
            .id(mail.id)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: isExpanded ? min(detailsHeight ?? 0, availableDetailsHeight) : 0)
            .clipped()
            .opacity(isExpanded ? 1 : 0)
            .allowsHitTesting(isExpanded)
            .accessibilityHidden(!isExpanded)
        }
        .padding(DS.Message.pillPadding)
        .background { pillBackground }
        // Only the pill itself pages; attach before the outer padding so the email never does.
        .gesture(
            HorizontalPanGesture(
                isEnabled: !isExpanded,
                onBegan: {},
                onChanged: { scroll.pillDrag = $0 },
                onEnded: { velocity, cancelled in
                    defer { scroll.pillDrag = 0 }
                    guard !cancelled else { return }
                    // Swipe left: next message; swipe right: previous (D1: header-only paging).
                    if scroll.pillDrag <= -DS.Switcher.cycleDrag || velocity < -500 {
                        page(by: 1)
                    } else if scroll.pillDrag >= DS.Switcher.cycleDrag || velocity > 500 {
                        page(by: -1)
                    }
                }
            )
        )
        .padding(.horizontal, DS.Message.chromeSide)
        .padding(.top, DS.Message.pillTop)
        .padding(.bottom, DS.Message.chromeGap)
    }

    // Keep a single fill and stroke attached to the moving edge, even on a reversed tap.
    private var pillBackground: some View {
        let radius = isExpanded ? DS.Radius.r30 : DS.Message.pillHeight / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return shape.fill(DS.Color.card)
            .overlay { shape.strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    private func headerRow(_ mail: Mail) -> some View {
        HStack(spacing: DS.Message.pillSpacing) {
            Button(action: leave) {
                Image(systemName: "chevron.left")
                    .font(.system(size: DS.Icon.bar, weight: .semibold))
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                    .background(DS.Color.bg, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Back")

            // Anywhere else on the pill expands it.
            Button(action: toggleDetails) {
                HStack(spacing: DS.Message.pillSpacing) {
                    Avatar(
                        initials: mail.initials, email: mail.fromEmail,
                        diameter: DS.Message.pillAvatar, initialsSize: DS.Message.pillInitials
                    )
                    VStack(alignment: .leading, spacing: 0) {
                        Text(mail.fromName)
                            .textStyle(DS.TextStyle.body.weight(.extraBold))
                            .foregroundStyle(DS.Color.ink)
                        if !isExpanded {
                            Text(mail.subject)
                                .textStyle(DS.TextStyle.caption.weight(.medium))
                                .foregroundStyle(DS.Color.muted)
                        }
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.system(size: DS.Icon.button, weight: .bold))
                        .foregroundStyle(DS.Color.ink)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .animation(reduceMotion ? nil : DS.Message.pillMorph, value: isExpanded)
                        .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                        .background(DS.Color.bg, in: Circle())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98))
            .accessibilityLabel("\(mail.fromName), \(mail.subject)")
            .accessibilityHint(isExpanded ? "Double-tap to hide details." : "Double-tap for details.")
            .accessibilityAddTraits(isExpanded ? .isSelected : [])
            .accessibilityAction(named: "Next message") { page(by: 1) }
            .accessibilityAction(named: "Previous message") { page(by: -1) }

            Button {
                router.path.removeAll()
                router.openAsk(focus: true)
            } label: {
                PMIconView(.ask, size: DS.Icon.bar)
                    .foregroundStyle(DS.Color.ink)
                    .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                    .background(DS.Color.bg, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Search mail")
        }
        .frame(minHeight: DS.Message.pillHeight - 2 * DS.Message.pillPadding)
    }

    private func details(_ mail: Mail) -> some View {
        VStack(alignment: .leading, spacing: DS.Message.detailSpacing) {
            Text(mail.subject)
                .textStyle(.messageSubject)
                .foregroundStyle(DS.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            detailRow("From", mail.fromEmail)
            detailRow("To", mail.toLine)
            if let cc = mail.cc {
                detailRow("Cc", cc)
            }
            detailRow("Date", mail.detailDateLabel)
            HStack(spacing: DS.Space.tagGap) {
                if !mail.displayTag.isEmpty {
                    Tag(title: mail.displayTag)
                }
                Tag(title: store.accountName(id: mail.accountID), variant: .outline, logo: mail.account)
            }
            if let summary = mail.summary {
                MessageSummaryCard(mail: mail, summary: summary, collapse: collapseDetails) { reply in
                    collapseDetails()
                    actions.replyInCompose(to: mail, body: reply)
                }
                .padding(.top, DS.Message.summaryGap - DS.Message.detailSpacing)
            }
        }
        .padding(.vertical, DS.Message.detailInsetV)
        .padding(.horizontal, DS.Message.detailInsetH)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func detailRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.rowGap) {
            Text(label)
                .foregroundStyle(DS.Color.muted)
                .frame(width: DS.Message.detailLabelWidth, alignment: .leading)
            Text(value)
                .foregroundStyle(DS.Color.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textStyle(.label)
        .accessibilityElement(children: .combine)
    }

    private func toggleDetails() {
        withAnimation(reduceMotion ? DS.Motion.reduced : DS.Message.pillMorph) {
            presentation = isExpanded ? .standard : .details
        }
    }

    private func collapseDetails() {
        guard isExpanded else { return }
        toggleDetails()
    }

    // MARK: - Action bar

    private func actionBar(_ mail: Mail) -> some View {
        HStack(spacing: DS.Message.barSpacing) {
            if let archive = folder.archiveAction(for: mail) {
                barCircle(archive.icon, label: LocalizedStringKey(archive.title)) { remove(mail, archive) }
            }
            if let delete = folder.deleteAction(for: mail) {
                barCircle(delete.icon, label: LocalizedStringKey(delete.title)) { remove(mail, delete) }
            }
            Button {
                actions.replyInCompose(to: mail)
            } label: {
                HStack(spacing: DS.Space.rowGap) {
                    PMIconView(.reply, size: DS.Icon.barAction)
                    Text("Reply")
                        .textStyle(.bodyStrong)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .foregroundStyle(DS.Color.onPrimary)
                .frame(maxWidth: .infinity, minHeight: DS.Message.barHeight)
                .background(DS.Color.primary, in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Reply")
            Menu {
                MailActionsMenu(mail: mail, context: context, showsOpen: false, onReply: {
                    actions.replyInCompose(to: mail)
                })
                .environment(\.mailFolder, folder)
            } label: {
                barCircleLabel(.pm(.more))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("More")
        }
        .frame(height: DS.Message.barHeight)
        .padding(.horizontal, DS.Message.chromeSide)
    }

    private func barCircle(_ icon: Glyph, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            barCircleLabel(icon)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }

    private func barCircleLabel(_ icon: Glyph) -> some View {
        GlyphView(icon, size: DS.Icon.bar, pmSize: DS.Icon.barAction)
            .foregroundStyle(DS.Color.ink)
            // Archive ⇄ Restore / Not junk / Remove label as you page between folders: a blurred swap.
            .contentTransition(.symbolEffect(.replace))
            .animation(DS.Motion.resolve(DS.Motion.iconSwap, reduceMotion: reduceMotion), value: icon)
            .frame(width: DS.Message.barHeight, height: DS.Message.barHeight)
            .background(DS.Color.card, in: Circle())
            .overlay { Circle().strokeBorder(DS.Color.line, lineWidth: DS.Border.hairline) }
    }

    // MARK: - Actions

    private func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        dismiss()
    }

    /// Archive/Delete go to the next message in the list (C5), or back when the list is done.
    private func remove(_ mail: Mail, _ action: FolderAction) {
        guard action.leavesList else {
            // Archiving starred or sent mail that's also in the inbox: it stays here.
            actions.perform(action, on: [mail.id])
            return
        }
        let next = nextID(after: mail.id, step: 1)
        guard let removed = store.remove(mail.id, as: action.removal) else { return }
        presentation = .standard
        toasts.show(action.verb) {
            store.restore(removed)
            // Bring the restored message back on screen if we're still here.
            if !isLeaving { currentID = removed.mail.id }
        }
        if let next {
            currentID = next
        } else {
            leave()
        }
    }

    private func advanceOrLeave() {
        presentation = .standard
        if let next = nextID(after: currentID, step: 1) {
            currentID = next
        } else {
            leave()
        }
    }

    /// Header swipe: previous/next message in the list it was opened from.
    private func page(by step: Int) {
        guard let index = context.firstIndex(of: currentID) else { return }
        let candidates = step > 0 ? Array(context[(index + 1)...]) : context[..<index].reversed()
        guard let target = candidates.first(where: { store.mail(id: $0) != nil }) else {
            endOfListTick += 1
            return
        }
        pageTick += 1
        currentID = target
    }

    /// The next surviving message after `id` (falling back to the one before it).
    private func nextID(after id: String, step: Int) -> String? {
        guard let index = context.firstIndex(of: id) else { return nil }
        let after = context[(index + 1)...].first { store.mail(id: $0) != nil && $0 != id }
        let before = context[..<index].last { store.mail(id: $0) != nil && $0 != id }
        return after ?? before
    }
}

// MARK: - Reading gestures

private final class MessageScroll {
    var awayFromTop = false
    var pillDrag: CGFloat = 0
}

/// One scroll view owns pinch, pan and momentum. The fitted web document never
/// changes width during a gesture. UIKit keeps the pinch centroid anchored.
private struct ReaderScroll: UIViewControllerRepresentable {
    let mail: Mail
    let store: MailStore
    let width: CGFloat
    let reading: Bool
    let inset: Bool
    let metrics: MessageScroll
    let enter: () -> Void
    let reveal: () -> Void
    let leave: () -> Void
    let open: (URL) -> Void
    let onScan: (String?) -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller(self)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self)
    }

    final class Controller: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        private var reader: ReaderScroll
        private let scroller = UIScrollView()
        private let page = UIHostingController(rootView: AnyView(EmptyView()))
        private var height = DS.Message.placeholderHeight
        private var pull: CGFloat = 0
        private var beganAtTop = false
        private var startingScale: CGFloat = 1
        private var pinchAnchor = CGPoint.zero

        init(_ reader: ReaderScroll) {
            self.reader = reader
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = scroller
            scroller.delegate = self
            scroller.contentInsetAdjustmentBehavior = .never
            scroller.alwaysBounceVertical = true
            scroller.maximumZoomScale = DS.Message.maximumZoom
            // WebKit can re-enable its internal pinch recognizer after fitting.
            // Use one viewport pinch and keep one-finger pans independent.
            scroller.pinchGestureRecognizer?.isEnabled = false
            scroller.panGestureRecognizer.maximumNumberOfTouches = 1
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoomPage))
            pinch.delegate = self
            scroller.addGestureRecognizer(pinch)
            scroller.showsVerticalScrollIndicator = false
            scroller.showsHorizontalScrollIndicator = false
            addChild(page)
            page.safeAreaRegions = []
            page.view.backgroundColor = .clear
            scroller.addSubview(page.view)
            page.didMove(toParent: self)
            let swipe = UIPanGestureRecognizer(target: self, action: #selector(beginReading))
            swipe.maximumNumberOfTouches = 1
            swipe.delegate = self
            scroller.addGestureRecognizer(swipe)
            scroller.panGestureRecognizer.require(toFail: swipe)
            let tap = UITapGestureRecognizer(target: self, action: #selector(showControls))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            scroller.addGestureRecognizer(tap)
            render()
        }

        func update(_ value: ReaderScroll) {
            let resized = reader.width != value.width
            let redraw = resized || reader.inset != value.inset
            reader = value
            guard isViewLoaded else { return }
            if resized { scroller.zoomScale = 1 }
            if redraw { render() }
            updateInsets()
        }

        private func render() {
            let width = reader.width
            guard width > 0 else { return }
            let inset = reader.inset
            let shape = RoundedRectangle(cornerRadius: inset ? DS.Message.emailRadius : 0, style: .continuous)
            page.rootView = AnyView(
                EmailBodyView(mail: reader.mail, width: width, onOpenLink: reader.open, onScan: reader.onScan)
                    .environment(reader.store)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(DS.Color.line.opacity(inset ? 1 : 0), lineWidth: DS.Border.hairline) }
                    .scaleEffect(inset ? (width - 2 * DS.Message.emailInset) / width : 1, anchor: .top)
                    .animation(DS.Motion.standard, value: inset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                        guard let self, height > 0, self.height != height else { return }
                        self.height = height
                        self.layoutPage()
                    }
            )
            layoutPage()
            updateInsets()
        }

        private func layoutPage() {
            guard !scroller.isZooming else { return }
            let size = CGSize(width: reader.width, height: height)
            // UIScrollView already updates the zoomed frame. Re-centering it
            // after every pinch loses the finger anchor on long messages.
            guard page.view.bounds.size != size else { return }
            page.view.bounds.size = size
            let scaled = CGSize(width: size.width * scroller.zoomScale, height: size.height * scroller.zoomScale)
            page.view.center = CGPoint(x: scaled.width / 2, y: scaled.height / 2)
            scroller.contentSize = scaled
        }

        private func updateInsets() {
            let bottom = reader.reading ? 0 : DS.Message.barHeight + DS.Message.scrollEndGap
            if scroller.contentInset.bottom != bottom { scroller.contentInset.bottom = bottom }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { page.view }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            gesture is UIPinchGestureRecognizer && other is UIPinchGestureRecognizer
        }

        @objc private func zoomPage(_ pinch: UIPinchGestureRecognizer) {
            switch pinch.state {
            case .began:
                startingScale = scroller.zoomScale
                pinchAnchor = pinch.location(in: page.view)
            case .changed:
                // Work in the viewport, independent of SwiftUI layout and the
                // document's CSS zoom. The point between the fingers stays put.
                let point = pinch.location(in: scroller)
                let center = CGPoint(x: point.x - scroller.contentOffset.x, y: point.y - scroller.contentOffset.y)
                let scale = min(DS.Message.maximumZoom, max(1, startingScale * pinch.scale))
                scroller.zoomScale = scale
                let maxX = max(0, reader.width * scale - scroller.bounds.width)
                let maxY = max(0, height * scale + scroller.contentInset.bottom - scroller.bounds.height)
                scroller.contentOffset = CGPoint(
                    x: min(maxX, max(0, pinchAnchor.x * scale - center.x)),
                    y: min(maxY, max(0, pinchAnchor.y * scale - center.y))
                )
            default:
                updatePosition()
            }
        }

        private func updatePosition() {
            reader.metrics.awayFromTop = scroller.contentOffset.y >= DS.Message.emailInset || scroller.zoomScale > 1
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            if gesture is UIPinchGestureRecognizer { return reader.width > 0 }
            if gesture is UITapGestureRecognizer { return reader.reading && !scroller.isZooming }
            guard !reader.reading, scroller.zoomScale == 1, !scroller.isZooming,
                  let pan = gesture as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: scroller)
            return -v.y > abs(v.x)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            gesture is UITapGestureRecognizer && other is UITapGestureRecognizer
        }

        @objc private func beginReading(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .began else { return }
            updatePosition()
            reader.enter()
        }

        @objc private func showControls() {
            updatePosition()
            reader.reveal()
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            pull = 0
            beganAtTop = scrollView.contentOffset.y <= 0
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard scrollView.isDragging else { return }
            pull = max(pull, -scrollView.contentOffset.y)
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard scrollView.zoomScale == 1, scrollView.panGestureRecognizer.state != .cancelled else { return }
            let delta = scrollView.panGestureRecognizer.translation(in: scrollView)
            if reader.reading, delta.y >= DS.Message.revealControls, delta.y > abs(delta.x) {
                // A reverse swipe anywhere restores the controls. Never pop the
                // message on that same swipe, even when a short page bounces.
                updatePosition()
                reader.reveal()
            } else if !reader.reading, beganAtTop, pull >= DS.Message.pullToDismiss {
                reader.leave()
            }
        }
    }
}

// MARK: - Summary card

/// AI Summary inside the expanded pill: `primary` card, r24, padding 16. Promos and newsletters offer
/// Unsubscribe and Archive all; personal mail offers its suggested replies.
private struct MessageSummaryCard: View {
    let mail: Mail
    let summary: String
    var collapse: () -> Void
    var onReply: (String) -> Void

    @Environment(MailStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(UndoCenter.self) private var undo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Message.summarySpacing) {
            HStack(spacing: DS.Space.rowGap) {
                PMIconView(.summary, size: DS.Icon.label)
                Text("Summary")
                    .textStyle(.cardTitle)
            }
            Text(summary)
                .textStyle(DS.TextStyle.body.weight(.medium).size(15, lineHeight: 22.5))
                .fixedSize(horizontal: false, vertical: true)
            buttons
        }
        .foregroundStyle(DS.Color.onPrimary)
        .padding(DS.Message.summaryPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Color.primary, in: .ds(DS.Radius.r24))
    }

    @ViewBuilder
    private var buttons: some View {
        if mail.hasListUnsubscribe {
            let senderIDs = store.ids(fromSender: mail.fromEmail)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { bulkButtons(senderIDs) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { bulkButtons(senderIDs) }
            }
        } else if let replies = mail.replies, !replies.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.rowGap) { replyButtons(replies) }
                VStack(alignment: .leading, spacing: DS.Space.rowGap) { replyButtons(replies) }
            }
        }
    }

    @ViewBuilder
    private func bulkButtons(_ senderIDs: [String]) -> some View {
        let actions = MailActions(store: store, undo: undo, router: router, reduceMotion: reduceMotion)
        OnPrimaryButton("Unsubscribe", size: .compact, fillsWidth: false) {
            collapse()
            actions.unsubscribe(mail)
        }
        OnPrimaryButton("Archive all \(senderIDs.count)", variant: .secondary, size: .compact, fillsWidth: false) {
            collapse()
            actions.archive(senderIDs)
        }
    }

    /// Suggested replies open the compose sheet pre-filled; they never send on their own (C5).
    @ViewBuilder
    private func replyButtons(_ replies: [String]) -> some View {
        ForEach(Array(replies.enumerated()), id: \.offset) { index, text in
            OnPrimaryButton(LocalizedStringKey(text), variant: index == 0 ? .filled : .secondary, size: .compact, fillsWidth: false) {
                onReply(text)
            }
        }
    }
}
