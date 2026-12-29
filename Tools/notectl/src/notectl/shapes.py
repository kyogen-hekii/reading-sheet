"""ファイルの形の検証（§3.4 の `Schema.validate`）。RSFormat の `Schema` と同じ場所（`path`）を同じ重さで指す。

見るのは形だけで、知らない項目は問題にしない（§4.18）。文言は Swift 側と違ってよい。
"""

import math
import re
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

from . import ids


@dataclass(frozen=True)
class Issue:
    path: str
    message: str
    severity: str = "error"

    def __str__(self) -> str:
        return f"{self.path}: {self.message}" if self.path else self.message


type Check = Callable[[Any, str, list[Issue]], None]


def type_name(value: Any) -> str:
    match value:
        case None: return "null"
        case bool(): return "真偽"
        case int() | float(): return "数"
        case str(): return "文字列"
        case list(): return "配列"
        case _: return "オブジェクト"


def as_int(value: Any) -> int | None:
    """整数。`3.0` のように小数で書かれた整数も受ける。Swift の `Int` に入らない大きさは受けない。"""
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value != value // 1:
        return None
    n = int(value)
    return n if -(2**63) <= n < 2**63 else None


def is_number(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def any_value(value: Any, path: str, out: list[Issue]) -> None:
    pass


def text(value: Any, path: str, out: list[Issue]) -> None:
    if not isinstance(value, str):
        out.append(Issue(path, f"文字列でなければならない（{type_name(value)}）"))


def string(value: Any, path: str, out: list[Issue]) -> None:
    text(value, path, out)
    if value == "":
        out.append(Issue(path, "空にできない"))


def boolean(value: Any, path: str, out: list[Issue]) -> None:
    if not isinstance(value, bool):
        out.append(Issue(path, f"真偽でなければならない（{type_name(value)}）"))


def integer(minimum: int) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        n = as_int(value)
        if n is None:
            out.append(Issue(path, f"整数でなければならない（{type_name(value)}）"))
        elif n < minimum:
            out.append(Issue(path, f"{minimum} 以上でなければならない（{n}）"))
    return check


def number(minimum: float = 0, maximum: float = math.inf) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not is_number(value):
            out.append(Issue(path, f"数でなければならない（{type_name(value)}）"))
        elif not minimum <= value <= maximum:
            out.append(Issue(path, f"範囲の外（{value}）"))
    return check


amount = number()


def one_of(*options: str) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not isinstance(value, str):
            out.append(Issue(path, f"文字列でなければならない（{type_name(value)}）"))
        elif value not in options:
            out.append(Issue(path, f"{' / '.join(options)} のどれかでなければならない（{value}）"))
    return check


def matching(name: str, test: Callable[[str], bool]) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not isinstance(value, str):
            out.append(Issue(path, f"文字列でなければならない（{type_name(value)}）"))
        elif not test(value):
            out.append(Issue(path, f"{name}の形ではない: {value}"))
    return check


def array(shape: Check, minimum: int = 0) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not isinstance(value, list):
            out.append(Issue(path, f"配列でなければならない（{type_name(value)}）"))
            return
        if len(value) < minimum:
            out.append(Issue(path, f"{minimum} 件以上が要る"))
        for i, item in enumerate(value):
            shape(item, f"{path}[{i}]", out)
    return check


def obj(required: dict[str, Check] | None = None, optional: dict[str, Check] | None = None) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not isinstance(value, dict):
            out.append(Issue(path, f"オブジェクトでなければならない（{type_name(value)}）"))
            return
        for key, shape in (required or {}).items():
            child = f"{path}.{key}" if path else key
            if key in value:
                shape(value[key], child, out)
            else:
                out.append(Issue(child, "必須の項目が無い"))
        for key, shape in (optional or {}).items():
            # 任意の項目の null は「無い」と同じ
            if value.get(key) is not None:
                shape(value[key], f"{path}.{key}" if path else key, out)
    return check


def mapping(shape: Check) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not isinstance(value, dict):
            out.append(Issue(path, f"オブジェクトでなければならない（{type_name(value)}）"))
            return
        for key, item in value.items():
            shape(item, f"{path}.{key}", out)
    return check


def numbers(count: int) -> Check:
    def check(value: Any, path: str, out: list[Issue]) -> None:
        if not (isinstance(value, list) and len(value) == count and all(map(is_number, value))):
            out.append(Issue(path, f"{count} 個の数の配列でなければならない"))
    return check


def prefixed(name: str, *prefixes: str) -> Check:
    return matching(name, lambda s: any(s.startswith(p) and len(s) > len(p) for p in prefixes))


def dated(prefix: str) -> Check:
    return matching(f"{prefix}-<yyyymmdd>-<4桁>", lambda s: re.fullmatch(rf"{prefix}-[0-9]{{8}}-[^-]{{4}}", s) is not None)


def _relative(s: str) -> bool:
    return bool(s) and "\\" not in s and all(p not in ("", "..") for p in s.split("/"))


timestamp = matching("日時（RFC 3339）", ids.is_timestamp)
uuid = matching("UUID", ids.is_uuid)
sha256 = matching("sha256", lambda s: re.fullmatch(r"[0-9a-fA-F]{64}", s) is not None)
relative_path = matching("相対パス", _relative)
book_source = prefixed("本の出典（kocr://…）", "kocr://")
lap_kind = one_of("pass", "deepen", "reharvest")
strings = array(string)

# --- それぞれの形式

SHEET = obj({
    "format": one_of("rs-sheet/1"), "min_reader": string, "sheet_id": uuid, "book_id": string, "created_at": timestamp, "created_by": string,
    "geometry": obj({"unit": one_of("pt"), "width": number(1, 100_000), "margin": amount, "page_height": number(1, 100_000)}), "title": text,
})

_CHANGELOG = array(obj({"rev": integer(1), "at": timestamp, "by": string, "reason": text}), 1)


def _pattern_origin(value: Any, path: str, out: list[Issue]) -> None:
    obj({"kind": one_of("handout", "sheet")})(value, path, out)
    kind = value.get("kind") if isinstance(value, dict) else None
    if kind == "handout":
        # 矩形・ハッシュ・登録の日時は、候補のうちはまだ無い（RKBible の `Origin.Handout`）。登録した型に要ることは bible.py が見る。
        obj({"doc": string, "page": integer(1), "uri": prefixed("実物の URI", "rs://origin/")},
            {"bbox": numbers(4), "doc_sha256": sha256, "registered_at": timestamp})(value, path, out)
    elif kind == "sheet":
        obj({"book_id": string, "sheet_id": uuid, "lap": integer(1), "rid": string, "bbox": numbers(4),
             "uri": prefixed("シートの URI", "rs://sheet/"), "nominated_at": timestamp})(value, path, out)


PATTERN = obj({
    "format": one_of("rs-pattern/1"), "id": dated("pt"), "name": string, "level": one_of("block", "section", "region"), "rev": integer(1),
    "status": one_of("candidate", "active", "paused", "retired", "rejected", "withdrawn"), "origin": _pattern_origin, "description": text,
    "elements": strings, "skeleton": string,
    "when": obj({"book_types": strings, "lap_kinds": array(lap_kind), "signals": strings}, {"note": text}),
    "parents": strings, "changelog": _CHANGELOG,
}, {"example": string, "tidy": one_of("pending", "done"), "superseded_by": string})

DELIVERY = obj({
    "format": one_of("kocr-note/1"), "book_id": string, "delivery_version": integer(1), "generated_at": timestamp,
    "files": array(obj({"path": relative_path, "sha256": sha256, "bytes": integer(0)}), 1),
}, {"changes": obj({"since": integer(0)})})

BOOK = obj({
    "format": one_of("kocr-note/1"), "book_id": string, "title": string, "authors": strings, "source_type": string, "lang": string,
    "capture": obj({"first_seq": integer(0), "last_seq": integer(0)}),
    "chapters": array(obj(
        {"chapter_id": string, "index": integer(0), "title": text, "seq_start": integer(0), "seq_end": integer(0)},
        {"md": relative_path, "audio": relative_path, "timing": relative_path}), 1),
    "figures": array(obj(
        {"fig_id": string, "seq": integer(0), "order": integer(0), "chapter_id": string, "file": relative_path, "w": integer(1), "h": integer(1),
         "anchor": obj({"seq": integer(0), "idx": integer(0)})},
        {"caption": text, "internal_text": text})),
})

ROUTING = obj({
    "format": one_of("rs-routing/1"),
    "roles": mapping(obj({"provider": string, "model": string, "max_tokens": integer(1)}, {
        "effort": one_of("low", "medium", "high", "xhigh", "max"), "cache_ttl": one_of("5m", "1h"), "tools": strings, "path": string})),
}, {"fallbacks": mapping(strings)})

BUDGET = obj({
    "format": one_of("rs-budget/1"), "currency": one_of("USD"), "per_ask": amount, "per_region_job": amount, "per_sheet_job": amount,
    "per_day": amount, "per_book": amount, "per_month": amount, "on_exceed": one_of("confirm", "deny"),
})

# --- rs-flow/1（§15.4.2・§15.4.3）

_OPERATORS = ("all", "any", "not", "eq", "ne", "gte", "lte", "in")


def _condition(value: Any, path: str, out: list[Issue]) -> None:
    if not isinstance(value, dict) or len(value) != 1:
        out.append(Issue(path, "条件は、演算子 1 つだけのオブジェクトで書く"))
        return
    (name, argument), = value.items()
    child = f"{path}.{name}"
    if name in ("all", "any"):
        array(_condition)(argument, child, out)
    elif name == "not":
        _condition(argument, child, out)
    elif name not in _OPERATORS:
        out.append(Issue(path, f"知らない演算子: {name}"))
    elif not isinstance(argument, list) or len(argument) != 2:
        out.append(Issue(child, "2 つの値の配列でなければならない"))


_TRIGGER = obj({"event": string}, {"where": mapping(any_value)})
FLOW_STEP = obj({
    "sid": string, "title": string, "actor": one_of("app", "llm", "user"), "on": _TRIGGER, "confirm": one_of("auto", "chip", "ask", "none"),
    "repeat": one_of("once", "per_lap", "per_chapter", "per_region_edition", "per_thread", "per_event"),
    "origin": obj({"kind": one_of("requirement", "proposal", "practice")}, {"refs": strings, "note": text}),
}, {
    "phase": string, "if": _condition, "do": array(obj({"action": string}, {"args": mapping(any_value)})),
    "offer": obj({"text": string, "place": one_of("lap_mark", "region_header", "player", "toast")},
                 {"ttl_h": amount, "options": array(obj({"text": string, "args": mapping(any_value)}))}),
    "done_on": array(_TRIGGER, 1), "cooldown_s": amount, "catch_up": boolean,
    "on_fail": obj({"then": one_of("chip", "skip", "hold")}, {"retry": integer(0)}), "enabled": boolean,
})
MAX_FLOW_STEPS = 200


def _steps(value: Any, path: str, out: list[Issue]) -> None:
    array(FLOW_STEP)(value, path, out)
    if isinstance(value, list) and len(value) > MAX_FLOW_STEPS:
        out.append(Issue(path, f"ステップは {MAX_FLOW_STEPS} 件まで（{len(value)} 件）"))


FLOW = obj({
    "format": one_of("rs-flow/1"), "id": dated("wf"), "slot": one_of("lap", "typeset", "landing", "promotion", "extra"), "name": string,
    "rev": integer(1), "status": one_of("candidate", "active", "paused", "retired", "withdrawn"),
    "requires": obj({"vocab": prefixed("語彙の版", "rs-flow-vocab/")}), "origin": obj({"kind": one_of("seed", "practice", "copy")}),
    "steps": _steps, "changelog": _CHANGELOG, "parents": array(any_value),
}, {
    "key": string, "description": text, "params": mapping(any_value),
    "phases": array(obj({"id": string}, {"lap_kind": lap_kind, "params": mapping(any_value)})), "superseded_by": string,
})

# --- op（§4.5）

_FIGURE = {"u": number(-math.inf), "v": number(-math.inf), "fw": number(-math.inf)}
_real = number(-math.inf)


def anchor(value: Any, path: str, out: list[Issue]) -> None:
    obj({"k": string})(value, path, out)
    kind = value.get("k") if isinstance(value, dict) else None
    offsets = {"dx": _real, "dy": _real}
    match kind:
        case "region":
            obj({"rid": string, "x": _real, "y": _real}, {"band": text, "eid": text})(value, path, out)
        case "block":
            obj({"rid": string, "eid": string, "bid": string, **offsets}, _FIGURE)(value, path, out)
        case "text":
            obj({"rid": string, "eid": string, "bid": string, "r": _range, **offsets}, {"q": text})(value, path, out)
        case "object":
            obj({"oid": uuid, **offsets}, _FIGURE)(value, path, out)
    if kind in ("block", "object"):
        u, v, fw = (value.get(k) for k in ("u", "v", "fw"))
        if (u is None) != (v is None) or (u is None and fw is not None):
            out.append(Issue(f"{path}.u", "u と v は組で書く"))


def _range(value: Any, path: str, out: list[Issue]) -> None:
    numbers(2)(value, path, out)
    if isinstance(value, list) and len(value) == 2 and all(map(is_number, value)):
        a, b = map(as_int, value)
        if a is None or b is None or not 0 <= a <= b:
            out.append(Issue(path, "範囲 [始まり, 終わり] になっていない"))


def _object_set(value: Any, path: str, out: list[Issue]) -> None:
    mapping(any_value)(value, path, out)
    if isinstance(value, dict) and "anchor" in value:
        anchor(value["anchor"], f"{path}.anchor", out)


def _edition_item(value: Any, path: str, out: list[Issue]) -> None:
    obj({"kind": string}, {"ref": uuid, "h": _real})(value, path, out)


_page = obj({"pid": string})
OPS: dict[str, Check] = {
    "sheet.set": obj({"path": string, "value": any_value}),
    "lap.start": obj({"lap": integer(-(2**63)), "kind": string}),
    "region.add": obj({"rid": string, "kind": string, "order": string}, {"chapter_id": text, "title": text}),
    "region.set": obj({"rid": string, "path": string, "value": any_value}),
    "ink.add": obj({"sid": uuid, "chunk": string, "rid": string, "anchor": anchor}, {"tags": array(text)}),
    "ink.del": obj(optional={"sids": array(uuid)}),
    "ink.xform": obj({"items": array(obj({"sid": uuid, "m": numbers(4)}))}),
    "ink.style": obj(optional={"sids": array(uuid), "color": numbers(4), "ink_type": text}),
    "ink.anchor": obj({"items": array(obj({"sid": uuid, "anchor": anchor}))}),
    "ink.tag": obj(optional={"sids": array(uuid), "add": array(text), "remove": array(text)}),
    "obj.add": obj({"oid": uuid, "kind": string, "rid": string, "anchor": anchor, "size": numbers(2), "z": string, "props": mapping(any_value)}),
    "obj.set": obj({"oid": uuid, "set": _object_set}),
    "obj.del": obj({"oid": uuid}),
    "ed.adopt": obj({"rid": string, "eid": string}, {"prev": text}),
    "ed.override": obj({"eid": string, "bid": string, "set": mapping(any_value)}),
    "ed.insert": obj({"rid": string, "iid": string, "item": _edition_item}, {"eid": text, "after": text}),
    "ed.uninsert": obj({"rid": string, "iid": string}),
    "asset.add": obj({"sha256": string, "ext": string, "bytes": integer(-(2**63))}, {"mime": text, "src": text}),
    "pat.nominate": obj({"pattern_id": string, "rev": integer(-(2**63)), "rid": string},
                        {"eid": text, "bids": array(text), "sids": array(uuid), "oids": array(uuid), "bbox": numbers(4)}),
    "undo": obj({"grp": string}),
    "redo": obj({"grp": string}),
    "page.add": _page, "page.move": _page, "page.del": _page,
    "page.set": obj({"pid": string, "path": string, "value": any_value}),
} | {
    f"flow.{name}": any_value
    for name in ("bind", "unbind", "run.start", "phase", "step", "run.patch", "run.unpatch", "run.switch", "run.end", "saved")
}

_ENVELOPE = obj({"v": integer(-(2**63)), "id": string, "hlc": matching("HLC ", ids.is_hlc), "op": string})


def has_envelope(value: Any) -> bool:
    """封筒が読めるか。読めない行は op として扱えない。中身が壊れているだけなら、反映しないが読める。"""
    out: list[Issue] = []
    _ENVELOPE(value, "", out)
    return not out


def op(value: Any, path: str, out: list[Issue]) -> None:
    """壊れた封筒と、知っている op の壊れた中身は error、知らない op は warning。"""
    before = len(out)
    _ENVELOPE(value, path, out)
    if len(out) > before:
        return
    # `undo`・`redo` の `grp` と `lap.start` の `lap` は、封筒ではなく中身の項目として見る
    optional: dict[str, Check] = {}
    if value["op"] not in ("undo", "redo"):
        optional["grp"] = text
    if value["op"] != "lap.start":
        optional["lap"] = integer(-(2**63))
    obj(optional=optional)(value, path, out)
    if (scoped := ids.ScopedID.parse(value["id"])) is None or scoped.kind:
        out.append(Issue("id", f"`<device_id>.<session_id>.<連番>` の形ではない: {value['id']}"))
    if value["v"] != 1 or value["op"] not in OPS:
        out.append(Issue("op", f"知らない op: {value['op']}（v{value['v']}）", "warning"))
    else:
        OPS[value["op"]](value, path, out)
