import AppKit
import SwiftUI

/// Content runs edge to edge under a transparent title bar, and the traffic lights are moved
/// down to sit centered in our 52 pt header band, in line with the + button and the chat title.
///
/// No NSToolbar on purpose: on macOS 26 it lays a glass layer over the content below it.
public struct WindowChrome: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { Self.configure(window) }
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor
    public static func configure(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Only the header bands move the window (`WindowDragArea`): from anywhere, it stole the
        // drag from rows being filed into folders.
        window.isMovableByWindowBackground = false
        placeTrafficLights(in: window)

        // AppKit puts the buttons back on resize, focus changes and full screen.
        let center = NotificationCenter.default
        if let container = window.standardWindowButton(.closeButton)?.superview?.superview {
            container.postsFrameChangedNotifications = true
            center.addObserver(forName: NSView.frameDidChangeNotification, object: container, queue: .main) {
                [weak window] _ in
                MainActor.assumeIsolated {
                    if let window { placeTrafficLights(in: window) }
                }
            }
        }
        // Coming back from the Dock, another app or another screen rebuilds the title bar too.
        for name in [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didChangeBackingPropertiesNotification,
        ] {
            center.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window { placeTrafficLights(in: window) }
                }
            }
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didUnhideNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    placeTrafficLights(in: window)
                    // AppKit lays the title bar out again a moment after activation.
                    DispatchQueue.main.async { placeTrafficLights(in: window) }
                }
            }
        }
    }

    /// Watches each backdrop view and hides it again the moment AppKit shows it.
    private static var watchers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    @MainActor
    public static func placeTrafficLights(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let close = window.standardWindowButton(.closeButton),
              let titlebarView = close.superview,
              let container = titlebarView.superview
        else { return }

        // macOS 26 blurs whatever sits under the title bar with a backdrop layer. Stretched to our
        // band it frosted the chat header and the + button, so it goes; the band paints itself.
        for view in titlebarView.subviews where view.layer.map({ "\(type(of: $0))" == "CABackdropLayer" }) == true {
            view.isHidden = true
            let key = ObjectIdentifier(view)
            if watchers[key] == nil {
                watchers[key] = view.observe(\.isHidden, options: [.new]) { view, change in
                    guard change.newValue == false else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { view.isHidden = true }
                    }
                }
            }
        }

        let band = Theme.titleBand
        let target = NSRect(x: 0, y: window.frame.height - band, width: window.frame.width, height: band)
        guard container.frame != target || close.frame.midY != band / 2 else { return }
        container.frame = NSRect(x: 0, y: window.frame.height - band, width: window.frame.width, height: band)
        titlebarView.frame = container.bounds

        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (index, type) in buttons.enumerated() {
            guard let button = window.standardWindowButton(type) else { continue }
            button.setFrameOrigin(NSPoint(
                x: 20 + CGFloat(index) * 20,
                y: ((band - button.frame.height) / 2).rounded()
            ))
        }
    }
}

/// Behind a header band: dragging the empty part moves the window, and a double click does what
/// the person set in System Settings (zoom, minimize or nothing).
public struct WindowDragArea: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView { DragView() }

    public func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
