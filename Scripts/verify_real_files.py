#!/usr/bin/env python3
"""Run EXIFKit's RealFileTests on the real camera fixtures, then check every output file
independently with exiftool, exiv2, rawpy / Pillow / pillow_heif and byte searches.

    python3 Scripts/verify_real_files.py [--package DIR] [--label NAME] [--outdir DIR] [--skip-swift]

--package is the Swift package to test (default: this repo; point it at a checkout of another
commit, with Tests/EXIFKitTests/RealFileTests.swift copied in, for a baseline). Fixtures and the
manifest always come from this repo. Writes <outdir>/results.json, report.md, report.html.
"""
import argparse
import base64
import collections
import datetime
import hashlib
import html
import io
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
OPS = ["noop", "edit", "removeGPS", "strip"]
CHECKS = ["swift", "exiftool-parse", "warnings", "tag-diff", "makernote", "exiv2",
          "pixels", "decoder-meta", "privacy", "gps-bytes", "size"]
IGNORED_GROUPS = {"System", "File", "ExifTool", "Composite"}
# Values exiftool derives from where a block sits in the file, not from its content: a HEIF write
# that grows the Exif item appends a new mdat by design (image data is checked by the pixels check)
DERIVED_TAGS = {"MediaData", "MediaDataOffset", "MediaDataSize"}
# Where an embedded image sits: may move when an IFD is rewritten; its bytes are compared instead (embedded_hashes).
# Kept when inside a maker note, which is not rewritten, so its absolute offsets must stay valid.
LAYOUT_TAGS = {"ThumbnailOffset", "PreviewImageStart", "JpgFromRawStart", "OtherImageStart"}
MAKERNOTE_GROUP = re.compile(r"^(Canon|Nikon|Sony|FujiFilm|Fujifilm|Olympus|Panasonic|Pentax|Samsung|Leica|"
                             r"Apple|Casio|Ricoh|Minolta|Sigma|Kodak|MakerNotes|MakerUnknown)")
EXIV2_STANDARD = re.compile(r"^(Image\d*|SubImage\d+|SubThumb\d+|Thumbnail|Photo|Iop|GPSInfo|MpfInfo|PanasonicRaw)$")
PRIVATE_TAGS = {"SerialNumber", "InternalSerialNumber", "LensSerialNumber", "OwnerName",
                "CameraOwnerName", "Artist", "Copyright"}
# name -> (tag id, value); RW2's PanasonicRaw IFD0 table shows 0x0131/0x010e only as PanasonicRaw_0x0131 etc. (-u)
EDITED = {"Software": ("0x0131", "EXIFKit test"), "Artist": ("0x013b", "Tester"), "ImageDescription": ("0x010e", "x" * 200)}
EMBEDDED_IMAGES = {"PreviewImage", "JpgFromRaw", "OtherImage", "ThumbnailImage"}
EDITED_GPS = {"GPS:GPSLatitude": 48.8584, "GPS:GPSLongitude": 2.2945, "GPS:GPSAltitude": 35}

PASS, FAIL, FINDING, UNSUPPORTED, NA = "pass", "fail", "finding", "unsupported", "n.a."


def check(state, evidence=""):
    return {"state": state, "evidence": evidence}


# ---------------------------------------------------------------- tool wrappers

def exiftool_json(paths):
    """{path: {key: value}} from `exiftool -j -a -u -G3:1 -n` (-G3 keeps embedded documents apart,
    -u shows tags exiftool has no name for, e.g. Software in an RW2's IFD0)."""
    result = {}
    for i in range(0, len(paths), 40):
        chunk = [str(p) for p in paths[i:i + 40]]
        out = subprocess.run(["exiftool", "-j", "-a", "-u", "-G3:1", "-n", *chunk],
                             capture_output=True, text=True, errors="replace").stdout
        for d in json.loads(out or "[]"):
            result[d["SourceFile"]] = d
    return result


def split_key(key):
    parts = key.split(":")
    doc = parts.pop(0) if len(parts) > 2 and re.fullmatch(r"Doc\d+(-\d+)*", parts[0]) else ""
    return doc, (parts[0] if len(parts) > 1 else ""), parts[-1]


def comparable(tags, mn_groups=()):
    out = {}
    for k, v in tags.items():
        _, group, tag = split_key(k)
        maker = MAKERNOTE_GROUP.match(group) or group in mn_groups
        if group and group not in IGNORED_GROUPS and tag not in DERIVED_TAGS and (maker or tag not in LAYOUT_TAGS):
            out[k] = v
    return out


def embedded_hashes(paths):
    """{path: {key: sha256 prefix}} of the embedded thumbnail/preview images."""
    result = {}
    for i in range(0, len(paths), 8):
        chunk = [str(p) for p in paths[i:i + 8]]
        out = subprocess.run(["exiftool", "-j", "-b", "-a", "-G3:1", *[f"-{t}" for t in sorted(EMBEDDED_IMAGES)], *chunk],
                             capture_output=True, text=True, errors="replace").stdout
        for d in json.loads(out or "[]"):
            result[d["SourceFile"]] = {k: hashlib.sha256(str(v).encode()).hexdigest()[:16]
                                       for k, v in d.items() if split_key(k)[1] not in IGNORED_GROUPS | {""}}
    return result


