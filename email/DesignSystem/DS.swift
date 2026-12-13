import SwiftUI
import CoreText

/// Design-system tokens (SPEC.md Part B). View code should only reference
/// colors, fonts, radii, spacing and sizes through these enums.
enum DS {

    // MARK: - B1. Colors

    /// Backed by Color Sets in `Assets.xcassets/Colors` with Any / Dark variants.
    enum Color {
        static let bg = SwiftUI.Color(.dsBg)
        static let card = SwiftUI.Color(.dsCard)
        static let sunken = SwiftUI.Color(.dsSunken)
        static let sunkenSoft = SwiftUI.Color(.dsSunkenSoft)
        static let ink = SwiftUI.Color(.dsInk)
        static let muted = SwiftUI.Color(.dsMuted)
        static let line = SwiftUI.Color(.dsLine)
        static let primary = SwiftUI.Color(.dsPrimary)
        static let onPrimary = SwiftUI.Color(.dsOnPrimary)
        static let primaryDeep = SwiftUI.Color(.dsPrimaryDeep)
        static let onPrimarySoft = SwiftUI.Color(.dsOnPrimarySoft)
        static let soft = SwiftUI.Color(.dsSoft)
        static let softInk = SwiftUI.Color(.dsSoftInk)
        static let link = SwiftUI.Color(.dsLink)
        static let scrim = SwiftUI.Color(.dsScrim)
        static let stack1 = SwiftUI.Color(.dsStack1)
        static let stack2 = SwiftUI.Color(.dsStack2)
        /// Swipe actions (C4.2): a fill and the text/icon color used on it. Every pair is ≥ 4.5:1 in both themes.
        /// `swipeDelete` also fills other destructive controls (Empty Trash).
        static let swipeDelete = SwiftUI.Color(.dsSwipeDelete)
        static let onSwipeDelete = SwiftUI.Color(.dsOnSwipeDelete)
        static let swipeArchive = SwiftUI.Color(.dsSwipeArchive)
        static let onSwipeArchive = SwiftUI.Color(.dsOnSwipeArchive)
        static let swipeRead = SwiftUI.Color(.dsSwipeRead)
        static let onSwipeRead = SwiftUI.Color(.dsOnSwipeRead)
        static let swipePin = SwiftUI.Color(.dsSwipePin)
        static let onSwipePin = SwiftUI.Color(.dsOnSwipePin)
        static let swipeSnooze = SwiftUI.Color(.dsSwipeSnooze)
        static let onSwipeSnooze = SwiftUI.Color(.dsOnSwipeSnooze)
        static let swipeMove = SwiftUI.Color(.dsSwipeMove)
        static let onSwipeMove = SwiftUI.Color(.dsOnSwipeMove)
        static let swipeUnsubscribe = SwiftUI.Color(.dsSwipeUnsubscribe)
        static let onSwipeUnsubscribe = SwiftUI.Color(.dsOnSwipeUnsubscribe)
        /// Accents (B1, Dec 10). Oat chai: a warm fill for big surfaces (a card, a badge, an
        /// illustration); by day it's too close to `bg` for buttons, lines or small marks.
        static let oatChai = SwiftUI.Color(.dsOatChai)
        static let onOatChai = SwiftUI.Color(.dsOnOatChai)
        /// Fernwood green: the deep green, for a weighty surface that should feel calm and grounded.
        static let fernwood = SwiftUI.Color(.dsFernwood)
        static let onFernwood = SwiftUI.Color(.dsOnFernwood)
        /// Pop (raspberry): green's opposite on the color wheel. Rare by design: at most one small
        /// thing per screen that must catch the eye. Never a fill for big areas, never for errors.
        static let pop = SwiftUI.Color(.dsPop)
        static let onPop = SwiftUI.Color(.dsOnPop)
        static let tintGreen = SwiftUI.Color(.dsTintGreen)
        static let tintBlue = SwiftUI.Color(.dsTintBlue)
        static let tintAmber = SwiftUI.Color(.dsTintAmber)
        static let tintPurple = SwiftUI.Color(.dsTintPurple)
        static let onTint = SwiftUI.Color(.dsOnTint)
        /// The page an email is drawn on. Emails are designed for white, so it's white in both themes.
        static let emailPaper = SwiftUI.Color.white
        /// Unsubscribe outline text: `primary` by day, `link` by night (B1 note).
        static let unsubscribeInk = SwiftUI.Color(.dsUnsubscribeInk)

