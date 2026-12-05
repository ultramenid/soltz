// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// A web pane's header on the canvas (`WebPane`'s): its title (the pane's handle), Back, Forward and Reload or Stop,
/// the address, and the pane's buttons. The address is SwiftUI's own field, as it was, laid over the room the canvas
/// leaves for it.
struct WebHeaderCanvas: View {
    let session: TerminalSession
    let page: WebPage
    @Binding var typed: String
    var typing: FocusState<Bool>.Binding
    @Environment(Workspace.self) private var workspace
    /// Narrower than `Theme.paneNarrow`, as `PaneCard` tells its buttons.
    @ViewState private var narrow = false

    var body: some View {
        let label = session.name ?? (page.title.isEmpty ? "Web" : page.title)
        let floating = workspace.floating.contains(session.id)
        let nav = [HeaderShows.NavItem(id: "back", symbol: "chevron.left", title: "Back", enabled: page.canGoBack),
                   HeaderShows.NavItem(id: "forward", symbol: "chevron.right", title: "Forward", enabled: page.canGoForward),
                   page.isLoading ? HeaderShows.NavItem(id: "stop", symbol: "xmark", title: "Stop")
                       : HeaderShows.NavItem(id: "reload", symbol: "arrow.clockwise", title: "Reload", enabled: page.url != nil)]
        let shows = HeaderShows(lead: .icon(TerminalSession.webSymbol), title: label, chip: TerminalSession.webSymbol, floating: floating,
                                isSplit: !floating && workspace.layout.root?.isSplit == true, narrow: narrow,
                                maximized: workspace.layout.maximizedPaneId != nil, nav: nav, field: true)
        let view = page.view
        HeaderCanvas(shows: shows, hidden: false, session: session, workspace: workspace) { id in
            switch id {
            case "back": view.goBack()
            case "forward": view.goForward()
            case "stop": view.stopLoading()
            default: view.reload()
            }
        }
        .overlay {
            // Where the canvas leaves the field its room: the same widths, from the same numbers.
            HStack(spacing: HeaderCanvas.Coordinator.spacing) {
                // The title's frame and the page's buttons, as the SwiftUI header had them: the address takes what they leave.
                Color.clear.frame(maxWidth: HeaderCanvas.Coordinator.webTitle)
                Color.clear.frame(width: CGFloat(nav.count) * Theme.paneButton)
                TextField("Address", text: $typed, prompt: Text("Address or search"))
                    .textFieldStyle(.plain).font(Font(EditorPalette.font(workspace.font))).lineLimit(1) // the terminal's, as the editor's fields
                    .focused(typing)
                    .onSubmit { page.go(typed) }
                    .padding(.horizontal, 8)
                    .frame(height: Theme.paneButton)
                    .background(.fill.quaternary, in: .capsule)
                Color.clear.frame(width: PaneButtonsPart.width(floating || narrow ? 3 : 5))
            }
            .padding(.leading, HeaderCanvas.Coordinator.padding.leading)
            .padding(.trailing, HeaderCanvas.Coordinator.padding.trailing)
        }
        .frame(height: Theme.paneHeader)
        .onGeometryChange(for: Bool.self) { $0.size.width < Theme.paneNarrow } action: { narrow = $0 }
    }
}
