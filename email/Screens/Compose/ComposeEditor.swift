import SwiftUI
import UIKit

/// Which panel stands in for the keyboard (C7 states 3 and 4).
enum ComposePanel: Equatable { case format, attach }

/// The email body: a TextKit 2 UITextView backed by NSAttributedString (C7 state 2).
///
/// Why UIKit and not SwiftUI's TextEditor + AttributedString: the toolbar has to ride on the keyboard
/// (`inputAccessoryView`), the Format and Attach panels have to replace it (`inputView`), formatting has to
/// read and write the selection's attributes with undo, and quote bars and list markers are drawn per
/// paragraph. TextEditor exposes none of those hooks, so this wraps UITextView.
@MainActor
final class ComposeEditor: NSObject, UITextViewDelegate, NSTextLayoutManagerDelegate, UIGestureRecognizerDelegate {
    let container = ZoomContainer()
    let textView: ComposeTextView
    private let placeholder = UILabel()
    private var toolbarHost: UIHostingController<AnyView>?
    private var toolbarContainer = UIView()
    private var panelHost: UIHostingController<AnyView>?
    private var footerHost: UIHostingController<AnyView>?

    /// The keyboard's height without the toolbar, for the panels that replace it (C7: default 336).
    private(set) var keyboardHeight = DS.Compose.panelDefaultHeight
    private(set) var panel: ComposePanel?

    var onChange: (() -> Void)?
    var onFormatChange: ((FormatState) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onPanelChange: ((ComposePanel?) -> Void)?

    override init() {
        textView = ComposeTextView(usingTextLayoutManager: true)
        super.init()
        container.content = textView
        textView.delegate = self
        textView.textLayoutManager?.delegate = self
        textView.backgroundColor = .clear
        textView.allowsEditingTextAttributes = true
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(
            top: DS.Compose.bodyPadding, left: DS.Compose.bodyPadding,
            bottom: DS.Compose.bodyPadding, right: DS.Compose.bodyPadding
        )
        textView.textContainer.lineFragmentPadding = 0
        textView.typingAttributes = ComposeText.typingAttributes
        textView.tintColor = UIColor(DS.Color.primary)
        textView.adjustsFontForContentSizeCategory = false
        textView.accessibilityLabel = "Message"

        placeholder.text = "Message"
        placeholder.font = ComposeText.defaultFont
        placeholder.textColor = UIColor(DS.Compose.EmailColor.placeholder)
        placeholder.isAccessibilityElement = false
        textView.addSubview(placeholder)
        textView.onLayout = { [weak self] in self?.layoutExtras() }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        container.addGestureRecognizer(pinch)

        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil
        )
    }

    // MARK: Setup from SwiftUI

