import AppKit
import MusterCore
import SwiftUI

/// Every color, size and curve the app uses. Views never hard-code a value.
enum Theme {
    // MARK: Surfaces

    /// Chat canvas.
    static let canvas = dynamic(light: 0xFFFFFF, dark: 0x1C1C1C)
    /// Sidebar: one step quieter than the canvas.
    static let sidebar = dynamic(light: 0xF6F5F2, dark: 0x151515)
    /// Assistant bubbles, search field.
    static let raised = dynamic(light: 0xF1F0EC, dark: 0x282828)
    /// The message field floats a touch above the canvas.
    static let composer = dynamic(light: 0xFFFFFF, dark: 0x242424)
    /// Selected sidebar row.
    static let selected = dynamic(light: 0xE9E8E3, dark: 0x252525)
    /// Hovered sidebar row and pressed controls.
    static let hover = dynamic(light: 0xEFEEEA, dark: 0x1D1D1D)
    /// Hairlines between regions.
    static let hairline = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.06)
    /// Borders of controls and cards, a step firmer than region hairlines.
    static let hairlineStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.1)

    // MARK: Text

    /// The outline of a field being typed in.
    static let focusRing = Color.accentColor.opacity(0.6)
    static let text = dynamic(light: 0x1F1F1E, dark: 0xECECEC)
    static let secondary = dynamic(light: 0x787774, dark: 0x8F8F8F)
    static let tertiary = dynamic(light: 0xA6A5A0, dark: 0x626262)

    /// The user's own bubble is the inverse of the canvas.
    static let userBubble = dynamic(light: 0x1F1F1E, dark: 0xECECEC)
    static let userText = dynamic(light: 0xFFFFFF, dark: 0x141414)

    static let danger = dynamic(light: 0xB4382F, dark: 0xF07A6E)
    /// Lines an edit added and removed, the only other place green and red appear.
    static let added = dynamic(light: 0x2E7D4F, dark: 0x6FCF97)
    static let removed = danger

    // MARK: Timeline

    /// An answer's bars: a brain at work in the text's own color, a tool a step quieter, and the
    /// wait for a brain's first word fainter still.
    static let barBrain = dynamic(light: 0x1F1F1E, dark: 0xECECEC, lightAlpha: 0.62, darkAlpha: 0.62)
    static let barTool = dynamic(light: 0x1F1F1E, dark: 0xECECEC, lightAlpha: 0.3, darkAlpha: 0.3)
    static let barWaiting = dynamic(light: 0x1F1F1E, dark: 0xECECEC, lightAlpha: 0.12, darkAlpha: 0.14)
    /// The slowest step, the one status color on the chart.
    static let barSlowest = dynamic(light: 0xC26A12, dark: 0xF0A050)
    static let barHeight: CGFloat = 10
    static let timelineLabel: CGFloat = 210

    // MARK: Composer

    /// A teammate, file, skill or app picked into the message field: blue and semibold, so it
    /// reads as something live rather than typed text.
    static let reference = dynamic(light: 0x2F6AD9, dark: 0x6FA3F7)
    static let referenceNS = dynamicNS(light: 0x2F6AD9, dark: 0x6FA3F7)
    /// The same, on the person's own bubble, which is the inverse of the canvas.
    static let referenceOnUser = dynamic(light: 0x9CC2F5, dark: 0x2558B8)
    static let textNS = dynamicNS(light: 0x1F1F1E, dark: 0xECECEC)
    static var bodyNS: NSFont { .systemFont(ofSize: 14) }
    static var bodyEmphasisNS: NSFont { .systemFont(ofSize: 14, weight: .semibold) }

    // MARK: Code

    /// A code block sits one step below the bubble it is in.
    static let codeBackground = dynamic(light: 0xF7F6F3, dark: 0x1A1A1A)
    static let codeBorder = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.07)
    /// Subtle pill behind inline `code` spans inside prose.
    static let inlineCode = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.055, darkAlpha: 0.085)

    /// Muted, warm syntax colors: readable, never louder than the reply around them.
    static func code(_ token: CodeToken) -> Color {
        switch token {
        case .plain: text
        case .keyword: dynamic(light: 0xA2367A, dark: 0xE38BC5)
        case .string: dynamic(light: 0x3E7B4A, dark: 0x9BCF8C)
        case .number: dynamic(light: 0x9A5B12, dark: 0xE7B26A)
        case .comment: tertiary
        case .type: dynamic(light: 0x2F6AA8, dark: 0x8DB8EC)
        case .added: added
        case .removed: removed
        }
    }

    static let codeFont = Font.system(size: 12.5, design: .monospaced)

    static func tint(_ tint: Tint) -> Color {
        switch tint {
        case .sage: dynamic(light: 0x4FA58E, dark: 0x5DBBA3)
        case .amber: dynamic(light: 0xE29A2E, dark: 0xF0AA42)
        case .iris: dynamic(light: 0x7A67EE, dark: 0x8F80F7)
        case .sky: dynamic(light: 0x3E82EC, dark: 0x5694F5)
        case .coral: dynamic(light: 0xE56B45, dark: 0xF07E5A)
        case .rose: dynamic(light: 0xD9577E, dark: 0xE86E92)
        case .mint: dynamic(light: 0x36B37E, dark: 0x45CC93)
        case .cobalt: dynamic(light: 0x475CE6, dark: 0x6277FF)
        case .orchid: dynamic(light: 0xC653C6, dark: 0xD96FD9)
        case .terracotta: dynamic(light: 0xB85D3B, dark: 0xCC704E)
        case .sand: dynamic(light: 0xC2A36B, dark: 0xD6B880)
        case .slate: dynamic(light: 0x6D7B8D, dark: 0x8695A8)
        }
    }

    // MARK: Type (SF Pro; tracking tightens as size grows)

    static let body = Font.system(size: 14)
    static let bodyEmphasis = Font.system(size: 14, weight: .semibold)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let rowDetail = Font.system(size: 12)
    static let folderTitle = Font.system(size: 12.5, weight: .semibold)
    /// A setting's name, a page in the Settings list, a group's heading.
    static let settingTitle = Font.system(size: 13.5, weight: .medium)
    /// The big number on a profile tile.
    static let statValue = Font.system(size: 21, weight: .semibold)
    static let meta = Font.system(size: 11.5).monospacedDigit()
    static let title = Font.system(size: 14, weight: .semibold)
    static let display = Font.system(size: 22, weight: .semibold)
    /// First-run setup headlines.
    static let onboardingHero = Font.system(size: 26, weight: .semibold)
    static let onboardingTitle = Font.system(size: 24, weight: .semibold)

    // Each size below is the one that place already had, named for what it does. Several sit half a
    // point apart (11, 11.5, 12, 12.5); bringing them onto one scale is a visual change, still to decide.

    /// A short note beside something: Failed, Needs you, a shortcut, the brain under a room message.
    static let caption = Font.system(size: 11)
    /// When a step ran, beside it.
    static let timestamp = Font.system(size: 11).monospacedDigit()
    /// The heading of a group inside a menu or the sidebar.
    static let menuSection = Font.system(size: 11, weight: .medium)
    /// A chip: a category, what a template brings, a day of the week.
    static let chip = Font.system(size: 11, weight: .medium)
    /// The bar over a code block or a page: its language and its buttons.
    static let codeHeader = Font.system(size: 11, weight: .medium)
    /// The title of a memory.
    static let memoryHeading = Font.system(size: 11, weight: .medium)
    /// A word that marks a place: New, a choice's letter, Edit over a photo.
    static let marker = Font.system(size: 11, weight: .semibold)
    /// A word on a capsule: Host, a teammate's role, Personal use only.
    static let tag = Font.system(size: 10.5, weight: .medium)
    /// A count beside a reaction or on the island.
    static let count = Font.system(size: 10.5, weight: .semibold).monospacedDigit()
    /// The unread count on an avatar.
    static let unreadCount = Font.system(size: 9.5, weight: .bold).monospacedDigit()
    /// The line under a brain in the brain menu.
    static let pickerDetail = Font.system(size: 10.5)
    /// A line under a name: a brain, a status, a quoted reply, lines left out.
    static let smallDetail = Font.system(size: 11.5)
    static var smallDetailNS: NSFont { .systemFont(ofSize: 11.5) }
    /// The menus under the chat's title: the brain, the folder.
    static let headerMenu = Font.system(size: 11.5)
    /// The menus under the composer: folder, thinking, approvals.
    static let footerMenu = Font.system(size: 11.5, weight: .medium)
    /// A quiet button or link inside a card: Show more, Copy as CSV.
    static let smallButton = Font.system(size: 11.5, weight: .medium)
    /// A section's heading in the teammate panel.
    static let panelHeading = Font.system(size: 11.5, weight: .medium)
    /// A state in words: Ready, After sign-in, a draft's status.
    static let statusLabel = Font.system(size: 11.5, weight: .medium)
    /// A teammate's name in a small header: a handoff, the room's roster, the island.
    static let memberName = Font.system(size: 11.5, weight: .semibold)
    static var memberNameNS: NSFont { .systemFont(ofSize: 11.5, weight: .semibold) }
    /// Replying to someone, over the composer.
    static let replyHeading = Font.system(size: 11.5, weight: .semibold)
    /// The words on a small button, tab or chip outside a menu.
    static let control = Font.system(size: 12, weight: .medium)
    /// The header of a card in the chat: Plan, Asked a teammate, what a step did.
    static let cardHeader = Font.system(size: 12, weight: .medium)
    /// A context notice or a routine's line in the chat.
    static let notice = Font.system(size: 12, weight: .medium)
    /// The label of a fold that opens: Thinking.
    static let foldLabel = Font.system(size: 12, weight: .medium)
    /// The name of a file attached to a message.
    static let attachmentName = Font.system(size: 12, weight: .medium)
    /// A line on the island.
    static let islandLine = Font.system(size: 12, weight: .medium)
    /// A teammate's name under its avatar in the sidebar grid.
    static let tileName = Font.system(size: 12, weight: .medium)
    /// Who wrote a room message; who is working, on the island.
    static let authorName = Font.system(size: 12, weight: .semibold)
    /// A setup step's number.
    static let stepNumber = Font.system(size: 12, weight: .semibold).monospacedDigit()
    /// What a teammate is doing, while it does it.
    static let statusLine = Font.system(size: 12.5)
    /// A status line with light passing over it, unless its caller picks another size.
    static var shimmerNS: NSFont { .systemFont(ofSize: 12) }
    /// A step's summary in a folded run.
    static let stepSummary = Font.system(size: 12.5, weight: .medium)
    /// The way back, at the top of a Library page.
    static let backLink = Font.system(size: 12.5, weight: .medium)
    /// The title of a draft card.
    static let cardTitle = Font.system(size: 12.5, weight: .semibold)
    /// A table's header row.
    static let tableHeader = Font.system(size: 12.5, weight: .semibold)
    /// A field of a draft: to, subject, from.
    static let field = Font.system(size: 13)
    static let fieldEmphasis = Font.system(size: 13, weight: .medium)
    /// The label of the solid main button.
    static let primaryButton = Font.system(size: 13, weight: .semibold)
    /// The label of the outlined button beside it.
    static let secondaryButton = Font.system(size: 13, weight: .medium)
    /// A routine's name in its row.
    static let routineTitle = Font.system(size: 13.5, weight: .medium)
    /// A provider's letter when it has no mark.
    static let monogram = Font.system(size: 14, weight: .semibold)
    /// Headings inside an answer.
    static let heading1 = Font.system(size: 17, weight: .semibold)
    static let heading2 = Font.system(size: 15.5, weight: .semibold)
    /// The teammate's name at the top of its panel.
    static let panelName = Font.system(size: 17, weight: .semibold)
    /// A date tile: the month over the day.
    static let dateTileMonth = Font.system(size: 9.5, weight: .bold)
    static let dateTileDay = Font.system(size: 19, weight: .medium).monospacedDigit()
    /// The code GitHub asks you to type.
    static let deviceCode = Font.system(size: 22, weight: .semibold, design: .monospaced)
    /// A reaction on a message, the reactions listed, and the ones to pick from.
    static let reactionEmoji = Font.system(size: 13)
    static let reactionListEmoji = Font.system(size: 16)
    static let reactionPickEmoji = Font.system(size: 18)
    /// Initials in a circle of the given side.
    static func initials(_ side: CGFloat) -> Font { .system(size: side * 0.375, weight: .medium) }

    // Code outside a code block.
    /// A tool's name.
    static let codeCaption = Font.system(size: 11, design: .monospaced)
    /// A command, its output or a file inside a step's card; a connector's address.
    static let codeSmall = Font.system(size: 11.5, design: .monospaced)
    /// A command or a file name as a row's title.
    static let codeLine = Font.system(size: 12, design: .monospaced)

    /// SF Symbols, sized apart from the words around them.
    enum Glyph {
        /// The chevron after a menu's words.
        static let menuChevron = Font.system(size: 8, weight: .semibold)
        /// The chevron of a disclosure, and the up-down one of a pop-up.
        static let chevron = Font.system(size: 9, weight: .semibold)
        /// The chevron of a row that opens a submenu or a step.
        static let rowChevron = Font.system(size: 10, weight: .semibold)
        /// The chevron of a row in a sheet's list.
        static let listChevron = Font.system(size: 11, weight: .semibold)
        /// The chevron of the Thinking fold.
        static let foldChevron = Font.system(size: 8.5, weight: .semibold)
        /// The glyph of the Thinking fold.
        static let fold = Font.system(size: 10.5, weight: .medium)
        /// The way back in a sheet.
        static let back = Font.system(size: 13, weight: .medium)
        /// The xmark that closes a notice or a quote.
        static let dismiss = Font.system(size: 10, weight: .semibold)
        /// The merge arrow at the head of a Ship PR card.
        static let shipPR = Font.system(size: 11.5, weight: .semibold)
        /// The arrow that checks a card's state again now.
        static let refresh = Font.system(size: 10.5, weight: .medium)
        /// The glyph in the small circle of a settled card (approved, denied, replaced…).
        static let settledBadge = Font.system(size: 10.5, weight: .semibold)
        /// The xmark that takes back a chip, and a picture, before sending.
        static let removeChip = Font.system(size: 8.5, weight: .bold)
        static let removePicture = Font.system(size: 8, weight: .bold)
        /// The xmark that ends a call.
        static let endCall = Font.system(size: 12, weight: .bold)
        /// The xmark that clears a search field.
        static let clearField = Font.system(size: 12)
        /// The check beside the chosen row or a done item.
        static let selected = Font.system(size: 10, weight: .semibold)
        /// The check that marks a menu row as chosen.
        static let menuCheck = Font.system(size: 11, weight: .semibold)
        /// The check on a finished step.
        static let check = Font.system(size: 9, weight: .semibold)
        /// The check of a finished step in a folded run.
        static let stepDone = Font.system(size: 13)
        /// The check on the island when a teammate is done.
        static let islandDone = Font.system(size: 16, weight: .semibold)
        /// Plus, to add, in the sidebar's apps row and in an editor.
        static let add = Font.system(size: 10, weight: .semibold)
        static let editorAdd = Font.system(size: 11, weight: .medium)
        /// The arrow of a link that leaves the page.
        static let linkArrow = Font.system(size: 9, weight: .semibold)
        /// The arrow after a message that was passed on.
        static let forwarded = Font.system(size: 8.5, weight: .semibold)
        /// The arrow of a handoff card.
        static let handoff = Font.system(size: 10, weight: .medium)
        /// The reply arrow over a quote, and over the composer while replying.
        static let reply = Font.system(size: 9.5, weight: .medium)
        static let replying = Font.system(size: 9.5, weight: .semibold)
        /// The glyph of a pill button.
        static let pill = Font.system(size: 9.5, weight: .semibold)
        /// The pencil on an avatar being edited.
        static let editBadge = Font.system(size: 9, weight: .bold)
        /// A glyph inside a line of meta words: a clock, a connector's transport.
        static let meta = Font.system(size: 10)
        /// The info glyph that opens the rule beside a control.
        static let info = Font.system(size: 11)
        /// The glyph of a label set tight to its words.
        static let tightLabel = Font.system(size: 10.5)
        /// The glyph of a context notice or a routine's line in the chat.
        static let notice = Font.system(size: 10.5)
        /// The glyph of a menu under the composer.
        static let footerMenu = Font.system(size: 10.5, weight: .medium)
        /// The glyph at the head of a line inside a card.
        static let cardLine = Font.system(size: 11)
        /// The glyph of a card's header.
        static let cardHeader = Font.system(size: 11, weight: .medium)
        static let draftHeader = Font.system(size: 12, weight: .medium)
        /// A data card's glyph.
        static let dataCard = Font.system(size: 13, weight: .medium)
        /// The glyph of a plan item.
        static let planItem = Font.system(size: 12, weight: .medium)
        /// A small icon button: a memory's, a routine's.
        static let smallButton = Font.system(size: 11)
        /// Copy and Copied.
        static let copy = Font.system(size: 11, weight: .medium)
        /// Search in a menu, in Settings, in a sheet or the Library, and in the sidebar.
        static let menuSearch = Font.system(size: 11)
        static let settingsSearch = Font.system(size: 11.5)
        static let search = Font.system(size: 12)
        static let sidebarSearch = Font.system(size: 12, weight: .medium)
        /// The glyph of a row in a menu.
        static let menuRow = Font.system(size: 12)
        /// The glyph of a row in the teammate panel, or a notice's.
        static let panelRow = Font.system(size: 12)
        /// A row's action: remove, delete.
        static let rowAction = Font.system(size: 12)
        /// A button in a message's action bar.
        static let messageAction = Font.system(size: 12)
        /// A button on an attachment.
        static let attachmentAction = Font.system(size: 12.5)
        /// An attachment's kind.
        static let attachment = Font.system(size: 16)
        /// Send and dictate.
        static let send = Font.system(size: 12, weight: .semibold)
        static let dictate = Font.system(size: 12, weight: .medium)
        /// A voice note's play state.
        static let voiceNote = Font.system(size: 12, weight: .semibold)
        /// The composer's own buttons: add, voice.
        static let composerButton = Font.system(size: 13, weight: .medium)
        /// A button on the call bar.
        static let callButton = Font.system(size: 13, weight: .medium)
        /// A menu button: more, new.
        static let menuButton = Font.system(size: 13, weight: .regular)
        /// A row of the Library's list, the sidebar's, Settings'.
        static let libraryRow = Font.system(size: 13)
        static let sidebarRow = Font.system(size: 13, weight: .medium)
        static let settingsRow = Font.system(size: 13.5)
        /// A kind of secret in the Vault.
        static let vaultKind = Font.system(size: 13, weight: .medium)
        /// A service's glyph on a settings row: mail, a chat app, a tool kit, a Mac app.
        static let mailAccount = Font.system(size: 14)
        static let service = Font.system(size: 14, weight: .medium)
        static let macApp = Font.system(size: 15, weight: .medium)
        /// Selection checks in first-run setup rows and cards.
        static let selectionCheck = Font.system(size: 14)
        static let connectorCheck = Font.system(size: 15)
        /// The large glyph of an empty page.
        static let emptyRoutines = Font.system(size: 22, weight: .light)
        static let emptyConnectors = Font.system(size: 24, weight: .light)
        static let emptyComputer = Font.system(size: 24, weight: .light)
        static let emptyUsage = Font.system(size: 26, weight: .light)
        /// Checkboxes and callout glyphs inside Markdown replies.
        static let taskCheck = Font.system(size: 13, weight: .medium)
        static let calloutIcon = Font.system(size: 11.5, weight: .semibold)
        /// A glyph inside a tile of the given side: a brand, a reference.
        static func brand(_ side: CGFloat) -> Font { .system(size: side * 0.4, weight: .medium) }
        static func reference(_ side: CGFloat) -> Font { .system(size: side * 0.6) }
    }

    // MARK: Metrics

    static let sidebarWidth: CGFloat = 272
    /// Height of the band the traffic lights sit in.
    static let titleBand: CGFloat = 52
    static let bubbleRadius: CGFloat = 18
    static let rowRadius: CGFloat = 10
    /// Grouped settings and profile tiles.
    static let settingsRadius: CGFloat = 14
    /// A settings page keeps to this width on a wide window.
    static let settingsColumn: CGFloat = 760
    static let readingWidth: CGFloat = 720
    /// Every card in a conversation shares one width, so their edges line up.
    static let cardWidth: CGFloat = 560
    /// The teammate panel beside a chat, and how far the person may drag it.
    static let panelWidth: CGFloat = 280
    /// A short explanation opened from an info glyph.
    static let tipWidth: CGFloat = 320
    /// The sheet that shows a file a message points at.
    static let previewWidth: CGFloat = 760
    static let previewHeight: CGFloat = 560
    static let panelWidthRange: ClosedRange<Double> = 260...520
    /// The wash behind an @mention under the pointer: its teammate's color, faint.
    static let mentionRadius: CGFloat = 4
    static let mentionWash: Double = 0.16
    /// The person named in a teammate's words: the system accent, as macOS marks what is yours.
    static let mentionedYou = Color.accentColor
    /// A path in a message that opens its file: the system accent, as a link.
    static let fileLink = Color.accentColor

    // MARK: Motion

    /// How long something shown on hover stays after the pointer leaves, so it can be reached.
    static let hoverLinger = Duration.milliseconds(350)
    /// Space a row keeps under its bubble for the reaction chips that hang below it.
    static let reactionRoom: CGFloat = 14
    /// The row under a reply that holds its actions and time while the pointer is on it.
    static let actionRow: CGFloat = 26
    /// How much a quiet control brightens under the pointer (dark), or darkens by half (light).
    static let hoverLift: Double = 0.08
    /// How long the pointer rests on an @mention before its teammate's card opens.
    static let cardDelay = Duration.milliseconds(400)

    /// Critically damped: settles without overshoot, tuned tight so panels and sheets snap cleanly.
    static let settle = Animation.spring(response: 0.22, dampingFraction: 1)
    /// Moving between top-level places (the crew, settings, the library).
    static let page = Animation.spring(response: 0.18, dampingFraction: 1)
    static let quick = Animation.easeOut(duration: 0.09)

    // MARK: Helpers

    private static func dynamic(
        light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: dynamicNS(light: light, dark: dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }

    private static func dynamicNS(
        light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        }
    }
}

private extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

/// For controls that draw their own look (menus, links, icons in rows): nothing added at rest,
/// the pointing hand and a touch of light on hover, and a dip while pressed, so anything that
/// does something says so under the pointer without moving.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuietLabel(configuration: configuration)
    }

    private struct QuietLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .brightness(hovering && isEnabled ? (scheme == .dark ? Theme.hoverLift : -Theme.hoverLift / 2) : 0)
                .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .animation(Theme.quick, value: configuration.isPressed)
                .clickable(isEnabled)
        }
    }
}

/// A small action that has to read as a button at a glance: a capsule with a quiet fill and
/// ring, brighter under the pointer, a dip when pressed.
struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PillLabel(configuration: configuration)
    }

    private struct PillLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering && isEnabled ? Theme.text : Theme.secondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(hovering && isEnabled ? Theme.selected : Theme.hover, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.96 : 1)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .animation(Theme.quick, value: configuration.isPressed)
                .clickable(isEnabled)
        }
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
}

extension ButtonStyle where Self == QuietButtonStyle {
    static var quiet: QuietButtonStyle { QuietButtonStyle() }
}

/// Tactile press: 0.96 and back, never lower.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.96 : 1)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
            .clickable(isEnabled)
    }
}

extension View {
    /// The pointing hand over anything that does something when clicked. macOS 15 and later;
    /// on 14 the arrow stays.
    @ViewBuilder
    func clickable(_ active: Bool = true) -> some View {
        if active, #available(macOS 15, *) {
            pointerStyle(.link)
        } else {
            self
        }
    }
}

