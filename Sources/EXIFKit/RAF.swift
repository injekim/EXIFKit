import Foundation

// MARK: - Fujifilm RAF Container

/// Reads EXIF metadata from Fujifilm RAF (RAW) files.
///
/// RAF is Fujifilm's proprietary RAW format. Unlike most other RAW formats,
/// it is NOT TIFF-based. It has a unique structure:
///
/// ```
/// [16 bytes] Magic: "FUJIFILMCCD-RAW "
/// [4 bytes]  Format version (e.g., "0201")
/// [8 bytes]  Camera model ID
/// [32 bytes] Camera model string
/// [4 bytes]  Directory version
/// [20 bytes] Unknown
/// [4 bytes]  JPEG offset (from start of file)
/// [4 bytes]  JPEG length
/// [4 bytes]  CFA header offset
/// [4 bytes]  CFA header length
/// [4 bytes]  CFA data offset
/// [4 bytes]  CFA data length
/// ...
/// [JPEG data at JPEG offset] ← Full JPEG preview with complete EXIF!
/// [CFA header]
/// [CFA data (raw sensor data)]
/// ```
///
/// The key insight: RAF files contain an embedded JPEG preview that has
/// complete EXIF metadata including Fujifilm's MakerNote. We extract
/// EXIF by parsing this embedded JPEG.
///
/// For writing, we modify the EXIF in the embedded JPEG and write it back.
public struct RAFContainer {

    /// RAF magic string
    private static let rafMagic = "FUJIFILMCCD-RAW "

    // MARK: - Detection

    /// Check if data is a Fujifilm RAF file
    public static func isRAF(_ data: Data) -> Bool {
        guard data.count >= 16 else { return false }
        let magic = String(data: data[data.startIndex..<data.startIndex + 16], encoding: .ascii)
        return magic == rafMagic
    }

    // MARK: - Reading

    /// Read EXIF from a RAF file by extracting the embedded JPEG's EXIF data.
    public static func readEXIF(from data: Data) throws -> TIFFStructure {
        let jpegInfo = try findEmbeddedJPEG(in: data)
        let jpegData = Data(data[(data.startIndex + jpegInfo.offset)..<(data.startIndex + jpegInfo.offset + jpegInfo.length)])
        return try JPEGContainer.readEXIF(from: jpegData)
    }

    // MARK: - Writing

    /// Write modified EXIF back to a RAF file.
    ///
    /// Strategy: modify the EXIF in the embedded JPEG preview.
    /// If the new JPEG is the same size, replace in-place.
    /// If different size, rebuild the RAF header offsets.
    public static func writeEXIF(_ structure: TIFFStructure, to data: Data) throws -> Data {
        let jpegInfo = try findEmbeddedJPEG(in: data)
        let jpegData = Data(data[(data.startIndex + jpegInfo.offset)..<(data.startIndex + jpegInfo.offset + jpegInfo.length)])

        // Modify EXIF in the embedded JPEG
        var newJPEG = try JPEGContainer.writeEXIF(structure, to: jpegData)

        // Zero-pad (harmless after EOI) so a shrink stays in place and growth shifts the
        // sensor data by whole 512-byte blocks: Fujifilm aligns it to 512.
        let growth = max(0, newJPEG.count - jpegInfo.length)
        newJPEG.append(Data(count: jpegInfo.length + (growth + 511) / 512 * 512 - newJPEG.count))

        if newJPEG.count == jpegData.count {
            // Same size — simple in-place replacement
            var result = data
            let start = result.startIndex + jpegInfo.offset
            let end = start + jpegInfo.length
            result.replaceSubrange(start..<end, with: newJPEG)
            try requireRawDataIntact(in: result, from: data)
            return result
        } else {
            // Different size — need to rebuild with adjusted offsets
            let result = try rebuildRAF(data: data, jpegInfo: jpegInfo, newJPEG: newJPEG)
            try requireRawDataIntact(in: result, from: data)
            return result
        }
    }

    /// Throws if a write changed the raw data or its header, each found through the directory. A damaged JPEG length
    /// can reach into them, and the JPEG's padding would then land there.
    private static func requireRawDataIntact(in result: Data, from original: Data, fields: [Int] = [92, 100]) throws {
        func block(_ field: Int, of data: Data) throws -> Data {
            var reader = ByteReader(data: data, byteOrder: .bigEndian)
            try reader.seek(to: field)
            let start = Int(try reader.readUInt32()), length = Int(try reader.readUInt32())
            return data.dropFirst(start).prefix(length)
        }
        guard try fields.allSatisfy({ try block($0, of: result) == block($0, of: original) }) else {
            throw EXIFError.writeFailed("The RAF's header is damaged: this write would overwrite its raw data")
        }
    }

