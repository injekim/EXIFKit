import Foundation

// MARK: - TIFF Structure

/// The complete parsed TIFF metadata structure.
///
/// This is the common representation for all formats — JPEG wraps it in APP1,
/// PNG wraps it in an eXIf chunk, and TIFF/DNG files start with it directly.
public struct TIFFStructure: Sendable {
    /// The byte order used throughout the structure
    public let byteOrder: ByteOrder

    /// IFD0 — primary image metadata (make, model, orientation, etc.)
    public var ifd0: IFD

    /// IFD1 — thumbnail metadata (optional, usually in JPEG)
    public var ifd1: IFD?

    /// EXIF sub-IFD — camera settings (exposure, ISO, focal length, etc.)
    public var exifIFD: IFD?

    /// GPS sub-IFD — geolocation data
    public var gpsIFD: IFD?

    /// The raw TIFF data this structure was parsed from.
    /// Retained for thumbnail extraction.
    /// Not included in serialization — only used as a reference.
    internal var sourceTIFFData: Data?

    public init(
        byteOrder: ByteOrder,
        ifd0: IFD = IFD(),
        ifd1: IFD? = nil,
        exifIFD: IFD? = nil,
        gpsIFD: IFD? = nil
    ) {
        self.byteOrder = byteOrder
        self.ifd0 = ifd0
        self.ifd1 = ifd1
        self.exifIFD = exifIFD
        self.gpsIFD = gpsIFD
    }

    // MARK: - Convenience Accessors

    /// Camera manufacturer
    public var make: String? { ifd0.value(for: Tag.make)?.stringValue }

    /// Camera model
    public var model: String? { ifd0.value(for: Tag.model)?.stringValue }

    /// Image orientation (1-8)
    public var orientation: UInt16? {
        if case .short(let v) = ifd0.value(for: Tag.orientation) { return v }
        return nil
    }

    /// Software used to create/edit the image
    public var software: String? { ifd0.value(for: Tag.software)?.stringValue }

    /// Image description / title
    public var imageDescription: String? { ifd0.value(for: Tag.imageDescription)?.stringValue }

    /// Copyright string
    public var copyright: String? { ifd0.value(for: Tag.copyright)?.stringValue }

    /// Artist / photographer
    public var artist: String? { ifd0.value(for: Tag.artist)?.stringValue }

    /// Date/time the image was taken
    public var dateTimeOriginal: String? { exifIFD?.value(for: Tag.dateTimeOriginal)?.stringValue }

    /// Date/time the image was digitized
    public var dateTimeDigitized: String? { exifIFD?.value(for: Tag.dateTimeDigitized)?.stringValue }

    /// Timezone offset for dateTimeOriginal (e.g., "+09:00")
    public var offsetTimeOriginal: String? { exifIFD?.value(for: Tag.offsetTimeOriginal)?.stringValue }

    /// ISO speed
    public var iso: UInt16? {
        if case .short(let v) = exifIFD?.value(for: Tag.isoSpeedRatings) { return v }
        // Some cameras use shorts array with count 1
        if case .shorts(let v) = exifIFD?.value(for: Tag.isoSpeedRatings), let first = v.first { return first }
        return nil
    }

    /// Focal length in mm
    public var focalLength: Double? { exifIFD?.value(for: Tag.focalLength)?.doubleValue }

    /// Focal length in 35mm equivalent
    public var focalLength35mm: UInt16? {
        if case .short(let v) = exifIFD?.value(for: Tag.focalLength35mm) { return v }
        return nil
    }

    /// F-number (aperture)
    public var fNumber: Double? { exifIFD?.value(for: Tag.fNumber)?.doubleValue }

    /// Exposure time in seconds
    public var exposureTime: Double? { exifIFD?.value(for: Tag.exposureTime)?.doubleValue }

    /// Exposure bias / compensation in EV
    public var exposureBias: Double? { exifIFD?.value(for: Tag.exposureBias)?.doubleValue }

    /// Lens model name
    public var lensModel: String? { exifIFD?.value(for: Tag.lensModel)?.stringValue }

    /// Lens manufacturer
    public var lensMake: String? { exifIFD?.value(for: Tag.lensMake)?.stringValue }

    /// Flash fired (bit 0 of flash tag)
    public var flashFired: Bool? {
        if case .short(let v) = exifIFD?.value(for: Tag.flash) { return (v & 1) == 1 }
        return nil
    }

    /// Color space (1 = sRGB, 65535 = uncalibrated)
    public var colorSpace: UInt16? {
        if case .short(let v) = exifIFD?.value(for: Tag.colorSpace) { return v }
        return nil
    }

