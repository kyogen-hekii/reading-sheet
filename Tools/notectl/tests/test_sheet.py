import json
import os
import struct
import zlib
from pathlib import Path

import pytest

from conftest import EID, IPAD, ipad_ops, load, write_ops
from notectl import ids, replay, vault as vaults
from notectl.jsonio import NotectlError
from notectl.sheet import Sheet, image_info


def png(width=400, height=200):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"\0" * (width + 1) * height)) + chunk(b"IEND", b""))


def snapshot(root):
    return {p: p.read_bytes() for p in root.rglob("*") if p.is_file()}


def only_object(sheet_path):
    objects = Sheet.open(sheet_path).state.objects
    assert len(objects) == 1
    return next(iter(objects.values()))


# --- 書き込み


def test_add_text_only_appends_its_own_log(cli_json, sheet_path):
    before = snapshot(sheet_path)
    op, = cli_json("add-text", "b0042", "**大事**な所", "--region", "ch04")
    after = snapshot(sheet_path)
    assert {p: after[p] for p in before} == before
    new, = set(after) - set(before)
    device, session, _ = op["id"].split(".")
    assert new.relative_to(sheet_path).as_posix() == f"ops/{device}/{session}.jsonl"
    assert device.startswith("win-") and op["hlc"].endswith("~" + device) and after[new].endswith(b"\n")
    assert (op["op"], op["kind"], op["rid"], op["lap"], op["size"]) == ("obj.add", "text", "r-ch04", 1, [260, 0])
    assert op["anchor"] == {"k": "region", "rid": "r-ch04", "band": "free", "x": 28, "y": 0.0}
    assert op["props"] == {"smd": "**大事**な所", "style": "note", "w": 260}
    # 2 つ目は下に、手前に置く。端末は同じ、セッションは別
    second, = cli_json("add-text", "b0042", "次", "--region", "ch04")
    assert second["anchor"]["y"] > 24 and second["z"] > op["z"] and second["hlc"] > op["hlc"]
    assert second["id"].split(".")[0] == device and second["id"].split(".")[1] != session


def test_quote_anchor_counts_displayed_scalars(cli, cli_json, sheet_path):
    sheet = Sheet.open(sheet_path)
    block = next(t for t in sheet.texts(EID) if "飽和蒸気圧" in t.text and t.kind == "lead")
    op, = cli_json("add-text", "b0042", "ここ", "--region", "r-ch03", "--block", block.bid, "--quote", "飽和蒸気圧", "--at", "0,11")
    a = op["anchor"]
    assert (a["k"], a["eid"], a["bid"], a["q"], a["dx"], a["dy"]) == ("text", EID, block.bid, "飽和蒸気圧", 0, 11)
    assert block.text[slice(*a["r"])] == "飽和蒸気圧"
    source = next(b["smd"] for s in load(sheet_path / f"editions/{EID}/print.json")["sections"] for b in s["blocks"] if b["bid"] == block.bid)
    assert source[slice(*a["r"])] != "飽和蒸気圧"  # 装飾の印を数えていない
    assert cli("validate", sheet_path)[0] == 0
    code, _, err = cli("add-text", "b0042", "x", "--region", "r-ch03", "--quote", "蒸気圧", "--at", "0,0")
    assert code == 1 and "--nth" in err


def test_wrong_range_is_reported(cli_json, cli, sheet_path):
    block = next(t for t in Sheet.open(sheet_path).texts(EID) if "飽和蒸気圧" in t.text)
    n = block.text.index("飽和蒸気圧")
    anchor = {"k": "text", "rid": "r-ch03", "eid": EID, "bid": block.bid, "r": [n + 1, n + 6], "q": "飽和蒸気圧", "dx": 0, "dy": 0}
    write_ops(sheet_path, ipad_ops([{"op": "obj.add", "oid": ids.new_uuid(), "kind": "text", "rid": "r-ch03", "anchor": anchor, "size": [1, 0],
                                     "z": "a0", "props": {}}], "s2", 30), "s2")
    code, out, _ = cli("validate", sheet_path)
    assert code == 0 and "anchor.r" in out