def exiftool_warnings(paths):
    """{path: set of normalised warnings}. Not from the JSON output, which keeps only the first Warning.
    No -u: with it exiftool also warns "[minor] Unknown APP1 segment" for any APP1 it has no name for,
    e.g. the zero-filled ones strip leaves in RAW previews, which every JPEG reader skips."""
    result = {}
    for i in range(0, len(paths), 40):
        chunk = [str(p) for p in paths[i:i + 40]]
        out = subprocess.run(["exiftool", "-a", "-G3:1", "-s", "-Warning", *chunk],
                             capture_output=True, text=True, errors="replace").stdout
        current = chunk[0] if len(chunk) == 1 else None
        for line in out.splitlines():
            if line.startswith("======== "):
                current = line[9:]
                result.setdefault(current, set())
            elif current and (m := re.match(r"^(\[[^\]]*\])\s+Warning\s*:\s?(.*)$", line)):
                result.setdefault(current, set()).add(m.group(1) + " " + re.sub(r"\d+", "#", m.group(2)))
    return result


def exiv2(path):
    p = subprocess.run(["exiv2", "-pa", str(path)], capture_output=True, text=True, errors="replace")
    keys = set()
    for line in p.stdout.splitlines():
        key = line.split(" ", 1)[0]
        if key.startswith("Exif.") and not EXIV2_STANDARD.match(key.split(".")[1]):
            keys.add(key)
    return {"exit": p.returncode, "makernote_keys": keys, "stderr": p.stderr.strip()[:300]}


def decode(path, decoder):
    """Hash of decoded image data plus (RAW) the metadata the decoder needs."""
    try:
        if decoder == "rawpy":
            import rawpy
            with rawpy.imread(str(path)) as r:
                img = r.raw_image_visible
                meta = {
                    "camera_whitebalance": [float(x) for x in r.camera_whitebalance],
                    "color_matrix": r.color_matrix.round(6).tolist(),
                    "rgb_xyz_matrix": r.rgb_xyz_matrix.round(6).tolist(),
                    "black_level_per_channel": list(map(int, r.black_level_per_channel)),
                    "white_level": int(r.white_level),
                    "raw_pattern": r.raw_pattern.tolist() if r.raw_pattern is not None else None,
                }
                return {"hash": hashlib.sha256(img.tobytes()).hexdigest()[:16], "shape": list(img.shape), "meta": meta}
        from PIL import Image
        if decoder == "pillow_heif":
            import pillow_heif
            pillow_heif.register_heif_opener()
        with Image.open(path) as im:
            im.load()
            return {"hash": hashlib.sha256(im.tobytes()).hexdigest()[:16], "shape": [im.mode, *im.size], "meta": None}
    except Exception as e:  # noqa: BLE001 - any decoder failure is a result
        return {"error": f"{type(e).__name__}: {e}"}


HEX_LINE = re.compile(r"^[\s|]*[0-9a-f]+: ((?:[0-9a-f]{2} ?)+)")


def gps_rational_bytes(path):
    """Raw bytes of every GPSLatitude/GPSLongitude rational triple in the file (from exiftool -v3)."""
    lines = subprocess.run(["exiftool", "-v3", str(path)], capture_output=True, text=True, errors="replace").stdout.splitlines()
    found = []
    for i, line in enumerate(lines):
        if re.search(r"- Tag 0x000[24] \(24 bytes, rational64u\[3\]\)", line) and re.search(r"GPSL(at|ong)itude =", lines[i - 1]):
            raw = bytearray()
            for nxt in lines[i + 1:i + 4]:
                m = HEX_LINE.match(nxt)
                if not m:
                    break
                raw += bytes.fromhex(m.group(1).replace(" ", ""))
            name = re.search(r"(GPSL\w+)", lines[i - 1]).group(1)
            found.append((name, bytes(raw[:24])))
    return found


def image_ranges(path):
    """(offset, length) of the main image data: every Strip/Tile offset+count pair exiftool reports."""
    out = subprocess.run(["exiftool", "-j", "-b", "-a", "-G3:1", "-n", "-StripOffsets", "-StripByteCounts",
                          "-TileOffsets", "-TileByteCounts", str(path)], capture_output=True, text=True).stdout
    tags = json.loads(out or "[{}]")[0]
    size, ranges = path.stat().st_size, []
    for k, v in tags.items():
        for kind in ("Strip", "Tile"):
            if k.endswith(f":{kind}Offsets") and k.replace("Offsets", "ByteCounts") in tags:
                offs = [int(x) for x in str(v).split()]
                counts = [int(x) for x in str(tags[k.replace("Offsets", "ByteCounts")]).split()]
                ranges += [(o, n) for o, n in zip(offs, counts) if n > 0 and o + n <= size]
    return ranges


