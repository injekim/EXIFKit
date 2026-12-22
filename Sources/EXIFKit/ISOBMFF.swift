import Foundation

// MARK: - ISOBMFF Box

/// A parsed ISOBMFF (ISO 14496-12) box.
///
/// ISOBMFF is a hierarchical container format used by HEIF, HEIC, MP4, CR3, etc.
/// Each "box" has:
///   - 4 bytes: size (includes the 8-byte header)
///   - 4 bytes: type (4 ASCII characters, e.g., "ftyp", "moov", "meta")
///   - If size == 1: 8 bytes extended size follows
///   - If size == 0: box extends to end of file
///   - Remaining bytes: box payload (may contain child boxes)
///
/// Some boxes are "full boxes" that have an additional 4-byte version+flags field.
public struct ISOBMFFBox: Sendable {
    /// 4-character box type (e.g., "ftyp", "moov", "meta", "uuid")
    public let type: String

    /// Raw payload data (after the header, not including children).
    /// Empty for `mdat`, whose contents are only addressed by file offset and aren't copied.
    public let data: Data

    /// Child boxes (if this is a container box)
    public var children: [ISOBMFFBox]

    /// Offset of this box in the original file
    public let fileOffset: Int

    /// Total size including header
    public let totalSize: Int

    /// Is this a "full box" (has version + flags)?
    public var isFullBox: Bool {
        // These box types are defined as FullBox in the spec
        ["meta", "hdlr", "pitm", "iloc", "iinf", "infe", "ispe", "iref", "ipma"].contains(type)
    }

    /// For full boxes: version byte
    public var version: UInt8? {
        guard isFullBox, data.count >= 4 else { return nil }
        return data[data.startIndex]
    }

    /// For full boxes: flags (3 bytes)
    public var flags: UInt32? {
        guard isFullBox, data.count >= 4 else { return nil }
        return UInt32(data[data.startIndex + 1]) << 16 |
               UInt32(data[data.startIndex + 2]) << 8 |
               UInt32(data[data.startIndex + 3])
    }

    /// Payload data after version+flags for full boxes
    public var payloadData: Data {
        if isFullBox && data.count >= 4 {
            return Data(data.dropFirst(4))
        }
        return data
    }

    // MARK: - Child lookup

    /// Find first child box of a given type
    public func child(ofType type: String) -> ISOBMFFBox? {
        children.first(where: { $0.type == type })
    }

    /// Find all child boxes of a given type
    public func children(ofType type: String) -> [ISOBMFFBox] {
        children.filter({ $0.type == type })
    }

    /// Find a box by path (e.g., "moov/meta/iinf")
    public func find(path: String) -> ISOBMFFBox? {
        let components = path.split(separator: "/").map(String.init)
        var current: ISOBMFFBox? = self
        for component in components {
            current = current?.child(ofType: component)
        }
        return current
    }
}

// MARK: - ISOBMFF Parser

/// Parses ISO Base Media File Format (ISOBMFF) containers.
///
/// Used by:
/// - **HEIF/HEIC**: Apple's default photo format since iPhone 7
/// - **Canon CR3**: Canon's modern RAW format (EOS R series, newer DSLRs)
/// - **AVIF**: AV1 Image File Format
///
/// The parser recursively descends into known container boxes to build
/// a tree structure. Unknown boxes are preserved as opaque blobs.
public struct ISOBMFFParser {

    /// An empty XMP packet padded with spaces to `length` bytes (zeros if it doesn't fit), to blank
    /// an XMP item or box in place without leaving readers an invalid packet
    static func blankXMPPacket(length: Int) -> Data {
        let head = Data("<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>".utf8)
        let tail = Data("<?xpacket end=\"w\"?>".utf8)
        guard length >= head.count + tail.count else { return Data(count: length) }
        return head + Data(repeating: 0x20, count: length - head.count - tail.count) + tail
    }

