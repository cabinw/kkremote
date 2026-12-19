import Foundation
import os

enum DesktopAudioConstants {
    static let defaultSampleRate = 48_000
    static let defaultChannelCount = 2
    static let packetFrameCount = 960 // 20 ms at 48 kHz
    static let maxFrames = 4_800
}

struct DesktopAudioPacket: Equatable {
    static let magic: UInt16 = 0x414B // "KA" little-endian
    static let version: UInt8 = 1
    static let headerBytes = 12
    static let validSampleRateRange = 8_000...96_000

    let channels: Int
    let sampleRate: Int
    let sequence: UInt32
    let pcm16Data: Data

    static func encode(interleavedInt16: [Int16], channels: Int, sampleRate: Int, sequence: UInt32) -> Data {
        var data = Data(capacity: headerBytes + interleavedInt16.count * 2)
        appendLittleEndian(magic, to: &data)
        data.append(version)
        data.append(UInt8(clamping: max(0, channels)))
        appendLittleEndian(UInt32(clamping: max(0, sampleRate)), to: &data)
        appendLittleEndian(sequence, to: &data)
        for sample in interleavedInt16 {
            appendLittleEndian(UInt16(bitPattern: sample), to: &data)
        }
        return data
    }

    static func decode(_ data: Data) -> DesktopAudioPacket? {
        guard data.count >= headerBytes else { return nil }
        let bytes = [UInt8](data.prefix(headerBytes))
        let packetMagic = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        guard packetMagic == magic, bytes[2] == version else { return nil }
        let channels = Int(bytes[3])
        guard channels == 1 || channels == 2 else { return nil }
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
        let frameByteSize = channels * 2
        guard !payload.isEmpty, payload.count % frameByteSize == 0 else { return nil }
        let frameCount = payload.count / frameByteSize
        guard (1...DesktopAudioConstants.maxFrames).contains(frameCount) else { return nil }
        return DesktopAudioPacket(channels: channels, sampleRate: sampleRate, sequence: sequence, pcm16Data: payload)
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

/// Real-time-safe stereo Float32 ring buffer with prefill, overflow trimming, linear resampling,
/// and short fade-in/fade-out envelopes to eliminate clicks on start/underrun.
final class DesktopStereoPCMRingBuffer: @unchecked Sendable {
    static let capacityFrames = 48_000
    static let maxQueuedFrames = 9_600 // 200 ms at 48 kHz
    static let prefillFrames = 1_920 // 40 ms at 48 kHz
    static let fadeFrames = 64

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let storage: UnsafeMutablePointer<Float> // interleaved L/R
    private var readFrame = 0
    private var writeFrame = 0
    private var availableFrames = 0
    private var isPrefilling = true
    private var fadeInRemaining = 0
    private var lastLeft: Float = 0
    private var lastRight: Float = 0

    init() {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        storage = UnsafeMutablePointer<Float>.allocate(capacity: Self.capacityFrames * 2)
        storage.initialize(repeating: 0, count: Self.capacityFrames * 2)
    }

    deinit {
        storage.deinitialize(count: Self.capacityFrames * 2)
        storage.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    func enqueue(
        int16Data: Data,
        channels: Int,
        sourceSampleRate: Int,
        targetSampleRate: Int = DesktopAudioConstants.defaultSampleRate
    ) {
        guard (channels == 1 || channels == 2), sourceSampleRate > 0, targetSampleRate > 0 else { return }
        let frameByteSize = channels * 2
        let srcFrames = int16Data.count / frameByteSize
        guard srcFrames > 0 else { return }

        var leftSamples = [Float](repeating: 0, count: srcFrames)
        var rightSamples = [Float](repeating: 0, count: srcFrames)
        int16Data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            if channels == 1 {
                for i in 0..<srcFrames {
                    let lo = UInt16(bytes[i * 2])
                    let hi = UInt16(bytes[i * 2 + 1]) << 8
                    let value = Float(Int16(bitPattern: lo | hi)) / 32_768.0
                    leftSamples[i] = value
                    rightSamples[i] = value
                }
            } else {
                for i in 0..<srcFrames {
                    let base = i * 4
                    let lLo = UInt16(bytes[base])
                    let lHi = UInt16(bytes[base + 1]) << 8
                    let rLo = UInt16(bytes[base + 2])
                    let rHi = UInt16(bytes[base + 3]) << 8
                    leftSamples[i] = Float(Int16(bitPattern: lLo | lHi)) / 32_768.0
                    rightSamples[i] = Float(Int16(bitPattern: rLo | rHi)) / 32_768.0
                }
            }
        }

        let outLeft: [Float]
        let outRight: [Float]
        if sourceSampleRate == targetSampleRate {
            outLeft = leftSamples
            outRight = rightSamples
        } else {
            let outFrames = max(1, Int((Double(srcFrames) * Double(targetSampleRate) / Double(sourceSampleRate)).rounded()))
            var resL = [Float](repeating: 0, count: outFrames)
            var resR = [Float](repeating: 0, count: outFrames)
            let ratio = Double(sourceSampleRate) / Double(targetSampleRate)
            for i in 0..<outFrames {
                let srcPos = Double(i) * ratio
                let idx0 = min(srcFrames - 1, Int(srcPos))
                let idx1 = min(srcFrames - 1, idx0 + 1)
                let frac = Float(srcPos - Double(idx0))
                resL[i] = leftSamples[idx0] * (1.0 - frac) + leftSamples[idx1] * frac
                resR[i] = rightSamples[idx0] * (1.0 - frac) + rightSamples[idx1] * frac
            }
            outLeft = resL
            outRight = resR
        }

        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        pushLocked(left: outLeft, right: outRight)
    }

    func tryPopStereoNonInterleaved(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        guard os_unfair_lock_trylock(lock) else {
            left.update(repeating: 0, count: frameCount)
            right.update(repeating: 0, count: frameCount)
            return
        }
        defer { os_unfair_lock_unlock(lock) }

        if isPrefilling {
            if availableFrames >= Self.prefillFrames {
                isPrefilling = false
                fadeInRemaining = Self.fadeFrames
            } else {
                left.update(repeating: 0, count: frameCount)
                right.update(repeating: 0, count: frameCount)
                lastLeft = 0
                lastRight = 0
                return
            }
        }

        let toRead = min(availableFrames, frameCount)
        for i in 0..<toRead {
            let slot = ((readFrame + i) % Self.capacityFrames) * 2
            var l = storage[slot]
            var r = storage[slot + 1]
            if fadeInRemaining > 0 {
                let gain = Float(Self.fadeFrames - fadeInRemaining + 1) / Float(Self.fadeFrames)
                l *= gain
                r *= gain
                fadeInRemaining -= 1
            }
            left[i] = l
            right[i] = r
        }
        if toRead > 0 {
            readFrame = (readFrame + toRead) % Self.capacityFrames
            availableFrames -= toRead
            lastLeft = left[toRead - 1]
            lastRight = right[toRead - 1]
        }

        if toRead < frameCount {
            let remaining = frameCount - toRead
            let fadeCount = min(remaining, Self.fadeFrames)
            for j in 0..<fadeCount {
                let gain = 1.0 - Float(j + 1) / Float(fadeCount)
                left[toRead + j] = lastLeft * gain
                right[toRead + j] = lastRight * gain
            }
            if remaining > fadeCount {
                (left + toRead + fadeCount).update(repeating: 0, count: remaining - fadeCount)
                (right + toRead + fadeCount).update(repeating: 0, count: remaining - fadeCount)
            }
            lastLeft = 0
            lastRight = 0
            isPrefilling = true
        }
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
            if availableFrames >= Self.prefillFrames {
                isPrefilling = false
                fadeInRemaining = Self.fadeFrames
            } else {
                buffer.update(repeating: 0, count: totalFloats)
                lastLeft = 0
                lastRight = 0
                return
            }
        }

        let toRead = min(availableFrames, frameCount)
        for i in 0..<toRead {
            let slot = ((readFrame + i) % Self.capacityFrames) * 2
            var l = storage[slot]
            var r = storage[slot + 1]
            if fadeInRemaining > 0 {
                let gain = Float(Self.fadeFrames - fadeInRemaining + 1) / Float(Self.fadeFrames)
                l *= gain
                r *= gain
                fadeInRemaining -= 1
            }
            buffer[i * 2] = l
            buffer[i * 2 + 1] = r
        }
        if toRead > 0 {
            readFrame = (readFrame + toRead) % Self.capacityFrames
            availableFrames -= toRead
            lastLeft = buffer[(toRead - 1) * 2]
            lastRight = buffer[(toRead - 1) * 2 + 1]
        }

        if toRead < frameCount {
            let remaining = frameCount - toRead
            let fadeCount = min(remaining, Self.fadeFrames)
            for j in 0..<fadeCount {
                let gain = 1.0 - Float(j + 1) / Float(fadeCount)
                buffer[(toRead + j) * 2] = lastLeft * gain
                buffer[(toRead + j) * 2 + 1] = lastRight * gain
            }
            if remaining > fadeCount {
                (buffer + (toRead + fadeCount) * 2).update(repeating: 0, count: (remaining - fadeCount) * 2)
            }
            lastLeft = 0
            lastRight = 0
            isPrefilling = true
        }
    }

    func reset() {
        os_unfair_lock_lock(lock)
        readFrame = 0
        writeFrame = 0
        availableFrames = 0
        isPrefilling = true
        fadeInRemaining = 0
        lastLeft = 0
        lastRight = 0
        os_unfair_lock_unlock(lock)
    }

    var queuedFrameCount: Int {
        os_unfair_lock_lock(lock)
        let value = availableFrames
        os_unfair_lock_unlock(lock)
        return value
    }

    private func pushLocked(left: [Float], right: [Float]) {
        let frameCount = min(left.count, right.count)
        guard frameCount > 0 else { return }
        let startIdx: Int
        if frameCount >= Self.maxQueuedFrames {
            readFrame = 0
            writeFrame = 0
            availableFrames = 0
            startIdx = frameCount - Self.maxQueuedFrames
        } else {
            if availableFrames + frameCount > Self.maxQueuedFrames {
                let overflow = availableFrames + frameCount - Self.maxQueuedFrames
                readFrame = (readFrame + overflow) % Self.capacityFrames
                availableFrames -= overflow
            }
            startIdx = 0
        }

        for i in startIdx..<frameCount {
            let slot = writeFrame * 2
            storage[slot] = left[i]
            storage[slot + 1] = right[i]
            writeFrame = (writeFrame + 1) % Self.capacityFrames
        }
        availableFrames += (frameCount - startIdx)

        if isPrefilling && availableFrames >= Self.prefillFrames {
            isPrefilling = false
            fadeInRemaining = Self.fadeFrames
        }
    }
}

#if os(macOS) && canImport(CoreMedia) && canImport(AVFoundation)
import CoreMedia
import AVFoundation

/// Accumulates ScreenCaptureKit audio sample buffers (Float32 or Int16, interleaved or
/// non-interleaved, mono or stereo) into 20 ms stereo Int16 `DesktopAudioPacket` chunks.
final class MacDesktopAudioPacker {
    private static let silenceThreshold: Int16 = 2
    private static let silentChunkLimit = 15 // ~300 ms before gating

