"""Snapshot the shape of what users depend on, and diff two snapshots.

extract: read one built-and-generated checkout into a small JSON file.
diff:    print what changed between two such files; exit 1 when anything did.
Stdlib only. Run with `python3 -I`.
"""

import argparse
import difflib
import json
import re
import subprocess
import sys
import zipfile
from html.parser import HTMLParser
from pathlib import Path
from xml.etree import ElementTree

# shortcut: column-A labels are kept only for sheets this short; a longer sheet is fixture
# rows, not labels. Raise it if a summary sheet outgrows it.
LABEL_ROW_LIMIT = 60
HEADER_SCAN_ROWS = 10
CLI_TIMEOUT_S = 30
CLI_DEPTH_LIMIT = 3
CATALOG_SHOWN = 30
HELP_LINES_SHOWN = 40
WORKBOOK_REMINDER = "Workbook layout changed: the CHANGELOG needs a Changed bullet."
CONFIG_REMINDER = "A config key must be read by the app and documented."


class SnapshotError(Exception):
    """A step of the extraction could not produce its section."""


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def _text(node: ElementTree.Element) -> str:
    return "".join(t.text or "" for t in node.iter() if _local(t.tag) == "t")


_STAMP = re.compile(r"\d{4}-\d\d-\d\d[T ][\d:]+Z?")


def _col(ref: str) -> str:
    return re.sub(r"\d", "", ref)


def _cell_rows(sheet: ElementTree.Element, shared: list[str]) -> list[dict[str, str]]:
    """Each row as {column letter: string}; numbers and blanks are left out."""
    rows: list[dict[str, str]] = []
    for row in (n for n in sheet.iter() if _local(n.tag) == "row"):
        cells: dict[str, str] = {}
        for c in (n for n in row if _local(n.tag) == "c"):
            kind = c.get("t")
            value = ""
            if kind == "inlineStr":
                value = _text(c)
            elif kind in ("s", "str"):
                v = next((n.text or "" for n in c if _local(n.tag) == "v"), "")
                value = shared[int(v)] if kind == "s" and v else v
            if value.strip():
                # a run timestamp in a label is not a layout change
                cells[_col(c.get("r", ""))] = _STAMP.sub("<time>", value.strip())
        rows.append(cells)
    return rows


def _sheet_part(path: Path) -> list[tuple[str, ElementTree.Element, list[str]]]:
    with zipfile.ZipFile(path) as z:
        names = set(z.namelist())
        shared: list[str] = []
        if "xl/sharedStrings.xml" in names:
            root = ElementTree.fromstring(z.read("xl/sharedStrings.xml"))
            shared = [_text(si) for si in root if _local(si.tag) == "si"]
        rels = ElementTree.fromstring(z.read("xl/_rels/workbook.xml.rels"))
        target = {r.get("Id", ""): r.get("Target", "") for r in rels}
        book = ElementTree.fromstring(z.read("xl/workbook.xml"))
        out = []
        for s in (n for n in book.iter() if _local(n.tag) == "sheet"):
            rid = next((v for k, v in s.attrib.items() if _local(k) == "id"), "")
            part = target[rid].lstrip("/")
            part = part if part.startswith("xl/") else f"xl/{part}"
            out.append(
                (s.get("name", ""), ElementTree.fromstring(z.read(part)), shared)
            )
        return out


def read_workbook(path: Path) -> list[dict[str, object]]:
    sheets: list[dict[str, object]] = []
    for name, tree, shared in _sheet_part(path):
        rows = _cell_rows(tree, shared)
        scan = rows[:HEADER_SCAN_ROWS]
        # max keeps the first of equals
        header: dict[str, str] = max(scan, key=lambda r: len(r), default={})
        columns = sorted(header, key=lambda c: (len(c), c))
        item: dict[str, object] = {"name": name, "header": [header[k] for k in columns]}
        if len(rows) <= LABEL_ROW_LIMIT:
            item["labels"] = [r["A"] for r in rows if "A" in r]
        sheets.append(item)
    return sheets


