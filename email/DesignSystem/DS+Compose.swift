import SwiftUI
import UIKit

/// Compose tokens (SPEC C7). Geometry, type and the email-paper colors that the compose screen alone uses.
extension DS {
    enum Compose {

        // MARK: Header

        static let headerTop: CGFloat = Space.s8
        static let side: CGFloat = Space.screenH
        static let sendHeight: CGFloat = Size.buttonS
        static let sendIcon: CGFloat = 18
        static let sendPadH: CGFloat = Space.s16
        static let title = TextStyle(face: .archivoBlack, size: 18, lineHeight: 22, tracking: 0, relativeTo: .headline)
        static let sendLabel = TextStyle.body.weight(.extraBold)

        // MARK: State 1: fields card

        static let blockGap: CGFloat = Space.s16
        static let fieldsRadius: CGFloat = Radius.r24
        static let rowMinHeight: CGFloat = 48
        static let rowPadH: CGFloat = Space.s16
        static let rowPadV: CGFloat = Space.s8
        static let labelWidth = Message.detailLabelWidth + Space.rowGap
        static let rule: CGFloat = 1
        static let fieldLabel = TextStyle.label
        static let fieldText = TextStyle.bodyL.size(16, lineHeight: 22)
        static let hint = TextStyle.caption.weight(.semibold)
        static let fromChipHeight: CGFloat = 30
        static let fromChipBadge: CGFloat = 22
        static let chipText = TextStyle.label.weight(.bold)
        static let tokenHeight: CGFloat = 30
        static let tokenAvatar: CGFloat = 22
        static let tokenInitials: CGFloat = 9
        static let tokenGap: CGFloat = Space.s4
        static let tokenPadLeading: CGFloat = Space.s4
        static let tokenPadTrailing: CGFloat = Space.s12

        // Suggestions
        static let suggestionsLabel = TextStyle.caption.weight(.extraBold)
        static let suggestionRow: CGFloat = 56
        static let suggestionAvatar = Message.pillAvatar
        static let suggestionGap = Space.s16
        static let suggestionInitials = Message.pillInitials
        static let suggestionName = TextStyle.body.weight(.extraBold)
        static let suggestionAddress = TextStyle.caption.weight(.medium)
        static let suggestionMax = 4

        // MARK: State 2: summary pill and the email

        static let pillHeight: CGFloat = 56
        static let pillRadius: CGFloat = Radius.r28
        static let pillAvatar = Message.pillAvatar
        static let pillInitials = Message.pillInitials
        static let pillAvatarOverlap: CGFloat = -14
        static let pillAvatarMax = 3
        static let pillChevron: CGFloat = 40
        static let pillPad: CGFloat = Space.s8
        static let pillTitle = TextStyle.label.weight(.extraBold)
        static let pillSubject = TextStyle.caption.weight(.medium)

        static let bodyRadius: CGFloat = Message.emailRadius
        /// The email's inner padding.
        static let bodyPadding: CGFloat = Space.s16
        static let quotedToggle = TextStyle.caption.weight(.bold)
        static let quoteBar: CGFloat = 2
        static let quoteIndent: CGFloat = Space.s12

        // MARK: Toolbar (input accessory)

        static let toolbarSide = side
        static let toolbarGap: CGFloat = Space.s8
        static let toolbarPadV: CGFloat = Space.s8
        static let toolbarButton: CGFloat = Size.buttonS
        static let toolbarIcon: CGFloat = 20
        static let aaStyle = TextStyle(face: .archivoBlack, size: 17, lineHeight: 20, tracking: 0, relativeTo: .body)
        static let aiButtonIcon: CGFloat = 16
        static let aiButtonLabel = TextStyle.label.weight(.extraBold)
        /// Toolbar height: the 44 pt row and 8 pt above and below.
        static var toolbarHeight: CGFloat { toolbarButton + toolbarPadV * 2 }

        // MARK: Panels (input views)

        static let panelDefaultHeight: CGFloat = 336
        static let panelPadding: CGFloat = Space.s16
        static let panelGap: CGFloat = Space.s12
        static let panelTitle = title
        static let panelDone = TextStyle.body.weight(.extraBold)
        static let toggleHeight: CGFloat = 48
        static let toggleRadius: CGFloat = 16
        static let toggleText = TextStyle.bodyStrong
        static let swatch: CGFloat = 36
        static let swatchRing: CGFloat = 2
        static let listButton: CGFloat = 48
        static let listIcon: CGFloat = 18
        static let stepperText = TextStyle.label.weight(.extraBold)

        static let photoRadius: CGFloat = 14
        static let photoRing: CGFloat = 3
        static let photoBadge: CGFloat = 22
        static let photoCount = 4
        static let attachButtonHeight: CGFloat = 52
        static let attachButtonRadius: CGFloat = Radius.r18
        static let attachButtonIcon: CGFloat = 20
        static let attachButtonLabel = TextStyle.body.weight(.extraBold)

        // MARK: Attachments in the email

        static let attachmentRadius: CGFloat = 14
        static let attachmentPadV: CGFloat = Space.s8
        static let attachmentPadH: CGFloat = Space.s12
        static let attachmentThumb: CGFloat = 36
        static let attachmentThumbRadius: CGFloat = 8
        static let attachmentGap: CGFloat = Space.s8
        static let fileName = SwiftUI.Font.custom(emailFont.rawValue, fixedSize: 13).weight(.semibold)
        static let fileMeta = SwiftUI.Font.custom(emailFont.rawValue, fixedSize: 13)
        static let fileType = SwiftUI.Font.custom(emailFont.rawValue, fixedSize: 10).weight(.bold)
        static let attachmentRemove: CGFloat = 12

        // MARK: State 5: AI prompt card

