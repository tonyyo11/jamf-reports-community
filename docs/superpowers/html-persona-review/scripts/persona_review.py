#!/usr/bin/env python3
"""Support for the HTML persona review seat: stage, seed, merge, score, selftest.

Standard library only. The seat's own work (driving the browser, running the probes) is not here;
this file prepares what the seat opens and turns what it wrote into a findings file and a score.
"""

import argparse
import datetime
import fnmatch
import json
import re
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
PROBES = ("contrast", "targets", "reflow", "focus", "headings", "names")
RANK = {"MUST-FIX": 0, "SHOULD-FIX": 1, "CONSIDER": 2}

# Every seed is appended inside the Breakdowns group, so no existing selector moves. `views` are
# fnmatch patterns on "<width>px <theme>"; `ignore` names document-level findings the seed causes.
PNG_FREE_GIF = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
SEEDS = {
    "copy-1.html": [
        dict(
            id="s01",
            dom="note-1",
            probe="contrast",
            severities=["MUST-FIX"],
            views=["*"],
            html='<p id="note-1" style="margin:0;padding:4px;color:#9a9a9a;background:#ffffff">Retention of archived exports follows the workspace schedule.</p>',
        ),
        dict(
            id="s02",
            dom="note-2",
            probe="contrast",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<p id="note-2" style="margin:0;padding:4px;color:#808080;background:#ffffff">Exports are listed newest first.</p>',
        ),
        dict(
            id="s03",
            dom="note-3",
            probe="contrast",
            severities=["CONSIDER"],
            views=["*"],
            html='<p id="note-3" style="margin:0;padding:4px;color:#6b6b6b;background:#ffffff">Older exports move to the archive folder.</p>',
        ),
        dict(
            id="s04",
            dom="sub-1",
            probe="headings",
            severities=["CONSIDER"],
            views=["*"],
            html='<h5 id="sub-1" style="margin:0">Retention detail</h5>',
        ),
        dict(
            id="s05",
            dom="sub-2",
            probe="headings",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<h4 id="sub-2" style="margin:0"></h4>',
        ),
        dict(
            id="s06",
            dom="act-1",
            probe="names",
            severities=["MUST-FIX"],
            views=["*"],
            html='<button type="button" id="act-1" style="width:32px;height:32px"><span aria-hidden="true">&#9881;</span></button>',
        ),
        dict(
            id="s07",
            dom="pic-1",
            probe="names",
            severities=["SHOULD-FIX"],
            views=["*"],
            html=f'<img id="pic-1" width="32" height="32" src="{PNG_FREE_GIF}">',
        ),
        dict(
            id="s08",
            dom="pic-2",
            probe="names",
            severities=["MUST-FIX"],
            views=["*"],
            html='<div role="img" id="pic-2" style="width:32px;height:32px;background:#2D5EA2"></div>',
        ),
    ],
    "copy-2.html": [
        dict(
            id="s09",
            dom="note-9",
            probe="contrast",
            severities=["MUST-FIX"],
            views=["* dark"],
            head='<style>[data-theme="dark"] #note-9{color:#555555;background:#1a1a1a}</style>',
            html='<p id="note-9" style="margin:0;padding:4px">Export folders are listed per workspace.</p>',
        ),
        dict(
            id="s10",
            dom="tgt-1",
            probe="targets",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<div><button type="button" id="tgt-1" aria-label="Close" style="width:14px;height:14px;padding:0"></button>'
            '<button type="button" id="tgt-2" aria-label="Pin" style="width:18px;height:18px;padding:0"></button></div>',
        ),
        dict(
            id="s11", dom="tgt-2", probe="targets", severities=["SHOULD-FIX"], views=["*"], html=""
        ),
        dict(
            id="s12",
            dom="wide-1",
            probe="reflow",
            severities=["SHOULD-FIX", "CONSIDER"],
            views=["640px *", "320px *"],
            ignore=[dict(probe="reflow", element="body")],
            loose=True,  # the report's own blocks scroll sideways, so this one sits outside them
            html='<div id="wide-1" style="width:900px;height:20px;background:#d8dce8;color:#1a1a2e">Fixed-width status strip</div>',
        ),
        dict(
            id="s13",
            dom="clip-1",
            probe="reflow",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<div id="clip-1" style="width:120px;overflow:hidden;white-space:nowrap;border:1px solid #6b6b6b;color:#1a1a2e;background:#ffffff">Archived export retention schedule</div>',
        ),
        dict(
            id="s14",
            dom="btn-2",
            probe="focus",
            severities=["MUST-FIX"],
            views=["*"],
            html='<button type="button" id="btn-2" style="outline:none;min-width:48px;min-height:30px">Detail</button>',
        ),
        dict(
            id="s15",
            dom="btn-3",
            probe="focus",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<button type="button" id="btn-3" tabindex="3" style="min-width:48px;min-height:30px">Open</button>',
        ),
        dict(
            id="s16",
            dom="nav-2",
            probe="focus",
            severities=["SHOULD-FIX"],
            views=["*"],
            html='<a id="nav-2" href="#note-9" style="position:absolute;left:-3000px;color:#1a1a2e;background:#ffffff">Skip to notes</a>',
        ),
    ],
}


