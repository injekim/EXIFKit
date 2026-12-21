import Foundation

// MARK: - TIFF-Based RAW Formats

/// Container for TIFF-based camera RAW formats.
///
/// Most camera RAW formats are TIFF derivatives. They share the same
/// byte-order marker, magic number (usually 42), and IFD structure.
/// The differences are:
///
/// - **CR2** (Canon): Standard TIFF header, magic 42, 4 IFDs.
///   IFD0 = full-size info, IFD1 = small JPEG preview,
///   IFD2 = small JPEG preview 2, IFD3 = RAW data.
///   Has a special 0xC5D8/0xC5D9 pointer for RAW IFD.
///
/// - **NEF** (Nikon): Standard TIFF header, magic 42.
///   Multiple IFDs: IFD0 = thumbnail, IFD1 = full preview,
///   IFD2+ = RAW data. Complex MakerNote with encrypted data.
///
/// - **ARW** (Sony): Standard TIFF header, magic 42.
///   IFD0 has standard EXIF, some models use SR2 sub-format.
///   Sony's MakerNote contains encrypted settings data.
///
/// - **ORF** (Olympus/OM System): Uses magic number 0x4F52 ("OR")
///   instead of 42 for newer models, or standard 42 for older ones.
///   Byte order is always big-endian for the ORF magic variant.
///
/// - **RW2** (Panasonic): Uses magic number 0x0055 instead of 42.
///   Always little-endian. IFD0 contains most metadata.
///
/// - **PEF** (Pentax): Standard TIFF header, magic 42.
///   Very close to standard TIFF. Has Pentax-specific tags and
///   MakerNote format.
///
/// For reading EXIF, all these formats work with our standard TIFF parser
/// since the EXIF data lives in standard IFD structures. The main challenge
/// is detecting the format and handling the non-standard magic numbers.
///
/// For writing, we use the same append-and-patch strategy as TIFFFileContainer
/// to avoid corrupting image data offsets.
public struct RAWContainer {

    // MARK: - Format-Specific Detection

    /// Detected RAW sub-format
    public enum RAWFormat: String, Sendable {
        case cr2    // Canon
        case nef    // Nikon
        case arw    // Sony
        case orf    // Olympus / OM System
        case rw2    // Panasonic / Lumix
        case pef    // Pentax
        case srw    // Samsung
        case genericTIFF
    }

    /// Detect the specific RAW format from file data
    public static func detectFormat(from data: Data) -> RAWFormat? {
        guard data.count >= 8 else { return nil }

        let head = [UInt8](data.prefix(12))

        // Check byte order marker
        let isLittleEndian = (head[0] == 0x49 && head[1] == 0x49)
        let isBigEndian = (head[0] == 0x4D && head[1] == 0x4D)

        guard isLittleEndian || isBigEndian else { return nil }

        // Read magic number
        let magic: UInt16
        if isLittleEndian {
            magic = UInt16(head[2]) | UInt16(head[3]) << 8
        } else {
            magic = UInt16(head[2]) << 8 | UInt16(head[3])
        }

        // RW2: magic = 0x0055
        if magic == 0x0055 {
            return .rw2
        }

        // ORF: magic = 0x4F52 ("OR") or 0x5352 ("SR") for some models
        if magic == 0x4F52 || magic == 0x5352 {
            return .orf
        }

        // Standard TIFF magic = 42
        guard magic == 42 else { return nil }

        // CR2: has "CR" at bytes 8-9 (Canon's identifier)
        if data.count >= 10 && head[8] == 0x43 && head[9] == 0x52 {
            return .cr2
        }

        // For other formats with magic 42, we need to check the Make tag
        // or use file extension. Return generic for now.
        return .genericTIFF
    }

    /// Refine the RAW format detection using the Make string from IFD0
    public static func refineFormat(
        _ initial: RAWFormat,
        make: String?,
        fileExtension: String? = nil
    ) -> RAWFormat {
        // If already a specific non-generic format, keep it
        if initial != .genericTIFF { return initial }

        // Try file extension first
        if let ext = fileExtension?.lowercased() {
            switch ext {
            case "cr2": return .cr2
            case "nef", "nrw": return .nef
            case "arw", "srf", "sr2": return .arw
            case "orf": return .orf
            case "rw2": return .rw2
            case "pef": return .pef
            case "srw": return .srw
            default: break
            }
        }

        // Try Make string
        guard let make = make?.lowercased() else { return initial }

        if make.contains("nikon")                                { return .nef }
        if make.contains("sony")                                 { return .arw }
        if make.contains("olympus") || make.contains("om digi")  { return .orf }
        if make.contains("pentax") || make.contains("ricoh")     { return .pef }
        if make.contains("panasonic") || make.contains("lumix")  { return .rw2 }
        if make.contains("samsung")                              { return .srw }
        if make.contains("canon")                                { return .cr2 }

        return initial
    }

