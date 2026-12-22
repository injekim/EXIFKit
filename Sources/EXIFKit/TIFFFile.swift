import Foundation

// MARK: - TIFF File Container

/// Reads and writes EXIF metadata from standalone TIFF, DNG, and TIFF-based RAW files.
///
/// Write strategy (in place where possible, so saves don't grow the file):
/// 1. Each IFD's out-of-line values that are unchanged keep pointing at their original
///    bytes. Only new or changed values are appended. This also keeps MakerNotes at their
///    original offset, where any absolute offsets inside them stay valid.
/// 2. Each IFD's entry table is rewritten in its original slot when it fits, and appended
///    (with its pointer or the TIFF header updated) when it has grown.
/// 3. Image data offsets (StripOffsets, TileOffsets) are never touched.
public struct TIFFFileContainer {

    // Tags that reference image data — we must never modify these
    private static let imageDataTags: Set<UInt16> = [
        0x0111, // StripOffsets
        0x0117, // StripByteCounts
        0x0144, // TileOffsets
        0x0145, // TileByteCounts
        0x0201, // JPEGInterchangeFormat (thumbnail offset)
        0x0202, // JPEGInterchangeFormatLength
    ]

    // IFD0 tags a structure from another file may bring (plus Make/Model into a plain TIFF). The rest (image
    // layout, SubIFDs, DNG colour data, vendor tags, Orientation/resolution, which describe these pixels) stay the target's.
    static let foreignIFD0Tags: Set<UInt16> = [
        0x010D, Tag.imageDescription, Tag.software, Tag.dateTime, Tag.artist,
        0x013C, Tag.xmp, 0x4746, 0x4749, Tag.copyright, Tag.iptc, Tag.photoshop,
        0x9C9B, 0x9C9C, 0x9C9D, 0x9C9E, 0x9C9F,
    ]

    // MARK: - Reading

    public static func readEXIF(from data: Data) throws -> TIFFStructure {
        return try TIFFParser.parse(data)
    }

    // MARK: - Writing

    public static func writeEXIF(_ structure: TIFFStructure, to originalData: Data) throws -> Data {
        let originalStructure = try TIFFParser.parse(originalData)
        return try writeEXIFInternal(structure, to: originalData, originalStructure: originalStructure)
    }