/// A link or action set in a line of text: medium weight, underlined and brighter under the
/// pointer, which turns into the pointing hand. For text that does something.
struct TextLinkStyle: ButtonStyle {
    var color: Color = Theme.text

    func makeBody(configuration: Configuration) -> some View {
        TextLinkLabel(configuration: configuration, color: color)
    }

    private struct TextLinkLabel: View {
        let configuration: Configuration
        let color: Color
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color.opacity(hovering && isEnabled ? 1 : 0.82))
                .underline(hovering && isEnabled, color: color.opacity(0.6))
                .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.6 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .clickable(isEnabled)
        }
    }
}

extension ButtonStyle where Self == TextLinkStyle {
    static var textLink: TextLinkStyle { TextLinkStyle() }
}

/// Icon button for chrome (new teammate, edit): thin glyph, 28 pt visible, 36 pt hit area.
struct ChromeButton: View {
    let symbol: String
    let help: String
    /// For toggles (a panel that is open): held in the selected tint while on.
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: isOn ? .medium : .regular))
                .foregroundStyle(hovering || isOn ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(isOn ? Theme.selected : hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(width: 36, height: 36)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: isOn)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A status dot. While `pulsing`, a ring breathes out of it: something is waiting for the person.
struct PulseDot: View {
    let color: Color
    var pulsing = true
    var size: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if LayerMotion.drawnInstead {
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        } else {
            LivePulseDot(color: color, pulsing: pulsing && !reduceMotion, size: size)
                .frame(width: size, height: size)
        }
    }
}

