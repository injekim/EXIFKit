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

### Added

- `Tag.xmp`, `Tag.iptc`, `Tag.photoshop`
- Swift 6.0 toolchains (Xcode 16) build the package (was 6.3)
- Real-camera-file tests: `Scripts/fetch_fixtures.py` and `Scripts/verify_real_files.py`