        /// The four avatar tints, in a fixed order so hashing is stable.
        static let avatarTints: [SwiftUI.Color] = [tintGreen, tintBlue, tintAmber, tintPurple]

        /// Picks an avatar tint from a stable hash of the sender's email.
        /// (`String.hashValue` is seeded per launch, so use FNV-1a instead.)
        static func avatarTint(for email: String) -> SwiftUI.Color {
            var hash: UInt32 = 2_166_136_261
            for byte in email.lowercased().utf8 {
                hash = (hash ^ UInt32(byte)) &* 16_777_619
            }
            return avatarTints[Int(hash % UInt32(avatarTints.count))]
        }
    }

    // MARK: - B2. Typography

    enum Font {
        /// Bundled font files. PostScript names come from the static Bitter
        /// instances in `Resources/Fonts` (exported with the "BitterThin" family name).
        enum Face: String, CaseIterable {
            case archivoBlack = "ArchivoBlack-Regular"
            case bitterRegular = "BitterThin-Regular"
            case bitterMedium = "BitterThin-Medium"
            case bitterSemiBold = "BitterThin-SemiBold"
            case bitterBold = "BitterThin-Bold"
            case bitterExtraBold = "BitterThin-ExtraBold"

            var fileName: String {
                switch self {
                case .archivoBlack: "ArchivoBlack-Regular"
                case .bitterRegular: "Bitter-Regular"
                case .bitterMedium: "Bitter-Medium"
                case .bitterSemiBold: "Bitter-SemiBold"
                case .bitterBold: "Bitter-Bold"
                case .bitterExtraBold: "Bitter-ExtraBold"
                }
            }
        }

        /// Bitter weights used across the body styles.
        enum Weight {
            case regular, medium, semibold, bold, extraBold

            var face: Face {
                switch self {
                case .regular: .bitterRegular
                case .medium: .bitterMedium
                case .semibold: .bitterSemiBold
                case .bold: .bitterBold
                case .extraBold: .bitterExtraBold
                }
            }
        }

        /// Registers the bundled fonts with Core Text. Runtime registration works
        /// for the app, previews and every platform the target builds for.
        static func registerFonts() {
            _ = registration
        }

        private static let registration: Void = {
            for face in Face.allCases {
                guard let url = Bundle.main.url(forResource: face.fileName, withExtension: "ttf") else {
                    assertionFailure("Missing font file \(face.fileName).ttf")
                    continue
                }
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }()

        /// Avatar initials: Archivo Black at a fixed size (doesn't scale with Dynamic Type).
        static func initials(_ size: CGFloat) -> SwiftUI.Font {
            .custom(Face.archivoBlack.rawValue, fixedSize: size)
        }

        /// A Bitter font at an arbitrary size, scaling relative to `textStyle`.
        static func bitter(_ size: CGFloat, _ weight: Weight, relativeTo textStyle: SwiftUI.Font.TextStyle = .body) -> SwiftUI.Font {
            .custom(weight.face.rawValue, size: size, relativeTo: textStyle)
        }

        /// Archivo Black at an arbitrary size, scaling relative to `textStyle`.
        static func archivo(_ size: CGFloat, relativeTo textStyle: SwiftUI.Font.TextStyle = .body) -> SwiftUI.Font {
            .custom(Face.archivoBlack.rawValue, size: size, relativeTo: textStyle)
        }
    }

    /// A complete text style: face, size, line height, tracking and Dynamic Type anchor.
    /// Apply with `.textStyle(_:)`.
    struct TextStyle {
        let face: Font.Face
        let size: CGFloat
        let lineHeight: CGFloat
        let tracking: CGFloat
        let relativeTo: SwiftUI.Font.TextStyle

