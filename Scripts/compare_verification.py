#!/usr/bin/env python3
"""Compare two verify_real_files.py runs check by check (default: original vs fixed).

    python3 Scripts/compare_verification.py [--before original] [--after fixed]

Reads Tests/Fixtures/verification/<run>/results.json; writes comparison.md and comparison.html
next to the run directories.
"""
import argparse
import collections
import html
import json
from pathlib import Path

VER = Path(__file__).resolve().parent.parent / "Tests/Fixtures/verification"
RANK = {"pass": 0, "n.a.": 0, "finding": 1, "unsupported": 2, "fail": 3}
STATES = ["pass", "fail", "finding", "unsupported", "n.a."]
# transition class -> (status colour, glyph, label); status palette (dataviz references/palette.md), icon + label always
CLASSES = {
    "fixed":       ("#0aac23", "\u2713", "fixed: fail/unsupported \u2192 pass"),
    "improved":    ("#0aac23", "\u2197", "improved: fail \u2192 finding"),
    "regression":  ("#dc3c3d", "\u2715", "regression: \u2192 fail"),
    "new finding": ("#fbb315", "!", "new finding: pass \u2192 finding"),
    "still fail":  ("#f18a59", "\u2715", "still failing"),
    "still other": ("#fbb315", "\u00b7", "still finding / unsupported"),
    "ok":          ("#efefef", "", "pass (or n.a.) in both"),
}


def classify(a, b):
    ra, rb = RANK[a], RANK[b]
    if rb == 0:
        return "ok" if ra == 0 else "fixed"
    if rb > ra:
        return "regression" if b == "fail" else "new finding"
    if rb < ra:
        return "improved"
    return "still fail" if b == "fail" else "still other"


