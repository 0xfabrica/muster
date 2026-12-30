import AppKit
import SwiftUI

/// The message field's text: an NSTextView, because only AppKit can color part of what is being
/// typed. Picked references show in blue and semibold the moment they land. Grows to eight
/// lines, then scrolls. Return sends, Shift-Return breaks the line.
struct ComposerTextView: NSViewRepresentable {
    enum Key { case up, down, tab, enter, escape }

    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    /// Words to set in the reference style wherever they appear: "@Rentals", "/brand-voice".
    let highlights: [String]
    @Binding var height: CGFloat
    /// A key the menu may want; answer true to keep it from the text.
    let onKey: (Key) -> Bool
    let onSubmit: () -> Void
    /// Changing it puts the cursor in the field.
    var focusToken = 0
    /// Files or a picture on the pasteboard; answer true when they were attached instead of typed.
    var onPaste: (NSPasteboard) -> Bool = { _ in false }

    static let minHeight: CGFloat = 20
    static let maxLines: CGFloat = 8

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder

        let view = SubmittingTextView()
        view.coordinator = context.coordinator
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.font = Theme.bodyNS
        view.textColor = Theme.textNS
        view.typingAttributes = [.font: Theme.bodyNS, .foregroundColor: Theme.textNS]
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.string = text
        scroll.documentView = view
        context.coordinator.view = view
        DispatchQueue.main.async {
            if view.isEditable { view.window?.makeFirstResponder(view) }
            context.coordinator.restyle()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        context.coordinator.setEnabled(isEnabled, in: view)
        if view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        context.coordinator.restyle()
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            DispatchQueue.main.async {
                if view.isEditable { view.window?.makeFirstResponder(view) }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var view: NSTextView?
        var focusToken = 0
        private var restoreFocus = false
        private var measurementPending = false

        init(_ parent: ComposerTextView) {
            self.parent = parent
            focusToken = parent.focusToken
        }

        func setEnabled(_ enabled: Bool, in view: NSTextView) {
            guard enabled != view.isEditable else { return }
            if !enabled, let window = view.window, window.firstResponder === view {
                restoreFocus = true
                window.makeFirstResponder(nil)
            }
            view.isSelectable = enabled
            view.isEditable = enabled
            if enabled && restoreFocus {
                restoreFocus = false
                DispatchQueue.main.async { [weak view] in
                    guard let view, view.isEditable, let window = view.window,
                          window.firstResponder === window || window.firstResponder == nil else { return }
                    window.makeFirstResponder(view)
                }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            restyle()
        }

        /// Plain text everywhere, the reference style on every picked word; then the height.
        func restyle() {
            // Mid-composition (an accent waiting for its letter) the text is not final yet.
            guard let view, let storage = view.textStorage, !view.hasMarkedText() else { return }
            let whole = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: Theme.bodyNS, .foregroundColor: Theme.textNS], range: whole)
            let string = storage.string as NSString
            for word in parent.highlights where !word.isEmpty {
                var search = NSRange(location: 0, length: string.length)
                while true {
                    let found = string.range(of: word, options: [], range: search)
                    guard found.location != NSNotFound else { break }
                    storage.addAttributes([.font: Theme.bodyEmphasisNS, .foregroundColor: Theme.referenceNS], range: found)
                    let next = found.location + found.length
                    search = NSRange(location: next, length: string.length - next)
                }
            }
            storage.endEditing()
            view.typingAttributes = [.font: Theme.bodyNS, .foregroundColor: Theme.textNS]
            scheduleMeasurement()
        }

        // AppKit may rewrap after SwiftUI's update, even without a text change.
        func scheduleMeasurement() {
            guard !measurementPending else { return }
            measurementPending = true
            DispatchQueue.main.async { [weak self] in
                self?.measure()
            }
        }

        private func measure() {
            measurementPending = false
            guard let view, view.frame.width > 0, let layout = view.layoutManager, let container = view.textContainer else { return }
            layout.ensureLayout(for: container)
            let lineHeight = layout.defaultLineHeight(for: Theme.bodyNS)
            let used = max(layout.usedRect(for: container).height, lineHeight)
            let height = min(max(used, ComposerTextView.minHeight), lineHeight * ComposerTextView.maxLines)
            if abs(parent.height - height) > 0.5 {
                parent.height = height
            }
            (view.enclosingScrollView)?.hasVerticalScroller = used > height + 1
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard textView.isEditable else { return true }
            switch selector {
            case #selector(NSResponder.moveUp(_:)): return parent.onKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onKey(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.onKey(.tab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onKey(.escape)
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                if parent.onKey(.enter) { return true }
                parent.onSubmit()
                return true
            default:
                return false
            }
        }
    }
}

/// Keeps a reference to its coordinator so the view stays alive with it.
private final class SubmittingTextView: NSTextView {
    var coordinator: ComposerTextView.Coordinator?

    override func setFrameSize(_ newSize: NSSize) {
        let previousWidth = frame.width
        super.setFrameSize(newSize)
        if previousWidth != frame.width { coordinator?.scheduleMeasurement() }
    }

    /// Pictures and Finder files too, so Paste stays on when the pasteboard holds no text.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes + [.png, .tiff, .fileURL]
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if coordinator?.parent.onPaste(.general) == true { return }
        super.paste(sender)
    }

    /// Control-V pastes as well: people coming from other systems reach for it.
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control,
           event.charactersIgnoringModifiers == "v" {
            paste(nil)
            return
        }
        super.keyDown(with: event)
    }
}