        static let aiCardRadius: CGFloat = Radius.r26
        static let aiCardPadding: CGFloat = Space.s16
        static let aiCardGap: CGFloat = Space.s8
        static let aiCardTitle = TextStyle.cardTitle
        static let aiPrompt = TextStyle.bodyL.weight(.medium).size(16, lineHeight: 22)
        static let aiPromptMaxLines = 5
        static let toneChip: CGFloat = 36
        static let toneChipPadH: CGFloat = Space.s16
        static let chipLabel = TextStyle.label.weight(.extraBold)
        static let contextNote = TextStyle.micro.weight(.semibold)
        static let writeItHeight: CGFloat = Size.buttonS
        static let writeItIcon: CGFloat = 15
        static let aiError = TextStyle.caption.weight(.bold)

        // MARK: State 6: AI draft in place

        static let aiTagHeight: CGFloat = 26
        static let aiTagIcon: CGFloat = 13
        static let aiTagLeading: CGFloat = Space.s16
        static let aiTagPadH: CGFloat = Space.s12
        static let aiTagText = TextStyle.micro.weight(.extraBold)
        static let refineChip: CGFloat = 36
        static let aiBarBottom: CGFloat = Space.s32
        static let aiBarButton: CGFloat = Size.buttonM
        static let aiBarLabel = TextStyle.bodyStrong

        // MARK: Motion

        /// C7: every state change is this spring, interruptible; Reduce Motion swaps in a 150 ms cross-fade.
        static let spring = Motion.standard

        static func animation(reduceMotion: Bool) -> Animation {
            Motion.resolve(spring, reduceMotion: reduceMotion)
        }

        // MARK: Timing and limits

        /// Local autosave 2 s after the last change; provider Drafts every 15 s and on close.
        static let autosaveDelay = Duration.seconds(2)
        static let providerSyncInterval = Duration.seconds(15)
        /// Each AI piece appends as it lands; the editor redraws at most this often.
        static let streamFlush = Duration.milliseconds(40)

        /// Attachment limits per provider, in bytes (C7: Gmail 25 MB, Outlook and iCloud about 20 MB).
        static func attachmentLimit(_ kind: AccountKind) -> Int {
            kind == .gmail ? 25 * 1_048_576 : 20 * 1_048_576
        }

        // MARK: The email's own fonts and colors

        enum EmailFont: String, CaseIterable, Identifiable, Codable {
            case helvetica = "Helvetica"
            case georgia = "Georgia"
            case times = "Times New Roman"
            case courier = "Courier"
            case system = "System"

            var id: String { rawValue }

            func uiFont(size: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
                var font: UIFont
                switch self {
                case .system: font = .systemFont(ofSize: size)
                case .helvetica: font = UIFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)
                case .georgia: font = UIFont(name: "Georgia", size: size) ?? .systemFont(ofSize: size)
                case .times: font = UIFont(name: "TimesNewRomanPSMT", size: size) ?? .systemFont(ofSize: size)
                case .courier: font = UIFont(name: "Courier", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
                }
                var traits = font.fontDescriptor.symbolicTraits
                if bold { traits.insert(.traitBold) }
                if italic { traits.insert(.traitItalic) }
                if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: descriptor, size: size)
                }
                return font
            }

            /// The CSS font stack for the sent HTML.
            var css: String {
                switch self {
                case .helvetica: "Helvetica, Arial, sans-serif"
                case .georgia: "Georgia, serif"
                case .times: "'Times New Roman', Times, serif"
                case .courier: "Courier, monospace"
                case .system: "-apple-system, Helvetica, Arial, sans-serif"
                }
            }

            static func of(_ font: UIFont) -> EmailFont {
                let family = font.familyName
                if family.hasPrefix("Georgia") { return .georgia }
                if family.hasPrefix("Times") { return .times }
                if family.hasPrefix("Courier") { return .courier }
                if family.hasPrefix("Helvetica") { return .helvetica }
                return .system
            }
        }

        static let emailFont = EmailFont.helvetica
        static let emailSize: CGFloat = 16
        static let emailLineHeight: CGFloat = 1.55
        static let emailSizes: [CGFloat] = [12, 14, 16, 18, 22, 28]

        /// Emails are written on white in both themes, like the message view (B1 `emailPaper`).
        enum EmailColor {
            static let paper = DS.Color.emailPaper
            static let ink = SwiftUI.Color(hex: 0x111111)
            static let placeholder = SwiftUI.Color(hex: 0x9A9A9A)
            static let attachmentFill = SwiftUI.Color(hex: 0xF4F4F2)
            static let meta = SwiftUI.Color(hex: 0x777777)
            static let quote = SwiftUI.Color(hex: 0x555555)
            static let quoteBar = SwiftUI.Color(hex: 0xC8C8C4)
            static let pdfInk = SwiftUI.Color(hex: 0xB5473A)
            static let pdfFill = SwiftUI.Color(hex: 0xF4E1DD)
            /// A file tile for anything that isn't a PDF or an image.
            static let fileInk = SwiftUI.Color(hex: 0x5A5F66)
            static let fileFill = SwiftUI.Color(hex: 0xE6E7E9)
            /// The Format panel's five text colors, black first.
            static let palette: [UInt32] = [0x111111, 0x2F7D4F, 0x2E5AAC, 0xB5473A, 0x7A7F86]
            static let paletteNames = ["Black", "Green", "Blue", "Red", "Gray"]
        }
    }
}

extension SwiftUI.Color {
    /// Only for DS token definitions.
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension UIColor {
    /// Only for DS token definitions.
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// "#2f7d4f" for the sent HTML.
    var cssHex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int(red * 255), Int(green * 255), Int(blue * 255))
    }
}