    /// Strip a RAF like the other RAW formats. LibRaw reads Fujifilm's colour data from the preview
    /// JPEG's EXIF MakerNote, so that EXIF IFD stays; GPS and identifying tags go, as do the preview's
    /// XMP/IPTC and the metadata of the MPF images after it. The raw-data header's copies of the artist,
    /// copyright, capture time, time zone and serial numbers are zeroed (`scrubRawDataHeader`).
    public static func stripEXIF(from data: Data) throws -> Data {
        var structure = try readEXIF(from: data)
        // The raw-data header repeats these; read before strip removes them from the EXIF
        let identifying = ([structure.artist, structure.copyright]
            + [0xA430, 0xA431, 0xA435].map { structure.exifIFD?.value(for: $0)?.stringValue }) // owner, body/lens serial
            .compactMap { $0?.trimmingCharacters(in: .whitespaces.union(.controlCharacters)) }
        structure.removeIdentifyingMetadata(keepingExifIFD: true)
        var result = try writeEXIF(structure, to: data)
        JPEGContainer.scrubEmbeddedMetadata(in: &result, includingEXIF: false)

        // Past the preview's own EXIF segment (the first after SOI), every EXIF block is another image's
        let jpegStart = try findEmbeddedJPEG(in: result).offset
        let app1 = result.startIndex + jpegStart + 2
        guard app1 + 4 <= result.endIndex, result[app1] == 0xFF, result[app1 + 1] == 0xE1 else {
            throw EXIFError.writeFailed("RAF: the preview JPEG doesn't start with its EXIF segment")
        }
        JPEGContainer.scrubEmbeddedMetadata(in: &result, from: jpegStart + 4 + (Int(result[app1 + 2]) << 8 | Int(result[app1 + 3])))
        let written = result
        scrubRawDataHeader(in: &result, values: identifying)
        try requireRawDataIntact(in: result, from: written, fields: [100]) // the header is meant to change
        return result
    }