    /// Pixel width from EXIF
    public var pixelWidth: UInt32? { exifIFD?.value(for: Tag.pixelXDimension)?.uint32Value }

    /// Pixel height from EXIF
    public var pixelHeight: UInt32? { exifIFD?.value(for: Tag.pixelYDimension)?.uint32Value }

    // MARK: - Thumbnail Extraction

    /// Extract the embedded JPEG thumbnail from IFD1, if present.
    ///
    /// Most JPEG files contain a small JPEG thumbnail in IFD1.
    /// The thumbnail data is referenced by JPEGInterchangeFormat (offset)
    /// and JPEGInterchangeFormatLength (size) tags.
    public var thumbnailData: Data? {
        guard let ifd1 = ifd1,
              let source = sourceTIFFData else { return nil }

        // Method 1: JPEG thumbnail (most common)
        if let offset = ifd1.value(for: Tag.jpegInterchangeFormat)?.uint32Value,
           let length = ifd1.value(for: Tag.jpegInterchangeFormatLength)?.uint32Value {
            let start = Int(offset)
            let size = Int(length)
            if start >= 0 && start + size <= source.count && size > 0 {
                return Data(source[(source.startIndex + start)..<(source.startIndex + start + size)])
            }
        }

        return nil
    }

    /// GPS latitude as a signed decimal degree (negative = South)
    public var latitude: Double? {
        guard let coords = gpsIFD?.value(for: Tag.gpsLatitude),
              let ref = gpsIFD?.value(for: Tag.gpsLatitudeRef)?.stringValue else { return nil }
        // "No fix" placeholders (Panasonic writes 0xFFFFFFFF/1) aren't a position
        guard let degrees = degreesFromDMS(coords), degrees <= 90 else { return nil }
        return ref == "S" ? -degrees : degrees
    }

    /// GPS longitude as a signed decimal degree (negative = West)
    public var longitude: Double? {
        guard let coords = gpsIFD?.value(for: Tag.gpsLongitude),
              let ref = gpsIFD?.value(for: Tag.gpsLongitudeRef)?.stringValue else { return nil }
        guard let degrees = degreesFromDMS(coords), degrees <= 180 else { return nil }
        return ref == "W" ? -degrees : degrees
    }

    /// GPS altitude in meters
    public var altitude: Double? {
        guard let alt = gpsIFD?.value(for: Tag.gpsAltitude)?.doubleValue else { return nil }
        if case .byte(let ref) = gpsIFD?.value(for: Tag.gpsAltitudeRef), ref == 1 {
            return -alt // Below sea level
        }
        return alt
    }

    /// Convert DMS (degrees/minutes/seconds as 3 rationals) to decimal degrees
    private func degreesFromDMS(_ value: TagValue) -> Double? {
        guard case .rationals(let rats) = value, rats.count == 3 else { return nil }
        let d = rats[0].doubleValue
        let m = rats[1].doubleValue
        let s = rats[2].doubleValue
        return d + m / 60.0 + s / 3600.0
    }

    /// Tags that say who took a photo, where, or when, or that identify the device
    static let identifyingImageTags: [UInt16] = [
        Tag.artist, Tag.copyright, Tag.imageDescription, Tag.dateTime, 0x013C, // HostComputer
        0x9003, 0x9010, 0x9011, // TIFF/EP DateTimeOriginal, offset times (some RAWs keep them in IFD0)
        Tag.xmp, Tag.iptc, Tag.photoshop,
        0x9C9B, 0x9C9C, 0x9C9D, 0x9C9E, 0x9C9F, // Windows XPTitle, XPComment, XPAuthor, XPKeywords, XPSubject
        0xC62F, // DNG CameraSerialNumber
        0xC65D, 0xC68B, 0xC68C, // DNG RawDataUniqueID, OriginalRawFileName, OriginalRawFileData (the whole source RAW)
    ]
    /// DNGPrivateData, a copy of the MakerNote: identifying only in a DNG. Sony ARWs use the same tag
    /// for SR2Private, which holds the as-shot white balance of older bodies (NEX, A6000).
    static let dngPrivateData: UInt16 = 0xC634
    static let dngVersion: UInt16 = 0xC612

