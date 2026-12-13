import SwiftUI
import UIKit

// MARK: - Body attributes

nonisolated extension NSAttributedString.Key {
    /// The From account's signature (and the two blank lines above it). Replaced when From changes.
    static let pmSignature = NSAttributedString.Key("pmSignature")
    /// The quoted original once expanded into the body.
    static let pmOriginal = NSAttributedString.Key("pmOriginal")
    /// Paragraph-level: a quote bar ("> " in plain text, <blockquote> in HTML).
    static let pmQuote = NSAttributedString.Key("pmQuote")
    /// Paragraph-level: "bullet" or "number".
    static let pmList = NSAttributedString.Key("pmList")
    /// Paragraph-level: indent steps, 0…5.
    static let pmIndent = NSAttributedString.Key("pmIndent")
}

/// The email's own styling (C7: Helvetica 16, line height 1.55, #111111 on white in both themes).
enum ComposeText {
    static let indentStep: CGFloat = 24
    static let maxIndent = 5
    /// Room the list marker takes before the text.
    static let listIndent: CGFloat = 24

    static var defaultFont: UIFont { DS.Compose.emailFont.uiFont(size: DS.Compose.emailSize) }
    static var ink: UIColor { UIColor(DS.Compose.EmailColor.ink) }
    static var quoteInk: UIColor { UIColor(DS.Compose.EmailColor.quote) }

    static var lineHeightMultiple: CGFloat {
        DS.Compose.emailLineHeight * DS.Compose.emailSize / defaultFont.lineHeight
    }

    static func paragraphStyle(indent: Int = 0, list: String? = nil, quote: Bool = false) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        let head = CGFloat(indent) * indentStep + (quote ? DS.Compose.quoteIndent : 0) + (list != nil ? listIndent : 0)
        style.headIndent = head
        style.firstLineHeadIndent = head
        return style
    }

    static var typingAttributes: [NSAttributedString.Key: Any] {
        [.font: defaultFont, .foregroundColor: ink, .paragraphStyle: paragraphStyle()]
    }

    static func plain(_ text: String, extra: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: text, attributes: typingAttributes.merging(extra) { $1 })
    }

    // MARK: Archive

    static func archive(_ text: NSAttributedString) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: false)
    }

    static func unarchive(_ data: Data) -> NSAttributedString? {
        let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver?.requiresSecureCoding = false
        defer { unarchiver?.finishDecoding() }
        return unarchiver?.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSAttributedString
    }

    // MARK: Regions

    /// Where the user's own text ends: before the signature or the expanded quote.
    static func userRegionEnd(_ text: NSAttributedString) -> Int {
        var end = text.length
        for key in [NSAttributedString.Key.pmSignature, .pmOriginal] {
            text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, stop in
                if value != nil {
                    end = min(end, range.location)
                    stop.pointee = true
                }
            }
        }
        return end
    }

    static func userText(_ text: NSAttributedString) -> String {
        text.attributedSubstring(from: NSRange(location: 0, length: userRegionEnd(text))).string
    }

    static func range(of key: NSAttributedString.Key, in text: NSAttributedString) -> NSRange? {
        var found: NSRange?
        text.enumerateAttribute(key, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            found = found.map { NSUnionRange($0, range) } ?? range
        }
        return found
    }

    /// The quoted original as body text: a muted header line, then quote-barred paragraphs.
    static func quoted(_ original: QuotedOriginal) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "\n\n")
        result.append(plain(original.header, extra: [.foregroundColor: quoteInk]))
        for line in original.text.components(separatedBy: "\n") {
            result.append(plain("\n" + line, extra: [
                .foregroundColor: quoteInk, .pmQuote: true,
                .paragraphStyle: paragraphStyle(quote: true),
            ]))
        }
        result.addAttributes([.pmOriginal: true], range: NSRange(location: 0, length: result.length))
        result.addAttributes(typingAttributesWithoutColor, range: NSRange(location: 0, length: 2))
        return result
    }

    private static var typingAttributesWithoutColor: [NSAttributedString.Key: Any] {
        [.font: defaultFont, .paragraphStyle: paragraphStyle()]
    }

    static func signature(_ text: String) -> NSAttributedString {
        plain("\n\n" + text, extra: [.pmSignature: true])
    }
}