private struct FlatSurfacesKey: EnvironmentKey {
    /// MusterSnapshot registers this default before drawing; the app never does.
    static let defaultValue = UserDefaults.standard.bool(forKey: "MusterFlatSurfaces")
}

extension EnvironmentValues {
    /// Draws the floating layer without Liquid Glass. Snapshots set it: glass is composed by the
    /// window server, and a view rendered to an image would show nothing behind its words.
    public var flatSurfaces: Bool {
        get { self[FlatSurfacesKey.self] }
        set { self[FlatSurfacesKey.self] = newValue }
    }
}

extension View {
    /// The floating layer (toolbars, the message field, notices) in Liquid Glass on macOS 26,
    /// over the same shape filled with `fallback` before it. Content (bubbles, cards, faces)
    /// never gets glass: it stays in Muster's warm neutrals.
    func glassSurface<S: Shape>(_ shape: S, fallback: Color, ring: Bool = false, interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, fallback: fallback, ring: ring, interactive: interactive))
    }
}

extension View {
    /// A sheet's ground: Muster's own warm canvas, everywhere. The system's glass material
    /// took its tint from the wallpaper and from Night Shift, and turned green behind the words;
    /// glass stays on the small controls that float over content. One call, so every sheet matches.
    func sheetSurface() -> some View { background(Theme.canvas) }

    /// macOS grouped Forms right-align section footers by default; keep every footer left-aligned.
    func formFooter() -> some View {
        font(Theme.rowDetail)
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let fallback: Color
    let ring: Bool
    let interactive: Bool
    @Environment(\.flatSurfaces) private var flat

    func body(content: Content) -> some View {
        if #available(macOS 26, *), !flat {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(fallback, in: shape)
                .overlay { if ring { shape.stroke(Theme.hairlineStrong, lineWidth: 1) } }
        }
    }
}
