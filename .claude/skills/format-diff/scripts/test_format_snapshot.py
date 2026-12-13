"""Self-check for format_snapshot.py. Run: python3 -m pytest -q test_format_snapshot.py"""

import json
import tempfile
import zipfile
from pathlib import Path

import format_snapshot as fs
import pytest

NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
SHEET = f"""<worksheet xmlns="{NS}"><sheetData>
<row r="1"><c r="A1" t="inlineStr"><is><t>Title</t></is></c></row>
<row r="2"><c r="A2" t="s"><v>0</v></c><c r="B2" t="s"><v>1</v></c><c r="C2"><v>5</v></c></row>
<row r="3"><c r="A3" t="inlineStr"><is><r><t>Rich </t></r><r><t>label</t></r></is></c></row>
</sheetData></worksheet>"""
BOOK = f"""<workbook xmlns="{NS}"
 xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
<sheets><sheet name="Overview" sheetId="1" r:id="rId1"/></sheets></workbook>"""
RELS = """<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>"""
SHARED = f'<sst xmlns="{NS}"><si><t>Name</t></si><si><t>Count</t></si></sst>'


def make_xlsx(d: Path, sheet: str = SHEET) -> Path:
    path = d / "r.xlsx"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("xl/workbook.xml", BOOK)
        z.writestr("xl/_rels/workbook.xml.rels", RELS)
        z.writestr("xl/sharedStrings.xml", SHARED)
        z.writestr("xl/worksheets/sheet1.xml", sheet)
    return path


def test_workbook_header_and_labels() -> None:
    with tempfile.TemporaryDirectory() as d:
        sheets = fs.read_workbook(make_xlsx(Path(d)))
    assert sheets == [
        {
            "name": "Overview",
            "header": ["Name", "Count"],
            "labels": ["Title", "Name", "Rich label"],
        }
    ]


def test_long_sheet_drops_labels() -> None:
    rows = "".join(
        f'<row r="{i}"><c r="A{i}" t="inlineStr"><is><t>d{i}</t></is></c></row>'
        for i in range(70)
    )
    sheet = f'<worksheet xmlns="{NS}"><sheetData>{rows}</sheetData></worksheet>'
    with tempfile.TemporaryDirectory() as d:
        (only,) = fs.read_workbook(make_xlsx(Path(d), sheet))
    assert "labels" not in only


def test_headings_nested_and_ordered() -> None:
    with tempfile.TemporaryDirectory() as d:
        p = Path(d) / "r.html"
        p.write_text(
            "<h1>A <span>b</span></h1><p>x</p><h3> C </h3><h4>no</h4>", "utf-8"
        )
        assert fs.read_headings(p) == [["h1", "A b"], ["h3", "C"]]


def test_subcommands_parse() -> None:
    text = "SUBCOMMANDS:\n  generate   Make it.\n  collect    Get\n             more.\n\n  See"
    assert fs._subcommands(text) == ["generate", "collect"]


def test_config_keys_with_lists_and_comments() -> None:
    text = (
        "# top: not a key\nagents:\n  - name: x\n    column: y\n  - name: z\n"
        "jamf_cli:\n  profile: ''  # note: here\n  budget:\n    minutes: 5\nlist: []\n"
    )
    assert fs.read_config_keys(text) == [
        "agents",
        "agents[].column",
        "agents[].name",
        "jamf_cli",
        "jamf_cli.budget",
        "jamf_cli.budget.minutes",
        "jamf_cli.profile",
        "list",
    ]


def snap(**over: object) -> dict:
    base: dict = {
        "workbook": [
            {"name": "A", "header": ["x", "y", "z"], "labels": ["l1"]},
            {"name": "B", "header": []},
        ],
        "html": [["h1", "T"]],
        "cli": {"(root)": "usage\nopt a", "generate": "g"},
        "config": ["a", "b"],
        "catalog": ["k1"],
    }
    base.update(over)
    return base


def test_identical_snapshots_have_no_differences() -> None:
    lines, changed = fs.diff_snapshots(snap(), snap())
    assert changed == 0
    assert lines[-1] == "format-diff: no differences"


def test_workbook_changes_and_reminder() -> None:
    head = snap(
        workbook=[
            {"name": "B", "header": []},
            {"name": "A", "header": ["z", "x", "w"], "labels": ["l2"]},
            {"name": "C", "header": []},
        ]
    )
    lines, changed = fs.diff_snapshots(snap(), head)
    text = "\n".join(lines)
    assert changed == 1
    assert "sheets added (1): C" in text
    assert "sheets reordered (2)" in text
    assert "columns added (1): w" in text and "columns removed (1): y" in text
    assert "columns moved (2): x; z" in text
    assert "column A labels added (1): l2" in text
    assert fs.WORKBOOK_REMINDER in text
    assert fs.CONFIG_REMINDER not in text


def test_cli_config_catalog_and_cap() -> None:
    keys = [f"k{i:03d}" for i in range(40)]
    head = snap(
        cli={"(root)": "usage\nopt b", "generate": "g"},
        config=["a", "c"],
        catalog=["k1", *keys],
    )
    text = "\n".join(fs.diff_snapshots(snap(), head)[0])
    assert "-opt a" in text and "+opt b" in text
    assert "added (1): c" in text and fs.CONFIG_REMINDER in text
    assert "keys added (40)" in text and "(+10 more)" in text


def test_diff_exit_codes_and_extract_failure(
    capsys: pytest.CaptureFixture[str],
) -> None:
    with tempfile.TemporaryDirectory() as d:
        a, b = Path(d) / "a.json", Path(d) / "b.json"
        a.write_text(json.dumps(snap()), "utf-8")
        b.write_text(json.dumps(snap()), "utf-8")
        assert fs.main(["diff", str(a), str(b)]) == 0
        b.write_text(json.dumps(snap(config=["a"])), "utf-8")
        assert fs.main(["diff", str(a), str(b)]) == 1
        argv = [
            "extract",
            "--repo",
            d,
            "--workspace",
            d,
            "--binary",
            "x",
            "--out",
            f"{d}/o.json",
        ]
        assert fs.main(argv) == 2
    assert "no .xlsx and .html" in capsys.readouterr().err


def test_run_timestamp_in_a_label_is_masked() -> None:
    sheet = SHEET.replace("Title", "Generated: 2026-12-13T16:43:06Z")
    with tempfile.TemporaryDirectory() as d:
        (only,) = fs.read_workbook(make_xlsx(Path(d), sheet))
    assert only.get("labels") == ["Generated: <time>", "Name", "Rich label"]