    // MARK: - Reading

    /// Read EXIF from a TIFF-based RAW file.
    ///
    /// This handles the non-standard magic numbers (ORF, RW2) that our
    /// standard TIFFParser would reject.
    public static func readEXIF(from data: Data) throws -> TIFFStructure {
        guard let format = detectFormat(from: data) else {
            throw EXIFError.unsupportedFormat("Not a recognized TIFF-based RAW format")
        }

        switch format {
        case .orf:
            return try readORF(from: data)
        case .rw2:
            return try readRW2(from: data)
        default:
            // CR2, NEF, ARW, PEF, SRW all use standard TIFF magic 42
            return try TIFFParser.parse(data)
        }
    }

    /// Write EXIF to a TIFF-based RAW file.
    ///
    /// For formats with non-standard TIFF magic (ORF, RW2), we parse the original
    /// using our own readers and pass the result to TIFFFileContainer's internal
    /// write method, bypassing TIFFParser's magic number check.
    public static func writeEXIF(_ structure: TIFFStructure, to data: Data) throws -> Data {
        guard let format = detectFormat(from: data) else {
            throw EXIFError.unsupportedFormat("Not a recognized TIFF-based RAW format")
        }

        switch format {
        case .orf:
            // Non-standard magic numbers that TIFFParser.parse rejects: parse with our own reader
            return try TIFFFileContainer.writeEXIFInternal(structure, to: data, originalStructure: try readORF(from: data))
        case .rw2:
            let result = try writeRW2(structure, to: data)
            try requireRawDataIntact(in: result, from: data)
            return result
        default:
            // CR2, NEF, ARW, PEF, SRW all use standard TIFF magic 42
            return try TIFFFileContainer.writeEXIF(structure, to: data)
        }
    }

    // MARK: - ORF / RW2

    /// Olympus uses magic 0x4F52 ("OR") or 0x5352 ("SR") instead of 42
    private static func readORF(from data: Data) throws -> TIFFStructure {
        try TIFFParser.parse(data, magic: [0x4F52, 0x5352])
    }

    /// Panasonic uses magic 0x0055 instead of 42. Its IFD0 holds a small EXIF IFD; the camera's full one
    /// (ISO, exposure, MakerNote), on GPS bodies the only GPS IFD, and the descriptive IFD0 tags (Software,
    /// DateTime, Artist, Copyright) are in the JpgFromRaw (IFD0 0x002E): those are read.
    private static func readRW2(from data: Data) throws -> TIFFStructure {
        var structure = try TIFFParser.parse(data, magic: [0x0055])
        if let jpeg = jpgFromRaw(in: data, structure: structure) {
            if var exif = jpeg.structure.exifIFD {
                exif.remove(tagID: 0xA005) // its Interop pointer is relative to the JPEG's TIFF block, not the RW2
                structure.exifIFD = exif
            }
            structure.gpsIFD = jpeg.structure.gpsIFD ?? structure.gpsIFD
            for tag in jpegIFD0Tags where structure.ifd0.entry(for: tag) == nil {
                if let value = jpeg.structure.ifd0.value(for: tag) { structure.ifd0.set(tagID: tag, value: value) }
            }
        }
        return structure
    }

    /// Descriptive IFD0 tags Panasonic writes in the JpgFromRaw. XMP, IPTC and Photoshop stay in the RW2's IFD0,
    /// where bodies put them and readers find them (and an APP1 has no room for large ones).
    private static let jpegIFD0Tags = TIFFFileContainer.foreignIFD0Tags.subtracting([Tag.xmp, Tag.iptc, Tag.photoshop])