def embedded_private(path, tags):
    """[(text, group)] of private tags inside embedded preview JPEGs, which exiftool does not descend into."""
    leaks = []
    for k, v in tags.items():
        doc, group, tag = split_key(k)
        if doc or tag not in EMBEDDED_IMAGES or not str(v).startswith("(Binary data"):
            continue
        blob = subprocess.run(["exiftool", "-b", f"-{group}:{tag}", str(path)], capture_output=True).stdout
        if not blob:
            continue
        p = subprocess.run(["exiftool", "-j", "-a", "-G1", "-n", "-"], input=blob, capture_output=True)
        inner = json.loads(p.stdout or b"[{}]")[0]
        for ik, iv in inner.items():
            _, ig, it = split_key(ik)
            if ig in IGNORED_GROUPS:
                continue
            if ig == "GPS" or ((it in PRIVATE_TAGS or it.endswith("SerialNumber")) and str(iv).strip() not in ("", "0")):
                leaks.append((f"{k} contains {ik}={short(iv)}", ig))
    return leaks


def raf_cfa_header(data):
    """(start, end) of a RAF's CFA header/directory region, or None for other files."""
    if not data.startswith(b"FUJIFILMCCD-RAW"):
        return None
    start, length = int.from_bytes(data[92:96], "big"), int.from_bytes(data[96:100], "big")
    return start, start + length


def is_zero_triple(raw):
    # numerators are bytes 0-3, 8-11, 16-19 in either byte order
    return len(raw) == 24 and all(raw[o:o + 4] == b"\0\0\0\0" for o in (0, 8, 16))


def private_strings(tags):
    """Serial numbers / owner names worth byte-searching for (long enough not to match by chance)."""
    out = {}
    for k, v in tags.items():
        _, group, tag = split_key(k)
        if group in IGNORED_GROUPS or not (tag in PRIVATE_TAGS or tag.endswith("SerialNumber")):
            continue
        s = str(v).strip()
        if len(s) < 6 or (s.isdigit() and len(s) < 8) or set(s) <= set("0 "):
            continue
        out[k] = s
    return out


# ---------------------------------------------------------------- per output checks

