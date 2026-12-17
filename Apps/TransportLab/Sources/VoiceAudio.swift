import Foundation
import os

enum VoiceAudioConstants {
    static let virtualMicDeviceUID = "com.cabinw.kkremote.microphone.device"
    static let virtualMicDeviceName = "KKRemote Microphone"
    static let defaultSampleRate = 48_000
    static let packetFrameCount = 960
    static let rightCommandKeyCode: UInt16 = 54
    static let rightCommandDeviceMask: UInt64 = 0x10
    static let rightCommandPressFlagsRaw: UInt64 = 0x0010_0000 | 0x10
}

struct VoiceAudioPacket: Equatable {
    static let magic: UInt16 = 0x564B
    static let version: UInt8 = 1
    static let headerBytes = 12
    static let maxSamples = 4_800
    static let validSampleRateRange = 8_000...96_000

    let sampleRate: Int
    let sequence: UInt32
    let pcm16Data: Data

    static func encode(samples: [Int16], sampleRate: Int, sequence: UInt32) -> Data {
        var data = Data(capacity: headerBytes + samples.count * 2)
        appendLittleEndian(magic, to: &data)
        data.append(version)
        data.append(1) // mono
        appendLittleEndian(UInt32(clamping: max(0, sampleRate)), to: &data)
        appendLittleEndian(sequence, to: &data)
        for sample in samples {
            appendLittleEndian(UInt16(bitPattern: sample), to: &data)
        }
        return data
    }

    static func decode(_ data: Data) -> VoiceAudioPacket? {
        guard data.count >= headerBytes else { return nil }
        let bytes = [UInt8](data.prefix(headerBytes))
        let packetMagic = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        guard packetMagic == magic,
              bytes[2] == version,
              bytes[3] == 1 else {
            return nil
        }
        let sampleRateUInt = UInt32(bytes[4])
            | (UInt32(bytes[5]) << 8)
            | (UInt32(bytes[6]) << 16)
            | (UInt32(bytes[7]) << 24)
        let sampleRate = Int(sampleRateUInt)
        guard validSampleRateRange.contains(sampleRate) else { return nil }
        let sequence = UInt32(bytes[8])
            | (UInt32(bytes[9]) << 8)
            | (UInt32(bytes[10]) << 16)
            | (UInt32(bytes[11]) << 24)
        let payload = data.subdata(in: headerBytes..<data.count)
        guard !payload.isEmpty, payload.count % 2 == 0 else { return nil }
        let sampleCount = payload.count / 2
        guard (1...maxSamples).contains(sampleCount) else { return nil }
        return VoiceAudioPacket(sampleRate: sampleRate, sequence: sequence, pcm16Data: payload)
    }

    static func normalizedRMS(int16Samples: [Int16]) -> Double {
        guard !int16Samples.isEmpty else { return 0 }
        var sumSquares = 0.0
        for sample in int16Samples {
            let normalized = Double(sample) / 32_768.0
            sumSquares += normalized * normalized
        }
        let rms = sqrt(sumSquares / Double(int16Samples.count))
        guard rms > 0 else { return 0 }
        let db = 20.0 * log10(rms)
        return min(1.0, max(0.0, (db + 55.0) / 50.0))
    }

    private static func appendLittleEndian(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }
}

final class VoicePCMRingBuffer: @unchecked Sendable {
    static let capacity = 48_000
    static let maxQueuedDepth = 12_000
    static let prefillThreshold = 1_920

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let storage: UnsafeMutablePointer<Float>
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0
    private var isPrefilling = true
    private var underrunSamples = 0

    init() {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        storage = UnsafeMutablePointer<Float>.allocate(capacity: Self.capacity)
        storage.initialize(repeating: 0, count: Self.capacity)
    }

