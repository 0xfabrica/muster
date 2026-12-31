import Foundation
#if os(macOS)
import AppKit
#endif

/// Verified installed macOS application catalog and `NSWorkspace` launcher for Muster Live
/// (Spec 0005, ADR 0060). Uses ONLY public `NSWorkspace`, `FileManager` and `Bundle` APIs —
/// never Spotlight, Finder, shell, AppleScript, or arbitrary file paths.

// MARK: App record & resolution

public struct InstalledAppRecord: Equatable, Hashable, Sendable {
    public var bundleID: String
    public var displayName: String
    public var localizedNames: [String]
    public var bundleURL: URL
    public var isRunning: Bool
    public var processID: Int32?

    public init(
        bundleID: String,
        displayName: String,
        localizedNames: [String] = [],
        bundleURL: URL,
        isRunning: Bool = false,
        processID: Int32? = nil
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.localizedNames = localizedNames
        self.bundleURL = bundleURL
        self.isRunning = isRunning
        self.processID = processID
    }
}

public enum LiveAppMatchResult: Equatable, Sendable {
    case unique(InstalledAppRecord)
    case ambiguous([InstalledAppRecord])
    case notFound
}

public enum LiveAppLaunchOutcome: Equatable, Sendable {
    case opened(app: InstalledAppRecord, coldStart: Bool, confirmedFrontmost: Bool, dispatchMs: Double, confirmMs: Double)
    case ambiguous(query: String, candidates: [InstalledAppRecord])
    case notFound(query: String)
    case notAuthorized(reason: String)
    case failed(reason: String)
}

#if os(macOS)
/// Deterministic, offline-testable installed-app resolver supporting localized Spanish and English names.
public enum InstalledAppCatalog {
    /// Well-known bilingual macOS system app aliases mapped to verified Apple bundle identifiers.
    /// An alias resolves ONLY when that exact bundle identifier exists in the verified installed catalog.
    static let localizedBundleAliases: [String: String] = [
        "ajustes": "com.apple.systempreferences",
        "ajustes del sistema": "com.apple.systempreferences",
        "preferencias": "com.apple.systempreferences",
        "preferencias del sistema": "com.apple.systempreferences",
        "configuracion": "com.apple.systempreferences",
        "system settings": "com.apple.systempreferences",
        "settings": "com.apple.systempreferences",
        "notas": "com.apple.Notes",
        "notes": "com.apple.Notes",
        "editor de texto": "com.apple.TextEdit",
        "textedit": "com.apple.TextEdit",
        "text edit": "com.apple.TextEdit",
        "safari": "com.apple.Safari",
        "correo": "com.apple.mail",
        "correo electronico": "com.apple.mail",
        "email": "com.apple.mail",
        "mail": "com.apple.mail",
        "mensajes": "com.apple.MobileSMS",
        "messages": "com.apple.MobileSMS",
        "calendario": "com.apple.iCal",
        "calendar": "com.apple.iCal",
        "recordatorios": "com.apple.reminders",
        "reminders": "com.apple.reminders",
        "contactos": "com.apple.AddressBook",
        "contacts": "com.apple.AddressBook",
        "calculadora": "com.apple.calculator",
        "calculator": "com.apple.calculator",
        "vista previa": "com.apple.Preview",
        "preview": "com.apple.Preview",
        "terminal": "com.apple.Terminal",
        "fotos": "com.apple.Photos",
        "photos": "com.apple.Photos",
        "musica": "com.apple.Music",
        "music": "com.apple.Music",
        "mapas": "com.apple.Maps",
        "maps": "com.apple.Maps",
        "libros": "com.apple.iBooksX",
        "books": "com.apple.iBooksX",
        "monitor de actividad": "com.apple.ActivityMonitor",
        "activity monitor": "com.apple.ActivityMonitor",
        "finder": "com.apple.finder",
    ]