def verify(fx, op, swift_row, orig, after_tags, outdir):
    """Return {check: {state, evidence}} for one fixture × op."""
    c = {name: check(NA) for name in CHECKS}
    status = swift_row["status"] if swift_row else "missing"
    if status == "unsupported":
        c["swift"] = check(UNSUPPORTED, swift_row["message"])
        for name in CHECKS[1:]:
            c[name] = check(UNSUPPORTED)
        return c
    c["swift"] = check(PASS if status == "ok" else FAIL, (swift_row or {}).get("message", "no swift result"))
    out = Path(swift_row["output"]) if swift_row and swift_row.get("output") else None
    if not out or not out.exists():
        for name in CHECKS[1:]:
            c[name] = check(FAIL, "no output file")
        return c
    tags = after_tags.get(str(out), {})
    data = out.read_bytes()

    # exiftool parses it, without new warnings
    err = [str(v) for k, v in tags.items() if split_key(k)[1] == "ExifTool" and split_key(k)[2] == "Error"]
    c["exiftool-parse"] = check(FAIL, "; ".join(err)) if err or not tags else check(PASS)
    new_w = orig["warnings_after"].get(str(out), set()) - orig["warnings"]
    c["warnings"] = check(FAIL, "new: " + "; ".join(sorted(new_w))) if new_w else check(PASS)

    # tag diff against the original
    before, after = comparable(orig["tags"], orig["mn_groups"]), comparable(tags, orig["mn_groups"])
    changed = sorted(k for k in before.keys() | after.keys() if before.get(k) != after.get(k))
    problems = []
    if op in ("noop", "edit", "removeGPS"):
        def edited_name(k):
            doc, group, tag = split_key(k)
            if doc or group != "IFD0":
                return None
            return next((n for n, (tid, _) in EDITED.items() if tag == n or tag.lower().endswith("_" + tid)), None)

        def allowed(k):
            doc, group, _ = split_key(k)
            if op == "edit":
                return not doc and (edited_name(k) or group == "GPS")
            return op == "removeGPS" and not doc and group == "GPS"
        unexpected = [k for k in changed if not allowed(k)]
        if unexpected:
            problems.append(f"{len(unexpected)} unexpected change(s): " + "; ".join(
                f"{k}: {short(before.get(k))} -> {short(after.get(k))}" for k in unexpected[:6]))
        if op == "edit":
            for name, (_, v) in EDITED.items():
                got = [after[k] for k in after if edited_name(k) == name]
                if got != [v]:
                    problems.append(f"IFD0 {name} = {short(got)}")
            for k, v in EDITED_GPS.items():
                if not isinstance(after.get(k), (int, float)) or abs(after[k] - v) > 1e-5:
                    problems.append(f"{k} = {short(after.get(k))}, expected {v}")
        emb_after = orig["embedded_after"].get(str(out), {})
        moved = [k for k in orig["embedded"] if emb_after.get(k) != orig["embedded"][k]]
        if moved:
            problems.append("embedded image bytes changed: " + ", ".join(moved))
        if op == "removeGPS":
            left = [k for k in after if split_key(k)[1] == "GPS" and not split_key(k)[0]]
            if left:
                problems.append("GPS tags left: " + ", ".join(left[:5]))
        c["tag-diff"] = check(FAIL, "; ".join(problems)) if problems else check(PASS, f"{len(changed)} expected change(s)")

        mn = sorted(k for k in before.keys() | after.keys() if MAKERNOTE_GROUP.match(split_key(k)[1]) or split_key(k)[1] in orig["mn_groups"])
        if not mn:
            c["makernote"] = check(NA, "no maker-note tags in original")
        else:
            bad = [k for k in mn if before.get(k) != after.get(k)]
            c["makernote"] = check(FAIL, f"{len(bad)}/{len(mn)} maker-note tags differ: " + "; ".join(
                f"{k}: {short(before.get(k))} -> {short(after.get(k))}" for k in bad[:5])) if bad else check(PASS, f"{len(mn)} tags identical")

        ex = exiv2(out)
        ev = []
        if ex["exit"] != orig["exiv2"]["exit"]:
            ev.append(f"exit {orig['exiv2']['exit']} -> {ex['exit']} ({ex['stderr'][:120]})")
        lost, gained = orig["exiv2"]["makernote_keys"] - ex["makernote_keys"], ex["makernote_keys"] - orig["exiv2"]["makernote_keys"]
        if lost or gained:
            ev.append(f"maker-note keys lost {len(lost)} {sorted(lost)[:4]}, gained {len(gained)} {sorted(gained)[:4]}")
        c["exiv2"] = check(FAIL, "; ".join(ev)) if ev else check(PASS, f"exit {ex['exit']}, {len(ex['makernote_keys'])} maker-note keys")
    else:  # strip: what may be left is judged by the privacy checks
        c["tag-diff"] = check(PASS, f"{len(before)} -> {len(after)} tags")
        # README "Stripping EXIF" documents what RAW strip leaves: serials/owners inside MakerNotes and the
        # RAF CFA directory. Those are findings; any other leak fails.
        is_mn = lambda g: bool(MAKERNOTE_GROUP.match(g)) or g in orig["mn_groups"]
        cfa = raf_cfa_header(data)
        leaks, documented = [], []
        for k, v in after.items():
            doc, group, tag = split_key(k)
            # README: strip keeps the XMP of auxiliary images (HDR gain maps); the toolkit name identifies nobody
            if group == "XMP-HDRGainMap" or (group == "XMP-x" and tag == "XMPToolkit"):
                continue
            private = tag in PRIVATE_TAGS or tag.endswith("SerialNumber")
            if group == "GPS" or tag.startswith("GPS") or group.startswith(("XMP", "IPTC")) or group == "Photoshop" \
                    or (private and str(v).strip() not in ("", "0")):
                (documented if is_mn(group) else leaks).append(f"{k}={short(v)}")
        for text, inner_group in embedded_private(out, tags):
            (documented if is_mn(inner_group) else leaks).append(text)
        for k, s in orig["private_strings"].items():
            # shortcut: a maker-note serial is assumed to sit in the MakerNote wherever it is found
            hits = [m.start() for m in re.finditer(re.escape(s.encode()), data)]
            undocumented = [h for h in hits if not is_mn(split_key(k)[1]) and not (cfa and cfa[0] <= h < cfa[1])]
            if hits:
                (leaks if undocumented else documented).append(
                    f"bytes of {k} '{s}' still in file ({len(hits)}x, at {hits[:3]}{' in RAF CFA directory' if cfa and not undocumented else ''})")
        if leaks:
            c["privacy"] = check(FAIL, f"{len(leaks)} leak(s): " + "; ".join(leaks[:8])
                                 + (f" (+{len(documented)} documented)" if documented else ""))
        elif documented:
            c["privacy"] = check(FINDING, f"{len(documented)} documented leak(s) (README: MakerNote / RAF CFA directory not scrubbed): "
                                 + "; ".join(documented[:8]))
        else:
            c["privacy"] = check(PASS)

    if op in ("removeGPS", "strip"):
        triples = [(n, b) for n, b in orig["gps_bytes"] if not is_zero_triple(b)]
        if not orig["gps_bytes"]:
            c["gps-bytes"] = check(NA, "original has no GPS coordinates")
        elif not triples:
            c["gps-bytes"] = check(NA, "original coordinates are 0/0 (indistinguishable from zero fill)")
        else:
            hits = [f"{n} {b.hex()} at {data.find(b)}" for n, b in triples if b in data]
            main_gps = [k for k in after if not split_key(k)[0] and (split_key(k)[1] == "GPS" or split_key(k)[2].startswith("GPS"))]
            if hits and op == "removeGPS" and not main_gps:
                # README "Known Limitations": an edit reaches the main EXIF only; an embedded preview keeps its copy
                c["gps-bytes"] = check(FINDING, "documented (edits reach the main EXIF only): main GPS gone, preview copy left: " + "; ".join(hits))
            else:
                c["gps-bytes"] = check(FAIL, "coordinate rationals still in file: " + "; ".join(hits)) if hits else check(PASS, f"{len(triples)} triple(s) gone")

    # image data
    dec = decode(out, orig["decoder"])
    o = orig["decoded"]
    problem = None
    if "error" in dec:
        problem = "decoder: " + dec["error"]
    elif "error" in o:
        c["pixels"] = check(NA, "original does not decode: " + o["error"])
    elif (dec["hash"], dec["shape"]) != (o["hash"], o["shape"]):
        problem = f"decoded data differs: {o['shape']} {o['hash']} -> {dec['shape']} {dec['hash']}"
    else:
        c["pixels"] = check(PASS, f"{dec['shape']} {dec['hash']}")
    if problem:
        # Did the image bytes change, or did the decoder lose metadata it needs? Compare the raw byte ranges.
        orig_bytes = orig["path"].read_bytes()
        ranges = orig["image_ranges"]
        changed = [(a, n) for a, n in ranges if orig_bytes[a:a + n] != data[a:a + n]]
        total = sum(n for _, n in ranges)
        if op == "strip" and ranges and not changed and "error" not in dec:
            c["pixels"] = check(FINDING, f"{problem}; but all {len(ranges)} image-data byte range(s) "
                                         f"({total / 1e6:.1f} MB) are identical: the decoder lost metadata it needs")
        else:
            c["pixels"] = check(FAIL, problem + (f"; image bytes changed in {len(changed)}/{len(ranges)} range(s), first {changed[0]}"
                                                 if changed else f"; {len(ranges)} image-data range(s) identical"))
    left = orig["embedded_after"].get(str(out), {})
    if op == "strip" and left:
        # strip may scrub metadata out of embedded previews: those left must still decode (if they did before:
        # the Samsung NX300's PreviewImage is already truncated in the camera file)
        def preview_error(path, group, tag):
            blob = subprocess.run(["exiftool", "-b", f"-{group}:{tag}", str(path)], capture_output=True).stdout
            try:
                from PIL import Image
                with Image.open(io.BytesIO(blob)) as im:
                    im.load()
            except Exception as e:  # noqa: BLE001
                return f"{type(e).__name__}: {e}"
        broken = []
        for key in left:
            doc, group, tag = split_key(key)
            err = preview_error(out, group, tag)
            if err and not preview_error(orig["path"], group, tag):
                broken.append(f"{key}: {err}")
        if broken:
            c["pixels"] = check(FAIL, "; ".join([c["pixels"]["evidence"], "embedded preview no longer decodes: " + "; ".join(broken)]))
    if orig["decoder"] == "rawpy" and "error" not in dec and "error" not in o:
        diffs = [f"{k}: {o['meta'][k]} -> {dec['meta'][k]}" for k in o["meta"] if o["meta"][k] != dec["meta"][k]]
        if diffs:
            c["decoder-meta"] = check(FINDING if op == "strip" else FAIL, "; ".join(diffs))
        else:
            c["decoder-meta"] = check(PASS)

    # size
    grow = len(data) - orig["size"]
    if op == "noop":
        c["size"] = check(FAIL if grow else PASS, f"{grow:+d} bytes")
    else:
        c["size"] = check(NA, f"{grow:+d} bytes")
    return c


