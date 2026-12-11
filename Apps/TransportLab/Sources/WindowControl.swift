import Foundation
import CoreGraphics

struct WindowInput: Codable {
    var lease: String
    var sequence: Int
    var kind: String
    var x: Double? = nil
    var y: Double? = nil
    var dx: Double? = nil
    var dy: Double? = nil
    var text: String? = nil
    var focus: String? = nil
    var key: String? = nil
    var modifiers: [String]? = nil
    var processID: Int32? = nil
    var windowNumber: UInt32? = nil
    static let dragKinds: Set<String> = ["dragBegin", "dragMove", "dragEnd", "dragCancel"]
    static let miniPadKinds = dragKinds.union(["systemShortcut", "activateApp"])
    static let specialCodes: [String: UInt16] = [
        "return":36, "escape":53, "backspace":51, "tab":48, "left":123, "right":124, "down":125,
        "up":126, "home":115, "end":119, "deleteForward":117, "pageUp":116, "pageDown":121,
        "F1":122, "F2":120, "F3":99, "F4":118, "F5":96, "F6":97, "F7":98, "F8":100,
        "F9":101, "F10":109, "F11":103, "F12":111
    ]
    // macOS ANSI virtual key codes for modifier chords delivered to the selected process.
    static let shortcutCodes: [String: UInt16] = [
        "a":0, "s":1, "d":2, "f":3, "h":4, "g":5, "z":6, "x":7, "c":8, "v":9,
        "b":11, "q":12, "w":13, "e":14, "r":15, "y":16, "t":17, "1":18, "2":19,
        "3":20, "4":21, "6":22, "5":23, "=":24, "9":25, "7":26, "-":27, "8":28,
        "0":29, "]":30, "o":31, "u":32, "[":33, "i":34, "p":35, "l":37, "j":38,
        "'":39, "k":40, ";":41, ",":43, "/":44, "n":45, "m":46, ".":47, " ":49, "\\":42, "`":50
    ]
    func valid(width: Double, height: Double) -> Bool {
        guard sequence > 0, !lease.isEmpty else { return false }
        switch kind {
        case "click", "secondary", "scroll", "dragBegin", "dragMove", "dragEnd":
            guard let x,let y,x.isFinite,y.isFinite,x >= 0,y >= 0,x < width,y < height else { return false }
            if kind == "scroll" { return dx?.isFinite == true && dy?.isFinite == true && abs(dx!) <= 1000 && abs(dy!) <= 1000 }
            return true
        case "focus", "dragCancel": return true
        case "systemShortcut": return key == "spotlight" || key == "inputSource"
        case "activateApp": return (processID.map { $0 > 0 } ?? false) || (key.map { !$0.isEmpty && $0.count <= 256 } ?? false)
        case "insertText": return text.map { !$0.isEmpty && $0.utf16.count <= 4000 && !$0.contains("\0") } == true && focus != nil
        case "key":
            let flags = modifiers ?? []
            guard flags.count <= 5, flags.allSatisfy({ ["cmd","shift","opt","ctrl","caps"].contains($0) }) else { return false }
            return Self.specialCodes[key ?? ""] != nil || Self.shortcutCodes[key ?? ""] != nil
        default: return false
        }
    }
}

struct WindowControlState: Codable {
    var focus: String?
    var textInputActive: Bool? = nil
}

/// Tracks multi-click state across successive pointer clicks on the host.
struct HostClickStateTracker {
    private var lastTime: TimeInterval?
    private var lastPoint: CGPoint?
    private var lastRight = false
    private(set) var count: Int = 0

    mutating func nextClick(
        at point: CGPoint,
        right: Bool,
        time: TimeInterval,
        interval: TimeInterval = 0.5,
        maxDistance: CGFloat = 8
    ) -> Int {
        if right == lastRight,
           let prev = lastTime,
           let prevPt = lastPoint,
           time >= prev,
           time - prev <= interval,
           hypot(point.x - prevPt.x, point.y - prevPt.y) <= maxDistance {
            count = min(count + 1, 3)
        } else {
            count = 1
        }
        lastTime = time
        lastPoint = point
        lastRight = right
        return count
    }