def die(msg):
    print(f"persona_review: {msg}", file=sys.stderr)
    sys.exit(2)


# ---- stage
def cmd_stage(a):
    serve = Path(a.serve)
    serve.mkdir(parents=True, exist_ok=True)
    for name in ("harness.html", "probes.js", "personas.json"):
        shutil.copy2(HERE / name, serve / name)
    for spec in a.report:
        src, _, name = spec.partition("=")
        if not Path(src).is_file():
            die(f"stage: report not found: {src}")
        name = name or Path(src).name
        if not name.endswith(".html"):  # http.server types by extension; a bare name downloads
            name += ".html"
        shutil.copy2(src, serve / name)
        print(f"staged {name}")


# ---- seed
def seed_html(original, page):
    anchor = original.find('id="grp-breakdowns"')
    tail = original.find("\n  </div>\n</details>", anchor)
    if anchor < 0 or tail < 0:
        die("seed: the Breakdowns group was not found; the report layout changed, update seed_html")
    seeds = SEEDS[page]
    body = "\n".join(s["html"] for s in seeds if s["html"] and not s.get("loose"))
    loose = "\n".join(s["html"] for s in seeds if s.get("loose"))
    out = (
        original[:tail]
        + f'\n<div class="block" id="addendum-1">\n{body}\n</div>\n{loose}'
        + original[tail:]
    )
    heads = "".join(s.get("head", "") for s in seeds)
    if heads:
        out = out.replace("</head>", heads + "\n</head>", 1)
    for s in seeds:
        if original.count(f'id="{s["dom"]}"') or out.count(f'id="{s["dom"]}"') != 1:
            die(f"seed: id {s['dom']} is not unique")
    return out


def cmd_seed(a):
    out = Path(a.out).resolve()
    man = Path(a.manifest).resolve()
    if out in man.parents or man.parent == out:
        die("seed: the manifest must not sit inside the folder the seat is given")
    original = Path(a.report).read_text(encoding="utf-8")
    out.mkdir(parents=True, exist_ok=True)
    man.parent.mkdir(parents=True, exist_ok=True)
    manifest = {"version": 1, "copies": {}}
    for page, seeds in SEEDS.items():
        (out / page).write_text(seed_html(original, page), encoding="utf-8")
        manifest["copies"][page] = [
            {k: v for k, v in s.items() if k not in ("html", "head", "loose")} for s in seeds
        ]
        print(f"wrote {page} with {len(seeds)} seeds")
    man.write_text(json.dumps(manifest, indent=1), encoding="utf-8")


# ---- merge
def load_findings(run_dir):
    found = []
    for p in sorted(Path(run_dir).glob("findings-*.json")):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
        except json.JSONDecodeError as e:
            die(f"{p.name} is not valid JSON ({e})")
        if not isinstance(data, list):
            die(f"{p.name} must hold a JSON list of findings")
        for f in data:
            f.setdefault("persona", p.stem.removeprefix("findings-"))
        found += data
    return found


