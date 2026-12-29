"""操作ログの再生（§4.16）。

RSFormat の `SheetState` と同じ結果になる。こちらは読み込みを 1 回するだけなので、差分では反映せず、全部を時刻順に並べてから当てる。
「値は後勝ち、墓石は消えない、無効なグループの op は無いものとする」の規則は同じである。
"""

from collections.abc import Iterable
from dataclasses import dataclass, field
from typing import Any

from . import ids, shapes

type Op = dict[str, Any]


def stamp(op: Op) -> tuple[bytes, bytes]:
    return ids.hlc_key(op["hlc"]), op["id"].encode()


@dataclass(frozen=True)
class Versioned:
    """版（`eid`）ごとに残っているアンカー。"""

    eid: str | None
    anchor: dict[str, Any]
    stamp: tuple[bytes, bytes]


@dataclass
class Region:
    rid: str
    fields: dict[str, Any]
    edition: str | None = None

    @property
    def title(self) -> str:
        return self.fields.get("title") or ""


@dataclass
class Object:
    oid: str
    kind: str
    born: str
    lap: int | None
    created: str
    fields: dict[str, Any] = field(default_factory=dict)
    anchors: dict[str | None, Versioned] = field(default_factory=dict)

    @property
    def props(self) -> dict[str, Any]:
        value = self.fields.get("props")
        return value if isinstance(value, dict) else {}


@dataclass
class State:
    fields: dict[str, Any] = field(default_factory=dict)
    laps: dict[int, tuple[str, str]] = field(default_factory=dict)  # 周回 → (種類, 始めた時刻)
    regions: dict[str, Region] = field(default_factory=dict)
    objects: dict[str, Object] = field(default_factory=dict)
    strokes: dict[str, str] = field(default_factory=dict)  # sid → 書いたときのリージョン
    inserts: dict[tuple[str, str], Op] = field(default_factory=dict)
    assets: dict[str, Op] = field(default_factory=dict)
    flow: list[Op] = field(default_factory=list)
    unknown: set[str] = field(default_factory=set)
    invalid: list[Op] = field(default_factory=list)
    disabled: set[str] = field(default_factory=set)
    latest: str | None = None

    @property
    def lap(self) -> int | None:
        """最大の lap が現在の周回。"""
        return max(self.laps, default=None)

    def ordered_regions(self) -> list[Region]:
        return sorted(self.regions.values(), key=lambda r: (str(r.fields.get("order") or "").encode(), r.rid.encode()))

    def region_inserts(self, rid: str) -> list[Op]:
        """現在の版への差し込み。中身のオブジェクトが無くなったものは含まない。"""
        edition = self.regions[rid].edition if rid in self.regions else None
        return [op for (r, _), op in self.inserts.items()
                if r == rid and op.get("eid") == edition
                and (op["item"].get("ref") is None or op["item"]["ref"].lower() in self.objects)]

    def region_of(self, oid: str) -> tuple[str, dict[str, Any] | None]:
        """そのオブジェクトがいま属するリージョンと、使うアンカー（§4.8「有効なアンカーの決め方」）。解けなければ余白置き場で、None。"""
        return self._effective(oid, frozenset())

    def _effective(self, oid: str, visited: frozenset[str]) -> tuple[str, dict[str, Any] | None]:
        o = self.objects[oid]
        visited |= {oid}
        rest = sorted(o.anchors.values(), key=lambda v: v.stamp, reverse=True)
        while rest:
            newest = rest[0]
            if (rid := self._anchor_region(newest.anchor, visited)) is None:
                rest.pop(0)
                continue
            current = self.regions[rid].edition if rid in self.regions else None
            on_current = next((v for v in rest if v.eid is not None and v.eid == current and v.anchor.get("rid") == rid), None)
            if newest.eid is not None and newest.eid != current and on_current:
                newer = (v for v in rest if v.eid is None and v.stamp > on_current.stamp and self._anchor_region(v.anchor, visited))
                chosen = next(newer, on_current)
                return self._anchor_region(chosen.anchor, visited) or rid, chosen.anchor
            return rid, newest.anchor
        return o.born, None

    def _anchor_region(self, anchor: dict[str, Any], visited: frozenset[str]) -> str | None:
        if anchor["k"] in ("region", "block", "text"):
            return anchor["rid"]
        if anchor["k"] == "object" and (oid := anchor["oid"].lower()) in self.objects and oid not in visited:
            return self._effective(oid, visited)[0]
        return None


def _set(root: dict[str, Any], path: str, value: Any) -> None:
    """途中が無ければオブジェクトを作る。途中が配列や文字列なら、その書き込みは当てない。"""
    *parents, last = path.split(".")
    node = root
    for i, key in enumerate(parents):
        if node.get(key) is None:
            child = value
            for k in reversed([*parents[i + 1:], last]):
                child = {k: child}
            node[key] = child
            return
        # 読んだ op の値を書き換えないように、写してから入る
        if not isinstance(node[key], dict):
            return
        node[key] = dict(node[key])
        node = node[key]
    node[last] = value


