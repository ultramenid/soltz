// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

/// What a Files pane's header on the canvas (SoltzFilesUI's `FileHeaderRow`) has of the app: its title, the pane's
/// handle (`FilesPane.title`), the pane's own buttons (`PaneButtonsPart`), the app's type and its circle button.
@MainActor
enum FilesHeaderBridge {
    /// Each pane's buttons, kept for as long as its session is: their glides go on from one update to the next.
    private static let buttons = NSMapTable<TerminalSession, PaneButtons>.weakToStrongObjects()

    static func parts(_ session: TerminalSession, _ workspace: Workspace) -> FilesHeaderParts {
        let label = workspace.fileLabel(session)
        let floating = workspace.floating.contains(session.id)
        let isSplit = !floating && workspace.layout.root?.isSplit == true, maximized = workspace.layout.maximizedPaneId != nil
        let part = buttons.object(forKey: session) ?? {
            let made = PaneButtons(session: session, workspace: workspace)
            buttons.setObject(made, forKey: session)
            return made
        }()
        part.update(floating: floating, isSplit: isSplit, maximized: maximized)
        let id = session.id
        return FilesHeaderParts(
            title: label, symbol: TerminalSession.filesSymbol, help: "\(label) · SFTP",
            drag: { point, view in CanvasStrip.paneDrag(id, title: label, symbol: TerminalSession.filesSymbol, at: point, in: view) },
            trailing: part, trailingKey: "\(floating) \(isSplit) \(maximized)",
            titleFont: CanvasFonts.chromeStrong, rowFont: CanvasFonts.chromeRegular, detailFont: .systemFont(ofSize: 9),
            paintCircle: { rect, symbol, hovered, pressed, scene, paint in
                // The old small glass circle, measured in files.png: 63 on the card's 47 in dark, 223 on 242 in light (both
                // ≈ 0.077 of white or black), no edge; its dots whole label colour (235, 34). Not a pill: the pill is lighter in light.
                let tone: Float = paint.isDark ? 1 : 0
                scene.shape(rect, radius: rect.height / 2,
                            fill: CanvasColor(r: tone, g: tone, b: tone, a: 0.077 + (hovered ? CanvasControls.pillHoverExtra : 0)))
                CanvasControls.icon(symbol, size: CanvasFonts.chromeRegular.pointSize, weight: .regular, color: .labelColor,
                                    ink: CanvasControls.pillInk(paint), in: rect, press: pressed ? 1 : 0, &scene, paint)
            },
            ink: { style, paint in
                CanvasInk.swiftUI(style == .primary ? .primary : style == .secondary ? .secondary : .primarySymbol, paint)
            })
    }

    /// The pane's buttons as a part of the package's row.
    @MainActor final class PaneButtons: FilesHeaderPart {
        let part: PaneButtonsPart
        private var shown = (floating: false, isSplit: false, maximized: false)

        init(session: TerminalSession, workspace: Workspace) {
            part = PaneButtonsPart(strip: CanvasStrip())
            (part.session, part.workspace) = (session, workspace)
        }

        func update(floating: Bool, isSplit: Bool, maximized: Bool) {
            part.changed(maximized: shown.maximized, to: maximized)
            shown = (floating, isSplit, maximized)
        }

        private func buttons(_ rowWidth: CGFloat) -> [PaneButtonsPart.Button] {
            part.buttons(floating: shown.floating, isSplit: shown.isSplit, narrow: rowWidth < Theme.paneNarrow, maximized: shown.maximized)
        }

        private func laid(_ rect: CGRect, _ rowWidth: CGFloat) -> [(button: PaneButtonsPart.Button, rect: CGRect)] {
            PaneButtonsPart.layout(buttons(rowWidth), trailing: rect.maxX, midY: rect.midY)
        }

        func width(rowWidth: CGFloat) -> CGFloat { PaneButtonsPart.width(buttons(rowWidth).count) }

        func regions(in rect: CGRect, rowWidth: CGFloat, canvas: CanvasView) -> [RowRegion] {
            part.strip.canvas = canvas
            return part.regions(laid(rect, rowWidth), in: canvas)
        }

        func paint(in rect: CGRect, rowWidth: CGFloat, state: RowState, scene: inout SoltzCanvas.Scene, paint: PaintContext, canvas: CanvasView?) {
            part.strip.canvas = canvas
            let laid = laid(rect, rowWidth)
            part.strip.paint { part.paint(laid, state, &scene, paint) }
        }
    }
}