    mutating func reset() {
        lastTime = nil
        lastPoint = nil
        count = 0
    }
}

#if os(macOS)
import AppKit
import ApplicationServices
import CryptoKit

@MainActor final class HostCursorTracker {
    private var lastSentID: String?
    private var cachedIDs: Set<String> = []

    nonisolated init() {}

    func reset() {
        lastSentID = nil
        cachedIDs.removeAll()
    }

    func nextUpdate() -> RemoteCursorShape? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let image = cursor.image
        let size = image.size
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 2, size.height >= 2,
              size.width <= 128, size.height <= 128 else { return nil }

        let w = min(128, max(2, Int((size.width * 2).rounded())))
        let h = min(128, max(2, Int((size.height * 2).rounded())))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]),
              !png.isEmpty, png.count <= 32 * 1024 else { return nil }

        var hashInput = png
        hashInput.append(contentsOf: String(format: "%.1f,%.1f,%.1f,%.1f", size.width, size.height, cursor.hotSpot.x, cursor.hotSpot.y).utf8)
        let id = SHA256.hash(data: hashInput).prefix(8).map { String(format: "%02x", $0) }.joined()
        if id == lastSentID {
            return nil
        }
        lastSentID = id
        if cachedIDs.contains(id) {
            return RemoteCursorShape(
                id: id,
                widthPoints: size.width,
                heightPoints: size.height,
                hotSpotX: cursor.hotSpot.x,
                hotSpotY: cursor.hotSpot.y,
                pngData: nil
            )
        }
        if cachedIDs.count >= 64 {
            cachedIDs.removeAll()
        }
        cachedIDs.insert(id)
        return RemoteCursorShape(
            id: id,
            widthPoints: size.width,
            heightPoints: size.height,
            hotSpotX: cursor.hotSpot.x,
            hotSpotY: cursor.hotSpot.y,
            pngData: png
        )
    }
}

private extension WindowInput {
    func postSystemShortcut() throws {
        let flags: CGEventFlags
        switch key {
        case "spotlight": flags = .maskCommand
        case "inputSource": flags = .maskControl
        default: throw LabError.message("Unknown system shortcut")
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false) else {
            throw LabError.message("Cannot create system shortcut")
        }
        for event in [down, up] {
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    func postKey(to pid: pid_t? = nil) throws {
        guard let key, let code = Self.specialCodes[key] ?? Self.shortcutCodes[key],
              let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { throw LabError.message("无效按键") }
        let masks: [String: CGEventFlags] = ["shift": .maskShift, "cmd": .maskCommand, "ctrl": .maskControl, "opt": .maskAlternate, "caps": .maskAlphaShift]
        let flags = (modifiers ?? []).compactMap { masks[$0] }.reduce(CGEventFlags()) { $0.union($1) }
        for event in [down, up] {
            event.flags = flags
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
    }
}

@MainActor private struct HostTextInput {
    let pid: pid_t?
    let validate: () throws -> Void

    private func post(_ event: CGEvent) {
        if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
    }

    private func key(_ code:CGKeyCode,flags:CGEventFlags = []) throws {
        try validate()
        for down in [true,false] {
            guard let event=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down) else { throw LabError.message("无法创建按键") }
            event.flags=flags;post(event)
        }
    }
    private func unicode(_ text:String) async throws {
        let units=Array(text.utf16);var start=0
        while start < units.count {
            try validate()
            var end=min(start+20,units.count)
            if end < units.count,(0xD800...0xDBFF).contains(units[end-1]) { end -= 1 }
            let chunk=Array(units[start..<end])
            for down in [true,false] {
                guard let event=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:down) else { throw LabError.message("无法创建文字输入") }
                event.flags=[]
                chunk.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength:chunk.count,unicodeString:$0.baseAddress!) }
                post(event)
            }
            start=end;try await Task.sleep(for:.milliseconds(10))
        }
    }
    func insertText(_ text:String) async throws {
        var pending=""
        for character in text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n") {
            if character == "\n" || character == "\t" {
                if !pending.isEmpty { try await unicode(pending);pending="" }
                try key(character == "\n" ? 36:48)
            } else { pending.append(character) }
        }
        if !pending.isEmpty { try await unicode(pending) }
    }
}

