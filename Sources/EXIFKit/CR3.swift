import Foundation

// MARK: - Canon CR3 Container

/// Reads and writes EXIF metadata from Canon CR3 RAW files.
///
/// CR3 is Canon's modern RAW format, introduced with the EOS M50 in 2018.
/// Unlike CR2 (which is TIFF-based), CR3 uses the ISO Base Media File Format
/// (ISOBMFF), the same container format as HEIF and MP4.
///
/// CR3 file structure:
/// ```
/// ftyp (file type: "crx ")
/// moov
///   uuid (Canon's UUID: 85c0b687-820f-11e0-8111-f4ce462b6a48)
///     CNCV (Canon Compressor Version)
///     CCTP (Canon CCTP)
///     CMT1 (IFD0 — TIFF-format metadata)
///     CMT2 (EXIF sub-IFD — TIFF-format)
///     CMT3 (Canon MakerNote — TIFF-format)
///     CMT4 (GPS sub-IFD — TIFF-format)
///     THMB (Thumbnail)
///   trak (preview image track)
///   trak (main image track)
///   trak (video track, if applicable)
/// mdat (raw image data)
/// ```
///
/// Each CMT box contains TIFF-format IFD data (with its own TIFF header).
/// We parse each CMT independently and combine them into a TIFFStructure.
public struct CR3Container {

    /// The Canon CR3 UUID that identifies Canon-specific metadata
    static let canonUUID = Data([
        0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0,
        0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48
    ])

    // MARK: - Detection

    /// Check if data is a CR3 file by looking for the "crx " file type
    public static func isCR3(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        // ftyp box starts at offset 0, type at offset 4
        let ftyp = String(data: data[data.startIndex+4..<data.startIndex+8], encoding: .ascii)
        guard ftyp == "ftyp" else { return false }
        // Major brand at offset 8
        let brand = String(data: data[data.startIndex+8..<data.startIndex+12], encoding: .ascii)
        return brand == "crx "
    }

    // MARK: - Reading

    /// Read EXIF metadata from a CR3 file.
    ///
    /// Parses the ISOBMFF structure, finds the CMT boxes, and combines
    /// their IFD data into a unified TIFFStructure.
    public static func readEXIF(from data: Data) throws -> TIFFStructure {
        let boxes = try ISOBMFFParser.parse(data)

        // Find Canon's UUID box inside moov
        guard let moov = boxes.first(where: { $0.type == "moov" }) else {
            throw EXIFError.unsupportedFormat("CR3: No moov box found")
        }

        // Find the Canon UUID box (contains CMT1-CMT4)
        let canonBox = findCanonUUIDBox(in: moov)

        // Parse each CMT box as a TIFF structure
        var byteOrder: ByteOrder = .littleEndian
        var ifd0 = IFD()
        var exifIFD: IFD? = nil
        var gpsIFD: IFD? = nil

        // CMT1: IFD0
        if let cmt1 = canonBox?.child(ofType: "CMT1") ?? findBoxRecursive("CMT1", in: [moov]) {
            if let tiff = try? TIFFParser.parse(cmt1.data) {
                ifd0 = tiff.ifd0
                byteOrder = tiff.byteOrder
            }
        }

        // CMT2: EXIF sub-IFD
        if let cmt2 = canonBox?.child(ofType: "CMT2") ?? findBoxRecursive("CMT2", in: [moov]) {
            if let tiff = try? TIFFParser.parse(cmt2.data) {
                exifIFD = tiff.ifd0 // CMT2's IFD0 IS the EXIF data
            }
        }

        // CMT4: GPS sub-IFD
        if let cmt4 = canonBox?.child(ofType: "CMT4") ?? findBoxRecursive("CMT4", in: [moov]) {
            if let tiff = try? TIFFParser.parse(cmt4.data) {
                gpsIFD = tiff.ifd0 // CMT4's IFD0 IS the GPS data
            }
        }

        // If we couldn't find any CMT boxes, try the generic ISOBMFF EXIF extraction
        if ifd0.entries.isEmpty {
            if let exifData = ISOBMFFParser.extractEXIFData(from: boxes, fileData: data) {
                return try TIFFParser.parse(exifData)
            }
            throw EXIFError.unsupportedFormat("CR3: No metadata boxes found")
        }

        return TIFFStructure(
            byteOrder: byteOrder,
            ifd0: ifd0,
            exifIFD: exifIFD,
            gpsIFD: gpsIFD
        )
    }

