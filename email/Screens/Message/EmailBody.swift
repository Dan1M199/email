import SwiftUI
import UIKit
import WebKit
import SafariServices

// MARK: - Document

/// The email exactly as sent: its HTML and the base URL its relative resources resolve against.
struct EmailDocument: Equatable {
    let html: String
    let baseURL: URL?
    var authentication: [String: String]? = nil
}

enum EmailBodyLoader {
    struct Unavailable: Error {}

    /// Loads the message body. HTML mail is returned untouched; plain-text mail is wrapped in the one
    /// page we style ourselves. Live mail downloads the original MIME parts through the backend (cached
    /// after the first open); preview data reads bundled files.
    static func load(_ mail: Mail, sync: SyncEngine?) async throws -> EmailDocument {
        if let sync {
            let body = try await sync.body(for: mail.id)
            if let html = body.html, !html.isEmpty {
                // No base URL: remote images load by absolute URL, and inline (cid:) images were folded in
                // as data URIs on the server.
                return EmailDocument(html: html, baseURL: nil, authentication: body.authentication)
            }
            let text = (body.text ?? mail.snippet).replacingOccurrences(of: "\r\n", with: "\n")
            return EmailDocument(html: PlainTextEmail.html(text), baseURL: nil, authentication: body.authentication)
        }
        try await Task.sleep(for: .milliseconds(250))
        if let file = mail.htmlFile {
            guard let url = Bundle.main.url(forResource: file, withExtension: "html"),
                  let html = try? String(contentsOf: url, encoding: .utf8)
            else { throw Unavailable() }
            return EmailDocument(html: html, baseURL: url.deletingLastPathComponent())
        }
        return EmailDocument(html: PlainTextEmail.html(mail.body.joined(separator: "\n\n")), baseURL: nil)
    }
}