    /// Internal write that accepts a pre-parsed original structure.
    /// Used by RAWContainer for formats with non-standard TIFF magic (ORF, RW2).
    ///
    /// - Parameter embedded: The data is an EXIF block inside a container (JPEG, PNG, HEIF), where IFD1 is
    ///   the thumbnail IFD, so a nil `structure.ifd1` removes it (zeroing it and its JPEG thumbnail).
    ///   In a TIFF file IFD1 may be an image, so it is never removed there; edits to it are written.
    internal static func writeEXIFInternal(
        _ structure: TIFFStructure,
        to originalData: Data,
        originalStructure original: TIFFStructure,
        embedded: Bool = false
    ) throws -> Data {
        var data = originalData
        // The target's own byte order: a structure read from another file may use the other one
        let byteOrder = original.byteOrder
        // From another file (or built fresh): written as-is, its IFD0 and IFD1 would describe the wrong pixels
        var structure = embedded ? structure : resolved(structure, onto: original, in: originalData)
        // IPTC is a byte stream Photoshop stores as LONG: re-encoded in the other byte order, it would be scrambled
        if structure.byteOrder != byteOrder, let value = structure.ifd0.value(for: Tag.iptc) {
            var words: [UInt32] = []
            if case .long(let word) = value { words = [word] }
            if case .longs(let list) = value { words = list }
            if !words.isEmpty {
                var writer = ByteWriter(byteOrder: structure.byteOrder)
                words.forEach { writer.writeUInt32($0) }
                structure.ifd0.set(tagID: Tag.iptc, value: .undefined(writer.data))
            }
        }

        var reader = ByteReader(data: data, byteOrder: byteOrder)
        try reader.seek(to: 4)
        let ifd0Offset = Int(try reader.readUInt32())

        var newIFD0 = structure.ifd0
        // Preserve all image-data tags from the original
        for tag in imageDataTags {
            if let entry = original.ifd0.entry(for: tag) {
                newIFD0.set(tagID: tag, value: entry.value)
            }
        }
        // Preserve next-IFD offset (IFD1 for thumbnail)
        newIFD0.nextIFDOffset = original.ifd0.nextIFDOffset
        var zeroing = Zeroing()
        if let ifd1 = structure.ifd1, original.ifd1 != nil || embedded {
            let previous = original.ifd1.flatMap { o in
                original.ifd0.nextIFDOffset == 0 ? nil : (ifd: o, offset: Int(original.ifd0.nextIFDOffset))
            }
            newIFD0.nextIFDOffset = try place(ifd1, replacing: previous, in: &data, byteOrder: byteOrder, zeroing: &zeroing)
        } else if embedded, original.ifd0.nextIFDOffset != 0 {
            // Zero only an IFD1 that parsed: an unreadable pointer may point anywhere, e.g. into the EXIF IFD
            if let ifd1 = original.ifd1 {
                if let start = ifd1.value(for: Tag.jpegInterchangeFormat)?.uint32Value.map(Int.init),
                   let length = ifd1.value(for: Tag.jpegInterchangeFormatLength)?.uint32Value.map(Int.init),
                   start + length <= data.count {
                    zeroing.stale.append(start..<start + length)
                }
                zeroing.stale += ifdRanges(in: data, at: Int(original.ifd0.nextIFDOffset), byteOrder: byteOrder)
            }
            newIFD0.nextIFDOffset = 0
        }

        // Sub-IFDs first: IFD0 holds their pointers
        for (pointerTag, ifd, originalIFD) in [
            (Tag.exifIFDPointer, structure.exifIFD, original.exifIFD),
            (Tag.gpsIFDPointer, structure.gpsIFD, original.gpsIFD),
        ] {
            guard let ifd else {
                // Zero the removed IFD so its values (GPS, MakerNote serial numbers...) can't be recovered
                if let pointer = original.ifd0.value(for: pointerTag)?.uint32Value {
                    zeroing.stale += ifdRanges(in: data, at: Int(pointer), byteOrder: byteOrder)
                }
                newIFD0.remove(tagID: pointerTag)
                continue
            }
            let originalOffset = original.ifd0.value(for: pointerTag)?.uint32Value.map(Int.init)
            let previous = originalIFD.flatMap { o in originalOffset.map { (ifd: o, offset: $0) } }
            let offset = try place(ifd, replacing: previous, in: &data, byteOrder: byteOrder, zeroing: &zeroing)
            newIFD0.set(tagID: pointerTag, value: .long(offset))
        }

        let newIFD0Offset = try place(newIFD0, replacing: (original.ifd0, ifd0Offset), in: &data, byteOrder: byteOrder, zeroing: &zeroing)
        // Zeroed only now, once every IFD is placed: IFDs can share value bytes, and a range one IFD
        // dropped may still be pointed at by another
        zeroing.apply(to: &data)
        if Int(newIFD0Offset) != ifd0Offset {
            // Patch the TIFF header to point to the new IFD0 (bytes 4-7)
            var writer = ByteWriter(byteOrder: byteOrder)
            writer.writeUInt32(newIFD0Offset)
            data.replaceSubrange((data.startIndex + 4)..<(data.startIndex + 8), with: writer.data)
        }

        // An embedded block holds no image but the thumbnail, which a write may remove
        if !embedded {
            var edits = [ifd0Offset: (old: original.ifd0, new: newIFD0, offset: Int(newIFD0Offset))]
            if let old = original.ifd1, let new = structure.ifd1, Int(original.ifd0.nextIFDOffset) != ifd0Offset {
                edits[Int(original.ifd0.nextIFDOffset)] = (old, new, Int(newIFD0.nextIFDOffset))
            }
            try requireImageDataIntact(in: data, from: originalData, byteOrder: byteOrder, edits: edits)
        }
        return data
    }

