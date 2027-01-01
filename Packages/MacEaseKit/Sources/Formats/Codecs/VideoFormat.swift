import CoreMedia
import Foundation

/// Bridges `MediaTrack` and CoreMedia video format descriptions.
public enum VideoFormat {
    private static let startCode: [UInt8] = [0, 0, 1]
    private static let vopStartCode: UInt8 = 0xB6
    private static let avcLengthSize = 4
    private static let reservedLengthBits: UInt8 = 0xFC
    private static let reservedCountBits: UInt8 = 0xE0
    private static let avcSequenceParameterSet: UInt8 = 7
    private static let avcPictureParameterSet: UInt8 = 8
    private static let maximumSequenceSets = 31
    private static let minimumHEVCParameterSets = 3
    private static let maximumHEVCParameterSets = 64

    public static func containsAlpha(_ format: CMFormatDescription) -> Bool {
        if let declared = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool
        {
            return declared
        }
        let subtype = CMFormatDescriptionGetMediaSubType(format)
        return subtype == kCMVideoCodecType_AppleProRes4444 || subtype == kCMVideoCodecType_AppleProRes4444XQ
            || subtype == kCMVideoCodecType_HEVCWithAlpha
    }

    public static func codecType(_ codec: MediaCodec) -> CMVideoCodecType? {
        switch codec {
        case .h264: kCMVideoCodecType_H264
        case .hevc: kCMVideoCodecType_HEVC
        case .mpeg4Part2: kCMVideoCodecType_MPEG4Video
        case .mjpeg: kCMVideoCodecType_JPEG
        case .av1: kCMVideoCodecType_AV1
        case .vp9: kCMVideoCodecType_VP9
        case .prores: kCMVideoCodecType_AppleProRes422
        default: nil
        }
    }

