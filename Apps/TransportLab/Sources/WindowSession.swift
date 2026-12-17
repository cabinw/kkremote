import Foundation
import CryptoKit

/// Window viewing and optional layout protocol carried by the existing authenticated TLS session.
/// Handles are session/catalog scoped. Input additionally requires an explicit control capability and a fresh lease.
struct RemoteWindow: Codable, Identifiable, Equatable {
    let id: String
    let number: UInt32
    let processID: Int32
    let application: String
    let title: String
    let widthPoints: Double
    let heightPoints: Double
    var displayID: UInt32? = nil
    var applicationID: String? = nil
    var frontmost: Bool? = nil
    var zOrder: Int? = nil
    var dockKey: String { (applicationID?.isEmpty == false ? applicationID : nil) ?? "pid:\(processID)" }
    var label: String { title.isEmpty ? application : "\(application) · \(title)" }
}

struct WindowViewport: Codable, Equatable {
    let width: Double
    let height: Double
    /// Physical pixels per client point; absent on older clients. Never an AX size.
    var displayScale: Double? = nil
    /// Fit the entire physical desktop in the viewer, capped by captured native pixels and the Host preset.
    func desktopCanvas(native: CGSize) -> CGSize? {
        guard isValid else { return nil }
        let scale = displayScale ?? 1
        let fit = min(1, width * scale / native.width, height * scale / native.height)
        return MobileWindowSizing.capturePixels(for: native, pointPixelScale: fit, maximumPixels: native.width * native.height)
    }
    var isValid: Bool {
        width.isFinite && height.isFinite && (200...2000).contains(width) && (150...2000).contains(height) &&
        (displayScale.map { $0.isFinite && (1...3).contains($0) } ?? true)
    }
}

/// One transient, top-down sRGB sample per cell of the selected source.
struct MiniPadPreview: Codable, Equatable {
    static let longestEdge = 32
    let columns: Int
    let rows: Int
    let sourceAspectRatio: Double
    let rgb: Data

    var isValid: Bool {
        (1...Self.longestEdge).contains(columns) && (1...Self.longestEdge).contains(rows) &&
        sourceAspectRatio.isFinite && sourceAspectRatio > 0 && rgb.count == columns * rows * 3
    }

    static func gridSize(for size: CGSize) -> (columns: Int, rows: Int)? {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        return (max(1, Int((size.width / longest * CGFloat(longestEdge)).rounded())),
                max(1, Int((size.height / longest * CGFloat(longestEdge)).rounded())))
    }
}

struct RemoteCursorShape: Codable, Equatable {
    let id: String
    let widthPoints: Double
    let heightPoints: Double
    let hotSpotX: Double
    let hotSpotY: Double
    var pngData: Data? = nil
}

struct WindowMessage: Codable {
    static let version = 1
    var version = Self.version
    var action: String
    var requestID: String
    var windowID: String? = nil
    var windows: [RemoteWindow]? = nil
    var selected: RemoteWindow? = nil
    var mediaSession: String? = nil
    var error: String? = nil
    var viewport: WindowViewport? = nil
    var controlLease: String? = nil
    var input: WindowInput? = nil
    var controlState: WindowControlState? = nil
    var includeDesktop: Bool? = nil
    var includeAppIcons: Bool? = nil
    var appIcons: [String: Data]? = nil
    var includeDockOrder: Bool? = nil
    var dockOrder: [String]? = nil
    var miniPadActive: Bool? = nil
    var wantsMiniPadPreview: Bool? = nil
    var miniPadPreview: MiniPadPreview? = nil
    var wallpaperData: Data? = nil
    var wallpaperChunkIndex: Int? = nil
    var wallpaperChunkCount: Int? = nil
    var wallpaperDigest: String? = nil
    var wallpaperWidth: Int? = nil
    var wallpaperHeight: Int? = nil
    var resumeToken: String? = nil
    var fastResumeTTLSeconds: Int? = nil
    var resumed: Bool? = nil
    var cursor: RemoteCursorShape? = nil
    var pointerX: Double? = nil
    var pointerY: Double? = nil
    var voiceActive: Bool? = nil
    var voiceMicInstalled: Bool? = nil
    var voiceSampleRate: Int? = nil