    // MARK: - Writing

    /// Write modified EXIF metadata back to a CR3 file.
    ///
    /// Strategy: overwrite each CMT box's payload in place, zero-padded to its original size.
    /// moov precedes mdat, and the sample tables (co64) and Canon's CTBO hold absolute offsets
    /// past it, so moov must not change size. Metadata that no longer fits throws instead.
    public static func writeEXIF(_ structure: TIFFStructure, to data: Data) throws -> Data {
        let boxes = try ISOBMFFParser.parse(data)
        guard let moov = boxes.first(where: { $0.type == "moov" }) else {
            throw EXIFError.invalidCR3("No moov box found")
        }
        let canonBox = findCanonUUIDBox(in: moov)

        let payloads: [(type: String, ifd: IFD?)] = [
            ("CMT1", structure.ifd0),
            ("CMT2", structure.exifIFD),
            ("CMT4", structure.gpsIFD),
        ]

        var output = data
        for (type, ifd) in payloads {
            guard let box = canonBox?.child(ofType: type) ?? findBoxRecursive(type, in: [moov]) else {
                if ifd != nil {
                    throw EXIFError.invalidCR3("No \(type) box to hold the metadata; adding boxes is not supported")
                }
                continue
            }
            // A removed IFD becomes an empty TIFF: decoders (LibRaw) reject a CR3 with a zero-filled CMT box
            let cmt = TIFFStructure(byteOrder: structure.byteOrder, ifd0: ifd ?? IFD())
            var tiff = TIFFSerializer.serialize(cmt)
            let capacity = box.totalSize - 8
            // Rewrite in place when that fits, so unchanged entries keep their bytes (a no-op write changes nothing)
            if let original = try? TIFFParser.parse(box.data), original.byteOrder == cmt.byteOrder,
               let inPlace = try? TIFFFileContainer.writeEXIFInternal(cmt, to: box.data, originalStructure: original, embedded: true),
               inPlace.count <= capacity {
                tiff = inPlace
            }
            guard tiff.count <= capacity else {
                throw EXIFError.invalidCR3("\(type) metadata grew to \(tiff.count) bytes; it must fit in the original \(capacity)")
            }
            let start = output.startIndex + box.fileOffset + 8
            output.replaceSubrange(start..<start + capacity, with: tiff + Data(count: capacity - tiff.count))
        }

        try requireImageDataIntact(in: output, from: data)
        return output
    }

    /// Throws if `result` changed the tracks of the CR3 `original`, the image data they record, or the thumbnail and
    /// preview. A damaged size can make a metadata box reach into them, and it is padded or blanked to its end.
    private static func requireImageDataIntact(in result: Data, from original: Data) throws {
        guard let moov = try ISOBMFFParser.parse(original).first(where: { $0.type == "moov" }) else { return }
        let moovEnd = moov.fileOffset + moov.totalSize
        var ranges = ISOBMFFParser.chunkRanges(in: moov, fileSize: original.count)
        ranges += moov.children(ofType: "trak").map { $0.fileOffset..<min($0.fileOffset + $0.totalSize, moovEnd) }
        // Found by type, not in the box tree: a damaged box before them hides them there
        for type in [Data("THMB".utf8), Data("uuid".utf8) + previewUUID] {
            guard let found = original.range(of: type), found.lowerBound - original.startIndex >= 4 else { continue }
            var reader = ByteReader(data: original, byteOrder: .bigEndian)
            let start = found.lowerBound - original.startIndex - 4
            try reader.seek(to: start)
            let end = start + Int(try reader.readUInt32())
            if end > start, end <= original.count { ranges.append(start..<end) }
        }
        guard TIFFFileContainer.changedRanges(ranges, in: result, from: original).isEmpty else {
            throw EXIFError.writeFailed("The CR3's metadata is damaged: this write would overwrite its image data")
        }
    }