    deinit {
        storage.deinitialize(count: Self.capacity)
        storage.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    func enqueue(int16Data: Data, sourceSampleRate: Int, targetSampleRate: Int = VoiceAudioConstants.defaultSampleRate) {
        guard sourceSampleRate > 0, targetSampleRate > 0 else { return }
        let sampleCount = int16Data.count / 2
        guard sampleCount > 0 else { return }

        var floatSamples = [Float](repeating: 0, count: sampleCount)
        int16Data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1]) << 8
                let value = Int16(bitPattern: lo | hi)
                floatSamples[i] = Float(value) / 32_768.0
            }
        }

        let resampled: [Float]
        if sourceSampleRate == targetSampleRate {
            resampled = floatSamples
        } else {
            let outCount = max(1, Int((Double(sampleCount) * Double(targetSampleRate) / Double(sourceSampleRate)).rounded()))
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let srcPos = Double(i) * Double(sourceSampleRate) / Double(targetSampleRate)
                let idx0 = min(sampleCount - 1, Int(srcPos))
                let idx1 = min(sampleCount - 1, idx0 + 1)
                let frac = Float(srcPos - Double(idx0))
                out[i] = floatSamples[idx0] * (1.0 - frac) + floatSamples[idx1] * frac
            }
            resampled = out
        }

        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        pushLocked(resampled)
    }

    func tryPopStereoInterleaved(into buffer: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        let totalFloats = frameCount * 2
        guard os_unfair_lock_trylock(lock) else {
            buffer.update(repeating: 0, count: totalFloats)
            return
        }
        defer { os_unfair_lock_unlock(lock) }

        if isPrefilling {
            if count >= Self.prefillThreshold {
                isPrefilling = false
            } else {
                buffer.update(repeating: 0, count: totalFloats)
                return
            }
        }

        let toRead = min(count, frameCount)
        for i in 0..<toRead {
            let sample = storage[(readIndex + i) % Self.capacity]
            buffer[i * 2] = sample
            buffer[i * 2 + 1] = sample
        }
        if toRead > 0 {
            readIndex = (readIndex + toRead) % Self.capacity
            count -= toRead
            underrunSamples = 0
        }

        if toRead < frameCount {
            let remainingFrames = frameCount - toRead
            (buffer + toRead * 2).update(repeating: 0, count: remainingFrames * 2)
            underrunSamples += remainingFrames
            if underrunSamples >= Self.prefillThreshold {
                isPrefilling = true
            }
        }
    }

    func reset() {
        os_unfair_lock_lock(lock)
        readIndex = 0
        writeIndex = 0
        count = 0
        isPrefilling = true
        underrunSamples = 0
        os_unfair_lock_unlock(lock)
    }

    var queuedSampleCount: Int {
        os_unfair_lock_lock(lock)
        let value = count
        os_unfair_lock_unlock(lock)
        return value
    }

    private func pushLocked(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let slice: ArraySlice<Float>
        if samples.count >= Self.maxQueuedDepth {
            readIndex = 0
            writeIndex = 0
            count = 0
            slice = samples.suffix(Self.maxQueuedDepth)
        } else {
            if count + samples.count > Self.maxQueuedDepth {
                let overflow = count + samples.count - Self.maxQueuedDepth
                readIndex = (readIndex + overflow) % Self.capacity
                count -= overflow
            }
            slice = samples[...]
        }

        for sample in slice {
            storage[writeIndex] = sample
            writeIndex = (writeIndex + 1) % Self.capacity
        }
        count += slice.count

        if isPrefilling && count >= Self.prefillThreshold {
            isPrefilling = false
        }
    }
}

#if os(macOS) && canImport(CoreAudio) && canImport(AudioToolbox) && canImport(ApplicationServices)
import CoreAudio
import AudioToolbox
import ApplicationServices

enum MacVirtualMicDiscovery {
    static func findKKRemoteMicDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr, size > 0 else {
            return nil
        }
        let deviceCount = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: deviceCount)
        guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &devices) == noErr else {
            return nil
        }

        for deviceID in devices {
            if stringProperty(kAudioDevicePropertyDeviceUID, on: deviceID) == VoiceAudioConstants.virtualMicDeviceUID {
                return deviceID
            }
        }
        for deviceID in devices {
            if stringProperty(kAudioObjectPropertyName, on: deviceID) == VoiceAudioConstants.virtualMicDeviceName {
                return deviceID
            }
        }
        return nil
    }

    static var isInstalled: Bool {
        findKKRemoteMicDeviceID() != nil
    }

    static func currentDefaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    @discardableResult
    static func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> OSStatus {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var targetID = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, size, &targetID)
    }

    static var bundledInstallerPackageURL: URL? {
        Bundle.main.url(forResource: "KKRemoteMicrophone", withExtension: "pkg")
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, on objectID: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfString)
        guard status == noErr, let value = cfString?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }
}