/// A drag owns a single mouse-down. Every cancellation path releases at the last accepted point.
final class HostPointerDrag {
    private var point: CGPoint?
    private var expiry: DispatchWorkItem?
    private let post: (CGEventType, CGPoint) throws -> Void

    init(post: @escaping (CGEventType, CGPoint) throws -> Void = { type, point in
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else {
            throw LabError.message("Cannot create drag event")
        }
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
        event.post(tap: .cghidEventTap)
    }) { self.post = post }

    func handle(_ kind: String, at next: CGPoint) throws {
        if kind == "dragBegin" {
            cancel()
            try post(.leftMouseDown, next)
        } else {
            guard let point else { throw LabError.message("Drag has ended") }
            if point != next { try post(.leftMouseDragged, next) }
        }
        point = next
        if kind == "dragEnd" { cancel(); return }
        expiry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.cancel() }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        guard let point else { return }
        self.point = nil
        try? post(.leftMouseUp, point)
    }
}

/// Session-scoped use of the system Dock's auto-hide setting, without relaunching the Dock.
final class MiniPadDockVisibility {
    private let read: () -> Bool?
    private let write: (Bool) -> Void
    private var entered = false
    private var changedBySession = false

    init(read: @escaping () -> Bool?, write: @escaping (Bool) -> Void) {
        self.read = read
        self.write = write
    }

    convenience init() {
        // The native test Host loads these optional HIServices functions at runtime.
        let framework = CFBundleGetBundleWithIdentifier("com.apple.HIServices" as CFString)
        let getter = framework.flatMap { CFBundleGetFunctionPointerForName($0, "CoreDockGetAutoHideEnabled" as CFString) }
        let setter = framework.flatMap { CFBundleGetFunctionPointerForName($0, "CoreDockSetAutoHideEnabled" as CFString) }
        self.init(read: {
            guard let getter, setter != nil else { return nil }
            return unsafeBitCast(getter, to: (@convention(c) () -> UInt8).self)() != 0
        }, write: { value in
            if let setter { unsafeBitCast(setter, to: (@convention(c) (UInt8) -> Void).self)(value ? 1 : 0) }
        })
    }

    func enter() throws {
        guard !entered else { return }
        guard let hidden = read() else { throw LabError.message("Dock auto-hide is unavailable on this Mac") }
        entered = true
        if !hidden {
            write(true)
            changedBySession = true
        }
    }

    func restore() {
        entered = false
        guard changedBySession else { return }
        changedBySession = false
        if read() == true { write(false) }
    }
}

/// Input for an explicitly selected display. Pointer coordinates are in display points.
final class HostDisplayPointer {
    let lease = UUID().uuidString
    let display: RemoteWindow
    private let drag = HostPointerDrag()
    private let dock = MiniPadDockVisibility()
    private var clickTracker = HostClickStateTracker()
    private var active = true
    private var processing = false
    private var lastSequence = 0
    private var desktopFocusToken = UUID().uuidString
    var currentState: WindowControlState {
        WindowControlState(focus: active && !desktopFocusToken.isEmpty ? desktopFocusToken : nil)
    }

    init(_ display: RemoteWindow) throws {
        guard display.displayID != nil, AXIsProcessTrusted() else { throw LabError.message("桌面指针需要辅助功能权限") }
        self.display = display
    }