    /// `structure` as written onto `original` (parsed from `data`): whole when read from the same image, else only its metadata
    static func resolved(_ structure: TIFFStructure, onto original: TIFFStructure, in data: Data) -> TIFFStructure {
        structure.sourceTIFFData == data || isSameImage(structure, as: original, in: data)
            ? structure : metadata(of: structure, keepingImageOf: original, in: data)
    }

    /// Whether `structure` was read from the image in `data`, possibly before an earlier write. Writes never move
    /// or change image data, so the target's image bytes must be in `structure`'s source at the same offsets.
    /// Equal offsets alone aren't enough: every RW2 holds the same IFD0 placeholders, same-size TIFFs the same strips.
    /// shortcut: compares only each range's first 1 MB (RW2 raw data: 64 KB), so two shots identical there pass as one;
    /// sensor noise makes that unlikely for real shots. Compare whole ranges if a real pair ever collides.
    private static func isSameImage(_ structure: TIFFStructure, as original: TIFFStructure, in data: Data) -> Bool {
        guard let source = structure.sourceTIFFData,
              imageDataTags.union([0x014A, 0x0118]).allSatisfy({ structure.ifd0.value(for: $0) == original.ifd0.value(for: $0) })
        else { return false }
        // Real files have a handful of SubIFDs; a crafted pointer list mustn't multiply the work
        let subIFDs = Set(numbers(original.ifd0.value(for: 0x014A))).prefix(16).compactMap {
            try? IFDReader.readIFD(from: data, at: $0, byteOrder: original.byteOrder)
        }
        var ranges: Set<Range<Int>> = []
        for ifd in [original.ifd0] + (original.ifd1.map { [$0] } ?? []) + subIFDs {
            for (offsets, counts) in imageRangeTags {
                for (offset, count) in zip(numbers(ifd.value(for: offsets)), numbers(ifd.value(for: counts))) {
                    ranges.insert(offset..<offset + min(count, 1 << 20)) // a prefix tells images apart
                }
            }
        }
        if magic(of: data, byteOrder: original.byteOrder) == 0x0055, let raw = numbers(original.ifd0.value(for: 0x0118)).first {
            ranges.insert(raw..<raw + (1 << 16)) // RW2 RawDataOffset; its IFD0 strips are placeholders
        }
        let comparable = ranges.filter { !$0.isEmpty && $0.upperBound <= data.count && $0.upperBound <= source.count }
        return !comparable.isEmpty && comparable.allSatisfy {
            data[data.startIndex + $0.lowerBound..<data.startIndex + $0.upperBound]
                == source[source.startIndex + $0.lowerBound..<source.startIndex + $0.upperBound]
        }
    }

    private static func numbers(_ value: TagValue?) -> [Int] {
        switch value {
        case .short(let v)?: return [Int(v)]
        case .shorts(let v)?: return v.map(Int.init)
        case .long(let v)?: return [Int(v)]
        case .longs(let v)?: return v.map(Int.init)
        default: return []
        }
    }

    private static let imageRangeTags: [(offsets: UInt16, counts: UInt16)] = [
        (0x0111, 0x0117), (0x0144, 0x0145), (Tag.jpegInterchangeFormat, Tag.jpegInterchangeFormatLength),
    ]

    // Where an IFD's images are, and the layout decoders need to read them
    private static let imageLayoutTags: Set<UInt16> = imageDataTags.union([
        0x0100, 0x0101, 0x0102, 0x0103, 0x0106, 0x0115, 0x0116, 0x0142, 0x0143, 0x014A, 0x0118,
    ])

    /// The image layout tags in the IFD at `offset`, and the next IFD's offset. A tag whose entry can't be read is nil.
    private static func imageLayout(in data: Data, at offset: Int, byteOrder: ByteOrder) -> (tags: [UInt16: [Int]?], next: Int)? {
        guard let ifd = try? IFDReader.readIFD(from: data, at: offset, byteOrder: byteOrder, tags: imageLayoutTags),
              let layout = try? IFDLayout(in: data, at: offset, byteOrder: byteOrder) else { return nil }
        var tags: [UInt16: [Int]?] = [:]
        for tag in layout.entries.keys where imageLayoutTags.contains(tag) {
            tags.updateValue(ifd.value(for: tag).map(numbers), forKey: tag)
        }
        return (tags, Int(ifd.nextIFDOffset))
    }