    /// The JpgFromRaw's EXIF block: where its TIFF data sits in the RW2, and what it holds
    private static func jpgFromRaw(in data: Data, structure: TIFFStructure) -> (jpeg: Range<Int>, range: Range<Int>, tiff: Data, structure: TIFFStructure)? {
        var reader = ByteReader(data: data, byteOrder: structure.byteOrder)
        guard (try? reader.seek(to: 4)) != nil, let ifd0 = try? reader.readUInt32(),
              let jpeg = (try? IFDLayout(in: data, at: Int(ifd0), byteOrder: structure.byteOrder))?.values[0x002E],
              jpeg.count > 4, jpeg.upperBound <= data.count,
              data[data.startIndex + jpeg.lowerBound] == 0xFF, data[data.startIndex + jpeg.lowerBound + 1] == 0xD8 else { return nil }
        var i = jpeg.lowerBound + 2
        while i + 4 <= jpeg.upperBound, data[data.startIndex + i] == 0xFF, data[data.startIndex + i + 1] != 0xDA {
            let length = Int(data[data.startIndex + i + 2]) << 8 | Int(data[data.startIndex + i + 3])
            guard length >= 2, i + 2 + length <= jpeg.upperBound else { return nil }
            if data[data.startIndex + i + 1] == 0xE1, length >= 16,
               data[(data.startIndex + i + 4)..<(data.startIndex + i + 9)] == Data("Exif\0".utf8) {
                let tiff = Data(data[(data.startIndex + i + 10)..<(data.startIndex + i + 2 + length)])
                guard let parsed = try? TIFFParser.parse(tiff) else { return nil }
                return (jpeg, (i + 10)..<(i + 2 + length), tiff, parsed)
            }
            i += 2 + length
        }
        return nil
    }

    /// EXIF, GPS and descriptive IFD0 edits go into the JpgFromRaw, rewritten in place at its length so nothing in
    /// the RW2 moves; the RW2's own EXIF IFD and ISO follow the same edits. Other IFD0/IFD1 edits go into the RW2's IFDs.
    private static func writeRW2(_ structure: TIFFStructure, to data: Data) throws -> Data {
        let rw2 = try TIFFParser.parse(data, magic: [0x0055])
        guard let jpeg = jpgFromRaw(in: data, structure: rw2) else {
            return try TIFFFileContainer.writeEXIFInternal(structure, to: data, originalStructure: rw2)
        }
        let merged = try readRW2(from: data)
        // From another image: only its metadata, onto this RW2 and its JpgFromRaw's MakerNote
        let structure = TIFFFileContainer.resolved(structure, onto: merged, in: data)
        // Each IFD stays where the camera put it; one neither has goes into the JpgFromRaw
        let exifInJPEG = jpeg.structure.exifIFD != nil || rw2.exifIFD == nil
        let gpsInJPEG = jpeg.structure.gpsIFD != nil || rw2.gpsIFD == nil
        var embedded = jpeg.structure
        embedded.exifIFD = exifInJPEG ? structure.exifIFD : nil
        if let interop = jpeg.structure.exifIFD?.value(for: 0xA005) { embedded.exifIFD?.set(tagID: 0xA005, value: interop) }
        embedded.gpsIFD = gpsInJPEG ? structure.gpsIFD : nil
        var own = rw2
        own.ifd0 = structure.ifd0
        own.ifd1 = structure.ifd1
        // A tag in the JpgFromRaw, or in neither, goes there (readers look there); one in both is edited in both
        for tag in jpegIFD0Tags where rw2.ifd0.entry(for: tag) == nil || jpeg.structure.ifd0.entry(for: tag) != nil {
            if rw2.ifd0.entry(for: tag) == nil { own.ifd0.remove(tagID: tag) }
            if let value = structure.ifd0.value(for: tag) { embedded.ifd0.set(tagID: tag, value: value) } else { embedded.ifd0.remove(tagID: tag) }
        }

        var block = jpeg.tiff
        var relocated: Data? = nil
        if !IFD.sameEntries(embedded.ifd0, jpeg.structure.ifd0) || !IFD.sameEntries(embedded.exifIFD, jpeg.structure.exifIFD)
            || !IFD.sameEntries(embedded.gpsIFD, jpeg.structure.gpsIFD) {
            block = try TIFFSerializer.serialize(embedded, replacing: jpeg.tiff, limit: jpeg.tiff.count)
            if block.count > jpeg.tiff.count {
                // No room in place (e.g. exiftool repacked the APP1): the JPEG grows and moves to the end of the file
                relocated = try JPEGContainer.writeEXIF(embedded, to: Data(data[(data.startIndex + jpeg.jpeg.lowerBound)..<(data.startIndex + jpeg.jpeg.upperBound)]))
                block = jpeg.tiff
            }
        }

        if let jpegValue = relocated.map({ TagValue.undefined($0) }) ?? rw2.ifd0.value(for: 0x002E) {
            own.ifd0.set(tagID: 0x002E, value: jpegValue) // unchanged unless relocated: patched in place below
        }
        own.exifIFD = exifInJPEG ? rw2.exifIFD.map { applying(from: merged.exifIFD, to: structure.exifIFD, onto: $0) } : structure.exifIFD
        own.gpsIFD = rw2.gpsIFD == nil ? nil : structure.gpsIFD // GPS bodies keep GPS only in the JPEG
        // Panasonic's own ISO tag, which exiftool and exiv2 report first
        let iso = structure.exifIFD?.value(for: Tag.isoSpeedRatings)
        if iso != merged.exifIFD?.value(for: Tag.isoSpeedRatings), rw2.ifd0.entry(for: 0x0017) != nil {
            if let iso { own.ifd0.set(tagID: 0x0017, value: iso) } else { own.ifd0.remove(tagID: 0x0017) }
        }
        var result = try TIFFFileContainer.writeEXIFInternal(own, to: data, originalStructure: rw2)
        if relocated != nil || block == jpeg.tiff { return result }
        // Same length, so the APP1 segment, the JPEG and the 0x002E value keep theirs; found again in case the IFD rewrite moved it
        guard let target = jpgFromRaw(in: result, structure: try TIFFParser.parse(result, magic: [0x0055])),
              target.tiff == jpeg.tiff else { throw EXIFError.writeFailed("RW2 JpgFromRaw moved during the write") }
        result.replaceSubrange(result.startIndex + target.range.lowerBound..<result.startIndex + target.range.upperBound,
                               with: block + Data(count: jpeg.tiff.count - block.count))
        return result
    }