def test_qa_goes_right_after_its_target(cli_json, sheet_path):
    add, insert = cli_json("add-qa", "b0042", "--region", "ch03", "--after", "b2", "--q", "なぜ？",
                           "--a", "温度だけで決まる[^kocr://b0042/b/3-2]", "--model", "claude-opus-5-6")
    assert (insert["op"], insert["rid"], insert["eid"], insert["after"]) == ("ed.insert", "r-ch03", EID, "b2")
    assert insert["item"] == {"kind": "qa", "ref": add["oid"]} and insert["grp"] == add["grp"]
    p = add["props"]
    assert p["a"] == {"smd": "温度だけで決まる[^kocr://b0042/b/3-2]", "state": "done", "model": "claude-opus-5-6"}
    assert p["cites"] == ["kocr://b0042/b/3-2"]
    assert p["targets"] == [{"kind": "block", "ref": f"rs://sheet/{ids.sheet_id('b0042')}/r/r-ch03/b/b2?e={EID}"}]
    assert add["anchor"] == {"k": "block", "rid": "r-ch03", "eid": EID, "bid": "b2", "dx": 0, "dy": 0}


def test_qa_without_target(cli_json, sheet_path):
    texts = Sheet.open(sheet_path).texts(EID)
    _, insert = cli_json("add-qa", "b0042", "--region", "ch03", "--q", "q", "--a", "a")
    assert insert["after"] == [t.bid for t in texts if t.parent is None][-1]
    # 版が無ければ、自由領域に置く
    add, = cli_json("add-qa", "b0042", "--region", "ch04", "--q", "q", "--a", "a")
    assert add["anchor"]["band"] == "free" and add["props"]["targets"] == []


def test_insert_after_an_element_uses_its_block(cli_json, sheet_path):
    item = next(t for t in Sheet.open(sheet_path).texts(EID) if t.kind == "cases.items")
    add, insert = cli_json("add-text", "b0042", "x", "--region", "ch03", "--after", item.bid)
    assert (insert["after"], insert["item"]["kind"], add["anchor"]["bid"]) == (item.parent, "obj", item.bid)


def test_add_image(cli_json, vault, sheet_path):
    (vault / "a.png").write_bytes(png())
    asset, add = cli_json("add-image", "b0042", vault / "a.png", "--region", "ch04", "--origin", "screenshot")
    sha = asset["sha256"]
    assert (sheet_path / f"assets/{sha}.png").read_bytes() == png()
    assert (asset["ext"], asset["bytes"], asset["mime"]) == ("png", len(png()), "image/png")
    assert add["size"] == [200, 100] and add["props"] == {"asset": sha, "origin": {"kind": "screenshot"}}
    # 同じ画像をもう一度貼っても、アセットは 1 つ
    assert [op["op"] for op in cli_json("add-image", "b0042", vault / "a.png", "--region", "ch04")] == ["obj.add"]


def test_undo_and_redo(cli, cli_json, sheet_path):
    first, = cli_json("add-text", "b0042", "1", "--region", "ch04")
    cli_json("add-qa", "b0042", "--region", "ch03", "--after", "b2", "--q", "q", "--a", "a")
    op, = cli_json("undo", "b0042")
    assert op["op"] == "undo" and "lap" in op
    state = Sheet.open(sheet_path).state
    assert list(state.objects) == [first["oid"]] and state.region_inserts("r-ch03") == []
    cli_json("undo", "b0042")
    assert Sheet.open(sheet_path).state.objects == {}
    assert cli("undo", "b0042")[0] == 1
    cli_json("redo", "b0042", "--grp", first["grp"])
    assert only_object(sheet_path).oid == first["oid"]