    static let identifyingExifTags: [UInt16] = [
        Tag.dateTimeOriginal, Tag.dateTimeDigitized, Tag.offsetTime, Tag.offsetTimeOriginal, 0x9012,
        0x9290, 0x9291, 0x9292, // SubSecTime*
        0x9286, // UserComment
        0xA420, // ImageUniqueID
        0xA430, 0xA431, 0xA435, // CameraOwnerName, BodySerialNumber, LensSerialNumber
        0xA437, 0xA438, // EXIF 3.0 Photographer, ImageEditor
    ]

    /// Remove GPS and the tags that identify the person, place, time or device, keeping what a
    /// RAW decoder needs. With `keepingExifIFD` false the whole EXIF IFD goes.
    ///
    /// The MakerNote stays with the EXIF IFD: decoders need it (Nikon linearisation, Canon white
    /// balance, Olympus/Pentax decode parameters), though it can hold serial numbers.
    mutating func removeIdentifyingMetadata(keepingExifIFD: Bool) {
        gpsIFD = nil
        ifd0.remove(tagID: Tag.gpsIFDPointer)
        let dng = ifd0.entry(for: Self.dngVersion) != nil
        for tag in Self.identifyingImageTags + (dng ? [Self.dngPrivateData] : []) {
            ifd0.remove(tagID: tag)
            ifd1?.remove(tagID: tag)
        }
        if keepingExifIFD {
            for tag in Self.identifyingExifTags { exifIFD?.remove(tagID: tag) }
        } else {
            exifIFD = nil
            ifd0.remove(tagID: Tag.exifIFDPointer)
        }
    }

    /// What strip keeps: just a non-default Orientation, or nil if there is none
    static func orientationOnly(of structure: TIFFStructure) -> TIFFStructure? {
        guard let orientation = structure.orientation, orientation != 1 else { return nil }
        var kept = TIFFStructure(byteOrder: structure.byteOrder)
        kept.ifd0.set(tagID: Tag.orientation, value: .short(orientation))
        return kept
    }

    // MARK: - Mutation helpers

    /// Set GPS coordinates.
    ///
    /// - Throws: `EXIFError.writeFailed` if a coordinate is not finite or out of range
    ///   (latitude -90...90, longitude -180...180), or the altitude is beyond what GPSAltitude
    ///   (an unsigned rational, stored here in millimetres) can hold: ±4,294,967 m.
    public mutating func setGPSCoordinates(latitude: Double, longitude: Double, altitude: Double? = nil) throws {
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude),
              (-4_294_967.0...4_294_967.0).contains(altitude ?? 0) else {
            throw EXIFError.writeFailed("Invalid GPS coordinates: \(latitude), \(longitude), altitude \(altitude.map { "\($0)" } ?? "nil")")
        }
        if gpsIFD == nil { gpsIFD = IFD() }

        // Latitude
        let latRef: String = latitude >= 0 ? "N" : "S"
        let latDMS = decimalToDMS(abs(latitude))
        gpsIFD!.set(tagID: Tag.gpsLatitudeRef, value: .ascii(latRef))
        gpsIFD!.set(tagID: Tag.gpsLatitude, value: .rationals(latDMS))

        // Longitude
        let lonRef: String = longitude >= 0 ? "E" : "W"
        let lonDMS = decimalToDMS(abs(longitude))
        gpsIFD!.set(tagID: Tag.gpsLongitudeRef, value: .ascii(lonRef))
        gpsIFD!.set(tagID: Tag.gpsLongitude, value: .rationals(lonDMS))

        // Altitude
        if let alt = altitude {
            gpsIFD!.set(tagID: Tag.gpsAltitudeRef, value: .byte(alt < 0 ? 1 : 0))
            gpsIFD!.set(tagID: Tag.gpsAltitude, value: .rational(URational(abs(alt), precision: 1000)))
        }

        // GPS version
        gpsIFD!.set(tagID: Tag.gpsVersionID, value: .bytes([2, 3, 0, 0]))
        // A camera's "no fix" GPSStatus (0x0009 = "V", measurement void) would mark the new position invalid
        if gpsIFD!.value(for: 0x0009)?.stringValue == "V" { gpsIFD!.remove(tagID: 0x0009) }
    }

    /// Convert decimal degrees to DMS as 3 URationals
    private func decimalToDMS(_ decimal: Double) -> [URational] {
        // Round once, in units of 1/10000 arcsecond, so seconds can't round up to 60
        let total = UInt64((decimal * 36_000_000).rounded())
        return [
            URational(numerator: UInt32(total / 36_000_000), denominator: 1),
            URational(numerator: UInt32(total / 600_000 % 60), denominator: 1),
            URational(numerator: UInt32(total % 600_000), denominator: 10000)
        ]
    }
}