    public static func resolve(query: String, in catalog: [InstalledAppRecord]) -> LiveAppMatchResult {
        let normQuery = LiveCommandParser.normalize(query)
        let compactQuery = normQuery.replacingOccurrences(of: " ", with: "")
        guard !normQuery.isEmpty else { return .notFound }

        // 1. Exact match on displayName or localizedNames (normalized, accent/case insensitive).
        let exact = catalog.filter { record in
            allNormalizedNames(for: record).contains { $0 == normQuery || $0.replacingOccurrences(of: " ", with: "") == compactQuery }
        }
        if exact.count == 1 { return .unique(exact[0]) }
        if exact.count > 1 { return .ambiguous(exact) }

        // 2. Bilingual built-in bundle ID alias (ONLY if that exact bundle ID is installed in `catalog`).
        if let targetBundleID = localizedBundleAliases[normQuery] {
            let aliasMatches = catalog.filter { $0.bundleID.caseInsensitiveCompare(targetBundleID) == .orderedSame }
            if aliasMatches.count == 1 { return .unique(aliasMatches[0]) }
            if aliasMatches.count > 1 { return .ambiguous(aliasMatches) }
        }

        // 3. Unique prefix or standalone-word match (if >1 match, fail closed with `.ambiguous` so Live asks the user).
        if normQuery.count >= 3 {
            let prefixOrWordMatches = catalog.filter { record in
                allNormalizedNames(for: record).contains { candidate in
                    candidate.hasPrefix(normQuery + " ")
                        || candidate.replacingOccurrences(of: " ", with: "").hasPrefix(compactQuery)
                        || candidate.split(separator: " ").contains(Substring(normQuery))
                }
            }
            if prefixOrWordMatches.count == 1 { return .unique(prefixOrWordMatches[0]) }
            if prefixOrWordMatches.count > 1 { return .ambiguous(prefixOrWordMatches) }
        }

        return .notFound
    }

    private static func allNormalizedNames(for record: InstalledAppRecord) -> [String] {
        var names = [LiveCommandParser.normalize(record.displayName)]
        for loc in record.localizedNames {
            let n = LiveCommandParser.normalize(loc)
            if !n.isEmpty && !names.contains(n) { names.append(n) }
        }
        let stem = record.bundleURL.deletingPathExtension().lastPathComponent
        let normStem = LiveCommandParser.normalize(stem)
        if !normStem.isEmpty && !names.contains(normStem) { names.append(normStem) }
        return names
    }
}
#endif

// MARK: Launcher protocol & production NSWorkspace implementation

public protocol LiveAppLaunching: Sendable {
    func installedApps() -> [InstalledAppRecord]
    func frontmostApp() -> DesktopAppInstance?
    /// True while a password field has the keyboard in any app.
    func isSecureFieldFocused() -> Bool
    func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome
    func openURL(_ url: URL, browserQuery: String?, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome
}

public extension LiveAppLaunching {
    /// For fakes; `WorkspaceAppLauncher` asks macOS.
    func isSecureFieldFocused() -> Bool { false }

    func openOrFocus(query: String) async -> LiveAppLaunchOutcome {
        await openOrFocus(query: query, confirmTimeout: 1.5)
    }

    func openURL(_ url: URL, browserQuery: String?, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
        .failed(reason: "Local URL opening is not configured.")
    }
}

#if os(macOS)
/// Real macOS app discovery and activation via documented `NSWorkspace`, `FileManager` and `Bundle`
/// APIs. Never touches Spotlight, Finder, shell, AppleScript, or arbitrary file paths.
public final class WorkspaceAppLauncher: LiveAppLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var cachedCatalog: [InstalledAppRecord] = []
    private var cachedAt: Date = .distantPast
    private let cacheTTL: TimeInterval
    private let extraSearchDirectories: [URL]

    /// Internal seam allowing deterministic offline tests to observe cancellation boundaries
    /// immediately before every `NSWorkspace` open/activate call (including the fallback).
    struct WorkspaceDispatchHooks: Sendable {
        var findRunning: @MainActor @Sendable (String) -> (pid: pid_t, unhide: @MainActor () -> Void, activate: @MainActor () -> Bool)?
        var openApplication: @Sendable (URL, NSWorkspace.OpenConfiguration) async throws -> pid_t
        var openURLWithApp: @Sendable (URL, URL, NSWorkspace.OpenConfiguration) async throws -> pid_t
        var frontmostBundleID: @MainActor @Sendable () -> String?
        var defaultBrowserURL: @MainActor @Sendable (URL) -> URL?

