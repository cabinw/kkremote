import Foundation
import CoreGraphics

enum MiniPadDisplayForm: Equatable {
    case innerPortrait
    case innerLandscape
    case outerPortrait
    case outerLandscape
}

/// Pure layout geometry for the Liquid Glass Mini Pad across Duo inner/outer displays and compact iPads.
struct MiniPadLayoutMetrics: Equatable {
    let form: MiniPadDisplayForm
    let screenSize: CGSize
    let margin: CGFloat
    let nativeScale: CGFloat
    let panelRect: CGRect
    let panelCornerRadius: CGFloat
    let stripRect: CGRect
    let rowsRect: CGRect
    let trackpadRect: CGRect
    let dockBandRect: CGRect
    let toolbarRect: CGRect
    let windowRectExpanded: CGRect
    let windowRectCollapsed: CGRect
    let keyHeight: CGFloat
    let rowGap: CGFloat

    func windowRect(collapsed: Bool) -> CGRect {
        collapsed ? windowRectCollapsed : windowRectExpanded
    }

    init(screenSize: CGSize, safeTop: CGFloat, safeBottom: CGFloat, isOuterDisplay: Bool) {
        let W = max(1, screenSize.width)
        let H = max(1, screenSize.height)
        self.screenSize = CGSize(width: W, height: H)
        let NS = W / 720
        self.nativeScale = NS

        if isOuterDisplay {
            self.form = H >= W ? .outerPortrait : .outerLandscape
            self.margin = 0
            let kh: CGFloat = 38
            let vg: CGFloat = 11
            self.keyHeight = kh
            self.rowGap = vg
            let topPad: CGFloat = 12
            let toolbarHeight: CGFloat = 34
            let bottomPad = max(18, safeBottom)
            let rowsHeight = 4 * kh + 3 * vg
            let rowsTop = H - bottomPad - rowsHeight
            let panelTop = rowsTop - topPad
            let panel = CGRect(x: 0, y: panelTop, width: W, height: H - panelTop)
            self.panelRect = panel
            self.panelCornerRadius = 26
            self.stripRect = .zero
            let toolbar = CGRect(x: 8, y: panelTop - 8 - toolbarHeight, width: W - 16, height: toolbarHeight)
            self.toolbarRect = toolbar
            self.rowsRect = CGRect(x: 0, y: rowsTop, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 12, y: rowsTop, width: W - 24, height: rowsHeight)
            self.dockBandRect = .zero
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, toolbar.minY - 4))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        } else if H >= W {
            self.form = .innerPortrait
            let M: CGFloat = 10
            self.margin = M
            let kh = 53 * NS
            let vg = 16 * NS
            self.keyHeight = kh
            self.rowGap = vg
            let rowsHeight = 4 * kh + 3 * vg
            let refPanelHeight = min((383 * NS).rounded(), H * 0.52)
            let rowsTop = (H - M - refPanelHeight) + (56 * NS).rounded()
            let panelTop = rowsTop - 14
            self.panelRect = CGRect(x: M, y: panelTop, width: W - 2 * M, height: (H - M) - panelTop)
            self.panelCornerRadius = 34
            self.stripRect = .zero
            self.rowsRect = CGRect(x: 0, y: rowsTop, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 20 * NS, y: rowsTop, width: W - 40 * NS, height: rowsHeight)
            let dockTop = rowsTop + rowsHeight + 6
            self.dockBandRect = CGRect(x: M, y: dockTop, width: W - 2 * M, height: max(40, (H - M) - dockTop))
            let toolbar = CGRect(x: M, y: panelTop - 10 - 44, width: W - 2 * M, height: 44)
            self.toolbarRect = toolbar
            let winY = safeTop + 4
            self.windowRectExpanded = CGRect(x: M, y: winY, width: W - 2 * M, height: max(120, toolbar.minY - M - winY))
            self.windowRectCollapsed = CGRect(x: M, y: winY, width: W - 2 * M, height: max(120, H - M - 64 - winY))
        } else {
            self.form = .innerLandscape
            self.margin = 0
            let kh: CGFloat = 44
            let vg: CGFloat = 13
            self.keyHeight = kh
            self.rowGap = vg
            let topPad: CGFloat = 14
            let bottomPad = max(22, safeBottom)
            let rowsHeight = 4 * kh + 3 * vg
            let panelHeight = topPad + rowsHeight + bottomPad
            let panel = CGRect(x: 0, y: H - panelHeight, width: W, height: panelHeight)
            self.panelRect = panel
            self.panelCornerRadius = 26
            self.stripRect = .zero
            self.toolbarRect = CGRect(x: 22, y: panel.minY - 54, width: W - 44, height: 44)
            self.rowsRect = CGRect(x: 0, y: panel.minY + topPad, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 22, y: panel.minY + topPad, width: W - 44, height: rowsHeight)
            self.dockBandRect = .zero
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panel.minY))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        }
    }
}