        var font: SwiftUI.Font {
            .custom(face.rawValue, size: size, relativeTo: relativeTo)
        }

        /// Returns the same style in a different Bitter weight (for tokens that list several weights).
        func weight(_ weight: Font.Weight) -> TextStyle {
            TextStyle(face: weight.face, size: size, lineHeight: lineHeight, tracking: tracking, relativeTo: relativeTo)
        }

        /// Returns the same style at a different size, keeping the line-height ratio.
        func size(_ newSize: CGFloat, lineHeight newLineHeight: CGFloat? = nil) -> TextStyle {
            TextStyle(face: face, size: newSize, lineHeight: newLineHeight ?? lineHeight / size * newSize, tracking: tracking, relativeTo: relativeTo)
        }

        /// Every page title (tab and pushed screens) shares this face and size and sits in a 44 pt row,
        /// so titles land on the same line across screens (Dec 10 grid).
        static let pageTitle = displayL
        /// The one line under a page title ("4 need you · 23 unread · Thu, Dec 10", Ask's tagline).
        static let pageSubline = label.size(16).weight(.bold)
        static let displayXL = TextStyle(face: .archivoBlack, size: 44, lineHeight: 44, tracking: -1, relativeTo: .largeTitle)
        static let displayL = TextStyle(face: .archivoBlack, size: 40, lineHeight: 40, tracking: -1, relativeTo: .largeTitle)
        static let displayNum = TextStyle(face: .archivoBlack, size: 48, lineHeight: 48, tracking: -1, relativeTo: .largeTitle)
        static let titleL = TextStyle(face: .archivoBlack, size: 30, lineHeight: 32, tracking: -0.5, relativeTo: .title)
        static let titleM = TextStyle(face: .archivoBlack, size: 28, lineHeight: 29, tracking: -0.5, relativeTo: .title)
        static let titleS = TextStyle(face: .archivoBlack, size: 26, lineHeight: 29, tracking: -0.3, relativeTo: .title2)
        static let heading = TextStyle(face: .archivoBlack, size: 24, lineHeight: 28, tracking: 0, relativeTo: .title2)
        static let section = TextStyle(face: .archivoBlack, size: 20, lineHeight: 24, tracking: 0, relativeTo: .title3)
        static let cardTitle = TextStyle(face: .archivoBlack, size: 16, lineHeight: 20, tracking: 0, relativeTo: .headline)
        static let bodyL = TextStyle(face: .bitterRegular, size: 16, lineHeight: 25.6, tracking: 0, relativeTo: .body)
        /// A line from a letter (widget): the body serif, larger, read like a note.
        static let letter = TextStyle(face: .bitterRegular, size: 18, lineHeight: 26, tracking: 0, relativeTo: .body)
        static let bodyStrong = TextStyle(face: .bitterExtraBold, size: 16, lineHeight: 22, tracking: 0, relativeTo: .body)
        /// Default SemiBold; use `.weight(.medium)` for summary text, `.weight(.extraBold)` for buttons and chips.
        static let body = TextStyle(face: .bitterSemiBold, size: 15, lineHeight: 22, tracking: 0, relativeTo: .callout)
        /// Default SemiBold; `.weight(.bold / .extraBold)` for group labels and links.
        static let label = TextStyle(face: .bitterSemiBold, size: 14, lineHeight: 20, tracking: 0, relativeTo: .subheadline)
        /// Default Regular; `.weight(.semibold)` for times and counts.
        static let caption = TextStyle(face: .bitterRegular, size: 13, lineHeight: 18, tracking: 0, relativeTo: .footnote)
        /// Message pill, expanded: the full subject.
        static let messageSubject = TextStyle(face: .archivoBlack, size: 22, lineHeight: 25.3, tracking: -0.3, relativeTo: .title2)
        static let micro = TextStyle(face: .bitterBold, size: 12, lineHeight: 16, tracking: 0, relativeTo: .caption)
    }