// MARK: - TIFF Parser

/// Parses raw TIFF data (the "II"/"MM" byte-order marker through all IFDs).
///
/// This parser is used by all container formats:
/// - JPEG: pass the APP1 payload (after "Exif\0\0")
/// - PNG: pass the eXIf chunk data
/// - TIFF/DNG: pass the entire file
public struct TIFFParser {

    /// Parse TIFF data starting from the byte-order marker.
    public static func parse(_ data: Data) throws -> TIFFStructure {
        try parse(data, magic: [42])
    }

    /// Parse with the given accepted magic numbers (ORF uses 0x4F52/0x5352, RW2 0x0055).
    static func parse(_ data: Data, magic accepted: Set<UInt16>) throws -> TIFFStructure {
        guard data.count >= 8 else {
            throw EXIFError.invalidTIFFHeader
        }

        var reader = ByteReader(data: data)

        // Byte order: "II" (0x4949) = little-endian, "MM" (0x4D4D) = big-endian
        let bom1 = try reader.readByte()
        let bom2 = try reader.readByte()

        let byteOrder: ByteOrder
        if bom1 == 0x49 && bom2 == 0x49 {
            byteOrder = .littleEndian
        } else if bom1 == 0x4D && bom2 == 0x4D {
            byteOrder = .bigEndian
        } else {
            throw EXIFError.invalidByteOrder
        }

        reader.byteOrder = byteOrder

        // Magic number: 42 (0x002A) for standard TIFF
        let magic = try reader.readUInt16()
        guard accepted.contains(magic) else {
            throw EXIFError.invalidTIFFHeader
        }

        // Offset to first IFD
        let ifd0Offset = try reader.readUInt32()

        // Parse IFD0
        let ifd0 = try IFDReader.readIFD(from: data, at: Int(ifd0Offset), byteOrder: byteOrder)

        // Parse IFD1 (thumbnail) if present
        var ifd1: IFD? = nil
        if ifd0.nextIFDOffset != 0 {
            ifd1 = try? IFDReader.readIFD(from: data, at: Int(ifd0.nextIFDOffset), byteOrder: byteOrder)
        }

        // Parse EXIF sub-IFD if IFD0 has a pointer to it
        var exifIFD: IFD? = nil
        if let exifPointer = ifd0.value(for: Tag.exifIFDPointer)?.uint32Value {
            exifIFD = try? IFDReader.readIFD(from: data, at: Int(exifPointer), byteOrder: byteOrder)
        }

        // Parse GPS sub-IFD if IFD0 has a pointer to it
        var gpsIFD: IFD? = nil
        if let gpsPointer = ifd0.value(for: Tag.gpsIFDPointer)?.uint32Value {
            gpsIFD = try? IFDReader.readIFD(from: data, at: Int(gpsPointer), byteOrder: byteOrder)
        }

        return TIFFStructure(
            byteOrder: byteOrder,
            ifd0: ifd0,
            ifd1: ifd1,
            exifIFD: exifIFD,
            gpsIFD: gpsIFD
        ).withSourceData(data)
    }
}

extension TIFFStructure {
    /// Attach the source TIFF data for thumbnail extraction
    internal func withSourceData(_ data: Data) -> TIFFStructure {
        var copy = self
        copy.sourceTIFFData = data
        return copy
    }
}

// MARK: - TIFF Serializer

extension TIFFSerializer {
    /// Serialize `structure` to replace `existing`, the EXIF block currently in a container.
    ///
    /// When `structure` was read from `existing`, the block is rewritten in place rather than rebuilt,
    /// so unchanged values keep their offsets. That matters for MakerNotes: Canon, Sony, Panasonic and
    /// others store offsets inside them relative to the TIFF header, which a rebuild would invalidate.
    ///
    /// - Parameter limit: The most bytes the container holds (JPEG APP1). Past it, the block is rewritten
    ///   again without the padding that follows its last IFD value, so growth can take its place.
    static func serialize(_ structure: TIFFStructure, replacing existing: Data?, limit: Int = .max) throws -> Data {
        guard let existing, structure.sourceTIFFData == existing,
              let original = try? TIFFParser.parse(existing) else {
            return serialize(structure)
        }
        let block = try TIFFFileContainer.writeEXIFInternal(structure, to: existing, originalStructure: original, embedded: true)
        guard block.count > limit else { return block }
        // Only when needed: a MakerNote could point into that padding (e.g. at a preview), unseen by the IFDs
        let used = existing.prefix(TIFFFileContainer.usedLength(of: existing, structure: original))
        return try TIFFFileContainer.writeEXIFInternal(structure, to: Data(used), originalStructure: original, embedded: true)
    }
}