    func setToolbar<V: View>(_ view: V) {
        let host = UIHostingController(rootView: AnyView(view))
        host.view.backgroundColor = .clear
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: DS.Compose.toolbarHeight))
        bar.autoresizingMask = .flexibleWidth
        bar.backgroundColor = UIColor(DS.Color.bg)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: bar.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        toolbarHost = host
        toolbarContainer = bar
        textView.inputAccessoryView = bar
    }

    func setFooter<V: View>(_ view: V) {
        let host = UIHostingController(rootView: AnyView(view))
        host.view.backgroundColor = .clear
        host.sizingOptions = []
        footerHost = host
        textView.addSubview(host.view)
        textView.setNeedsLayout()
    }

    func refreshFooter() {
        textView.setNeedsLayout()
    }

    // MARK: Content

    var attributedText: NSAttributedString { textView.attributedText ?? NSAttributedString() }

    func load(_ text: NSAttributedString) {
        textView.attributedText = text
        textView.typingAttributes = ComposeText.typingAttributes
        updatePlaceholder()
        textView.setNeedsLayout()
    }

    var userText: String { ComposeText.userText(attributedText) }

    var isFocused: Bool { textView.isFirstResponder }

    func focus(atUserEnd: Bool = true) {
        if atUserEnd {
            let end = ComposeText.userRegionEnd(attributedText)
            textView.selectedRange = NSRange(location: end, length: 0)
        }
        textView.becomeFirstResponder()
    }

    /// An AI draft streams in from the top, so it's read from the top.
    func scrollToTop() {
        textView.setContentOffset(CGPoint(x: 0, y: -textView.adjustedContentInset.top), animated: false)
    }

    func resign() {
        textView.resignFirstResponder()
    }

    /// Replaces the signature (two blank lines and the From account's signature) or removes it when empty.
    func setSignature(_ text: String) {
        let storage = textView.textStorage
        let replacement = text.isEmpty ? NSAttributedString() : ComposeText.signature(text)
        let selection = textView.selectedRange
        if let range = ComposeText.range(of: .pmSignature, in: storage) {
            storage.replaceCharacters(in: range, with: replacement)
        } else if !text.isEmpty {
            let at = ComposeText.range(of: .pmOriginal, in: storage)?.location ?? storage.length
            storage.insert(replacement, at: at)
        }
        textView.selectedRange = NSRange(location: min(selection.location, ComposeText.userRegionEnd(storage)), length: 0)
        changed()
    }

    /// Expands the collapsed quote into the body as standard email quoting.
    func expandQuote(_ original: QuotedOriginal) {
        let storage = textView.textStorage
        guard ComposeText.range(of: .pmOriginal, in: storage) == nil else { return }
        storage.append(ComposeText.quoted(original))
        changed()
    }

    /// Writes `text` over the user's region (above the signature and quote). AI drafts stream through this.
    func replaceUserRegion(with text: String) {
        let storage = textView.textStorage
        let end = ComposeText.userRegionEnd(storage)
        storage.replaceCharacters(in: NSRange(location: 0, length: end), with: ComposeText.plain(text))
        textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        changed()
    }

    func restore(_ snapshot: NSAttributedString) {
        textView.attributedText = snapshot
        changed()
    }

    private func changed() {
        updatePlaceholder()
        textView.setNeedsLayout()
        onChange?()
        publishFormat()
    }

    // MARK: Panels

    func showPanel<V: View>(_ panel: ComposePanel?, content: V) {
        self.panel = panel
        // The Cut / Copy / Paste menu belongs to the keyboard; it closes when a panel takes its place.
        for case let menu as UIEditMenuInteraction in textView.interactions { menu.dismissMenu() }
        if panel != nil {
            let host = UIHostingController(rootView: AnyView(content))
            host.view.backgroundColor = UIColor(DS.Color.bg)
            host.view.frame = CGRect(x: 0, y: 0, width: textView.window?.bounds.width ?? 0, height: keyboardHeight)
            host.view.autoresizingMask = [.flexibleWidth]
            panelHost = host
            textView.inputView = host.view
        } else {
            panelHost = nil
            textView.inputView = nil
        }
        if !textView.isFirstResponder { textView.becomeFirstResponder() }
        textView.reloadInputViews()
        onPanelChange?(panel)
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard textView.isFirstResponder, textView.inputView == nil,
              let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let screen = textView.window?.screen.bounds else { return }
        let visible = screen.maxY - frame.minY - DS.Compose.toolbarHeight
        if visible > DS.Compose.panelDefaultHeight / 2 { keyboardHeight = visible }
    }

    // MARK: Formatting (applies to the selection, or to new typing when nothing is selected)

    func toggleTrait(_ trait: UIFontDescriptor.SymbolicTraits) {
        let on = !currentFormat.has(trait)
        mapFonts { font in
            var traits = font.fontDescriptor.symbolicTraits
            if on { traits.insert(trait) } else { traits.remove(trait) }
            let family = DS.Compose.EmailFont.of(font)
            return family.uiFont(size: font.pointSize, bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic))
        }
    }

    func toggleUnderline() { toggleAttribute(.underlineStyle, isOn: currentFormat.underline) }
    func toggleStrike() { toggleAttribute(.strikethroughStyle, isOn: currentFormat.strike) }

    func setFont(_ family: DS.Compose.EmailFont) {
        mapFonts { font in
            let traits = font.fontDescriptor.symbolicTraits
            return family.uiFont(size: font.pointSize, bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic))
        }
    }

    func setSize(_ size: CGFloat) {
        mapFonts { font in
            let traits = font.fontDescriptor.symbolicTraits
            return DS.Compose.EmailFont.of(font).uiFont(size: size, bold: traits.contains(.traitBold), italic: traits.contains(.traitItalic))
        }
    }

    func setColor(_ color: UIColor) {
        applyCharacter { storage, range in storage.addAttribute(.foregroundColor, value: color, range: range) }
            typing: { $0[.foregroundColor] = color }
    }

    func toggleList(_ kind: String) {
        let off = currentFormat.list == kind
        applyParagraph { attributes in attributes[.pmList] = off ? nil : kind }
    }

    func indent(_ delta: Int) {
        applyParagraph { attributes in
            let level = min(max((attributes[.pmIndent] as? Int ?? 0) + delta, 0), ComposeText.maxIndent)
            attributes[.pmIndent] = level == 0 ? nil : level
        }
    }

    func toggleQuote() {
        let off = currentFormat.quote
        applyParagraph { attributes in attributes[.pmQuote] = off ? nil : true }
    }

    var currentFormat: FormatState {
        let range = textView.selectedRange
        if range.length == 0 || attributedText.length == 0 {
            var attributes = textView.typingAttributes
            if attributedText.length > 0 {
                let at = min(max(range.location - 1, 0), attributedText.length - 1)
                let paragraph = attributedText.attributes(at: at, effectiveRange: nil)
                for key in [NSAttributedString.Key.pmList, .pmQuote, .pmIndent] { attributes[key] = paragraph[key] }
            }
            return FormatState(attributes: attributes)
        }
        return FormatState(attributes: attributedText.attributes(at: range.location, effectiveRange: nil))
    }

    private func publishFormat() {
        onFormatChange?(currentFormat)
    }

    private func mapFonts(_ transform: @escaping (UIFont) -> UIFont) {
        applyCharacter { storage, range in
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                storage.addAttribute(.font, value: transform(value as? UIFont ?? ComposeText.defaultFont), range: run)
            }
        } typing: { attributes in
            attributes[.font] = transform(attributes[.font] as? UIFont ?? ComposeText.defaultFont)
        }
    }

    private func toggleAttribute(_ key: NSAttributedString.Key, isOn: Bool) {
        applyCharacter { storage, range in
            if isOn { storage.removeAttribute(key, range: range) } else { storage.addAttribute(key, value: NSUnderlineStyle.single.rawValue, range: range) }
        } typing: { attributes in
            attributes[key] = isOn ? nil : NSUnderlineStyle.single.rawValue
        }
    }

    private func applyCharacter(
        _ edit: @escaping (NSTextStorage, NSRange) -> Void,
        typing: (inout [NSAttributedString.Key: Any]) -> Void
    ) {
        let range = textView.selectedRange
        if range.length == 0 {
            var attributes = textView.typingAttributes
            typing(&attributes)
            textView.typingAttributes = attributes
            publishFormat()
            return
        }
        undoable(range) { storage in edit(storage, range) }
    }

    private func applyParagraph(_ change: @escaping (inout [NSAttributedString.Key: Any]) -> Void) {
        let storage = textView.textStorage
        let selection = textView.selectedRange
        if storage.length == 0 {
            var attributes = textView.typingAttributes
            change(&attributes)
            attributes[.paragraphStyle] = Self.style(for: attributes)
            textView.typingAttributes = attributes
            publishFormat()
            return
        }
        let paragraphs = (storage.string as NSString).paragraphRange(for: selection)
        undoable(paragraphs) { storage in
            (storage.string as NSString).enumerateSubstrings(in: paragraphs, options: [.byParagraphs, .substringNotRequired]) { _, _, enclosing, _ in
                let range = enclosing.length == 0 ? NSRange(location: enclosing.location, length: 0) : enclosing
                guard range.length > 0 else { return }
                var attributes = storage.attributes(at: range.location, effectiveRange: nil)
                change(&attributes)
                for key in [NSAttributedString.Key.pmList, .pmQuote, .pmIndent] {
                    if let value = attributes[key] { storage.addAttribute(key, value: value, range: range) } else { storage.removeAttribute(key, range: range) }
                }
                storage.addAttribute(.paragraphStyle, value: Self.style(for: attributes), range: range)
            }
        }
        var typing = textView.typingAttributes
        change(&typing)
        typing[.paragraphStyle] = Self.style(for: typing)
        textView.typingAttributes = typing
    }

    private static func style(for attributes: [NSAttributedString.Key: Any]) -> NSParagraphStyle {
        ComposeText.paragraphStyle(
            indent: attributes[.pmIndent] as? Int ?? 0,
            list: attributes[.pmList] as? String,
            quote: attributes[.pmQuote] != nil
        )
    }

    /// Runs an attribute-only edit with undo and redo (C7: shake and three-finger gestures).
    private func undoable(_ range: NSRange, _ edit: (NSTextStorage) -> Void) {
        let storage = textView.textStorage
        let before = storage.attributedSubstring(from: range)
        let selection = textView.selectedRange
        storage.beginEditing()
        edit(storage)
        storage.endEditing()
        registerRestore(range: range, to: before, selection: selection)
        textView.selectedRange = selection
        changed()
    }

    private func registerRestore(range: NSRange, to previous: NSAttributedString, selection: NSRange) {
        guard let undo = textView.undoManager else { return }
        undo.registerUndo(withTarget: self) { editor in
            let storage = editor.textView.textStorage
            guard NSMaxRange(range) <= storage.length else { return }
            let current = storage.attributedSubstring(from: range)
            storage.replaceCharacters(in: range, with: previous)
            editor.registerRestore(range: range, to: current, selection: selection)
            editor.textView.selectedRange = selection
            editor.changed()
        }
        undo.setActionName("Format")
    }

    // MARK: UITextViewDelegate

    func textViewDidChange(_ textView: UITextView) {
        updatePlaceholder()
        textView.setNeedsLayout()
        onChange?()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        publishFormat()
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        onFocusChange?(true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if panel != nil {
            panel = nil
            textView.inputView = nil
            onPanelChange?(nil)
        }
        onFocusChange?(false)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Return at the end of an empty list item ends the list (as in Mail and Notes).
        guard text == "\n", range.length == 0 else { return true }
        let ns = textView.textStorage.string as NSString
        let paragraph = ns.paragraphRange(for: range)
        let content = ns.substring(with: paragraph).trimmingCharacters(in: .newlines)
        let format = currentFormat
        if content.isEmpty, format.list != nil || format.quote {
            applyParagraph { attributes in
                attributes[.pmList] = nil
                attributes[.pmQuote] = nil
            }
            return false
        }
        return true
    }

    // MARK: Layout extras (placeholder, footer)

    private func updatePlaceholder() {
        placeholder.isHidden = !userText.isEmpty
    }

    private func layoutExtras() {
        let insets = textView.textContainerInset
        let width = textView.bounds.width - insets.left - insets.right
        placeholder.frame = CGRect(x: insets.left, y: insets.top, width: width, height: ComposeText.defaultFont.lineHeight * ComposeText.lineHeightMultiple)
        guard let footer = footerHost?.view, let manager = textView.textLayoutManager else { return }
        manager.ensureLayout(for: manager.documentRange)
        let textHeight = max(manager.usageBoundsForTextContainer.height, ComposeText.defaultFont.lineHeight * ComposeText.lineHeightMultiple)
        let size = footer.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = size.height.isFinite ? size.height : 0
        let frame = CGRect(x: insets.left, y: insets.top + textHeight, width: width, height: height)
        if footer.frame != frame { footer.frame = frame }
        if textView.contentInset.bottom != height { textView.contentInset.bottom = height }
    }

    // MARK: Pinch to zoom (the email keeps its sizes; this only changes how big it's shown)

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed else { return }
        container.zoom = min(max(container.zoom * gesture.scale, 1), 2.5)
        gesture.scale = 1
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: NSTextLayoutManagerDelegate: quote bars and list markers

    nonisolated func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        // UITextView lays out on the main thread.
        nonisolated(unsafe) var fragment: NSTextLayoutFragment?
        MainActor.assumeIsolated { fragment = Self.fragment(for: textElement, in: textLayoutManager) }
        return fragment ?? NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }

    private static func fragment(for textElement: NSTextElement, in textLayoutManager: NSTextLayoutManager) -> NSTextLayoutFragment {
        let fragment = ParagraphDecorationFragment(textElement: textElement, range: textElement.elementRange)
        guard let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0 else { return fragment }
        let attributes = paragraph.attributedString.attributes(at: 0, effectiveRange: nil)
        fragment.quote = attributes[.pmQuote] != nil
        fragment.indent = attributes[.pmIndent] as? Int ?? 0
        fragment.font = attributes[.font] as? UIFont
        fragment.headIndent = (attributes[.paragraphStyle] as? NSParagraphStyle)?.headIndent ?? 0
        if let list = attributes[.pmList] as? String {
            fragment.marker = list == "number" ? "\(Self.listNumber(paragraph, in: textLayoutManager)).": "•"
        }
        return fragment
    }

    /// 1-based position among the consecutive numbered paragraphs at the same indent.
    private static func listNumber(_ paragraph: NSTextParagraph, in manager: NSTextLayoutManager) -> Int {
        guard let content = manager.textContentManager as? NSTextContentStorage,
              let storage = content.textStorage,
              let range = paragraph.elementRange else { return 1 }
        var offset = content.offset(from: content.documentRange.location, to: range.location)
        let indent = (paragraph.attributedString.attributes(at: 0, effectiveRange: nil)[.pmIndent] as? Int) ?? 0
        let ns = storage.string as NSString
        var number = 1
        while offset > 0 {
            let previous = ns.paragraphRange(for: NSRange(location: offset - 1, length: 0))
            guard previous.length > 0, previous.location < storage.length else { break }
            let attributes = storage.attributes(at: previous.location, effectiveRange: nil)
            guard attributes[.pmList] as? String == "number", (attributes[.pmIndent] as? Int ?? 0) == indent else { break }
            number += 1
            offset = previous.location
        }
        return number
    }
}

