"""識別子・時刻・分数インデックス・SMD・形の検査。RSFormat・RKTypeset の試験にある例と同じ答えになることを確かめる。"""

import random

import pytest

from conftest import TYPESET, load
from notectl import fracidx, ids, jsonio, printdoc, shapes, smd


def test_sheet_id_is_shared_with_rsformat():
    assert ids.sheet_id("b0042") == "5546a631-49d9-5c5e-b9e1-7a3b5eb6e2d5"


def test_ids_have_the_agreed_shapes():
    now = ids.local_now()
    scoped = ids.ScopedID.parse(f"{ids.new_device()}.{ids.new_session(now)}.g12")
    assert (scoped.kind, scoped.number) == ("g", 12)
    assert ids.ScopedID.parse("ipad-3fa1c2d0.20261230T091203-k3x9") is None


def test_clock_is_later_than_everything_seen():
    clock = ids.Clock("win-pc-1", "2026-12-30T00:15:41.212Z~9999~ipad-3fa1c2d0", lambda: 0)
    assert clock.next() == "2026-12-30T00:15:41.213Z~0000~win-pc-1"
    clock = ids.Clock("win-pc-1", None, lambda: 1_798_589_741_212)
    first, second = clock.next(), clock.next()
    assert first.endswith("~0000~win-pc-1") and second.endswith("~0001~win-pc-1") and first < second
    assert ids.is_hlc(first) and not ids.is_hlc("2026-13-30T00:15:41.212Z~0003~x")


def test_fractional_index():
    assert [fracidx.between(*p) for p in ((None, None), ("a0", None), ("a0", "a1"), (None, "a0"))] == ["a0", "a1", "a0V", "Zz"]
    assert [fracidx.between(*p) for p in (("a1", "a0"), ("a0", "a0"), ("a00", None))] == [None] * 3
    rng, keys = random.Random(1), ["a0"]
    for _ in range(2000):
        i = rng.randint(0, len(keys))
        key = fracidx.between(keys[i - 1] if i else None, keys[i] if i < len(keys) else None)
        assert fracidx.is_valid(key)
        keys.insert(i, key)
    assert keys == sorted(set(keys))


@pytest.mark.parametrize("source, shown", [
    ("液体が蒸発できる圧力には[[box:限界]]がある。", "液体が蒸発できる圧力には限界がある。"),
    ("**太字**と__下線__", "太字と下線"),
    ("式 $p_v = \\frac{nRT}{V}$ は", "式 p_v = \\frac{nRT}{V} は"),
    ("｜飽和《ほうわ》蒸気圧[^kocr://b0042/b/41-3]", "飽和蒸気圧"),
    ("{{v:…ですわねぇ}}", "…ですわねぇ"),
    ("閉じない **まま", "閉じない **まま"),
    ("\\[[box: は記法ではない", "[[box: は記法ではない"),
    ("\\*予算\\* と foo\\_bar と \\$5 と \\｜漢字\\《かんじ》", "*予算* と foo_bar と $5 と ｜漢字《かんじ》"),
    ("C:\\\\x と \\a", "C:\\x と \\a"),
    ("[[box:外 **交差]] する**", "外 **交差 する**"),
    ("1 $ と 2", "1 $ と 2"),
    ("絵文字😀の後の語", "絵文字😀の後の語"),
])
def test_display_text(source, shown):
    assert smd.display(source) == shown


def test_print_texts_match_rktypeset():
    """版の全ブロックの表示の文字列が、RKTypeset のレイアウトの `text` と 1 文字も違わない。"""
    layout = {b["bid"]: b.get("text") or "" for b in load(TYPESET / "all20.layout-595.json")["blocks"]}
    mine = {t.bid: t.text for t in smd.print_texts(load(TYPESET / "all20.print.json"))}
    assert len(mine) > 40 and mine == layout


def test_ranges_count_unicode_scalars():
    """UTF-16 で数えると 2 になる文字も、1 と数える。"""
    text = smd.display("**𠮟る**😀飽和蒸気圧")
    assert (text.index("飽和"), len(text)) == (3, 8)


@pytest.mark.parametrize("bad", ['{"a":1,"a":2}', '{"a":NaN}', '{"a":"\\ud800"}', '{"a":1', "\ufeff{}"])
def test_json_refuses_what_rsformat_refuses(bad):
    with pytest.raises(jsonio.JSONFormatError):
        jsonio.parse(bad.encode())


def issues(shape, value):
    out = []
    shape(value, "", out)
    return [(i.severity, i.path) for i in out]


def test_op_shapes():
    head = {"v": 1, "id": "ipad-1.s-1.1", "hlc": "2026-12-30T00:15:41.212Z~0003~ipad-1"}
    anchor = {"k": "text", "rid": "r-ch03", "eid": "e-1", "bid": "b2", "r": [34, 39], "q": "飽和蒸気圧", "dx": 0, "dy": 11}
    ink = head | {"op": "ink.add", "sid": ids.new_uuid(), "chunk": "ink/x", "rid": "r-ch03", "anchor": anchor, "tags": []}
    assert issues(shapes.op, ink) == []
    assert issues(shapes.op, ink | {"anchor": anchor | {"r": [39, 34]}}) == [("error", "anchor.r")]
    assert issues(shapes.op, ink | {"sid": "x"}) == [("error", "sid")]
    assert issues(shapes.op, head | {"op": "ink.sparkle"}) == [("warning", "op")]
    assert issues(shapes.op, ink | {"v": 2}) == [("warning", "op")]
    assert issues(shapes.op, ink | {"id": "x"}) == [("error", "id")]
    assert issues(shapes.op, ink | {"hlc": "昨日"}) == [("error", "hlc")]
    assert issues(shapes.op, ink | {"lap": 10**20}) == [("error", "lap")]  # Swift の Int に入らない
    assert issues(shapes.op, head | {"op": "undo", "grp": "g", "lap": "1"}) == [("error", "lap")]


def test_print_checks():
    document = load(TYPESET / "all20.print.json")
    assert issues(printdoc.check, document) == []
    first = document["sections"][0]["blocks"][0]
    document["sections"][0]["blocks"] += [first, {"k": "table", "bid": "b999"}, {"k": "p", "bid": "b998", "smd": "引用", "quote": True}]
    n = len(document["sections"][0]["blocks"])
    assert issues(printdoc.check, document) == [
        ("error", f"sections[0].blocks[{n - 3}].bid"), ("error", f"sections[0].blocks[{n - 2}].k"), ("error", f"sections[0].blocks[{n - 1}].src")]