    /// Known container box types that contain child boxes
    private static let containerTypes: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "dinf",
        "meta", "iprp", "ipco", "iref", "edts",
        "iinf",                            // Item info (FullBox + entry_count)
        "uuid",                            // 16-byte UUID prefix before children
    ]

    /// Parse an ISOBMFF file into a list of top-level boxes
    public static func parse(_ data: Data) throws -> [ISOBMFFBox] {
        return try parseBoxes(from: data, offset: 0, length: data.count, depth: 0)
    }

    /// Recursively parse boxes from a data region
    private static func parseBoxes(
        from data: Data,
        offset: Int,
        length: Int,
        depth: Int
    ) throws -> [ISOBMFFBox] {
        // Prevent infinite recursion
        guard depth < 20 else { return [] }

        var boxes: [ISOBMFFBox] = []
        var pos = offset

        while pos < offset + length {
            guard pos + 8 <= data.count else { break }

            // Read box size (4 bytes big-endian)
            let size = Int(
                UInt32(data[data.startIndex + pos]) << 24 |
                UInt32(data[data.startIndex + pos + 1]) << 16 |
                UInt32(data[data.startIndex + pos + 2]) << 8 |
                UInt32(data[data.startIndex + pos + 3])
            )

            // Read box type (4 ASCII bytes)
            let typeData = data[(data.startIndex + pos + 4)..<(data.startIndex + pos + 8)]
            let type = String(data: Data(typeData), encoding: .ascii) ?? "????"

            // Determine actual box size
            var headerSize = 8
            var boxSize: Int

            if size == 1 {
                // Extended size (8 bytes)
                guard pos + 16 <= data.count else { break }
                headerSize = 16
                var reader = ByteReader(data: data, byteOrder: .bigEndian)
                try reader.seek(to: pos + 8)
                let extSize = try UInt64(reader.readUInt32()) << 32 | UInt64(reader.readUInt32())
                boxSize = Int(clamping: extSize)
            } else if size == 0 {
                // Box extends to end of data
                boxSize = (offset + length) - pos
            } else {
                boxSize = size
            }

            guard boxSize >= headerSize else { break }
            if boxSize > data.count - pos {
                // Truncated box — take what we can
                boxSize = data.count - pos
            }

            // Extract payload
            let payloadStart = pos + headerSize
            let payloadLength = boxSize - headerSize
            let payloadData: Data

            // mdat holds the image data and is only ever addressed by offset: don't copy it
            if type != "mdat" && payloadLength > 0 && payloadStart + payloadLength <= data.count {
                payloadData = Data(data[(data.startIndex + payloadStart)..<(data.startIndex + payloadStart + payloadLength)])
            } else {
                payloadData = Data()
            }

            // Recursively parse children for container boxes
            var children: [ISOBMFFBox] = []
            if containerTypes.contains(type) && payloadLength > 8 {
                // Different box types have different prefixes before child boxes
                let skipBytes: Int
                if type == "meta" || type == "iref" {
                    // FullBox: skip version(1) + flags(3)
                    skipBytes = 4
                } else if type == "iinf" {
                    // FullBox + entry_count: 2 bytes in version 0, 4 bytes after
                    skipBytes = data[data.startIndex + payloadStart] == 0 ? 6 : 8
                } else if type == "uuid" {
                    // UUID identifier prefix (16 bytes) before child boxes
                    skipBytes = 16
                } else {
                    skipBytes = 0
                }

                if payloadLength > skipBytes + 8 {
                    let childOffset = payloadStart + skipBytes
                    let childLength = payloadLength - skipBytes
                    children = (try? parseBoxes(from: data, offset: childOffset, length: childLength, depth: depth + 1)) ?? []
                }
            }

            let box = ISOBMFFBox(
                type: type,
                data: payloadData,
                children: children,
                fileOffset: pos,
                totalSize: boxSize
            )
            boxes.append(box)

            pos += boxSize
        }

        return boxes
    }

    // MARK: - EXIF Extraction from ISOBMFF

    /// Extract EXIF data from an ISOBMFF container.
    ///
    /// EXIF in ISOBMFF is typically stored in one of these locations:
    /// - `meta/iinf` + `meta/iloc` → locate the Exif item → read TIFF data
    /// - Canon CR3: `moov/uuid/CMT1` (IFD0), `CMT2` (EXIF), `CMT3` (MakerNote), `CMT4` (GPS)
    ///
    /// Returns the raw TIFF data block if found.
    public static func extractEXIFData(from boxes: [ISOBMFFBox], fileData: Data) -> Data? {
        // Strategy 1: Look for Exif item in meta box (HEIF style)
        if let exifData = extractFromMetaBox(boxes: boxes, fileData: fileData) {
            return exifData
        }

        // Strategy 2: Look for Canon CR3 metadata boxes
        if let exifData = extractFromCR3(boxes: boxes, fileData: fileData) {
            return exifData
        }

        return nil
    }

    /// HEIF-style: find the Exif item through meta/iloc
    private static func extractFromMetaBox(boxes: [ISOBMFFBox], fileData: Data) -> Data? {
        guard let meta = boxes.first(where: { $0.type == "meta" }),
              let iloc = meta.child(ofType: "iloc"),
              let locations = try? ItemLocations(iloc) else { return nil }

        // 0 = no Exif item declared: try every item and keep the first that holds TIFF data
        let exifItemID = findExifItemID(in: meta)

        for item in locations.items where item.constructionMethod == 0 && (exifItemID == 0 || item.itemID == exifItemID) {
            for extent in item.extents {
                guard let range = item.fileRange(of: extent, fileSize: fileData.count) else { continue }
                let itemData = fileData[(fileData.startIndex + range.lowerBound)..<(fileData.startIndex + range.upperBound)]
                if let tiff = tiffData(inExifItem: itemData) { return tiff }
            }
        }

        return nil
    }

    /// The TIFF block inside an Exif item.
    ///
    /// ISO 23008-12 puts a big-endian UInt32 offset to the TIFF header first (counted from the
    /// end of that field, usually 6 to skip "Exif\0\0"). Some writers, including EXIFKit before
    /// it wrote that field big-endian, need the fallbacks: "Exif\0\0" after the field, bare "Exif\0\0", bare TIFF.
    static func tiffData(inExifItem item: Data) -> Data? {
        let bytes = Data(item)
        func tiff(at i: Int) -> Data? {
            guard i >= 0, i + 8 <= bytes.count, bytes[i] == bytes[i + 1],
                  bytes[i] == 0x49 || bytes[i] == 0x4D else { return nil }
            return bytes.subdata(in: i..<bytes.count)
        }
        var reader = ByteReader(data: bytes, byteOrder: .bigEndian)
        let headerOffset = (try? reader.readUInt32()).map(Int.init) ?? 0
        return tiff(at: 4 + headerOffset) ?? tiff(at: 10) ?? tiff(at: 6) ?? tiff(at: 0)
    }

    /// Find the item ID of the "Exif" item from the iinf box (0 if none): the one describing the primary
    /// image when the file holds several, else the first
    static func findExifItemID(in meta: ISOBMFFBox) -> UInt32 {
        let ids = itemInfos(in: meta).filter { $0.type == Data("Exif".utf8) }.map(\.id)
        // An Exif item describing a grid's tile rather than the grid primary falls back to the first
        if ids.count > 1, let primary = primaryItemID(in: meta) {
            let described = describedItems(in: meta)
            if let id = ids.first(where: { described[$0]?.contains(primary) == true }) { return id }
        }
        return ids.first ?? 0
    }

    /// The chunks of image data that a moov box's tracks record, within a file of `fileSize` bytes
    static func chunkRanges(in moov: ISOBMFFBox, fileSize: Int) -> [Range<Int>] {
        moov.children(ofType: "trak").flatMap { track -> [Range<Int>] in
            guard let table = track.find(path: "mdia/minf/stbl"), let sizes = table.child(ofType: "stsz")?.data,
                  let map = table.child(ofType: "stsc")?.data,
                  let offsets = (table.child(ofType: "co64") ?? table.child(ofType: "stco")) else { return [] }
            // Each starts with version and flags. stsz: a size for all samples or 0, count, sizes.
            // stsc: count, then first chunk (from 1), samples per chunk, description. co64/stco: count, offsets.
            var size = ByteReader(data: sizes, byteOrder: .bigEndian), run = ByteReader(data: map, byteOrder: .bigEndian)
            var offset = ByteReader(data: offsets.data, byteOrder: .bigEndian)
            var ranges: [Range<Int>] = []
            try? { // a short table ends the list
                try size.seek(to: 4); try run.seek(to: 4); try offset.seek(to: 4)
                let common = Int(try size.readUInt32())
                var samplesLeft = Int(try size.readUInt32())
                var runsLeft = Int(try run.readUInt32())
                func nextRun() throws -> (first: Int, samples: Int)? {
                    guard runsLeft > 0 else { return nil }
                    runsLeft -= 1
                    let next = (Int(try run.readUInt32()), Int(try run.readUInt32()))
                    _ = try run.readUInt32()
                    return next
                }
                var perChunk = 0
                var next = try nextRun()
                for chunk in 1...max(1, Int(try offset.readUInt32())) {
                    if let run = next, run.first <= chunk { perChunk = run.samples; next = try nextRun() }
                    let high = offsets.type == "co64" ? Int(try offset.readUInt32()) : 0
                    let start = high << 32 | Int(try offset.readUInt32())
                    let samples = min(perChunk, samplesLeft)
                    samplesLeft -= samples
                    let length = common != 0 ? min(samples, fileSize) * common : try (0..<samples).reduce(0) { sum, _ in try sum + Int(size.readUInt32()) }
                    if (0...fileSize).contains(start), length <= fileSize - start { ranges.append(start..<start + length) }
                    if samplesLeft == 0 { break }
                }
            }()
            return ranges
        }
    }

    /// Each `infe` entry (version 2+): item ID, 4-byte item type, and for "mime" items the content type
    static func itemInfos(in meta: ISOBMFFBox) -> [(id: UInt32, type: Data, contentType: String?)] {
        guard let iinf = meta.child(ofType: "iinf") else { return [] }

        return iinf.children(ofType: "infe").compactMap { infe in
            // Version 2: item_id(2), version 3: item_id(4); then item_protection_index(2) + item_type(4),
            // item_name (NUL-terminated), and for "mime" content_type (NUL-terminated)
            var reader = ByteReader(data: infe.payloadData, byteOrder: .bigEndian)
            guard let itemID = try? (infe.version ?? 0) >= 3 ? reader.readUInt32() : UInt32(reader.readUInt16()),
                  (try? reader.readUInt16()) != nil,
                  let itemType = try? reader.readBytes(4) else { return nil }

            var contentType: String? = nil
            if itemType == Data("mime".utf8) {
                let strings = reader.data.dropFirst(reader.offset).split(separator: 0, omittingEmptySubsequences: false)
                if strings.count > 1 { contentType = String(decoding: strings[1], as: UTF8.self) }
            }
            return (itemID, itemType, contentType)
        }
    }

    /// The primary item's ID (pitm)
    static func primaryItemID(in meta: ISOBMFFBox) -> UInt32? {
        guard let pitm = meta.child(ofType: "pitm") else { return nil }
        var reader = ByteReader(data: pitm.payloadData, byteOrder: .bigEndian)
        return (pitm.version ?? 0) == 0 ? (try? reader.readUInt16()).map(UInt32.init) : try? reader.readUInt32()
    }

    /// The items each metadata item describes, from iref "cdsc" (content describes) references
    static func describedItems(in meta: ISOBMFFBox) -> [UInt32: [UInt32]] {
        guard let iref = meta.child(ofType: "iref") else { return [:] }
        let wide = (iref.version ?? 0) != 0 // version 1: 32-bit item IDs
        var described: [UInt32: [UInt32]] = [:]
        for reference in iref.children(ofType: "cdsc") {
            var reader = ByteReader(data: reference.data, byteOrder: .bigEndian)
            func itemID() throws -> UInt32 { wide ? try reader.readUInt32() : UInt32(try reader.readUInt16()) }
            guard let from = try? itemID(), let count = try? reader.readUInt16() else { continue }
            described[from, default: []] += (0..<count).compactMap { _ in try? itemID() }
        }
        return described
    }

    /// Canon CR3: extract TIFF data from CMT boxes
    private static func extractFromCR3(boxes: [ISOBMFFBox], fileData: Data) -> Data? {
        // CR3 stores metadata in moov/uuid/ with Canon-specific boxes:
        // CMT1 = IFD0 (TIFF header + IFD)
        // CMT2 = EXIF IFD
        // CMT3 = Canon MakerNote
        // CMT4 = GPS IFD
        //
        // Each CMT box contains raw TIFF-format IFD data.
        // CMT1 is the primary one that acts as a standard TIFF structure.

        for box in boxes {
            if box.type == "moov" {
                // Search through moov's children for uuid boxes containing CMT data
                for child in box.children {
                    if child.type == "uuid" {
                        // Look for CMT1 in uuid children
                        if let cmt1 = child.child(ofType: "CMT1") {
                            return cmt1.data
                        }
                        // Also check nested structures
                        for grandchild in child.children {
                            if let cmt1 = grandchild.child(ofType: "CMT1") {
                                return cmt1.data
                            }
                        }
                    }
                }
            }
        }

        // Direct search at any level
        return findBoxRecursive(type: "CMT1", in: boxes)?.data
    }

    /// Recursively search for a box type
    private static func findBoxRecursive(type: String, in boxes: [ISOBMFFBox]) -> ISOBMFFBox? {
        for box in boxes {
            if box.type == type { return box }
            if let found = findBoxRecursive(type: type, in: box.children) {
                return found
            }
        }
        return nil
    }
}