def short(v, n=50):
    s = "absent" if v is None else str(v)
    return s if len(s) <= n else s[:n] + "..."


def overall(checks):
    states = [v["state"] for v in checks.values()]
    for s in (FAIL, UNSUPPORTED, FINDING):
        if s in states:
            return s
    return PASS


# ---------------------------------------------------------------- charts & reports

COLORS = {PASS: "#0aac23", FAIL: "#dc3c3d", FINDING: "#fbb315", UNSUPPORTED: "#9c9c9c", NA: "#efefef"}
GLYPH = {FAIL: "\u2715", FINDING: "!", UNSUPPORTED: "\u2013"}
INK, INK2 = "#191919", "#666666"


def png(fig):
    buf = io.BytesIO()
    fig.savefig(buf, format="png", dpi=110, bbox_inches="tight", facecolor="white")
    return buf.getvalue()


def heatmap(rows, fixtures, label):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle, Patch
    plt.rcParams.update({"font.family": "sans-serif", "font.size": 8, "text.color": INK})
    cols = [("read", "ground-truth")] + [(op, ch) for op in OPS for ch in CHECKS]
    cell, gap = 1.0, 0.12
    fig_w, fig_h = 0.2 * len(cols) + 3.2, 0.2 * len(fixtures) + 2.6
    fig, ax = plt.subplots(figsize=(fig_w, fig_h))
    by = {(r["file"], r["op"]): r for r in rows}
    x_of, x = {}, 0.0
    for i, col in enumerate(cols):
        if i == 1 or (i > 1 and col[0] != cols[i - 1][0]):
            x += 0.6  # space between op groups
        x_of[col] = x
        x += cell
    for y, fx in enumerate(fixtures):
        for col in cols:
            r = by.get((fx["file"], col[0]))
            st = (r["checks"].get(col[1], {}).get("state", NA) if r else NA) if col[0] != "read" else (r["state"] if r else NA)
            ax.add_patch(Rectangle((x_of[col] + gap / 2, y + gap / 2), cell - gap, cell - gap, color=COLORS[st], lw=0))
            if st in GLYPH:
                ax.text(x_of[col] + 0.5, y + 0.55, GLYPH[st], ha="center", va="center", fontsize=6.5,
                        color="#0b0b0b" if st == FINDING else "white", fontweight="bold")
    ax.set_xlim(0, x)
    ax.set_ylim(len(fixtures), 0)
    ax.set_yticks([i + 0.5 for i in range(len(fixtures))], [f"{f['id']}  ({f['format']})" for f in fixtures], color=INK2)
    ax.set_xticks([x_of[c] + 0.5 for c in cols], [c[1] for c in cols], rotation=90, color=INK2)
    ax.xaxis.tick_top()
    ax.tick_params(length=0)
    for op in ["read"] + OPS:
        xs = [x_of[c] for c in cols if c[0] == op]
        ax.text((min(xs) + max(xs) + 1) / 2, len(fixtures) + 0.4, op, ha="center", va="top", fontsize=9, fontweight="bold")
    for s in ax.spines.values():
        s.set_visible(False)
    handles = [Patch(color=COLORS[s], label=f"{GLYPH.get(s, '')} {s}".strip()) for s in (PASS, FAIL, FINDING, UNSUPPORTED, NA)]
    ax.legend(handles=handles, loc="upper left", bbox_to_anchor=(0, -0.035), ncol=5, frameon=False)
    fig.suptitle(f"EXIFKit real-file verification ({label}): fixture \u00d7 check, grouped by operation", x=0.02, ha="left", fontsize=11)
    data = png(fig)
    plt.close(fig)
    return data