class _Headings(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.found: list[list[str]] = []
        self._open: str | None = None
        self._buf: list[str] = []

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag in ("h1", "h2", "h3"):
            self._open, self._buf = tag, []

    def handle_data(self, data: str) -> None:
        if self._open:
            self._buf.append(data)

    def handle_endtag(self, tag: str) -> None:
        if tag == self._open:
            self.found.append([tag, " ".join("".join(self._buf).split())])
            self._open = None


def read_headings(path: Path) -> list[list[str]]:
    parser = _Headings()
    parser.feed(path.read_text(encoding="utf-8"))
    return parser.found


def _run_help(binary: Path, args: list[str], env: dict[str, str]) -> str:
    cmd = [str(binary), "help", *args]
    try:
        done = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=CLI_TIMEOUT_S,
            env=env,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise SnapshotError(
            f"{' '.join(cmd)} timed out after {CLI_TIMEOUT_S}s"
        ) from exc
    if done.returncode != 0:
        raise SnapshotError(
            f"{' '.join(cmd)} exited {done.returncode}: {done.stderr[:200]}"
        )
    return done.stdout


def _subcommands(help_text: str) -> list[str]:
    names: list[str] = []
    inside = False
    for line in help_text.splitlines():
        if line.startswith("SUBCOMMANDS:"):
            inside = True
        elif inside and not line.strip():
            break
        elif inside and (m := re.match(r"  (\S+)\s{2,}\S", line)):
            names.append(m.group(1))
    return names


def read_cli(binary: Path, env: dict[str, str]) -> dict[str, str]:
    out: dict[str, str] = {}

    def walk(path: list[str]) -> None:
        text = _run_help(binary, path, env)
        out[" ".join(path) or "(root)"] = text.rstrip()
        if len(path) < CLI_DEPTH_LIMIT:
            for sub in _subcommands(text):
                walk([*path, sub])

    walk([])
    return out


def read_config_keys(text: str) -> list[str]:
    """Dotted key paths; list items add `[]`. Comments and values are skipped."""
    stack: list[tuple[int, str]] = []
    paths: list[str] = []
    for raw in text.splitlines():
        m = re.match(r"^(\s*)((?:-\s+)*)([A-Za-z0-9_.-]+):(?:\s|$)", raw)
        if not m:
            continue
        dash = len(m.group(1))
        indent = dash + len(m.group(2))
        while stack and stack[-1][0] >= (dash if m.group(2) else indent):
            stack.pop()
        if m.group(2):
            stack.append((dash, "[]"))
        while stack and stack[-1][0] >= indent and stack[-1][1] != "[]":
            stack.pop()
        name = m.group(3)
        paths.append(".".join([n for _, n in stack] + [name]).replace(".[]", "[]"))
        stack.append((indent, name))
    return sorted(set(paths))


def extract(args: argparse.Namespace) -> int:
    ws = Path(args.workspace)
    gen = ws / "Generated Reports"
    book = next(iter(sorted(gen.glob("*.xlsx"))), None)
    page = next(iter(sorted(gen.glob("*.html"))), None)
    if book is None or page is None:
        raise SnapshotError(f"no .xlsx and .html in {gen}")
    repo = Path(args.repo)
    env = {"PATH": "/usr/bin:/bin", "JRC_WORKSPACES_ROOT": str(ws.parent)}
    catalog = json.loads(
        (repo / "app/Localization/Localizable.xcstrings").read_text("utf-8")
    )
    snap = {
        "workbook": read_workbook(book),
        "html": read_headings(page),
        "cli": read_cli(Path(args.binary), env),
        "config": read_config_keys((repo / "config.example.yaml").read_text("utf-8")),
        "catalog": sorted(catalog["strings"]),
    }
    Path(args.out).write_text(
        json.dumps(snap, indent=1, sort_keys=True) + "\n", "utf-8"
    )
    return 0


def _set_diff(base: list[str], head: list[str]) -> tuple[list[str], list[str]]:
    return sorted(set(head) - set(base)), sorted(set(base) - set(head))


def _moved(base: list[str], head: list[str]) -> list[str]:
    """Names in both lists whose position among the shared names differs."""
    common = set(base) & set(head)
    b = [x for x in base if x in common]
    h = [x for x in head if x in common]
    return [x for x in b if b.index(x) != h.index(x)]


def _show(label: str, items: list[str], limit: int | None = None) -> list[str]:
    if not items:
        return []
    shown = items if limit is None else items[:limit]
    more = f" (+{len(items) - len(shown)} more)" if len(shown) < len(items) else ""
    return [f"  {label} ({len(items)}): {'; '.join(shown)}{more}"]


def diff_workbook(base: list[dict], head: list[dict]) -> list[str]:
    bn = [s["name"] for s in base]
    hn = [s["name"] for s in head]
    added, removed = _set_diff(bn, hn)
    lines = _show("sheets added", added) + _show("sheets removed", removed)
    lines += _show("sheets reordered", _moved(bn, hn))
    bmap = {s["name"]: s for s in base}
    for sheet in head:
        old = bmap.get(sheet["name"])
        if old is None:
            continue
        add, rem = _set_diff(old["header"], sheet["header"])
        part = _show("columns added", add) + _show("columns removed", rem)
        part += _show("columns moved", _moved(old["header"], sheet["header"]))
        if "labels" in old and "labels" in sheet:
            add, rem = _set_diff(old["labels"], sheet["labels"])
            part += _show("column A labels added", add) + _show(
                "column A labels removed", rem
            )
        if part:
            lines += [f" sheet {sheet['name']!r}:", *part]
    return lines


def diff_cli(base: dict[str, str], head: dict[str, str]) -> list[str]:
    lines: list[str] = []
    for cmd in sorted(set(base) | set(head)):
        a = base.get(cmd, "").splitlines()
        b = head.get(cmd, "").splitlines()
        if a == b:
            continue
        if cmd not in base or cmd not in head:
            lines.append(f"  {cmd}: {'added' if cmd in head else 'removed'}")
            continue
        body = list(difflib.unified_diff(a, b, "base", "head", n=0, lineterm=""))[2:]
        shown = [x for x in body if not x.startswith("@@")]
        lines.append(f"  {cmd}:")
        lines += [f"    {x}" for x in shown[:HELP_LINES_SHOWN]]
        if len(shown) > HELP_LINES_SHOWN:
            lines.append(f"    ... {len(shown) - HELP_LINES_SHOWN} more lines")
    return lines


def diff_snapshots(base: dict, head: dict) -> tuple[list[str], int]:
    out: list[str] = []
    changed = 0

    def section(title: str, lines: list[str], reminder: str | None = None) -> None:
        nonlocal changed
        out.append(f"== {title}")
        if lines:
            changed += 1
            out.extend(lines)
            if reminder:
                out.append(f"  {reminder}")
        else:
            out.append("  no differences")

    section(
        "workbook", diff_workbook(base["workbook"], head["workbook"]), WORKBOOK_REMINDER
    )
    hb = [f"{t}: {s}" for t, s in base["html"]]
    hh = [f"{t}: {s}" for t, s in head["html"]]
    add, rem = _set_diff(hb, hh)
    section("html headings", _show("added", add) + _show("removed", rem))
    section("cli help", diff_cli(base["cli"], head["cli"]))
    add, rem = _set_diff(base["config"], head["config"])
    section("config keys", _show("added", add) + _show("removed", rem), CONFIG_REMINDER)
    add, rem = _set_diff(base["catalog"], head["catalog"])
    cat = _show("keys added", add, CATALOG_SHOWN) + _show(
        "keys removed", rem, CATALOG_SHOWN
    )
    section("string catalog", cat)
    out.append(
        f"format-diff: {changed} of 5 sections differ"
        if changed
        else "format-diff: no differences"
    )
    return out, changed


def diff(args: argparse.Namespace) -> int:
    base = json.loads(Path(args.base).read_text("utf-8"))
    head = json.loads(Path(args.head).read_text("utf-8"))
    lines, changed = diff_snapshots(base, head)
    print("\n".join(lines))
    return 1 if changed else 0


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    sub = ap.add_subparsers(dest="cmd", required=True)
    ex = sub.add_parser("extract")
    for flag in ("repo", "workspace", "binary", "out"):
        ex.add_argument(f"--{flag}", required=True)
    ex.set_defaults(fn=extract)
    df = sub.add_parser("diff")
    df.add_argument("base")
    df.add_argument("head")
    df.set_defaults(fn=diff)
    args = ap.parse_args(argv)
    try:
        return args.fn(args)
    except (SnapshotError, OSError, KeyError, ValueError, zipfile.BadZipFile) as exc:
        print(
            f"format_snapshot {args.cmd}: {type(exc).__name__}: {exc}", file=sys.stderr
        )
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
