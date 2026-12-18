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
    private var bottomToolbar: XCUIElement { app.otherElements["miniPadBottomToolbar"] }
    private var dockToggle: XCUIElement { app.buttons["miniPadDockToggle"] }
    private var grid: XCUIElement { app.descendants(matching: .any).matching(identifier: "miniPadConnectionGrid").firstMatch }

    private let shortcutNames = ["Escape", "Tab", "Control", "Option", "Shift", "Command"]

    private func expectCompactControlBars(verifyDockToggle: Bool = true) {
        let shell = app.frame
        let topHandle = app.buttons["miniPadTopBarHandle"]
        let topToolbar = app.otherElements["miniPadTopToolbar"]
        let esc = app.buttons["miniPadShortcut-Escape"]
        let switcher = app.buttons["miniPadWindowSwitcher"]
        let mode = app.buttons["miniPadInputMode"]
        let allApps = app.buttons["miniPadAllApps"]
        let collapse = app.buttons["miniPadCollapsePanel"]
        let preview = app.buttons["miniPadViewportPreview"]

        XCTAssertTrue(bottomToolbar.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["miniPadToolbarToggle"].exists)
        XCTAssertFalse(app.otherElements["miniPadToolbar"].exists)

        XCTAssertTrue(topHandle.waitForExistence(timeout: 3))
        XCTAssertTrue(topHandle.isHittable)
        XCTAssertLessThan(topHandle.frame.midY, shell.minY + 80)
        XCTAssertEqual(topHandle.frame.midX, shell.midX, accuracy: 2.5)
        XCTAssertFalse(topToolbar.exists)

        XCTAssertTrue(esc.waitForExistence(timeout: 3))
        XCTAssertTrue(dockToggle.exists)
        XCTAssertTrue(switcher.exists)
        XCTAssertTrue(mode.exists)
        XCTAssertTrue(collapse.exists)
        XCTAssertTrue(preview.exists)
        XCTAssertFalse(allApps.exists)
        XCTAssertTrue(esc.isHittable)
        XCTAssertTrue(dockToggle.isHittable)
        XCTAssertTrue(switcher.isHittable)
        XCTAssertTrue(mode.isHittable)
        XCTAssertTrue(collapse.isHittable)
        XCTAssertTrue(preview.isHittable)

        let escFrame = esc.frame
        let dockFrame = dockToggle.frame
        let switcherFrame = switcher.frame
        let modeFrame = mode.frame
        let collapseFrame = collapse.frame
        let previewFrame = preview.frame
        let isPortrait = shell.height >= shell.width

        XCTAssertLessThanOrEqual(escFrame.height, 46)
        XCTAssertLessThanOrEqual(dockFrame.height, 46)
        XCTAssertLessThanOrEqual(switcherFrame.height, 46)
        XCTAssertLessThanOrEqual(modeFrame.height, 46)
        XCTAssertLessThanOrEqual(collapseFrame.height, 46)
        XCTAssertLessThanOrEqual(previewFrame.height, 46)
        XCTAssertLessThan(escFrame.minX, dockFrame.minX)
        XCTAssertGreaterThanOrEqual(dockFrame.minX, escFrame.maxX - 2)
        XCTAssertGreaterThanOrEqual(switcherFrame.minX, dockFrame.maxX - 2)
        XCTAssertEqual(dockFrame.midY, escFrame.midY, accuracy: 3)
        XCTAssertEqual(switcherFrame.midY, escFrame.midY, accuracy: 3)
        XCTAssertEqual(modeFrame.midY, escFrame.midY, accuracy: 3)
        XCTAssertEqual(collapseFrame.midY, escFrame.midY, accuracy: 3)
        XCTAssertEqual(previewFrame.midY, escFrame.midY, accuracy: 3)
        XCTAssertLessThanOrEqual(modeFrame.maxX, collapseFrame.minX + 2)
        XCTAssertLessThanOrEqual(collapseFrame.maxX, previewFrame.minX + 2)
        XCTAssertGreaterThan(previewFrame.midX, shell.maxX - shell.width * 0.14)
        if app.buttons["miniPadKey-Space"].exists {
            XCTAssertGreaterThanOrEqual(modeFrame.minY, app.buttons["miniPadKey-Space"].frame.maxY - 2)
        }

        let prefix = "miniPadShortcut-"
        for name in shortcutNames {
            let button = app.buttons[prefix + name]
            XCTAssertTrue(button.exists && button.isHittable, "Missing visible left control \(name)")
            let buttonFrame = button.frame
            XCTAssertEqual(buttonFrame.midY, modeFrame.midY, accuracy: 3)
            XCTAssertLessThanOrEqual(buttonFrame.height, 46)
            XCTAssertLessThanOrEqual(buttonFrame.maxX, modeFrame.minX + 2)
        }
        let first = app.buttons[prefix + "Escape"].frame
        let last = app.buttons[prefix + "Command"].frame
        XCTAssertLessThan(first.minX, last.minX)

        if verifyDockToggle {
            dockToggle.tap()
            XCTAssertTrue(allApps.waitForExistence(timeout: 2))
            XCTAssertEqual(mode.frame.minX, modeFrame.minX, accuracy: 1)
            XCTAssertEqual(mode.frame.width, modeFrame.width, accuracy: 1)
            XCTAssertEqual(collapse.frame.minX, collapseFrame.minX, accuracy: 1)
            XCTAssertEqual(preview.frame.minX, previewFrame.minX, accuracy: 1)
            XCTAssertEqual(preview.frame.width, previewFrame.width, accuracy: 1)

            let expandedShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            expandedShot.name = isPortrait ? "Mini Pad bottom toolbar dock expanded portrait" : "Mini Pad bottom toolbar dock expanded landscape"
            expandedShot.lifetime = .keepAlways
            add(expandedShot)

            dockToggle.tap()
            XCTAssertTrue(allApps.waitForNonExistence(timeout: 2))
            XCTAssertTrue(mode.isHittable)
            XCTAssertTrue(collapse.isHittable)
            XCTAssertTrue(preview.isHittable)
            XCTAssertTrue(app.buttons[prefix + "Escape"].isHittable)
            XCTAssertTrue(app.buttons[prefix + "Command"].isHittable)
        }
    }

    private func expectNativeKeyFrames() {
        let shell = app.frame
        let sx = shell.width / 669.0
        let q = app.buttons["miniPadKey-q"]
        let space = app.buttons["miniPadKey-Space"]
        let ret = app.buttons["miniPadKey-Return"]
        let dictate = app.buttons["miniPadKey-Dictate"]
        XCTAssertTrue(q.waitForExistence(timeout: 3))
        XCTAssertTrue(space.exists)
        XCTAssertTrue(ret.exists)
        XCTAssertTrue(dictate.exists && dictate.isHittable)

        XCTAssertEqual(q.frame.minX, 18.0 * sx, accuracy: 1.5)
        XCTAssertEqual(q.frame.width, 55.0 * sx, accuracy: 1.5)
        XCTAssertEqual(space.frame.midX, shell.midX, accuracy: 1.5)
        XCTAssertEqual(space.frame.width, 333.0 * sx, accuracy: 1.5)
        XCTAssertEqual(ret.frame.width, 81.0 * sx, accuracy: 1.5)
        XCTAssertEqual(ret.frame.minY, space.frame.minY, accuracy: 1.5)
        XCTAssertLessThan(q.frame.minY, space.frame.minY)
    }

    private func expectFullBleedUpperHalfAndFillState() {
        let shell = app.frame
        let gridFrame = grid.frame
        XCTAssertTrue(bottomToolbar.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["miniPadToolbarToggle"].exists)
        XCTAssertFalse(app.otherElements["miniPadToolbar"].exists)
        XCTAssertEqual(gridFrame.minX, shell.minX, accuracy: 1.5)
        XCTAssertEqual(gridFrame.minY, shell.minY, accuracy: 1.5)
        XCTAssertEqual(gridFrame.width, shell.width, accuracy: 1.5)
        if app.buttons["miniPadKey-q"].exists {
            let keyQ = app.buttons["miniPadKey-q"].frame
            XCTAssertLessThanOrEqual(gridFrame.maxY, keyQ.minY + 1)
            XCTAssertGreaterThanOrEqual(gridFrame.maxY, keyQ.minY - 22)
        }
        XCTAssertEqual(metadata(app.otherElements["viewerState"])["fill"] as? Bool, true)
    }

    private func expectDirectEntrance() {
        XCTAssertTrue(grid.waitForExistence(timeout: 3), "A single connection tap should immediately enter the dark radial pulse grid")
        expectFullBleedUpperHalfAndFillState()
        let visibleInk = NSPredicate { _, _ in self.hasVisibleInk() }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visibleInk, object: nil)], timeout: 2),
                       .completed, "The upper screen should show the dark radial pulse lattice while the handshake is pending")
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

    private func expectDarkLiquidGlassBackdrop(_ screenshot: XCUIScreenshot) {
        let pixels = samplePixels(screenshot)
        XCTAssertFalse(pixels.isEmpty)
        guard !pixels.isEmpty else { return }
        // Sample the outer wallpaper margin / glass edge outside keycaps and grid paper.
        for (x, y) in [(2, 213), (253, 213), (2, 250)] {
            let matches = ((y - 2)...(y + 2)).filter { row in
                let start = (row * 256 + x) * 4
                let r = Int(pixels[start]), g = Int(pixels[start + 1]), b = Int(pixels[start + 2])
                let notLightPaper = !(abs(r - 245) <= 2 && abs(g - 245) <= 2 && abs(b - 245) <= 2)
                return notLightPaper && max(r, g, b) < 220
            }
            XCTAssertGreaterThanOrEqual(matches.count, 3, "Expected dark Liquid Glass wallpaper/panel backdrop at (\(x), \(y))")
        }
    }

    private func hasVisibleInk() -> Bool {
        guard grid.exists else { return false }
        let pixels = samplePixels(grid.screenshot())
        guard !pixels.isEmpty else { return false }
        let total = pixels.count / 4
        var darkBase = 0
        var luminous = 0
        var paper = 0
        var minLum = 255
        var maxLum = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            if r < 110 && g < 110 && b < 110 { darkBase += 1 }
            if min(r, g, b) >= 242 && max(r, g, b) <= 248 { paper += 1 }
            let lum = (299 * r + 587 * g + 114 * b) / 1000
            if max(r, g, b) >= 40 { luminous += 1 }
            if lum < minLum { minLum = lum }
            if lum > maxLum { maxLum = lum }
        }
        return darkBase > total * 55 / 100
            && paper < total / 10
            && luminous >= 600
            && (maxLum - minLum) >= 35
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
        XCTAssertTrue(app.switches["点击输入框自动切回键盘"].exists)
        navigation.buttons["Done"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
        XCTAssertFalse(app.buttons["miniPadInputMode"].exists)
    }

    #if targetEnvironment(simulator)
    private func expectInputAreaBetweenDockAndShortcuts(verifyDockToggle: Bool = true) {
        expectCompactControlBars(verifyDockToggle: verifyDockToggle)
        let isPortrait = app.frame.height >= app.frame.width
        let mode = app.buttons["miniPadInputMode"]
        let keyQ = app.buttons["miniPadKey-q"]
        let space = app.buttons["miniPadKey-Space"]
        if grid.exists {
            XCTAssertLessThanOrEqual(grid.frame.maxY, keyQ.frame.minY + 1)
            XCTAssertGreaterThanOrEqual(grid.frame.maxY, keyQ.frame.minY - 22)
        }
        XCTAssertGreaterThanOrEqual(mode.frame.minY, space.frame.maxY - 2)
        XCTAssertGreaterThanOrEqual(dockToggle.frame.minY, space.frame.maxY - 2)
        if isPortrait {
            expectNativeKeyFrames()
        }

        mode.tap()
        let trackpad = app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch
        XCTAssertTrue(trackpad.waitForExistence(timeout: 2))
        if grid.exists {
            XCTAssertGreaterThanOrEqual(trackpad.frame.minY, grid.frame.maxY - 2)
        }
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, mode.frame.minY + 2)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, dockToggle.frame.minY + 2)
    }

    func testUnreachableReviewMacReturnsToStart() throws {
        // Use only the reserved .invalid test destination in an isolated simulator build.
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        let startShot = XCUIScreen.main.screenshot()
        let start = XCTAttachment(screenshot: startShot)
        start.name = "Mini Pad start"
        start.lifetime = .keepAlways
        add(start)
        card.tap()
        expectDirectEntrance()
        XCTAssertTrue(app.buttons["miniPadKey-q"].exists)
        let pendingShot = XCUIScreen.main.screenshot()
        expectDarkLiquidGlassBackdrop(pendingShot)
        let pending = XCTAttachment(screenshot: pendingShot)
        pending.name = "Mini Pad keyboard and connection grid"
        pending.lifetime = .keepAlways
        add(pending)
        expectInputAreaBetweenDockAndShortcuts(verifyDockToggle: false)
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
        expectFullBleedUpperHalfAndFillState()
        let shot = XCUIScreen.main.screenshot()
        let landscapeShot = XCTAttachment(screenshot: shot)
        landscapeShot.name = "Mini Pad landscape"
        landscapeShot.lifetime = .keepAlways
        add(landscapeShot)
        expectDarkLiquidGlassBackdrop(shot)
        expectInputAreaBetweenDockAndShortcuts(verifyDockToggle: false)
    }

    func testSettingsConnectImmediatelyEntersInk() throws {
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        settings.tap()
        app.buttons["Connect"].tap()
        expectDirectEntrance()
        XCTAssertTrue(app.buttons["miniPadKey-q"].exists)
        expectCompactControlBars(verifyDockToggle: true)
    }

    func testTopToolbarAndPanelCollapseRoundTrip() throws {
        try XCTSkipUnless(card.label.contains("mini-pad-review.invalid"), "Requires the offline simulator profile")
        card.tap()
        expectDirectEntrance()

        let topHandle = app.buttons["miniPadTopBarHandle"]
        let topToolbar = app.otherElements["miniPadTopToolbar"]
        XCTAssertTrue(topHandle.waitForExistence(timeout: 2))
        topHandle.tap()
        XCTAssertTrue(topToolbar.waitForExistence(timeout: 2))
        for topID in ["miniPadTopVoice", "miniPadTopTrackpad", "miniPadTopKeyboard", "miniPadTopPaste", "miniPadMore"] {
            let button = app.buttons[topID]
            XCTAssertTrue(button.exists && button.isHittable, "Expected top bar icon \(topID)")
        }
        let topExpandedShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        topExpandedShot.name = "Mini Pad top toolbar expanded portrait"
        topExpandedShot.lifetime = .keepAlways
        add(topExpandedShot)

        grid.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(topToolbar.waitForNonExistence(timeout: 2))
        XCTAssertTrue(topHandle.waitForExistence(timeout: 2))

        app.buttons["miniPadCollapsePanel"].tap()
        XCTAssertTrue(app.buttons["miniPadKey-q"].waitForNonExistence(timeout: 2))
        XCTAssertFalse(bottomToolbar.exists)
        let collapsedShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        collapsedShot.name = "Mini Pad collapsed with top handle"
        collapsedShot.lifetime = .keepAlways
        add(collapsedShot)

        XCTAssertTrue(topHandle.isHittable)
        topHandle.tap()
        XCTAssertTrue(app.buttons["miniPadTopKeyboard"].waitForExistence(timeout: 2))
        app.buttons["miniPadTopKeyboard"].tap()
        XCTAssertTrue(app.buttons["miniPadKey-q"].waitForExistence(timeout: 2))
        XCTAssertTrue(bottomToolbar.waitForExistence(timeout: 2))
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
        let collapse = app.buttons["miniPadCollapsePanel"]
        let key = app.buttons["miniPadKey-q"]
        let rightmostKey = app.buttons["miniPadKey-p"]
        let space = app.buttons["miniPadKey-Space"]
        let shortcuts = shortcutNames.map {
            app.buttons["miniPadShortcut-" + $0]
        }
        let trackpad = app.descendants(matching: .any).matching(identifier: "miniPadTrackpad").firstMatch
        expectCompactControlBars()
        XCTAssertTrue(mode.isHittable)
        if app.frame.height >= app.frame.width {
            expectNativeKeyFrames()
        }
        XCTAssertTrue(key.isHittable)
        XCTAssertTrue(space.isHittable)
        XCTAssertTrue(collapse.isHittable)
        XCTAssertTrue(dockToggle.isHittable)
        XCTAssertFalse(trackpad.exists)
        var previousRight = app.frame.minX
        for (name, control) in zip(shortcutNames, shortcuts) {
            if !control.exists || !control.isHittable {
                let available = NSPredicate { _, _ in control.exists && control.isHittable }
                let wait = XCTNSPredicateExpectation(predicate: available, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 3), .completed,
                               "Shortcut \(name): exists=\(control.exists) enabled=\(control.exists && control.isEnabled) frame=\(control.exists ? control.frame : .null) app=\(app.frame)")
            }
            XCTAssertGreaterThanOrEqual(control.frame.minX, previousRight - 1)
            XCTAssertGreaterThanOrEqual(control.frame.minY, space.frame.maxY - 2)
            XCTAssertLessThanOrEqual(control.frame.maxX, mode.frame.minX + 2)
            previousRight = control.frame.maxX
        }
        let shell = app.frame
        let firstShortcut = shortcuts[0].frame
        let modeFrame = mode.frame
        XCTAssertGreaterThan(modeFrame.midY, shell.minY + shell.height * 0.70)
        XCTAssertEqual(key.frame.minX - shell.minX, shell.maxX - rightmostKey.frame.maxX, accuracy: 2)
        XCTAssertGreaterThanOrEqual(modeFrame.minY, space.frame.maxY - 2)

        mode.tap()
        XCTAssertTrue(trackpad.waitForExistence(timeout: 5))
        XCTAssertTrue(trackpad.isHittable)
        XCTAssertFalse(key.exists)
        XCTAssertGreaterThan(trackpad.frame.width, shell.width * 0.88)
        XCTAssertGreaterThan(trackpad.frame.height, shell.height * 0.12)
        XCTAssertEqual(trackpad.frame.midX, shell.midX, accuracy: 2)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, modeFrame.minY + 2)
        XCTAssertLessThanOrEqual(trackpad.frame.maxY, dockToggle.frame.minY + 2)
        XCTAssertEqual(mode.frame.midX, modeFrame.midX, accuracy: 1)
        XCTAssertEqual(mode.frame.midY, modeFrame.midY, accuracy: 1)
        XCTAssertEqual(shortcuts[0].frame, firstShortcut)

        collapse.tap()
        let topHandle = app.buttons["miniPadTopBarHandle"]
        XCTAssertTrue(key.waitForNonExistence(timeout: 3))
        XCTAssertTrue(topHandle.waitForExistence(timeout: 5))
        XCTAssertTrue(topHandle.isHittable)
        XCTAssertFalse(trackpad.exists)

        topHandle.tap()
        let more = app.buttons["miniPadMore"]
        XCTAssertTrue(more.waitForExistence(timeout: 3))
        more.tap()
        let sessionPanel = app.descendants(matching: .any).matching(identifier: "miniPadSessionPanel").firstMatch
        XCTAssertTrue(sessionPanel.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        let navigation = app.navigationBars["Settings"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 5))
        navigation.buttons["Done"].tap()
        if app.buttons["miniPadSessionDone"].waitForExistence(timeout: 2) {
            app.buttons["miniPadSessionDone"].tap()
        }

        XCTAssertTrue(topHandle.waitForExistence(timeout: 5))
        topHandle.tap()
        let topKeyboard = app.buttons["miniPadTopKeyboard"]
        XCTAssertTrue(topKeyboard.waitForExistence(timeout: 3))
        topKeyboard.tap()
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
            return snapshot["ready"] as? Bool == true
                && snapshot["controllable"] as? Bool == true && (snapshot["displayEnqueued"] as? Int ?? 0) >= 2
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: nil)], timeout: 35),
                       .completed, "Expected fresh decoded/presented source frames and an active control lease")
        XCTAssertEqual(metadata(state)["displayFailures"] as? Int, 0)
        XCTAssertEqual(metadata(state)["fill"] as? Bool, true)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: grid)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed,
                       "The grid must reveal the live stream after ready")
        XCTAssertFalse(card.exists)
        verifyInputModesAndDockSettings()
        // Change only local controls and disconnect gracefully without locking the Mac.
        app.buttons["miniPadCollapsePanel"].tap()
        let topHandle = app.buttons["miniPadTopBarHandle"]
        XCTAssertTrue(topHandle.waitForExistence(timeout: 5))
        topHandle.tap()
        let more = app.buttons["miniPadMore"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let disconnect = app.buttons["miniPadDisconnect"]
        XCTAssertTrue(disconnect.waitForExistence(timeout: 5))
        disconnect.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(metadata(state)["running"] as? Bool, false)
        #endif
    }

}