def test_dry_run_writes_nothing(cli, vault, sheet_path):
    (vault / "a.png").write_bytes(png())
    before = snapshot(vault)
    assert cli("add-image", "b0042", vault / "a.png", "--region", "ch04", "--dry-run")[0] == 0
    assert snapshot(vault) == before


@pytest.mark.parametrize("change", ["op", "format"])
def test_newer_sheets_are_read_only(cli, sheet_path, change):
    if change == "op":
        write_ops(sheet_path, ipad_ops([{"op": "ink.sparkle", "sid": "x"}], "s2", 30), "s2")
    else:
        manifest = load(sheet_path / "sheet.json") | {"format": "rs-sheet/2", "min_reader": "rs-sheet/2"}
        (sheet_path / "sheet.json").write_text(json.dumps(manifest), "utf-8")
    before = snapshot(sheet_path)
    code, _, err = cli("add-text", "b0042", "x", "--region", "ch04")
    assert code == 1 and "読むだけ" in err and snapshot(sheet_path) == before
    assert cli("info", "b0042")[0] == 0


@pytest.mark.parametrize("args, reason", [
    (["--region", "ch09"], "リージョンが無い"), ([], "--region"), (["--region", "ch04", "--after", "b2"], "版が無い"),
    (["--region", "ch03", "--after", "b999"], "無いブロック"), (["--region", "ch03", "--quote", "蒸気圧"], "--at"),
    (["--region", "ch03", "--quote", "本文に無い語句", "--at", "0,0"], "本文に無い語"),
])
def test_bad_places_are_refused(cli, sheet_path, args, reason):
    before = snapshot(sheet_path)
    code, _, err = cli("add-text", "b0042", "x", *args)
    assert code == 1 and reason in err and snapshot(sheet_path) == before


# --- 再生


OID = "9d21aaaa-0000-4000-8000-000000000001"


def obj(oid=OID, **more):
    return {"op": "obj.add", "oid": oid, "kind": "text", "rid": "r-ch03", "anchor": {"k": "region", "rid": "r-ch03", "x": 0, "y": 0}, "size": [1, 1],
            "z": "a0", "props": {"smd": "元", "a": {"state": "queued"}}} | more


def test_replay_does_not_depend_on_arrival_order():
    ops = list(ipad_ops([
        obj(), {"op": "obj.set", "oid": OID, "set": {"props.a.state": "done", "props": {"smd": "新", "a": {}}}},
        {"op": "obj.set", "oid": OID, "set": {"props.smd": "最後", "props.smd.x": 1, "props.new.deep": 2}},
        {"op": "sheet.set", "path": "title", "value": "題"},
    ]))
    expected = {"smd": "最後", "a": {"state": "done"}, "new": {"deep": 2}}
    for order in (ops, ops[::-1], [ops[2], ops[0], ops[3], ops[1], ops[0]]):
        state = replay.replay(order)
        assert state.objects[OID].props == expected and state.fields == {"title": "題"}
    assert ops[1]["set"]["props"] == {"smd": "新", "a": {}}  # 読んだ op は変わらない


def test_undo_skips_only_that_group():
    ops = list(ipad_ops([obj(), {"op": "obj.set", "oid": OID, "set": {"props.smd": "2"}}, {"op": "obj.set", "oid": OID, "set": {"props.smd": "3"}}]))
    undo = {"v": 1, "id": "x.y.1", "hlc": "2026-12-30T01:00:00.000Z~0000~x", "op": "undo"}
    assert replay.replay([*ops, undo | {"grp": ops[1]["grp"]}]).objects[OID].props["smd"] == "3"
    assert replay.replay([*ops, undo | {"grp": ops[2]["grp"]}]).objects[OID].props["smd"] == "2"
    assert replay.replay([*ops, undo | {"grp": ops[0]["grp"]}]).objects == {}