private extension FormatState {
    func has(_ trait: UIFontDescriptor.SymbolicTraits) -> Bool {
        trait == .traitBold ? bold : italic
    }
}

/// Draws a paragraph's quote bar or list marker in its indent.
final class ParagraphDecorationFragment: NSTextLayoutFragment, @unchecked Sendable {
    var quote = false
    var indent = 0
    var marker: String?
    var font: UIFont?
    /// TextKit 2 places the fragment at the paragraph's head indent; decorations draw back from there.
    var headIndent: CGFloat = 0

    override var renderingSurfaceBounds: CGRect {
        super.renderingSurfaceBounds.union(CGRect(x: -headIndent, y: 0, width: headIndent, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        let left = point.x - headIndent + CGFloat(indent) * ComposeText.indentStep
        if quote {
            context.setFillColor(UIColor(DS.Compose.EmailColor.quoteBar).cgColor)
            context.fill(CGRect(x: left, y: point.y, width: DS.Compose.quoteBar, height: layoutFragmentFrame.height))
        }
        if let marker, let line = textLineFragments.first {
            let font = font ?? ComposeText.defaultFont
            let markerLeft = left + (quote ? DS.Compose.quoteIndent : 0)
            let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: ComposeText.ink])
            let baseline = point.y + line.typographicBounds.minY + line.glyphOrigin.y
            UIGraphicsPushContext(context)
            text.draw(at: CGPoint(x: markerLeft, y: baseline - font.ascender))
            UIGraphicsPopContext()
        }
    }
}

/// UITextView that lets its editor place the placeholder and footer on each layout pass.
final class ComposeTextView: UITextView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// Holds the text view and scales it for pinch-to-zoom: the text rewraps to the narrower width and shows
/// larger, while the email's own sizes stay as set (C7 accessibility).
final class ZoomContainer: UIView {
    var content: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let content { addSubview(content) }
            setNeedsLayout()
        }
    }

    var zoom: CGFloat = 1 {
        didSet { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content else { return }
        content.transform = .identity
        content.bounds = CGRect(origin: .zero, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        content.transform = CGAffineTransform(scaleX: zoom, y: zoom)
    }
}

/// Puts the editor's text view into SwiftUI.
struct ComposeEditorView: UIViewRepresentable {
    let editor: ComposeEditor

    func makeUIView(context: Context) -> ZoomContainer { editor.container }
    func updateUIView(_ view: ZoomContainer, context: Context) {}
}