def cells(run):
    """{(file, op, check): (state, evidence)} plus the fixture order and check order."""
    rows = json.loads((VER / run / "results.json").read_text())
    out, fixtures, checks = {}, [], ["read"] + json.loads((VER / run / "results.json").read_text())["checks"]
    for r in rows["rows"]:
        if (r["id"], r["file"], r["format"]) not in fixtures:
            fixtures.append((r["id"], r["file"], r["format"]))
        if r["op"] == "read":
            out[(r["file"], "read", "read")] = (r["state"], r.get("message", ""))
        for k, v in r["checks"].items():
            out[(r["file"], r["op"], k)] = (v["state"], v["evidence"])
    return out, fixtures, checks


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--before", default="original")
    ap.add_argument("--after", default="fixed")
    args = ap.parse_args()
    A, fixtures, checks = cells(args.before)
    B, _, _ = cells(args.after)
    ops = ["read", "noop", "edit", "removeGPS", "strip"]
    keys = [(f, op, ch) for _, f, _ in fixtures for op in ops for ch in (["read"] if op == "read" else checks[1:])]
    trans = {k: classify(A.get(k, ("n.a.", ""))[0], B.get(k, ("n.a.", ""))[0]) for k in keys}
    assert classify("fail", "pass") == "fixed" and classify("pass", "fail") == "regression" and classify("n.a.", "pass") == "ok"

    # per-check totals per run
    totals = {run: collections.defaultdict(collections.Counter) for run in (args.before, args.after)}
    for k in keys:
        for run, d in ((args.before, A), (args.after, B)):
            totals[run][k[2]][d.get(k, ("n.a.",))[0]] += 1
    by_class = collections.defaultdict(list)
    for k in keys:
        by_class[trans[k]].append(k)
    fx_id = {f: i for i, f, _ in fixtures}

    def ev(d, k, n=160):
        s = d.get(k, ("n.a.", ""))[1] or ""
        return s if len(s) <= n else s[:n] + "..."

    # ---------------- markdown
    md = [f"# EXIFKit real-file verification: {args.before} vs {args.after}", "",
          f"{len(keys)} fixture \u00d7 op \u00d7 check cells. Transition counts: "
          + ", ".join(f"{c} {len(by_class[c])}" for c in CLASSES if by_class[c]), "",
          "## Per-check counts", "",
          "| check | " + " | ".join(f"{args.before} {s}" for s in ("pass", "fail", "finding", "unsupported"))
          + " | " + " | ".join(f"{args.after} {s}" for s in ("pass", "fail", "finding", "unsupported")) + " |",
          "|---|" + "---|" * 8]
    for ch in checks:
        md.append(f"| {ch} | " + " | ".join(str(totals[args.before][ch][s]) for s in ("pass", "fail", "finding", "unsupported"))
                  + " | " + " | ".join(str(totals[args.after][ch][s]) for s in ("pass", "fail", "finding", "unsupported")) + " |")
    for cls in ("regression", "new finding", "fixed", "improved", "still fail", "still other"):
        md += ["", f"## {CLASSES[cls][2]} ({len(by_class[cls])})", ""]
        if not by_class[cls]:
            md.append("none")
        for k in by_class[cls]:
            md.append(f"- **{fx_id[k[0]]} [{k[1]}] {k[2]}**: {A.get(k, ('n.a.',))[0]} \u2192 {B.get(k, ('n.a.',))[0]}"
                      + (f" \u2014 before: {ev(A, k)}" if cls in ("fixed", "improved") else f" \u2014 {ev(B, k)}"))
    (VER / "comparison.md").write_text("\n".join(md) + "\n")

    # ---------------- html: transition grid (hover = both evidences), per-check fail bars, table view
    esc = html.escape
    head = "".join(f"<th class='op' colspan='{1 if op == 'read' else len(checks) - 1}'>{op}</th>" for op in ops)
    sub = "".join(f"<th class='ck'><span>{ch}</span></th>" for op in ops for ch in (["read"] if op == "read" else checks[1:]))
    grid = [f"<table class='grid'><tr><th></th>{head}</tr><tr><th></th>{sub}</tr>"]
    for i, f, fmt in fixtures:
        grid.append(f"<tr><th class='fx'>{esc(i)} <span class='muted'>({fmt})</span></th>")
        for op in ops:
            for ch in (["read"] if op == "read" else checks[1:]):
                k = (f, op, ch)
                col, glyph, label = CLASSES[trans[k]]
                tip = (f"{i} [{op}] {ch}\n{label}\n{args.before}: {A.get(k, ('n.a.',))[0]} {ev(A, k, 300)}\n"
                       f"{args.after}: {B.get(k, ('n.a.',))[0]} {ev(B, k, 300)}")
                grid.append(f"<td class='c' style='background:{col}' data-tip='{esc(tip, quote=True)}' "
                            f"aria-label='{esc(label)}'>{glyph}</td>")
        grid.append("</tr>")
    grid.append("</table>")
    legend = "".join(f"<span class='lg'><i style='background:{c}'>{g}</i>{esc(l)} ({len(by_class[k])})</span>"
                     for k, (c, g, l) in CLASSES.items())
    mx = max(1, *(totals[r][ch]["fail"] for r in totals for ch in checks))
    bars = ["<div class='bars'>"]
    for ch in checks:
        a, b = totals[args.before][ch]["fail"], totals[args.after][ch]["fail"]
        bars.append(f"<div class='bl'>{ch}</div><div class='bt'>"
                    f"<div class='b s1' style='width:{a / mx * 88:.1f}%' data-tip='{ch}: {a} fail in {args.before}'></div><span>{a}</span><br>"
                    f"<div class='b s2' style='width:{b / mx * 88:.1f}%' data-tip='{ch}: {b} fail in {args.after}'></div><span>{b}</span></div>")
    bars.append("</div>")
    lists = []
    for cls in ("regression", "new finding", "fixed", "improved", "still fail", "still other"):
        items = "".join(f"<li><b>{esc(fx_id[k[0]])} [{k[1]}] {k[2]}</b>: {A.get(k, ('n.a.',))[0]} \u2192 {B.get(k, ('n.a.',))[0]} "
                        f"<span class='muted'>{esc(ev(A, k) if cls in ('fixed', 'improved') else ev(B, k))}</span></li>"
                        for k in by_class[cls])
        lists.append(f"<details {'open' if cls in ('regression', 'fixed', 'still fail') else ''}><summary>"
                     f"<i class='sw' style='background:{CLASSES[cls][0]}'>{CLASSES[cls][1]}</i> {esc(CLASSES[cls][2])} "
                     f"({len(by_class[cls])})</summary><ul>{items or '<li>none</li>'}</ul></details>")
    table = ["<table class='tv'><tr><th>check</th>" + "".join(f"<th>{args.before} {s}</th>" for s in STATES[:4])
             + "".join(f"<th>{args.after} {s}</th>" for s in STATES[:4]) + "</tr>"]
    for ch in checks:
        table.append(f"<tr><td>{ch}</td>" + "".join(f"<td>{totals[args.before][ch][s]}</td>" for s in STATES[:4])
                     + "".join(f"<td>{totals[args.after][ch][s]}</td>" for s in STATES[:4]) + "</tr>")
    table.append("</table>")
    page = f"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>EXIFKit verification: {args.before} vs {args.after}</title>
