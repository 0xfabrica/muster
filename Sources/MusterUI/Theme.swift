import AppKit
import MusterCore
import SwiftUI

/// Every color, size and curve the app uses. Views never hard-code a value.
enum Theme {
    // MARK: Surfaces

    /// Chat canvas.
    static let canvas = dynamic(light: 0xFFFFFF, dark: 0x131313)
    /// Sidebar: one step quieter than the canvas.
    static let sidebar = dynamic(light: 0xF6F5F2, dark: 0x101010)
    /// Search field and raised controls.
    static let raised = dynamic(light: 0xF1F0EC, dark: 0x202020)
    /// The message field floats a touch above the canvas.
    static let composer = dynamic(light: 0xFFFFFF, dark: 0x222222)
    /// Selected sidebar row.
    static let selected = dynamic(light: 0xE9E8E3, dark: 0x262626)
    /// Hovered sidebar row and pressed controls.
    static let hover = dynamic(light: 0xEFEEEA, dark: 0x1D1D1D)
    /// A hovered library tile: between the canvas and `raised`, so the icon and pill on it stay visible.
    static let tileHover = dynamic(light: 0xF8F7F5, dark: 0x212121)
    /// Hairlines between regions.
    static let hairline = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.06)
    /// Borders of controls and cards, a step firmer than region hairlines.
    static let hairlineStrong = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.1)

    // MARK: Text

    /// The outline of a field being typed in.
    static let focusRing = Color.accentColor.opacity(0.6)
    static let text = dynamic(light: 0x1F1F1E, dark: 0xF4F4F4)
    static let secondary = dynamic(light: 0x65645F, dark: 0xAEAEAE)
    static let tertiary = dynamic(light: 0x74736F, dark: 0x919191)

    /// The user's own bubble is the inverse of the canvas, or calibrated to the teammate's color
    /// in a 1-on-1 chat (keeping >= 4.5:1 contrast with white text on every tint).
    static let userBubble = dynamic(light: 0x1F1F1E, dark: 0xF4F4F4)
    static let userText = dynamic(light: 0xFFFFFF, dark: 0x141414)

    static func userBubble(for tint: Tint?) -> Color {
        guard let tint else { return userBubble }
        switch tint {
        case .sage: return dynamic(light: 0x00806B, dark: 0x0A8F79)
        case .amber: return dynamic(light: 0xA66E00, dark: 0xB87A00)
        case .iris: return dynamic(light: 0x5E31D9, dark: 0x6F42EB)
        case .sky: return dynamic(light: 0x1162CC, dark: 0x1A73E8)
        case .coral: return dynamic(light: 0xCC1F30, dark: 0xD62839)
        case .rose: return dynamic(light: 0xC41468, dark: 0xD41B75)
        case .mint: return dynamic(light: 0x0A8A3B, dark: 0x0E9944)
        case .cobalt: return dynamic(light: 0x2F3CD4, dark: 0x3D4BE5)
        case .orchid: return dynamic(light: 0x9918C7, dark: 0xAC22DE)
        case .terracotta: return dynamic(light: 0xC44B00, dark: 0xD45506)
        case .sand: return dynamic(light: 0x8F561A, dark: 0xA66622)
        case .slate: return dynamic(light: 0x4A5563, dark: 0x5B6778)
        }
    }

    static func userBubbleText(for tint: Tint?) -> Color {
        tint == nil ? userText : Color.white
    }

    static func referenceOnUser(for tint: Tint?) -> Color {
        tint == nil ? referenceOnUser : Color.white.opacity(0.92)
    }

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

    static let composerBorder = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.16, darkAlpha: 0.19)

    /// A teammate, file, skill or app picked into the message field: blue and semibold, so it
    /// reads as something live rather than typed text.
    static let reference = dynamic(light: 0x2F6AD9, dark: 0x6FA3F7)
    static let referenceNS = dynamicNS(light: 0x2F6AD9, dark: 0x6FA3F7)
    /// The same, on the person's own bubble, which is the inverse of the canvas.
    static let referenceOnUser = dynamic(light: 0x9CC2F5, dark: 0x2558B8)
    static let textNS = dynamicNS(light: 0x1F1F1E, dark: 0xF4F4F4)
    static var bodyNS: NSFont { .systemFont(ofSize: Prose.size) }
    static var bodyEmphasisNS: NSFont { .systemFont(ofSize: Prose.size, weight: .semibold) }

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
        case .sage: dynamic(light: 0x00A88D, dark: 0x14DFBE)
        case .amber: dynamic(light: 0xD99400, dark: 0xFFCA28)
        case .iris: dynamic(light: 0x703DF0, dark: 0xA277FF)
        case .sky: dynamic(light: 0x1570EC, dark: 0x3A97FF)
        case .coral: dynamic(light: 0xE62839, dark: 0xFF4757)
        case .rose: dynamic(light: 0xE3177B, dark: 0xFF42A1)
        case .mint: dynamic(light: 0x0EB04B, dark: 0x22DF6D)
        case .cobalt: dynamic(light: 0x3846EB, dark: 0x6B79FF)
        case .orchid: dynamic(light: 0xB81EEB, dark: 0xE25EFF)
        case .terracotta: dynamic(light: 0xE85C00, dark: 0xFF7D24)
        case .sand: dynamic(light: 0xA86622, dark: 0xDC9446)
        case .slate: dynamic(light: 0x5A6676, dark: 0x97A2B2)
        }
    }

    /// Bold, high-saturation avatar fills across the spectrum (red, orange, yellow, green,
    /// turquoise, blue, indigo, violet, magenta, hot pink, caramel, graphite).
    static func avatarColor(_ tint: Tint, finish _: AvatarFinish) -> Color {
        switch tint {
        case .sage: return dynamic(light: 0x00C2A2, dark: 0x00DDB8)
        case .amber: return dynamic(light: 0xF5B300, dark: 0xFFC700)
        case .iris: return dynamic(light: 0x7C48FF, dark: 0x9461FF)
        case .sky: return dynamic(light: 0x167BFF, dark: 0x268BFF)
        case .coral: return dynamic(light: 0xF52A3B, dark: 0xFF3344)
        case .rose: return dynamic(light: 0xF51985, dark: 0xFF2994)
        case .mint: return dynamic(light: 0x0DC452, dark: 0x16DB62)
        case .cobalt: return dynamic(light: 0x3D4BFF, dark: 0x5564FF)
        case .orchid: return dynamic(light: 0xCA24FF, dark: 0xDD42FF)
        case .terracotta: return dynamic(light: 0xF76300, dark: 0xFF700A)
        case .sand: return dynamic(light: 0xB8732A, dark: 0xCF8738)
        case .slate: return dynamic(light: 0x667282, dark: 0x8A95A6)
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
    static let panelHeading = Font.system(size: 13)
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
    static let panelName = Font.system(size: 17, weight: .medium)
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

    static let sidebarWidth: CGFloat = 280
    /// Height of the band the traffic lights sit in.
    static let titleBand: CGFloat = 52
    static let bubbleRadius: CGFloat = 18
    static let rowRadius: CGFloat = 10
    /// Grouped settings and profile tiles.
    static let settingsRadius: CGFloat = 14
    /// A settings page keeps to this width on a wide window.
    static let settingsColumn: CGFloat = 760
    static let readingWidth: CGFloat = 768
    /// Every card in a conversation shares one width, so their edges line up.
    static let cardWidth: CGFloat = 560
    /// The teammate panel beside a chat, and how far the person may drag it.
    static let panelWidth: CGFloat = 280
    static let panelWide: CGFloat = 320
    static let chatMinimum: CGFloat = 420
    static let panelDivider: CGFloat = 1
    static let panelScrim = Color.black.opacity(0.32)
    static let panelShadow = Color.black.opacity(0.22)
    static let panelBlur: CGFloat = 12
    /// A short explanation opened from an info glyph.
    static let tipWidth: CGFloat = 320
    /// The teammate editor: balanced two-pane studio sheet (identity rail + tabbed settings).
    static let teammateEditor = CGSize(width: 940, height: 708)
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

    // MARK: Other apps overlay and Quick Ask metrics

    enum DesktopOverlay {
        static let pad: CGFloat = 10
        static let calloutHeight: CGFloat = 46
        static let minPanelWidth: CGFloat = 240
        static let stackSpacing: CGFloat = 6
        static let ringRadius: CGFloat = 10
        static let ringLineWidth: CGFloat = 2
        static let pulseLineWidth: CGFloat = 2.5
        static let ringFillOpacity: Double = 0.08
        static let calloutSpacing: CGFloat = 8
        static let avatarSize: CGFloat = 18
        static let calloutTextSpacing: CGFloat = 1
        static let badgeSpacing: CGFloat = 5
        static let calloutHorizontalPadding: CGFloat = 10
        static let calloutVerticalPadding: CGFloat = 6
        static let calloutRadius: CGFloat = 12
        static let shadowOpacity: Double = 0.14
        static let shadowRadius: CGFloat = 8
        static let shadowY: CGFloat = 3
    }

    enum QuickAsk {
        static let holdInterval: TimeInterval = 0.35
        static let disabledOpacity = 0.45
        static let width: CGFloat = 560
        static let outerPadding: CGFloat = 12
        static let outerRadius: CGFloat = 22
        static let innerRadius: CGFloat = 14
        static let sectionSpacing: CGFloat = 10
        static let stripSpacing: CGFloat = 8
        static let chipSpacing: CGFloat = 5
        static let modeSpacing: CGFloat = 4
        static let pillHorizontalPadding: CGFloat = 8
        static let pillVerticalPadding: CGFloat = 3
        static let actionButtonSize: CGFloat = 28
    }

    enum Live {
        static let optionHeight: CGFloat = 22
        static let capsuleWidth: CGFloat = 396
        static let outerPadding: CGFloat = 12
        static let outerRadius: CGFloat = 20
        static let innerPadding: CGFloat = 10
        static let innerRadius: CGFloat = 12
        static let inputRadius: CGFloat = 16
        static let inputHeight: CGFloat = 34
        static let sectionSpacing: CGFloat = 8
        static let controlSpacing: CGFloat = 6
        static let avatarSize: CGFloat = 26
        static let controlHeight: CGFloat = 28
        static let statusLineMinHeight: CGFloat = 34
        static let pillHorizontalPadding: CGFloat = 8
        static let pillVerticalPadding: CGFloat = 3
        static let topMargin: CGFloat = 18
        static let screenGlowWidth: CGFloat = 4
        static let screenGlowCornerRadius: CGFloat = 10
    }

    // MARK: Motion

    /// How long something shown on hover stays after the pointer leaves, so it can be reached.
    static let hoverLinger = Duration.milliseconds(350)
    /// Space a row keeps under its bubble for the reaction chips that hang below it.
    static let reactionRoom: CGFloat = 14
    /// Between a bubble and the actions beside it.
    static let actionGap: CGFloat = 4
    /// A card that asks the person something: a question, an approval.
    static let askRadius: CGFloat = 18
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

extension Color {
    /// This color, or the same one at no opacity: how a fill or a border comes and goes. Never
    /// `on ? color : .clear`: that is transparent black, and a fade to it passes through dark gray.
    func shown(when on: Bool) -> Color { opacity(on ? 1 : 0) }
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
                .background((isOn ? Theme.selected : Theme.hover).shown(when: isOn || hovering), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
    /// Floating controls and notices in Liquid Glass on macOS 26,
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

    /// A popover's ground. The system's glass let the conversation read through the words in it.
    func popoverSurface() -> some View { presentationBackground(Theme.composer) }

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

extension Theme {
    /// Tables in a reply: denser than prose, so more of them fits.
    enum Table {
        static let header = Font.system(size: 11.5, weight: .medium)
        static let cell = Font.system(size: 12.5)
        static let actionIcon = Font.system(size: 9.5, weight: .medium)
        static let action: CGFloat = 22
        static let footer: CGFloat = 30
        static let inset: CGFloat = 10
        static let rowPadding: CGFloat = 7
        /// The cell's font, to measure text before it is laid out.
        @MainActor static let measure = NSFont.systemFont(ofSize: 12.5)
        /// Before a row's first cell, for the chevron that opens it.
        static let gutter: CGFloat = 30
        /// A state in its color.
        static let pill: CGFloat = 20
        static let readerBar: CGFloat = 54
        /// The chosen one of a row of choices, lifted off their ground.
        static let segment = dynamic(light: 0xFFFFFF, dark: 0x3C3C3C)
        static let control: CGFloat = 30
        /// A long column wraps down to this before the table scrolls sideways, and gets the wider
        /// one once it does.
        static let narrowestColumn: CGFloat = 110
        static let scrollingColumn: CGFloat = 220
    }

    /// The band around the notch, open.
    enum Island {
        static let width: CGFloat = 400
        /// The most it hangs under the notch.
        static let tallest: CGFloat = 420
        static let rows = 4
        static let row: CGFloat = 42
        static let inset: CGFloat = 8
        // Concentric: the rows' corners plus the inset.
        static let rowRadius: CGFloat = 12
        static let radius: CGFloat = 20
        static let openDelay = Duration.milliseconds(90)
        static let closeDelay = Duration.milliseconds(260)
        /// How long it stays open when it opened by itself.
        static let noticeSeconds = 7.0
    }

    enum AddMenu {
        static let width: CGFloat = 254
        static let pickerWidth: CGFloat = 356
        static let inset: CGFloat = 6
        static let rowInset: CGFloat = 10
        static let gap: CGFloat = 8
        static let row: CGFloat = 34
        static let result: CGFloat = 46
        static let icon: CGFloat = 20
        static let radius: CGFloat = 8
        static let panelRadius = radius + inset
        static let resultLimit = 5
        static let slashWidth: CGFloat = 460
        static let slashLimit = 7
        static let title = Font.system(size: 13.5, weight: .regular)
        static var searchNS: NSFont { .systemFont(ofSize: 13) }
        static let selectedText = Color.white.opacity(0.85)
    }

    enum Conversation {
        static let name = Font.system(size: 14, weight: .medium)
        static let detail = Font.system(size: 13)
        static let avatar: CGFloat = 38
        static let rowRadius: CGFloat = 13
        static let rowPadding: CGFloat = 8
        static let previewHeight: CGFloat = 16
        static let inset: CGFloat = 12
        static let panelRowHeight: CGFloat = 42
        static let panelActionGap: CGFloat = 6
        static let routineGap: CGFloat = 10
        static let routineIcon: CGFloat = 18
        static let routineLineGap: CGFloat = 2
        static let routineHeight: CGFloat = 52
        static let timelineGap: CGFloat = 10
        static let editPadding: CGFloat = 20
        static let editWidth: CGFloat = 480
        static let editLines = 3...10
        static let chipIcon: CGFloat = 16
        static let chipClose: CGFloat = 18
        static let chipHeight: CGFloat = 26
        static let chipTitleLimit: CGFloat = 170
        static let draftPicture: CGFloat = 64
        static let postAvatar: CGFloat = 32
        static let replyMinHeight: CGFloat = 52
        static let postVerified = dynamic(light: 0x087BD3, dark: 0x319FFC)
        static let postWidth: CGFloat = 414
        static let postGap: CGFloat = 12
        static let postPeek: CGFloat = 36
        static let excerptLines = 5
        static let edge: CGFloat = 0.5
        static let rim: CGFloat = 1
        static let shortFooter: CGFloat = 480
        static let folderLimit: CGFloat = 200
        static let shortFolderLimit: CGFloat = 94
        static let sendHover: Double = 0.85
        static let fieldPadding: CGFloat = 8
        static let fieldInset: CGFloat = 4
        static let fieldRadius = target / 2 + fieldInset
        static let button: CGFloat = 30
        static let target: CGFloat = 36
        static let buttonFill = dynamic(light: 0xF1F0EC, dark: 0x343434)
        static let buttonHover = dynamic(light: 0xE2E1DC, dark: 0x454545)
        static let fieldShadow = Color.black.opacity(0.09)
        static let shadowRadius: CGFloat = 9
        static let shadowY: CGFloat = 3
    }

    enum Prose {
        static let size: CGFloat = 15
        static let body = Font.system(size: size)
        static let emphasis = Font.system(size: size, weight: .semibold)
        static let insetX: CGFloat = 16
        static let insetY: CGFloat = 13
        static let userInsetX: CGFloat = 15
        static let userInsetY: CGFloat = 10
        static let looseInset: CGFloat = 4
        static let surface = dynamic(light: 0xF4F3F0, dark: 0x1E1E1E)
        static let border = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.08)
        static let line: CGFloat = 4
        static let block: CGFloat = 12
        static let item: CGFloat = 8
        static let heading: CGFloat = 8
    }

    enum Onboarding {
        /// The card takes what the window gives it, up to here, so a long list of brains fits.
        static let cardHeight: CGFloat = 720
        static let footer: CGFloat = 70
    }

    /// The field of dots behind the first launch and the empty places.
    nonisolated enum Dots {
        static let pitch: CGFloat = 4
        static let dot: CGFloat = 2
        /// One loop of the moving light: slow, and at few frames, so the dots switch rather than slide.
        static let frames = 72
        static let framesPerSecond = 9.0
        /// Where an empty chat is lit from, faintly.
        static let corner = DotLight(x: 1, y: 0, reach: 0.95, strength: 0.62)
    }

    /// The name floating over a chat, and what opens under it.
    enum Header {
        static let avatar: CGFloat = 24
        static let title = Font.system(size: 15, weight: .medium)
        static let tool: CGFloat = 34
        static let toolSpacing: CGFloat = 0
        static let toolsRoom: CGFloat = 200
        static let searchLeading: CGFloat = 86
        static let searchGap: CGFloat = 8
        static let searchHeight: CGFloat = 34
        static let toolInset: CGFloat = 12
        static let shadow = Color.black.opacity(0.10)
        static let blur: CGFloat = 7
        static let lift: CGFloat = 2
        static let pill: CGFloat = 38
        static let widest: CGFloat = 260
        static let card: CGFloat = 288
        static let row: CGFloat = 30
        /// The most a search shows before it scrolls: the short list never does.
        static let list: CGFloat = 380
        /// How far below the band the conversation is still fading in.
        static let fade: CGFloat = 14
    }

    /// Steps in a remote workspace.
    enum Remote {
        /// Room for the exact text of a step that is too long to show at once.
        static let exactHeight: CGFloat = 240
    }

    enum Render {
        static let radius: CGFloat = 12
        static let action: CGFloat = 26
        static let actionIcon = Font.system(size: 11.5, weight: .medium)
        static let bar: CGFloat = 36
        /// The bar of a sheet, which also holds its Done button.
        static let sheetBar: CGFloat = 48
        static let inset: CGFloat = 12
        static let phone: CGFloat = 375
        static let historyHeight: CGFloat = 36
        /// One step in the chat: a search, a command, a call to an app.
        static let stepLine: CGFloat = 26
        /// Every step starts with an icon this wide, this far in, so their words line up.
        static let stepIcon: CGFloat = 16
        static let stepInset: CGFloat = 4
        static let mediaHeight: CGFloat = 216
        /// A tall picture or a reel stops here.
        static let tallestMedia: CGFloat = 420
        static let soundHeight: CGFloat = 96
        /// A page preview takes its content's height, between these.
        static let pageHeight: ClosedRange<CGFloat> = 96...420
        static let pageLoading: CGFloat = 280
        static let diffWash = 0.1
        static let coverIcon = Font.system(size: 19, weight: .medium)
        static let coverButton: CGFloat = 48
        static let surface = dynamic(light: 0xFFFFFF, dark: 0x202020)
        static let toolbar = dynamic(light: 0xFAFAF9, dark: 0x262626)
        static let landscape = dynamic(light: 0x716C61, dark: 0xC4BFB5)
        static let transition = Animation.spring(response: 0.29, dampingFraction: 1)
    }
}

extension Theme.Render {
    static let readerWidth: CGFloat = 880
    static let readerHeight: CGFloat = 600
    static let readerSizes: [CGFloat] = [11, 12, 13, 14, 16, 18, 21, 24]
    static let codeLeading: CGFloat = 4
    static let gutter = Theme.dynamic(light: 0x88867F, dark: 0x96948F)
    static let historyIcon: CGFloat = 26
}

extension View {
    func floatingCapsule(fill: Color = Theme.composer, border: Color = Theme.hairlineStrong) -> some View {
        background {
            Capsule().fill(fill)
                .padding(Theme.Conversation.rim)
                .background(border, in: Capsule())
                .allowsHitTesting(false)
        }
    }
}