    // MARK: - Stripping

    /// Strip a CR3 like the other RAW formats: GPS (CMT4) and the identifying tags of CMT1/CMT2 go,
    /// the XMP packet is blanked and embedded preview JPEGs lose their metadata. Make/Model and the
    /// MakerNote (CMT3) stay: LibRaw picks its colour data from them (emptying them changes the decode).
    /// QuickTime creation times are zeroed.
    /// shortcut: the CTMD timed-metadata track (capture time, exposure) is left; parse it if that matters.
    public static func stripEXIF(from data: Data) throws -> Data {
        var structure = try readEXIF(from: data)
        structure.removeIdentifyingMetadata(keepingExifIFD: true)
        var result = try writeEXIF(structure, to: data)

        // XMP sits in a uuid box; overwrite its packet with an empty one of the same size
        for box in try ISOBMFFParser.parse(result) where box.type == "uuid" && box.data.prefix(16) == xmpUUID {
            let length = box.data.count - 16 // box.data is the payload, after the 8- or 16-byte header
            let start = result.startIndex + box.fileOffset + box.totalSize - length
            let packet = ISOBMFFParser.blankXMPPacket(length: max(0, length))
            result.replaceSubrange(start..<start + packet.count, with: packet)
        }
        try requireImageDataIntact(in: result, from: data) // before the track times below are zeroed
        // QuickTime creation/modification times repeat the capture time (in UTC); they're fixed-size
        func zeroTimes(in boxes: [ISOBMFFBox]) {
            for box in boxes {
                if ["mvhd", "tkhd", "mdhd"].contains(box.type), let version = box.data.first {
                    let length = version == 1 ? 16 : 8 // both times, after version and flags
                    let start = result.startIndex + box.fileOffset + box.totalSize - box.data.count + 4
                    if box.data.count >= 4 + length { result.resetBytes(in: start..<start + length) }
                }
                zeroTimes(in: box.children)
            }
        }
        zeroTimes(in: try ISOBMFFParser.parse(result))
        JPEGContainer.scrubEmbeddedMetadata(in: &result)
        return result
    }

    /// The uuid of an XMP box in ISOBMFF files: be7acfcb-97a9-42e8-9c71-999491e3afac
    static let xmpUUID = Data([0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8,
                               0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC])

    /// The uuid of the box that holds the preview JPEG (PRVW): eaf42b5e-1c98-4b88-b9fb-b7dc406e4d16
    static let previewUUID = Data([0xEA, 0xF4, 0x2B, 0x5E, 0x1C, 0x98, 0x4B, 0x88,
                                   0xB9, 0xFB, 0xB7, 0xDC, 0x40, 0x6E, 0x4D, 0x16])

    // MARK: - Helpers

    private static func findCanonUUIDBox(in moov: ISOBMFFBox) -> ISOBMFFBox? {
        for child in moov.children {
            if child.type == "uuid" {
                if child.child(ofType: "CMT1") != nil {
                    return child
                }
                if child.data.count >= 16 && child.data.prefix(16) == canonUUID {
                    return child
                }
            }
        }
        return nil
    }

    private static func findBoxRecursive(_ type: String, in boxes: [ISOBMFFBox]) -> ISOBMFFBox? {
        for box in boxes {
            if box.type == type { return box }
            if let found = findBoxRecursive(type, in: box.children) { return found }
        }
        return nil
    }
}