def merge(findings):
    groups = {}
    for f in findings:
        k = (f.get("page", ""), f.get("probe", ""), f.get("element") or f.get("what", ""))
        g = groups.setdefault(k, dict(f, personas=[], views=[], measured_by_view=[]))
        if RANK.get(f.get("severity"), 3) < RANK.get(g.get("severity"), 3):
            g["severity"] = f["severity"]
        if f.get("confidence") != "sure":
            g["confidence"] = "may-be-mistaken"
        if f.get("screenshot") and not g.get("screenshot"):
            g["screenshot"] = f["screenshot"]
        for key, val in (("personas", f.get("persona")), ("views", f.get("view"))):
            if val and val not in g[key]:
                g[key].append(val)
        seen_at = f"{f.get('view', '')}: {f.get('measured', '')}"
        if seen_at not in g["measured_by_view"]:
            g["measured_by_view"].append(seen_at)
    return sorted(
        groups.values(),
        key=lambda g: (
            RANK.get(g.get("severity"), 3),
            g.get("confidence") != "sure",
            g.get("probe", ""),
            g.get("element", ""),
        ),
    )


def render_md(merged, title):
    counts = {t: sum(1 for g in merged if g.get("severity") == t) for t in RANK}
    lines = [
        f"# {title}",
        "",
        f"{datetime.date.today()}. " + ", ".join(f"{n} {t}" for t, n in counts.items()),
        "",
    ]
    for tag in RANK:
        items = [g for g in merged if g.get("severity") == tag]
        if not items:
            continue
        lines += [f"## {tag}", ""]
        for i, g in enumerate(items, 1):
            sure = "sure" if g.get("confidence") == "sure" else "may be mistaken"
            lines += [
                f"{i}. **{g.get('what', '')}** (`{g.get('probe', '')}`, {sure})",
                f"   - Expected: {g.get('expected', '')}",
                f"   - Page: `{g.get('page', '')}`, element `{g.get('element', '')}`"
                + (f', text "{g["text"]}"' if g.get("text") else ""),
                f"   - Measured: {'; '.join(g['measured_by_view'][:4])}",
                f"   - Seen by: {', '.join(g['personas'])} in {', '.join(g['views'][:4])}",
                f"   - Screenshot: {g.get('screenshot') or 'none'}",
                "",
            ]
    return "\n".join(lines)


def cmd_merge(a):
    merged = merge(load_findings(a.run_dir))
    out = Path(a.out or a.run_dir)
    (out / "findings.json").write_text(json.dumps(merged, indent=1), encoding="utf-8")
    (out / "findings.md").write_text(render_md(merged, a.title), encoding="utf-8")
    print(f"merged {len(merged)} findings into {out / 'findings.md'}")


# ---- score
def fkey(f):
    return f"{f.get('view', '')}|{f.get('probe', '')}|{f.get('element', '')}"


def on_seed(seed, f):
    return re.search(r"#" + re.escape(seed["dom"]) + r"(?![\w-])", f.get("element", "")) is not None


def view_ok(seed, f):
    return any(fnmatch.fnmatch(f.get("view", ""), p) for p in seed["views"])


def score_copy(page, seeds, findings, baseline):
    """found, missed, false alarms and the rest for one page; judgment findings are not scored."""
    probe_f = [f for f in findings if f.get("probe") in PROBES]
    rejected = [f for f in probe_f if f.get("page") != page]
    seen, mine = set(), []
    for f in probe_f:
        if f.get("page") == page and fkey(f) not in seen:
            seen.add(fkey(f))
            mine.append(f)
    found, wrong_view, sev_off = {}, [], []
    for s in seeds:
        hits = [f for f in mine if f.get("probe") == s["probe"] and on_seed(s, f)]
        good = [f for f in hits if view_ok(s, f)]
        if good:
            found[s["id"]] = good
            if not any(f.get("severity") in s["severities"] for f in good):
                sev_off.append(s["id"])
        elif hits:
            wrong_view.append(s["id"])
    credited = {id(f) for fs in found.values() for f in fs}
    false_alarms, base_real, ignored = [], [], []
    for f in mine:
        if id(f) in credited or any(
            s["id"] in wrong_view and f.get("probe") == s["probe"] and on_seed(s, f) for s in seeds
        ):
            continue  # credited, or the seed's own probe seen in a view the seed does not belong to
        if any(on_seed(s, f) for s in seeds):
            ignored.append(f)
            continue
        if any(
            f.get("probe") == i["probe"] and f.get("element") == i["element"]
            for s in seeds
            for i in s.get("ignore", [])
        ):
            ignored.append(f)
            continue
        verdict = baseline_verdict(baseline, f)
        if verdict == "real":
            base_real.append(f)
        else:
            false_alarms.append(dict(f, known_artefact=verdict == "probe-false"))
    return dict(
        found=sorted(found),
        missed=sorted(s["id"] for s in seeds if s["id"] not in found),
        false_alarms=[(fkey(f), f["known_artefact"]) for f in false_alarms],
        baseline_real=len(base_real),
        ignored=len(ignored),
        rejected=len(rejected),
        wrong_view=wrong_view,
        severity_mismatch=sev_off,
        keys={fkey(f) for f in mine},
    )