/// Plain-text email (no HTML part) in a minimal page: white, padding 20, Bitter Regular 16 / 1.6,
/// `ink` text, `link` links. The only email content the app styles.
enum PlainTextEmail {
    static func html(_ text: String) -> String {
        let paragraphs = text
            .components(separatedBy: "\n\n")
            .map { "<p>\(linkified($0).replacingOccurrences(of: "\n", with: "<br>"))</p>" }
            .joined()
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        @font-face { font-family: EmailBody; src: \(fontSource); }
        html, body { margin: 0; background: \(DS.Color.emailPaper.cssHex); }
        body { padding: \(Int(DS.Message.plainTextPadding))px; font-family: EmailBody, serif;
               font-size: \(Int(DS.Message.plainTextSize))px; line-height: \(DS.Message.plainTextLineHeight);
               color: \(DS.Color.ink.cssHex); -webkit-text-size-adjust: 100%; overflow-wrap: anywhere; }
        p { margin: 0 0 1em; } p:last-child { margin-bottom: 0; }
        a { color: \(DS.Color.link.cssHex); }
        </style></head><body>\(paragraphs)</body></html>
        """
    }

    /// The body font inlined as a data URI, built once. A file base URL would make WebKit ask for read
    /// access to the whole app bundle, which iOS refuses on device ("Could not create a sandbox extension").
    private static let fontSource: String = {
        let name = DS.Font.Face.bitterRegular.fileName
        guard let url = Bundle.main.url(forResource: name, withExtension: "ttf"),
              let data = try? Data(contentsOf: url) else { return "local('\(name)')" }
        return "url(data:font/ttf;base64,\(data.base64EncodedString())) format('truetype')"
    }()

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Escapes the text and turns URLs into links.
    private static func linkified(_ text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return escaped(text)
        }
        let ns = text as NSString
        var result = ""
        var cursor = 0
        for match in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url else { continue }
            result += escaped(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            result += "<a href=\"\(escaped(url.absoluteString))\">\(escaped(ns.substring(with: match.range)))</a>"
            cursor = match.range.location + match.range.length
        }
        return result + escaped(ns.substring(from: cursor))
    }
}

private extension Color {
    /// The light-appearance value as `#rrggbb`, for the plain-text email page (always light).
    var cssHex: String {
        let resolved = UIColor(self).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02X%02X%02X", Int(red * 255), Int(green * 255), Int(blue * 255))
    }
}

// MARK: - Email body (loading, error, rendered)

/// The email at full screen width, sized to its content. Shows a skeleton until the HTML has rendered
/// and been fitted, then fades the email in (150 ms). The grow-to-edge inset, corners and hairline are
/// applied by the caller, so this view never re-lays out while scrolling.
struct EmailBodyView: View {
    let mail: Mail
    let width: CGFloat
    var onOpenLink: (URL) -> Void
    var onScan: (String?) -> Void

    @Environment(MailStore.self) private var store

    @State private var document: EmailDocument?
    @State private var failed = false
    @State private var rendered = false
    @State private var height: CGFloat = 1
    @State private var attempt = 0

    var body: some View {
        ZStack(alignment: .top) {
            if let document, width > 0 {
                EmailWebView(
                    document: document,
                    width: width,
                    onHeight: { height = $0 },
                    onRendered: { rendered = true },
                    onFailed: { failed = true },
                    onOpenLink: onOpenLink,
                    scan: { json in
                        let reason = await FraudCheck.scan(name: mail.fromName, address: mail.fromEmail,
                                                           subject: mail.subject, json: json,
                                                           authentication: document.authentication ?? [:])
                        guard !Task.isCancelled else { return }
                        onScan(reason)
                        guard reason == nil, store.sync != nil else { return }
                        let domains = await PhishingFeed.shared.domains()
                        guard !Task.isCancelled, !domains.isEmpty else { return }
                        let hit = await FraudCheck.reputation(address: mail.fromEmail, json: json, domains: domains)
                        if !Task.isCancelled, let hit { onScan(hit) }
                    }
                )
                .frame(width: width, height: height)
                .opacity(rendered ? 1 : 0)
                .accessibilityHidden(!rendered)
            }
            if !rendered {
                placeholder
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: rendered ? height : DS.Message.placeholderHeight, alignment: .top)
        .background(rendered ? DS.Color.emailPaper : DS.Color.card)
        .animation(DS.Message.reveal, value: rendered)
        .task(id: "\(mail.id)#\(attempt)") {
            document = nil
            failed = false
            rendered = false
            height = 1
            do {
                if store.sync != nil { Task { _ = await PhishingFeed.shared.domains() } }
                document = try await EmailBodyLoader.load(mail, sync: store.sync)
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        if failed {
            VStack(spacing: DS.Space.stack) {
                Text("This email didn't load")
                    .textStyle(.bodyStrong)
                    .foregroundStyle(DS.Color.ink)
                PrimaryButton(title: "Try again", size: .small) { attempt += 1 }
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SkeletonLines(width: width)
                .accessibilityLabel("Loading email")
        }
    }
}

/// Rounded skeleton lines inside the loading placeholder.
private struct SkeletonLines: View {
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let widths: [CGFloat] = [0.45, 0.9, 0.82, 0.88, 0.6, 0.86, 0.74]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.inner) {
            ForEach(Array(widths.enumerated()), id: \.offset) { index, fraction in
                Capsule()
                    .fill(DS.Color.sunken)
                    .frame(width: max((width - 2 * DS.Space.cardPadHero) * fraction, 0), height: index == 0 ? 22 : 14)
            }
        }
        .padding(DS.Space.cardPadHero)
        .padding(.top, DS.Space.stack)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .shimmer()
    }
}

// MARK: - Web view

/// Read-only WKWebView for one email. Its own scrolling is off; the SwiftUI ScrollView around it drives
/// everything. After load it reads the content's natural width, sets `pageZoom` so that width fills the
/// screen, then reports the rendered height. Pinned to light appearance on an opaque white page so
/// emails look as sent in Night too. Page scripts don't run.
struct EmailWebView: UIViewRepresentable {
    let document: EmailDocument
    let width: CGFloat
    var onHeight: (CGFloat) -> Void
    var onRendered: () -> Void
    var onFailed: () -> Void
    var onOpenLink: (URL) -> Void

    var scan: (String) async -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = EmailWebViewPool.take(width: width)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.attach(to: webView)
        context.coordinator.load(document, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.loaded != document {
            coordinator.load(document, in: webView)
        } else if abs(coordinator.fittedWidth - width) > 0.5, coordinator.didFinish {
            coordinator.fit(webView)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
        EmailWebViewPool.recycle(webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: EmailWebView
        private(set) var loaded: EmailDocument?
        private(set) var didFinish = false
        private(set) var fittedWidth: CGFloat = 0
        private var hasRendered = false
        private var lastHeight: CGFloat = 0
        private var sizeObservation: NSKeyValueObservation?

        init(parent: EmailWebView) {
            self.parent = parent
        }

        func attach(to webView: WKWebView) {
            // Late-loading images change the height; follow the content size.
            sizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] scrollView, _ in
                let height = scrollView.contentSize.height
                MainActor.assumeIsolated { self?.report(height: height) }
            }
        }

        private var scanTask: Task<Void, Never>?

        func detach() {
            scanTask?.cancel()
            sizeObservation = nil
        }

        func load(_ document: EmailDocument, in webView: WKWebView) {
            scanTask?.cancel()
            loaded = document
            didFinish = false
            hasRendered = false
            lastHeight = 0
            webView.pageZoom = 1
            webView.loadHTMLString(document.html, baseURL: document.baseURL)
        }

        /// Fit to width: natural content width → pageZoom = screen width / natural width.
        func fit(_ webView: WKWebView) {
            let width = parent.width
            fittedWidth = width
            webView.evaluateJavaScript("document.documentElement.scrollWidth", in: nil, in: .defaultClient) { [weak self, weak webView] result in
                guard let self, let webView else { return }
                let natural = (try? result.get()) as? Double ?? Double(width)
                webView.pageZoom = natural > 0 ? min(1, width / natural) : 1
                // Read the height once the zoom has been laid out.
                webView.evaluateJavaScript("document.documentElement.scrollHeight", in: nil, in: .defaultClient) { [weak self, weak webView] result in
                    guard let self, let webView else { return }
                    let css = (try? result.get()) as? Double ?? 0
                    self.report(height: max(css * webView.pageZoom, webView.scrollView.contentSize.height))
                    if !self.hasRendered {
                        self.hasRendered = true
                        self.parent.onRendered()
                    }
                }
            }
        }

        private func report(height: CGFloat) {
            guard didFinish, height > 1, abs(height - lastHeight) > 0.5 else { return }
            lastHeight = height
            parent.onHeight(height)
        }

        // MARK: Navigation

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            didFinish = true
            webView.scrollView.pinchGestureRecognizer?.isEnabled = false
            fit(webView)
            // Read resolved links in WebKit's isolated world. Page scripts remain disabled.
            scanTask?.cancel()
            let document = loaded
            webView.evaluateJavaScript(Self.snapshot, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, loaded == document, let json = (try? result.get()) as? String else { return }
                scanTask = Task { [scan = parent.scan] in await scan(json) }
            }
        }

        private static let snapshot = """
        (() => {
          const links = [];
          for (const a of document.links) {
            if (links.length >= 100) break;
            if (!/^https?:$/i.test(a.protocol)) continue;
            const label = a.innerText || a.querySelector('img')?.alt || a.title || '';
            links.push({label: label.trim().slice(0, 512), href: a.href.slice(0, 4096)});
          }
          return JSON.stringify({
            text: (document.body?.innerText || '').slice(0, 32000),
            passwordField: !!document.querySelector('input[type=password i]'),
            links
          });
        })()
        """

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.onFailed()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            parent.onFailed()
        }

        /// Only the email itself loads here; tapped links leave for Safari (or their app).
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            open(url)
        }

        /// `target="_blank"` links.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url { open(url) }
            return nil
        }

        /// Tapping the system link preview (long-press) opens the link like a tap would.
        func webView(
            _ webView: WKWebView,
            contextMenuForElement elementInfo: WKContextMenuElementInfo,
            willCommitWithAnimator animator: UIContextMenuInteractionCommitAnimating
        ) {
            guard let url = elementInfo.linkURL else { return }
            animator.addCompletion { [weak self] in self?.open(url) }
        }

        private func open(_ url: URL) {
            if url.scheme == "http" || url.scheme == "https" {
                parent.onOpenLink(url)
            } else {
                UIApplication.shared.open(url)
            }
        }
    }
}

// MARK: - Web view pool

/// Keeps a couple of configured web views ready. Creating a WKWebView starts a WebContent process,
/// which can take seconds on a cold start; reusing warm ones makes each next email render at once.
@MainActor
enum EmailWebViewPool {
    private static var idle: [WKWebView] = []
    private static let capacity = 2

    /// Spins up the web process ahead of the first email (called once the app is on screen).
    static func prewarm() {
        guard idle.isEmpty else { return }
        // Also start WebKit's networking process now (about 1.3 s cold on device), so the first email's
        // remote images don't wait for it.
        WKWebsiteDataStore.default().fetchDataRecords(ofTypes: [WKWebsiteDataTypeMemoryCache]) { _ in }
        let webView = make()
        webView.loadHTMLString("", baseURL: nil)
        idle.append(webView)
    }

    static func take(width: CGFloat) -> WKWebView {
        let webView = idle.popLast() ?? make()
        webView.frame = CGRect(x: 0, y: 0, width: width, height: 1)
        return webView
    }

    static func recycle(_ webView: WKWebView) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.pageZoom = 1
        webView.loadHTMLString("", baseURL: nil)
        if idle.count < capacity { idle.append(webView) }
    }

    /// Read-only, page scripts off, no data detectors (they would restyle the sender's text),
    /// pinned to light appearance on an opaque white page, its own scrolling off.
    private static func make() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.dataDetectorTypes = []
        // Emails without a viewport tag would lay out at 980 px; give them the device width so the
        // natural content width (usually 600) can be measured. Layout only: no styling is injected.
        configuration.userContentController.addUserScript(WKUserScript(
            source: """
            if (!document.querySelector('meta[name=viewport]')) {
              var m = document.createElement('meta'); m.name = 'viewport';
              m.content = 'width=device-width, initial-scale=1'; document.head.appendChild(m);
            }
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true,
            in: .defaultClient
        ))

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.overrideUserInterfaceStyle = .light
        webView.isOpaque = true
        webView.backgroundColor = UIColor(DS.Color.emailPaper)
        webView.scrollView.backgroundColor = UIColor(DS.Color.emailPaper)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.allowsLinkPreview = true
        return webView
    }
}

// MARK: - Safari

struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Links from an email open in SFSafariViewController.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
