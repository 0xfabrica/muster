import AppKit
import MusterCore
import MusterUI
import SwiftUI
@preconcurrency import UserNotifications

@main
struct MusterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(Appearance.key) private var appearance: Appearance = .system

    init() {
        // Warm the sandbox probe off the main thread: its first lazy use would otherwise land on
        // the UI thread (the first command or the first git read).
        Task.detached(priority: .utility) { _ = CommandRunner.sandboxState }
    }
    @AppStorage(MenuBarIcon.key) private var showsMenuBarIcon = true

    var body: some Scene {
        // The main window is AppKit's (see AppDelegate.showMainWindow); SwiftUI owns Settings
        // and the menu commands.
        Settings {
            SettingsView()
                .environment(appDelegate.model)
        }
        MenuBarExtra(isInserted: $showsMenuBarIcon) {
            MenuBarPanel {
                appDelegate.showMainWindow()
                NSApp.activate()
            }
            .environment(appDelegate.model)
        } label: {
            let model = appDelegate.model
            Image(nsImage: MenuBarIcon.image(attention: model.hasAttentionItems))
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Teammate") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterNewTeammate, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New Room") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterNewRoom, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                Divider()
                Button("Import Teammates…") {
                    appDelegate.showMainWindow()
                    appDelegate.model.importingCrew = true
                }
                Button("Export Crew…") { TeammateSharing.exportCrew(from: appDelegate.model) }
            }
            CommandGroup(before: .sidebar) {
                Picker("Appearance", selection: Binding(
                    get: { appearance },
                    set: { next in
                        appearance = next
                        next.apply()
                    }
                )) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Divider()
            }
            CommandGroup(before: .windowList) {
                Button("Muster") { appDelegate.showMainWindow() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Quick Ask…") {
                    NotificationCenter.default.post(name: .musterQuickAsk, object: nil)
                }
                Button("Quick Open…") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterCommandPalette, object: nil)
                }
                .keyboardShortcut("k", modifiers: .command)
                Button("Next Waiting Item") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterJumpAttention, object: nil)
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Approve Pending") {
                    NotificationCenter.default.post(name: .musterApprovePending, object: nil)
                }
                .keyboardShortcut(.return, modifiers: [.command, .option])
                Button("Deny Pending") {
                    NotificationCenter.default.post(name: .musterDenyPending, object: nil)
                }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                Button("Stop All Working") {
                    appDelegate.model.stopAllWorking()
                }
                .keyboardShortcut(".", modifiers: [.command, .option])
                Divider()
                Button("Find in Conversation…") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterFindInConversation, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
                Button("Find Next") {
                    NotificationCenter.default.post(name: .musterFindNext, object: nil)
                }
                .keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") {
                    NotificationCenter.default.post(name: .musterFindPrevious, object: nil)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Back") {
                    NotificationCenter.default.post(name: .musterNavBack, object: nil)
                }
                .keyboardShortcut("[", modifiers: .command)
                Button("Forward") {
                    NotificationCenter.default.post(name: .musterNavForward, object: nil)
                }
                .keyboardShortcut("]", modifiers: .command)
                Menu("Jump to Teammate or Room") {
                    ForEach(1...9, id: \.self) { slot in
                        Button("Slot \(slot)") {
                            appDelegate.showMainWindow()
                            NotificationCenter.default.post(name: .musterJumpSlot, object: nil, userInfo: ["slot": slot])
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(slot)")), modifiers: .command)
                    }
                }
                Divider()
                Button("Connectors") { showLibrary("connectors") }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Skills") { showLibrary("skills") }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Teammate Templates") { showLibrary("teammates") }
                Divider()
            }
            CommandGroup(replacing: .help) {
                Button("Setup Guide…") {
                    appDelegate.showMainWindow()
                    NotificationCenter.default.post(name: .musterShowOnboarding, object: nil)
                }
                Divider()
                // For a bug report: versions, what is set up, the latest problems. No keys or chats.
                Button("Copy Diagnostics") {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(appDelegate.model.diagnosticsReport(appVersion: version), forType: .string)
                }
            }
        }
    }
    private func showLibrary(_ section: String) {
        appDelegate.showMainWindow()
        NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": section])
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // A first launch starts the Lead on a coding tool already on this Mac, when there is one.
    let model = AppModel(firstLaunchBrains: LocalBrain.enabledCases.filter { LocalBrainLocator().executable(for: $0) != nil })
    private var window: NSWindow?
    private var island: NotchIsland?
    private var quickAsk: QuickAskPanel?
    private var liveCapsule: LiveCapsulePanel?
    private var desktopOverlay: DesktopOverlayPanel?
    private var driveCursorOverlay: DriveCursorOverlayPanel?
    private var driveScreenGlow: DriveScreenGlowPanel?
    private var emergencyStopMonitor: DesktopEmergencyStopMonitor?
    private var driveKillSwitchMonitor: DriveKillSwitchMonitor?
    private var quickAskObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?

    /// `swift run` starts a bare executable; this makes it a regular app with a Dock icon and focus.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        Appearance.applySaved()
        attach(model)
        // A paired Telegram chat is listened to while Muster is open.
        model.startChatApps()
        Task { await model.startCalendarFeed() }
        Task { await model.startRoutineWebhooks() }
        showMainWindow()
        island = NotchIsland(model: model) { [weak self] in
            self?.showMainWindow()
            NSApp.activate()
        }
        quickAsk = QuickAskPanel(model: model) { [weak self] in
            self?.showMainWindow()
            NSApp.activate()
        }
        liveCapsule = LiveCapsulePanel(model: model) { [weak self] in
            self?.showMainWindow()
            NSApp.activate()
        }
        desktopOverlay = DesktopOverlayPanel(model: model)
        driveCursorOverlay = DriveCursorOverlayPanel(model: model)
        driveScreenGlow = DriveScreenGlowPanel(model: model)
        emergencyStopMonitor = DesktopEmergencyStopMonitor(model: model)
        driveKillSwitchMonitor = DriveKillSwitchMonitor(model: model)
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.handleSystemSleepOrLock(reason: "Mac went to sleep")
            }
        }
        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.handleSystemSleepOrLock(reason: "Screen locked")
            }
        }
        quickAskObserver = NotificationCenter.default.addObserver(
            forName: .musterQuickAsk, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.quickAsk?.toggle()
            }
        }
        NSApp.activate()
    }

    /// With the menu bar icon, closing the window keeps the crew running: routines fire and
    /// chat apps answer. Without it, closing the window quits as before.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !MenuBarIcon.isShown
    }

    /// Clicking the Dock icon with no window open brings the crew back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    /// Local MCP servers and background jobs run as child processes; none should outlive the app.
    func applicationWillTerminate(_ notification: Notification) {
        model.stopLive(reason: "Muster quit")
        liveCapsule?.teardown()
        driveKillSwitchMonitor?.teardown()
        emergencyStopMonitor?.teardown()
        driveScreenGlow?.teardown()
        driveCursorOverlay?.teardown()
        desktopOverlay?.teardown()
        quickAsk?.teardown()
        if let quickAskObserver { NotificationCenter.default.removeObserver(quickAskObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let screenLockObserver { DistributedNotificationCenter.default().removeObserver(screenLockObserver) }
        model.shutdownConnectors()
        model.shutdownJobs()
        model.shutdownMCPBridge()
        // Hanging up is what stops a step in a remote workspace, and no key stays in an agent.
        OpenSSHConnections.endAll()
        // The last changes are on disk before the process goes.
        model.flushSave()
    }

    /// The crew's window, built by AppKit rather than a SwiftUI WindowGroup: on macOS 26 a
    /// WindowGroup window frosts whatever sits under its title bar, which is where our header
    /// lives (ADR 0003). One window, its frame remembered between launches.
    func showMainWindow() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Muster"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 820, height: 520)
        let host = NSHostingView(rootView: ContentView().environment(model))
        // The window keeps its own size (contentMinSize above). Left to its default, the hosting
        // view measured the whole window, every message included, after every change to work out
        // an ideal and a minimum size nobody uses: most of a core while a reply streamed.
        host.sizingOptions = []
        window.contentView = host
        WindowChrome.configure(window)
        if !window.setFrameUsingName("MusterMain") { window.center() }
        window.setFrameAutosaveName("MusterMain")
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    private var attached = false

    /// Starts routines and routes their results to notifications.
    func attach(_ model: AppModel) {
        guard !attached else { return }
        attached = true
        // Notifications need a real bundle; `swift run` has none and would crash asking.
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
            model.onRoutineFinished = { [weak model] routine, written in
                let name = model?.agent(routine.agentID)?.name ?? "Muster"
                Self.notify(title: "\(name) · \(routine.title)", body: written, agentID: routine.agentID)
            }
            // Named by a teammate while looking elsewhere: say so, and a click goes there.
            // A remote step is approved on its own card: this brings the chat that has it.
            model.onReview = { [weak self] _ in self?.showMainWindow() }
            model.onMentioned = { [weak model] agent, roomID, text in
                guard !NSApp.isActive else { return }
                let place = roomID.flatMap { model?.room($0)?.name }
                Self.notify(
                    title: "\(agent.name) mentioned you" + (place.map { " in \($0)" } ?? ""),
                    body: text, agentID: agent.id, roomID: roomID
                )
            }
        }
        model.startScheduler()
    }

    private static func notify(title: String, body: String, agentID: UUID, roomID: UUID? = nil) {
        let firstLine = (body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
            .replacingOccurrences(of: "**", with: "")
        let id = agentID.uuidString
        Task {
            let center = UNUserNotificationCenter.current()
            // Asks once; after that macOS remembers the answer.
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = firstLine.isEmpty ? "Done." : firstLine
            content.userInfo = ["agentID": id, "roomID": roomID?.uuidString ?? ""]
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Clicking a routine's notification opens that teammate's conversation.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let id = info["agentID"] as? String
        let room = (info["roomID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        await MainActor.run {
            self.showMainWindow()
            if let room {
                NotificationCenter.default.post(name: .musterOpenRoom, object: nil, userInfo: ["roomID": room])
            } else {
                NotificationCenter.default.post(name: .musterOpenTeammate, object: nil, userInfo: ["agentID": id ?? ""])
            }
            NSApp.activate()
        }
    }
}
