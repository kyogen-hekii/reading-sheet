"""rs-print/1（§4.9 の木の形）の検証。RSFormat の `PrintChecker` の移植。"""

from typing import Any

from .shapes import Issue, amount, any_value, array, boolean, book_source, integer, obj, one_of, prefixed, string, strings, text, type_name

_NUM = one_of("boxed", "circled", "paren", "black")
_FIG = prefixed("図の参照（obj:… か kocr://…）", "obj:", "kocr://")
_SIDE = obj({"fig": _FIG}, {"head": text, "caption": text})
_ANY = array(any_value)
_SOME = array(any_value, 1)
_TEXTS = array(text)

_DOCUMENT = obj({"format": one_of("rs-print/1"), "eid": string, "rid": string, "sections": _ANY}, {"chapter_id": string, "unused": strings})
_SECTION = obj({"sid": string, "blocks": _ANY}, {
    "pattern": obj({"id": string, "rev": integer(1)}), "head": obj(optional={"num": text, "num_style": _NUM, "text": text})})
_COMMON = obj({"bid": string}, {"src": array(book_source), "lineage": strings, "quote": boolean})

# 種類 → (主なフィールド, quote を付けられるか)
_KINDS = {
    "title": (obj({"text": string}), False),
    "h": (obj({"text": text}, {"num": text, "num_style": _NUM}), False),
    "p": (obj({"smd": string}), True),
    "lead": (obj({"sym": one_of("➡", "⇨", "☞", "…", "○", "※"), "smd": text}), True),
    "formula": (obj({"tex": string}, {"boxed": boolean, "label": text}), False),
    "fig": (obj({"ref": _FIG, "size": one_of("S", "M", "L", "full")},
                {"side": one_of("left", "right", "center"), "wrap": boolean, "caption": text, "labels": _TEXTS}), False),
    "figtable": (obj({"cols": _SOME, "rows": _ANY}), False),
    "cases": (obj({"items": _SOME}), False),
    "strip": (obj({"frames": _SOME}, {"arrow": obj({"text": text}), "after": _ANY}), False),
    "pair": (obj({"left": _SIDE, "right": _SIDE}, {"bracket_smd": text}), False),
    "linked": (obj({"a": obj({"fig": _FIG}), "b": obj({"fig": _FIG}),
                    "link": obj({"kind": one_of("dashed", "arrow")}, {"label_smd": text})}), False),
    "callout": (obj({"smd": text}, {"label": text, "leader_to": string}), True),
    "ref": (obj({"label": string, "blocks": _ANY}), False),
    "steps": (obj({"items": _SOME}), False),
    "example": (obj({"problem_smd": text, "solutions": _SOME}, {"key_marks": strings}), True),
    "list": (obj({"items": _SOME}), False),
    "space": (obj({"h": amount}), False),
    "keep": (obj({"ref": prefixed("保全対象の参照（obj:…）", "obj:")}), False),
    "figslot": (obj({"w": amount, "h": amount}, {"hint": text}), False),
    "link": (obj({"to": string, "smd": text}), False),
}
KINDS = frozenset(_KINDS)

# 複合ブロックの要素の配列（要素も bid を持つ）
_ELEMENTS = {
    "figtable": [("cols", obj(optional={"head": text, "fig": _FIG}), False),
                 ("rows", obj({"cells": _TEXTS}, {"head": text, "rel": _TEXTS}), True)],
    "cases": [("items", obj({"label": text, "cond_smd": text, "smd": text}, {"fig": _FIG, "result_smd": text}), True)],
    "strip": [("frames", obj({"fig": _FIG}, {"label": text, "caption_smd": text}), False)],
    "steps": [("items", obj({"label": text, "smd": text}), True)],
    "example": [("solutions", obj({"label": text, "blocks": _ANY}), False)],
    "list": [("items", obj({"smd": text}), True)],
}


def _items(value: Any, key: str) -> list[Any]:
    found = value.get(key) if isinstance(value, dict) else None
    return found if isinstance(found, list) else []