    func preview(for request: String?, window: String?, media: String?) -> MiniPadPreview? {
        guard action == "miniPadPreview", let request, request == requestID,
              let window, window == windowID, let media, media == mediaSession,
              let miniPadPreview, miniPadPreview.isValid else { return nil }
        return miniPadPreview
    }

    func enqueueInput(in queue: inout [WindowMessage]) {
        // Only coalesce contiguous, unsent moves for one source and control lease.
        if input?.kind == "dragMove", let last = queue.last, last.input?.kind == "dragMove",
           mediaSession == last.mediaSession, windowID == last.windowID, input?.lease == last.input?.lease {
            queue[queue.count - 1] = self
        } else {
            queue.append(self)
        }
    }
}

final class WallpaperChunkAssembler {
    static let chunkSize = 128 * 1024
    static let maximumBytes = 600 * 1024
    static let maximumChunks = 64

    private var activeRequestID: String?
    private var expectedCount = 0
    private var expectedDigest = ""
    private var chunks: [Int: Data] = [:]
    private var accumulatedBytes = 0

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func split(
        _ jpeg: Data,
        width: Int? = nil,
        height: Int? = nil,
        requestID: String = UUID().uuidString,
        chunkSize: Int = WallpaperChunkAssembler.chunkSize
    ) -> [WindowMessage]? {
        guard !jpeg.isEmpty, jpeg.count <= maximumBytes, chunkSize > 0, chunkSize <= Self.chunkSize else { return nil }
        let digest = sha256Hex(jpeg)
        var slices: [Data] = []
        var offset = 0
        while offset < jpeg.count {
            let end = min(jpeg.count, offset + chunkSize)
            slices.append(jpeg.subdata(in: offset..<end))
            offset = end
        }
        guard !slices.isEmpty, slices.count <= maximumChunks else { return nil }
        return slices.enumerated().map { index, chunk in
            WindowMessage(
                action: "wallpaper",
                requestID: requestID,
                wallpaperData: chunk,
                wallpaperChunkIndex: index,
                wallpaperChunkCount: slices.count,
                wallpaperDigest: digest,
                wallpaperWidth: width,
                wallpaperHeight: height
            )
        }
    }

    func reset() {
        activeRequestID = nil
        expectedCount = 0
        expectedDigest = ""
        chunks.removeAll(keepingCapacity: false)
        accumulatedBytes = 0
    }

    func append(_ message: WindowMessage) throws -> Data? {
        guard message.action == "wallpaper" else {
            throw LabError.message("无效壁纸消息")
        }
        guard let data = message.wallpaperData, !data.isEmpty, data.count <= Self.chunkSize else {
            reset()
            throw LabError.message("壁纸分片大小无效")
        }
        guard let index = message.wallpaperChunkIndex,
              let count = message.wallpaperChunkCount,
              count > 0, count <= Self.maximumChunks,
              (0..<count).contains(index) else {
            reset()
            throw LabError.message("壁纸分片索引无效")
        }
        guard let digest = message.wallpaperDigest?.lowercased(),
              digest.count == 64,
              digest.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            reset()
            throw LabError.message("壁纸摘要无效")
        }
        if let width = message.wallpaperWidth, !(1...1600).contains(width) {
            reset()
            throw LabError.message("壁纸宽度超出限制")
        }
        if let height = message.wallpaperHeight, !(1...1600).contains(height) {
            reset()
            throw LabError.message("壁纸高度超出限制")
        }
        if activeRequestID != message.requestID {
            reset()
            activeRequestID = message.requestID
            expectedCount = count
            expectedDigest = digest
        } else if expectedCount != count || expectedDigest != digest {
            reset()
            throw LabError.message("壁纸分片元数据不一致")
        }
        let existingBytes = chunks[index]?.count ?? 0
        let nextTotal = accumulatedBytes - existingBytes + data.count
        guard nextTotal <= Self.maximumBytes else {
            reset()
            throw LabError.message("壁纸超出 600 KB 限制")
        }
        accumulatedBytes = nextTotal
        chunks[index] = data
        guard chunks.count == count else { return nil }