def test_effective_region_follows_anchors():
    other = "9d21aaaa-0000-4000-8000-000000000002"
    ops = [
        {"op": "region.add", "rid": "r-a", "kind": "chapter", "order": "a0"}, {"op": "region.add", "rid": "r-b", "kind": "chapter", "order": "a1"},
        obj(anchor={"k": "region", "rid": "r-a", "x": 0, "y": 0}), obj(other, anchor={"k": "object", "oid": OID, "dx": 0, "dy": 0}),
        {"op": "obj.set", "oid": OID, "set": {"anchor": {"k": "region", "rid": "r-b", "x": 0, "y": 0}}},
    ]
    state = replay.replay(ipad_ops(ops))
    assert [state.region_of(o)[0] for o in (OID, other)] == ["r-b", "r-b"]
    # 付いていた先が消えると、書いたときのリージョンの余白置き場
    state = replay.replay(ipad_ops([*ops, {"op": "obj.del", "oid": OID}]))
    assert state.region_of(other) == ("r-ch03", None)


def test_reading_tolerates_a_torn_tail(sheet_path):
    path = write_ops(sheet_path, ipad_ops([obj()], "s2", 30), "s2")
    with path.open("ab") as f:
        f.write('{"v":1,"id":"途中'.encode())
    sheet = Sheet.open(sheet_path)
    assert sheet.issues == [] and OID in sheet.state.objects
    with path.open("ab") as f:
        f.write(b"\n")
    assert [i.line for i in Sheet.open(sheet_path).issues] == [2]


def test_automatic_groups_are_not_undo_targets():
    ops = list(ipad_ops([obj(), obj()]))
    ops[1]["grp"] = ops[1]["grp"].replace(".g", ".a")
    assert replay.undo_target(ops, IPAD) == ops[0]["grp"]
    assert replay.undo_target(ops, "win-other") is None


# --- 検証・書き出し


def test_validate_vault(cli, vault, sheet_path):
    code, out, _ = cli("validate")
    assert code == 0, out
    (sheet_path / f"editions/{EID}/print.json").write_text("{}", "utf-8")
    (vault / "books/b0042/book.json").unlink()
    (vault / "_system/bible/patterns/pt-20261229-0c01/skeleton.json").write_text("[]", "utf-8")
    code, out, _ = cli("validate", "--json")
    found = {f["file"] for f in json.loads(out)["findings"] if f["severity"] == "error"}
    assert code == 1
    assert found == {f"library/{sheet_path.name}/editions/{EID}/print.json", "_system/bible/patterns/pt-20261229-0c01"}


def test_validate_finds_conflicting_ops_and_broken_assets(cli_json, cli, vault, sheet_path):
    (vault / "a.png").write_bytes(png())
    asset, _ = cli_json("add-image", "b0042", vault / "a.png", "--region", "ch04")
    # iCloud の競合コピーは、中身が同じなら問題ではない
    log = next((sheet_path / "ops").glob("win-*/*.jsonl"))
    copy = log.with_name(log.stem + " 2.jsonl")
    copy.write_bytes(log.read_bytes())
    assert cli("validate", sheet_path)[0] == 0
    copy.write_bytes(log.read_bytes().replace(b'"paste"', b'"photo"'))
    (sheet_path / f"assets/{asset['sha256']}.png").write_bytes(b"x")
    code, out, _ = cli("validate", sheet_path)
    assert code == 1 and "同じ ID で中身の違う op" in out and "ハッシュと違う" in out


def test_validate_single_files(cli, vault, tmp_path):
    path = tmp_path / "budget.json"
    path.write_text('{"format":"rs-budget/1","currency":"JPY"}', "utf-8")
    code, out, _ = cli("validate", path)
    assert code == 1 and "currency" in out
    assert cli("validate", vault / "_system/flows/patterns/wf-20261229-0001/flow.json")[0] == 0
    path.write_text("{}", "utf-8")
    assert cli("validate", path)[0] == 1
    assert cli("validate", path, "--kind", "budget")[0] == 1


