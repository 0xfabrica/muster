import AppKit
import SwiftUI

/// Text put on the pasteboard, replacing what was there.
enum Pasteboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension View {
    /// Puts `value` back to `rest` a while after it is set: a check that says "Copied" and fades.
    /// A task tied to the view, so setting it again starts the wait over and leaving cancels it.
    func settles<Value: Equatable & Sendable>(_ value: Binding<Value>, to rest: Value, after seconds: Double) -> some View {
        task(id: value.wrappedValue) {
            guard value.wrappedValue != rest else { return }
            do {
                try await Task.sleep(for: .seconds(seconds))
                value.wrappedValue = rest
            } catch {}
        }
    }
}
