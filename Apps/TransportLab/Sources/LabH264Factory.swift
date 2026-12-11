import Foundation
import VideoToolbox
import WebRTC

/// SDK defaults can limit macOS to Level 3.1 and iOS peers to 4.1, below 1440p60 / 4K60.
/// Advertise High 5.2 (4K) / High 5.1 (1440p) only after VT accepts a hardware session at that preset.
/// Negotiation still chooses the peer's supported level; no SDP profile rewriting.
enum LabH264Capabilities {
    private static func supportsHardwareProfile(width: Int32, height: Int32, profileLevel: CFString) -> Bool {
        var session: VTCompressionSession?
        let specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        guard VTCompressionSessionCreate(
            allocator: nil, width: width, height: height, codecType: kCMVideoCodecType_H264,
            encoderSpecification: specification, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session
        ) == noErr, let session else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        let settings: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_ProfileLevel, profileLevel),
            (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_ExpectedFrameRate, 60 as CFNumber)
        ]
        return settings.allSatisfy({ VTSessionSetProperty(session, key: $0.0, value: $0.1) == noErr })
            && VTCompressionSessionPrepareToEncodeFrames(session) == noErr
    }

    static let codecs: [RTCVideoCodecInfo] = {
        let defaults = RTCVideoEncoderFactoryH264().supportedCodecs()
        guard VTIsHardwareDecodeSupported(kCMVideoCodecType_H264) else { return defaults }
        let candidates: [(width: Int32, height: Int32, profileLevel: CFString, profileID: String)] = [
            (3840, 2160, kVTProfileLevel_H264_High_5_2, "640c34"),
            (2560, 1440, kVTProfileLevel_H264_High_5_1, "640c33")
        ]
        let supported = candidates.compactMap { candidate -> RTCVideoCodecInfo? in
            guard supportsHardwareProfile(width: candidate.width, height: candidate.height, profileLevel: candidate.profileLevel) else {
                return nil
            }
            return RTCVideoCodecInfo(name: "H264", parameters: [
                "profile-level-id": candidate.profileID,
                "level-asymmetry-allowed": "1",
                "packetization-mode": "1"
            ])
        }
        return supported + defaults
    }()
}

final class LabH264EncoderFactory: NSObject, RTCVideoEncoderFactory {
    private let native = RTCVideoEncoderFactoryH264()
    let telemetry: EncoderTelemetry
    init(telemetry: EncoderTelemetry) { self.telemetry = telemetry }
    func supportedCodecs() -> [RTCVideoCodecInfo] { LabH264Capabilities.codecs }
    func createEncoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoEncoder)? {
        guard let encoder = native.createEncoder(info) else { return nil }
        return MeasuredH264Encoder(native: encoder, telemetry: telemetry)
    }
}

final class LabH264DecoderFactory: NSObject, RTCVideoDecoderFactory {
    private let native = RTCVideoDecoderFactoryH264()
    private let telemetry: ReceiverTelemetry?
    init(telemetry: ReceiverTelemetry? = nil) { self.telemetry = telemetry }
    func supportedCodecs() -> [RTCVideoCodecInfo] { LabH264Capabilities.codecs }
    func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? {
        guard let decoder = native.createDecoder(info) else { return nil }
        if let telemetry { return MeasuredVideoDecoder(native: decoder, telemetry: telemetry) }
        return decoder
    }
}
