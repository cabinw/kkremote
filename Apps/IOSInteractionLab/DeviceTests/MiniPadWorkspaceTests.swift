import XCTest

/// Uses the active display and hinge as reported by the device. Never changes the layout preference
/// or edits pairing settings. Layout tests run offline. The live test requires a physical Host.
final class MiniPadWorkspaceTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.cabinw.kkremote.lab")

    override func setUpWithError() throws {
        continueAfterFailure = false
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

    func testAutomaticLayoutAndInputMode() throws {
        let mode = app.buttons["miniPadInputMode"]
        let settings = app.buttons["miniPadSettings"]
        let connect = app.buttons["phoneConnect"]
        let key = app.buttons["miniPadKey-q"]
        let rightmostKey = app.buttons["miniPadKey-p"]
        let space = app.buttons["miniPadKey-Space"]
        let shortcuts = ["Slash", "Tab", "Copy", "Paste", "Spotlight", "InputSource", "Dictate"].map {
            app.buttons["miniPadShortcut-" + $0]
        }
        let trackpad = app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        XCTAssertTrue(connect.isHittable)
        XCTAssertTrue(key.isHittable)
        XCTAssertTrue(space.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertFalse(trackpad.exists)
        XCTAssertEqual(mode.label, "Show trackpad")
        var previousRight = app.frame.minX
        for control in shortcuts {
            XCTAssertTrue(control.isHittable, "Missing shortcut \(control.identifier)")
            XCTAssertGreaterThanOrEqual(control.frame.minX, previousRight - 1)
            XCTAssertLessThanOrEqual(control.frame.maxY, key.frame.minY + 1)
            previousRight = control.frame.maxX
        }
        let shell = app.frame
        let firstShortcut = shortcuts[0].frame
        let modeFrame = mode.frame
        let settingsFrame = settings.frame
        let videoButtonFrame = connect.frame
        XCTAssertLessThan(videoButtonFrame.maxY, firstShortcut.minY)
        XCTAssertGreaterThan(firstShortcut.minY, shell.minY + shell.height * 0.40)
        XCTAssertLessThan(firstShortcut.minY, shell.minY + shell.height * 0.85)
        XCTAssertEqual(key.frame.minX - shell.minX, shell.maxX - rightmostKey.frame.maxX, accuracy: 2)
        XCTAssertEqual(modeFrame.midY, settingsFrame.midY, accuracy: 1)
        XCTAssertLessThan(modeFrame.midX, shell.minX + shell.width * 0.15)
        XCTAssertGreaterThan(settingsFrame.midX, shell.maxX - shell.width * 0.15)
        XCTAssertLessThanOrEqual(space.frame.maxY, modeFrame.minY + 1)

        mode.tap()
        XCTAssertTrue(trackpad.waitForExistence(timeout: 5))
        XCTAssertTrue(trackpad.isHittable)
        XCTAssertEqual(mode.label, "Show keyboard")
        XCTAssertFalse(key.exists)
        XCTAssertGreaterThan(trackpad.frame.width, shell.width * 0.88)
        XCTAssertGreaterThan(trackpad.frame.height, shell.height * 0.12)
        XCTAssertEqual(trackpad.frame.midX, shell.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(trackpad.frame.minY, firstShortcut.maxY - 1)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, modeFrame.minY + 1)
        XCTAssertEqual(connect.frame, videoButtonFrame)
        // UIKit exposes the current symbol's optical bounds. Its center stays in the same Dock slot.
        XCTAssertEqual(mode.frame.midX, modeFrame.midX, accuracy: 1)
        XCTAssertEqual(mode.frame.midY, modeFrame.midY, accuracy: 1)
        XCTAssertEqual(settings.frame, settingsFrame)
        XCTAssertEqual(shortcuts[0].frame, firstShortcut)

        mode.tap()
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertFalse(trackpad.exists)
        XCTAssertEqual(connect.frame, videoButtonFrame)
    }

    func testLivePhysicalDesktopAndLease() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a physically unfolded Duo and its existing Mac connection")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MINIPAD_LIVE_DESKTOP"] == "1",
                          "Enable explicitly with the physical desktop Host running")
        let state = app.otherElements["viewerState"]
        try XCTSkipUnless(metadata(state)["hingeFullyOpen"] as? Bool == true, "Unfold the Duo for the live test")
        let connect = app.buttons["phoneConnect"]
        XCTAssertTrue(connect.isHittable)
        connect.tap()
        // Terminating the client also releases the capture lease if an assertion interrupts the session.
        defer { app.terminate() }
        let desktop = app.buttons["miniPadDesktop"]
        XCTAssertTrue(desktop.waitForExistence(timeout: 25), "The Host must advertise its physical main display")
        XCTAssertEqual(metadata(state)["supported"] as? Bool, true)
        // The empty desktop area and the confirmation dialog both say “Show Desktop”.
        // Save the background button's frame before the sheet or popover covers it.
        let acceptButtons = app.buttons.matching(NSPredicate(format: "label == %@", "Show Desktop"))
        let background = acceptButtons.firstMatch
        let backgroundFrame = background.exists ? background.frame : nil
        desktop.tap()
        var confirmation: XCUIElement?
        let dialogReady = NSPredicate { _, _ in
            confirmation = acceptButtons.allElementsBoundByIndex.first { button in
                button.isHittable && button.frame != backgroundFrame
            }
            return confirmation != nil
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dialogReady, object: nil)], timeout: 6),
                       .completed, "Expected the desktop-sharing confirmation dialog")
        try XCTUnwrap(confirmation).tap()
        let ready = NSPredicate { _, _ in
            let snapshot = self.metadata(state)
            return snapshot["isDesktop"] as? Bool == true && snapshot["ready"] as? Bool == true
                && snapshot["controllable"] as? Bool == true && (snapshot["displayEnqueued"] as? Int ?? 0) >= 2
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 35),
                       .completed, "Expected fresh decoded/presented desktop frames and an active control lease")
        XCTAssertEqual(metadata(state)["displayFailures"] as? Int, 0)
        let mode = app.buttons["miniPadInputMode"]
        mode.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch.isHittable)
        // No remote taps or keys. Change only local controls, then disconnect via the settings sheet.
        app.buttons["miniPadSettings"].tap()
        let disconnect = app.buttons["Disconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        disconnect.tap()
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        XCTAssertEqual(metadata(state)["running"] as? Bool, false)
        #endif
    }

    func testSettingsOpensFromDockAndReturnsToTrackpad() {
        let settings = app.buttons["miniPadSettings"]
        let mode = app.buttons["miniPadInputMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        mode.tap()
        settings.tap()
        let navigationBar = app.navigationBars["Settings"]
        XCTAssertTrue(navigationBar.waitForExistence(timeout: 5))
        navigationBar.buttons["Done"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.label, "Show keyboard")
    }
}
