# EXIFKit

A pure Swift library for reading, writing, and stripping EXIF metadata from images. Zero external dependencies — Foundation only.

## Features

- **Read** EXIF metadata from 13 image formats
- **Write** modified metadata back (GPS geotagging, camera info, timestamps, etc.)
- **Strip** identifying metadata for privacy: GPS, owner, time and serial-number tags, XMP and IPTC, including those of embedded preview images (removed bytes are zeroed, not just unlinked); RAW files stay decodable
- **Auto-detect** image format from file contents or extension
- All 12 EXIF data types fully supported
- MakerNote blobs preserved as raw bytes (pass-through, no decoding)
- Swift 6 strict concurrency compliant

## Supported Formats

| Format | Type | Read | Write | Strip |
|--------|------|------|-------|-------|
| JPEG | Standard | Yes | Yes | Yes |
| PNG | Standard | Yes | Yes | Yes |
| TIFF | Standard | Yes | Yes | Yes |
| DNG | Standard | Yes | Yes | Yes |
| CR2 (Canon) | TIFF-based | Yes | Yes | Yes |
| CR3 (Canon) | ISOBMFF | Yes | Yes | Yes |
| NEF (Nikon) | TIFF-based | Yes | Yes | Yes |
| ARW (Sony) | TIFF-based | Yes | Yes | Yes |
| RAF (Fujifilm) | Custom | Yes | Yes | Yes |
| ORF (Olympus/OM) | TIFF variant | Yes | Yes | Yes |
| RW2 (Panasonic) | TIFF variant | Yes | Yes | Yes |
| PEF (Pentax) | TIFF-based | Yes | Yes | Yes |
| HEIF/HEIC/AVIF | ISOBMFF | Yes | Yes | Yes |

## Requirements

- Swift 6.0+ (Xcode 16+)
- iOS 15+ / macOS 12+ (Linux works too)

## Installation

### Swift Package Manager

Add to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/injekim/EXIFKit.git", from: "0.1.0")
]
```

Or in Xcode: File > Add Package Dependencies, then paste the repository URL.

## Usage

### Reading EXIF

```swift
import EXIFKit

// Auto-detect format from data
let metadata = try EXIFKit.read(from: imageData)

// Or from a file URL (uses extension for format hint)
let metadata = try EXIFKit.read(from: url)

// Or with explicit format
let metadata = try EXIFKit.read(from: data, format: .cr3)

// Access common fields
print(metadata.make)              // "NIKON CORPORATION"
print(metadata.model)             // "NIKON Z 8"
print(metadata.dateTimeOriginal)  // "2024:01:15 14:30:00"
print(metadata.iso)               // 100
print(metadata.fNumber)           // 2.8
print(metadata.focalLength)       // 50.0
print(metadata.lensModel)         // "NIKKOR Z 50mm f/1.8 S"
print(metadata.latitude)          // 51.5074
print(metadata.longitude)         // -0.1278
```

### Writing EXIF

```swift
var metadata = try EXIFKit.read(from: imageData)

// Modify any tag
metadata.ifd0.set(tagID: Tag.software, value: .ascii("MyApp"))
metadata.ifd0.set(tagID: Tag.artist, value: .ascii("Photographer"))

