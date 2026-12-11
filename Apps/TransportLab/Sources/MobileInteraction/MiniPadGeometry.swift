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
    let toolbarHandleRect: CGRect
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
            let handleWidth: CGFloat = 108
            let handleHeight: CGFloat = 22
            let bottomPad = max(18, safeBottom)
            let rowsHeight = 4 * kh + 3 * vg
            let rowsTop = H - bottomPad - rowsHeight
            let panelTop = rowsTop - topPad
            let panel = CGRect(x: 0, y: panelTop, width: W, height: H - panelTop)
            self.panelRect = panel
            self.panelCornerRadius = 0
            self.stripRect = .zero
            let handleRect = CGRect(x: (W - handleWidth) / 2, y: panelTop - handleHeight, width: handleWidth, height: handleHeight)
            self.toolbarHandleRect = handleRect
            self.toolbarRect = CGRect(x: 8, y: handleRect.minY - 2 - 34, width: W - 16, height: 34)
            self.rowsRect = CGRect(x: 0, y: rowsTop, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 12, y: rowsTop, width: W - 24, height: rowsHeight)
            self.dockBandRect = .zero
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panel.minY))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        } else if H >= W {
            self.form = .innerPortrait
            self.margin = 0
            let kh = 53 * NS
            let vg = 16 * NS
            self.keyHeight = kh
            self.rowGap = vg
            let rowsHeight = 4 * kh + 3 * vg
            let refPanelHeight = min((383 * NS).rounded(), H * 0.52)
            let rowsTop = (H - 10 - refPanelHeight) + (56 * NS).rounded()
            let panelTop = rowsTop - 14
            self.panelRect = CGRect(x: 0, y: panelTop, width: W, height: H - panelTop)
            self.panelCornerRadius = 0
            self.stripRect = .zero
            self.rowsRect = CGRect(x: 0, y: rowsTop, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 20 * NS, y: rowsTop, width: W - 40 * NS, height: rowsHeight)
            let dockHeight: CGFloat = 46
            let spaceBelowRows = H - (rowsTop + rowsHeight)
            let centeredDockTop = rowsTop + rowsHeight + (spaceBelowRows - dockHeight) / 2
            let dockTop = max(rowsTop + rowsHeight + 12, min(centeredDockTop, H - 8 - dockHeight))
            self.dockBandRect = CGRect(x: 10, y: dockTop, width: W - 20, height: dockHeight)
            let handleWidth: CGFloat = 140
            let handleHeight: CGFloat = 24
            let handleRect = CGRect(x: (W - handleWidth) / 2, y: panelTop - handleHeight, width: handleWidth, height: handleHeight)
            self.toolbarHandleRect = handleRect
            self.toolbarRect = CGRect(x: 10, y: handleRect.minY - 2 - 44, width: W - 20, height: 44)
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panelTop))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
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
            self.panelCornerRadius = 0
            self.stripRect = .zero
            let handleWidth: CGFloat = 140
            let handleHeight: CGFloat = 24
            let handleRect = CGRect(x: (W - handleWidth) / 2, y: panel.minY - handleHeight, width: handleWidth, height: handleHeight)
            self.toolbarHandleRect = handleRect
            self.toolbarRect = CGRect(x: 22, y: handleRect.minY - 2 - 44, width: W - 44, height: 44)
            self.rowsRect = CGRect(x: 0, y: panel.minY + topPad, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 22, y: panel.minY + topPad, width: W - 44, height: rowsHeight)
            self.dockBandRect = .zero
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panel.minY))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        }
    }
}