// MARK: - Item Locations (iloc)

/// A parsed `iloc` box: where each item's bytes live.
struct ItemLocations {
    struct Extent {
        let offset: UInt64
        let length: UInt64
        /// Positions of the offset/length fields within the iloc box's `payloadData`, for in-place patching
        let offsetFieldPosition: Int
        let lengthFieldPosition: Int
    }

    struct Item {
        let itemID: UInt32
        /// 0 = file offsets, 1 = offsets into `idat`, 2 = item references
        let constructionMethod: UInt16
        let baseOffset: UInt64
        /// Position of the base_offset field within the iloc box's `payloadData` (meaningful when `baseOffsetSize` > 0)
        let baseOffsetFieldPosition: Int
        let extents: [Extent]

        /// The extent's byte range in the file, or nil if it doesn't fit within `fileSize`
        func fileRange(of extent: Extent, fileSize: Int) -> Range<Int>? {
            let (start, overflow) = baseOffset.addingReportingOverflow(extent.offset)
            guard !overflow, start <= UInt64(fileSize), extent.length <= UInt64(fileSize) - start else { return nil }
            return Int(start)..<Int(start + extent.length)
        }
    }

    /// Byte widths of the extent offset/length and base_offset fields (0, 4 or 8)
    let offsetSize: Int
    let lengthSize: Int
    let baseOffsetSize: Int
    let items: [Item]

