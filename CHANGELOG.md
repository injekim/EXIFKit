# Changelog

## Unreleased

### Breaking

- **`TIFFStructure.setGPSCoordinates(latitude:longitude:altitude:)` now `throws`.** It throws
  `EXIFError.writeFailed` for NaN or infinite values, a latitude outside -90...90, a longitude outside
  -180...180, or an altitude beyond ±4,294,967 m, and leaves the GPS data unchanged. Before, it wrote
  garbage or trapped. Existing calls need `try`:

  ```swift
  // Before
  metadata.setGPSCoordinates(latitude: 48.8566, longitude: 2.3522)
  // After
  try metadata.setGPSCoordinates(latitude: 48.8566, longitude: 2.3522)
  ```

  This is the only change to the public API's signatures (`swift package diagnose-api-breaking-changes`).

### Changed behaviour

These compile unchanged but act differently:

- **Strip on RAW and TIFF files** keeps the EXIF IFD and its MakerNote when there is a MakerNote,
  instead of removing them: RAW decoders read white balance and levels there, and removing them left
  NEF, ORF and PEF files undecodable. It removes GPS, owner, time and serial-number tags from every IFD.
  See the README's "Stripping EXIF" table.
- **Strip on JPEG and PNG** also removes XMP and IPTC, and keeps a non-default Orientation.
- **Reading** skips entries it can't read instead of throwing.
- **`EXIFKit.read(from: URL)`** detects the format from the file's contents first, then the extension.
- **`URational`/`SRational(_:precision:)`** clamp NaN, infinite and out-of-range values instead of trapping.
- **Writing a structure from another image, or a fresh one, into a TIFF, DNG or TIFF-based RAW** takes only
  its metadata: IFD0's descriptive tags (DocumentName, ImageDescription, Software, DateTime, Artist,
  HostComputer, Copyright, XMP, IPTC, Photoshop, Rating, RatingPercent, XP tags), Make/Model when the file
  is a plain TIFF with no MakerNote, and the EXIF and GPS IFDs. Descriptive tags the structure lacks are removed, as before,
  so the file's XMP and IPTC go when the source has none. The file keeps its image layout, Orientation,
  SubIFDs, DNG tags, IFD1, MakerNote, CFAPattern and Interop IFD, and in a RAW, DNG or TIFF with a
  MakerNote its Make/Model.
  Before, IFD0 and IFD1 were replaced wholesale, which left most RAWs undecodable. A structure read from
  the same image bytes, even before an earlier write to the file, is written as before.

### Fixed

- Rewrites of JPEG, PNG and HEIF EXIF blocks keep unchanged values at their offsets, so offset-based
  MakerNotes (Canon, Sony, Panasonic, Pentax) stay valid; replaced values are zeroed. Fujifilm's ~64 KB
  padded blocks are trimmed when an edit would overflow APP1
- Unchanged entries are copied as they were (type, count, padding), so a no-op write returns the same
  bytes, even for ASCII stored without its NUL (Leica); bytes another IFD still points at are never zeroed
- `ifd1` edits are written; removing a sub-IFD zeroes it
- Strip also removes the metadata of embedded preview JPEGs and MPF images (keeping MPF offsets valid),
  HEIF main-image XMP, CR3 XMP and QuickTime times; Sony SR2Private (0xC634) is kept
- GPS seconds no longer round up to 60
- Values over 10 MB are read; the bytes one IFD may read are capped at the file size
- ORF/RW2 parse their IFD1 thumbnail
- `dump` no longer traps on zero or tiny exposure times
- Writing a structure of the other byte order (e.g. read from a little-endian CR2) into a TIFF or RAW no
  longer destroys the file; it is written in the file's byte order, and IPTC stored as LONG keeps its bytes
- HEIF: an Exif item that grows is repointed through `base_offset` where the iloc has one, so exiv2 reads
  it (libheif's layout); `base_offset` with no extent offset field no longer throws
- HEIF with several images: the primary image's Exif item is read and written, not the first one listed
- Writing a changed GPS IFD, or none, into a TIFF-based RAW or DNG also removes the GPS from its embedded
  preview JPEGs and their thumbnails (Apple ProRAW keeps a copy there), in place; a preview EXIF block that
  can't be rewritten at its length is blanked. Other edits leave previews alone
- RAF strip zeroes the raw-data header's copies (record 0xC000) of the artist, copyright, capture time,
  time zone and body/lens serial numbers, which recent Fujifilm bodies write there
- RW2: the EXIF IFD (ISO, exposure, MakerNote), GPS IFD and descriptive IFD0 tags (Software, DateTime,
  Artist, Copyright) are read from the JpgFromRaw, where Panasonic stores them, and edits are written there
  instead of as tags only Panasonic's parser sees; the RW2's own EXIF IFD and ISO tag (0x0017) follow them
- TIFF, DNG, RAW (including RAF and CR3) and HEIF: a write or strip compares the image data (raw data, previews,
  thumbnails) and the entries that locate it before and after, and throws instead of returning a file that lost
  either. One flipped byte in a count, type, length or item ID was enough for a write to ruin a photo that still opened
- RAF: a raw data offset near 4 GB no longer traps when the preview grows
- TIFF-based files: `strip` zeroes the bytes of EXIF 3.0 UTF-8 values such as Photographer; only the entry was removed
- `latitude`/`longitude` return nil for out-of-range values such as Panasonic's 0xFFFFFFFF "no fix" placeholder,
  and `setGPSCoordinates` drops a "V" (measurement void) GPSStatus, which would mark the new position invalid

### Added

- `Tag.xmp`, `Tag.iptc`, `Tag.photoshop`
- Swift 6.0 toolchains (Xcode 16) build the package (was 6.3)
- Real-camera-file tests: `Scripts/fetch_fixtures.py` and `Scripts/verify_real_files.py`