final class MacVirtualMicFeeder {
    let ringBuffer = VoicePCMRingBuffer()
    private var audioUnit: AudioUnit?
    private var retainedRingRef: Unmanaged<VoicePCMRingBuffer>?

    init(deviceID: AudioDeviceID) throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw LabError.message("无法定位 CoreAudio HALOutput 组件")
        }
        var unit: AudioUnit?
        let createStatus = AudioComponentInstanceNew(component, &unit)
        guard createStatus == noErr, let unit else {
            throw LabError.message("无法创建 HALOutput AudioUnit（错误码 \(createStatus)）")
        }

        var cleanupNeeded = true
        defer {
            if cleanupNeeded {
                AudioComponentInstanceDispose(unit)
                retainedRingRef?.release()
                retainedRingRef = nil
            }
        }

        var enableOutput: UInt32 = 1
        let outEnableStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &enableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard outEnableStatus == noErr else {
            throw LabError.message("无法启用 HALOutput 输出总线（错误码 \(outEnableStatus)）")
        }

        var disableInput: UInt32 = 0
        let inDisableStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &disableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard inDisableStatus == noErr else {
            throw LabError.message("无法配置 HALOutput 输入总线（错误码 \(inDisableStatus)）")
        }

        var targetDevice = deviceID
        let deviceStatus = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &targetDevice,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard deviceStatus == noErr else {
            throw LabError.message("无法绑定 KKRemote 虚拟麦克风设备（错误码 \(deviceStatus)）")
        }

        var streamFormat = AudioStreamBasicDescription(
            mSampleRate: Float64(VoiceAudioConstants.defaultSampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let formatStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &streamFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard formatStatus == noErr else {
            throw LabError.message("无法设置虚拟麦克风音频流格式（错误码 \(formatStatus)）")
        }

        let retained = Unmanaged.passRetained(ringBuffer)
        retainedRingRef = retained
        var callbackStruct = AURenderCallbackStruct(
            inputProc: Self.renderCallback,
            inputProcRefCon: retained.toOpaque()
        )
        let callbackStatus = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard callbackStatus == noErr else {
            throw LabError.message("无法注册虚拟麦克风渲染回调（错误码 \(callbackStatus)）")
        }

        let initStatus = AudioUnitInitialize(unit)
        guard initStatus == noErr else {
            throw LabError.message("无法初始化 HALOutput AudioUnit（错误码 \(initStatus)）")
        }

        let startStatus = AudioOutputUnitStart(unit)
        guard startStatus == noErr else {
            AudioUnitUninitialize(unit)
            throw LabError.message("无法启动 HALOutput AudioUnit（错误码 \(startStatus)）")
        }

        audioUnit = unit
        cleanupNeeded = false
    }

    deinit {
        stop()
    }

    func stop() {
        if let unit = audioUnit {
            audioUnit = nil
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        // Release after AudioComponentInstanceDispose guarantees no render callback is active.
        retainedRingRef?.release()
        retainedRingRef = nil
        ringBuffer.reset()
    }

    private static let renderCallback: AURenderCallback = { inRefCon, _, _, _, inNumberFrames, ioData in
        guard let ioData else { return noErr }
        let ring = Unmanaged<VoicePCMRingBuffer>.fromOpaque(inRefCon).takeUnretainedValue()
        let bufferList = UnsafeMutableAudioBufferListPointer(ioData)
        guard !bufferList.isEmpty else { return noErr }
        if let mData = bufferList[0].mData {
            let ptr = mData.assumingMemoryBound(to: Float.self)
            ring.tryPopStereoInterleaved(into: ptr, frameCount: Int(inNumberFrames))
        }
        for idx in 1..<bufferList.count {
            if let extra = bufferList[idx].mData {
                memset(extra, 0, Int(bufferList[idx].mDataByteSize))
            }
        }
        return noErr
    }
}

enum MacDoubaoHotkey {
    @MainActor
    static func toggleRightCommand() async throws {
        guard AXIsProcessTrusted() else {
            throw LabError.message("Mac 端缺少辅助功能权限，无法触发右 Command 唤起豆包语音")
        }
        guard let press = CGEvent(
            keyboardEventSource: nil,
            virtualKey: VoiceAudioConstants.rightCommandKeyCode,
            keyDown: true
        ) else {
            throw LabError.message("无法创建右 Command 按下事件")
        }
        press.type = .flagsChanged
        press.flags = CGEventFlags(rawValue: VoiceAudioConstants.rightCommandPressFlagsRaw)
        press.post(tap: .cghidEventTap)

        try await Task.sleep(for: .milliseconds(50))

        guard let release = CGEvent(
            keyboardEventSource: nil,
            virtualKey: VoiceAudioConstants.rightCommandKeyCode,
            keyDown: false
        ) else {
            throw LabError.message("无法创建右 Command 释放事件")
        }
        release.type = .flagsChanged
        release.flags = []
        release.post(tap: .cghidEventTap)
    }

    @MainActor
    static func toggleRightCommandSyncIfTrusted() {
        guard AXIsProcessTrusted() else { return }
        guard let press = CGEvent(
            keyboardEventSource: nil,
            virtualKey: VoiceAudioConstants.rightCommandKeyCode,
            keyDown: true
        ), let release = CGEvent(
            keyboardEventSource: nil,
            virtualKey: VoiceAudioConstants.rightCommandKeyCode,
            keyDown: false
        ) else {
            return
        }
        press.type = .flagsChanged
        press.flags = CGEventFlags(rawValue: VoiceAudioConstants.rightCommandPressFlagsRaw)
        press.post(tap: .cghidEventTap)

        usleep(25_000)

        release.type = .flagsChanged
        release.flags = []
        release.post(tap: .cghidEventTap)
    }
}

@MainActor
final class MacHostVoiceSession {
    struct Result {
        let active: Bool
        let micInstalled: Bool
        let error: String?
    }

    private final class ActiveRingBox: @unchecked Sendable {
        private let lock: UnsafeMutablePointer<os_unfair_lock>
        private var ring: VoicePCMRingBuffer?

        init() {
            lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
            lock.initialize(to: os_unfair_lock())
        }

        deinit {
            lock.deinitialize(count: 1)
            lock.deallocate()
        }

        func set(_ newValue: VoicePCMRingBuffer?) {
            os_unfair_lock_lock(lock)
            ring = newValue
            os_unfair_lock_unlock(lock)
        }

        func enqueue(_ data: Data, sampleRate: Int) {
            os_unfair_lock_lock(lock)
            let current = ring
            os_unfair_lock_unlock(lock)
            current?.enqueue(int16Data: data, sourceSampleRate: sampleRate)
        }
    }

    private(set) var isActive = false
    private var doubaoToggledOn = false
    private var previousDefaultInputID: AudioDeviceID?
    private var feeder: MacVirtualMicFeeder?
    private var pendingStopTask: Task<Void, Never>?
    private let activeRingBox = ActiveRingBox()

    nonisolated init() {}

    nonisolated func receiveAudioPacket(_ data: Data) {
        guard let packet = VoiceAudioPacket.decode(data) else { return }
        activeRingBox.enqueue(packet.pcm16Data, sampleRate: packet.sampleRate)
    }

    func start() async -> Result {
        pendingStopTask?.cancel()
        pendingStopTask = nil

        guard let micID = MacVirtualMicDiscovery.findKKRemoteMicDeviceID() else {
            stopFeederAndRestoreDefaultInput()
            isActive = false
            doubaoToggledOn = false
            return Result(
                active: false,
                micInstalled: false,
                error: "Mac 端尚未安装 KKRemote 虚拟麦克风，请在 Mac 端点击安装后重试"
            )
        }

        guard AXIsProcessTrusted() else {
            stopFeederAndRestoreDefaultInput()
            isActive = false
            doubaoToggledOn = false
            return Result(
                active: false,
                micInstalled: true,
                error: "Mac 端缺少辅助功能权限，无法触发右 Command 唤起豆包语音"
            )
        }

        if previousDefaultInputID == nil,
           let currentDefault = MacVirtualMicDiscovery.currentDefaultInputDevice(),
           currentDefault != micID {
            previousDefaultInputID = currentDefault
        }

        let switchStatus = MacVirtualMicDiscovery.setDefaultInputDevice(micID)
        guard switchStatus == noErr else {
            let saved = previousDefaultInputID
            previousDefaultInputID = nil
            if let saved { MacVirtualMicDiscovery.setDefaultInputDevice(saved) }
            isActive = false
            return Result(
                active: false,
                micInstalled: true,
                error: "无法切换系统默认输入设备到 KKRemote 虚拟麦克风（错误码 \(switchStatus)）"
            )
        }

        let startedFreshFeeder: Bool
        if let existingFeeder = feeder {
            setActiveRingBuffer(existingFeeder.ringBuffer)
            startedFreshFeeder = false
        } else {
            do {
                let newFeeder = try MacVirtualMicFeeder(deviceID: micID)
                feeder = newFeeder
                setActiveRingBuffer(newFeeder.ringBuffer)
                startedFreshFeeder = true
            } catch {
                stopFeederAndRestoreDefaultInput()
                isActive = false
                doubaoToggledOn = false
                return Result(active: false, micInstalled: true, error: error.localizedDescription)
            }
        }

        if startedFreshFeeder {
            try? await Task.sleep(for: .milliseconds(60))
        }

        if !doubaoToggledOn {
            do {
                try await MacDoubaoHotkey.toggleRightCommand()
                doubaoToggledOn = true
            } catch {
                stopFeederAndRestoreDefaultInput()
                isActive = false
                return Result(active: false, micInstalled: true, error: error.localizedDescription)
            }
        }

        isActive = true
        return Result(active: true, micInstalled: true, error: nil)
    }

    func stop(triggerToggle: Bool = true) async -> Result {
        let installed = MacVirtualMicDiscovery.isInstalled
        guard isActive || doubaoToggledOn || feeder != nil else {
            return Result(active: false, micInstalled: installed, error: nil)
        }

        isActive = false
        pendingStopTask?.cancel()

        var stopError: String?
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .milliseconds(140))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            if triggerToggle && self.doubaoToggledOn {
                self.doubaoToggledOn = false
                do {
                    try await MacDoubaoHotkey.toggleRightCommand()
                } catch {
                    stopError = error.localizedDescription
                }
            }

            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            self.stopFeederAndRestoreDefaultInput()
        }
        pendingStopTask = task
        await task.value
        if pendingStopTask == task {
            pendingStopTask = nil
        }

        return Result(active: isActive, micInstalled: MacVirtualMicDiscovery.isInstalled, error: stopError)
    }

    func forceCleanupOnDisconnect() {
        pendingStopTask?.cancel()
        pendingStopTask = nil
        let shouldToggleOff = isActive || doubaoToggledOn
        isActive = false
        doubaoToggledOn = false
        stopFeederAndRestoreDefaultInput()
        if shouldToggleOff {
            MacDoubaoHotkey.toggleRightCommandSyncIfTrusted()
        }
    }

    private func setActiveRingBuffer(_ ring: VoicePCMRingBuffer?) {
        activeRingBox.set(ring)
    }

    private func stopFeederAndRestoreDefaultInput() {
        setActiveRingBuffer(nil)
        feeder?.stop()
        feeder = nil
        if let saved = previousDefaultInputID {
            previousDefaultInputID = nil
            MacVirtualMicDiscovery.setDefaultInputDevice(saved)
        }
    }
}
#endif