/// Rebuilds a complete TIFF data block from a TIFFStructure.
///
/// This is a "rebuild from scratch" approach — simpler and more reliable
/// than trying to patch offsets in place.
public struct TIFFSerializer {

    /// Serialize a TIFFStructure to a complete TIFF data block.
    ///
    /// Layout: [header][IFD0][IFD1][EXIF][GPS][Interop][thumbnail].
    /// Data that lives outside the IFDs (Interop IFD, IFD1's JPEG thumbnail) is copied
    /// from the source block; if it can't be, its pointer is dropped rather than left dangling.
    public static func serialize(_ structure: TIFFStructure) -> Data {
        let byteOrder = structure.byteOrder
        var ifd0 = structure.ifd0
        var ifd1 = structure.ifd1
        var exifIFD = structure.exifIFD
        let gpsIFD = structure.gpsIFD

        var interopIFD: IFD? = nil
        if let pointer = exifIFD?.remove(tagID: Tag.interopIFDPointer)?.value.uint32Value {
            interopIFD = structure.sourceTIFFData.flatMap {
                try? IFDReader.readIFD(from: $0, at: Int(pointer), byteOrder: byteOrder)
            }
        }

        let thumbnail = structure.thumbnailData
        ifd1?.remove(tagID: Tag.jpegInterchangeFormat)
        if thumbnail == nil { ifd1?.remove(tagID: Tag.jpegInterchangeFormatLength) }

        // Placeholder pointers so every IFD has its final entry count before sizes are measured.
        // An IFD's serialized size doesn't depend on its position, so offsets can be laid out up front.
        ifd0.remove(tagID: Tag.exifIFDPointer)
        ifd0.remove(tagID: Tag.gpsIFDPointer)
        if exifIFD != nil { ifd0.set(tagID: Tag.exifIFDPointer, value: .long(0)) }
        if gpsIFD != nil { ifd0.set(tagID: Tag.gpsIFDPointer, value: .long(0)) }
        if interopIFD != nil { exifIFD?.set(tagID: Tag.interopIFDPointer, value: .long(0)) }
        if let thumbnail {
            ifd1?.set(tagID: Tag.jpegInterchangeFormat, value: .long(0))
            ifd1?.set(tagID: Tag.jpegInterchangeFormatLength, value: .long(UInt32(thumbnail.count)))
        }

        func size(_ ifd: IFD?) -> UInt32 {
            ifd.map { UInt32(IFDWriter.writeIFD($0, baseOffset: 0, byteOrder: byteOrder).count) } ?? 0
        }
        let ifd0Offset: UInt32 = 8
        let ifd1Offset = ifd0Offset + size(ifd0)
        let exifOffset = ifd1Offset + size(ifd1)
        let gpsOffset = exifOffset + size(exifIFD)
        let interopOffset = gpsOffset + size(gpsIFD)
        let thumbnailOffset = interopOffset + size(interopIFD)

        if exifIFD != nil { ifd0.set(tagID: Tag.exifIFDPointer, value: .long(exifOffset)) }
        if gpsIFD != nil { ifd0.set(tagID: Tag.gpsIFDPointer, value: .long(gpsOffset)) }
        if interopIFD != nil { exifIFD?.set(tagID: Tag.interopIFDPointer, value: .long(interopOffset)) }
        if thumbnail != nil { ifd1?.set(tagID: Tag.jpegInterchangeFormat, value: .long(thumbnailOffset)) }
        ifd0.nextIFDOffset = ifd1 != nil ? ifd1Offset : 0
        ifd1?.nextIFDOffset = 0
        interopIFD?.nextIFDOffset = 0

        var writer = ByteWriter(byteOrder: byteOrder)
        writer.writeBytes(byteOrder == .littleEndian ? [0x49, 0x49] : [0x4D, 0x4D]) // "II" / "MM"
        writer.writeUInt16(42) // Magic
        writer.writeUInt32(ifd0Offset)
        for (ifd, offset) in [(ifd0, ifd0Offset), (ifd1, ifd1Offset), (exifIFD, exifOffset),
                              (gpsIFD, gpsOffset), (interopIFD, interopOffset)] {
            if let ifd { writer.writeBytes(IFDWriter.writeIFD(ifd, baseOffset: offset, byteOrder: byteOrder)) }
        }
        if let thumbnail { writer.writeBytes(thumbnail) }

        return writer.data
    }
}
