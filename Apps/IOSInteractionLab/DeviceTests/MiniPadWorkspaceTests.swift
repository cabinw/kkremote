import CoreGraphics
import ImageIO
import XCTest

/// Uses the active display and hinge. The physical test uses existing connection settings.
final class MiniPadWorkspaceTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.cabinw.kkremote.lab")

    override func setUpWithError() throws {
        continueAfterFailure = false
        #if targetEnvironment(simulator)
        XCUIDevice.shared.orientation = .portrait
        #endif
        app.launchArguments = ["--viewer-ui-review"]
        app.launch()
        let state = app.otherElements["viewerState"]
        XCTAssertTrue(state.waitForExistence(timeout: 12), "Review metadata is unavailable")
        let fields = metadata(state)
        XCTAssertNotNil(fields["hingeFullyOpen"] as? Bool)
        XCTAssertNotNil(fields["compactPad"] as? Bool)
        let automaticDisplay = NSPredicate { _, _ in
            let fields = self.metadata(state)
            return fields["compactPad"] as? Bool == true || fields["hingeFullyOpen"] as? Bool == true
        }
        let observed = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: automaticDisplay, object: nil)], timeout: 6)
        try XCTSkipUnless(observed == .completed, "Requires a fully open Duo or a compact iPad")
        XCTAssertEqual(metadata(state)["miniPadLayout"] as? Bool, true, "The display must enter Mini Pad automatically")
    }

    private func metadata(_ element: XCUIElement) -> [String: Any] {
        guard let value = element.value as? String,
              let fields = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else { return [:] }
        return fields
    }

    private var card: XCUIElement { app.buttons["phoneConnect"] }
    private var settings: XCUIElement { app.buttons["miniPadSettings"] }
    private var grid: XCUIElement { app.descendants(matching: .any).matching(identifier: "miniPadConnectionGrid").firstMatch }

    private let shortcutNames = ["Slash", "At", "Backtick", "Tab", "Copy", "Paste", "Escape", "Interrupt"]

    private func expectCompactControlBars() {
        let shell = app.frame
        let modeFrame = app.buttons["miniPadInputMode"].frame
        let settingsFrame = settings.frame
        XCTAssertEqual(modeFrame.midY, settingsFrame.midY, accuracy: 1)
        XCTAssertGreaterThan(modeFrame.midX, shell.midX)
        XCTAssertLessThanOrEqual(modeFrame.maxX, settingsFrame.minX + 1)
        XCTAssertGreaterThan(settingsFrame.midX, shell.maxX - shell.width * 0.15)

        let prefix = "miniPadShortcut-"
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let displayed = buttons.allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(Set(displayed), Set(shortcutNames.map { prefix + $0 }))
        let first = app.buttons[prefix + "Slash"].frame
        let last = app.buttons[prefix + "Interrupt"].frame
        XCTAssertEqual(first.union(last).midX, shell.midX, accuracy: 2)
    }

    private func expectDirectEntrance() {
        XCTAssertTrue(grid.waitForExistence(timeout: 3), "A single connection tap should immediately enter the Ink & Paper surface")
        let visibleInk = NSPredicate { _, _ in self.hasVisibleInk() }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visibleInk, object: nil)], timeout: 2),
                       .completed, "The upper screen should already show ink on paper while the handshake is pending")
        XCTAssertFalse(app.buttons["Show Desktop"].exists)
        XCTAssertFalse(app.buttons["显示完整桌面"].exists)
        XCTAssertFalse(app.staticTexts["Choose a window from the Dock"].exists)
        XCTAssertFalse(app.staticTexts["选择窗口或桌面"].exists)
    }

    /// Sample app-rendered pixels independently of Retina scale or screenshot color profile.
    private func samplePixels(_ shot: XCUIScreenshot) -> [UInt8] {
        // ImageIO applies the screen orientation before the normalized sampling grid is drawn.
        guard let source = CGImageSourceCreateWithData(shot.pngRepresentation as CFData, nil),
              let snapshot = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 768
              ] as CFDictionary) else { return [] }
        var pixels = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 256, height: 256,
                                          bitsPerComponent: 8, bytesPerRow: 256 * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            context.draw(snapshot, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        return rendered ? pixels : []
    }

    private func expectPageAndKeyboardShareBackground(_ screenshot: XCUIScreenshot) {
        let pixels = samplePixels(screenshot)
        XCTAssertFalse(pixels.isEmpty)
        guard !pixels.isEmpty else { return }
        // Upper viewport gutter, keyboard gutter and lower safe area, away from keycaps.
        for (x, y) in [(50, 2), (2, 213), (64, 253)] {
            // Sample the upper margin and lower control gutters outside illuminated cells.
            let matches = ((y - 2)...(y + 2)).filter { row in
                let start = (row * 256 + x) * 4
                return pixels[start..<(start + 3)].allSatisfy { abs(Int($0) - 245) <= 2 }
            }
            XCTAssertGreaterThanOrEqual(matches.count, 3, "Expected #F5F5F5 in the gutter at (\(x), \(y))")
        }
    }

    private func hasVisibleInk() -> Bool {
        guard grid.exists else { return false }
        let pixels = samplePixels(grid.screenshot())
        var ink = 0
        var paper = 0
        var left = 0, right = 0, top = 0, bottom = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            if r < 212 && g < 214 && b > r + 4 { ink += 1 }
            if min(r, g, b) >= 242 && max(r, g, b) <= 248 { paper += 1 }
            if r < 240 && b > r + 2 {
                let x = i / 4 % 256, y = i / 4 / 256
                if x < 32 { left += 1 }
                if x >= 224 { right += 1 }
                if y < 32 { top += 1 }
                if y >= 224 { bottom += 1 }
            }
        }
        // A centered landscape thumbnail leaves these outer strips empty in portrait.
        return ink >= 12 && paper > 256 * 256 / 3 && min(left, right, top, bottom) > 24
    }

    func testLaunchShowsCenteredSquareMacCardAndConnectionSettings() {
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        XCTAssertEqual(card.frame.width, card.frame.height, accuracy: 2)
        XCTAssertEqual(card.frame.midX, app.frame.midX, accuracy: 2)
        XCTAssertLessThan(abs(card.frame.midY - app.frame.midY), app.frame.height * 0.1)
        XCTAssertTrue(app.staticTexts["Connect to a Mac"].exists)
        XCTAssertFalse(app.buttons["miniPadKey-q"].exists)
        XCTAssertFalse(app.buttons["miniPadInputMode"].exists)
        XCTAssertFalse(grid.exists)

        settings.tap()
        let navigation = app.navigationBars["Settings"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Host"].exists)
        navigation.buttons["Done"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        XCTAssertFalse(app.buttons["miniPadInputMode"].exists)
    }

    #if targetEnvironment(simulator)
    private func expectInputAreaBetweenDockAndShortcuts() {
        expectCompactControlBars()
        let mode = app.buttons["miniPadInputMode"]
        let shortcut = app.buttons["miniPadShortcut-Slash"]
        let keyboard = app.buttons["miniPadKey-q"].frame.union(app.buttons["miniPadKey-Space"].frame)
        let top = max(mode.frame.maxY, settings.frame.maxY)
        let bottom = shortcut.frame.minY
        XCTAssertLessThanOrEqual(top, keyboard.minY + 1)
        XCTAssertLessThanOrEqual(keyboard.maxY, bottom + 1)

        mode.tap()
        let trackpad = app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch
        XCTAssertTrue(trackpad.waitForExistence(timeout: 2))
        XCTAssertLessThanOrEqual(top, trackpad.frame.minY + 1)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, bottom + 1)
        XCTAssertEqual(shortcut.frame.minY, bottom, accuracy: 1)
    }

    func testUnreachableReviewMacReturnsToStart() throws {
        // Use only the reserved .invalid test destination in an isolated simulator build.
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        let startShot = XCUIScreen.main.screenshot()
        let start = XCTAttachment(screenshot: startShot)
        start.name = "Mini Pad start"
        start.lifetime = .keepAlways
        add(start)
        expectPageAndKeyboardShareBackground(startShot)
        card.tap()
        expectDirectEntrance()
        XCTAssertTrue(app.buttons["miniPadKey-q"].exists)
        let pendingShot = XCUIScreen.main.screenshot()
        expectPageAndKeyboardShareBackground(pendingShot)
        let pending = XCTAttachment(screenshot: pendingShot)
        pending.name = "Mini Pad keyboard and connection grid"
        pending.lifetime = .keepAlways
        add(pending)
        expectInputAreaBetweenDockAndShortcuts()
        let padShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        padShot.name = "Mini Pad connecting with trackpad"
        padShot.lifetime = .keepAlways
        add(padShot)
        XCTAssertFalse(card.exists)
        XCTAssertTrue(card.waitForExistence(timeout: 38), "A failed connection should return to the start card")
        XCTAssertFalse(grid.exists)
        XCTAssertFalse(app.buttons["miniPadKey-q"].exists)
        XCTAssertEqual(metadata(app.otherElements["viewerState"])["running"] as? Bool, false)
    }

    func testWaitingGridFitsLandscapeAfterRotation() throws {
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        card.tap()
        expectDirectEntrance()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let landscape = NSPredicate { _, _ in self.app.frame.width > self.app.frame.height && self.hasVisibleInk() }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: nil)], timeout: 5),
                       .completed, "The waiting dots should reach all four edges after rotation")
        let shot = XCUIScreen.main.screenshot()
        let landscapeShot = XCTAttachment(screenshot: shot)
        landscapeShot.name = "Mini Pad landscape"
        landscapeShot.lifetime = .keepAlways
        add(landscapeShot)
        expectPageAndKeyboardShareBackground(shot)
        expectInputAreaBetweenDockAndShortcuts()
    }

    func testSettingsConnectImmediatelyEntersInk() throws {
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        settings.tap()
        app.buttons["Connect"].tap()
        expectDirectEntrance()
        XCTAssertTrue(app.buttons["miniPadKey-q"].exists)
    }

    /// The isolated loopback Host delays its desktop catalog, then supplies the real selection and thumbnail.
    func testDelayedCatalogOpensDesktopWithOneTap() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["MINIPAD_CATALOG_FIXTURE_PORT"] != nil && card.label.contains("127.0.0.1"),
                          "Requires an isolated simulator and the delayed-catalog fixture")
        settings.tap()
        for (fieldName, variable) in [("Signaling port", "MINIPAD_CATALOG_FIXTURE_PORT"),
                                      ("Media port", "MINIPAD_CATALOG_FIXTURE_MEDIA_PORT")] {
            let port = try XCTUnwrap(environment[variable])
            let field = app.textFields[fieldName]
            field.coordinate(withNormalizedOffset: .init(dx: 0.99, dy: 0.5)).tap()
            let count = (field.value as? String ?? "").count
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: count))
            field.typeText(port)
            XCTAssertEqual(field.value as? String, port)
        }
        app.buttons["Done"].tap()
        card.tap()
        expectDirectEntrance()
        let state = app.otherElements["viewerState"]
        let selected = NSPredicate { _, _ in
            let s = self.metadata(state)
            return s["isDesktop"] as? Bool == true && (s["miniPadPreviewCells"] as? Int ?? 0) > 0
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: nil)], timeout: 20),
                       .completed, "The delayed desktop should be selected automatically and supply its real thumbnail")
        XCTAssertFalse(app.buttons["Show Desktop"].exists)
        XCTAssertFalse(card.exists)
        let displayed = NSPredicate { _, _ in (self.metadata(state)["displayEnqueued"] as? Int ?? 0) >= 2 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: displayed, object: nil)], timeout: 30),
                       .completed, "Expected the dedicated Host's real video to be displayed")
        XCTAssertTrue(grid.waitForNonExistence(timeout: 12), "The animation should hand off to the live desktop")
    }
    #endif

    private func verifyInputModesAndDockSettings() {
        let mode = app.buttons["miniPadInputMode"]
        let settings = app.buttons["miniPadSettings"]
        let key = app.buttons["miniPadKey-q"]
        let rightmostKey = app.buttons["miniPadKey-p"]
        let space = app.buttons["miniPadKey-Space"]
        let shortcuts = shortcutNames.map {
            app.buttons["miniPadShortcut-" + $0]
        }
        let trackpad = app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        expectCompactControlBars()
        XCTAssertTrue(key.isHittable)
        XCTAssertTrue(space.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(trackpad.exists)
        XCTAssertEqual(mode.label, "Show trackpad")
        var previousRight = app.frame.minX
        for (name, control) in zip(shortcutNames, shortcuts) {
            if !control.exists || !control.isHittable {
                let available = NSPredicate { _, _ in control.exists && control.isHittable }
                let wait = XCTNSPredicateExpectation(predicate: available, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 3), .completed,
                               "Shortcut \(name): exists=\(control.exists) enabled=\(control.exists && control.isEnabled) frame=\(control.exists ? control.frame : .null) app=\(app.frame)")
            }
            XCTAssertGreaterThanOrEqual(control.frame.minX, previousRight - 1)
            XCTAssertGreaterThanOrEqual(control.frame.minY, space.frame.maxY - 1)
            previousRight = control.frame.maxX
        }
        let shell = app.frame
        let firstShortcut = shortcuts[0].frame
        let modeFrame = mode.frame
        let settingsFrame = settings.frame
        XCTAssertGreaterThan(modeFrame.midY, shell.minY + shell.height * 0.40)
        XCTAssertLessThan(modeFrame.midY, shell.minY + shell.height * 0.85)
        XCTAssertEqual(key.frame.minX - shell.minX, shell.maxX - rightmostKey.frame.maxX, accuracy: 2)
        XCTAssertLessThanOrEqual(modeFrame.maxY, key.frame.minY + 1)

        mode.tap()
        XCTAssertTrue(trackpad.waitForExistence(timeout: 5))
        XCTAssertTrue(trackpad.isHittable)
        XCTAssertEqual(mode.label, "Show keyboard")
        XCTAssertFalse(key.exists)
        XCTAssertGreaterThan(trackpad.frame.width, shell.width * 0.88)
        XCTAssertGreaterThan(trackpad.frame.height, shell.height * 0.12)
        XCTAssertEqual(trackpad.frame.midX, shell.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(trackpad.frame.minY, modeFrame.maxY - 1)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, firstShortcut.minY + 1)
        // UIKit exposes the current symbol's optical bounds. Its center stays in the same Dock slot.
        XCTAssertEqual(mode.frame.midX, modeFrame.midX, accuracy: 1)
        XCTAssertEqual(mode.frame.midY, modeFrame.midY, accuracy: 1)
        XCTAssertEqual(settings.frame, settingsFrame)
        XCTAssertEqual(shortcuts[0].frame, firstShortcut)

        settings.tap()
        let navigation = app.navigationBars["Settings"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.buttons["Done"].tap()
        XCTAssertTrue(trackpad.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.label, "Show keyboard")

        mode.tap()
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertFalse(trackpad.exists)
    }

    func testLivePhysicalDesktopAndLease() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a physically unfolded Duo and its existing Mac connection")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MINIPAD_LIVE_DESKTOP"] == "1",
                          "Enable explicitly with the physical desktop Host running")
        let state = app.otherElements["viewerState"]
        try XCTSkipUnless(metadata(state)["hingeFullyOpen"] as? Bool == true, "Unfold the Duo for the live test")
        XCTAssertTrue(card.isHittable)
        card.tap()
        // Termination releases the capture lease if an assertion interrupts the session.
        defer { app.terminate() }
        // XCUI can return from tap() after a fast connection has already revealed the desktop.
        // The offline simulator test observes the grid while its handshake remains pending.
        let ready = NSPredicate { _, _ in
            let snapshot = self.metadata(state)
            return snapshot["isDesktop"] as? Bool == true && snapshot["ready"] as? Bool == true
                && snapshot["controllable"] as? Bool == true && (snapshot["displayEnqueued"] as? Int ?? 0) >= 2
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 35),
                       .completed, "Expected fresh decoded/presented desktop frames and an active control lease")
        XCTAssertEqual(metadata(state)["displayFailures"] as? Int, 0)
        let palette = NSPredicate { _, _ in (self.metadata(state)["miniPadPreviewCells"] as? Int ?? 0) > 0 }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: palette, object: nil)], timeout: 8),
                       .completed, "The Host should supply fresh desktop colors on this connection")
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: grid)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed,
                       "The grid must reveal the live desktop after the palette arrives")
        XCTAssertEqual(metadata(state)["isDesktop"] as? Bool, true)
        XCTAssertFalse(card.exists)
        verifyInputModesAndDockSettings()
        // Change only local controls and disconnect without sending a remote tap or key.
        app.buttons["miniPadSettings"].tap()
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        disconnect.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(metadata(state)["running"] as? Bool, false)
        #endif
    }

}