    public static func description(for track: MediaTrack) throws -> CMVideoFormatDescription {
        guard case .video(let width, let height) = track.kind, var codecType = codecType(track.codec) else {
            throw FormatError.unsupported(track.codec.displayName)
        }
        guard width > 0, height > 0, Int32(exactly: width) != nil, Int32(exactly: height) != nil else {
            throw FormatError.corrupt(
                String(localized: "Video dimensions out of range", comment: "Invalid video metadata"))
        }
        if track.codec == .prores, let fourCC = track.codecPrivate, fourCC.count == 4 {
            codecType = fourCC.reduce(0) { $0 << 8 | CMVideoCodecType($1) }
        }
        var atoms: [String: Data] = [:]
        switch (track.codec, track.codecPrivate) {
        case (.h264, let record?): atoms["avcC"] = record
        case (.hevc, let record?): atoms["hvcC"] = record
        case (.av1, let record?): atoms["av1C"] = record
        case (.mpeg4Part2, let header?): atoms["esds"] = ElementaryStream.videoDescriptor(header)
        case (.h264, nil), (.hevc, nil), (.av1, nil):
            throw FormatError.corrupt("\(track.codec.displayName) without decoder configuration")
        default: break
        }
        var geometryExtensions: [CFString: Any] = [:]
        if let geometry = track.displayGeometry,
            let spacing = geometry.pixelAspectRatio(width: width, height: height)
        {
            let aperture = geometry.cropRect(width: width, height: height)
            geometryExtensions[kCMFormatDescriptionExtension_CleanAperture] = [
                kCMFormatDescriptionKey_CleanApertureWidth: Int(aperture.width),
                kCMFormatDescriptionKey_CleanApertureHeight: Int(aperture.height),
                kCMFormatDescriptionKey_CleanApertureHorizontalOffset:
                    Double(geometry.cropLeft - geometry.cropRight) / 2,
                kCMFormatDescriptionKey_CleanApertureVerticalOffset:
                    Double(geometry.cropTop - geometry.cropBottom) / 2,
                kCMFormatDescriptionKey_CleanApertureHorizontalOffsetRational: [
                    geometry.cropLeft - geometry.cropRight, 2,
                ],
                kCMFormatDescriptionKey_CleanApertureVerticalOffsetRational: [
                    geometry.cropTop - geometry.cropBottom, 2,
                ],
            ]
            geometryExtensions[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: spacing.horizontal,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: spacing.vertical,
            ]
        }
        var extensions = geometryExtensions
        if !atoms.isEmpty { extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms }
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: nil, codecType: codecType, width: Int32(width), height: Int32(height),
            extensions: extensions as CFDictionary, formatDescriptionOut: &description
        )
        guard status == noErr, let description else { throw FormatError.corrupt("format description (\(status))") }
        guard track.codec == .hevc else { return description }
        var count = 0
        var nalUnitHeaderLength: Int32 = 0
        let parameterStatus = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            description, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &nalUnitHeaderLength)
        guard parameterStatus == noErr, (minimumHEVCParameterSets...maximumHEVCParameterSets).contains(count) else {
            throw FormatError.corrupt("HEVC parameter sets (\(parameterStatus))")
        }
        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        for index in 0..<count {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                description, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
            guard status == noErr, let pointer, size > 0 else {
                throw FormatError.corrupt("HEVC parameter set (\(status))")
            }
            pointers.append(pointer)
            sizes.append(size)
        }
        var parsed: CMFormatDescription?
        let parsedStatus = withExtendedLifetime(description) {
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: nil, parameterSetCount: count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: nalUnitHeaderLength, extensions: geometryExtensions as CFDictionary,
                formatDescriptionOut: &parsed)
        }
        guard parsedStatus == noErr, let parsed else {
            throw FormatError.corrupt("HEVC format description (\(parsedStatus))")
        }
        return parsed
    }

    public static func decoderConfiguration(of description: CMFormatDescription) -> Data? {
        let atoms =
            CMFormatDescriptionGetExtension(
                description, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms)
            as? [String: Any]
        return (atoms?["avcC"] ?? atoms?["hvcC"] ?? atoms?["av1C"]) as? Data
    }

    /// The bytes before the first VOP.
    public static func mpeg4Header(inKeyframe payload: Data) -> Data? {
        let bytes = [UInt8](payload)
        var index = 0
        while index + 3 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1, bytes[index + 3] == vopStartCode {
                return index > 0 ? Data(bytes[0..<index]) : nil
            }
            index += 1
        }
        return nil
    }

    public static func isAnnexB(_ payload: Data) -> Bool {
        payload.starts(with: [0, 0, 0, 1]) || payload.starts(with: startCode)
    }

    /// Start-code NAL units to 4-byte length prefixes.
    public static func lengthPrefixed(annexB payload: Data) throws -> Data {
        var output = Data()
        for unit in nalUnits(annexB: payload) {
            guard let length = UInt32(exactly: unit.count) else {
                throw FormatError.corrupt(
                    String(localized: "Video packet too large", comment: "Invalid video packet"))
            }
            output.appendBigEndian(length)
            output.append(contentsOf: unit)
        }
        return output
    }

    package static func nalUnits(annexB payload: Data) -> some Sequence<ArraySlice<UInt8>> {
        let bytes = [UInt8](payload)
        return sequence(state: (index: 0, start: Optional<Int>.none)) { state -> ArraySlice<UInt8>? in
            while state.index + 2 < bytes.count {
                let index = state.index
                state.index += 1
                guard bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 else { continue }
                let previous = state.start
                state.index = index + 3
                state.start = state.index
                if let previous {
                    let end = bytes[index - 1] == 0 ? index - 1 : index
                    return bytes[previous..<max(previous, end)]
                }
            }
            defer { state.start = nil }
            return state.start.map { bytes[$0...] }
        }
    }

    /// Built from an Annex B keyframe.
    public static func avcConfiguration(annexB keyframe: Data) throws -> Data {
        let units = nalUnits(annexB: keyframe)
        let sequenceSets = units.filter { $0.first.map { $0 & 0x1F } == avcSequenceParameterSet }
        let pictureSets = units.filter { $0.first.map { $0 & 0x1F } == avcPictureParameterSet }
        guard let first = sequenceSets.first, first.count >= 4, !pictureSets.isEmpty else {
            throw FormatError.corrupt("H.264 keyframe without SPS and PPS")
        }
        guard sequenceSets.count <= maximumSequenceSets, pictureSets.count <= Int(UInt8.max),
            sequenceSets.allSatisfy({ $0.count <= Int(UInt16.max) }),
            pictureSets.allSatisfy({ $0.count <= Int(UInt16.max) })
        else {
            throw FormatError.corrupt(
                String(localized: "H.264 parameter sets out of range", comment: "Invalid decoder configuration"))
        }
        let profile = Array(first)
        var record = Data([1, profile[1], profile[2], profile[3], reservedLengthBits | UInt8(avcLengthSize - 1)])
        record.append(reservedCountBits | UInt8(sequenceSets.count))
        for set in sequenceSets {
            record.appendBigEndian(UInt16(set.count))
            record.append(contentsOf: set)
        }
        record.append(UInt8(pictureSets.count))
        for set in pictureSets {
            record.appendBigEndian(UInt16(set.count))
            record.append(contentsOf: set)
        }
        return record
    }
}