        static let system = WorkspaceDispatchHooks(
            findRunning: { bundleID in
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .first(where: { !$0.isTerminated }) else { return nil }
                return (
                    pid: app.processIdentifier,
                    unhide: { _ = app.unhide() },
                    activate: { app.activate(options: [.activateAllWindows]) }
                )
            },
            openApplication: { url, config in
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                return app.processIdentifier
            },
            openURLWithApp: { url, appURL, config in
                let app = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                return app.processIdentifier
            },
            frontmostBundleID: {
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            },
            defaultBrowserURL: { url in
                NSWorkspace.shared.urlForApplication(toOpen: url)
            }
        )
    }

    private let hooks: WorkspaceDispatchHooks

    public init(cacheTTL: TimeInterval = 30, extraSearchDirectories: [URL] = []) {
        self.cacheTTL = cacheTTL
        self.extraSearchDirectories = extraSearchDirectories
        self.hooks = .system
    }

    init(cacheTTL: TimeInterval = 30, extraSearchDirectories: [URL] = [], hooks: WorkspaceDispatchHooks) {
        self.cacheTTL = cacheTTL
        self.extraSearchDirectories = extraSearchDirectories
        self.hooks = hooks
    }

    public func installedApps() -> [InstalledAppRecord] {
        let now = Date()
        let cached: [InstalledAppRecord]? = lock.withLock {
            if !cachedCatalog.isEmpty && now.timeIntervalSince(cachedAt) < cacheTTL {
                return cachedCatalog
            }
            return nil
        }
        let base = cached ?? scanInstalledBundles()
        if cached == nil {
            lock.withLock {
                cachedCatalog = base
                cachedAt = now
            }
        }
        return mergeRunningStatus(into: base)
    }

    public func invalidateCache() {
        lock.withLock {
            cachedCatalog = []
            cachedAt = .distantPast
        }
    }