#if os(iOS) && canImport(AVFoundation)
import AVFoundation

final class IOSVoiceInputEngine: @unchecked Sendable {
    var onPacket: ((Data) -> Void)?
    var onLevel: ((Double) -> Void)?
    var onError: ((String) -> Void)?

    private let stateQueue = DispatchQueue(label: "kkremote.ios.voice.input")
    private var audioEngine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var pendingSamples: [Int16] = []
    private var sequence: UInt32 = 0
    private var lastLevelAt: TimeInterval = 0
    private var active = false

    func start() async throws {
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            throw LabError.message("请在 iPhone / iPad 设置中允许 KKRemote 使用麦克风")
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setPreferredSampleRate(Double(VoiceAudioConstants.defaultSampleRate))
        try session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LabError.message("无法获取设备麦克风输入格式")
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(VoiceAudioConstants.defaultSampleRate),
            channels: 1,
            interleaved: true
        ) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LabError.message("无法初始化 48 kHz 单声道语音格式")
        }
        guard let audioConverter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            throw LabError.message("无法创建麦克风采样率转换器")
        }

        stateQueue.sync {
            self.pendingSamples.removeAll(keepingCapacity: true)
            self.sequence = 0
            self.lastLevelAt = 0
            self.converter = audioConverter
            self.audioEngine = engine
            self.active = true
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.processInputBuffer(buffer, inputFormat: inputFormat, targetFormat: targetFormat)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw LabError.message("无法启动麦克风采集：\(error.localizedDescription)")
        }
    }

    func stop() {
        var engineToStop: AVAudioEngine?
        stateQueue.sync {
            guard self.active || self.audioEngine != nil else { return }
            self.active = false
            engineToStop = self.audioEngine
            self.audioEngine = nil
            self.converter = nil
            if !self.pendingSamples.isEmpty && self.pendingSamples.count <= VoiceAudioPacket.maxSamples {
                let tail = self.pendingSamples
                self.pendingSamples.removeAll(keepingCapacity: false)
                let packet = VoiceAudioPacket.encode(
                    samples: tail,
                    sampleRate: VoiceAudioConstants.defaultSampleRate,
                    sequence: self.sequence
                )
                self.sequence &+= 1
                self.onPacket?(packet)
            } else {
                self.pendingSamples.removeAll(keepingCapacity: false)
            }
        }
        if let engineToStop {
            engineToStop.inputNode.removeTap(onBus: 0)
            engineToStop.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func processInputBuffer(
        _ buffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat
    ) {
        var packetsToSend: [Data] = []
        var levelToEmit: Double?
        var packetCallback: ((Data) -> Void)?
        var levelCallback: ((Double) -> Void)?

        stateQueue.sync {
            guard self.active, let converter = self.converter else { return }
            let ratio = targetFormat.sampleRate / max(1.0, inputFormat.sampleRate)
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
            guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return
            }

            var consumed = false
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error,
                  conversionError == nil,
                  outputBuffer.frameLength > 0,
                  let int16ChannelData = outputBuffer.int16ChannelData else {
                return
            }

            let count = Int(outputBuffer.frameLength)
            let ptr = int16ChannelData[0]
            self.pendingSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))

            let frameSize = VoiceAudioConstants.packetFrameCount
            let now = ProcessInfo.processInfo.systemUptime
            while self.pendingSamples.count >= frameSize {
                let chunk = Array(self.pendingSamples.prefix(frameSize))
                self.pendingSamples.removeFirst(frameSize)
                let packet = VoiceAudioPacket.encode(
                    samples: chunk,
                    sampleRate: VoiceAudioConstants.defaultSampleRate,
                    sequence: self.sequence
                )
                self.sequence &+= 1
                packetsToSend.append(packet)

                if now - self.lastLevelAt >= 1.0 / 15.0 {
                    self.lastLevelAt = now
                    levelToEmit = VoiceAudioPacket.normalizedRMS(int16Samples: chunk)
                }
            }
            packetCallback = self.onPacket
            levelCallback = self.onLevel
        }

        for packet in packetsToSend {
            packetCallback?(packet)
        }
        if let levelToEmit {
            levelCallback?(levelToEmit)
        }
    }
}
#endif