    // MARK: - B3. Shape, spacing, sizes, borders

    enum Radius {
        static let r18: CGFloat = 18
        static let r22: CGFloat = 22
        static let r24: CGFloat = 24
        static let r26: CGFloat = 26
        static let r28: CGFloat = 28
        static let r30: CGFloat = 30
        static let r36: CGFloat = 36
    }

    /// One spacing scale for every gap, padding and margin (B3): 4 · 8 · 12 · 16 · 24 · 32, nothing else.
    /// Structure (screen margins, gaps between blocks, card padding) uses multiples of 8. 4 and 12 are
    /// only for tight gaps inside a group (title + subtitle, icon + label, a control's own padding).
    /// Bigger text gets more room: display and title cards pad 24, body rows 12/16.
    enum Space {
        // The scale.
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32

        // Roles, each one step of the scale.
        /// Screen side margins.
        static let screenH: CGFloat = s16
        /// Between blocks on a screen.
        static let stack: CGFloat = s16
        /// Between major sections (a heading's space above it).
        static let section: CGFloat = s24
        static let rowGap: CGFloat = s8
        static let chipGap: CGFloat = s8
        static let tagGap: CGFloat = s8
        /// Icon + label, avatar + text: the tight gap inside a component.
        static let inner: CGFloat = s12
        /// Title + subtitle, sender + subject.
        static let tight: CGFloat = s4
        /// Extra space below the top safe area on every screen.
        static let topInset: CGFloat = s8
        /// Cards whose text is display or title size (hero, Ask answer, Drop card, empty states).
        static let cardPadHero: CGFloat = s24
        /// Cards whose text is body size (Message summary, widgets).
        static let cardPadAnswer: CGFloat = s16
        static let cardPadDrop: CGFloat = s24
        static let rowPadV: CGFloat = s12
        static let rowPadH: CGFloat = s16
        /// The inset between a grouped container and its rows (settings groups, sheet lists).
        static let groupInset: CGFloat = s4
        /// Native sheet content: 24 above the heading (clear of the system grabber), 16 elsewhere.
        static let sheet = EdgeInsets(top: s24, leading: s16, bottom: s16, trailing: s16)
        /// Scroll room under content on tab screens, so the last row clears the floating bottom bar.
        static let barClearance: CGFloat = Size.barItem + s32 + s16
    }

    enum Size {
        static let iconButton: CGFloat = 44
        static let avatarRow: CGFloat = 44
        static let avatarChip: CGFloat = 40
        static let avatarSettings: CGFloat = 36
        static let chip: CGFloat = 44
        static let fieldSearch: CGFloat = 50
        static let fieldAsk: CGFloat = 56
        static let questionWidth: CGFloat = 290
        static let fieldReply: CGFloat = 60
        static let buttonL: CGFloat = 56
        static let buttonM: CGFloat = 48
        static let buttonS: CGFloat = 44
        static let buttonXS: CGFloat = 40
        static let barItem: CGFloat = 64
        static let tabItem: CGFloat = 48
        static let actionCircle: CGFloat = 64
        static let doneCheck: CGFloat = 104
        static let minHit: CGFloat = 44
        /// Provider logos: share of an account badge's diameter, and the logo inside a row's account tag.
        static let badgeLogoRatio: CGFloat = 0.46
        static let tagLogo: CGFloat = 12
        /// A Settings row, and a text field standing in for one.
        static let settingsRow: CGFloat = 52
        /// The `pop` "new" dot.
        static let newDot: CGFloat = 8
        static let grabber = CGSize(width: 40, height: 5)
        /// The `card` circle behind the Inbox title's chevron.
        static let chevronCircle: CGFloat = 32
        /// The + beside a filter tray group's label (C2.1): 32 drawn, 44 touch (6 each side).
        static let groupToggle: CGFloat = 32
        static let groupToggleHitInset: CGFloat = 6
        /// Long-press preview card width (C4.3).
        static let previewWidth: CGFloat = 350
        /// Pull distance that triggers refresh (C4.5).
        static let refreshTrigger: CGFloat = 64
        /// Inbox scroll offset after which the compact header pins (C4.5): about where the large title
        /// has slid under the status bar. The large title fades out over the same distance.
        static let compactHeaderOffset: CGFloat = 56
    }