    public func frontmostApp() -> DesktopAppInstance? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let name = app.localizedName, !name.isEmpty else { return nil }
        return DesktopAppInstance(appName: name, bundleID: app.bundleIdentifier, processID: app.processIdentifier)
    }

    public func isSecureFieldFocused() -> Bool {
        LiveSecureFieldDetector.isFocused(in: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    public func openOrFocus(query: String, confirmTimeout: TimeInterval = 1.5) async -> LiveAppLaunchOutcome {
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        let catalog = installedApps()
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        switch InstalledAppCatalog.resolve(query: query, in: catalog) {
        case .notFound:
            return .notFound(query: query)
        case let .ambiguous(candidates):
            return .ambiguous(query: query, candidates: candidates)
        case let .unique(record):
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            return await activateOrLaunch(record, confirmTimeout: confirmTimeout)
        }
    }

    public func openURL(_ url: URL, browserQuery: String?, confirmTimeout: TimeInterval = 2.0) async -> LiveAppLaunchOutcome {
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        // Defense-in-depth validation: strictly public https:// URLs only.
        guard url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased(),
              !host.isEmpty,
              host != "localhost",
              host != "127.0.0.1",
              !host.hasPrefix("169.254.") else {
            return .notAuthorized(reason: "Only public https:// websites can be opened locally.")
        }

        let catalog = installedApps()
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        let targetBrowser: InstalledAppRecord
        if let browserQuery, !browserQuery.isEmpty {
            switch InstalledAppCatalog.resolve(query: browserQuery, in: catalog) {
            case .notFound:
                return .notFound(query: browserQuery)
            case let .ambiguous(candidates):
                return .ambiguous(query: browserQuery, candidates: candidates)
            case let .unique(record):
                targetBrowser = record
            }
        } else {
            let defaultURL = await MainActor.run {
                hooks.defaultBrowserURL(url)
            }
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            guard let defaultURL else {
                return .failed(reason: "No default web browser is available.")
            }
            if let match = catalog.first(where: { $0.bundleURL.standardizedFileURL == defaultURL.standardizedFileURL }) {
                targetBrowser = match
            } else {
                let bundle = Bundle(url: defaultURL)
                let bid = bundle?.bundleIdentifier ?? defaultURL.lastPathComponent
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? defaultURL.deletingPathExtension().lastPathComponent
                targetBrowser = InstalledAppRecord(bundleID: bid, displayName: name, bundleURL: defaultURL)
            }
        }

        let dispatchStart = LiveLatencyTracker.monotonicNanos()
        let wasRunning = await MainActor.run {
            hooks.findRunning(targetBrowser.bundleID) != nil
        }
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.hidesOthers = false
        config.createsNewApplicationInstance = false
        do {
            let pid = try await hooks.openURLWithApp(url, targetBrowser.bundleURL, config)
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            let dispatchEnd = LiveLatencyTracker.monotonicNanos()
            let dispatchMs = LiveLatencyTracker.millis(from: dispatchStart, to: dispatchEnd)
            let confirmed = await waitForFrontmost(bundleID: targetBrowser.bundleID, timeout: confirmTimeout)
            let confirmEnd = LiveLatencyTracker.monotonicNanos()
            let confirmMs = LiveLatencyTracker.millis(from: dispatchEnd, to: confirmEnd)
            var updated = targetBrowser
            updated.isRunning = true
            updated.processID = pid
            return .opened(
                app: updated,
                coldStart: !wasRunning,
                confirmedFrontmost: confirmed,
                dispatchMs: dispatchMs,
                confirmMs: confirmMs
            )
        } catch {
            return .failed(reason: "Could not open \(host) in \(targetBrowser.displayName): \(error.localizedDescription)")
        }
    }

    /// Directly launches or activates a verified `.app` bundle (used both by `openOrFocus` and by
    /// disposable temporary `.app` latency benchmarks). Checks `Task.isCancelled` immediately before
    /// every `NSWorkspace` open, unhide, and activation fallback.
    public func activateOrLaunch(
        _ record: InstalledAppRecord,
        confirmTimeout: TimeInterval = 1.5
    ) async -> LiveAppLaunchOutcome {
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        let dispatchStart = LiveLatencyTracker.monotonicNanos()

        let existing = await MainActor.run {
            hooks.findRunning(record.bundleID)
        }
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.hidesOthers = false
        config.createsNewApplicationInstance = false

        if let running = existing {
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            await MainActor.run {
                running.unhide()
            }
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            // On macOS 14+, cooperative `NSRunningApplication.activate()` can be declined when
            // Muster itself is in the background (the normal Live case). Routing through
            // `NSWorkspace.shared.openApplication(at:configuration:)` with `activates = true`
            // reliably brings the existing instance to the front and reopens its main window.
            let openedPID: pid_t?
            do {
                openedPID = try await hooks.openApplication(record.bundleURL, config)
            } catch {
                openedPID = nil
            }
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            if openedPID == nil {
                _ = await MainActor.run {
                    guard !Task.isCancelled else { return false }
                    return running.activate()
                }
            }
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            let dispatchEnd = LiveLatencyTracker.monotonicNanos()
            let dispatchMs = LiveLatencyTracker.millis(from: dispatchStart, to: dispatchEnd)

            let confirmed = await waitForFrontmost(bundleID: record.bundleID, timeout: confirmTimeout)
            let confirmEnd = LiveLatencyTracker.monotonicNanos()
            let confirmMs = LiveLatencyTracker.millis(from: dispatchEnd, to: confirmEnd)

            var updated = record
            updated.isRunning = true
            updated.processID = openedPID ?? running.pid
            if openedPID == nil && !confirmed {
                return .failed(reason: "Could not bring \(record.displayName) to the front.")
            }
            return .opened(
                app: updated,
                coldStart: false,
                confirmedFrontmost: confirmed,
                dispatchMs: dispatchMs,
                confirmMs: confirmMs
            )
        }

        // Cold start via documented NSWorkspace.openApplication(at:configuration:).
        guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
        do {
            let launchedPID = try await hooks.openApplication(record.bundleURL, config)
            guard !Task.isCancelled else { return .failed(reason: "Cancelled.") }
            let dispatchEnd = LiveLatencyTracker.monotonicNanos()
            let dispatchMs = LiveLatencyTracker.millis(from: dispatchStart, to: dispatchEnd)

            let confirmed = await waitForFrontmost(bundleID: record.bundleID, timeout: confirmTimeout)
            let confirmEnd = LiveLatencyTracker.monotonicNanos()
            let confirmMs = LiveLatencyTracker.millis(from: dispatchEnd, to: confirmEnd)

            var updated = record
            updated.isRunning = true
            updated.processID = launchedPID
            return .opened(
                app: updated,
                coldStart: true,
                confirmedFrontmost: confirmed,
                dispatchMs: dispatchMs,
                confirmMs: confirmMs
            )
        } catch {
            return .failed(reason: "Could not open \(record.displayName): \(error.localizedDescription)")
        }
    }

    private func waitForFrontmost(bundleID: String, timeout: TimeInterval) async -> Bool {
        let deadlineNanos = LiveLatencyTracker.monotonicNanos() + UInt64(max(0.05, timeout) * 1_000_000_000)
        while LiveLatencyTracker.monotonicNanos() < deadlineNanos {
            if Task.isCancelled { return false }
            let isFront: Bool = await MainActor.run {
                hooks.frontmostBundleID()?.caseInsensitiveCompare(bundleID) == .orderedSame
            }
            if isFront { return true }
            try? await Task.sleep(for: .milliseconds(15))
            if Task.isCancelled { return false }
        }
        guard !Task.isCancelled else { return false }
        return await MainActor.run {
            hooks.frontmostBundleID()?.caseInsensitiveCompare(bundleID) == .orderedSame
        }
    }

    private func scanInstalledBundles() -> [InstalledAppRecord] {
        let fm = FileManager.default
        let directories: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ] + extraSearchDirectories

        var seenBundleIDs: Set<String> = []
        var records: [InstalledAppRecord] = []

        func registerBundle(at url: URL) {
            let resolvedURL = url.resolvingSymlinksInPath()
            let bundle = Bundle(url: resolvedURL) ?? Bundle(url: url)
            guard let bundle,
                  let bundleID = bundle.bundleIdentifier,
                  !bundleID.isEmpty,
                  seenBundleIDs.insert(bundleID.lowercased()).inserted else { return }

            let localized = Self.localizedNames(for: bundle, url: url)
            let displayName = localized.first ?? url.deletingPathExtension().lastPathComponent
            records.append(InstalledAppRecord(
                bundleID: bundleID,
                displayName: displayName,
                localizedNames: localized,
                bundleURL: resolvedURL
            ))
        }

        for dir in directories {
            // Do NOT pass `.skipsHiddenFiles`: on macOS 14+, Apple Cryptex apps such as
            // `/Applications/Safari.app` are symlinks carrying the `UF_HIDDEN` flag and would be
            // omitted. Filter dotfiles explicitly by leading "." instead.
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            ) else { continue }
            for url in entries where !url.lastPathComponent.hasPrefix(".") && url.pathExtension.lowercased() == "app" {
                registerBundle(at: url)
            }
        }

        // Fallback via public NSWorkspace bundle-ID lookup for standard macOS system apps
        // (e.g. Safari in Cryptexes, Finder in CoreServices) if not already discovered above.
        for bundleID in Set(InstalledAppCatalog.localizedBundleAliases.values) {
            guard !seenBundleIDs.contains(bundleID.lowercased()),
                  let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            registerBundle(at: appURL)
        }

        return records.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func mergeRunningStatus(into base: [InstalledAppRecord]) -> [InstalledAppRecord] {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.activationPolicy == .regular }
        var byBundleID: [String: NSRunningApplication] = [:]
        for app in running {
            if let bid = app.bundleIdentifier?.lowercased() {
                byBundleID[bid] = app
            }
        }
        var result = base.map { record -> InstalledAppRecord in
            var copy = record
            if let run = byBundleID[record.bundleID.lowercased()] {
                copy.isRunning = true
                copy.processID = run.processIdentifier
                if let locName = run.localizedName, !locName.isEmpty, !copy.localizedNames.contains(locName) {
                    copy.localizedNames.append(locName)
                }
            }
            return copy
        }
        let known = Set(result.map { $0.bundleID.lowercased() })
        for app in running {
            guard let bid = app.bundleIdentifier,
                  !known.contains(bid.lowercased()),
                  let url = app.bundleURL,
                  let name = app.localizedName, !name.isEmpty else { continue }
            result.append(InstalledAppRecord(
                bundleID: bid,
                displayName: name,
                localizedNames: [name],
                bundleURL: url,
                isRunning: true,
                processID: app.processIdentifier
            ))
        }
        return result
    }

    private static func localizedNames(for bundle: Bundle, url: URL) -> [String] {
        var names: [String] = []
        func add(_ value: String?) {
            guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !v.isEmpty, !names.contains(v) else { return }
            names.append(v)
        }
        add(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
        add(bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
        add(bundle.localizedInfoDictionary?["CFBundleName"] as? String)
        add(bundle.infoDictionary?["CFBundleDisplayName"] as? String)
        add(bundle.infoDictionary?["CFBundleName"] as? String)
        add(url.deletingPathExtension().lastPathComponent)
        return names
    }
}
#endif