// Write back
let newData = try EXIFKit.write(metadata, to: imageData)
```

### GPS Geotagging

```swift
var metadata = try EXIFKit.read(from: imageData)
try metadata.setGPSCoordinates(
    latitude: 48.8566,    // positive = North
    longitude: 2.3522,    // positive = East
    altitude: 35.0        // optional, meters
)                         // throws on NaN/infinite or out-of-range values
let geotagged = try EXIFKit.write(metadata, to: imageData)
```

This works even on files with no existing GPS data — the GPS sub-IFD and IFD0 pointer are created automatically.

### Stripping EXIF

```swift
let cleanData = try EXIFKit.strip(from: imageData)
```

What strip removes, per format. "Identifying tags" are GPS, Artist, Photographer, ImageEditor, Copyright, ImageDescription, UserComment, the Windows XP title/comment/author/keywords/subject, DateTime/DateTimeOriginal/DateTimeDigitized and their offsets and sub-seconds, HostComputer, CameraOwnerName, Body/Lens serial numbers, ImageUniqueID, DNG CameraSerialNumber, DNGPrivateData (DNG only: Sony ARWs use that tag number for SR2Private, which holds older bodies' white balance, and keep it), RawDataUniqueID, OriginalRawFileName and OriginalRawFileData, XMP, IPTC and Photoshop. In TIFF-based files they're removed from every IFD: IFD0, the IFD chain (pages, previews), SubIFDs and the EXIF/GPS IFDs any of them point to.

| Format | Removed | Kept |
|--------|---------|------|
| JPEG | EXIF APP1, XMP APP1 (incl. extended XMP), APP13 (Photoshop/IPTC); the metadata of MPF images after the primary one (zeroed in place, as are segments after the MPF index, so its offsets stay valid) | ICC and other segments; a non-default Orientation, in a minimal EXIF block |
| PNG | `eXIf`, XMP `iTXt`, `Raw profile type …` text chunks | other chunks byte for byte; a non-default Orientation |
| TIFF/DNG/CR2/NEF/ARW/PEF/ORF/RW2/SRW | GPS IFDs, identifying tags; EXIF, XMP and IPTC of embedded preview JPEGs; the EXIF IFD too when it has no MakerNote | image tags; an EXIF IFD that holds a MakerNote, with the MakerNote (decoders read white balance and levels from it) |
| CR3 | GPS (CMT4), identifying tags of CMT1/CMT2, the XMP packet, QuickTime creation/modification times, preview JPEG metadata | Make/Model, capture settings, the MakerNote (CMT3): LibRaw takes its colour data from them |
| RAF | GPS, identifying tags, XMP/IPTC of the embedded JPEG; metadata of its MPF images; the raw-data header's copies of the artist, copyright, capture time, time zone and serial numbers (zeroed in place; a 2-3 character artist or copyright there is kept, as it can't be told from a setting) | the embedded JPEG's EXIF IFD and MakerNote (LibRaw reads Fujifilm's colour data there) |
| HEIF | Exif items (zeroed in place); XMP items of the main image (blanked to an empty packet) | everything else, including XMP of auxiliary images such as HDR gain maps (rendering data); orientation lives in `irot`/`imir` |

Checked on 18 real RAW files (Apple, Canon, Fujifilm, Leica, Nikon, OM/Olympus, Panasonic, Pentax, Samsung, Sony), with the format auto-detected and given explicitly: LibRaw decodes each stripped file to the same raw data, white balance, levels and colour matrix as the original.

**What strip does not remove from RAW files:** serial numbers, owner names and capture times inside MakerNotes (decoders need the MakerNote, which is opaque to EXIFKit; e.g. Fujifilm's InternalSerialNumber); other text in a RAF's raw-data header outside its record 0xC000; and CR3's CTMD timed-metadata track (capture time, exposure). A plain TIFF whose EXIF IFD holds a MakerNote keeps it too. Convert to JPEG/PNG first if those matter.

### Reading Any Tag

```swift
let m = try EXIFKit.read(from: data)
m.ifd0.value(for: Tag.imageDescription)?.stringValue
m.exifIFD?.value(for: Tag.exposureProgram)?.uint32Value
m.gpsIFD?.value(for: Tag.gpsTimeStamp)
m.exifIFD?.value(for: 0xA434) // raw tag ID
```

### Debug Dump

```swift
print(EXIFKit.dump(metadata))
```

## Convenience Accessors

`TIFFStructure` provides typed accessors for common fields:

| Category | Properties |
|----------|-----------|
| Camera | `make`, `model`, `software`, `artist`, `copyright`, `imageDescription` |
| Exposure | `iso`, `fNumber`, `exposureTime`, `exposureBias`, `flashFired` |
| Lens | `focalLength`, `focalLength35mm`, `lensModel`, `lensMake` |
| Image | `orientation`, `colorSpace`, `pixelWidth`, `pixelHeight` |
| Date/Time | `dateTimeOriginal`, `dateTimeDigitized`, `offsetTimeOriginal` |
| GPS | `latitude`, `longitude`, `altitude` (signed decimal degrees) |
| Thumbnail | `thumbnailData` (extracts JPEG thumbnail from IFD1) |

## Architecture

```
EXIFKit.swift          <- Public API: read/write/strip/dump + ImageFormat enum
  +-- JPEG.swift        <- APP1 marker segment container
  +-- PNG.swift         <- eXIf chunk container (with CRC32)
  +-- TIFFFile.swift    <- Standalone TIFF/DNG container with IFD0 rebuild
  +-- RAWFormats.swift  <- CR2, NEF, ARW, ORF, RW2, PEF (TIFF-based RAWs)
  +-- CR3.swift         <- Canon CR3 with full ISOBMFF box tree rebuild
  +-- HEIF.swift        <- HEIF/HEIC with iloc patching
  +-- RAF.swift         <- Fujifilm: modifies embedded JPEG, recalculates offsets
  +-- ISOBMFF.swift     <- ISO Base Media File Format parser (CR3 + HEIF)
  +-- TIFF.swift        <- TIFFStructure + TIFFParser + TIFFSerializer
  +-- IFD.swift         <- IFD read/write engine (12-byte entries, all data types)
  +-- ByteReader.swift  <- Endian-aware cursor-based binary I/O
  +-- Types.swift       <- TagValue (22 cases), EXIFError, URational, SRational
  +-- Tags.swift        <- Standard EXIF/TIFF/GPS tag dictionary