    init(_ iloc: ISOBMFFBox) throws {
        let version = iloc.version ?? 0
        var reader = ByteReader(data: iloc.payloadData, byteOrder: .bigEndian)
        let sizes = try reader.readByte()
        let moreSizes = try reader.readByte()
        let offsetSize = Int(sizes >> 4)
        let lengthSize = Int(sizes & 0x0F)
        let baseOffsetSize = Int(moreSizes >> 4)
        let indexSize = version >= 1 ? Int(moreSizes & 0x0F) : 0 // reserved in version 0

        func read(_ size: Int) throws -> UInt64 {
            switch size {
            case 0: return 0
            case 4: return UInt64(try reader.readUInt32())
            case 8: return try UInt64(reader.readUInt32()) << 32 | UInt64(reader.readUInt32())
            default: throw EXIFError.invalidHEIF("Invalid iloc field size \(size)")
            }
        }

        let itemCount = try version < 2 ? Int(reader.readUInt16()) : Int(reader.readUInt32())
        var items: [Item] = []
        for _ in 0..<itemCount {
            let itemID = try version < 2 ? UInt32(reader.readUInt16()) : reader.readUInt32()
            let constructionMethod = try version >= 1 ? reader.readUInt16() & 0x0F : 0
            _ = try reader.readUInt16() // data_reference_index
            let baseOffsetPosition = reader.offset
            let baseOffset = try read(baseOffsetSize)
            let extentCount = Int(try reader.readUInt16())

            var extents: [Extent] = []
            for _ in 0..<extentCount {
                _ = try read(indexSize) // extent_index
                let offsetPosition = reader.offset
                let offset = try read(offsetSize)
                let lengthPosition = reader.offset
                let length = try read(lengthSize)
                extents.append(Extent(offset: offset, length: length,
                                      offsetFieldPosition: offsetPosition, lengthFieldPosition: lengthPosition))
            }
            items.append(Item(itemID: itemID, constructionMethod: constructionMethod,
                              baseOffset: baseOffset, baseOffsetFieldPosition: baseOffsetPosition, extents: extents))
        }

        self.offsetSize = offsetSize
        self.lengthSize = lengthSize
        self.baseOffsetSize = baseOffsetSize
        self.items = items
    }
}