        var assembled = Data(capacity: accumulatedBytes)
        for i in 0..<count {
            guard let part = chunks[i] else {
                reset()
                throw LabError.message("壁纸分片缺失")
            }
            assembled.append(part)
        }
        reset()
        guard assembled.count <= Self.maximumBytes else {
            throw LabError.message("壁纸超出 600 KB 限制")
        }
        guard Self.sha256Hex(assembled) == digest else {
            throw LabError.message("壁纸摘要校验失败")
        }
        return assembled
    }
}

#if os(macOS)
import ScreenCaptureKit
import AppKit
import ApplicationServices

extension MiniPadPreview {
    static func capture(_ target: RemoteWindow) async throws -> MiniPadPreview? {
        let filter = try await HostWindowCatalog.captureFilter(windowID: target.number, displayID: target.displayID,
                                                              expectedProcessID: target.processID)
        try Task.checkCancellation()
        let size = filter.contentRect.size
        guard let grid = gridSize(for: size) else { return nil }
        let config = SCStreamConfiguration()
        config.width = grid.columns
        config.height = grid.rows
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.scalesToFit = true
        config.shouldBeOpaque = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        return pack(image, columns: grid.columns, rows: grid.rows, aspectRatio: size.width / size.height)
    }

    static func pack(_ image: CGImage, columns: Int, rows: Int, aspectRatio: Double) -> MiniPadPreview? {
        guard (1...longestEdge).contains(columns), (1...longestEdge).contains(rows),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: columns * 4, space: colorSpace,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        var rgb = Data(capacity: columns * rows * 3)
        for cell in 0..<(columns * rows) {
            rgb.append(pixels.advanced(by: cell * 4), count: 3)
        }
        return MiniPadPreview(columns: columns, rows: rows, sourceAspectRatio: aspectRatio, rgb: rgb)
    }
}