def load_baseline(path):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    return {e["key"]: e["verdict"] for e in data["entries"]}


def baseline_verdict(baseline, f):
    """Exact key first, then entries whose view and element are `*` globs (one entry per class)."""
    if fkey(f) in baseline:
        return baseline[fkey(f)]
    for key, verdict in baseline.items():
        view, probe, element = key.split("|", 2)
        if (
            probe == f.get("probe")
            and fnmatch.fnmatchcase(f.get("view", ""), view)
            and fnmatch.fnmatchcase(f.get("element", ""), element)
        ):
            return verdict
    return None


def cmd_score(a):
    seeds = json.loads(Path(a.manifest).read_text(encoding="utf-8"))["copies"][a.page]
    baseline = load_baseline(a.baseline)
    results = [score_copy(a.page, seeds, load_findings(d), baseline) for d in a.run_dir]
    for i, r in enumerate(results, 1):
        print(
            f"run {i} on {a.page}: found {len(r['found'])}/{len(seeds)}, missed {r['missed']}, "
            f"false alarms {len(r['false_alarms'])} ({sum(1 for _, k in r['false_alarms'] if k)} known probe artefacts), "
            f"baseline-real {r['baseline_real']}, ignored {r['ignored']}, rejected {r['rejected']}, "
            f"wrong view {r['wrong_view']}, severity mismatch {r['severity_mismatch']}"
        )
        for k, art in r["false_alarms"]:
            print(f"    false alarm: {k}{'  [known probe artefact]' if art else ''}")
    if len(results) == 2:
        x, y = results
        union = x["keys"] | y["keys"]
        print(
            f"agreement: key-set overlap {len(x['keys'] & y['keys'])}/{len(union)} = "
            f"{(len(x['keys'] & y['keys']) / len(union)) if union else 1:.2f}"
        )
        for s in seeds:
            n = (s["id"] in x["found"]) + (s["id"] in y["found"])
            print(f"    {s['id']} {s['probe']:9} {n}/2")