    /// Throws if `result`, a write or scrub of `original`, changed image data that any of its IFDs records (the main
    /// chain, where a CR2's raw data is in the 4th IFD, and SubIFDs), or what those IFDs say about it. A damaged count,
    /// type or offset can make an IFD claim image bytes or other IFDs as its own values, which are then zeroed, or
    /// make an entry unreadable, which is then dropped, though the photo still decodes.
    /// shortcut: a range past the end of the file is skipped, since its count may be the damaged part, so a
    /// truncated photo isn't protected; check it up to the end if those turn up damaged as well.
    /// - Parameter edits: By offset in `original`, the IFDs a write replaced: as read, as written, and where they are now
    private static func requireImageDataIntact(in result: Data, from original: Data, byteOrder: ByteOrder,
                                               edits: [Int: (old: IFD, new: IFD, offset: Int)] = [:]) throws {
        let damaged = EXIFError.writeFailed("The file's metadata is damaged: this write would overwrite its image data")
        var reader = ByteReader(data: original, byteOrder: byteOrder)
        try reader.seek(to: 4)
        let ifd0Offset = Int(try reader.readUInt32())
        // A damaged header can point into the image data, whose bytes are then "IFD0": most of its types are invalid
        let types = try IFDLayout(in: original, at: ifd0Offset, byteOrder: byteOrder).entries.values.map { entry in
            var reader = ByteReader(data: entry, byteOrder: byteOrder)
            try reader.seek(to: 2)
            return try reader.readUInt16()
        }
        guard types.filter({ (1...13).contains($0) || $0 == 129 }).count * 2 >= types.count else { // 129: EXIF 3.0 UTF-8
            throw EXIFError.writeFailed("The file's header is damaged: it doesn't point at an IFD")
        }

        // An empty value's offset can be 0: a damaged count then claims the header.
        reader = ByteReader(data: result, byteOrder: byteOrder)
        try reader.seek(to: 4)
        guard result.prefix(4) == original.prefix(4), Int(try reader.readUInt32()) == edits[ifd0Offset]?.offset ?? ifd0Offset else { throw damaged }

        var pending = [ifd0Offset]
        var visited = Set<Int>()
        var ranges: [Range<Int>] = []
        var budget = max(original.count, 1 << 16) // values in all IFDs: a crafted file can share one long table among many
        while let offset = pending.popLast() {
            guard offset >= 8, visited.count < 1000, visited.insert(offset).inserted,
                  let before = imageLayout(in: original, at: offset, byteOrder: byteOrder) else { continue }
            var expected = before.tags
            let edit = edits[offset]
            if let edit {
                for tag in imageLayoutTags where edit.old.value(for: tag) != edit.new.value(for: tag) {
                    if let value = edit.new.value(for: tag) { expected[tag] = numbers(value) } else { expected[tag] = nil }
                }
            }
            // Only a replaced IFD may have moved or lead elsewhere
            guard let after = imageLayout(in: result, at: edit?.offset ?? offset, byteOrder: byteOrder),
                  after.tags == expected, edit != nil || after.next == before.next else { throw damaged }

            func values(_ tag: UInt16) -> [Int] { (before.tags[tag] ?? nil) ?? [] }
            budget -= before.tags.values.reduce(0) { $0 + ($1?.count ?? 0) }
            guard budget >= 0 else { throw damaged }
            for (offsets, counts) in imageRangeTags { ranges += zip(values(offsets), values(counts)).map { $0..<$0 + $1 } }
            pending += values(0x014A).prefix(1000) + [before.next]
        }
        // The bytes images cover, cut where the next one starts. A range over IFD0 itself is wrong: metadata there may change
        ranges.removeAll(where: \.isEmpty)
        var reach: [Int: Int] = [:]
        for range in ranges where range.upperBound <= original.count && !range.contains(ifd0Offset) {
            reach[range.lowerBound] = max(reach[range.lowerBound] ?? 0, range.upperBound)
        }
        let starts = Set(ranges.map(\.lowerBound)).sorted()
        var covered = 0
        let changed = changedRanges(zip(starts, starts.dropFirst() + [.max]).compactMap { start, next in
            covered = max(covered, reach[start] ?? 0)
            return start < covered ? start..<min(covered, next) : nil
        }, in: result, from: original)
        guard !changed.isEmpty else { return }

        // Some writers overstate the last strip's count, so it reaches into metadata after the image. That metadata
        // runs to the range's end or the next image, with only zeros between. A damaged value inside the image has
        // image bytes after it, or runs on far past the image.
        // shortcut: a damaged value over an image's last 64 KB and beyond its end passes for such metadata; if real
        // files turn up damaged that way, decode the image to find where it ends.
        var metadata: [Range<Int>] = []
        var seen = Set<Int>()
        func collect(_ offset: Int, following pointers: [UInt16]) {
            guard seen.insert(offset).inserted,
                  let ifd = try? IFDReader.readIFD(from: original, at: offset, byteOrder: byteOrder, tags: Set(pointers)) else { return }
            metadata += ifdRanges(in: original, at: offset, byteOrder: byteOrder)
            for tag in pointers {
                if let next = numbers(ifd.value(for: tag)).first { collect(next, following: tag == Tag.exifIFDPointer ? [Tag.interopIFDPointer] : []) }
            }
        }
        for offset in visited { collect(offset, following: [Tag.exifIFDPointer, Tag.gpsIFDPointer]) }
        guard changed.count * metadata.count <= 1 << 24 else { throw damaged } // bounds the work on a crafted file
        metadata.sort { $0.upperBound > $1.upperBound }
        for range in changed {
            var end = range.upperBound
            for value in metadata where value.lowerBound > range.lowerBound && value.lowerBound < end {
                guard value.upperBound >= end
                        || original[(original.startIndex + value.upperBound)..<(original.startIndex + end)].allSatisfy({ $0 == 0 }) else { break }
                end = value.lowerBound
            }
            guard range.upperBound - end <= 1 << 16,
                  changedRanges([range.lowerBound..<end], in: result, from: original).isEmpty else { throw damaged }
        }
    }