    /// Zero, in place, what the raw-data ("CFA") header repeats from the EXIF. Its record 0xC000 holds the Artist,
    /// Copyright, capture time, UTC offset and body/lens serials, at offsets that differ between camera generations,
    /// so they are found by pattern: dates, UTC offsets, copies of `values`, and on sectioned bodies (2017+) every
    /// text run in the DC section, where an Artist/Copyright changed after capture still sits. LibRaw reads only
    /// the header's binary fields, none of these.
    static func scrubRawDataHeader(in data: inout Data, values: [String]) {
        let base = data.startIndex
        func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 << 8 | Int(data[base + at + $1]) } }
        func isDigit(_ i: Int) -> Bool { (0x30...0x39).contains(data[base + i]) }
        func isText(_ i: Int) -> Bool { (0x21...0x7E).contains(data[base + i]) }
        func zero(_ range: Range<Int>) { data.resetBytes(in: base + range.lowerBound..<base + range.upperBound) }

        guard data.count >= 100 else { return }
        let start = number(92, 4), length = number(96, 4) // big-endian, like the rest of the RAF header
        // A header running past EOF (truncated file) is scrubbed as far as it goes
        guard length >= 4, start < data.count - 4 else { return }
        let header = start..<min(start + length, data.count)

        // Big-endian record count, then records of tag(2) size(2) data
        var record: Range<Int>? = nil
        var p = start + 4
        for _ in 0..<min(number(start, 4), header.count / 4) {
            guard p + 4 <= header.upperBound else { break }
            let tag = number(p, 2), size = number(p + 2, 2)
            if tag == 0xC000 { record = p + 4..<min(p + 4 + size, header.upperBound) }
            p += 4 + size
        }

        if let record {
            for i in record {
                // "YYYY:MM:DD HH:MM:SS" followed by NUL
                if i + 20 <= record.upperBound, data[base + i + 19] == 0,
                   zip(0..<19, "dddd:dd:dd dd:dd:dd".utf8).allSatisfy({ $1 == UInt8(ascii: "d") ? isDigit(i + $0) : data[base + i + $0] == $1 }) {
                    zero(i..<i + 19)
                }
                // "+HH:MM" / "-HH:MM" followed by NUL, not inside a longer number
                if i + 7 <= record.upperBound, data[base + i] == UInt8(ascii: "+") || data[base + i] == UInt8(ascii: "-"),
                   data[base + i + 3] == UInt8(ascii: ":"), data[base + i + 6] == 0, [1, 2, 4, 5].allSatisfy({ isDigit(i + $0) }),
                   i == record.lowerBound || !isDigit(i - 1) {
                    zero(i..<i + 6)
                }
            }
            // DC section: text runs of 4+ bytes ending in NUL. Its settings are little-endian int32s, so shorter
            // runs ("d" = 100, or 0x2738 = 10040) can be numbers.
            // shortcut: a 2-3 letter artist or copyright here is kept; parse the DC fields by offset if a body stores one.
            func section(_ marker: String, from: Int) -> Range<Int>? {
                data.range(of: Data(marker.utf8), in: base + from..<base + record.upperBound)
            }
            if let open = section("DCTS", from: record.lowerBound) {
                // No DCNE: a truncated file, scrubbed to the record's end
                let close = section("DCNE", from: open.upperBound - base).map { $0.lowerBound - base } ?? record.upperBound
                var i = open.upperBound - base
                while i < close {
                    guard isText(i), i == open.upperBound - base || !isText(i - 1) else { i += 1; continue }
                    var end = i + 1
                    while end < close, (0x20...0x7E).contains(data[base + end]) { end += 1 }
                    if end - i >= 4, end < close, data[base + end] == 0 { zero(i..<end) }
                    i = end
                }
            }
        }

        // Copies of the EXIF's identifying values anywhere in the header, as whole NUL-terminated strings
        for value in values where value.utf8.count >= 4 {
            var from = base + header.lowerBound
            while let match = data.range(of: Data(value.utf8), in: from..<base + header.upperBound) {
                from = match.upperBound
                let m = match.lowerBound - base..<match.upperBound - base
                if m.upperBound < header.upperBound, data[base + m.upperBound] == 0, m.lowerBound == header.lowerBound || !isText(m.lowerBound - 1) {
                    zero(m)
                }
            }
        }
    }

    // MARK: - Helpers

    private struct JPEGInfo {
        let offset: Int
        let length: Int
    }

    /// Find the embedded JPEG in a RAF file
    private static func findEmbeddedJPEG(in data: Data) throws -> JPEGInfo {
        guard data.count >= 100 else {
            throw EXIFError.unsupportedFormat("RAF file too small")
        }

        // Verify magic
        let magic = String(data: data[data.startIndex..<data.startIndex + 16], encoding: .ascii)
        guard magic == rafMagic else {
            throw EXIFError.unsupportedFormat("Not a Fujifilm RAF file")
        }

        // JPEG offset is at byte 84 (big-endian UInt32)
        // JPEG length is at byte 88
        var reader = ByteReader(data: data, byteOrder: .bigEndian)
        try reader.seek(to: 84)
        let jpegOffset = Int(try reader.readUInt32())
        let jpegLength = Int(try reader.readUInt32())

        guard jpegOffset > 0, jpegLength >= 2, // room for the SOI check below
              jpegOffset + jpegLength <= data.count else {
            throw EXIFError.unsupportedFormat("RAF: Invalid JPEG offset/length")
        }

        // Verify it's actually a JPEG
        let jpegStart = data.startIndex + jpegOffset
        guard data[jpegStart] == 0xFF, data[jpegStart + 1] == 0xD8 else {
            throw EXIFError.unsupportedFormat("RAF: Embedded data is not JPEG")
        }

        return JPEGInfo(offset: jpegOffset, length: jpegLength)
    }

    /// Rebuild a RAF file with a different-sized embedded JPEG
    private static func rebuildRAF(data: Data, jpegInfo: JPEGInfo, newJPEG: Data) throws -> Data {
        var result = Data()

        // Copy header up to the JPEG
        result.append(data[data.startIndex..<data.startIndex + jpegInfo.offset])

        // Insert new JPEG
        result.append(newJPEG)

        // Copy everything after the old JPEG
        let afterOldJPEG = jpegInfo.offset + jpegInfo.length
        if afterOldJPEG < data.count {
            result.append(data[(data.startIndex + afterOldJPEG)...])
        }

        // Update JPEG length in header (offset 88, big-endian UInt32)
        let newLength = UInt32(newJPEG.count).bigEndian
        withUnsafeBytes(of: newLength) { buf in
            for i in 0..<4 {
                result[result.startIndex + 88 + i] = buf[i]
            }
        }

        // Update CFA header/data offsets if they come after the JPEG
        let sizeDiff = newJPEG.count - jpegInfo.length

        if sizeDiff != 0 {
            // CFA header offset at byte 92
            try updateOffset(in: &result, at: 92, adjustment: sizeDiff, threshold: jpegInfo.offset)
            // CFA header length at byte 96 (doesn't change)
            // CFA data offset at byte 100
            try updateOffset(in: &result, at: 100, adjustment: sizeDiff, threshold: jpegInfo.offset)
            // CFA data length at byte 104 (doesn't change)
        }

        return result
    }

    /// Update a big-endian UInt32 offset if it points past a threshold
    private static func updateOffset(in data: inout Data, at position: Int, adjustment: Int, threshold: Int) throws {
        guard position + 4 <= data.count else { return }
        let current = Int(
            UInt32(data[data.startIndex + position]) << 24 |
            UInt32(data[data.startIndex + position + 1]) << 16 |
            UInt32(data[data.startIndex + position + 2]) << 8 |
            UInt32(data[data.startIndex + position + 3])
        )
        if current > threshold {
            guard let newValue = UInt32(exactly: current + adjustment)?.bigEndian else {
                throw EXIFError.writeFailed("RAF: the raw data offset is out of range")
            }
            withUnsafeBytes(of: newValue) { buf in
                for i in 0..<4 {
                    data[data.startIndex + position + i] = buf[i]
                }
            }
        }
    }
}
