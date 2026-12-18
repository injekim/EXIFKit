# Real-world fixture set

Genuine camera and phone files, one or more per manufacturer and per container
format EXIFKit handles, plus ground truth from ExifTool and Exiv2. The images
are **not** committed (`Tests/Fixtures/real/` is git-ignored). Rebuild them with:

```sh
python3 Scripts/fetch_fixtures.py
```

Requirements: python3 (stdlib only for the downloads), `exiftool` (tested with
12.76), `exiv2` (0.27.6), and the Python packages Pillow, pillow_heif and
rawpy (LibRaw). About 330 MB is downloaded and the output directory comes to
about 360 MB.

The script is idempotent. Files already present with the pinned sha256 are
skipped. A file whose sha256 does not match stops the run, and you have to
delete it to fetch it again. Derived files are rebuilt on every run.

## What is in it

`manifest.json` lists every fixture with `id`, `manufacturer`, `model`,
`format` (EXIFKit's `ImageFormat` raw value), `file`, `url`, `sha256`,
`bytes`, `license`, `source_page` and `derived_from` (`null` for downloads).

- **RAW (downloaded):** Canon CR2 (EOS Rebel T3) and CR3 C-RAW (EOS R5 Mark II),
  Nikon NEF (Z 6, D700), Sony ARW (ILCE-7M4), Fujifilm RAF (X-H2S, X-E1),
  Olympus ORF (E-M5), OM Digital Solutions ORF (TG-7), Panasonic RW2
  (DMC-LX100), Pentax PEF (K-1 Mark II, whose Make is "RICOH IMAGING COMPANY,
  LTD.") and in-camera DNG (K-50), Samsung SRW (NX300), Leica DNG (M (Typ 240),
  M10), and an Apple ProRAW DNG (iPhone 12 Pro, iOS 14.3).
  - Samsung **SRW** has no `ImageFormat` case. It is a plain TIFF container, so
    the manifest lists it as `"tiff"`.
  - The Leica M (Typ 240) DNG carries a ~600 KB maker note with a preview
    image inside it. This is a useful edge case for parsers, but if you copy
    that maker note into a JPEG the EXIF goes past 64 KB, so the Leica JPEG is
    derived from the M10 instead.
- **HEIC (downloaded):** Samsung Galaxy A32 (SM-A326B), iPhone 12 Pro, iPad Air
  (5th gen). Two of them contain GPS coordinates.
- **Derived (built locally, `url: null`):**
  - `<raw id>_preview.jpg`, one for each camera RAW. This is the camera's own
    embedded JPEG, the largest-resolution one among JpgFromRaw / PreviewImage /
    OtherImage / ThumbnailImage. If it has no EXIF or no maker notes, the RAW's
    metadata is copied in with
    `exiftool -tagsfromfile RAW -all:all -makernotes -unsafe -icc_profile`.
    The script checks that the maker-note family survived and that the EXIF
    fits in a single APP1 segment. The Fujifilm and Panasonic previews already
    carry full camera EXIF, so they are used as extracted.
  - Two PNGs (Canon, Sony) with an `eXIf` chunk and one baseline TIFF (Nikon
    D700). Each was re-encoded by Pillow, downscaled to at most 1024 px, and
    then had EXIF copied in with `exiftool -tagsfromfile JPEG -exif:all`.

**Caveat:** the JPEG/PNG/TIFF fixtures are *derived* files. Each one is a real
camera preview image plus real camera metadata, but ExifTool put them together.
They are not straight-from-camera files, so their EXIF layout (IFD order,
offsets, padding, maker-note placement) is ExifTool's and not the camera
firmware's. In the PNG/TIFF files, EXIF dimensions such as
`ExifImageWidth`/`Height` describe the original preview, not the downscaled
pixels. The CR3 preview gets an `[minor] Adjusted MakerNotes base` warning
from ExifTool after the copy. That warning is expected.

## Ground truth (in `Tests/Fixtures/real/`)

- `<file>.exiftool.json`: `exiftool -j -a -G1 -s -n <file>`. Ignore the
  `System:*`, `File:*` and `ExifTool:*` groups when you compare, because they
  hold file dates and paths that change on every run.
- `<file>.exiv2.txt`: `exiv2 -pa <file>`. The exit code and stderr go into the
  summary instead of stopping the run.
- `summary.json`: one record per file with sha256, Make/Model, the maker-note
  groups ExifTool reports, ExifTool warnings, the exiv2 exit code and stderr,
  and whether rawpy (RAW), Pillow (JPEG/PNG/TIFF) or pillow_heif (HEIC)
  decodes the file.

## Sources and licences

- **raw.pixls.us**: every RAW file was chosen from the site's repository table
  (`https://raw.pixls.us/json/getrepository.php?set=all`). That table gives
  each file's licence and sha256, and only entries marked
  *Creative Commons 0 – Public Domain* were used. The site's upload terms say
  contributors "release it under the CC0 license into the public domain".
  Not every file on the site is CC0 (some older imports are CC BY-NC-SA), so
  check the licence column before you add files. The URLs are the site's
  `getfile.php/<id>/nice/...` links, which are the same files as under
  `/data/<Make>/<Model>/`.
- **heic.digital/samples**: the page says the samples are "available for
  download without restrictions" and "Free to use - No restrictions for
  testing, development, or educational purposes". It names no formal licence.
  Its Terms of Service (§3.1) forbid "automated systems (bots, scrapers)
  without permission", so the script does not download them: entries marked
  `manual_download` are fetched by hand from their `source_page` into
  `Tests/Fixtures/real/` under the manifest file names. The script then
  verifies their sha256; without them, the HEIF cases are just skipped.
