#!/usr/bin/env python3
"""Fetch and build EXIFKit's real-world fixture set.

Reads Scripts/fixtures/manifest.json and, into Tests/Fixtures/real/:
  1. downloads every entry with a `url` (skips files already present with the
     pinned sha256, fails loudly on a mismatch),
  2. builds the derived JPEG/PNG/TIFF entries (`derived_from` set) with
     exiftool + Pillow,
  3. writes ground truth per fixture: <file>.exiftool.json, <file>.exiv2.txt,
     plus summary.json (decoder result, maker-note groups, exiv2/exiftool issues).

Needs: python3 (stdlib), exiftool, exiv2, Pillow, pillow_heif, rawpy.
Usage: python3 Scripts/fetch_fixtures.py
"""
import hashlib
import io
import json
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST = ROOT / "Scripts" / "fixtures" / "manifest.json"
OUT = ROOT / "Tests" / "Fixtures" / "real"
USER_AGENT = "EXIFKit-fixture-fetcher/1.0 (downloads a few sample images for library tests)"
RAW_FORMATS = {"dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef"}
PREVIEW_TAGS = ["JpgFromRaw", "PreviewImage", "OtherImage", "ThumbnailImage"]
# Family-1 groups ExifTool uses for non-maker-note data; anything else under -MakerNotes:all is a maker family.
NON_MAKER_GROUPS = {"ExifTool", "System", "File", "SourceFile"}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def run(cmd, check=True):
    p = subprocess.run(cmd, capture_output=True, cwd=OUT)
    if check and p.returncode != 0:
        sys.exit(f"FAILED: {' '.join(map(str, cmd))}\n{p.stderr.decode(errors='replace')}")
    return p


def download(entry):
    dest = OUT / entry["file"]
    if dest.exists():
        got = sha256(dest)
        if got != entry["sha256"]:
            sys.exit(f"SHA256 MISMATCH for existing {dest.name}: {got} != {entry['sha256']} (delete it to re-fetch)")
        print(f"  ok      {dest.name}")
        return
    if entry.get("manual_download"):
        # The source's terms forbid automated download: the file has to be fetched by hand
        print(f"  MISSING {dest.name}: download {entry['source_page']} by hand (see Scripts/fixtures/README.md)")
        return
    part = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(entry["url"], headers={"User-Agent": USER_AGENT})
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=120) as r, open(part, "wb") as f:
                shutil.copyfileobj(r, f, 1 << 20)
            break
        except OSError as e:
            if attempt == 4:
                sys.exit(f"DOWNLOAD FAILED {entry['url']}: {e}")
            wait = 5 * 2 ** attempt
            print(f"  retry   {dest.name} in {wait}s ({e})")
            time.sleep(wait)
    got = sha256(part)
    if got != entry["sha256"]:
        part.unlink()
        sys.exit(f"SHA256 MISMATCH downloading {entry['url']}: {got} != {entry['sha256']}")
    part.rename(dest)
    print(f"  fetched {dest.name} ({dest.stat().st_size / 1e6:.1f} MB)")
    time.sleep(1)  # be polite between requests


def maker_groups(name):
    data = json.loads(run(["exiftool", "-j", "-G1", "-MakerNotes:all", name]).stdout)[0]
    return sorted({k.split(":", 1)[0] for k in data if ":" in k} - NON_MAKER_GROUPS)


def build_preview(entry, src):
    """Extract the camera's own embedded JPEG; copy the RAW's metadata in if the JPEG has none."""
    out = entry["file"]
    # A tag can occur in several IFDs (e.g. a 15 KB JpgFromRaw next to a 2.5 MB PreviewImage in
    # Leica DNGs, or a 40 KB maker-note preview shadowing the full one in Pentax DNGs), so list
    # every instance and keep the one with the most pixels (bytes mislead: Nikon Z 6 has a
    # 1620x1080 OtherImage that is bigger on disk than its 3024x2016 JpgFromRaw).
    from PIL import Image

    listing = json.loads(run(["exiftool", "-j", "-a", "-G1"] + [f"-{t}" for t in PREVIEW_TAGS] + [src["file"]]).stdout)[0]
    best, best_rank = b"", (0, 0)
    for key in listing:
        if key.split(":")[-1] in PREVIEW_TAGS:
            blob = run(["exiftool", "-b", f"-{key}", src["file"]], check=False).stdout
            if blob[:2] != b"\xff\xd8":
                continue
            with Image.open(io.BytesIO(blob)) as im:
                rank = (im.width * im.height, len(blob))
            if rank > best_rank:
                best, best_rank, source_tag = blob, rank, key
    if not best:
        sys.exit(f"no embedded JPEG found in {src['file']}")
    (OUT / out).write_bytes(best)
    has_make = json.loads(run(["exiftool", "-j", "-EXIF:Make", out]).stdout)[0].get("Make")
    copied = False
    if not has_make or not maker_groups(out):
        p = run(["exiftool", "-overwrite_original", "-tagsfromfile", src["file"],
                 "-all:all", "-makernotes", "-unsafe", "-icc_profile", out])
        msg = (p.stdout + p.stderr).decode(errors="replace").strip()
        if "1 image files updated" not in msg:
            sys.exit(f"exiftool copy into {out} did not update the file: {msg}")
        copied = True
    # >64 KB EXIF gets split over several APP1 segments, which no reader is required to support
    if b"multi-segment EXIF" in run(["exiftool", "-a", "-validate", "-warning", out], check=False).stdout:
        sys.exit(f"{out} ended up with multi-segment EXIF (maker notes too large for one APP1)")
    want, got = maker_groups(src["file"]), maker_groups(out)
    if not got or not set(got) & set(want):
        sys.exit(f"maker notes did not survive in {out}: raw has {want}, jpeg has {got}")
    return {"preview_tag": source_tag, "metadata_copied_from_raw": copied}