    func setMiniPadActive(_ enabled: Bool) throws {
        if enabled {
            guard active, display.displayID == CGMainDisplayID(), AXIsProcessTrusted() else {
                throw LabError.message("Desktop control has ended")
            }
            try dock.enter()
        } else { dock.restore() }
    }

    func invalidate() {
        active = false
        desktopFocusToken = ""
        clickTracker.reset()
        drag.cancel()
        dock.restore()
    }

    @MainActor func dispatchHover(x: Double, y: Double) {
        guard active, let id = display.displayID, id == CGMainDisplayID(), CGDisplayIsActive(id) != 0,
              AXIsProcessTrusted(), x.isFinite, y.isFinite, x >= 0, y >= 0,
              x < display.widthPoints, y < display.heightPoints else { return }
        let frame = CGDisplayBounds(id)
        guard frame.size == CGSize(width: display.widthPoints, height: display.heightPoints) else { return }
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: CGPoint(x: frame.minX + x, y: frame.minY + y),
            mouseButton: .left
        ) else { return }
        event.flags = []
        event.post(tap: .cghidEventTap)
    }

    @MainActor func dispatch(_ input: WindowInput) async throws -> WindowControlState {
        guard active, !processing, let id = display.displayID, id == CGMainDisplayID(), CGDisplayIsActive(id) != 0,
              AXIsProcessTrusted(), input.lease == lease, input.sequence > lastSequence,
              input.valid(width: display.widthPoints, height: display.heightPoints) else { throw LabError.message("桌面输入目标已失效") }
        let frame = CGDisplayBounds(id)
        guard frame.size == CGSize(width: display.widthPoints, height: display.heightPoints) else {
            drag.cancel()
            throw LabError.message("桌面尺寸已变化，请重新选择")
        }
        lastSequence = input.sequence
        processing = true
        defer { processing = false }
        if !WindowInput.dragKinds.contains(input.kind) { drag.cancel() }
        if input.kind == "dragCancel" { drag.cancel(); return currentState }
        if input.kind == "systemShortcut" { try input.postSystemShortcut(); return currentState }
        if input.kind == "activateApp" {
            let targetApp = input.processID
                .flatMap { $0 > 0 ? NSRunningApplication(processIdentifier: $0) : nil }
                .flatMap { $0.isTerminated ? nil : $0 }
                ?? input.key.flatMap { id in
                    NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated })
                }
            let appURL = targetApp?.bundleURL ?? input.key.flatMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }
            if targetApp?.isHidden == true { targetApp?.unhide() }
            if let appURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.hidesOthers = false
                _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }
            let resolvedApp = targetApp ?? input.key.flatMap { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated })
            }
            if let resolvedApp {
                if appURL == nil || !resolvedApp.isActive {
                    _ = resolvedApp.activate()
                }
                let axApp = AXUIElementCreateApplication(resolvedApp.processIdentifier)
                AXUIElementSetMessagingTimeout(axApp, 0.5)
                AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                func axWindow(_ attribute: String) -> AXUIElement? {
                    guard let ref = HostWindowControl.attribute(axApp, attribute),
                          CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
                    return (ref as! AXUIElement)
                }
                let windows = HostWindowControl.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
                let targetWindow = axWindow(kAXFocusedWindowAttribute)
                    ?? axWindow(kAXMainWindowAttribute)
                    ?? windows.first(where: { (HostWindowControl.attribute($0, kAXMinimizedAttribute) as? Bool) != true })
                    ?? windows.first
                if let targetWindow {
                    if (HostWindowControl.attribute(targetWindow, kAXMinimizedAttribute) as? Bool) == true {
                        AXUIElementSetAttributeValue(targetWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    }
                    AXUIElementPerformAction(targetWindow, kAXRaiseAction as CFString)
                }
            }
            return currentState
        }
        if ["focus", "key", "insertText"].contains(input.kind) {
            if input.kind == "focus" {
                return currentState
            }
            if input.kind == "key" {
                try input.postKey(to: nil)
            } else if let text = input.text {
                try await HostTextInput(pid: nil) {
                    guard self.active, AXIsProcessTrusted(), self.display.displayID == CGMainDisplayID() else {
                        throw LabError.message("桌面输入会话已停止")
                    }
                }.insertText(text)
            }
            return currentState
        }
        guard let x = input.x, let y = input.y else { throw LabError.message("桌面坐标无效") }
        let point = CGPoint(x: frame.minX + x, y: frame.minY + y)
        switch input.kind {
        case "dragBegin", "dragMove", "dragEnd":
            if input.kind == "dragBegin" { clickTracker.reset() }
            do { try drag.handle(input.kind, at: point) }
            catch { drag.cancel(); throw error }
        case "click", "secondary":
            let right = input.kind == "secondary"
            let button: CGMouseButton = right ? .right : .left
            let clickCount = clickTracker.nextClick(
                at: point,
                right: right,
                time: ProcessInfo.processInfo.systemUptime,
                interval: max(0.35, NSEvent.doubleClickInterval)
            )
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: button) {
                move.flags = []
                move.post(tap: .cghidEventTap)
            }
            guard let down = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown, mouseCursorPosition: point, mouseButton: button),
                  let up = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp, mouseCursorPosition: point, mouseButton: button) else { throw LabError.message("无法创建桌面点击") }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
                event.post(tap: .cghidEventTap)
            }
            if !right {
                try? await Task.sleep(for: .milliseconds(30))
                let isTextInput = isEditableTextInput(at: point)
                return WindowControlState(focus: currentState.focus, textInputActive: isTextInput)
            }
        case "scroll":
            guard let dx = input.dx, let dy = input.dy,
                  let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
            else { throw LabError.message("无法创建桌面滚动") }
            event.location = point
            event.post(tap: .cghidEventTap)
        default: throw LabError.message("不支持的桌面输入")
        }
        return currentState
    }

    @MainActor private func isEditableTextInput(at point: CGPoint) -> Bool {
        func isEditable(_ element: AXUIElement, depth: Int = 0) -> Bool {
            if (HostWindowControl.attribute(element, kAXEnabledAttribute) as? Bool) == false {
                return false
            }
            let role = HostWindowControl.attribute(element, kAXRoleAttribute) as? String ?? ""
            let subrole = HostWindowControl.attribute(element, kAXSubroleAttribute) as? String ?? ""
            if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) ||
               ["AXSearchField", "AXSecureTextField"].contains(subrole) {
                return true
            }
            if (HostWindowControl.attribute(element, "AXEditable") as? Bool) == true {
                return true
            }
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue,
               HostWindowControl.attribute(element, kAXSelectedTextRangeAttribute) != nil {
                return true
            }
            if depth < 2, ["AXStaticText", "AXGroup", "AXWebArea"].contains(role),
               let parentRef = HostWindowControl.attribute(element, kAXParentAttribute),
               CFGetTypeID(parentRef) == AXUIElementGetTypeID() {
                return isEditable(parentRef as! AXUIElement, depth: depth + 1)
            }
            return false
        }

        let systemWide = AXUIElementCreateSystemWide()
        if let ref = HostWindowControl.attribute(systemWide, kAXFocusedUIElementAttribute),
           CFGetTypeID(ref) == AXUIElementGetTypeID(),
           isEditable(ref as! AXUIElement) {
            return true
        }
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &hit) == .success,
           let hit, isEditable(hit) {
            return true
        }
        return false
    }
}

