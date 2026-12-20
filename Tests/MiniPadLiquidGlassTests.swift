import Foundation
import CoreGraphics

@main
struct MiniPadLiquidGlassTests {
    static func check(_ condition: Bool, _ message: String, line: UInt = #line) {
        precondition(condition, "Line \(line): \(message)")
    }

    static func checkClose(_ actual: CGFloat, _ expected: CGFloat, accuracy: CGFloat = 0.05, _ label: String, line: UInt = #line) {
        precondition(abs(actual - expected) <= accuracy, "Line \(line): \(label) expected \(expected) (±\(accuracy)), got \(actual)")
    }

    static func checkRect(_ actual: CGRect, _ expected: CGRect, accuracy: CGFloat = 0.05, _ label: String, line: UInt = #line) {
        checkClose(actual.origin.x, expected.origin.x, accuracy: accuracy, "\(label).minX", line: line)
        checkClose(actual.origin.y, expected.origin.y, accuracy: accuracy, "\(label).minY", line: line)
        checkClose(actual.size.width, expected.size.width, accuracy: accuracy, "\(label).width", line: line)
        checkClose(actual.size.height, expected.size.height, accuracy: accuracy, "\(label).height", line: line)
    }

    static func testGeometryInnerPortrait669x951() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 669, height: 951), safeTop: 30, safeBottom: 0, isOuterDisplay: false)
        check(m.form == .innerPortrait, "Expected innerPortrait")
        checkClose(m.margin, 0, "margin")
        checkClose(m.nativeScale, 669.0 / 720.0, accuracy: 0.0001, "nativeScale")
        checkClose(m.panelCornerRadius, 0, "panelCornerRadius")
        checkRect(m.panelRect, CGRect(x: 0, y: 623, width: 669, height: 328), "panelRect")
        checkClose(m.panelRect.minY, 623, "panelRect.minY")
        checkClose(m.rowsRect.minX, 0, "rowsRect.minX")
        checkClose(m.rowsRect.minY, 637, "rowsRect.minY")
        checkClose(m.rowsRect.width, 669, "rowsRect.width")
        checkClose(m.rowsRect.maxY, 878.58, accuracy: 0.1, "rowsRect.maxY")
        let ns = 669.0 / 720.0
        check(m.stripRect == .zero, "stripRect must be .zero in innerPortrait")
        check(m.toolbarRect == .zero, "toolbarRect must be .zero in innerPortrait")
        checkRect(m.trackpadRect, CGRect(x: 20 * ns, y: 637, width: 669 - 40 * ns, height: m.rowsRect.height), "trackpadRect")
        checkClose(m.dockBandRect.minX, 10, "dockBandRect.minX")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 12, "dockBandRect below rows by >= 12")
        checkClose(m.dockBandRect.width, 649, "dockBandRect.width")
        checkClose(m.dockBandRect.height, 44, "dockBandRect.height")
        check(m.dockBandRect.maxY <= 951 - 8, "dockBandRect.maxY within bottom margin")
        check(abs((m.dockBandRect.minY - m.rowsRect.maxY) - (951 - m.dockBandRect.maxY)) < 1.0, "dockBandRect vertically centered")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 669, height: 623), "windowRectExpanded")
        checkClose(m.windowRectExpanded.height, 623, "windowRectExpanded.height")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 669, height: 951), "windowRectCollapsed")
        check(m.windowRect(collapsed: false) == m.windowRectExpanded, "windowRect(collapsed: false)")
        check(m.windowRect(collapsed: true) == m.windowRectCollapsed, "windowRect(collapsed: true)")
    }

    static func testGeometryInnerPortrait744x1133() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 744, height: 1133), safeTop: 24, safeBottom: 0, isOuterDisplay: false)
        check(m.form == .innerPortrait, "Expected innerPortrait for iPad mini")
        checkClose(m.margin, 0, "iPad mini margin")
        checkClose(m.panelCornerRadius, 0, "iPad mini panelCornerRadius")
        checkRect(m.panelRect, CGRect(x: 0, y: 771, width: 744, height: 362), "iPad mini panelRect")
        check(m.stripRect == .zero, "iPad mini stripRect must be .zero")
        check(m.toolbarRect == .zero, "iPad mini toolbarRect must be .zero")
        checkClose(m.rowsRect.minY, 785, "iPad mini rowsRect.minY")
        checkClose(m.rowsRect.width, 744, "iPad mini rowsRect.width")
        checkClose(m.dockBandRect.minX, 10, "iPad mini dockBandRect.minX")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 12, "iPad mini dockBandRect below rows by >= 12")
        checkClose(m.dockBandRect.width, 724, "iPad mini dockBandRect.width")
        checkClose(m.dockBandRect.height, 44, "iPad mini dockBandRect.height")
        check(m.dockBandRect.maxY <= 1133 - 8, "iPad mini dockBandRect.maxY within bottom margin")
        check(abs((m.dockBandRect.minY - m.rowsRect.maxY) - (1133 - m.dockBandRect.maxY)) < 1.0, "iPad mini dockBandRect vertically centered")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 744, height: 771), "iPad mini windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "iPad mini windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 744, height: 1133), "iPad mini windowRectCollapsed")
    }

    static func testGeometryInnerLandscape951x669() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 951, height: 669), safeTop: 0, safeBottom: 20, isOuterDisplay: false)
        check(m.form == .innerLandscape, "Expected innerLandscape")
        checkClose(m.keyHeight, 40, "keyHeight")
        checkClose(m.rowGap, 10, "rowGap")
        checkClose(m.panelCornerRadius, 0, "panelCornerRadius")
        check(m.stripRect == .zero, "landscape stripRect must be .zero")
        check(m.toolbarRect == .zero, "landscape toolbarRect must be .zero")
        checkRect(m.panelRect, CGRect(x: 0, y: 393, width: 951, height: 276), "landscape panelRect")
        checkRect(m.rowsRect, CGRect(x: 0, y: 405, width: 951, height: 190), "landscape rowsRect")
        checkRect(m.trackpadRect, CGRect(x: 22, y: 405, width: 907, height: 190), "landscape trackpadRect")
        checkRect(m.dockBandRect, CGRect(x: 16, y: 605, width: 919, height: 44), "landscape dockBandRect")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 10, "landscape dockBandRect below rows")
        check(m.dockBandRect.maxY <= m.panelRect.maxY - 16, "landscape dockBandRect inside panelRect")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 951, height: 393), "landscape windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "landscape windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 951, height: 669), "landscape windowRectCollapsed")
    }

    static func testGeometryOuterDisplay420x612() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 420, height: 612), safeTop: 0, safeBottom: 18, isOuterDisplay: true)
        check(m.form == .outerPortrait, "Expected outerPortrait")
        checkClose(m.keyHeight, 36, "outer keyHeight")
        checkClose(m.rowGap, 9, "outer rowGap")
        checkClose(m.panelCornerRadius, 0, "outer panelCornerRadius")
        checkRect(m.panelRect, CGRect(x: 0, y: 369, width: 420, height: 243), "outer panelRect")
        check(m.stripRect == .zero, "outer stripRect must be .zero")
        check(m.toolbarRect == .zero, "outer toolbarRect must be .zero")
        checkRect(m.rowsRect, CGRect(x: 0, y: 379, width: 420, height: 171), "outer rowsRect")
        checkRect(m.trackpadRect, CGRect(x: 12, y: 379, width: 396, height: 171), "outer trackpadRect")
        checkRect(m.dockBandRect, CGRect(x: 8, y: 558, width: 404, height: 36), "outer dockBandRect")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 8, "outer dockBandRect below rows")
        check(m.dockBandRect.maxY <= m.panelRect.maxY - 14, "outer dockBandRect inside panelRect")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 420, height: 369), "outer windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "outer windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 420, height: 612), "outer windowRectCollapsed")

        let landscapeOuter = MiniPadLayoutMetrics(screenSize: CGSize(width: 612, height: 420), safeTop: 0, safeBottom: 0, isOuterDisplay: true)
        check(landscapeOuter.form == .outerLandscape, "Expected outerLandscape")
        checkClose(landscapeOuter.panelCornerRadius, 0, "outerLandscape panelCornerRadius")
        check(landscapeOuter.stripRect == .zero, "outerLandscape stripRect must be .zero")
        check(landscapeOuter.toolbarRect == .zero, "outerLandscape toolbarRect must be .zero")
        checkRect(landscapeOuter.panelRect, CGRect(x: 0, y: 181, width: 612, height: 239), "outerLandscape panelRect")
        checkRect(landscapeOuter.rowsRect, CGRect(x: 0, y: 191, width: 612, height: 171), "outerLandscape rowsRect")
        checkRect(landscapeOuter.trackpadRect, CGRect(x: 12, y: 191, width: 588, height: 171), "outerLandscape trackpadRect")
        checkRect(landscapeOuter.dockBandRect, CGRect(x: 8, y: 370, width: 596, height: 36), "outerLandscape dockBandRect")
        check(landscapeOuter.dockBandRect.minY >= landscapeOuter.rowsRect.maxY + 8, "outerLandscape dockBandRect below rows")
        check(landscapeOuter.dockBandRect.maxY <= landscapeOuter.panelRect.maxY - 14, "outerLandscape dockBandRect inside panelRect")
        checkRect(landscapeOuter.windowRectExpanded, CGRect(x: 0, y: 0, width: 612, height: 181), "outerLandscape windowRectExpanded")
        checkClose(landscapeOuter.windowRectExpanded.maxY, landscapeOuter.panelRect.minY, "outerLandscape windowRectExpanded flush with panelRect")
        checkRect(landscapeOuter.windowRectCollapsed, CGRect(x: 0, y: 0, width: 612, height: 420), "outerLandscape windowRectCollapsed")
    }

    static func testArrowWheelMath() {
        check(MiniPadArrowWheelMath.activationThreshold == 18, "Threshold must be 18 pt")
        check(MiniPadArrowWheelMath.direction(for: .zero) == nil, "Zero translation inside deadzone")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 10, height: 10)) == nil, "Diagonal 14.14 inside deadzone")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 17.9, height: 0)) == nil, "17.9 inside deadzone")

        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 18, height: 0)) == .right, "Right")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 24, height: 10)) == .right, "Right diagonal")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 0, height: 18)) == .down, "Down")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: -10, height: 24)) == .down, "Down diagonal")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 0, height: -18)) == .up, "Up")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: 10, height: -24)) == .up, "Up diagonal")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: -18, height: 0)) == .left, "Left")
        check(MiniPadArrowWheelMath.direction(for: CGSize(width: -24, height: -5)) == .left, "Left diagonal")

        check(MiniPadArrowDirection.up.symbol == "↑" && MiniPadArrowDirection.up.keyName == "up", "Up metadata")
        check(MiniPadArrowDirection.left.symbol == "←" && MiniPadArrowDirection.left.keyName == "left", "Left metadata")
        check(MiniPadArrowDirection.right.symbol == "→" && MiniPadArrowDirection.right.keyName == "right", "Right metadata")
        check(MiniPadArrowDirection.down.symbol == "↓" && MiniPadArrowDirection.down.keyName == "down", "Down metadata")
    }

    static func testKeyQueue() {
        var queue = MiniPadKeyQueue()
        for i in 0..<40 {
            queue.enqueue(key: "k\(i)", modifiers: i % 2 == 0 ? ["cmd"] : [], at: 10.0)
        }
        check(queue.items.count == 32, "Queue must cap at 32 items")
        check(queue.items.first?.key == "k0", "Queue preserves earliest typed keys in FIFO order")
        check(queue.items.last?.key == "k31", "Queue stops at 32nd key")
        check(queue.validCount(at: 14.9) == 32, "All 32 valid at 4.9 s")
        check(queue.validCount(at: 15.1) == 0, "All expire past 5.0 s")

        queue.enqueue(key: "fresh", modifiers: ["shift"], at: 15.1)
        check(queue.items.count == 1, "Expired entries purged on enqueue")
        let drained = queue.drainValid(at: 16.0)
        check(drained == [MiniPadQueuedKey(key: "fresh", modifiers: ["shift"], enqueuedAt: 15.1)], "Drained valid item")
        check(queue.items.isEmpty, "Queue empty after drain")

        queue.enqueue(key: "a", modifiers: [], at: 20.0)
        queue.enqueue(key: "b", modifiers: ["ctrl"], at: 23.0)
        let partial = queue.drainValid(at: 26.0)
        check(partial.map(\.key) == ["b"], "Only non-expired keys returned in FIFO order")

        queue.enqueue(key: "c", modifiers: [], at: 27.0)
        queue.clear()
        check(queue.items.isEmpty, "Clear empties queue")
    }

    static func testStickyModifiers() {
        var sticky = MiniPadStickyModifiers()
        sticky.tap("cmd", at: 1.0)
        check(sticky.cmd == .once, "Single tap activates .once")
        let first = sticky.applyAndConsume(to: ["shift", "cmd"])
        check(first == ["shift", "cmd"], "Deduplicated merge preserves existing modifiers")
        check(sticky.cmd == .off, ".once clears after applyAndConsume")

        sticky.tap("cmd", at: 2.0)
        check(sticky.cmd == .once, "First tap sets .once")
        sticky.tap("cmd", at: 2.2)
        check(sticky.cmd == .locked, "Double tap within 0.4 s locks")
        let second = sticky.applyAndConsume(to: [])
        check(second == ["cmd"], "Locked modifier applied")
        check(sticky.cmd == .locked, "Locked modifier persists after applyAndConsume")
        sticky.tap("cmd", at: 2.5)
        check(sticky.cmd == .off, "Tap while locked turns off")

        sticky.tap("ctrl", at: 3.0)
        sticky.tap("ctrl", at: 3.5)
        check(sticky.ctrl == .off, "Tap >= 0.4 s later turns .once off without locking")

        sticky.toggleLock("opt")
        check(sticky.opt == .locked, "toggleLock locks opt")
        sticky.tap("shift", at: 3.8)
        check(sticky.shift == .once, "Single tap activates shift .once")
        sticky.tap("cmd", at: 4.0)
        let combined = sticky.applyAndConsume(to: ["shift"])
        check(combined == ["shift", "opt", "cmd"], "Applies opt + shift + cmd cleanly without duplicate shift")
        check(sticky.opt == .locked && sticky.cmd == .off && sticky.shift == .off, "opt stays locked, shift and cmd clear")

        sticky.tap("shift", at: 5.0)
        sticky.tap("shift", at: 5.2)
        check(sticky.shift == .locked, "Double tap locks shift")
        check(sticky.applyAndConsume(to: []) == ["opt", "shift"], "Locked shift included")
        check(sticky.shift == .locked, "Locked shift persists")

        sticky.reset()
        check(sticky == MiniPadStickyModifiers(), "Reset clears all states")
    }

    static func testOuterEdgeZones() {
        let zones = MiniPadOuterEdgeZones(screenSize: CGSize(width: 420, height: 612), safeTop: 20)
        checkRect(zones.leftRect, CGRect(x: 0, y: 20, width: 26, height: 550), "outer leftRect")
        checkRect(zones.bottomRect, CGRect(x: 26, y: 570, width: 394, height: 42), "outer bottomRect")
        checkRect(zones.cornerRect, CGRect(x: 0, y: 570, width: 26, height: 42), "outer cornerRect")

        check(zones.zone(at: CGPoint(x: 10, y: 200)) == .leftVertical, "left edge strip")
        check(zones.zone(at: CGPoint(x: 200, y: 590)) == .bottomHorizontal, "bottom edge strip")
        check(zones.zone(at: CGPoint(x: 10, y: 590)) == .corner, "bottom-left corner")
        check(zones.zone(at: CGPoint(x: 200, y: 300)) == .passThrough, "center passes through")
        check(zones.zone(at: CGPoint(x: 10, y: 10)) == .passThrough, "above safeTop passes through")
        check(zones.zone(at: CGPoint(x: 380, y: 300)) == .passThrough, "right rail area passes through")

        check(MiniPadOuterEdgeZones.resolvedCornerAxis(delta: CGPoint(x: 2, y: 2)) == nil, "corner < 4pt stays unresolved")
        check(MiniPadOuterEdgeZones.resolvedCornerAxis(delta: CGPoint(x: 3, y: 4)) == .leftVertical, "vertical dominant resolves to leftVertical")
        check(MiniPadOuterEdgeZones.resolvedCornerAxis(delta: CGPoint(x: 4, y: 4)) == .leftVertical, "equal delta resolves to leftVertical")
        check(MiniPadOuterEdgeZones.resolvedCornerAxis(delta: CGPoint(x: 6, y: 3)) == .bottomHorizontal, "horizontal dominant resolves to bottomHorizontal")

        checkClose(MiniPadOuterEdgeZones.recommendedBottomExclusion(safeBottom: 0), 28, "recommended exclusion floor with 0 safeBottom")
        checkClose(MiniPadOuterEdgeZones.recommendedBottomExclusion(safeBottom: 21), 28, "recommended exclusion floor with 21 safeBottom")
        checkClose(MiniPadOuterEdgeZones.recommendedBottomExclusion(safeBottom: 34), 34, "recommended exclusion preserves larger safeBottom")

        let lifted = MiniPadOuterEdgeZones(screenSize: CGSize(width: 420, height: 612), safeTop: 20, bottomExclusion: 34)
        checkRect(lifted.leftRect, CGRect(x: 0, y: 20, width: 26, height: 516), "lifted outer leftRect")
        checkRect(lifted.bottomRect, CGRect(x: 26, y: 536, width: 394, height: 42), "lifted outer bottomRect")
        checkRect(lifted.cornerRect, CGRect(x: 0, y: 536, width: 26, height: 42), "lifted outer cornerRect")
        check(lifted.zone(at: CGPoint(x: 200, y: 557)) == .bottomHorizontal, "lifted bottom strip intercepts horizontal pan")
        check(lifted.zone(at: CGPoint(x: 10, y: 557)) == .corner, "lifted corner intercepts corner gesture")
        check(lifted.zone(at: CGPoint(x: 200, y: 590)) == .passThrough, "Home Indicator strip passes through")
        check(lifted.zone(at: CGPoint(x: 10, y: 590)) == .passThrough, "below lifted corner passes through")
    }

    static func testMinimapMath() {
        checkClose(MiniPadMinimapMath.previewWidth(forHeight: 44, sourceAspect: nil, minWidth: 38, maxWidth: 52), 49, "nil aspect uses default clamped width")
        checkClose(MiniPadMinimapMath.previewWidth(forHeight: 44, sourceAspect: 16.0 / 9.0, minWidth: 38, maxWidth: 52), 52, "wide aspect clamps to maxWidth")
        checkClose(MiniPadMinimapMath.previewWidth(forHeight: 44, sourceAspect: 9.0 / 16.0, minWidth: 38, maxWidth: 52), 38, "tall aspect clamps to minWidth")
        checkClose(MiniPadMinimapMath.previewWidth(forHeight: 44, sourceAspect: 1.0, minWidth: 38, maxWidth: 52), 44, "square aspect uses height")

        checkRect(
            MiniPadMinimapMath.visibleNormalizedRect(source: .zero, viewport: CGSize(width: 100, height: 100), contentRect: .zero, scale: 1),
            CGRect(x: 0, y: 0, width: 1, height: 1),
            "invalid source returns full unit rect"
        )

        // Landscape desktop aspect-filling portrait viewport
        let landscapeVisible = MiniPadMinimapMath.visibleNormalizedRect(
            source: CGSize(width: 1920, height: 1080),
            viewport: CGSize(width: 669, height: 623),
            contentRect: CGRect(x: -219, y: 0, width: 1107.55, height: 623),
            scale: 623.0 / 1080.0
        )
        check(landscapeVisible.minX > 0.15 && landscapeVisible.minX < 0.25, "landscape cropped horizontally left margin")
        checkClose(landscapeVisible.minY, 0, accuracy: 0.01, "landscape fills height top")
        check(landscapeVisible.width < 0.7 && landscapeVisible.width > 0.5, "landscape partial width visible")
        checkClose(landscapeVisible.height, 1.0, accuracy: 0.01, "landscape full height visible")

        // Portrait desktop aspect-filling landscape viewport
        let portraitVisible = MiniPadMinimapMath.visibleNormalizedRect(
            source: CGSize(width: 1080, height: 1920),
            viewport: CGSize(width: 669, height: 320),
            contentRect: CGRect(x: 0, y: -400, width: 669, height: 1189.33),
            scale: 669.0 / 1080.0
        )
        checkClose(portraitVisible.minX, 0, accuracy: 0.01, "portrait fills width")
        checkClose(portraitVisible.width, 1.0, accuracy: 0.01, "portrait full width visible")
        check(portraitVisible.minY > 0.3 && portraitVisible.height < 0.35, "portrait partial vertical band visible")

        // 2x zoom shrinks both axes
        let zoomed = MiniPadMinimapMath.visibleNormalizedRect(
            source: CGSize(width: 1920, height: 1080),
            viewport: CGSize(width: 669, height: 623),
            contentRect: CGRect(x: -770, y: -311.5, width: 2215.1, height: 1246),
            scale: (623.0 / 1080.0) * 2
        )
        check(zoomed.width < landscapeVisible.width && zoomed.height < 0.6, "2x zoom shrinks visible rect")

        // Pan offset mapping
        let centerPan = MiniPadMinimapMath.panOffset(forNormalizedCenter: CGPoint(x: 0.5, y: 0.5), source: CGSize(width: 1000, height: 500), scale: 2.0)
        checkClose(centerPan.width, 0, "center pan X")
        checkClose(centerPan.height, 0, "center pan Y")
        let topLeftPan = MiniPadMinimapMath.panOffset(forNormalizedCenter: CGPoint(x: 0, y: 0), source: CGSize(width: 1000, height: 500), scale: 2.0)
        checkClose(topLeftPan.width, 1000, "left edge pan X shifts content right")
        checkClose(topLeftPan.height, 500, "top edge pan Y shifts content down")

        // Cursor normalized mapping
        check(MiniPadMinimapMath.normalizedPoint(forCursor: CGPoint(x: 10, y: 10), source: .zero) == nil, "invalid source cursor nil")
        if let mid = MiniPadMinimapMath.normalizedPoint(forCursor: CGPoint(x: 500, y: 250), source: CGSize(width: 1000, height: 500)) {
            checkClose(mid.x, 0.5, "cursor mid X")
            checkClose(mid.y, 0.5, "cursor mid Y")
        } else {
            check(false, "expected normalized cursor point")
        }
    }

    static func main() {
        testGeometryInnerPortrait669x951()
        testGeometryInnerPortrait744x1133()
        testGeometryInnerLandscape951x669()
        testGeometryOuterDisplay420x612()
        testOuterEdgeZones()
        testArrowWheelMath()
        testKeyQueue()
        testStickyModifiers()
        testMinimapMath()
        print("MiniPadLiquidGlassTests passed")
    }
}
