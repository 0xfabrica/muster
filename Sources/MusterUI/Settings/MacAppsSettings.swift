import ApplicationServices
import AppKit
import MusterCore
import SwiftUI

struct MacAppsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var switches: [MacApp: Bool] = [:]
    @State private var pending: MacApp?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Apps on this Mac. Off until you switch one on. Reading needs nothing more; adding an event or a reminder asks you in the chat.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: 0) {
                    ForEach(MacApp.allCases) { app in
                        MacAppRow(
                            app: app,
                            isOn: Binding(
                                get: { switches[app] ?? false },
                                set: { want in set(app, on: want) }
                            ),
                            pending: pending == app,
                            allowed: model.isMacAppOn(app),
                            denied: model.macAppAccess[app] == .denied
                        )
                        .disabled(pending != nil)
                        if app != MacApp.allCases.last {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 56).padding(.trailing, 16)
                        }
                    }
                }
                .settingsCard()

                ComputerUseRow()
                    .settingsCard()

                LiveAndDriveSettingsCard()
                    .settingsCard()
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            for app in MacApp.allCases { switches[app] = model.isMacAppOn(app) }
        }
    }

    private func set(_ app: MacApp, on: Bool) {
        switches[app] = on
        pending = app
        Task {
            _ = await model.setMacApp(app, on: on)
            switches[app] = model.isMacAppOn(app)
            pending = nil
        }
    }
}

/// Other apps, read through macOS Accessibility natively and optionally operated via the legacy
/// `agent-desktop` CLI. Reports Accessibility permission and optional CLI installation separately
/// so native reads work without installing the CLI (Phase 1, ADR 0058).
private struct ComputerUseRow: View {
    @Environment(AppModel.self) private var model
    @State private var isOn = false
    @State private var status = DesktopBackendStatus(
        accessibilityGranted: false,
        nativeAvailability: .unavailable(reason: ""),
        legacyCLIInstalled: false,
        legacyAvailability: .unavailable(reason: "")
    )
    @State private var installing = false
    @State private var installProblem: String?

    private var readyToRead: Bool { isOn && status.canReadAnyBackend }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "eye")
                .font(Theme.Glyph.macApp)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("Other apps")
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                Text("A teammate can read an open app after you allow it, and act there only when you press Run.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if isOn {
                    // Line 1: macOS Accessibility permission (sufficient for native reads without CLI).
                    HStack(spacing: 6) {
                        Circle()
                            .fill(readyToRead ? Theme.tint(.sage) : Theme.hairlineStrong)
                            .frame(width: 6, height: 6)
                        Text(accessibilityLine)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                        if isOn, !status.accessibilityGranted {
                            Button("Open Settings") {
                                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                            }
                            .buttonStyle(.textLink)
                        }
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .frame(height: 18, alignment: .leading)
                }

                // Line 2: Legacy CLI installation status, reported independently from Accessibility.
                if isOn {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(status.legacyCLIInstalled ? Theme.tint(.sage) : Theme.hairlineStrong)
                            .frame(width: 6, height: 6)
                        Text(cliLine)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                        if !status.legacyCLIInstalled {
                            if installing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Button("Install") { install() }
                                    .buttonStyle(.textLink)
                                    .help("Downloads agent-desktop \(DesktopInstaller.version) (Vercel Labs, Apache-2.0) from npm, checks its fingerprint, and keeps it in Muster's folder. No Terminal needed.")
                            }
                            Button {
                                NSWorkspace.shared.open(DesktopInstaller.repository)
                            } label: {
                                HStack(spacing: 2) {
                                    Text("Source on GitHub")
                                    Image(systemName: "arrow.up.forward").font(Theme.Glyph.linkArrow)
                                }
                            }
                            .buttonStyle(TextLinkStyle(color: Theme.secondary))
                            .help("github.com/vercel-labs/agent-desktop: the code Muster downloads, open to read.")
                        }
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .frame(height: 18, alignment: .leading)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: Binding(get: { isOn }, set: { want in
                isOn = want
                model.setComputerUse(want)
                refresh()
            }))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel(isOn ? "Turn other apps off" : "Turn other apps on")
            .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .onAppear {
            isOn = model.isComputerUseOn
            refresh()
        }
        // Coming back from System Settings, the permission may have changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private var accessibilityLine: String {
        if !status.accessibilityGranted { return "Accessibility: allow Muster in System Settings." }
        if status.canReadNatively { return "Accessibility: ready (native reads need no CLI)" }
        return "Accessibility: allowed"
    }

    private var cliLine: String {
        if let installProblem, !status.legacyCLIInstalled { return installProblem }
        if status.legacyCLIInstalled { return "Legacy CLI (agent-desktop): installed" }
        return installing ? "Downloading agent-desktop…" : "Legacy CLI (optional): agent-desktop not installed"
    }

    private func install() {
        installing = true
        installProblem = nil
        Task {
            do {
                try await DesktopInstaller().install()
            } catch {
                installProblem = error.localizedDescription
            }
            installing = false
            refresh()
        }
    }

    private func refresh() {
        status = model.desktopStatus
    }
}