    private var pendingSamples: [Int16] = [] // interleaved stereo
    private var currentSampleRate = DesktopAudioConstants.defaultSampleRate
    private var sequence: UInt32 = 0
    private var consecutiveSilentChunks = 0

    func process(sampleBuffer: CMSampleBuffer, emit: (Data) -> Void) {
        guard sampleBuffer.isValid,
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        let asbd = asbdPtr.pointee
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        let channels = Int(asbd.mChannelsPerFrame)
        guard frameCount > 0, channels >= 1 else { return }

        let sampleRate = Int(asbd.mSampleRate.rounded())
        if DesktopAudioPacket.validSampleRateRange.contains(sampleRate) {
            if sampleRate != currentSampleRate && !pendingSamples.isEmpty {
                pendingSamples.removeAll(keepingCapacity: true)
            }
            currentSampleRate = sampleRate
        }

        // Query exact AudioBufferList byte size first (handles non-interleaved multi-buffer stereo).
        var bufferListSizeNeeded = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr || sizeStatus == kCMSampleBufferError_BufferHasNoSampleSizes,
              bufferListSizeNeeded >= MemoryLayout<AudioBufferList>.size else {
            return
        }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPointer = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let fillStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPointer,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fillStatus == noErr else { return }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = asbd.mBitsPerChannel
        let buffers = UnsafeMutableAudioBufferListPointer(ablPointer)
        guard !buffers.isEmpty else { return }

        if isFloat && bits == 32 {
            appendFloat32(buffers: buffers, frameCount: frameCount, channels: channels, nonInterleaved: isNonInterleaved)
        } else if isSignedInt && bits == 16 {
            appendInt16(buffers: buffers, frameCount: frameCount, channels: channels, nonInterleaved: isNonInterleaved)
        } else {
            return
        }

        let chunkSamples = DesktopAudioConstants.packetFrameCount * DesktopAudioConstants.defaultChannelCount
        while pendingSamples.count >= chunkSamples {
            let chunk = Array(pendingSamples.prefix(chunkSamples))
            pendingSamples.removeFirst(chunkSamples)

            var maxAbs: Int32 = 0
            for s in chunk {
                let v = abs(Int32(s))
                if v > maxAbs { maxAbs = v }
            }
            if maxAbs <= Int32(Self.silenceThreshold) {
                consecutiveSilentChunks += 1
                if consecutiveSilentChunks > Self.silentChunkLimit {
                    continue
                }
            } else {
                consecutiveSilentChunks = 0
            }

            let packet = DesktopAudioPacket.encode(
                interleavedInt16: chunk,
                channels: DesktopAudioConstants.defaultChannelCount,
                sampleRate: currentSampleRate,
                sequence: sequence
            )
            sequence &+= 1
            emit(packet)
        }
    }