    /// Count badge (filter button, More filters): min 24×24 `primary` capsule, nudged up and out by 2.
    enum Badge {
        static let min: CGFloat = 24
        static let offset: CGFloat = 2
    }

    enum Border {
        /// Hairline `line` border on floating and card-on-card elements.
        static let hairline: CGFloat = 1.5
        /// `primary` emphasis border (Ask input, selected switcher row, Unsubscribe).
        static let emphasis: CGFloat = 2
    }

    /// Icon sizes (B3). Paper Mail icons (`PMIcon`) sit on a 24 pt grid with a 2 pt stroke.
    enum Icon {
        /// Bottom bar tabs, swipe reveals, the Message view's bar.
        static let bar: CGFloat = 22
        /// The filter circle (SF Symbol size; the Morning Drop arrows still use it).
        static let barLarge: CGFloat = 24
        // A Paper Mail icon's drawing fills about 18 of its 24 pt frame, where an SF Symbol's ink runs
        // about its point size. The bottom bar draws them larger so they read at the size the old
        // symbols did (tray / magnifyingglass at 22, slider at 24, pencil at 26).
        /// Bottom-bar tabs.
        static let barTab: CGFloat = 28
        /// Swipe reveals and the Message view's bar (old symbols at 22).
        static let barAction: CGFloat = 28
        /// Header and icon buttons, sheet rows (old symbols at 20).
        static let buttonIcon: CGFloat = 26
        /// Switcher folders and the selection bar (old symbols at 18).
        static let rowIcon: CGFloat = 24
        /// Menu and context-menu items: drawn at this size, shown as is by the system menu.
        static let menu: CGFloat = 26
        /// The filter circle.
        static let barFilter: CGFloat = 30
        /// The compose circle.
        static let compose: CGFloat = 30
        /// Header and icon buttons (44 pt circles), sheet rows.
        static let button: CGFloat = 20
        /// Empty-state art inside its 64 pt circle.
        static let emptyState: CGFloat = 28
        /// Switcher folders, the selection bar, Ask examples.
        static let small: CGFloat = 18
        /// Inline with text.
        static let label: CGFloat = 16
        /// The chevron beside the compact Inbox title.
        static let inlineChevron: CGFloat = 12
    }

    // MARK: - C11. Motion

    enum Motion {
        // Speed rules (C11): every animation is a spring of 0.35 s or less (opacity-only fades may ease
        // out), nothing linear, nothing waits for the network.

        /// Press-down feedback: starts the moment a finger lands.
        static let tap = Animation.spring(response: 0.16, dampingFraction: 0.8)
        static let tapScale: CGFloat = 0.97
        static let pressedOpacity = 0.72
        static let quick = Animation.spring(response: 0.25, dampingFraction: 0.9)
        static let standard = Animation.spring(response: 0.32, dampingFraction: 0.86)
        static let emphasis = Animation.spring(response: 0.35, dampingFraction: 0.7)
        /// Account switcher morph (C2.2): title ⇄ panel, row slides, content swap.
        static let accountMorph = Animation.spring(response: 0.34, dampingFraction: 0.86)
        /// A mailbox's folders unfolding in the switcher (and a label's children): no bounce, so the rows
        /// below are pushed rather than flicked.
        static let folderExpand = Animation.spring(response: 0.35, dampingFraction: 0.94)
        /// Success pulse: scale 1 → 1.15 → 1 on the confirming icon (toasts, pin, created labels).
        static let pulse = Animation.spring(response: 0.35, dampingFraction: 0.6)
        static let pulseScale: CGFloat = 1.15
        /// Icon swaps (pin/unpin, read/unread, refresh states): a blurred replace, never a hard swap.
        static let iconSwap = Animation.easeOut(duration: 0.2)
        /// Used often → animate less (C11 "frequency of use"): after this many opens, sheets and menus
        /// use `frequent` instead of their full spring.
        static let fullAnimationUses = 2
        static let frequent = Animation.spring(response: 0.18, dampingFraction: 0.95)
        /// Skeleton shimmer sweep (ambient; static under Reduce Motion).
        static let shimmer = Animation.easeInOut(duration: 1.1).repeatForever(autoreverses: false)
        /// Per-row delay when the switcher opens (top to bottom) and closes (bottom to top).
        static let openStagger: Double = 0.03
        static let closeStagger: Double = 0.02
        /// Rows below row 1 start fading in once they've slid this long (clear of row 1).
        static let rowRevealDelay: Double = 0.06
        /// Row 1's fill and badge wait this long, until the travelling name has moved past the badge.
        static let badgeRevealDelay: Double = 0.15
        /// Scrim fade and content scale behind the switcher.
        static let dim = Animation.easeOut(duration: 0.12)
        /// Reduce Motion replacement for springs: a 150 ms cross-fade (C11).
        static let reduced = Animation.easeInOut(duration: 0.15)

