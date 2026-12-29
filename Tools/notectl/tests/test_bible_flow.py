import json

import pytest

from conftest import INVENTORY, load
from notectl import bible, flow
from notectl.vault import Vault

C06 = "pt-20261229-0c06"


def edit(path, change):
    value = load(path)
    change(value)
    path.write_text(json.dumps(value, ensure_ascii=False), "utf-8")


@pytest.fixture
def pattern(vault):
    return vault / "_system/bible/patterns" / C06


def errors(issues):
    return [i.path for i in issues if i.severity == "error"]


def test_inventory_is_accepted():
    """RKBible が受ける初期在庫 20 件を、こちらも受ける。"""
    folders = sorted(p for p in INVENTORY.iterdir() if p.is_dir())
    assert len(folders) == 20
    assert {p.name: errors(bible.load(p).issues) for p in folders} == {p.name: [] for p in folders}


@pytest.mark.parametrize("change, path", [
    (lambda p: p.update(elements=["E13"]), "elements"),
    (lambda p: p.update(rev=3), "changelog"),
    (lambda p: p.update(superseded_by=C06), "superseded_by"),
    (lambda p: p["origin"].update(page=4), "origin.uri"),
    (lambda p: p.update(status="withdrawn"), "status"),
    (lambda p: p["origin"].update(kind="sheet"), "origin.book_id"),
    (lambda p: p.pop("stats"), "stats"),
])
def test_pattern_problems(pattern, change, path):
    edit(pattern / "pattern.json", change)
    assert f"pattern.json {path}" in errors(bible.load(pattern).issues)


# C06 の骨格は cases → callout → cases（H1 p.3〜4 の印字の順）
@pytest.mark.parametrize("change, path", [
    (lambda s: s["blocks"][1].update(repeat="items"), "blocks[1].repeat"),
    (lambda s: s["blocks"][0].update(src=["kocr://b0042/b/1-1"]), "blocks[0].src"),
    (lambda s: s["blocks"][0]["items"][0].pop("cond_smd"), "blocks[0].items[0].cond_smd"),
    (lambda s: s.update(blocks=[]), "blocks"),
])
def test_skeleton_problems(pattern, change, path):
    edit(pattern / "skeleton.json", change)
    assert f"skeleton.json {path}" in errors(bible.load(pattern).issues)


def test_commit_makes_a_revision(cli, vault, pattern):
    """手で直す → commit で、版・理由・写し・一覧がそろう。"""
    # 写しの無い型は、まず今の版の写しを取る（在庫には写しが付いているので、外してから試す）
    (pattern / "revisions/1.json").unlink()
    code, out, _ = cli("patterns", "commit", C06, "--reason", "写し")
    assert code == 0 and "写しとして残した" in out
    first = load(pattern / "revisions/1.json")
    edit(pattern / "pattern.json", lambda p: p["when"]["lap_kinds"].append("pass"))
    edit(pattern / "pattern.json", lambda p: p["stats"].update(used=3))
    assert cli("patterns", "commit", C06, "--reason", "全周回で使う")[0] == 0
    p = load(pattern / "pattern.json")
    assert (p["rev"], p["changelog"][-1]["reason"], p["changelog"][-1]["by"], p["stats"]["used"]) == (2, "全周回で使う", "user", 3)
    assert load(pattern / "revisions/2.json") == {"pattern": p, "skeleton": load(pattern / "skeleton.json")}
    assert load(pattern / "revisions/1.json") == first and "pass" not in first["pattern"]["when"]["lap_kinds"]
    assert f"| {C06} |" in (vault / "_system/bible/INDEX.md").read_text("utf-8")
    assert f"〔型 {C06}「場合分け＋各ケースの右図」〕rev 2: 全周回で使う（user）" in (vault / "_system/bible/CHANGELOG.md").read_text("utf-8")
    # 使った回数だけが変わったのは、改訂ではない
    edit(pattern / "pattern.json", lambda p: p["stats"].update(used=4))
    assert "変わっていない" in cli("patterns", "commit", C06, "--reason", "x")[1]
    assert load(pattern / "pattern.json")["rev"] == 2


def test_commit_refuses_broken_patterns(cli, pattern):
    def files():
        return {p.relative_to(pattern): p.read_bytes() for p in pattern.rglob("*") if p.is_file()}

    edit(pattern / "skeleton.json", lambda s: s["blocks"][0].update(k="table"))
    before = files()
    code, _, err = cli("patterns", "commit", C06, "--reason", "x")
    assert code == 1 and "blocks[0].k" in err
    assert files() == before, "断ったら、版も写しも書かない"


def test_status(cli, pattern):
    # 出所の矩形などが無い候補は、使う型にできない
    edit(pattern / "pattern.json", lambda p: (p.update(status="candidate"), p["origin"].pop("registered_by", None)))
    code, _, err = cli("patterns", "status", C06, "active", "--reason", "使う")
    assert code == 1 and "origin.registered_by" in err

    def register(p):
        box = [40, 210, 610, 700]
        p["origin"] |= {"bbox": box, "doc_sha256": "0" * 64, "registered_at": "2026-12-29T10:02:11+09:00", "registered_by": "ipad-3fa1c2d0",
                        "uri": f"rs://origin/{p['origin']['doc']}#page={p['origin']['page']}&bbox=40,210,610,700"}
    edit(pattern / "pattern.json", register)
    assert cli("patterns", "status", C06, "active", "--reason", "使う")[0] == 0
    assert cli("patterns", "status", C06, "retired", "--reason", "後継へ", "--superseded-by", "pt-20261229-0c07")[0] == 0
    p = load(pattern / "pattern.json")
    assert (p["status"], p["superseded_by"], [c["reason"] for c in p["changelog"]][-2:]) == ("retired", "pt-20261229-0c07", ["使う", "後継へ"])
    assert errors(bible.load(pattern).issues) == [] and bible.load(pattern).issues == []