/// Input is tied to a single selected window and its control lease.
final class HostWindowControl {
    let lease = UUID().uuidString
    let target: RemoteWindow
    private let application: AXUIElement
    private var window: AXUIElement
    private var active = true
    private var sequence = 0
    private var pending: [(String,WindowInput,TimeInterval,(WindowControlState?,String?)->Void)] = []
    private var processing = false
    private var receipts: [String:(WindowControlState?,String?)] = [:]
    private var focusState: WindowControlState?
    private let drag = HostPointerDrag()
    private var clickTracker = HostClickStateTracker()
    private var buttonPoint: CGPoint?
    private var button: CGMouseButton = .left
    private var buttonClickState: Int64 = 1

    init(target: RemoteWindow) throws {
        precondition(Thread.isMainThread)
        guard AXIsProcessTrusted() else { throw LabError.message("测试 Host 未获辅助功能权限，暂时只能观看") }
        self.target=target;application=AXUIElementCreateApplication(target.processID)
        AXUIElementSetMessagingTimeout(application,0.3)
        let frame=try Self.cgFrame(target)
        let windows=Self.attribute(application,kAXWindowsAttribute) as? [AXUIElement] ?? []
        let matches=windows.filter {
            guard let r=Self.rect($0) else { return false }
            return WindowTitleIdentity.matches(Self.attribute($0,kAXTitleAttribute) as? String ?? "",captureTitle:target.title,application:target.application) &&
                abs(r.minX-frame.minX)<2 && abs(r.minY-frame.minY)<2 && abs(r.width-frame.width)<2 && abs(r.height-frame.height)<2
        }
        guard matches.count == 1 else { throw LabError.message("无法确认输入目标窗口") }
        window=matches[0]
    }
    func invalidate() {
        precondition(Thread.isMainThread)
        active=false;clickTracker.reset();drag.cancel();releaseButton();focusState=nil
        let old=pending;pending=[]
        old.forEach { $0.3(nil,"窗口已切换，输入已取消") }
    }
    func enqueue(id: String,input: WindowInput,reply: @escaping (WindowControlState?,String?)->Void) {
        precondition(Thread.isMainThread)
        if let receipt=receipts[id] { reply(receipt.0,receipt.1);return }
        guard active,input.lease == lease,input.sequence > sequence,input.valid(width:target.widthPoints,height:target.heightPoints) else {
            reply(nil,"输入目标或序号已失效，请重新选择窗口");return
        }
        sequence=input.sequence
        guard pending.count < 32 else { reply(nil,"输入过快，已取消过期操作");return }
        receipts[id]=(nil,"输入正在处理，请勿重复发送")
        pending.append((id,input,ProcessInfo.processInfo.systemUptime,reply))
        guard !processing else { return };processing=true
        Task { @MainActor [weak self] in
            guard let self else { return }
            while !self.pending.isEmpty {
                let item=self.pending.removeFirst()
                var state:WindowControlState?,failure:String?
                do {
                    guard self.active,ProcessInfo.processInfo.systemUptime-item.2 < 0.8 else { throw LabError.message("输入已过期，请重试") }
                    // Reserve the ID before executing: a failed partial text edit must not replay.
                    self.receipts[item.0]=(nil,"此输入已执行或结果不确定，请检查窗口")
                    state=try await self.execute(item.1)
                } catch { self.drag.cancel();self.releaseButton();failure=error.localizedDescription }
                self.receipts[item.0]=(state,failure)
                if self.receipts.count > 256 { self.receipts.removeValue(forKey:self.receipts.keys.first!) }
                item.3(state,failure)
            }
            self.processing=false
        }
    }
    fileprivate static func attribute(_ element:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else { return nil };return value
    }
    fileprivate static func rect(_ element:AXUIElement)->CGRect? {
        guard let p=attribute(element,kAXPositionAttribute),let s=attribute(element,kAXSizeAttribute),
            CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else { return nil }
        var point=CGPoint.zero,size=CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&point),AXValueGetValue(s as! AXValue,.cgSize,&size) else { return nil }
        return CGRect(origin:point,size:size)
    }
    private static func cgFrame(_ target:RemoteWindow) throws -> CGRect {
        guard let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,target.number) as? [[String:Any]])?.first,
            info[kCGWindowOwnerPID as String] as? Int32 == target.processID,
            let bounds=info[kCGWindowBounds as String] as? NSDictionary,
            let rect=CGRect(dictionaryRepresentation:bounds) else { throw LabError.message("输入窗口已关闭") }
        return rect
    }
    private func validate(focused: Bool = true) throws -> CGRect {
        guard active,AXIsProcessTrusted() else { throw LabError.message("输入会话已停止") }
        let frame=try Self.cgFrame(target)
        guard abs(frame.width-target.widthPoints)<1,abs(frame.height-target.heightPoints)<1,
            let windows=Self.attribute(application,kAXWindowsAttribute) as? [AXUIElement],windows.contains(where:{CFEqual($0,window)}),
            let ax=Self.rect(window),abs(ax.minX-frame.minX)<2,abs(ax.minY-frame.minY)<2,
            abs(ax.width-frame.width)<2,abs(ax.height-frame.height)<2 else { throw LabError.message("窗口尺寸已改变，请重新选择后操作") }
        if focused {
            guard Self.attribute(application,kAXFrontmostAttribute) as? Bool == true,
                let current=Self.attribute(application,kAXFocusedWindowAttribute),CFEqual(current,window) else {
                throw LabError.message("窗口焦点已改变，输入已暂停")
            }
        }
        return frame
    }
    @MainActor private func focus() async throws {
        _=try validate(focused:false)
        // AX can report a focused window before WindowServer finishes raising it.
        // Explicit remote focus must raise the selected window even in that state.
        AXUIElementSetAttributeValue(application,kAXFrontmostAttribute as CFString,kCFBooleanTrue)
        NSRunningApplication(processIdentifier:target.processID)?.activate(options:[.activateIgnoringOtherApps])
        AXUIElementPerformAction(window,kAXRaiseAction as CFString)
        for _ in 0..<20 {
            let frame=try validate(focused:false)
            let center=CGPoint(x:frame.midX,y:frame.midY)
            let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
            let top=windows.first { info in
                guard (info[kCGWindowLayer as String] as? Int) == 0,
                      (info[kCGWindowAlpha as String] as? Double ?? 1)>0,
                      let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                      let rect=CGRect(dictionaryRepresentation:bounds) else { return false }
                return rect.contains(center)
            }
            if top?[kCGWindowNumber as String] as? UInt32 == target.number {
                _=try validate();return
            }
            try await Task.sleep(for:.milliseconds(30))
        }
        NSLog("KKRemote input focus failed target=%u process=%d front=%d",target.number,target.processID,NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
        throw LabError.message("目标窗口未能置前，请关闭遮挡界面后重试")
    }
    private func mouse(_ type:CGEventType,point:CGPoint,button:CGMouseButton,clickState:Int64 = 1) throws {
        _=try validate()
        guard let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:button) else { throw LabError.message("无法创建点击事件") }
        event.flags=[];event.setIntegerValueField(.mouseEventClickState,value:clickState)
        try requireUncovered(point)
        event.post(tap:.cghidEventTap)
    }
    private func requireUncovered(_ point:CGPoint) throws {
        guard let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]],
              let top=windows.first(where: { info in
                  guard (info[kCGWindowLayer as String] as? Int) == 0,
                        (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                        let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                        let rect=CGRect(dictionaryRepresentation:bounds) else { return false }
                  return rect.contains(point)
              }),top[kCGWindowNumber as String] as? UInt32 == target.number,
              top[kCGWindowOwnerPID as String] as? Int32 == target.processID else {
            throw LabError.message("目标窗口被遮挡，请移开遮挡窗口后重试")
        }
        // Dock/window-manager adornments can cover the display in CG metadata
        // while remaining hit-test transparent. AX hit testing distinguishes them
        // from a real menu, panel, or another application's interactive overlay.
        var hit:AXUIElement?,pid:pid_t=0
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              let hit,AXUIElementGetPid(hit,&pid) == .success,pid == target.processID else {
            throw LabError.message("点击位置被其他界面占用，请重试")
        }
    }
    private func releaseButton() {
        guard let point=buttonPoint else { return };buttonPoint=nil
        let clickState=buttonClickState;buttonClickState=1
        let type:CGEventType=button == .right ? .rightMouseUp:.leftMouseUp
        let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:button)
        event?.flags=[];event?.setIntegerValueField(.mouseEventClickState,value:clickState);event?.post(tap:.cghidEventTap)
    }
    @MainActor private func click(_ point:CGPoint,right:Bool = false) async throws {
        let clickCount=Int64(clickTracker.nextClick(at:point,right:right,time:ProcessInfo.processInfo.systemUptime,interval:max(0.35,NSEvent.doubleClickInterval)))
        button=right ? .right:.left
        buttonClickState=clickCount
        try mouse(.mouseMoved,point:point,button:button)
        try mouse(right ? .rightMouseDown:.leftMouseDown,point:point,button:button,clickState:clickCount)
        buttonPoint=point
        defer { releaseButton() }
        try await Task.sleep(for:.milliseconds(25))
    }
    private func renewKeyboardFocus() -> WindowControlState {
        let state=WindowControlState(focus:UUID().uuidString)
        focusState=state;return state
    }
    private func validateKeyboardWindow() throws {
        _=try validate(focused:false)
        // postToPid targets this process, not the Mac's globally frontmost app.
        // Keep the exact focused-window check so dialogs/other windows cannot
        // receive characters intended for the captured window.
        guard let current=Self.attribute(application,kAXFocusedWindowAttribute),CFEqual(current,window) else {
            throw LabError.message("应用内焦点窗口已改变，请重新点击窗口")
        }
    }
    private func validateKeyboard(_ input:WindowInput) throws {
        guard let expected=focusState?.focus,input.focus == expected else { throw LabError.message("输入焦点已失效，请重新点击窗口") }
        try validateKeyboardWindow()
    }
    @MainActor private func execute(_ input:WindowInput) async throws -> WindowControlState {
        if !WindowInput.dragKinds.contains(input.kind) { drag.cancel() }
        switch input.kind {
        case "dragCancel":
            drag.cancel()
        case "dragBegin", "dragMove", "dragEnd":
            if input.kind == "dragBegin" { clickTracker.reset(); try await focus() }
            let frame = try validate()
            let point = CGPoint(x: frame.minX + input.x!, y: frame.minY + input.y!)
            try requireUncovered(point)
            try drag.handle(input.kind, at: point)
            if input.kind == "dragEnd" { return renewKeyboardFocus() }
        case "systemShortcut":
            _ = try validate()
            try input.postSystemShortcut()
        case "focus":
            try await focus();return renewKeyboardFocus()
        case "click", "secondary":
            try await focus()
            let frame=try validate()
            try await click(CGPoint(x:frame.minX+input.x!,y:frame.minY+input.y!),right:input.kind == "secondary")
            try await Task.sleep(for:.milliseconds(30))
            return renewKeyboardFocus()
        case "scroll":
            try await focus()
            let frame=try validate()
            guard let event=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:Int32(input.dy!.rounded()),wheel2:Int32(input.dx!.rounded()),wheel3:0) else { throw LabError.message("无法创建滚动事件") }
            event.location=CGPoint(x:frame.minX+input.x!,y:frame.minY+input.y!)
            try requireUncovered(event.location);event.post(tap:.cghidEventTap)
        case "key":
            try validateKeyboard(input)
            try input.postKey(to: target.processID)
        case "insertText":
            try validateKeyboard(input)
            try await HostTextInput(pid: target.processID, validate: validateKeyboardWindow).insertText(input.text!)
        default: throw LabError.message("不支持的输入操作，请更新客户端")
        }
        return focusState ?? WindowControlState()
    }
}
#endif
