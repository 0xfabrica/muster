import AppKit
import SwiftUI
import WebKit

/// HTML in a reply, drawn as a page: Preview or Code, Copy, and Expand into a larger window.
/// The page runs no scripts and reaches nothing on the network, so a reply cannot phone home.
struct HTMLBlock: View {
    let code: String
    @State private var showsCode = false
    @State private var expanded = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("HTML")
                    .font(Theme.codeHeader)
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                HStack(spacing: 2) {
                    tab("Preview", selected: !showsCode) { showsCode = false }
                    tab("Code", selected: showsCode) { showsCode = true }
                }
                .padding(2)
                .background(Theme.hover, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Button(action: copy) {
                    ZStack(alignment: .trailing) {
                        Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0)
                        Label("Copy", systemImage: "doc.on.doc").opacity(copied ? 0 : 1)
                    }
                }
                .buttonStyle(PressableStyle())
                Button { expanded = true } label: {
                    Label("Expand", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(PressableStyle())
            }
            .font(Theme.codeHeader)
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.codeBorder).frame(height: 1) }

            // Both stay laid out at the same height, so switching never moves the chat.
            ZStack(alignment: .topLeading) {
                SafeHTMLView(html: code)
                    .opacity(showsCode ? 0 : 1)
                    .allowsHitTesting(!showsCode)
                ScrollView([.horizontal, .vertical]) {
                    Text(code)
                        .font(Theme.codeFont)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(12)
                }
                .opacity(showsCode ? 1 : 0)
                .allowsHitTesting(showsCode)
            }
            .frame(height: 280)
        }
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.codeBorder, lineWidth: 1)
        }
        .animation(Theme.quick, value: copied)
        .settles($copied, to: false, after: 1.4)
        .sheet(isPresented: $expanded) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("HTML Preview").font(Theme.title).foregroundStyle(Theme.text)
                    Spacer()
                    Button(action: copy) {
                        ZStack(alignment: .trailing) {
                            Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0)
                            Label("Copy HTML", systemImage: "doc.on.doc").opacity(copied ? 0 : 1)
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
                SafeHTMLView(html: code)
            }
            .frame(width: 960, height: 680)
            .sheetSurface()
        }
    }

    private func tab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(selected ? Theme.text : Theme.secondary)
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(selected ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(PressableStyle())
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
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(into: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != html { load(into: view) }
    }

    private func load(into view: WKWebView) {
        let html = html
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
            (view.navigationDelegate as? Coordinator)?.loaded = html
            view.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?

        /// The page itself loads; a click on a link goes nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.navigationType == .other ? .allow : .cancel
        }
    }
}
