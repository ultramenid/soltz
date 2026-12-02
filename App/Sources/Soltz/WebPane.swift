// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension Workspace {
    /// A web page in a pane on this Mac, blank until an address is typed, or at `url`.
    @discardableResult
    func newWebPane(_ placement: Placement = .tab, url: URL? = nil) -> TerminalSession {
        let session = TerminalSession(title: "Web", font: font)
        session.show(WebPage(url: url))
        add(session, placement)
        return session
    }
}

/// A page in a pane: Safari's engine (`WKWebView`), so it scrolls, zooms, selects and reads as Safari does. No shell is
/// behind it; its session only gives it a place among the panes, the tabs and the sidebar.
@MainActor @Observable
final class WebPage: NSObject {
    @ObservationIgnored let view: WKWebView
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    /// The page named itself: the session takes the name as its title.
    @ObservationIgnored var onTitle: ((String) -> Void)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(url: URL?) {
        view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        view.isInspectable = true // Inspect Element in its menu: what a page from a dev server is opened for
        view.navigationDelegate = self
        view.uiDelegate = self
        // WebKit tells these on the main thread.
        observations = [
            view.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            view.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            view.observe(\.canGoBack) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            view.observe(\.canGoForward) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
            view.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.refresh() } },
        ]
        if let url { view.load(URLRequest(url: url)) }
    }

    private func refresh() {
        let name = view.title ?? ""
        if name != title {
            title = name
            if !name.isEmpty { onTitle?(name) }
        }
        if view.url != url { url = view.url }
        if view.canGoBack != canGoBack { canGoBack = view.canGoBack }
        if view.canGoForward != canGoForward { canGoForward = view.canGoForward }
        if view.isLoading != isLoading { isLoading = view.isLoading }
    }

    func go(_ typed: String) {
        guard let url = Self.url(from: typed) else { return }
        view.load(URLRequest(url: url))
        focus()
    }

    func focus() { view.window?.makeFirstResponder(view) }

    /// Its pane closed: the page falls silent at once and is unloaded once the pane has faded, its scripts with it,
    /// whoever still holds the view. Without it a video closed with its pane played on, unseen.
    func close() {
        observations = []
        onTitle = nil
        view.stopLoading()
        view.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        Task { [view] in
            try? await Task.sleep(for: .milliseconds(400))
            view.loadHTMLString("", baseURL: nil)
        }
    }

    /// What the address field's text means: an address as typed, one without its scheme (http for this Mac and the
    /// local network, https for the rest), else words to search for.
    nonisolated static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil {
            return url
        }
        let host = text.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let name = host.hasPrefix("[") ? String(host) : String(host.split(separator: ":").first ?? "")
        let local = name == "localhost" || name.hasSuffix(".local") || name.hasPrefix("[")
            || name.split(separator: ".").count == 4 && name.split(separator: ".").allSatisfy { UInt8($0) != nil }
        if !text.contains(" "), local || name.contains("."), let url = URL(string: (local ? "http://" : "https://") + text), url.host() != nil {
            return url
        }
        var search = URLComponents(string: "https://www.google.com/search")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }
}

extension WebPage: WKNavigationDelegate, WKUIDelegate {
    /// A link meant for another window opens here.
    func webView(_ webView: WKWebView, createWebViewWith _: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures _: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    /// The web's own schemes load here. Of the rest only mailto: is handed on, to the mail app, and only for a link the
    /// user clicked in the page itself: a script or a frame launches no app (as a terminal's links, `TerminalSurface`).
    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        if ["http", "https", "about", "blob", "data"].contains(scheme) { return .allow }
        if scheme == "mailto", action.navigationType == .linkActivated, action.sourceFrame.isMainFrame {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }

    /// What the engine cannot show is a download: it goes to the default browser.
    // shortcut: a download that needs this page's login fails there. Save it with WKDownload if that bites.
    func webView(_: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard !response.canShowMIMEType, response.isForMainFrame, let url = response.response.url else { return .allow }
        NSWorkspace.shared.open(url)
        return .cancel
    }

    /// A page's "choose a file": the system's panel.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame _: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        guard let window = webView.window else { return panel.runModal() == .OK ? panel.urls : nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }
}

/// A web pane: a header with the page's name (the pane's handle), back, forward, reload and its address, over the
/// page. The same glass card as a terminal's pane; the page shows once it has one, so a blank pane is glass.
struct WebPane: View {
    let session: TerminalSession
    let page: WebPage
    /// The pane's own buttons (split, maximize, close).
    let buttons: AnyView
    @ViewState private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        let label = session.name ?? (page.title.isEmpty ? "Web" : page.title)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Label(label, systemImage: TerminalSession.webSymbol).font(Theme.chromeStrong).lineLimit(1)
                    .frame(maxWidth: 160, alignment: .leading)
                    .contentShape(.rect)
                    .draggable(Dragged(kind: .pane, id: session.id)) { DragChip(title: label, systemImage: TerminalSession.webSymbol) }
                HStack(spacing: 0) {
                    Button("Back", systemImage: "chevron.left") { page.view.goBack() }.disabled(!page.canGoBack)
                    Button("Forward", systemImage: "chevron.right") { page.view.goForward() }.disabled(!page.canGoForward)
                    if page.isLoading {
                        Button("Stop", systemImage: "xmark") { page.view.stopLoading() }
                    } else {
                        Button("Reload", systemImage: "arrow.clockwise") { page.view.reload() }.disabled(page.url == nil)
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(PaneButton())
                TextField("Address", text: $typed, prompt: Text("Address or search"))
                    .textFieldStyle(.plain).font(Theme.chromeRegular).lineLimit(1)
                    .focused($typing)
                    .onSubmit { page.go(typed) }
                    .padding(.horizontal, 8)
                    .frame(height: Theme.paneButton)
                    .background(.fill.quaternary, in: .capsule)
                buttons
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(height: Theme.paneHeader)
            WebViewHost(view: page.view)
                .opacity(page.url == nil ? 0 : 1)
                .clipShape(.rect(cornerRadius: Theme.paneRadius - 8, style: .continuous))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
        // The field shows where the page is, unless it is being typed in.
        .onChange(of: page.url, initial: true) { if !typing { typed = page.url?.absoluteString ?? "" } }
        .onChange(of: typing) { if !typing { typed = page.url?.absoluteString ?? "" } }
        .onAppear { if page.url == nil { typing = true } }
    }
}

/// The page's own view, as it is: SwiftUI only places it.
private struct WebViewHost: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context _: Context) -> WKWebView { view }
    func updateNSView(_: WKWebView, context _: Context) {}
}