// MARK: - Export (multipart/alternative)

/// HTML with inline styles only (no <style>, no classes) and the matching plain text (C7 sending).
enum ComposeExport {
    struct InlineImage {
        let contentID: String
        let data: Data
    }

    struct Output {
        let html: String
        let text: String
        let inlineImages: [InlineImage]
    }

    static func export(_ body: NSAttributedString, collapsedQuote: QuotedOriginal?) -> Output {
        var html = ""
        var text = ""
        var images: [InlineImage] = []
        let ns = body.string as NSString
        var openList: String?
        var inQuote = false
        var location = 0
        var numberCounter = 0

        func closeList() {
            if let list = openList { html += list == "number" ? "</ol>" : "</ul>" }
            openList = nil
        }

        while location < ns.length || (location == 0 && ns.length == 0) {
            if ns.length == 0 { break }
            let paragraph = ns.paragraphRange(for: NSRange(location: location, length: 0))
            var content = paragraph
            if content.length > 0, ns.character(at: NSMaxRange(content) - 1) == 10 { content.length -= 1 }
            let attributes = body.attributes(at: paragraph.location, effectiveRange: nil)
            let list = attributes[.pmList] as? String
            let quote = attributes[.pmQuote] != nil
            let indent = attributes[.pmIndent] as? Int ?? 0

            if quote != inQuote {
                closeList()
                html += quote ? #"<blockquote style="margin:0 0 0 0.8ex;border-left:2px solid #c8c8c4;padding-left:1ex;color:#555555">"# : "</blockquote>"
                inQuote = quote
            }
            if list != openList {
                closeList()
                if let list {
                    html += list == "number" ? #"<ol style="margin:0;padding-left:24px">"# : #"<ul style="margin:0;padding-left:24px">"#
                    numberCounter = 0
                }
                openList = list
            }
            let inner = runs(body, content, images: &images)
            let margin = indent > 0 ? "margin-left:\(Int(CGFloat(indent) * ComposeText.indentStep))px" : ""
            if list != nil {
                html += "<li\(margin.isEmpty ? "" : #" style="\#(margin)""#)>\(inner.isEmpty ? "<br>" : inner)</li>"
            } else {
                html += "<div\(margin.isEmpty ? "" : #" style="\#(margin)""#)>\(inner.isEmpty ? "<br>" : inner)</div>"
            }

            let line = ns.substring(with: content).replacingOccurrences(of: "\u{FFFC}", with: "")
            let pad = String(repeating: "    ", count: indent)
            if let list {
                numberCounter += 1
                text += pad + (list == "number" ? "\(numberCounter). " : "• ") + line
            } else {
                text += (quote ? "> " : "") + pad + line
            }
            text += "\n"
            location = NSMaxRange(paragraph)
            if paragraph.length == 0 { break }
        }
        closeList()
        if inQuote { html += "</blockquote>" }

        if let quoted = collapsedQuote, !quoted.isExpanded {
            let header = escape(quoted.header)
            let lines = quoted.text.components(separatedBy: "\n").map { $0.isEmpty ? "<br>" : escape($0) }
            html += #"<div><br></div><div style="color:#555555">\#(header)</div>"#
            html += #"<blockquote style="margin:0 0 0 0.8ex;border-left:2px solid #c8c8c4;padding-left:1ex;color:#555555">"#
            html += lines.map { "<div>\($0)</div>" }.joined() + "</blockquote>"
            text += "\n" + quoted.header + "\n" + quoted.text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n"
        }

        let wrapper = "font-family:\(DS.Compose.emailFont.css);font-size:\(Int(DS.Compose.emailSize))px;line-height:\(DS.Compose.emailLineHeight);color:\(ComposeText.ink.cssHex)"
        return Output(
            html: #"<!DOCTYPE html><html><body style="margin:0"><div style="\#(wrapper)">\#(html)</div></body></html>"#,
            text: text.trimmingCharacters(in: .newlines) + "\n",
            inlineImages: images
        )
    }