    func reset() {
        pendingSamples.removeAll(keepingCapacity: false)
        sequence = 0
        consecutiveSilentChunks = 0
    }

    private func clampFloatToInt16(_ value: Float) -> Int16 {
        guard value.isFinite else { return 0 }
        let clamped = max(-1.0, min(1.0, value))
        return Int16(max(-32_768, min(32_767, Int((clamped * 32_767.0).rounded()))))
    }

    private func appendFloat32(
        buffers: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        channels: Int,
        nonInterleaved: Bool
    ) {
        pendingSamples.reserveCapacity(pendingSamples.count + frameCount * 2)
        if nonInterleaved {
            guard let leftRaw = buffers[0].mData else { return }
            let leftPtr = leftRaw.assumingMemoryBound(to: Float.self)
            let rightPtr: UnsafeMutablePointer<Float>
            if channels >= 2, buffers.count >= 2, let rightRaw = buffers[1].mData {
                rightPtr = rightRaw.assumingMemoryBound(to: Float.self)
            } else {
                rightPtr = leftPtr
            }
            let maxFramesLeft = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
            let maxFramesRight = (channels >= 2 && buffers.count >= 2)
                ? Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size
                : maxFramesLeft
            let count = min(frameCount, min(maxFramesLeft, maxFramesRight))
            for i in 0..<count {
                pendingSamples.append(clampFloatToInt16(leftPtr[i]))
                pendingSamples.append(clampFloatToInt16(rightPtr[i]))
            }
        } else {
            guard let raw = buffers[0].mData else { return }
            let ptr = raw.assumingMemoryBound(to: Float.self)
            let availableFrames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let count = min(frameCount, availableFrames)
            for i in 0..<count {
                let base = i * channels
                let l = clampFloatToInt16(ptr[base])
                let r = channels >= 2 ? clampFloatToInt16(ptr[base + 1]) : l
                pendingSamples.append(l)
                pendingSamples.append(r)
            }
        }
    }