def format_summary(rows, label):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    counts = collections.defaultdict(collections.Counter)
    for r in rows:
        if r["op"] != "read":
            counts[r["format"]][r["state"]] += 1
    formats = sorted(counts, key=lambda f: (-counts[f][FAIL], f))
    states = [PASS, FINDING, UNSUPPORTED, FAIL]
    fig, ax = plt.subplots(figsize=(7.5, 0.34 * len(formats) + 1.4))
    left = [0] * len(formats)
    for st in states:
        vals = [counts[f][st] for f in formats]
        ax.barh(formats, vals, left=left, color=COLORS[st], edgecolor="white", linewidth=2, height=0.62, label=st)
        left = [a + b for a, b in zip(left, vals)]
    for i, f in enumerate(formats):  # label only the failures: the number that matters
        if counts[f][FAIL]:
            ax.text(left[i] + 0.2, i, f"{counts[f][FAIL]} fail", va="center", fontsize=8, color=INK)
    ax.invert_yaxis()
    ax.set_xlabel("fixture \u00d7 operation (worst check result)", color=INK2)
    ax.grid(axis="x", color="#e7e7e7", lw=0.8)
    ax.set_axisbelow(True)
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.spines["bottom"].set_color("#c2c2c2")
    ax.tick_params(colors=INK2, length=0)
    ax.legend(loc="lower left", bbox_to_anchor=(0, 1.0), ncol=4, frameon=False)
    ax.set_title(f"Per-format outcome ({label})", loc="left", pad=24, fontsize=11)
    data = png(fig)
    plt.close(fig)
    return data