    /// The parts of `ranges`, all within `original`, that don't hold the same bytes in both. Overlaps are compared once.
    static func changedRanges(_ ranges: [Range<Int>], in result: Data, from original: Data) -> [Range<Int>] {
        var done = 0
        return ranges.sorted(by: { $0.lowerBound < $1.lowerBound }).compactMap { range in
            guard range.upperBound > done else { return nil }
            let start = max(range.lowerBound, done)
            done = range.upperBound
            return done <= result.count && original[(original.startIndex + start)..<(original.startIndex + done)]
                == result[(result.startIndex + start)..<(result.startIndex + done)] ? nil : start..<done
        }
    }

    private static func magic(of data: Data, byteOrder: ByteOrder) -> UInt16? {
        var reader = ByteReader(data: data, byteOrder: byteOrder)
        guard (try? reader.seek(to: 2)) != nil else { return nil }
        return try? reader.readUInt16()
    }

    /// `structure`'s metadata on `original`'s image: IFD0's metadata tags and the EXIF and GPS IFDs come from
    /// `structure`; everything decoders read (the rest of IFD0, IFD1, the MakerNote, the EXIF CFAPattern that
    /// LibRaw reads for Olympus) and pointers into the target file (InteropIFD) stay `original`'s.
    private static func metadata(of structure: TIFFStructure, keepingImageOf original: TIFFStructure, in data: Data) -> TIFFStructure {
        var result = structure
        result.ifd0 = original.ifd0
        // RAW decoders pick their decoder from Make/Model, so a RAW or DNG keeps its own; a plain TIFF takes the source's
        let isRAW = original.exifIFD?.entry(for: Tag.makerNote) != nil || original.ifd0.entry(for: 0xC612) != nil
            || original.ifd0.entry(for: 0x014A) != nil || magic(of: data, byteOrder: original.byteOrder) != 42
        for tag in foreignIFD0Tags.union(isRAW ? [] : [Tag.make, Tag.model]) {
            if let entry = structure.ifd0.entry(for: tag) {
                result.ifd0.set(tagID: tag, value: entry.value)
            } else {
                result.ifd0.remove(tagID: tag)
            }
        }
        result.ifd1 = original.ifd1
        let targetTags = [Tag.makerNote, Tag.interopIFDPointer, 0xA302]
        let keep = targetTags.compactMap { original.exifIFD?.entry(for: $0) }
        if result.exifIFD != nil || !keep.isEmpty {
            var exif = result.exifIFD ?? IFD()
            targetTags.forEach { exif.remove(tagID: $0) }
            for entry in keep { exif.set(tagID: entry.tagID, value: entry.value) }
            result.exifIFD = exif
        }
        return result
    }