<style>
.viz-root{{color-scheme:light;--surface-1:#fff;--page:#f9f9f9;--text-primary:#191919;--text-secondary:#666;--grid:#e7e7e7;--series-1:#257de0;--series-2:#f47230}}
@media (prefers-color-scheme: dark){{:root:where(:not([data-theme="light"])) .viz-root{{color-scheme:dark;--surface-1:#191919;--page:#0b0b0b;--text-primary:#efefef;--text-secondary:#9c9c9c;--grid:#383838;--series-1:#338ced;--series-2:#e76624}}}}
body{{margin:0}} .viz-root{{font-family:system-ui,-apple-system,"Segoe UI",sans-serif;color:var(--text-primary);background:var(--page);padding:24px;min-height:100vh}}
.card{{background:var(--surface-1);border:1px solid var(--grid);border-radius:8px;padding:16px;margin:16px 0;overflow-x:auto}}
h1,h2{{font-weight:600}} .muted{{color:var(--text-secondary)}}
.grid{{border-collapse:separate;border-spacing:2px;font-size:11px}} .grid .c{{width:14px;height:14px;text-align:center;color:#0b0b0b;font-weight:700;border-radius:2px;cursor:default;padding:0}}
.grid .c:hover{{outline:2px solid var(--text-primary)}} .grid th.fx{{text-align:right;font-weight:400;white-space:nowrap;padding-right:6px}}
.grid th.op{{border-bottom:1px solid var(--grid);font-size:12px}} .grid th.ck{{height:96px;vertical-align:bottom;font-weight:400;color:var(--text-secondary)}}
.grid th.ck span{{writing-mode:vertical-rl;transform:rotate(180deg)}}
.lg{{display:inline-flex;align-items:center;margin:0 14px 6px 0;font-size:13px}} .lg i,.sw{{display:inline-block;width:14px;height:14px;border-radius:2px;margin-right:6px;font-style:normal;text-align:center;font-size:11px;font-weight:700;color:#0b0b0b;line-height:14px}}
.bars{{display:grid;grid-template-columns:120px 1fr;gap:6px 10px;font-size:12px;font-variant-numeric:tabular-nums}} .bl{{text-align:right;color:var(--text-secondary)}} .bt{{white-space:nowrap}}
.b{{display:inline-block;height:8px;border-radius:0 4px 4px 0;margin:1px 6px 1px 0;min-width:1px}} .s1{{background:var(--series-1)}} .s2{{background:var(--series-2)}}
.tv{{border-collapse:collapse;font-size:12px;font-variant-numeric:tabular-nums}} .tv td,.tv th{{border-bottom:1px solid var(--grid);padding:3px 8px;text-align:right}} .tv td:first-child{{text-align:left}}
li{{font-size:13px;margin:3px 0;word-break:break-word}} summary{{cursor:pointer;font-weight:600;margin:8px 0}}
#tip{{position:fixed;pointer-events:none;background:var(--surface-1);color:var(--text-primary);border:1px solid var(--grid);border-radius:6px;padding:8px;font-size:12px;white-space:pre-wrap;max-width:520px;display:none;box-shadow:0 2px 8px rgba(0,0,0,.15)}}
</style></head><body><div class="viz-root">
<h1>EXIFKit real-file verification: {args.before} vs {args.after}</h1>
<p class="muted">{len(keys)} fixture \u00d7 operation \u00d7 check cells. Hover a cell for both runs' evidence.</p>
<div class="card"><h2>What changed, per check</h2><div>{legend}</div>{''.join(grid)}</div>
<div class="card"><h2>Failing cells per check</h2><div><span class="lg"><i style="background:var(--series-1)"></i>{args.before}</span>
<span class="lg"><i style="background:var(--series-2)"></i>{args.after}</span></div>{''.join(bars)}</div>
<div class="card"><h2>Lists</h2>{''.join(lists)}</div>
<div class="card"><h2>Counts per check (table view)</h2>{''.join(table)}</div>
<div id="tip"></div></div>
<script>
const tip=document.getElementById('tip');
document.addEventListener('mousemove',e=>{{const t=e.target.closest('[data-tip]');
 if(!t){{tip.style.display='none';return}} tip.textContent=t.dataset.tip;tip.style.display='block';
 const x=Math.min(e.clientX+14,innerWidth-tip.offsetWidth-8),y=e.clientY+14+tip.offsetHeight>innerHeight?e.clientY-tip.offsetHeight-8:e.clientY+14;
 tip.style.left=x+'px';tip.style.top=y+'px'}});
</script></body></html>"""
    (VER / "comparison.html").write_text(page)
    print(f"wrote {VER / 'comparison.md'} and {VER / 'comparison.html'}; " + ", ".join(f"{c} {len(by_class[c])}" for c in CLASSES))


if __name__ == "__main__":
    main()