def write_reports(outdir, label, package, rows, fixtures):
    results = {"label": label, "package": str(package), "generated": datetime.datetime.now().isoformat(timespec="seconds"),
               "checks": CHECKS, "rows": rows}
    (outdir / "results.json").write_text(json.dumps(results, indent=1, default=str))
    by = {(r["file"], r["op"]): r for r in rows}

    def one_line(r):
        if r is None:
            return "-"
        if r["op"] == "read":
            return r["state"] + (f": {short(r['message'], 110)}" if r["state"] != PASS else "")
        if r["state"] == PASS:
            return "pass"
        bad = [(k, v) for k, v in r["checks"].items() if v["state"] in (FAIL, FINDING, UNSUPPORTED)]
        k, v = bad[0]
        return f"{r['state']}: [{k}] {short(v['evidence'], 110)}" + (f" (+{len(bad) - 1} more)" if len(bad) > 1 else "")

    totals = collections.Counter(r["state"] for r in rows if r["op"] != "read")
    md = [f"# EXIFKit real-file verification: {label}", "",
          f"Package: `{package}`  ", f"Generated: {results['generated']}  ",
          "Totals (fixture × op): " + ", ".join(f"{k} {v}" for k, v in sorted(totals.items())), "",
          "| fixture | format | read | " + " | ".join(OPS) + " |", "|---|---|---|" + "---|" * len(OPS)]
    for fx in fixtures:
        cells = [one_line(by.get((fx["file"], op))).replace("|", "\\|") for op in ["read"] + OPS]
        md.append(f"| {fx['id']} | {fx['format']} | " + " | ".join(cells) + " |")
    md += ["", "## Size change per operation (bytes)", "", "| fixture | " + " | ".join(OPS) + " |", "|---|" + "---|" * len(OPS)]
    for fx in fixtures:
        md.append(f"| {fx['id']} | " + " | ".join(
            (lambda r: r["checks"]["size"]["evidence"] if r and r["checks"]["size"]["evidence"] else "-")(by.get((fx["file"], op)))
            for op in OPS) + " |")
    md += ["", "## Failures and findings (full evidence)", ""]
    for r in rows:
        if r["op"] == "read":
            if r["state"] != PASS:
                md.append(f"- **{r['file']} [read]** {r['message']}")
            continue
        for k, v in r["checks"].items():
            if v["state"] in (FAIL, FINDING, UNSUPPORTED) and not (v["state"] == UNSUPPORTED and k != "swift"):
                md.append(f"- **{r['file']} [{r['op']}] {k}: {v['state']}** {v['evidence']}")
    (outdir / "report.md").write_text("\n".join(md) + "\n")

    hm, fs = heatmap(rows, fixtures, label), format_summary(rows, label)
    (outdir / "heatmap.png").write_bytes(hm)
    (outdir / "formats.png").write_bytes(fs)
    b64 = lambda d: base64.b64encode(d).decode()
    esc = html.escape
    table = ["<table><tr><th>fixture</th><th>format</th>" + "".join(f"<th>{o}</th>" for o in ["read"] + OPS) + "</tr>"]
    for fx in fixtures:
        table.append(f"<tr><td>{esc(fx['id'])}</td><td>{fx['format']}</td>")
        for op in ["read"] + OPS:
            r = by.get((fx["file"], op))
            st = r["state"] if r else NA
            table.append(f"<td class='{st.replace('.', '')}'>{esc(one_line(r))}</td>")
        table.append("</tr>")
    table.append("</table>")
    fails = [f"<li><b>{esc(line[4:].split('**')[0])}</b>{esc(line.split('**')[-1])}</li>"
             for line in md[md.index("## Failures and findings (full evidence)") + 2:]]
    page = f"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>EXIFKit verification: {esc(label)}</title>