final class HostWindowCatalog {
    static func captureFilter(windowID: UInt32, displayID: UInt32?, expectedProcessID: Int32?) async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        if let displayID {
            guard displayID == CGMainDisplayID(), let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw LabError.message("选定的主显示器不可用")
            }
            return SCContentFilter(display: display, excludingWindows: [])
        }
        guard let window = content.windows.first(where: { $0.windowID == windowID &&
            (expectedProcessID == nil || $0.owningApplication?.processID == expectedProcessID) }) else {
            throw LabError.message("选定窗口已关闭或不可捕获，请重新选择窗口")
        }
        return SCContentFilter(desktopIndependentWindow: window)
    }

    private var entries: [String: RemoteWindow] = [:]

    func restore(entries windows: [RemoteWindow]) {
        entries = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    }

    func refresh(includeDesktop: Bool = false, includeAppIcons: Bool = false) async throws -> [RemoteWindow] {
        // Only advertise windows on the current desktop. Hidden helper/autofill
        // surfaces otherwise look selectable but can produce no captured frames.
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let eligible = Array(content.windows.filter {
            $0.windowLayer == 0 && $0.frame.width > 100 && $0.frame.height > 100 &&
            $0.owningApplication != nil && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
        }.prefix(128))
        let eligibleIDs = Set(eligible.map(\.windowID))
        let cgOrdered = Self.orderedOnScreenWindowEntries()
        var zOrderByWindowID: [UInt32: Int] = [:]
        for (index, entry) in cgOrdered.enumerated() where zOrderByWindowID[entry.number] == nil {
            zOrderByWindowID[entry.number] = index
        }
        let frontAppPID = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        let frontmostWindowID: UInt32? = {
            if let frontAppPID,
               let match = cgOrdered.first(where: { $0.pid == frontAppPID && eligibleIDs.contains($0.number) }) {
                return match.number
            }
            if let top = cgOrdered.first(where: { eligibleIDs.contains($0.number) }) {
                return top.number
            }
            return eligible.first?.windowID
        }()
        var windows = eligible.map { window in
            RemoteWindow(id: UUID().uuidString, number: window.windowID,
                processID: window.owningApplication!.processID,
                application: String(window.owningApplication!.applicationName.prefix(64)),
                title: String((window.title ?? "").prefix(128)),
                widthPoints: window.frame.width, heightPoints: window.frame.height,
                applicationID: includeAppIcons ? window.owningApplication?.bundleIdentifier : nil,
                frontmost: window.windowID == frontmostWindowID ? true : nil,
                zOrder: zOrderByWindowID[window.windowID])
        }.sorted { ($0.application, $0.title, $0.number) < ($1.application, $1.title, $1.number) }
        if includeDesktop, let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
            windows.append(Self.desktop(display, handle: UUID().uuidString))
        }
        // A fresh directory invalidates old unselected handles, including after close/reopen.
        entries = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        return windows
    }

    private static func orderedOnScreenWindowEntries() -> [(number: UInt32, pid: Int32)] {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let hostPID = ProcessInfo.processInfo.processIdentifier
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? Int32,
                  pid != hostPID,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 100, rect.height > 100,
                  let number = row[kCGWindowNumber as String] as? UInt32 else { return nil }
            return (number, pid)
        }
    }

    // Detect open/close/minimize without rebuilding the ScreenCaptureKit catalog or its PNGs.
    static func visibleWindowIDs() -> Set<UInt32>? {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let others = rows.compactMap { row -> UInt32? in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  row[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 100, rect.height > 100 else { return nil }
            return row[kCGWindowNumber as String] as? UInt32
        }
        return Set(others)
    }

    // Use Dock's accessible order when available. Keep only apps in this window catalog.
    @MainActor static func dockOrder(for windows: [RemoteWindow]) -> [String]? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        func attribute(_ item: AXUIElement, _ key: String) -> AnyObject? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
            return value
        }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        guard let children = attribute(root, kAXChildrenAttribute) as? [AXUIElement],
              let list = children.first(where: { attribute($0, kAXRoleAttribute) as? String == kAXListRole }),
              let tiles = attribute(list, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let apps = windows.filter { $0.displayID == nil }
        var visible = Set(apps.map(\.dockKey))
        var order: [String] = []
        for tile in tiles {
            guard attribute(tile, kAXSubroleAttribute) as? String == kAXApplicationDockItemSubrole,
                  let url = attribute(tile, kAXURLAttribute) as? URL, url.isFileURL,
                  let id = Bundle(url: url)?.bundleIdentifier, visible.remove(id) != nil else { continue }
            order.append(id)
        }
        return order
    }

    // Keep the catalog inside the existing signaling frame, even with many applications.
    @MainActor static func appIcons(for windows: [RemoteWindow], budget: Int) -> [String: Data] {
        let groups = Dictionary(grouping: windows.filter { $0.displayID == nil }, by: \.dockKey)
        var icons: [String: Data] = [:]
        var remaining = budget
        for key in groups.keys.sorted() {
            guard let window = groups[key]?.first,
                  let icon = NSRunningApplication(processIdentifier: window.processID)?.icon else { continue }
            for pixels in [48, 24, 16] {
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                      let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.imageInterpolation = .high
                icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                          from: .zero, operation: .copy, fraction: 1)
                NSGraphicsContext.restoreGraphicsState()
                guard let data = bitmap.representation(using: .png, properties: [:]),
                      let bytes = try? JSONEncoder().encode([key: data]).count,
                      bytes <= min(remaining, max(0, budget) / max(1, groups.count)) else { continue }
                icons[key] = data
                remaining -= bytes
                break
            }
        }
        return icons
    }

    private static func desktop(_ display: SCDisplay, handle: String) -> RemoteWindow {
        RemoteWindow(id: handle, number: display.displayID, processID: 0, application: "Mac",
                     title: "主显示器", widthPoints: display.frame.width, heightPoints: display.frame.height,
                     displayID: display.displayID)
    }

    func resolve(_ handle: String) async throws -> RemoteWindow {
        guard let entry = entries[handle] else { throw LabError.message("窗口列表已更新，请刷新后重新选择") }
        if entry.displayID != nil { return try await current(entry) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == entry.number &&
            $0.owningApplication?.processID == entry.processID && $0.windowLayer == 0 }) else {
            entries.removeValue(forKey: handle)
            throw LabError.message("窗口已关闭或不可捕获，请刷新列表")
        }
        return RemoteWindow(id:entry.id,number:entry.number,processID:entry.processID,
            application:entry.application,title:entry.title,widthPoints:window.frame.width,heightPoints:window.frame.height,
            applicationID:entry.applicationID,frontmost:entry.frontmost,zOrder:entry.zOrder)
    }

    func current(_ entry: RemoteWindow) async throws -> RemoteWindow {
        // Selected handles survive a directory refresh, but never a process/window replacement.
        let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:false)
        if let id = entry.displayID {
            guard id == CGMainDisplayID(), let display = content.displays.first(where: { $0.displayID == id }) else {
                throw LabError.message("主显示器已改变，请重新选择")
            }
            return Self.desktop(display, handle: entry.id)
        }
        guard let window = content.windows.first(where: { $0.windowID == entry.number &&
            $0.owningApplication?.processID == entry.processID && $0.windowLayer == 0 }) else {
            throw LabError.message("窗口已关闭或不可捕获")
        }
        return RemoteWindow(id:entry.id,number:entry.number,processID:entry.processID,
            application:entry.application,title:entry.title,widthPoints:window.frame.width,heightPoints:window.frame.height,
            applicationID:entry.applicationID,frontmost:entry.frontmost,zOrder:entry.zOrder)
    }
}

