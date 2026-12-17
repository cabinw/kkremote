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
            let kh: CGFloat = 36
            let vg: CGFloat = 9
            self.keyHeight = kh
            self.rowGap = vg
            let topPad: CGFloat = 10
            let barGap: CGFloat = 8
            let barHeight: CGFloat = 36
            let bottomPad = max(14, safeBottom)
            let rowsHeight = 4 * kh + 3 * vg
            let panelHeight = topPad + rowsHeight + barGap + barHeight + bottomPad
            let panel = CGRect(x: 0, y: H - panelHeight, width: W, height: panelHeight)
            self.panelRect = panel
            self.panelCornerRadius = 0
            self.stripRect = .zero
            self.toolbarRect = .zero
            self.rowsRect = CGRect(x: 0, y: panel.minY + topPad, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 12, y: panel.minY + topPad, width: W - 24, height: rowsHeight)
            self.dockBandRect = CGRect(x: 8, y: panel.minY + topPad + rowsHeight + barGap, width: W - 16, height: barHeight)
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
            let dockHeight: CGFloat = 44
            let spaceBelowRows = H - (rowsTop + rowsHeight)
            let centeredDockTop = rowsTop + rowsHeight + (spaceBelowRows - dockHeight) / 2
            let dockTop = max(rowsTop + rowsHeight + 12, min(centeredDockTop, H - 8 - dockHeight))
            self.dockBandRect = CGRect(x: 10, y: dockTop, width: W - 20, height: dockHeight)
            self.toolbarRect = .zero
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panelTop))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        } else {
            self.form = .innerLandscape
            self.margin = 0
            let kh: CGFloat = 40
            let vg: CGFloat = 10
            self.keyHeight = kh
            self.rowGap = vg
            let topPad: CGFloat = 12
            let barGap: CGFloat = 10
            let barHeight: CGFloat = 44
            let bottomPad = max(16, safeBottom)
            let rowsHeight = 4 * kh + 3 * vg
            let panelHeight = topPad + rowsHeight + barGap + barHeight + bottomPad
            let panel = CGRect(x: 0, y: H - panelHeight, width: W, height: panelHeight)
            self.panelRect = panel
            self.panelCornerRadius = 0
            self.stripRect = .zero
            self.toolbarRect = .zero
            self.rowsRect = CGRect(x: 0, y: panel.minY + topPad, width: W, height: rowsHeight)
            self.trackpadRect = CGRect(x: 22, y: panel.minY + topPad, width: W - 44, height: rowsHeight)
            self.dockBandRect = CGRect(x: 16, y: panel.minY + topPad + rowsHeight + barGap, width: W - 32, height: barHeight)
            self.windowRectExpanded = CGRect(x: 0, y: 0, width: W, height: max(120, panel.minY))
            self.windowRectCollapsed = CGRect(x: 0, y: 0, width: W, height: H)
        }
    }
}

struct MiniPadOuterEdgeZones: Equatable {
    static let defaultLeftWidth: CGFloat = 26
    static let defaultBottomHeight: CGFloat = 42

    enum Zone: Equatable {
        case leftVertical
        case bottomHorizontal
        case corner
        case passThrough
    }

    let screenSize: CGSize
    let safeTop: CGFloat
    let leftWidth: CGFloat
    let bottomHeight: CGFloat

    init(
        screenSize: CGSize,
        safeTop: CGFloat = 0,
        leftWidth: CGFloat = MiniPadOuterEdgeZones.defaultLeftWidth,
        bottomHeight: CGFloat = MiniPadOuterEdgeZones.defaultBottomHeight
    ) {
        self.screenSize = screenSize
        self.safeTop = safeTop
        self.leftWidth = leftWidth
        self.bottomHeight = bottomHeight
    }

    var leftRect: CGRect {
        CGRect(
            x: 0,
            y: safeTop,
            width: min(leftWidth, screenSize.width),
            height: max(0, screenSize.height - safeTop - bottomHeight)
        )
    }

    var bottomRect: CGRect {
        let lw = leftRect.width
        return CGRect(
            x: lw,
            y: max(safeTop, screenSize.height - bottomHeight),
            width: max(0, screenSize.width - lw),
            height: min(bottomHeight, max(0, screenSize.height - safeTop))
        )
    }

    var cornerRect: CGRect {
        CGRect(
            x: 0,
            y: max(safeTop, screenSize.height - bottomHeight),
            width: leftRect.width,
            height: bottomRect.height
        )
    }

    func zone(at point: CGPoint) -> Zone {
        if leftRect.contains(point) { return .leftVertical }
        if bottomRect.contains(point) { return .bottomHorizontal }
        if cornerRect.contains(point) { return .corner }
        return .passThrough
    }

    static func resolvedCornerAxis(delta: CGPoint, threshold: CGFloat = 4) -> Zone? {
        guard hypot(delta.x, delta.y) >= threshold else { return nil }
        return abs(delta.y) >= abs(delta.x) ? .leftVertical : .bottomHorizontal
    }
}