def test_export_md(cli, cli_json, vault, sheet_path):
    (vault / "a.png").write_bytes(png())
    cli_json("add-qa", "b0042", "--region", "ch03", "--after", "b2", "--q", "これなんだっけ", "--a", "**圧力**の[[box:限界]]")
    cli_json("add-image", "b0042", vault / "a.png", "--region", "ch04", "--caption", "容器")
    code, out, _ = cli("export-md", "b0042")
    assert code == 0 and out.startswith("# 気体と溶液の基礎（book_id: b0042）\n> 生成物です。")
    assert f"## 蒸気圧（r-ch03 ／ 版 {EID} ／ 1周目）" in out and "## 溶解度（r-ch04）" in out
    assert "これなんだっけ ― A: **圧力**の【限界】" in out and "![容器](../assets/" in out
    lines = [line for line in out.split("\n") if line]
    question = next(i for i, line in enumerate(lines) if "これなんだっけ" in line)
    second = next(t.text for t in Sheet.open(sheet_path).texts(EID) if t.bid == "b2")
    assert second.split("\n")[0][:4] in lines[question - 1]
    # ファイルに書くと、リンクはそこからの相対パスになる
    assert cli("export-md", "b0042", "-o", vault / "out.md")[0] == 0
    link = next(line for line in (vault / "out.md").read_text("utf-8").split("\n") if line.startswith("![容器]"))
    assert Path(vault, link[link.index("(") + 1 : -1].replace("%20", " ")).is_file()
    assert cli("export-md", "b0042", "-o", sheet_path / "view/sheet.md")[0] == 1


# --- 設定・画像


def test_vault_lookup(vault, monkeypatch, tmp_path_factory):
    outside = tmp_path_factory.mktemp("outside")
    monkeypatch.chdir(vault / "library")
    assert vaults.Vault.find().root == vault.resolve()
    monkeypatch.chdir(outside)
    with pytest.raises(NotectlError):
        vaults.Vault.find()
    monkeypatch.setenv("NOTECTL_VAULT", str(vault))
    assert vaults.Vault.find().sheet("溶液").name.endswith("[b0042].sheet")
    with pytest.raises(NotectlError):
        vaults.Vault.find(str(outside))


def test_device_is_kept(monkeypatch):
    first = vaults.device()
    assert vaults.device() == first
    Path(os.environ["NOTECTL_CONFIG"]).write_text('{"device":"a~b"}')
    with pytest.raises(NotectlError):
        vaults.device()


def test_image_sizes():
    assert (image_info(png()).width, image_info(png()).height) == (400, 200)
    assert image_info(b"GIF89a" + struct.pack("<HH", 3, 4) + b"\0" * 8).height == 4
    webp = b"RIFF\0\0\0\0WEBPVP8X" + b"\0" * 8 + (99).to_bytes(3, "little") + (49).to_bytes(3, "little")
    assert (image_info(webp).width, image_info(webp).height) == (100, 50)
    frame = b"\xff\xc0" + struct.pack(">HBHHB", 11, 8, 30, 40, 1) + b"\0" * 3
    assert (image_info(b"\xff\xd8" + frame).width, image_info(b"\xff\xd8" + frame).ext) == (40, "jpg")
    # 90 度回して見せる写真は、縦と横が入れ替わる
    tiff = b"II*\0" + struct.pack("<IH", 8, 1) + struct.pack("<HHIHH", 0x0112, 3, 1, 6, 0)
    exif = b"\xff\xe1" + struct.pack(">H", len(tiff) + 8) + b"Exif\0\0" + tiff
    assert (image_info(b"\xff\xd8" + exif + frame).width, image_info(b"\xff\xd8" + exif + frame).height) == (30, 40)
    for bad in (b"\0\0\0\x18ftypheic", png()[:18], b"\xff\xd8"):
        with pytest.raises(NotectlError):
            image_info(bad)