    private func appendInt16(
        buffers: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        channels: Int,
        nonInterleaved: Bool
    ) {
        pendingSamples.reserveCapacity(pendingSamples.count + frameCount * 2)
        if nonInterleaved {
            guard let leftRaw = buffers[0].mData else { return }
            let leftPtr = leftRaw.assumingMemoryBound(to: Int16.self)
            let rightPtr: UnsafeMutablePointer<Int16>
            if channels >= 2, buffers.count >= 2, let rightRaw = buffers[1].mData {
                rightPtr = rightRaw.assumingMemoryBound(to: Int16.self)
            } else {
                rightPtr = leftPtr
            }
            let maxFramesLeft = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
            let maxFramesRight = (channels >= 2 && buffers.count >= 2)
                ? Int(buffers[1].mDataByteSize) / MemoryLayout<Int16>.size
                : maxFramesLeft
            let count = min(frameCount, min(maxFramesLeft, maxFramesRight))
            for i in 0..<count {
                pendingSamples.append(leftPtr[i])
                pendingSamples.append(rightPtr[i])
            }
        } else {
            guard let raw = buffers[0].mData else { return }
            let ptr = raw.assumingMemoryBound(to: Int16.self)
            let availableFrames = Int(buffers[0].mDataByteSize) / (MemoryLayout<Int16>.size * channels)
            let count = min(frameCount, availableFrames)
            for i in 0..<count {
                let base = i * channels
                let l = ptr[base]
                let r = channels >= 2 ? ptr[base + 1] : l
                pendingSamples.append(l)
                pendingSamples.append(r)
            }
        }
    }
}
#endif

#if os(iOS) && canImport(AVFoundation)
import AVFoundation

private final class DesktopAudioFlagBox: @unchecked Sendable {
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var value: Bool