        /// Rubber-band past an edge (C11): resistance grows with distance and never exceeds `limit`, so
        /// a drag the wrong way gives a little and springs back instead of stopping dead.
        static func rubberBand(_ distance: CGFloat, limit: CGFloat = 60) -> CGFloat {
            let sign: CGFloat = distance < 0 ? -1 : 1
            let d = abs(distance)
            return sign * limit * (1 - 1 / (d / limit * 0.55 + 1))
        }

        /// The animation for something opened often: its full spring for the first
        /// `fullAnimationUses` times, then `frequent` (C11 "frequency of use").
        static func byUse(_ key: String, full: Animation, frequent: Animation = Motion.frequent) -> Animation {
            UserDefaults.standard.integer(forKey: "motionUses." + key) < fullAnimationUses ? full : frequent
        }

        static func recordUse(_ key: String) {
            let defaultsKey = "motionUses." + key
            let uses = UserDefaults.standard.integer(forKey: defaultsKey)
            if uses <= fullAnimationUses { UserDefaults.standard.set(uses + 1, forKey: defaultsKey) }
        }

        /// Returns `animation`, or the 150 ms cross-fade when Reduce Motion is on.
        static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
            reduceMotion ? reduced : animation
        }
    }

    /// Message view geometry (B5 Message, C5).
    enum Message {
        /// Header pill: 8 below the top safe area, 16 from the sides (the screen margin), 64 high,
        /// padding 8, spacing 12.
        static let pillTop: CGFloat = Space.s8
        static let chromeSide: CGFloat = Space.screenH
        static let pillHeight: CGFloat = 64
        static let pillPadding: CGFloat = Space.s8
        static let pillSpacing: CGFloat = Space.s12
        static let pillAvatar: CGFloat = 36
        static let pillInitials: CGFloat = 14
        /// Expanded card content: inner padding 4 / 8, spacing 4; 44 pt label column.
        static let detailInsetV: CGFloat = Space.s4
        static let detailInsetH: CGFloat = Space.s8
        static let detailSpacing: CGFloat = Space.s4
        static let detailLabelWidth: CGFloat = 44
        static let summaryGap: CGFloat = Space.s8
        static let summaryPadding: CGFloat = Space.s16
        static let summarySpacing: CGFloat = Space.s8
        /// Bottom action bar: 56 high, spacing 8, on the bottom safe area.
        static let barHeight: CGFloat = 56
        static let barSpacing: CGFloat = Space.s8
        /// The email at rest: in from each side by the screen margin, radius 10. Both reach 0 over 80 pt of scroll.
        static let emailInset: CGFloat = Space.screenH
        static let emailRadius: CGFloat = 10
        static let growDistance: CGFloat = 80
        /// Pull down past this at the top to go back to the list.
        static let pullToDismiss: CGFloat = 100
        /// Space between the chrome and the email at rest.
        static let chromeGap: CGFloat = Space.s8
        static let scrollEndGap: CGFloat = Space.s16
        /// Loading placeholder height and the plain-text email's padding (16) and body (Bitter 16 / 1.6).
        static let placeholderHeight: CGFloat = 420
        static let plainTextPadding: CGFloat = Space.s16
        static let plainTextSize: CGFloat = 16
        static let plainTextLineHeight: CGFloat = 1.6
        /// Body fade-in once rendered.
        static let reveal = Animation.easeOut(duration: 0.15)
        /// Header pill ⇄ card morph.
        static let pillMorph = Motion.accountMorph
    }