/// Explicitly enabled test-Host capability. Only resizes the authenticated selected
/// window; no keyboard, pointer injection or arbitrary AX commands are exposed.
@MainActor enum HostWindowLayout {
    private struct NativeLease {
        let target:RemoteWindow
        let element:AXUIElement
        let original:CGRect
        var applied:CGRect?
    }
    private static var nativeLeases:[String:NativeLease]=[:]
    private static var restorations:[String:(id:UUID,task:Task<Void,Never>)]=[:]
    private static func key(_ target:RemoteWindow)->String {"\(target.processID):\(target.number)"}
    private static func nativeRect(_ element:AXUIElement)->CGRect? {
        var p:CFTypeRef?,s:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,kAXPositionAttribute as CFString,&p) == .success,
              AXUIElementCopyAttributeValue(element,kAXSizeAttribute as CFString,&s) == .success,
              let p,let s,CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else{return nil}
        var point=CGPoint.zero,size=CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&point),AXValueGetValue(s as! AXValue,.cgSize,&size) else{return nil}
        return CGRect(origin:point,size:size)
    }
    /// Release only windows moved by this native session. Respect a subsequent
    /// local user move; never restore another process or a replacement window.
    @discardableResult static func restoreNativeWindows(except keep:RemoteWindow? = nil)->Task<Void,Never> {
        for id in Array(nativeLeases.keys) where keep.map({key($0) != id}) ?? true {
            guard let lease=nativeLeases.removeValue(forKey:id) else{continue}
            let token=UUID()
            let task=Task { @MainActor in
                defer {if restorations[id]?.id==token {restorations.removeValue(forKey:id)}}
                await restore(lease,key:id,token:token)
            }
            restorations[id]=(token,task)
        }
        let pending=restorations.filter { entry in keep.map{key($0) != entry.key} ?? true }.map{ $0.value.task }
        return Task { @MainActor in for task in pending {await task.value} }
    }
    private static func sameFrame(_ a:CGRect,_ b:CGRect)->Bool {
        max(abs(a.minX-b.minX),abs(a.minY-b.minY),abs(a.width-b.width),abs(a.height-b.height))<1
    }
    private static func restore(_ lease:NativeLease,key id:String,token:UUID) async {
        func valid()->Bool {
            guard restorations[id]?.id==token,nativeLeases[id]==nil,
                  let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,lease.target.number) as? [[String:Any]])?.first,
                  info[kCGWindowOwnerPID as String] as? Int32==lease.target.processID else{return false}
            var windows:CFTypeRef?
            return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(lease.target.processID),kAXWindowsAttribute as CFString,&windows) == .success &&
                (windows as? [AXUIElement])?.contains(where:{CFEqual($0,lease.element)})==true
        }
        func settled(_ expected:CGRect) async -> CGRect? {
            try? await Task.sleep(for:.milliseconds(200))
            for _ in 0..<20 {
                guard valid(),let ax=nativeRect(lease.element),
                      let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,lease.target.number) as? [[String:Any]])?.first,
                      let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                      let cg=CGRect(dictionaryRepresentation:bounds) else{return nil}
                if sameFrame(ax,cg),sameFrame(ax,expected){return ax}
                try? await Task.sleep(for:.milliseconds(50))
            }
            return nil
        }
        func log(_ status:String){print("NATIVE_WINDOW_RESTORE \(status) target=\(lease.target.number) expected=\(lease.original) actual=\(String(describing:nativeRect(lease.element)))");fflush(stdout)}
        guard valid(),let current=nativeRect(lease.element),
              lease.applied.map({sameFrame(current,$0)}) ?? true else{log("skipped_changed_window");return}
        let primaryTop=NSScreen.screens.first?.frame.maxY ?? 0
        guard NSScreen.screens.contains(where:{screen in
            let r=screen.frame;let ax=CGRect(x:r.minX,y:primaryTop-r.maxY,width:r.width,height:r.height)
            return ax.contains(CGPoint(x:lease.original.midX,y:lease.original.minY+10))
        }) else{log("skipped_missing_display");return}
        // A wide original cannot be restored while still on a narrow virtual
        // display. First shrink to a size that fits both, move, then grow.
        var size=CGSize(width:min(current.width,lease.original.width),height:min(current.height,lease.original.height))
        guard AXUIElementSetAttributeValue(lease.element,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!) == .success,
              let compact=await settled(CGRect(origin:current.origin,size:size)),valid(),let beforeMove=nativeRect(lease.element),sameFrame(beforeMove,compact) else{log("failed_shrink");return}
        var point=lease.original.origin
        guard AXUIElementSetAttributeValue(lease.element,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&point)!) == .success,
              let moved=await settled(CGRect(origin:point,size:compact.size)),valid(),let beforeGrow=nativeRect(lease.element),sameFrame(beforeGrow,moved) else{log("failed_move");return}
        size=lease.original.size
        guard AXUIElementSetAttributeValue(lease.element,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!) == .success,
              await settled(lease.original) != nil,valid() else{log("failed_expand");return}
        guard valid(),let final=nativeRect(lease.element),sameFrame(final,lease.original) else{log("failed_verify");return}
        log("verified")
    }
    static func resize(_ target: RemoteWindow, viewport: WindowViewport, workspaceDisplayID:UInt32? = nil,
                       maximumPixels:CGFloat = 2560*1440, isCurrent:()->Bool = {true}) async throws {
        guard viewport.isValid else { throw LabError.message("无效的手机工作区尺寸") }
        // A rapid reconnect/reselect must not race a previous session's restore.
        if let previous=restorations[key(target)] {await previous.task.value}
        guard isCurrent() else {throw LabError.message("窗口请求已取消")}
        guard AXIsProcessTrusted() else { throw LabError.message("测试 Host 需要辅助功能权限才能自动调整窗口；当前完整缩放显示") }
        func attribute(_ element: AXUIElement,_ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else { return nil }
            return value
        }
        func rect(_ element: AXUIElement) -> CGRect? {
            guard let p=attribute(element,kAXPositionAttribute),let s=attribute(element,kAXSizeAttribute),
                  CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else { return nil }
            var point=CGPoint.zero,size=CGSize.zero
            guard AXValueGetValue(p as! AXValue,.cgPoint,&point),AXValueGetValue(s as! AXValue,.cgSize,&size) else { return nil }
            return CGRect(origin:point,size:size)
        }
        func resolve(known: AXUIElement? = nil) throws -> AXUIElement {
            guard let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,target.number) as? [[String:Any]])?.first,
                info[kCGWindowOwnerPID as String] as? Int32 == target.processID,
                let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                let frame=CGRect(dictionaryRepresentation:bounds) else { throw LabError.message("窗口身份已失效") }
            let app=AXUIElementCreateApplication(target.processID)
            AXUIElementSetMessagingTimeout(app,1)
            let matches=(attribute(app,kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
                guard let r=rect($0),let title=attribute($0,kAXTitleAttribute) as? String else { return false }
                guard WindowTitleIdentity.matches(title,captureTitle:target.title,application:target.application) else { return false }
                // During AppKit resize animation, CG reports the presentation frame
                // while AX reports the destination frame. Retain the exact AX object
                // resolved before mutation, verifying it still belongs to this app.
                if let known { return CFEqual($0,known) }
                return abs(r.minX-frame.minX)<2 && abs(r.minY-frame.minY)<2 && abs(r.width-frame.width)<2 && abs(r.height-frame.height)<2
            }
            guard matches.count == 1 else {
                let candidates=(attribute(app,kAXWindowsAttribute) as? [AXUIElement] ?? []).map {
                    "titleMatch=\(String((attribute($0,kAXTitleAttribute) as? String ?? "").prefix(128)) == target.title) frame=\(String(describing:rect($0)))"
                }
                print("WINDOW_LAYOUT_IDENTITY target=\(target.number) cg=\(frame) matches=\(matches.count) ax=\(candidates)");fflush(stdout)
                throw LabError.message("无法唯一识别所选窗口，保持完整缩放显示")
            }
            return matches[0]
        }
        let window=try resolve()
        guard let frame=rect(window),let primary=NSScreen.screens.first else { throw LabError.message("无法读取窗口尺寸") }
        // Keep the window on its own display; use screen coordinates understood by AX.
        let screens=NSScreen.screens.map { screen -> (NSScreen,CGRect) in
            let margin:CGFloat=workspaceDisplayID == nil ? 8:4
            let r=screen.visibleFrame.insetBy(dx:margin,dy:margin)
            return (screen,CGRect(x:r.minX,y:primary.frame.maxY-r.maxY,width:r.width,height:r.height))
        }
        let destination:(NSScreen,CGRect)
        if let workspaceDisplayID {
            guard let screen=screens.first(where:{($0.0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value==workspaceDisplayID}) else {throw LabError.message("原生像素工作区已不可用")}
            destination=screen
        } else {destination=screens.max { a,b in
            let x=a.1.intersection(frame),y=b.1.intersection(frame)
            return (x.isNull ? 0:x.width*x.height) < (y.isNull ? 0:y.width*y.height)
        }!}
        let usable=destination.1
        let requested:CGSize
        if workspaceDisplayID != nil {
            guard let scale=viewport.displayScale,
                  let points=MobileWindowSizing.nativeSourcePoints(viewport:CGSize(width:viewport.width,height:viewport.height),displayScale:CGFloat(scale),nativeScale:destination.0.backingScaleFactor,maximumPixels:maximumPixels,availablePoints:usable.size) else {
                throw LabError.message("工作区或像素预算不足以原生覆盖客户端；未使用插值替代")
            }
            requested=points
            if nativeLeases[key(target)]==nil {nativeLeases[key(target)]=NativeLease(target:target,element:window,original:frame)}
            func settle(_ expected:CGRect,phase:String) async throws {
                try await Task.sleep(for:.milliseconds(200))
                for _ in 0..<40 {
                    guard isCurrent() else {throw LabError.message("窗口请求已取消")}
                    let element=try resolve(known:window)
                    if let ax=rect(element),
                       let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,target.number) as? [[String:Any]])?.first,
                       let bounds=info[kCGWindowBounds as String] as? NSDictionary,
                       let actual=CGRect(dictionaryRepresentation:bounds),
                       sameFrame(ax,expected),sameFrame(actual,expected) {
                        nativeLeases[key(target)]?.applied=actual
                        return
                    }
                    try await Task.sleep(for:.milliseconds(50))
                }
                throw LabError.message("原生工作区\(phase)未达到精确尺寸，已停止适配")
            }
            // A wide physical-screen window must fit both screens before moving.
            // Wait for the requested geometry, not merely agreement between AX/CG:
            // both can agree on an old/automatic intermediate AppKit frame.
            var compact=CGSize(width:min(frame.width,requested.width),height:min(frame.height,requested.height))
            guard isCurrent(),AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&compact)!) == .success else {throw LabError.message("无法准备原生工作区窗口尺寸")}
            nativeLeases[key(target)]?.applied=rect(window)
            try await settle(CGRect(origin:frame.origin,size:compact),phase:"缩小")
            var point=usable.origin
            guard isCurrent(),AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&point)!) == .success else {throw LabError.message("无法将窗口放入原生像素工作区")}
            nativeLeases[key(target)]?.applied=rect(window)
            try await settle(CGRect(origin:point,size:compact),phase:"移动")
            var exact=requested
            guard isCurrent(),AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&exact)!) == .success else {throw LabError.message("应用拒绝原生目标尺寸")}
            nativeLeases[key(target)]?.applied=rect(window)
            try await settle(CGRect(origin:point,size:exact),phase:"调整")
            print("WINDOW_LAYOUT_APPLIED target=\(target.number) requested=\(viewport.width)x\(viewport.height) accepted=\(exact.width)x\(exact.height) nativeExact=true");fflush(stdout)
            return
        } else {requested=CGSize(width:viewport.width,height:viewport.height)}
        guard isCurrent() else {throw LabError.message("窗口请求已取消")}
        var position=usable.origin
        var size=CGSize(width:min(usable.width,requested.width),height:min(usable.height,requested.height))
        guard AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!) == .success else {
            throw LabError.message("应用不允许调整窗口尺寸，当前完整缩放显示")
        }
        nativeLeases[key(target)]?.applied=nativeRect(window)
        try await Task.sleep(for:.milliseconds(350))
        guard isCurrent() else {throw LabError.message("窗口请求已取消")}
        let accepted=rect(try resolve(known:window)) ?? frame
        // Respect application minimum width AND screen height. Never crop the client
        // to conceal a minimum-size constraint or place controls beyond the desktop.
        size=CGSize(width:min(usable.width,max(accepted.width,accepted.height*requested.width/requested.height)),
            height:min(usable.height,max(accepted.height,accepted.width*requested.height/requested.width)))
        let current=try resolve(known:window)
        // Moving an animating window can restore its old size. Finish the move
        // first, then make the final size request the last frame mutation.
        _=AXUIElementSetAttributeValue(current,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&position)!)
        nativeLeases[key(target)]?.applied=nativeRect(current)
        try await Task.sleep(for:.milliseconds(200))
        guard isCurrent() else {throw LabError.message("窗口请求已取消")}
        let resized=try resolve(known:window)
        guard AXUIElementSetAttributeValue(resized,kAXSizeAttribute as CFString,AXValueCreate(.cgSize,&size)!) == .success else {
            throw LabError.message("应用拒绝目标比例，当前完整缩放显示")
        }
        nativeLeases[key(target)]?.applied=nativeRect(resized)
        // AXSet can return before AppKit starts its animation. Do not accept the
        // old CG/AX frames merely because they still agree in the first few ticks.
        try await Task.sleep(for:.milliseconds(350))
        guard isCurrent() else {throw LabError.message("窗口请求已取消")}
        // Wait for the capture geometry to catch up to the accepted AX frame.
        for _ in 0..<20 {
            try await Task.sleep(for:.milliseconds(50))
            guard isCurrent() else {throw LabError.message("窗口请求已取消")}
            let accepted=rect(try resolve(known:window))
            if let info=(CGWindowListCopyWindowInfo(.optionIncludingWindow,target.number) as? [[String:Any]])?.first,
               let bounds=info[kCGWindowBounds as String] as? NSDictionary,
               let actual=CGRect(dictionaryRepresentation:bounds),let accepted,
               abs(actual.width-accepted.width)<1,abs(actual.height-accepted.height)<1 {
                if workspaceDisplayID != nil {nativeLeases[key(target)]?.applied=actual}
                print("WINDOW_LAYOUT_APPLIED target=\(target.number) requested=\(viewport.width)x\(viewport.height) accepted=\(actual.width)x\(actual.height)");fflush(stdout)
                return
            }
        }
        throw LabError.message("窗口尺寸尚未稳定，当前完整缩放显示")
    }
}
#endif
