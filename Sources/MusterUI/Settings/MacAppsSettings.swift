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

/// Other apps, read through their accessibility tree. Needs a tool the person installs and the
/// Accessibility permission; the line under the name says which is missing.
private struct ComputerUseRow: View {
    @Environment(AppModel.self) private var model
    @State private var isOn = false
    @State private var installed = false
    @State private var trusted = false
    @State private var installing = false
    @State private var installProblem: String?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "eye")
                .font(Theme.Glyph.macApp)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Other apps")
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                Text("A teammate can read an open app after you allow it, and click or type only when you press Run.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Circle()
                        .fill(isOn && installed && trusted ? Theme.tint(.sage) : Theme.hairlineStrong)
                        .frame(width: 6, height: 6)
                    Text(line)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .textSelection(.enabled)
                    if isOn, !installed {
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
                    if isOn, installed, !trusted {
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

    private var line: String {
        if !isOn { return "Off" }
        if let installProblem, !installed { return installProblem }
        if !installed { return installing ? "Downloading agent-desktop…" : "Needs agent-desktop, open source by Vercel Labs." }
        if !trusted { return "Allow Muster under Accessibility." }
        return "On for the crew"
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
        installed = model.desktop.toolURL() != nil
        trusted = model.desktop.isTrusted()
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
                Text(app.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

    /// Always one line, so asking macOS does not shove the rows apart.
    private var status: some View {
        HStack(spacing: 6) {
            if pending {
                ProgressView().controlSize(.mini)
            } else {
                Circle()
                    .fill(allowed ? Theme.tint(.sage) : Theme.hairlineStrong)
                    .frame(width: 6, height: 6)
            }
            Text(line)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(Theme.rowDetail)
        .foregroundStyle(Theme.secondary)
        .frame(height: 18, alignment: .leading)
        .help(denied && !allowed ? "Allow Muster in System Settings ▸ Privacy & Security ▸ \(app.name)." : "")
    }

    private var line: String {
        if pending { return "Asking macOS…" }
        if allowed { return "On for the crew" }
        if denied { return "Not allowed. Turn it on in System Settings ▸ Privacy & Security." }
        return "Off"
    }
}
