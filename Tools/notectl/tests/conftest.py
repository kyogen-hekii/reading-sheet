import json
import shutil
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
PACKAGES = REPO / "Packages"
BOOKS = PACKAGES / "RKBooks/Tests/RKBooksTests/Fixtures"
TYPESET = PACKAGES / "RKTypeset/Tests/RKTypesetTests/Fixtures"
INVENTORY = PACKAGES / "RKTypeset/Sources/RKBible/Inventory/patterns"
FLOWS = PACKAGES / "RSFlow/Sources/RSFlow/Seeds"


@pytest.fixture(autouse=True)
def isolated(tmp_path, monkeypatch):
    """使う人の設定と Vault に触れない。"""
    monkeypatch.setenv("NOTECTL_CONFIG", str(tmp_path / "config.json"))
    monkeypatch.delenv("NOTECTL_VAULT", raising=False)


@pytest.fixture
def delivery(tmp_path):
    folder = tmp_path / "books" / "b0042"
    shutil.copytree(BOOKS / "b0042", folder)
    return folder


def load(path):
    return json.loads(Path(path).read_text("utf-8"))


# --- 試験用の Vault

IPAD = "ipad-3fa1c2d0"
EID = "e-20261231-101530-ch03-q7m2"


def ipad_ops(bodies, session="20261230T091203-k3x9", start=0, device=IPAD, lap=1):
    """iPad が書いたことにする op。1 件ずつ別の行為にする。"""
    for n, body in enumerate(bodies, 1):
        head = {"v": 1, "id": f"{device}.{session}.{n}", "hlc": f"2026-12-30T00:{15 + (start + n) // 60:02d}:{(start + n) % 60:02d}.000Z~0000~{device}"}
        if body["op"] not in ("undo", "redo"):
            head["grp"] = f"{device}.{session}.g{n}"
        yield head | ({"lap": lap} if body["op"] != "lap.start" else {}) | body


def write_ops(sheet, ops, name="20261230T091203-k3x9", device=IPAD):
    path = sheet / "ops" / device / f"{name}.jsonl"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(op, ensure_ascii=False) + "\n" for op in ops), "utf-8")
    return path


@pytest.fixture
def vault(tmp_path, delivery, monkeypatch):
    """本 1 冊・シート 1 枚・型・運び方のある Vault。シートの r-ch03 には版があり、r-ch04 には無い。"""
    from notectl import ids

    root = tmp_path
    (root / "vault.json").write_text(json.dumps({"format": "rs-vault/1", "vault_id": "0b6c1d6e-1111-4222-8333-444455556666"}))
    shutil.copytree(INVENTORY, root / "_system/bible/patterns")
    for path in FLOWS.glob("*.json"):
        folder = root / "_system/flows/patterns" / load(path)["id"]
        (folder / "revisions").mkdir(parents=True)
        shutil.copy(path, folder / "flow.json")
        shutil.copy(path, folder / "revisions/1.json")
    shutil.copy(Path(__file__).parent / "vocab.json", root / "_system/flows/vocab.json")
    for name, rules in (("kumihan", "\n## 学んだ規則\n\n- 2027-01-02 図は大きめに（cs-20270102-0003）\n\n## 付録\n\n本文\n"), ("akapen", "")):
        folder = root / "_system/skills" / name
        folder.mkdir(parents=True)
        (folder / "SKILL.md").write_text(f"# {name}\n\n目的\n{rules}", "utf-8")

    sheet = root / "library" / "気体と溶液の基礎 [b0042].sheet"
    sheet.mkdir(parents=True)
    (sheet / "sheet.json").write_text(json.dumps({
        "format": "rs-sheet/1", "min_reader": "rs-sheet/1", "sheet_id": ids.sheet_id("b0042"), "book_id": "b0042",
        "created_at": "2026-12-30T09:12:03+09:00", "created_by": IPAD,
        "geometry": {"unit": "pt", "width": 595, "margin": 28, "page_height": 842}, "title": "気体と溶液の基礎"}, ensure_ascii=False), "utf-8")
    edition = sheet / "editions" / EID
    edition.mkdir(parents=True)
    document = load(TYPESET / "all20.print.json") | {"eid": EID, "rid": "r-ch03"}
    (edition / "print.json").write_text(json.dumps(document, ensure_ascii=False), "utf-8")
    (edition / "edition.json").write_text(json.dumps({"format": "rs-edition/1", "eid": EID, "rid": "r-ch03", "lap": 1}), "utf-8")
    write_ops(sheet, ipad_ops([
        {"op": "lap.start", "lap": 1, "kind": "pass"},
        {"op": "region.add", "rid": "r-ch03", "kind": "chapter", "chapter_id": "ch03", "title": "蒸気圧", "order": "a0"},
        {"op": "region.add", "rid": "r-ch04", "kind": "chapter", "chapter_id": "ch04", "title": "溶解度", "order": "a1"},
        {"op": "ed.adopt", "rid": "r-ch03", "eid": EID},
        {"op": "flow.run.start", "run": "fr-1-lap-k3x9", "slot": "lap", "flow": "wf-20261229-0001", "rev": 1, "binding": "seed"},
    ]))
    monkeypatch.chdir(root)
    return root


@pytest.fixture
def sheet_path(vault):
    return next((vault / "library").glob("*.sheet"))


@pytest.fixture
def cli(vault, capsys):
    """コマンドを走らせて (終了コード, 標準出力, 標準エラー) を返す。"""
    from notectl.cli import main

    def run(*args):
        capsys.readouterr()
        code = main([str(a) for a in args])
        out = capsys.readouterr()
        return code, out.out, out.err

    return run


@pytest.fixture
def cli_json(cli):
    def run(*args):
        code, out, err = cli(*args, "--json")
        assert code == 0, err or out
        return json.loads(out)

    return run