    init(_ initial: Bool) {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        value = initial
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    func get() -> Bool {
        os_unfair_lock_lock(lock)
        let current = value
        os_unfair_lock_unlock(lock)
        return current
    }

    func set(_ next: Bool) {
        os_unfair_lock_lock(lock)
        value = next
        os_unfair_lock_unlock(lock)
    }
}

/// Plays incoming Mac `DesktopAudioPacket` chunks on iOS using `AVAudioEngine` + `AVAudioSourceNode`.
/// Suspends gracefully without deactivating `AVAudioSession` when voice input switches to `.playAndRecord`.
final class IOSDesktopAudioPlayer: @unchecked Sendable {
    private let stateQueue = DispatchQueue(label: "kkremote.ios.desktop.audio")
    private let ringBuffer = DesktopStereoPCMRingBuffer()
    private let mutedFlag = DesktopAudioFlagBox(false)
    private let suspendedFlag = DesktopAudioFlagBox(false)

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var outputSampleRate: Int = DesktopAudioConstants.defaultSampleRate
    private var isStarted = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?

    func start(muted: Bool, suspendedForVoice: Bool) {
        mutedFlag.set(muted)
        suspendedFlag.set(suspendedForVoice)
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = true
            self.installObserversLocked()
            if !suspendedForVoice {
                self.startEngineLocked()
            }
        }
    }

    func receivePacket(_ data: Data) {
        guard !mutedFlag.get(), !suspendedFlag.get() else { return }
        guard let packet = DesktopAudioPacket.decode(data) else { return }
        let targetRate = stateQueue.sync { outputSampleRate }
        ringBuffer.enqueue(
            int16Data: packet.pcm16Data,
            channels: packet.channels,
            sourceSampleRate: packet.sampleRate,
            targetSampleRate: targetRate
        )
    }

    func setMuted(_ muted: Bool) {
        mutedFlag.set(muted)
        if muted {
            ringBuffer.reset()
        }
    }

