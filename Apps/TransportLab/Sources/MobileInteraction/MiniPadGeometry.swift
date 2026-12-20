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
    static let minimumBottomExclusion: CGFloat = 28

    static func recommendedBottomExclusion(safeBottom: CGFloat) -> CGFloat {
        max(safeBottom, minimumBottomExclusion)
    }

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
    let bottomExclusion: CGFloat

    init(
        screenSize: CGSize,
        safeTop: CGFloat = 0,
        leftWidth: CGFloat = MiniPadOuterEdgeZones.defaultLeftWidth,
        bottomHeight: CGFloat = MiniPadOuterEdgeZones.defaultBottomHeight,
        bottomExclusion: CGFloat = 0
    ) {
        self.screenSize = screenSize
        self.safeTop = safeTop
        self.leftWidth = leftWidth
        self.bottomHeight = bottomHeight
        self.bottomExclusion = max(0, bottomExclusion)
    }

    private var effectiveBottomMaxY: CGFloat {
        max(safeTop, screenSize.height - bottomExclusion)
    }

    private var effectiveBottomHeight: CGFloat {
        min(bottomHeight, max(0, effectiveBottomMaxY - safeTop))
    }

    private var bottomMinY: CGFloat {
        effectiveBottomMaxY - effectiveBottomHeight
    }

    var leftRect: CGRect {
        CGRect(
            x: 0,
            y: safeTop,
            width: min(leftWidth, screenSize.width),
            height: max(0, bottomMinY - safeTop)
        )
    }

    var bottomRect: CGRect {
        let lw = leftRect.width
        return CGRect(
            x: lw,
            y: bottomMinY,
            width: max(0, screenSize.width - lw),
            height: effectiveBottomHeight
        )
    }

    var cornerRect: CGRect {
        CGRect(
            x: 0,
            y: bottomMinY,
            width: leftRect.width,
            height: effectiveBottomHeight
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

struct MiniPadMinimapMath {
    static func previewWidth(
        forHeight height: CGFloat,
        sourceAspect: CGFloat?,
        minWidth: CGFloat,
        maxWidth: CGFloat
    ) -> CGFloat {
        let target: CGFloat
        if let sourceAspect, sourceAspect.isFinite, sourceAspect > 0 {
            target = (height * sourceAspect).rounded()
        } else {
            target = (height * 1.12).rounded()
        }
        return min(maxWidth, max(minWidth, target))
    }

    static func visibleNormalizedRect(
        source: CGSize,
        viewport: CGSize,
        contentRect: CGRect,
        scale: CGFloat
    ) -> CGRect {
        guard source.width.isFinite, source.width > 0,
              source.height.isFinite, source.height > 0,
              viewport.width.isFinite, viewport.width > 0,
              viewport.height.isFinite, viewport.height > 0,
              scale.isFinite, scale > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let left = max(0, min(source.width, (0 - contentRect.minX) / scale))
        let top = max(0, min(source.height, (0 - contentRect.minY) / scale))
        let right = max(0, min(source.width, (viewport.width - contentRect.minX) / scale))
        let bottom = max(0, min(source.height, (viewport.height - contentRect.minY) / scale))

        var minX = max(0, min(1, left / source.width))
        var minY = max(0, min(1, top / source.height))
        let width = max(0.06, min(1, (right - left) / source.width))
        let height = max(0.06, min(1, (bottom - top) / source.height))

        if minX + width > 1 {
            minX = max(0, 1 - width)
        }
        if minY + height > 1 {
            minY = max(0, 1 - height)
        }
        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    static func panOffset(
        forNormalizedCenter point: CGPoint,
        source: CGSize,
        scale: CGFloat
    ) -> CGSize {
        guard source.width.isFinite, source.width > 0,
              source.height.isFinite, source.height > 0,
              scale.isFinite, scale > 0,
              point.x.isFinite, point.y.isFinite else {
            return .zero
        }
        let nx = max(0, min(1, point.x))
        let ny = max(0, min(1, point.y))
        return CGSize(
            width: (source.width / 2 - nx * source.width) * scale,
            height: (source.height / 2 - ny * source.height) * scale
        )
    }

    static func normalizedPoint(forCursor cursor: CGPoint, source: CGSize) -> CGPoint? {
        guard source.width.isFinite, source.width > 0,
              source.height.isFinite, source.height > 0,
              cursor.x.isFinite, cursor.y.isFinite else {
            return nil
        }
        return CGPoint(
            x: max(0, min(1, cursor.x / source.width)),
            y: max(0, min(1, cursor.y / source.height))
        )
    }
}
