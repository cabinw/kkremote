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
        checkRect(m.toolbarHandleRect, CGRect(x: 264.5, y: 599, width: 140, height: 24), "toolbarHandleRect")
        check(abs(m.toolbarHandleRect.midX - 669.0 / 2.0) < 0.05, "toolbarHandleRect horizontally centered")
        checkClose(m.toolbarHandleRect.maxY, m.panelRect.minY, "toolbarHandleRect directly above panelRect")
        checkRect(m.toolbarRect, CGRect(x: 10, y: 553, width: 649, height: 44), "toolbarRect")
        checkClose(m.toolbarRect.minY, 553, "toolbarRect.minY")
        checkClose(m.toolbarRect.maxY, 597, "toolbarRect.maxY")
        checkClose(m.toolbarRect.maxY, m.toolbarHandleRect.minY - 2, "toolbarRect 2 pt above toolbarHandleRect")
        checkRect(m.trackpadRect, CGRect(x: 20 * ns, y: 637, width: 669 - 40 * ns, height: m.rowsRect.height), "trackpadRect")
        checkClose(m.dockBandRect.minX, 10, "dockBandRect.minX")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 12, "dockBandRect below rows by >= 12")
        checkClose(m.dockBandRect.width, 649, "dockBandRect.width")
        checkClose(m.dockBandRect.height, 46, "dockBandRect.height")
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
        checkRect(m.toolbarHandleRect, CGRect(x: 302, y: 747, width: 140, height: 24), "iPad mini toolbarHandleRect")
        check(abs(m.toolbarHandleRect.midX - 744.0 / 2.0) < 0.05, "iPad mini toolbarHandleRect horizontally centered")
        checkClose(m.toolbarHandleRect.maxY, m.panelRect.minY, "iPad mini toolbarHandleRect directly above panelRect")
        checkRect(m.toolbarRect, CGRect(x: 10, y: 701, width: 724, height: 44), "iPad mini toolbarRect")
        checkClose(m.toolbarRect.maxY, m.toolbarHandleRect.minY - 2, "iPad mini toolbarRect 2 pt above toolbarHandleRect")
        checkClose(m.rowsRect.minY, 785, "iPad mini rowsRect.minY")
        checkClose(m.rowsRect.width, 744, "iPad mini rowsRect.width")
        checkClose(m.dockBandRect.minX, 10, "iPad mini dockBandRect.minX")
        check(m.dockBandRect.minY >= m.rowsRect.maxY + 12, "iPad mini dockBandRect below rows by >= 12")
        checkClose(m.dockBandRect.width, 724, "iPad mini dockBandRect.width")
        checkClose(m.dockBandRect.height, 46, "iPad mini dockBandRect.height")
        check(m.dockBandRect.maxY <= 1133 - 8, "iPad mini dockBandRect.maxY within bottom margin")
        check(abs((m.dockBandRect.minY - m.rowsRect.maxY) - (1133 - m.dockBandRect.maxY)) < 1.0, "iPad mini dockBandRect vertically centered")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 744, height: 771), "iPad mini windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "iPad mini windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 744, height: 1133), "iPad mini windowRectCollapsed")
    }

    static func testGeometryInnerLandscape951x669() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 951, height: 669), safeTop: 0, safeBottom: 20, isOuterDisplay: false)
        check(m.form == .innerLandscape, "Expected innerLandscape")
        checkClose(m.keyHeight, 44, "keyHeight")
        checkClose(m.rowGap, 13, "rowGap")
        checkClose(m.panelCornerRadius, 0, "panelCornerRadius")
        checkRect(m.panelRect, CGRect(x: 0, y: 418, width: 951, height: 251), "landscape panelRect")
        checkRect(m.toolbarHandleRect, CGRect(x: 405.5, y: 394, width: 140, height: 24), "landscape toolbarHandleRect")
        check(abs(m.toolbarHandleRect.midX - 951.0 / 2.0) < 0.05, "landscape toolbarHandleRect horizontally centered")
        checkClose(m.toolbarHandleRect.maxY, m.panelRect.minY, "landscape toolbarHandleRect directly above panelRect")
        checkRect(m.toolbarRect, CGRect(x: 22, y: 348, width: 907, height: 44), "landscape toolbarRect")
        checkClose(m.toolbarRect.maxY, m.toolbarHandleRect.minY - 2, "landscape toolbarRect 2 pt above toolbarHandleRect")
        checkRect(m.rowsRect, CGRect(x: 0, y: 432, width: 951, height: 215), "landscape rowsRect")
        checkRect(m.trackpadRect, CGRect(x: 22, y: 432, width: 907, height: 215), "landscape trackpadRect")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 951, height: 418), "landscape windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "landscape windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 951, height: 669), "landscape windowRectCollapsed")
    }

    static func testGeometryOuterDisplay420x612() {
        let m = MiniPadLayoutMetrics(screenSize: CGSize(width: 420, height: 612), safeTop: 0, safeBottom: 18, isOuterDisplay: true)
        check(m.form == .outerPortrait, "Expected outerPortrait")
        checkClose(m.keyHeight, 38, "outer keyHeight")
        checkClose(m.rowGap, 11, "outer rowGap")
        checkClose(m.panelCornerRadius, 0, "outer panelCornerRadius")
        checkRect(m.panelRect, CGRect(x: 0, y: 397, width: 420, height: 215), "outer panelRect")
        check(m.stripRect == .zero, "outer stripRect must be .zero")
        checkRect(m.toolbarHandleRect, CGRect(x: 156, y: 375, width: 108, height: 22), "outer toolbarHandleRect")
        check(abs(m.toolbarHandleRect.midX - 420.0 / 2.0) < 0.05, "outer toolbarHandleRect horizontally centered")
        checkClose(m.toolbarHandleRect.maxY, m.panelRect.minY, "outer toolbarHandleRect directly above panelRect")
        checkRect(m.toolbarRect, CGRect(x: 8, y: 339, width: 404, height: 34), "outer toolbarRect")
        checkClose(m.toolbarRect.maxY, m.toolbarHandleRect.minY - 2, "outer toolbarRect 2 pt above toolbarHandleRect")
        checkRect(m.rowsRect, CGRect(x: 0, y: 409, width: 420, height: 185), "outer rowsRect")
        checkRect(m.trackpadRect, CGRect(x: 12, y: 409, width: 396, height: 185), "outer trackpadRect")
        checkRect(m.windowRectExpanded, CGRect(x: 0, y: 0, width: 420, height: 397), "outer windowRectExpanded")
        checkClose(m.windowRectExpanded.maxY, m.panelRect.minY, "outer windowRectExpanded flush with panelRect")
        checkRect(m.windowRectCollapsed, CGRect(x: 0, y: 0, width: 420, height: 612), "outer windowRectCollapsed")

        let landscapeOuter = MiniPadLayoutMetrics(screenSize: CGSize(width: 612, height: 420), safeTop: 0, safeBottom: 0, isOuterDisplay: true)
        check(landscapeOuter.form == .outerLandscape, "Expected outerLandscape")
        checkClose(landscapeOuter.panelCornerRadius, 0, "outerLandscape panelCornerRadius")
        check(landscapeOuter.stripRect == .zero, "outerLandscape stripRect must be .zero")
        checkRect(landscapeOuter.toolbarHandleRect, CGRect(x: 252, y: landscapeOuter.panelRect.minY - 22, width: 108, height: 22), "outerLandscape toolbarHandleRect")
        check(abs(landscapeOuter.toolbarHandleRect.midX - 612.0 / 2.0) < 0.05, "outerLandscape toolbarHandleRect horizontally centered")
        checkClose(landscapeOuter.toolbarHandleRect.maxY, landscapeOuter.panelRect.minY, "outerLandscape toolbarHandleRect directly above panelRect")
        checkClose(landscapeOuter.toolbarRect.height, 34, "outerLandscape toolbarRect height")
        checkClose(landscapeOuter.toolbarRect.maxY, landscapeOuter.toolbarHandleRect.minY - 2, "outerLandscape toolbarRect 2 pt above toolbarHandleRect")
        checkRect(landscapeOuter.windowRectExpanded, CGRect(x: 0, y: 0, width: 612, height: landscapeOuter.panelRect.minY), "outerLandscape windowRectExpanded")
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
        sticky.tap("cmd", at: 4.0)
        let combined = sticky.applyAndConsume(to: ["shift"])
        check(combined == ["shift", "opt", "cmd"], "Applies opt + cmd with shift")
        check(sticky.opt == .locked && sticky.cmd == .off, "opt stays locked, cmd clears")

        sticky.reset()
        check(sticky == MiniPadStickyModifiers(), "Reset clears all states")
    }

    static func main() {
        testGeometryInnerPortrait669x951()
        testGeometryInnerPortrait744x1133()
        testGeometryInnerLandscape951x669()
        testGeometryOuterDisplay420x612()
        testArrowWheelMath()
        testKeyQueue()
        testStickyModifiers()
        print("MiniPadLiquidGlassTests passed")
    }
}