    /// Throws if `result`, a write or strip of the RW2 `original`, changed its raw data. A damaged count or offset can
    /// make an IFD claim raw bytes as its own, which a write would then zero, though the photo still decodes.
    static func requireRawDataIntact(in result: Data, from original: Data) throws {
        let rw2 = try TIFFParser.parse(original, magic: [0x0055])
        // RawDataOffset, or StripOffsets on bodies before it; a placeholder (0xFFFFFFFF) is past the end
        guard let raw = (rw2.ifd0.value(for: 0x0118) ?? rw2.ifd0.value(for: 0x0111))?.uint32Value.map(Int.init),
              raw < original.count else { return }
        var reader = ByteReader(data: original, byteOrder: rw2.byteOrder)
        try reader.seek(to: 4)
        let ifds = [try reader.readUInt32(), rw2.ifd0.nextIFDOffset,
                    rw2.ifd0.value(for: Tag.exifIFDPointer)?.uint32Value, rw2.ifd0.value(for: Tag.gpsIFDPointer)?.uint32Value]
        // The raw data runs to the end of the file, less what earlier writes appended. That starts at the first
        // well-formed IFD after the raw offset (raw bytes don't form one), or before it, at values that reach to
        // there with only zeros between. A damaged range inside the raw data has raw bytes after it instead.
        let offsets = ifds.compactMap { $0.map(Int.init) }
        var end = offsets.filter { $0 >= raw && isWellFormedIFD(in: original, at: $0, byteOrder: rw2.byteOrder) }.min() ?? original.count
        for range in offsets.flatMap({ TIFFFileContainer.ifdRanges(in: original, at: $0, byteOrder: rw2.byteOrder) })
            .filter({ $0.lowerBound >= raw }).sorted(by: { $0.upperBound > $1.upperBound }) where range.upperBound <= end {
            guard original[(original.startIndex + range.upperBound)..<(original.startIndex + end)].allSatisfy({ $0 == 0 }) else { break }
            end = range.lowerBound
        }
        guard result.count >= end,
              original[(original.startIndex + raw)..<(original.startIndex + end)] == result[(result.startIndex + raw)..<(result.startIndex + end)] else {
            throw EXIFError.writeFailed("The RW2's metadata is damaged: this write would overwrite its raw data")
        }
    }

    /// Whether an IFD table with ascending tags and valid types is at `offset`
    private static func isWellFormedIFD(in data: Data, at offset: Int, byteOrder: ByteOrder) -> Bool {
        var reader = ByteReader(data: data, byteOrder: byteOrder)
        guard (try? reader.seek(to: offset)) != nil, let count = try? reader.readUInt16(), count > 0 else { return false }
        var previous = -1
        for _ in 0..<count {
            guard let tag = try? reader.readUInt16(), let type = try? reader.readUInt16(), Int(tag) > previous, (1...13).contains(type),
                  (try? reader.readUInt32()) != nil, (try? reader.readUInt32()) != nil else { return false }
            previous = Int(tag)
        }
        return true
    }

    /// `target` with the changes from `old` to `new` applied, for the tags `target` has
    private static func applying(from old: IFD?, to new: IFD?, onto target: IFD) -> IFD {
        var result = target
        for entry in target.entries {
            let before = old?.value(for: entry.tagID), after = new?.value(for: entry.tagID)
            guard before != after else { continue }
            if let after { result.set(tagID: entry.tagID, value: after) } else { result.remove(tagID: entry.tagID) }
        }
        return result
    }
}