    private static func runs(_ body: NSAttributedString, _ range: NSRange, images: inout [InlineImage]) -> String {
        var html = ""
        let defaultFont = ComposeText.defaultFont
        body.enumerateAttributes(in: range) { attributes, runRange, _ in
            if let attachment = attributes[.attachment] as? NSTextAttachment {
                let image = attachment.image ?? attachment.fileWrapper?.regularFileContents.flatMap(UIImage.init(data:))
                if let data = image?.scaledDown(maxPixels: 1280).jpegData(compressionQuality: 0.8) {
                    let id = "img\(images.count + 1)@papermail"
                    images.append(InlineImage(contentID: id, data: data))
                    html += #"<img src="cid:\#(id)" style="max-width:100%">"#
                }
                return
            }
            let text = escape((body.string as NSString).substring(with: runRange))
            guard !text.isEmpty else { return }
            var styles: [String] = []
            let font = attributes[.font] as? UIFont ?? defaultFont
            let family = DS.Compose.EmailFont.of(font)
            if family != DS.Compose.emailFont { styles.append("font-family:\(family.css)") }
            if abs(font.pointSize - defaultFont.pointSize) > 0.5 { styles.append("font-size:\(Int(font.pointSize))px") }
            if let color = attributes[.foregroundColor] as? UIColor, color.cssHex != ComposeText.ink.cssHex,
               attributes[.pmQuote] == nil, attributes[.pmOriginal] == nil {
                styles.append("color:\(color.cssHex)")
            }
            var decorations: [String] = []
            if (attributes[.underlineStyle] as? Int ?? 0) != 0 { decorations.append("underline") }
            if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { decorations.append("line-through") }
            if !decorations.isEmpty { styles.append("text-decoration:\(decorations.joined(separator: " "))") }
            var piece = text
            let traits = font.fontDescriptor.symbolicTraits
            if traits.contains(.traitBold) { piece = "<b>\(piece)</b>" }
            if traits.contains(.traitItalic) { piece = "<i>\(piece)</i>" }
            if let link = attributes[.link] {
                let href = escape((link as? URL)?.absoluteString ?? "\(link)")
                piece = #"<a href="\#(href)">\#(piece)</a>"#
            }
            if !styles.isEmpty { piece = #"<span style="\#(styles.joined(separator: ";"))">\#(piece)</span>"# }
            html += piece
        }
        return html
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "  ", with: " &nbsp;")
    }
}

// MARK: - Format state

/// What the Format panel shows for the cursor or selection.
struct FormatState: Equatable {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var font = DS.Compose.emailFont
    var size = DS.Compose.emailSize
    /// Index into the palette, nil when the color isn't one of the five.
    var colorIndex: Int? = 0
    var list: String?
    var quote = false
    var indent = 0

    init() {}

    init(attributes: [NSAttributedString.Key: Any]) {
        let font = attributes[.font] as? UIFont ?? ComposeText.defaultFont
        let traits = font.fontDescriptor.symbolicTraits
        bold = traits.contains(.traitBold)
        italic = traits.contains(.traitItalic)
        underline = (attributes[.underlineStyle] as? Int ?? 0) != 0
        strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
        self.font = DS.Compose.EmailFont.of(font)
        size = font.pointSize
        let color = (attributes[.foregroundColor] as? UIColor ?? ComposeText.ink).cssHex
        colorIndex = DS.Compose.EmailColor.palette.firstIndex { UIColor(hex: $0).cssHex == color }
        list = attributes[.pmList] as? String
        quote = attributes[.pmQuote] != nil
        indent = attributes[.pmIndent] as? Int ?? 0
    }
}