    /// Write `ifd` over the IFD it replaces: unchanged values keep their original bytes, and the
    /// entry table reuses the original slot if it fits. Returns where the table ended up.
    private static func place(
        _ ifd: IFD,
        replacing original: (ifd: IFD, offset: Int)?,
        in data: inout Data,
        byteOrder: ByteOrder,
        zeroing: inout Zeroing
    ) throws -> UInt32 {
        var existing: [UInt16: (value: TagValue, entry: Data, range: Range<Int>?)] = [:]
        var slot: Range<Int>? = nil
        var oldValues: [Range<Int>] = []
        if let original, let layout = try? IFDLayout(in: data, at: original.offset, byteOrder: byteOrder) {
            slot = layout.table
            oldValues = Array(layout.values.values)
            // A duplicated tag's raw entry may not be the one the reader kept: re-encode those
            for entry in original.ifd.entries where !layout.duplicates.contains(entry.tagID) {
                if let raw = layout.entries[entry.tagID] { existing[entry.tagID] = (entry.value, raw, layout.values[entry.tagID]) }
            }
        }

        // TIFF requires word-aligned IFDs and values; IFDWriter output is even-sized
        let appendOffset = data.count + data.count % 2
        let tableSize = 2 + 12 * ifd.entries.count + 4
        let inPlace = slot.map { tableSize <= $0.count } ?? false
        let tableOffset = inPlace ? slot!.lowerBound : appendOffset
        let (table, overflow, reused) = IFDWriter.writeIFD(
            ifd,
            overflowOffset: UInt32(inPlace ? appendOffset : appendOffset + tableSize),
            byteOrder: byteOrder,
            existing: existing
        )

        // Zero (later) what the new IFD no longer points at, so replaced or removed values (an old GPS
        // position, say) can't be recovered from dead space.
        zeroing.stale += oldValues
        zeroing.inUse += reused
        if let slot {
            if inPlace { zeroing.inUse.append(slot.lowerBound..<slot.lowerBound + table.count) } else { zeroing.stale.append(slot) }
        }

        var appended = overflow
        if let slot, inPlace {
            let start = data.startIndex + slot.lowerBound
            data.replaceSubrange(start..<start + slot.count, with: table + Data(count: slot.count - table.count))
        } else {
            appended = table + overflow
        }
        if !appended.isEmpty {
            if data.count < appendOffset { data.append(0) }
            data.append(appended)
        }
        return UInt32(tableOffset)
    }