def classify(op: Op) -> str:
    """`ok`・`unknown`（読み飛ばさず保持する）・`invalid`（中身が壊れていて反映しない）。封筒は検査済みとする。"""
    issues: list[shapes.Issue] = []
    shapes.op(op, "", issues)
    # `id` の形は反映には関係しない
    if any(i.severity == "error" and i.path != "id" for i in issues):
        return "invalid"
    return "unknown" if issues and any(i.severity == "warning" for i in issues) else "ok"


def replay(ops: Iterable[Op]) -> State:
    unique: dict[str, Op] = {}
    for op in ops:
        unique.setdefault(op["id"], op)
    ordered = sorted(unique.values(), key=stamp)

    state = State()
    if ordered:
        state.latest = ordered[-1]["hlc"]
    live: list[Op] = []
    enabled: dict[str, bool] = {}
    for op in ordered:
        match classify(op):
            case "invalid":
                state.invalid.append(op)
            case "unknown":
                state.unknown.add(op["op"])
            case _ if op["op"] in ("undo", "redo"):
                enabled[op["grp"]] = op["op"] == "redo"
            case _:
                live.append(op)
    state.disabled = {g for g, on in enabled.items() if not on}

    region_fields: dict[str, dict[str, Any]] = {}
    object_fields: dict[str, dict[str, Any]] = {}
    anchors: dict[str, dict[str | None, Versioned]] = {}
    editions: dict[str, str] = {}
    births: dict[str, Op] = {}
    region_births: set[str] = set()
    dead: set[Any] = set()

    def write_anchor(oid: str, anchor: dict[str, Any], op: Op) -> None:
        eid = anchor.get("eid")
        anchors.setdefault(oid, {})[eid] = Versioned(eid, anchor, stamp(op))

    for op in live:
        name = op["op"]
        if name == "flow.step":
            state.flow.append(op)  # 実行の記録なので、undo の影響を受けない（§15.4.6）
            continue
        if op.get("grp") in state.disabled:
            continue
        match name:
            case "sheet.set":
                _set(state.fields, op["path"], op["value"])
            case "lap.start":
                state.laps[shapes.as_int(op["lap"])] = (op["kind"], op["hlc"])
            case "region.add":
                region_births.add(op["rid"])
                fields = region_fields.setdefault(op["rid"], {})
                fields.update({k: op[k] for k in ("kind", "order", "chapter_id", "title") if op.get(k) is not None})
            case "region.set":
                _set(region_fields.setdefault(op["rid"], {}), op["path"], op["value"])
            case "ink.add":
                state.strokes[op["sid"].lower()] = op["rid"]
            case "ink.del":
                dead.update(("ink", s.lower()) for s in op.get("sids") or [])
            case "obj.add":
                oid = op["oid"].lower()
                births[oid] = op
                object_fields.setdefault(oid, {}).update({k: op[k] for k in ("size", "z", "props")})
                write_anchor(oid, op["anchor"], op)
            case "obj.set":
                oid = op["oid"].lower()
                # 1 つの op が親と子のパスを両方書いたときは、親を先に当てる
                for path in sorted(op["set"], key=lambda p: (p.count("."), p.encode())):
                    if path == "anchor":
                        write_anchor(oid, op["set"][path], op)
                    else:
                        _set(object_fields.setdefault(oid, {}), path, op["set"][path])
            case "obj.del":
                dead.add(("obj", op["oid"].lower()))
            case "ed.adopt":
                editions[op["rid"]] = op["eid"]
            case "ed.insert":
                state.inserts[op["rid"], op["iid"]] = op
            case "ed.uninsert":
                dead.add(("ins", op["rid"], op["iid"]))
            case "asset.add":
                state.assets[op["sha256"]] = op
            case _ if name.startswith("flow."):
                state.flow.append(op)

    for rid in region_births:
        state.regions[rid] = Region(rid, region_fields[rid], editions.get(rid))
    for oid, op in sorted(births.items(), key=lambda item: stamp(item[1])):
        if ("obj", oid) not in dead:
            state.objects[oid] = Object(oid, op["kind"], op["rid"], shapes.as_int(op.get("lap")), op["hlc"], object_fields[oid], anchors[oid])
    state.strokes = {s: r for s, r in state.strokes.items() if ("ink", s) not in dead}
    ordered_inserts = sorted(state.inserts.items(), key=lambda item: stamp(item[1]))
    state.inserts = {k: op for k, op in ordered_inserts if ("ins", *k) not in dead}
    return state


def undo_target(ops: Iterable[Op], device: str) -> str | None:
    """このデバイスが次に undo するグループ（§4.17）。RSFormat の `UndoStack` と同じ数え方。"""
    done: list[str] = []
    undone: list[str] = []
    seen: set[str] = set()
    for op in sorted((o for o in ops if o["hlc"].rsplit("~", 1)[1] == device), key=stamp):
        grp = op.get("grp")
        if op["op"] == "undo" and grp in done:
            done.remove(grp)
            undone.append(grp)
        elif op["op"] == "redo" and grp in undone:
            undone.remove(grp)
            done.append(grp)
        elif op["op"] not in ("undo", "redo", "flow.step") and grp and grp not in seen:
            scoped = ids.ScopedID.parse(grp)
            if not scoped or scoped.kind != "a":
                seen.add(grp)
                done.append(grp)
                undone.clear()
    return done[-1] if done else None