def build_png_or_tiff(entry, src):
    """Downscaled Pillow re-encode of a preview JPEG, EXIF copied back in by exiftool."""
    from PIL import Image

    out = entry["file"]
    with Image.open(OUT / src["file"]) as im:
        im = im.convert("RGB")
        im.thumbnail((1024, 1024))
        im.save(OUT / out, format="PNG" if entry["format"] == "png" else "TIFF")
    run(["exiftool", "-overwrite_original", "-tagsfromfile", src["file"], "-exif:all", out])
    if entry["format"] == "png":
        if b"eXIf" not in run(["exiftool", "-v3", out]).stdout:
            sys.exit(f"exiftool did not write an eXIf chunk to {out}")
    if not json.loads(run(["exiftool", "-j", "-EXIF:Make", out]).stdout)[0].get("Make"):
        sys.exit(f"EXIF Make missing from {out} after copy")
    return {"downscaled_to_max": 1024}


def decode(entry):
    path = OUT / entry["file"]
    try:
        if entry["format"] in RAW_FORMATS or entry["file"].lower().endswith(".srw"):
            import rawpy
            with rawpy.imread(str(path)) as r:
                return "rawpy", True, f"raw_image {r.raw_image.shape}"
        if entry["format"] == "heif":
            import pillow_heif
            h = pillow_heif.open_heif(str(path))
            h[0].load()
            return "pillow_heif", True, f"{h.size} {h.mode}"
        from PIL import Image
        with Image.open(path) as im:
            im.load()
            return "Pillow", True, f"{im.size} {im.mode}"
    except Exception as e:  # report, do not abort: a decoder gap is data, not a script failure
        return "rawpy/pillow", False, f"{type(e).__name__}: {e}"


def ground_truth(entry):
    name = entry["file"]
    p = run(["exiftool", "-j", "-a", "-G1", "-s", "-n", name])
    (OUT / f"{name}.exiftool.json").write_bytes(p.stdout)
    tags = json.loads(p.stdout)[0]
    warnings = [v for k, v in tags.items() if k.endswith(":Warning")]
    x = run(["exiv2", "-pa", name], check=False)
    (OUT / f"{name}.exiv2.txt").write_bytes(x.stdout)
    decoder, ok, detail = decode(entry)
    return {
        "id": entry["id"], "file": name, "format": entry["format"],
        "bytes": (OUT / name).stat().st_size, "sha256": sha256(OUT / name),
        "make": tags.get("IFD0:Make") or tags.get("QuickTime:Make") or tags.get("ExifIFD:Make"),
        "model": tags.get("IFD0:Model") or tags.get("QuickTime:Model"),
        "maker_note_groups": maker_groups(name),
        "exiftool_warnings": warnings,
        "exiv2_exit": x.returncode,
        "exiv2_stderr": x.stderr.decode(errors="replace").strip(),
        "exiv2_lines": x.stdout.count(b"\n"),
        "decoder": decoder, "decodes": ok, "decode_detail": detail,
    }


def main():
    for tool in ("exiftool", "exiv2"):
        if not shutil.which(tool):
            sys.exit(f"{tool} not found on PATH")
    manifest = json.loads(MANIFEST.read_text())
    by_id = {e["id"]: e for e in manifest}
    OUT.mkdir(parents=True, exist_ok=True)

    print("Downloading")
    for e in manifest:
        if e["url"]:
            download(e)

    print("Building derived files")
    build_info = {}
    # manifest order puts each derived entry after its source, so one pass suffices
    for e in manifest:
        if not e["derived_from"]:
            continue
        src = by_id[e["derived_from"]]
        build_info[e["id"]] = (build_preview if e["format"] == "jpeg" else build_png_or_tiff)(e, src)
        if e["sha256"] and sha256(OUT / e["file"]) != e["sha256"]:
            # derived bytes depend on exiftool/Pillow versions, so this is a warning, not an error
            print(f"  WARNING {e['file']} differs from the manifest sha256 (tool versions?)")
        print(f"  built   {e['file']} {build_info[e['id']]}")

    print("Writing ground truth")
    summary = []
    for e in manifest:
        s = ground_truth(e)
        s.update(build_info.get(e["id"], {}))
        summary.append(s)
    (OUT / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")

    print(f"\n{'file':52} {'MB':>6} {'decodes':8} {'exiv2':5} maker-note groups")
    for s in summary:
        print(f"{s['file']:52} {s['bytes'] / 1e6:6.1f} {str(s['decodes']):8} {s['exiv2_exit']:<5} "
              f"{','.join(s['maker_note_groups']) or '-'}")
    if not all(s["decodes"] for s in summary):
        print("\nNOTE: some files did not decode; see summary.json decode_detail")


if __name__ == "__main__":
    main()