```

The library is layered: container parsers find TIFF data within each format, the TIFF parser reads IFD chains, and the IFD engine reads individual tag entries. Everything flows through `ByteReader`/`ByteWriter` for endianness handling. All formats produce the same `TIFFStructure` output.

## Write Strategies

| Format | Strategy |
|--------|----------|
| JPEG / PNG / HEIF | The existing EXIF block is rewritten in place, as for TIFF files below, so the MakerNote keeps its offset (Canon, Sony, Panasonic and others store offsets inside it relative to the TIFF header). A block from elsewhere, or a new one, is serialized from scratch. |
| PNG | eXIf chunk replace or insert before IDAT; other chunks copied byte for byte |
| TIFF/DNG/RAW | Unchanged values keep their bytes; IFD tables are rewritten in their original slot when they fit, else appended with pointers patched. Bytes no longer referenced are zeroed. Image data offsets never touched. Always written in the file's own byte order. A structure from another image, or built fresh, brings only its metadata: IFD0's descriptive tags (DocumentName, ImageDescription, Software, DateTime, Artist, HostComputer, Copyright, XMP, IPTC, Photoshop, Rating, XP tags; any it lacks are removed, the file's XMP and IPTC included), Make/Model only into a plain TIFF with no MakerNote, and its EXIF and GPS IFDs, which replace the file's. The file keeps the rest of IFD0 (image layout, Orientation, SubIFDs, DNG tags; Make/Model in a RAW, DNG or TIFF with a MakerNote, as decoders pick their decoder and MakerNote parser from them), IFD1, and its MakerNote, CFAPattern and Interop IFD. A structure counts as from the same image when it was read from these image bytes, even before an earlier write. |
| CR3 | Full ISOBMFF box tree rebuild with recalculated sizes |
| HEIF/HEIC | In-place replacement when data fits; append + iloc offset update otherwise |
| RAF | Modify embedded JPEG preview, recalculate header offsets if size changes |
| RW2 | The camera's EXIF IFD (with the MakerNote), GPS IFD and descriptive IFD0 tags (Software, DateTime, Artist, Copyright) live in the JpgFromRaw (IFD0 0x002E): they're read from there, and edits to them are written there in place, at the block's length, so nothing in the file moves; a block that no longer fits (e.g. repacked by exiftool) moves the JpgFromRaw to the end of the file. The RW2's own small EXIF IFD and its ISO tag follow the edits; other IFD0/IFD1 edits go into the RW2's IFDs as for other RAWs |

TIFF-based files, RAF, CR3 and HEIF are checked after every write and strip. If the image data the file records (raw data, previews, thumbnails), or the entries that locate it, would be lost because the file's metadata is damaged, the call throws `EXIFError.writeFailed` and returns nothing. Other edits to a damaged file still work. Limits:

- The check is cautious: a damaged entry that describes only a thumbnail also blocks edits, as rewriting the IFD would drop it. So can a TIFF whose strip byte counts are too high, if metadata and images are interleaved within the excess.
- Not covered: image data recorded past the end of a truncated file; a damaged value over an image's last 64 KB that runs on past its end (it looks like metadata stored after the image); a damaged TIFF header that points into other metadata (such a file no longer opens anyway); and metadata decoders use, such as the MakerNote's white balance.

## Bug Fix History

All issues discovered during development and initial audit have been resolved:

1. **Double endianness** (IFD.swift) — Was splitting UInt64 into two endian-aware UInt32 reads. Fixed to read raw 8 bytes with single UInt64 endian conversion.

2. **iloc version parsing** (HEIF.swift, ISOBMFF.swift) — Was reading `iloc.payloadData[0]` as version, but `payloadData` already strips the 4-byte version+flags prefix. Fixed to read `iloc.version ?? 0` and adjust reader offsets.

3. **CR3 buildBox append** (CR3.swift) — Was using wrong `Data.append(_:count:)` overload. Fixed with `append(contentsOf:)`.

4. **JPEG segment overflow** (JPEG.swift) — Was using `UInt16(segment.data.count + 2)` which traps on >64KB segments. Writes now throw when the EXIF block exceeds the 65533-byte APP1 limit.

5. **TIFFFile pointer addition** (TIFFFile.swift) — Was throwing `tagNotFound` when adding GPS to a file with no existing GPS pointer in IFD0. Fixed with full IFD0 rebuild strategy.

6. **Swift 6 Sendable conformance** (ByteReader.swift) — `ByteOrder` enum lacked `Sendable` conformance required by Swift 6 strict concurrency. Fixed by adding `: Sendable`.

7. **Set union type error** (TIFFFile.swift) — Array literal `[UInt16]` has no `.union()` method. Fixed by wrapping in `Set(...)`.

8. **Guard fallthrough** (ISOBMFF.swift) — `guard` body assigned a variable instead of returning/throwing, causing a compiler error. Fixed by converting to `if` statement.

9. **Unused variables** (HEIF.swift, RAF.swift, TIFF.swift) — Removed unused `entryStartOffset`, `baseOffsetPos`, `newJPEGOffset` variables; changed `var` to `let` for `exifIFD`/`gpsIFD` in serializer.

10. **TIFF strip left pointers intact** (TIFFFile.swift) — `needsIFD0Rebuild` only detected when pointer tags needed to be *added*, not *removed*. Stripping EXIF from TIFF-based formats (TIFF/DNG/CR2/NEF/ARW/PEF/ORF/RW2) returned unchanged data. Fixed by changing `(needsExifPointer && !hadExifPointer)` to `(needsExifPointer != hadExifPointer)`.

11. **ORF/RW2 write rejected by TIFFParser** (RAWFormats.swift, TIFFFile.swift) — `RAWContainer.writeEXIF` delegated to `TIFFFileContainer.writeEXIF`, which re-parsed the original with `TIFFParser.parse()`. TIFFParser rejects non-standard magic numbers (ORF: 0x4F52, RW2: 0x0055). Fixed by adding an internal `writeEXIFInternal` method that accepts a pre-parsed structure, allowing RAWContainer to use its own ORF/RW2 readers.

12. **ISOBMFF uuid box children not parsed** (ISOBMFF.swift) — The parser treated `uuid` boxes as containers but parsed children from byte 0 of the payload, misinterpreting the 16-byte UUID identifier as box headers. CR3 files couldn't find CMT metadata boxes. Fixed by skipping 16 bytes before parsing uuid children.

13. **ISOBMFF iinf children not parsed** (ISOBMFF.swift) — `iinf` was not listed as a container type, so its `infe` children were never parsed. HEIF write/strip couldn't locate the Exif item ID. Fixed by adding `iinf` to container types with a 6-byte skip (version/flags + entry_count).

Later fixes, and the source-breaking change to `setGPSCoordinates` (it now `throws`), are in [CHANGELOG.md](CHANGELOG.md).

## Known Limitations

- **No XMP or IPTC** — Only TIFF/IFD-based EXIF is parsed
- **No ICC profile parsing** — Preserved as opaque data
- **MakerNote is opaque** — Preserved as raw bytes, not decoded
- **HEIF multi-image** — Only the primary image's EXIF is read and written; an Exif item stored in several extents isn't read
- **Adding EXIF where there was none** — HEIF needs an existing Exif item and CR3 existing CMT boxes; neither is created
- **MakerNotes copied between files** — Writing a structure read from another file into a JPEG, PNG or HEIF serializes a fresh block, so an offset-based MakerNote from that file won't stay valid. TIFF, DNG and TIFF-based RAW targets keep their own MakerNote instead (see [Write Strategies](#write-strategies)); RAF and CR3 targets take the whole structure, so a foreign one replaces a RAF's Make/Model and MakerNote, which decoders need
- **Byte-order-dependent blobs** — Writing a structure into a TIFF or RAW of the other byte order converts typed values and IPTC, but not UNDEFINED values that hold multi-byte data (a UNICODE UserComment, OECF, DeviceSettingDescription)
- **JPEG MPF secondary images** — Images after the primary one (MPF) aren't read or written; strip zeroes their metadata
- **RAW strip keeps MakerNotes** — see [Stripping EXIF](#stripping-exif)
- **Edits to preview JPEGs** — In TIFF-based RAW/DNG files (e.g. Apple ProRAW), writing a changed GPS IFD, or none, removes (rather than updates) the GPS IFD in embedded preview JPEGs, as a preview has no room to grow; a preview EXIF block that can't be rewritten at its length is blanked. GPS in a preview's XMP stays, and other edits reach the main EXIF only, as do all edits to JPEG MPF secondaries and CR3 previews. `strip` clears previews

## License

MIT