/// Live voice, Drive cursor ergonomics, screen edge glow, and macOS privacy readiness checklist.
private struct LiveAndDriveSettingsCard: View {
    @AppStorage(DrivePreferences.cursorSpeedKey) private var cursorSpeedRaw = DriveCursorSpeed.normal.rawValue
    @AppStorage(DrivePreferences.showScreenGlowKey) private var showScreenGlow = true
    @State private var readiness = LiveReadinessReport.probeCurrent()

    private var cursorSpeed: Binding<DriveCursorSpeed> {
        Binding(
            get: { DriveCursorSpeed(rawValue: cursorSpeedRaw) ?? .normal },
            set: { cursorSpeedRaw = $0.rawValue }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "waveform.badge.mic")
                    .font(Theme.Glyph.macApp)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Live & Drive")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    Text("Hands-free voice and screen control. Double-tap Esc or press ⌘⇧. anywhere to stop immediately.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 16)

            // Ergonomic Drive settings (non-sensitive; Drive permissions still require per-session opt-in).
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pointer speed")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text("How smoothly Drive moves the cursor between clicks.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
                Picker("Pointer speed", selection: cursorSpeed) {
                    ForEach(DriveCursorSpeed.allCases) { speed in
                        Text(speed.title).tag(speed)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 196)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 16)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen edge glow while driving")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text("Shows a subtle border around the active display while a teammate moves the cursor or types.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $showScreenGlow)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Show screen edge glow while driving")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.horizontal, 16)

            // Live macOS permissions checklist.
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions for Muster")
                    .font(Theme.rowDetail.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                permissionRow(
                    title: "Accessibility",
                    detail: "Read windows and drive pointer/keyboard",
                    granted: readiness.accessibilityTrusted,
                    pane: "Privacy_Accessibility"
                )
                permissionRow(
                    title: "Screen Recording",
                    detail: "Live screen frames in Full Live",
                    granted: readiness.screenRecordingGranted,
                    pane: "Privacy_ScreenCapture"
                )
                permissionRow(
                    title: "Microphone",
                    detail: "Voice control and Live listening",
                    granted: readiness.microphoneAuthorized,
                    pane: "Privacy_Microphone"
                )
                permissionRow(
                    title: "Speech Recognition",
                    detail: "On-device speech commands",
                    granted: readiness.speechAuthorized,
                    pane: "Privacy_SpeechRecognition"
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .onAppear { readiness = LiveReadinessReport.probeCurrent() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            readiness = LiveReadinessReport.probeCurrent()
        }
    }

    private func permissionRow(title: String, detail: String, granted: Bool, pane: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(granted ? Theme.tint(.sage) : Theme.hairlineStrong)
                .frame(width: 7, height: 7)
            Text(title)
                .font(Theme.smallDetail.weight(.medium))
                .foregroundStyle(Theme.text)
            Text("· \(detail)")
                .font(Theme.smallDetail)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if granted {
                Text("Allowed")
                    .font(Theme.meta)
                    .foregroundStyle(Theme.tint(.sage))
            } else {
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.textLink)
                .font(Theme.smallDetail)
            }
        }
    }
}

/// A Mac app as the system draws its icon, read from the app on this Mac; its symbol on a quiet
/// tile when the app is not there.
private struct MacAppIcon: View {
    let app: MacApp

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        } else {
            Image(systemName: app.symbol)
                .font(Theme.Glyph.macApp)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

private struct MacAppRow: View {
    let app: MacApp
    @Binding var isOn: Bool
    let pending: Bool
    let allowed: Bool
    let denied: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            MacAppIcon(app: app)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                status
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityLabel(isOn ? "Turn \(app.name) off" : "Turn \(app.name) on")
                .padding(.top, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// What the app is for. While macOS is asked, or when it said no, that instead, on the same
    /// line, so nothing moves. On and off are the switch's to say.
    private var status: some View {
        HStack(spacing: 6) {
            if pending { ProgressView().controlSize(.mini) }
            Text(line)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(Theme.rowDetail)
        .foregroundStyle(denied && !allowed ? Theme.tint(.amber) : Theme.secondary)
        .frame(height: 18, alignment: .leading)
        .help(denied && !allowed ? "Allow Muster in System Settings ▸ Privacy & Security ▸ \(app.name)." : "")
    }

    private var line: String {
        if pending { return "Asking macOS…" }
        if denied, !allowed { return "Not allowed. Turn it on in System Settings ▸ Privacy & Security." }
        return app.summary
    }
}