class _Checker:
    def __init__(self) -> None:
        self.out: list[Issue] = []
        self.bids: set[str] = set()
        self.leaders: list[tuple[str, str]] = []

    def document(self, value: Any) -> None:
        _DOCUMENT(value, "", self.out)
        sids: set[str] = set()
        for i, section in enumerate(_items(value, "sections")):
            path = f"sections[{i}]"
            _SECTION(section, path, self.out)
            sid = section.get("sid") if isinstance(section, dict) else None
            if isinstance(sid, str):
                if sid in sids:
                    self.out.append(Issue(path + ".sid", f"節の sid が重なっている: {sid}"))
                sids.add(sid)
            self.blocks(_items(section, "blocks"), path + ".blocks", 0)
        for path, bid in self.leaders:
            if bid not in self.bids:
                self.out.append(Issue(path, f"指す先の bid が無い: {bid}"))

    def blocks(self, items: list[Any], path: str, depth: int) -> None:
        for i, item in enumerate(items):
            self.block(item, f"{path}[{i}]", depth)

    def block(self, value: Any, path: str, depth: int) -> None:
        if not isinstance(value, dict):
            self.out.append(Issue(path, f"オブジェクトでなければならない（{type_name(value)}）"))
            return
        if depth > 4:
            self.out.append(Issue(path, "入れ子が深すぎる（親をたどって 4 段まで）"))
            return
        k = value.get("k")
        if not isinstance(k, str) or k not in _KINDS:
            self.out.append(Issue(path + ".k", f"知らない種類: {k}"))
            return
        shape, quotable = _KINDS[k]
        self.common(value, path, quotable)
        shape(value, path, self.out)
        for key, element, can_quote in _ELEMENTS.get(k, []):
            for i, item in enumerate(_items(value, key)):
                child = f"{path}.{key}[{i}]"
                self.common(item, child, can_quote)
                element(item, child, self.out)
                if k == "example":
                    self.blocks(_items(item, "blocks"), child + ".blocks", depth + 2)
        for key in {"pair": ("left", "right"), "linked": ("a", "b")}.get(k, ()):
            if key in value:
                self.common(value[key], f"{path}.{key}", False)
        if k == "ref":
            self.blocks(_items(value, "blocks"), path + ".blocks", depth + 1)
        elif k == "strip":
            self.blocks(_items(value, "after"), path + ".after", depth + 1)
        elif k == "figtable":
            self.table(value, path)
        elif k == "callout" and isinstance(value.get("leader_to"), str):
            self.leaders.append((path + ".leader_to", value["leader_to"]))

    def common(self, value: Any, path: str, quotable: bool) -> None:
        _COMMON(value, path, self.out)
        if not isinstance(value, dict):
            return
        bid = value.get("bid")
        if isinstance(bid, str):
            if bid in self.bids:
                self.out.append(Issue(path + ".bid", f"bid が重なっている: {bid}"))
            self.bids.add(bid)
        if value.get("quote") is True:
            if not quotable:
                self.out.append(Issue(path + ".quote", "この種類には quote を付けられない"))
            if not _items(value, "src"):
                self.out.append(Issue(path + ".src", "quote には出典が 1 つ以上要る"))

    def table(self, value: dict[str, Any], path: str) -> None:
        columns = len(_items(value, "cols"))
        for i, row in enumerate(_items(value, "rows")):
            cells, rel = (row.get("cells"), row.get("rel")) if isinstance(row, dict) else (None, None)
            if isinstance(cells, list) and len(cells) != columns:
                self.out.append(Issue(f"{path}.rows[{i}].cells", f"列の数（{columns}）と合わない（{len(cells)}）"))
            if isinstance(rel, list) and rel and len(rel) != columns - 1:
                self.out.append(Issue(f"{path}.rows[{i}].rel", f"列の数 − 1（{columns - 1}）と合わない（{len(rel)}）"))


def check(value: Any, path: str, out: list[Issue]) -> None:
    checker = _Checker()
    checker.document(value)
    out += checker.out