    func setSuspendedForVoice(_ suspended: Bool) {
        suspendedFlag.set(suspended)
        stateQueue.async { [weak self] in
            guard let self else { return }
            if suspended {
                // Stop engine and clear buffer without deactivating AVAudioSession so
                // IOSVoiceInputEngine can immediately take over with .playAndRecord.
                self.stopEngineOnlyLocked()
                self.ringBuffer.reset()
            } else if self.isStarted {
                self.ringBuffer.reset()
                self.startEngineLocked()
            }
        }
    }

    func stop() {
        suspendedFlag.set(false)
        stateQueue.async { [weak self] in
            guard let self else { return }
            self.isStarted = false
            self.removeObserversLocked()
            self.stopEngineOnlyLocked()
            self.ringBuffer.reset()
        }
    }

    private func startEngineLocked() {
        guard isStarted, !suspendedFlag.get() else { return }
        if let engine, engine.isRunning { return }
        stopEngineOnlyLocked()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setPreferredSampleRate(Double(DesktopAudioConstants.defaultSampleRate))
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        } catch {
            NSLog("[DesktopAudio] AVAudioSession configure failed: %@", error.localizedDescription)
        }

        let engine = AVAudioEngine()
        let hwRate = session.sampleRate > 0 ? session.sampleRate : Double(DesktopAudioConstants.defaultSampleRate)
        let formatRate = DesktopAudioPacket.validSampleRateRange.contains(Int(hwRate.rounded()))
            ? hwRate
            : Double(DesktopAudioConstants.defaultSampleRate)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: formatRate,
            channels: AVAudioChannelCount(DesktopAudioConstants.defaultChannelCount),
            interleaved: false
        ) else {
            return
        }
        outputSampleRate = Int(formatRate.rounded())

        let bufferRef = self.ringBuffer
        let muteRef = self.mutedFlag
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            guard frames > 0, abl.count >= 2,
                  let leftRaw = abl[0].mData,
                  let rightRaw = abl[1].mData else {
                for i in 0..<abl.count {
                    if let raw = abl[i].mData {
                        memset(raw, 0, Int(abl[i].mDataByteSize))
                    }
                }
                return noErr
            }
            let leftPtr = leftRaw.assumingMemoryBound(to: Float.self)
            let rightPtr = rightRaw.assumingMemoryBound(to: Float.self)
            if muteRef.get() {
                leftPtr.update(repeating: 0, count: frames)
                rightPtr.update(repeating: 0, count: frames)
                return noErr
            }
            bufferRef.tryPopStereoNonInterleaved(left: leftPtr, right: rightPtr, frameCount: frames)
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
            self.engine = engine
            self.sourceNode = node
        } catch {
            NSLog("[DesktopAudio] AVAudioEngine start failed: %@", error.localizedDescription)
            engine.stop()
        }
    }

    private func stopEngineOnlyLocked() {
        if let engine {
            engine.stop()
            if let sourceNode {
                engine.detach(sourceNode)
            }
        }
        sourceNode = nil
        engine = nil
    }

    private func installObserversLocked() {
        guard interruptionObserver == nil else { return }
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self,
                  let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            self.stateQueue.async {
                if type == .began {
                    self.stopEngineOnlyLocked()
                    self.ringBuffer.reset()
                } else if type == .ended, self.isStarted, !self.suspendedFlag.get() {
                    self.ringBuffer.reset()
                    self.startEngineLocked()
                }
            }
        }
        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.stateQueue.async {
                guard self.isStarted, !self.suspendedFlag.get() else { return }
                self.stopEngineOnlyLocked()
                self.ringBuffer.reset()
                self.startEngineLocked()
            }
        }
    }

    private func removeObserversLocked() {
        let center = NotificationCenter.default
        if let interruptionObserver {
            center.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if let routeObserver {
            center.removeObserver(routeObserver)
            self.routeObserver = nil
        }
    }
}
#endif