<style>
body{{font-family:system-ui,-apple-system,"Segoe UI",sans-serif;color:#191919;background:#f9f9f9;margin:24px;max-width:1500px}}
h1,h2{{font-weight:600}} .card{{background:#fff;padding:16px;margin:16px 0;border:1px solid rgba(11,11,11,.1);border-radius:8px}}
table{{border-collapse:collapse;font-size:12px;font-variant-numeric:tabular-nums}} td,th{{border-bottom:1px solid #e7e7e7;padding:4px 8px;text-align:left;vertical-align:top}}
td.fail{{color:#b02a2b;font-weight:600}} td.unsupported{{color:#666}} td.finding{{color:#8a5d00}}
li{{margin:4px 0;font-size:13px;word-break:break-word}} img{{max-width:100%}}
</style></head><body>
<h1>EXIFKit real-file verification: {esc(label)}</h1>
<p>Package <code>{esc(str(package))}</code>, generated {results['generated']}. Totals (fixture × op): {esc(', '.join(f'{k} {v}' for k, v in sorted(totals.items())))}.</p>
<div class="card"><img alt="Heatmap of fixtures against checks per operation; colour and glyph give the state" src="data:image/png;base64,{b64(hm)}"></div>
<div class="card"><img alt="Stacked bars of fixture-operation outcomes per format" src="data:image/png;base64,{b64(fs)}"></div>
<div class="card"><h2>Fixture × operation</h2>{''.join(table)}</div>
<div class="card"><h2>Failures and findings</h2><ul>{''.join(fails) or '<li>none</li>'}</ul></div>
<div class="card"><h2>Checks</h2><ul>
<li><b>swift</b>: RealFileTests' own re-read assertions (read: ground truth vs exiftool).</li>
<li><b>exiftool-parse / warnings</b>: no ExifTool:Error; no warning absent from the original (digits normalised).</li>
<li><b>tag-diff</b>: <code>exiftool -a -G3:1 -n</code> minus System/File/ExifTool/Composite; noop: nothing changes, edit: only Software/Artist/ImageDescription + GPS, removeGPS: only GPS.</li>
<li><b>makernote</b>: every maker-note-group tag identical. <b>exiv2</b>: exit status and set of maker-note keys unchanged.</li>
<li><b>pixels</b>: hash of decoded data (rawpy raw_image_visible, Pillow, pillow_heif). <b>decoder-meta</b>: rawpy WB, matrices, black/white level (strip: a change is a finding).</li>
<li><b>privacy</b> (strip): no GPS/serial/owner/artist/copyright/XMP/IPTC tags; serial strings not in the bytes. <b>gps-bytes</b>: original coordinate rationals not in the bytes.</li>
<li><b>size</b>: noop must not change the size; other ops report the change.</li></ul></div>
</body></html>"""
    (outdir / "report.html").write_text(page)


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--package", type=Path, default=REPO)
    ap.add_argument("--label", default="fixed")
    ap.add_argument("--outdir", type=Path)
    ap.add_argument("--fixtures", type=Path, default=REPO / "Tests/Fixtures/real")
    ap.add_argument("--manifest", type=Path, default=REPO / "Scripts/fixtures/manifest.json")
    ap.add_argument("--skip-swift", action="store_true", help="reuse outputs of a previous run")
    args = ap.parse_args()
    package, fixtures_dir = args.package.resolve(), args.fixtures.resolve()
    outdir = (args.outdir or REPO / "Tests/Fixtures/verification" / args.label).resolve()
    outputs, truth = outdir / "outputs", outdir / "truth"
    outputs.mkdir(parents=True, exist_ok=True)
    truth.mkdir(exist_ok=True)

    manifest = json.loads(args.manifest.read_text())
    fixtures = [f for f in manifest if (fixtures_dir / f["file"]).exists()]
    summary = {s["file"]: s for s in json.loads((fixtures_dir / "summary.json").read_text())}
    print(f"{len(fixtures)} fixtures; output in {outdir}", file=sys.stderr)

    # Main-document ground truth for the Swift side: the -G1 files merge embedded documents' tags
    orig_tags = exiftool_json([fixtures_dir / f["file"] for f in fixtures])
    for f in fixtures:
        d = orig_tags[str(fixtures_dir / f["file"])]
        main_doc = {k: v for k, v in d.items() if not split_key(k)[0]}
        (truth / (f["file"] + ".json")).write_text(json.dumps([main_doc]))

    if not args.skip_swift:
        for old in outputs.iterdir():
            old.unlink()
        env = dict(os.environ, EXIFKIT_OUTPUT=str(outputs), EXIFKIT_FIXTURES=str(fixtures_dir),
                   EXIFKIT_MANIFEST=str(args.manifest.resolve()), EXIFKIT_TRUTH=str(truth))
        print("running swift test --filter RealFileTests ...", file=sys.stderr)
        p = subprocess.run(["swift", "test", "--filter", "RealFileTests"], cwd=package, env=env,
                           capture_output=True, text=True, errors="replace")
        (outdir / "swift-test.log").write_text(p.stdout + p.stderr)
        print(f"swift test exit {p.returncode} (log: {outdir / 'swift-test.log'})", file=sys.stderr)
    swift_path = outputs / "swift-results.json"
    if not swift_path.exists():
        sys.exit(f"no {swift_path}: the Swift tests did not run; see {outdir / 'swift-test.log'}")
    swift = {(r["file"], r["op"]): r for r in json.loads(swift_path.read_text())}

    out_paths = [Path(r["output"]) for r in swift.values() if r.get("output") and Path(r["output"]).exists()]
    after_tags = exiftool_json(out_paths)
    orig_warnings, after_warnings = exiftool_warnings([fixtures_dir / f["file"] for f in fixtures]), exiftool_warnings(out_paths)
    orig_embedded = embedded_hashes([fixtures_dir / f["file"] for f in fixtures])
    after_embedded = embedded_hashes(out_paths)

    rows = []
    for f in fixtures:
        path = fixtures_dir / f["file"]
        print(f"checking {f['file']}", file=sys.stderr)
        tags = orig_tags[str(path)]
        decoder = summary.get(f["file"], {}).get("decoder") or ("pillow_heif" if f["format"] == "heif" else "pillow")
        orig = {"tags": tags, "warnings": orig_warnings.get(str(path), set()), "warnings_after": after_warnings, "size": path.stat().st_size, "decoder": decoder,
                "mn_groups": set(summary.get(f["file"], {}).get("maker_note_groups", [])),
                "exiv2": exiv2(path), "decoded": decode(path, decoder),
                "gps_bytes": gps_rational_bytes(path), "private_strings": private_strings(tags),
                "path": path, "embedded": orig_embedded.get(str(path), {}), "embedded_after": after_embedded, "image_ranges": image_ranges(path) if decoder == "rawpy" else []}
        r = swift.get((f["file"], "read"))
        rows.append({"id": f["id"], "file": f["file"], "format": f["format"], "op": "read",
                     "state": {"ok": PASS, "fail": FAIL}.get(r["status"], FAIL) if r else FAIL,
                     "message": r["message"] if r else "no swift result", "checks": {}})
        for op in OPS:
            sr = swift.get((f["file"], op))
            checks = verify(f, op, sr, orig, after_tags, outdir)
            rows.append({"id": f["id"], "file": f["file"], "format": f["format"], "op": op, "checks": checks,
                         "state": overall(checks), "original_size": orig["size"],
                         "output_size": sr.get("output_size") if sr else None,
                         "output": sr.get("output") if sr else None})

    write_reports(outdir, args.label, package, rows, fixtures)
    totals = collections.Counter(r["state"] for r in rows)
    print(f"done: {dict(totals)}; report: {outdir / 'report.html'}", file=sys.stderr)


if __name__ == "__main__":
    main()
