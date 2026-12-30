import AppKit
import SwiftUI
import WebKit

/// HTML or SVG in a reply, drawn as a safe sandboxed preview: Preview or Code, Copy, and Expand.
/// The page runs no scripts and reaches nothing on the network, so a reply cannot phone home.
struct HTMLBlock: View, Equatable {
    let code: String
    var title = "HTML"
    var wrapAsSVG = false
    @State private var showsCode = false
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var compact = false
    @State private var copied = false
    @State private var pageHeight: CGFloat?

    nonisolated static func == (lhs: HTMLBlock, rhs: HTMLBlock) -> Bool {
        lhs.code == rhs.code && lhs.title == rhs.title && lhs.wrapAsSVG == rhs.wrapAsSVG
    }

    /// The page's own height, so a banner is not followed by a blank. Phone width makes the page
    /// longer, and code scrolls, so those keep a fixed one.
    private var previewHeight: CGFloat {
        if wrapAsSVG { return 240 }
        if showsCode { return Theme.Render.pageLoading }
        if compact { return Theme.Render.pageHeight.upperBound }
        let height = pageHeight ?? RenderCache.pageHeight(code) ?? Theme.Render.pageLoading
        return min(max(height, Theme.Render.pageHeight.lowerBound), Theme.Render.pageHeight.upperBound)
    }

    private var renderedHTML: String {
        guard wrapAsSVG else { return code }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body { margin: 0; padding: 16px; width: 100%; height: 100%; box-sizing: border-box;
            display: flex; align-items: center; justify-content: center; background: transparent; }
          svg { max-width: 100%; max-height: 100%; height: auto; }
        </style>
        </head>
        <body>\(code)</body>
        </html>
        """
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RenderBar(title: title, icon: wrapAsSVG ? "scribble.variable" : "safari") {
                Picker("View", selection: $showsCode) {
                    Text("Preview").tag(false)
                    Text("Code").tag(true)
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                RenderAction(title: "Phone width", icon: "iphone", active: compact) { compact.toggle() }
                    .disabled(showsCode || wrapAsSVG)
                RenderAction(title: "Expand preview", icon: "arrow.up.left.and.arrow.down.right") { expanded = true }
                RenderAction(title: "Copy source", icon: "doc.on.doc", confirmed: copied, action: copy)
            }
            // Mount the WebView only while Preview is shown so Code mode holds zero WebContent cost.
            Group {
                if showsCode {
                    ScrollView([.horizontal, .vertical]) {
                        Text(code)
                            .font(Theme.codeFont)
                            .lineSpacing(3.5)
                            .textSelection(.enabled)
                            .fixedSize()
                            .padding(12)
                    }
                } else {
                    SafeHTMLView(html: renderedHTML, measured: wrapAsSVG ? nil : { height in
                        RenderCache.setPageHeight(height, for: code)
                        pageHeight = height
                    })
                        .frame(maxWidth: compact ? Theme.Render.phone : .infinity)
                        .background(Theme.Render.surface)
                        .frame(maxWidth: .infinity)
                        .background(Theme.raised)
                }
            }
            .frame(height: previewHeight)
        }
        .renderPanel()
        .animation(reduceMotion ? nil : Theme.Render.transition, value: compact)
        .animation(reduceMotion ? nil : Theme.settle, value: showsCode)
        .settles($copied, to: false, after: 1.4)
        .sheet(isPresented: $expanded) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("\(title) Preview").font(Theme.title).foregroundStyle(Theme.text)
                    Spacer()
                    Button(action: copy) {
                        ZStack(alignment: .trailing) {
                            Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0)
                            Label("Copy \(title)", systemImage: "doc.on.doc").opacity(copied ? 0 : 1)
                        }
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    Button("Done") { expanded = false }
                        .buttonStyle(PrimaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                SafeHTMLView(html: renderedHTML)
                    .frame(maxWidth: compact ? Theme.Render.phone : .infinity)
                    .background(Theme.Render.surface)
                    .frame(maxWidth: .infinity)
                    .background(Theme.raised)
            }
            .frame(width: 960, height: 680)
            .sheetSurface()
        }
    }

    private func copy() {
        Pasteboard.copy(code)
        copied = true
    }
}

/// A web view that only draws: JavaScript off, every network address blocked before the page
/// loads, and links opened nowhere.
struct SafeHTMLView: NSViewRepresentable {
    let html: String
    /// Told how tall the page's content is, once it has loaded.
    var measured: ((CGFloat) -> Void)?

    /// One compiled rule list for every preview: block anything that would leave the Mac.
    @MainActor private static var rules: WKContentRuleList?
    /// One rule per scheme: content rules take no alternatives.
    private static let blockNetwork = "[" + ["^https?://", "^wss?://", "^ftp://"].map {
        #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"#
    }.joined(separator: ",") + "]"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.measured = measured
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(into: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.measured = measured
        guard context.coordinator.loaded != html, context.coordinator.scheduledHTML != html else { return }
        context.coordinator.scheduledHTML = html
        // Coalesce rapid updates while a reply is streaming HTML/SVG instead of reloading 20x/sec.
        let immediate = context.coordinator.loaded == nil
        context.coordinator.pendingLoad?.cancel()
        context.coordinator.pendingLoad = Task { @MainActor [weak view, weak coordinator = context.coordinator] in
            if !immediate { try? await Task.sleep(for: .milliseconds(160)) }
            guard !Task.isCancelled, let view, let coordinator else { return }
            load(into: view, coordinator: coordinator)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.pendingLoad?.cancel()
        coordinator.pendingLoad = nil
        view.stopLoading()
        view.navigationDelegate = nil
    }

    private func load(into view: WKWebView, coordinator: Coordinator? = nil) {
        let html = html
        let coord = coordinator ?? (view.navigationDelegate as? Coordinator)
        Task { @MainActor in
            if Self.rules == nil {
                Self.rules = try? await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: "MusterNoNetwork", encodedContentRuleList: Self.blockNetwork
                )
            }
            // Without the rules nothing is shown: better a blank preview than one that reaches out.
            guard let rules = Self.rules else { return }
            let controller = view.configuration.userContentController
            controller.removeAllContentRuleLists()
            controller.add(rules)
            coord?.loaded = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?
        var scheduledHTML: String?
        var pendingLoad: Task<Void, Never>?
        var measured: ((CGFloat) -> Void)?

        /// Muster's own script, run apart from the page, whose scripts stay off.
        private static let contentHeight = """
        (() => {
          const range = document.createRange();
          range.selectNodeContents(document.body);
          const style = getComputedStyle(document.body);
          return range.getBoundingClientRect().bottom + window.scrollY
            + parseFloat(style.paddingBottom) + parseFloat(style.marginBottom);
        })()
        """

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let measured else { return }
            webView.evaluateJavaScript(Self.contentHeight, in: nil, in: .defaultClient) { result in
                guard case let .success(value) = result, let height = value as? Double, height > 0 else { return }
                measured(CGFloat(height).rounded(.up))
            }
        }

        /// The page itself loads; a click on a link goes nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.navigationType == .other ? .allow : .cancel
        }
    }
}