    /// Account switcher dropdown geometry (C2.2).
    /// Staging focus (C11): whatever sits behind a menu, sheet or the switcher dims under `scrim`, scales
    /// to 0.96 from the top and blurs slightly, instantly. Reduce Motion keeps the dim only.
    enum Focus {
        static let scale: CGFloat = 0.96
        static let blur: CGFloat = 2
    }

    /// Inbox title collapse (C4.5): the large title fades and shrinks toward its leading edge as it
    /// scrolls away, then a small centered title condenses in from where it was.
    enum CompactHeader {
        /// Large title scale once fully scrolled away (anchored leading).
        static let largeTitleScale: CGFloat = 0.9
        /// The compact title enters from this scale, offset toward the large title's corner, blurred.
        static let enterScale: CGFloat = 1.3
        static let enterOffset = CGSize(width: -36, height: 10)
        static let enterBlur: CGFloat = 4
        /// The compact bar's background: rounded bottom corners, feathered so there's no hard edge.
        static let bottomRadius: CGFloat = Radius.r30
        static let feather: CGFloat = 8
        /// Extra height below the bar so the feathered edge falls under the bar's content, not into it.
        static let backgroundBleed: CGFloat = 12
        /// The "Updated" stamp on the bar's trailing side shows this long after the bar appears, then fades.
        static let stampHold: Duration = .seconds(5)
    }

    /// Bottom fade behind Ask's input: a `bg` gradient, carried down through the home-indicator area.
    enum Fade {
        static let ask: CGFloat = 190
    }

    /// Bottom bar glass and shrink (C2): the filter button and tab pill are frosted, so the list shows
    /// through blurred; the bar shrinks while scrolling down or after a tap elsewhere.
    enum Bar {
        /// `card` laid over the material, so the bar keeps its color and icons stay legible.
        static let glassTint: Double = 0.55
        /// Bar scale while shrunk, anchored at the bottom.
        static let minimizedScale: CGFloat = 0.88
        /// Scroll distance in one direction before the bar changes state (ignores jitter).
        static let scrollSlop: CGFloat = 6
    }

    /// Filter tray morph (C2.1): the tray grows out of the filter button.
    /// FloatingSheet drag-to-dismiss: released past this distance, or flicked so it would travel past
    /// `dismissProjection`, the sheet closes; otherwise it springs back.
    enum Sheet {
        static let dismissDistance: CGFloat = 120
        static let dismissProjection: CGFloat = 300
    }

    enum Tray {
        /// The card's contents fading off the closing tray (leaving the button's glass, hairline and
        /// icon), or onto the opening one.
        static let copyFade = Animation.easeOut(duration: 0.12)
        /// The tray growing out of the filter button and folding back into it: no overshoot, so the
        /// fold lands on the button and stops there. Quicker once it's been used a couple of times (C11).
        static let morph = Animation.smooth(duration: 0.35)
        static let morphFrequent = Animation.smooth(duration: 0.24)
    }