    /// Where the last IFD table, value or thumbnail of an EXIF block ends (word-aligned). Anything after
    /// is padding as far as the IFDs go: Fujifilm fills its block out to ~64 KB.
    static func usedLength(of data: Data, structure: TIFFStructure) -> Int {
        let byteOrder = structure.byteOrder
        var reader = ByteReader(data: data, byteOrder: byteOrder)
        let ifd0Offset = (try? reader.seek(to: 4)).flatMap { try? reader.readUInt32() }
        let ifdOffsets = [ifd0Offset, structure.ifd0.nextIFDOffset,
                          structure.ifd0.value(for: Tag.exifIFDPointer)?.uint32Value,
                          structure.ifd0.value(for: Tag.gpsIFDPointer)?.uint32Value,
                          structure.exifIFD?.value(for: Tag.interopIFDPointer)?.uint32Value]
            .compactMap { $0 }.filter { $0 != 0 }.map(Int.init)
        var end = 8
        for offset in ifdOffsets {
            guard let layout = try? IFDLayout(in: data, at: offset, byteOrder: byteOrder) else { return data.count }
            end = max(end, layout.table.upperBound, layout.values.values.map(\.upperBound).max() ?? 0)
        }
        if let ifd1 = structure.ifd1,
           let start = ifd1.value(for: Tag.jpegInterchangeFormat)?.uint32Value,
           let length = ifd1.value(for: Tag.jpegInterchangeFormatLength)?.uint32Value {
            end = max(end, Int(start) + Int(length))
        }
        return min(end + end % 2, data.count)
    }

    // MARK: - Scrubbing

    /// Byte ranges a write leaves behind, zeroed in one pass at the end except where still in use
    struct Zeroing {
        var stale: [Range<Int>] = []
        var inUse: [Range<Int>] = []

        func apply(to data: inout Data) {
            let inUse = inUse.sorted { $0.lowerBound < $1.lowerBound }
            for range in stale {
                var start = range.lowerBound
                for used in inUse where used.overlaps(range) {
                    if used.lowerBound > start { reset(start..<used.lowerBound, in: &data) }
                    start = max(start, used.upperBound)
                }
                if start < range.upperBound { reset(start..<range.upperBound, in: &data) }
            }
        }

        private func reset(_ range: Range<Int>, in data: inout Data) {
            let range = max(range.lowerBound, 0)..<min(range.upperBound, data.count)
            guard !range.isEmpty else { return }
            data.resetBytes(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
        }
    }

    /// An IFD's entry table and out-of-line values, or none if it doesn't parse
    static func ifdRanges(in data: Data, at offset: Int, byteOrder: ByteOrder) -> [Range<Int>] {
        guard let layout = try? IFDLayout(in: data, at: offset, byteOrder: byteOrder) else { return [] }
        return [layout.table] + layout.values.values
    }