# ---- selftest
def selftest():
    seed_a = dict(id="s01", dom="note-1", probe="contrast", severities=["MUST-FIX"], views=["*"])
    seed_d = dict(
        id="s02", dom="note-9", probe="contrast", severities=["MUST-FIX"], views=["* dark"]
    )
    seed_i = dict(
        id="s03",
        dom="tgt-1",
        probe="targets",
        severities=["SHOULD-FIX"],
        views=["*"],
        ignore=[dict(probe="reflow", element="body")],
    )
    seeds = [seed_a, seed_d, seed_i]

    def fd(probe, element, view="1280px light", page="copy-1.html", sev="MUST-FIX"):
        return dict(probe=probe, element=element, view=view, page=page, severity=sev)

    base = {
        "1280px light|contrast|p.old": "real",
        "1280px light|contrast|p.odd": "probe-false",
        "*light|contrast|ul#list > li:nth-of-type(*)": "real",
    }
    fs = [
        fd("contrast", "div#addendum-1 > p#note-1"),  # exact key on a seed: found
        fd("contrast", "div#addendum-1 > p#note-1"),  # duplicate key: counted once
        fd("names", "div#addendum-1 > p#note-1"),  # other probe on a seeded element: ignored
        fd("contrast", "p.old"),  # baseline real: neither
        fd("contrast", "ul#list > li:nth-of-type(7)", view="640px light"),  # glob entry: neither
        fd(
            "contrast", "ul#list > li:nth-of-type(7)", view="1280px dark"
        ),  # glob misses dark: alarm
        fd("contrast", "p.odd"),  # baseline probe-false: false alarm
        fd("contrast", "p.novel"),  # novel: false alarm
        dict(probe="judgment", what="figure has no unit", page="copy-1.html"),  # judgment: unscored
        fd("contrast", "p#note-1", page="other.html"),  # wrong page: rejected
        fd("contrast", "p#note-9", view="1280px light"),  # dark-only seed seen in light: wrong view
        fd("targets", "div > button#tgt-1", sev="SHOULD-FIX"),
        fd("reflow", "body", view="640px light"),  # ignored by the seed's ignore list
    ]
    r = score_copy("copy-1.html", seeds, fs, base)
    assert r["found"] == ["s01", "s03"], r
    assert r["missed"] == ["s02"], r
    assert sorted(k for k, _ in r["false_alarms"]) == [
        "1280px dark|contrast|ul#list > li:nth-of-type(7)",
        "1280px light|contrast|p.novel",
        "1280px light|contrast|p.odd",
    ], r
    assert [art for k, art in r["false_alarms"] if k.endswith("p.odd")] == [True], r
    assert r["baseline_real"] == 2 and r["rejected"] == 1 and r["wrong_view"] == ["s02"], r
    assert r["ignored"] == 2 and r["severity_mismatch"] == [], r
    # a paraphrased element is a miss, not a find
    assert score_copy("copy-1.html", [seed_a], [fd("contrast", "the low contrast note")], {})[
        "missed"
    ] == ["s01"]
    # dark-only seed seen in dark is found; severity off is reported, still found
    r2 = score_copy(
        "copy-1.html",
        [seed_d],
        [fd("contrast", "p#note-9", view="1280px dark", sev="CONSIDER")],
        {},
    )
    assert r2["found"] == ["s02"] and r2["severity_mismatch"] == ["s02"], r2
    # a prefix of an id is not the id
    assert score_copy("copy-1.html", [seed_a], [fd("contrast", "p#note-10")], {})["missed"] == [
        "s01"
    ]
    # merge: one entry per (page, probe, element), MUST-FIX first, severity raised, unsure wins
    m = merge(
        [
            dict(
                fd("contrast", "a", sev="SHOULD-FIX"),
                persona="p1",
                confidence="sure",
                measured="3.9:1",
            ),
            dict(
                fd("contrast", "a", sev="MUST-FIX"),
                persona="p2",
                confidence="may-be-mistaken",
                measured="2.8:1",
            ),
            dict(fd("names", "b", sev="CONSIDER"), persona="p1", confidence="sure"),
        ]
    )
    assert [g["element"] for g in m] == ["a", "b"] and m[0]["severity"] == "MUST-FIX", m
    assert m[0]["personas"] == ["p1", "p2"] and m[0]["confidence"] == "may-be-mistaken", m
    # seeding: every seed id appears once, all six probes are covered, sixteen seeds
    all_seeds = [s for ss in SEEDS.values() for s in ss]
    assert len(all_seeds) == 16 and {s["probe"] for s in all_seeds} == set(PROBES)
    page = '<html><head></head><body><details id="grp-breakdowns">\n  <div class="group-body">\n<div class="block">x</div>\n  </div>\n</details></body></html>'
    for name in SEEDS:
        out = seed_html(page, name)
        for s in SEEDS[name]:
            assert out.count(f'id="{s["dom"]}"') == 1, (name, s["id"])
        assert out.index('id="addendum-1"') > out.index('class="block">x') and "</head>" in out
    print("selftest passed")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("stage", help="copy the harness, probes and reports into the served folder")
    s.add_argument("--serve", required=True)
    s.add_argument("report", nargs="+", help="PATH or PATH=NAME")
    s = sub.add_parser("seed", help="write the seeded copies and their manifest")
    s.add_argument("--report", required=True)
    s.add_argument("--out", required=True)
    s.add_argument("--manifest", required=True)
    s = sub.add_parser("merge", help="merge findings-*.json of one run into findings.md")
    s.add_argument("run_dir")
    s.add_argument("--out")
    s.add_argument("--title", default="HTML persona review")
    s = sub.add_parser("score", help="score one or two runs on a seeded copy")
    s.add_argument("--manifest", required=True)
    s.add_argument("--baseline", required=True)
    s.add_argument("--page", required=True)
    s.add_argument("run_dir", nargs="+")
    sub.add_parser("selftest")
    a = p.parse_args()
    {
        "stage": cmd_stage,
        "seed": cmd_seed,
        "merge": cmd_merge,
        "score": cmd_score,
        "selftest": lambda _: selftest(),
    }[a.cmd](a)


if __name__ == "__main__":
    main()