    /// Shelf widgets (C3): the drawn parts of the signature widgets.
    enum Widget {
        /// Paper stack: each unread email is an envelope; the stack shows up to `envelopeMax`.
        static let envelope = CGSize(width: 72, height: 48)
        static let envelopeRadius: CGFloat = 8
        /// Each envelope sits this much higher than the one under it, tilted and nudged sideways
        /// alternately, so it reads as a loose pile.
        static let envelopeStep: CGFloat = 9
        static let envelopeTilt: Double = 5
        static let envelopeJitter: CGFloat = 4
        static let envelopeMax = 6
        /// Tide: the drawn band's height, the curve's stroke, the "now" dot.
        static let tideHeight: CGFloat = 56
        static let tideStroke: CGFloat = 2
        static let nowDot: CGFloat = 8
        /// New since: overlapping sender avatars.
        static let miniAvatar: CGFloat = 28
        static let miniAvatarOverlap: CGFloat = -8
        static let miniAvatarMax = 3
        /// Arrival clock: dial size, the empty middle, each hour's bar width.
        static let clockSize: CGFloat = 84
        static let clockInner: CGFloat = 20
        static let clockBar: CGFloat = 3
        /// A line from a letter: lines of the note shown in a square / wide slot.
        static let letterLinesSquare = 4
        static let letterLinesWide = 3
        /// Gallery widgets still waiting on AI sorting draw at this opacity.
        static let comingOpacity: Double = 0.5
        /// Settings → Widgets: each page rocks this far either way, Home Screen edit-mode style.
        static let jiggleAngle: Double = 0.6
        static let jiggle = Animation.easeInOut(duration: 0.14)
    }

    enum Switcher {
        /// Gap between a highlighted mailbox row and its unfolded folders (both can be current).
        static let highlightGap: CGFloat = Space.s8
        /// Row names are the 40 pt title text drawn at 60% (24 pt), so the morph scales instead of swapping fonts.
        static let rowNameScale: CGFloat = 0.6
        static let rowHeight: CGFloat = 60
        static let manageRowHeight: CGFloat = 48
        static let panelPadding: CGFloat = Space.s8
        /// Gap between the account rows and "Manage accounts".
        static let manageGap: CGFloat = Space.s8
        /// Rows start this far above their slot (plus their distance from row 1) and slide down.
        static let rowSlide: CGFloat = 12
        /// Content behind the open panel scales to this, anchored at the top.
        static let contentScale: CGFloat = Focus.scale
        /// Horizontal offset for the title name and inbox content when the mailbox changes.
        static let contentSlide: CGFloat = 24
        /// Swipe up this far on the panel to close it.
        static let dismissDrag: CGFloat = 40
        /// Horizontal swipe on the title that cycles the mailbox.
        static let cycleDrag: CGFloat = 40
        /// Folder and favorite rows: shorter than mailbox rows, names drawn at 45% (18 pt).
        static let folderRowHeight: CGFloat = 48
        static let folderNameScale: CGFloat = 0.45
        /// Each level of a nested label steps in this far.
        static let folderIndent: CGFloat = Space.s16
        /// Pages slide this far when the panel goes from mailboxes to folders and back.
        static let pageSlide: CGFloat = 40
        /// Space kept clear below the panel (bottom bar) when it caps its height and scrolls.
        static let panelBottomClearance: CGFloat = 120
        /// A long press on a mailbox row opens its folders.
        static let folderLongPress: Double = 0.4
    }

    /// Swipe-row geometry (C4.2).
    enum Swipe {
        /// Reveal at 25% of the row width, commit a full swipe at 55%.
        static let revealFraction: CGFloat = 0.25
        static let commitFraction: CGFloat = 0.55
        /// Width of each revealed pill when the row rests open.
        static let pillWidth: CGFloat = 80
        /// Pill labels hide below this width.
        static let labelMinWidth: CGFloat = 80
        static let pillGap: CGFloat = Space.s8
        /// Pill content inset from the edge it was revealed from.
        static let contentInset: CGFloat = Space.s16
        /// Icon scale while a full swipe is armed.
        static let armedIconScale: CGFloat = 1.15
    }
}

// MARK: - Helpers

extension View {
    /// Applies a full DS text style: font, tracking and line height.
    func textStyle(_ style: DS.TextStyle) -> some View {
        font(style.font)
            .tracking(style.tracking)
            .lineHeight(.multiple(factor: style.lineHeight / style.size))
    }
}

extension Shape where Self == RoundedRectangle {
    /// A continuous-corner rounded rectangle, the only rectangle shape the app uses.
    static func ds(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
}