    /// Remove identifying tags from every IFD in a TIFF file, including those `TIFFStructure` doesn't
    /// model: the chain after IFD1 (pages, RAW previews), SubIFDs (0x014A), and the EXIF and GPS IFDs
    /// any of them point to. A removed entry leaves its table (the others move up, so no value moves)
    /// and its value bytes are zeroed; a GPS IFD is zeroed whole.
    /// shortcut: a removed value's bytes are zeroed even if another entry shares them (no real file seen does).
    static func scrubIdentifyingTags(in data: inout Data, byteOrder: ByteOrder) throws {
        let original = data
        var visited = Set<Int>()
        var imageTags = TIFFStructure.identifyingImageTags
        func scrub(_ offset: Int, removing tags: [UInt16]) {
            guard offset >= 8, visited.count < 1000, visited.insert(offset).inserted,
                  let ifd = try? IFDReader.readIFD(from: data, at: offset, byteOrder: byteOrder),
                  let layout = try? IFDLayout(in: data, at: offset, byteOrder: byteOrder) else { return }
            var reader = ByteReader(data: data, byteOrder: byteOrder)
            var kept = Data()
            var dropped = false
            for i in 0..<(layout.table.count - 6) / 12 {
                let entryStart = offset + 2 + i * 12
                guard (try? reader.seek(to: entryStart)) != nil, let tag = try? reader.readUInt16() else { return }
                if tag == Tag.gpsIFDPointer, let pointer = ifd.value(for: tag)?.uint32Value {
                    try? zeroIFD(in: &data, at: Int(pointer), byteOrder: byteOrder)
                } else if !tags.contains(tag) {
                    kept += data[(data.startIndex + entryStart)..<(data.startIndex + entryStart + 12)]
                    continue
                }
                if let range = layout.values[tag] {
                    data.resetBytes(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
                }
                dropped = true
            }
            if dropped {
                var table = ByteWriter(byteOrder: byteOrder)
                table.writeUInt16(UInt16(kept.count / 12))
                table.writeBytes(kept)
                table.writeUInt32(ifd.nextIFDOffset)
                let start = data.startIndex + layout.table.lowerBound
                data.replaceSubrange(start..<start + layout.table.count,
                                     with: table.data + Data(count: layout.table.count - table.data.count))
            }
            if let exif = ifd.value(for: Tag.exifIFDPointer)?.uint32Value {
                scrub(Int(exif), removing: TIFFStructure.identifyingExifTags)
            }
            let subIFDs: [UInt32] = switch ifd.value(for: 0x014A) {
            case .long(let v)?: [v]
            case .longs(let v)?: v
            default: []
            }
            for sub in subIFDs { scrub(Int(sub), removing: imageTags) }
            if ifd.nextIFDOffset != 0 { scrub(Int(ifd.nextIFDOffset), removing: imageTags) }
        }
        var reader = ByteReader(data: data, byteOrder: byteOrder)
        guard (try? reader.seek(to: 4)) != nil, let ifd0 = try? reader.readUInt32() else { return }
        let dng = (try? IFDReader.readIFD(from: data, at: Int(ifd0), byteOrder: byteOrder))?.entry(for: TIFFStructure.dngVersion) != nil
        imageTags = TIFFStructure.identifyingImageTags + (dng ? [TIFFStructure.dngPrivateData] : [])
        scrub(Int(ifd0), removing: imageTags)
        try requireImageDataIntact(in: data, from: original, byteOrder: byteOrder)
    }

    /// Zero an IFD's entry table and its out-of-line values.
    ///
    /// Rewrites only unlink old IFDs, so their bytes stay in the file; strip uses this
    /// so removed metadata (e.g. GPS) can't be recovered from dead space.
    static func zeroIFD(in data: inout Data, at ifdOffset: Int, byteOrder: ByteOrder) throws {
        let layout = try IFDLayout(in: data, at: ifdOffset, byteOrder: byteOrder)
        for range in [layout.table] + layout.values.values {
            data.resetBytes(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
        }
    }
}

// MARK: - IFD Layout

/// Where an IFD's entry table and out-of-line values sit in the data.
struct IFDLayout {
    let table: Range<Int>
    /// Out-of-line value bytes by tag (values of 4 bytes or less live inside the table)
    var values: [UInt16: Range<Int>] = [:]
    /// The raw 12-byte entries by tag, and the tags that appear more than once
    var entries: [UInt16: Data] = [:]
    var duplicates: Set<UInt16> = []

    init(in data: Data, at offset: Int, byteOrder: ByteOrder) throws {
        var reader = ByteReader(data: data, byteOrder: byteOrder)
        try reader.seek(to: offset)
        let entryCount = Int(try reader.readUInt16())
        table = offset..<offset + 2 + entryCount * 12 + 4
        guard table.upperBound <= data.count else {
            throw EXIFError.corruptedIFD("IFD table at \(offset) extends past end of data")
        }
        for i in 0..<entryCount {
            let entryStart = data.startIndex + offset + 2 + i * 12
            let tag = try reader.readUInt16()
            if entries[tag] != nil { duplicates.insert(tag) }
            entries[tag] = Data(data[entryStart..<entryStart + 12])
            let typeRaw = try reader.readUInt16()
            // Type 13 (IFD) is a LONG, as in IFDReader
            let type = EXIFDataType(rawValue: typeRaw == 13 ? EXIFDataType.long.rawValue : typeRaw)
            let size = Int(try reader.readUInt32()) * (type?.unitSize ?? (typeRaw == 129 ? 1 : 0)) // 129: EXIF 3.0 UTF-8
            let valueOffset = Int(try reader.readUInt32())
            if size > 4, valueOffset + size <= data.count {
                values[tag] = valueOffset..<valueOffset + size
            }
        }
    }
}