def test_skills(cli, vault):
    kumihan = vault / "_system/skills/kumihan/SKILL.md"
    assert cli("skills", "add-rule", "kumihan", "式は\n枠で囲む", "--case", "cs-20270104-0001")[0] == 0
    text = kumihan.read_text("utf-8")
    old, new, tail = text.index("図は大きめに"), text.index("式は 枠で囲む（cs-20270104-0001）\n\n## 付録"), text.index("## 付録")
    assert old < new < tail
    # 節の無いスキルには、節を作って足す
    assert cli("skills", "add-rule", "akapen", "波線は強調")[0] == 0
    assert "\n## 学んだ規則\n\n- 20" in (vault / "_system/skills/akapen/SKILL.md").read_text("utf-8")
    assert cli("skills", "check")[0] == 0
    # 理由はほかに記録が無いので、型の改訂で一覧を作り直しても残る
    assert cli("patterns", "index")[0] == 0
    log = (vault / "_system/bible/CHANGELOG.md").read_text("utf-8")
    assert log.count("〔スキル kumihan〕") == 1 and log.count("〔スキル akapen〕") == 1 and log.count("〔型 ") == 20
    assert cli("patterns", "index")[0] == 0 and (vault / "_system/bible/CHANGELOG.md").read_text("utf-8") == log


def test_changelog_keeps_lines_of_unreadable_patterns(cli, vault, pattern):
    cli("patterns", "index")
    (pattern / "pattern.json").write_text("{", "utf-8")
    assert cli("patterns", "index")[0] == 0
    assert f"〔型 {C06}" in (vault / "_system/bible/CHANGELOG.md").read_text("utf-8")
    assert "## 読めない型" in (vault / "_system/bible/INDEX.md").read_text("utf-8")


# --- 運び方


STEP = {"sid": "u-0007", "title": "章末に拾いを 3 つ選んで残す", "actor": "user", "on": {"event": "chapter.play.ended"},
        "do": [{"action": "checklist.show", "args": {"text": "拾いを 3 つ選んで残す"}}], "confirm": "auto", "repeat": "per_chapter",
        "origin": {"kind": "practice", "refs": []}}


def test_seeds_are_accepted(vault):
    v = Vault(vault)
    vocab = flow.load_vocab(v)
    assert vocab is not None
    folders = list((vault / "_system/flows/patterns").iterdir())
    assert len(folders) == 7 and [i for f in folders for i in flow.folder_issues(f, vocab)] == []


def patch(cli, vault, edits, *more):
    (vault / "edits.json").write_text(json.dumps(edits, ensure_ascii=False), "utf-8")
    return cli("flow", "patch", "b0042", "--file", vault / "edits.json", *more)


def test_flow_patch(cli, vault):
    edits = [{"edit": "insert", "after": "L3", "step": STEP}, {"edit": "set", "path": "params.after_chapter", "value": "continue"},
             {"edit": "disable", "sid": "L11"}]
    code, out, err = patch(cli, vault, edits, "--reason", "章末に絞りたい", "--json")
    assert code == 0, err
    op, = json.loads(out)
    assert {k: op[k] for k in ("op", "run", "edits", "via", "reason", "lap")} == {
        "op": "flow.run.patch", "run": "fr-1-lap-k3x9", "edits": edits, "via": "notectl", "reason": "章末に絞りたい", "lap": 1}
    assert op["patch_id"].startswith("fp-") and op["grp"]
    # 前の差し込みに重ねて確かめるので、同じ sid はもう足せない。足したステップは指せる
    code, _, err = patch(cli, vault, edits[:1])
    assert code == 1 and "同じ sid" in err
    assert patch(cli, vault, [{"edit": "move", "sid": "u-0007", "after": None}])[0] == 0
    assert "差し込み 2 件" in cli("flow", "runs", "b0042")[1]


@pytest.mark.parametrize("bad, path", [
    ([], "edits"),
    ([{"edit": "sparkle"}], "edits[0].edit"),
    ([{"edit": "disable", "sid": "L99"}], "edits[0].sid"),
    ([{"edit": "set", "path": "params.nothing", "value": 1}], "edits[0].path"),
    ([{"edit": "set", "path": "params.after_chapter", "value": 3}], "edits[0].value"),
    ([{"edit": "set", "sid": "L1", "path": "confirm", "value": "maybe"}], "steps[0].confirm"),
    ([{"edit": "insert", "step": STEP | {"sid": "L77"}}], "edits[0].step.sid"),
    ([{"edit": "insert", "step": STEP | {"confirm": "chip"}}], "steps[0].offer"),
    ([{"edit": "insert", "step": STEP | {"confirm": "none"}}], "steps[0].confirm"),
    ([{"edit": "insert", "step": STEP | {"do": [{"action": "checklist.show", "args": {"text": "$params.nothing"}}]}}], "$params.nothing"),
    ([{"edit": "insert", "step": STEP | {"on": {"event": "chapter.sparkled"}}}], "steps[0].on.event"),
    ([{"edit": "insert", "step": STEP | {"do": [{"action": "checklist.show"}]}}], "steps[0].do[0].args.text"),
])
def test_bad_patches_are_refused(cli, vault, bad, path):
    code, _, err = patch(cli, vault, bad)
    assert code == 1 and path in err
    assert "差し込み 0 件" in cli("flow", "runs", "b0042")[1]
