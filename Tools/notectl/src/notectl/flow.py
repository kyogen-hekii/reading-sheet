"""運び方（§15.4）。実行中の周回への差し込み `flow.run.patch` と、パターンの検査。

確かめるのは、形・指す先・名前（事象と操作と引数）・担い手と確かめ方の組み合わせまで。引数の型や、事象から決まる `$` 変数の検査は
RSFlow が行い、通らない差し込みはアプリが採用せずに知らせる（§15.4.10）。
"""

import copy
import re
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from . import jsonio, shapes
from .jsonio import JSONFormatError, NotectlError
from .replay import State, stamp
from .shapes import Issue, type_name
from .vault import Vault


@dataclass
class Run:
    id: str
    slot: str
    lap: int | None
    pattern: tuple[str, int]
    patches: list[dict[str, Any]] = field(default_factory=list)
    ended: str | None = None


def runs(state: State) -> list[Run]:
    """シートの op から決まる実行（始まった順）。壊れた `flow.*` の op は無いものとする。"""
    out: dict[str, Run] = {}
    removed: set[tuple[str, str]] = set()
    for op in sorted(state.flow, key=stamp):  # 早い順。開始と終了は、2 台で重なったら早い方を採る
        run = out.get(op.get("run"))
        match op["op"]:
            case "flow.run.start" if isinstance(op.get("run"), str) and run is None:
                if isinstance(op.get("flow"), str) and (rev := shapes.as_int(op.get("rev"))) is not None:
                    out[op["run"]] = Run(op["run"], str(op.get("slot")), shapes.as_int(op.get("lap")), (op["flow"], rev))
            case "flow.run.unpatch":
                removed.add((op.get("run"), op.get("patch_id")))
    for op in sorted(state.flow, key=stamp):
        if (run := out.get(op.get("run"))) is None:
            continue
        match op["op"]:
            case "flow.run.switch":
                to = op.get("to")
                if isinstance(to, dict) and isinstance(to.get("flow"), str) and shapes.as_int(to.get("rev")) is not None:
                    run.pattern = (to["flow"], shapes.as_int(to["rev"]))
            case "flow.run.patch" if (run.id, op.get("patch_id")) not in removed and isinstance(op.get("edits"), list):
                run.patches.append(op)
            case "flow.run.end":
                run.ended = run.ended or str(op.get("reason"))
    return list(out.values())


def load_pattern(vault: Vault, reference: tuple[str, int]) -> dict[str, Any]:
    flow_id, rev = reference
    if not re.fullmatch(r"[A-Za-z0-9-]+", flow_id, re.ASCII):
        raise NotectlError(f"運び方の ID の形が違う: {flow_id}")
    folder = vault.flows / "patterns" / flow_id
    for path in (folder / "revisions" / f"{rev}.json", folder / "flow.json"):
        if not path.exists():
            continue
        try:
            pattern = jsonio.parse(path.read_bytes())
        except JSONFormatError as e:
            raise NotectlError(f"運び方が読めない（{path}）: {e}") from e
        issues: list[Issue] = []
        shapes.FLOW(pattern, "", issues)
        if issues:
            raise NotectlError(f"運び方の形が違う（{path}）: {issues[0]}")
        if pattern["rev"] == rev:
            return pattern
    raise NotectlError(f"運び方 {flow_id} の版 {rev} が Vault に無いので、差し込みを確かめられない")


class EditError(Exception):
    def __init__(self, path: str, message: str):
        super().__init__(message)
        self.issue = Issue(path, message)


_after = {"after": shapes.string}
_EDITS = {
    "insert": shapes.obj({"step": shapes.FLOW_STEP}, _after),
    "set": shapes.obj({"path": shapes.string, "value": shapes.any_value}, {"sid": shapes.string}),
    "disable": shapes.obj({"sid": shapes.string}),
    "enable": shapes.obj({"sid": shapes.string}),
    "move": shapes.obj({"sid": shapes.string}, _after),
}


def edit_shape(edit: Any, path: str, out: list[Issue]) -> None:
    kind = edit.get("edit") if isinstance(edit, dict) else None
    if not isinstance(kind, str) or kind not in _EDITS:
        out.append(Issue(f"{path}.edit", f"{' / '.join(_EDITS)} のどれかでなければならない（{kind}）"))
        return
    _EDITS[kind](edit, path, out)


def apply_edit(pattern: dict[str, Any], edit: dict[str, Any]) -> None:
    """`pattern` に編集を 1 つ重ねる。RSFlow の `FlowOverlay.apply` と同じ規則。"""
    steps = pattern["steps"]

    def find(sid: str, path: str = "sid") -> int:
        for i, step in enumerate(steps):
            if step["sid"] == sid:
                return i
        raise EditError(path, f"無いステップを指している: {sid}")

    def place(step: dict[str, Any], after: str | None) -> None:
        # 目印が無くなっていても、足すステップそのものは生かす（並びは表示の順番だけなので、末尾に置く）
        i = 0 if after is None else next((i + 1 for i, s in enumerate(steps) if s["sid"] == after), len(steps))
        steps.insert(i, step)

    match edit["edit"]:
        case "insert":
            step = edit["step"]
            if any(s["sid"] == step["sid"] for s in steps):
                raise EditError("step.sid", f"同じ sid のステップがある: {step['sid']}")
            place(copy.deepcopy(step), edit.get("after"))
        case "set" if edit.get("sid") is not None:
            step = steps[find(edit["sid"])]
            *parents, last = edit["path"].split(".")
            if edit["path"] == "sid":
                raise EditError("path", "sid は変えられない")
            node: Any = step
            for key in parents:
                node = node.setdefault(key, {}) if key else None
                if not isinstance(node, dict):
                    break
            if not isinstance(node, dict) or not last:
                raise EditError("path", f"書き込めない場所: {edit['path']}")
            node[last] = copy.deepcopy(edit["value"])
        case "set":
            name = edit["path"].removeprefix("params.")
            if name == edit["path"] or not name:
                raise EditError("path", f"sid が無いときは params.… だけを変えられる: {edit['path']}")
            if name not in (pattern.get("params") or {}):
                raise EditError("path", f"パターンに無い引数: {name}")
            if (old := type_name(pattern["params"][name])) != (new := type_name(edit["value"])):
                raise EditError("value", f"既定値と型が違う（{old} と {new}）")
            pattern["params"][name] = copy.deepcopy(edit["value"])
        case "disable" | "enable":
            steps[find(edit["sid"])]["enabled"] = edit["edit"] == "enable"
        case "move":
            if edit["sid"] == edit.get("after"):
                raise EditError("after", "自分の後ろには動かせない")
            i = find(edit["sid"])
            if edit.get("after") is not None:
                find(edit["after"], "after")
            place(steps.pop(i), edit.get("after"))


def pattern_issues(pattern: Any, vocab: dict[str, Any] | None) -> list[Issue]:
    out: list[Issue] = []
    shapes.FLOW(pattern, "", out)
    if out:
        return out
    if pattern["changelog"][-1]["rev"] != pattern["rev"]:
        out.append(Issue("changelog", f"最後の版（{pattern['changelog'][-1]['rev']}）が rev（{pattern['rev']}）と違う"))
    phases = {p["id"] for p in pattern.get("phases") or []}
    sids = [s["sid"] for s in pattern["steps"]]
    if vocab and vocab["format"] != pattern["requires"]["vocab"]:
        return [*out, Issue("requires.vocab", f"このアプリの語彙（{vocab['format']}）と違うので、名前は確かめない", "warning")]
    for i, step in enumerate(pattern["steps"]):
        path = f"steps[{i}]"
        if step["sid"] in sids[:i]:
            out.append(Issue(path + ".sid", f"同じ sid が 2 つある: {step['sid']}"))
        if step.get("phase") is not None and step["phase"] not in phases:
            out.append(Issue(path + ".phase", f"無い段を指している: {step['phase']}"))
        _role_issues(step, path, vocab, out)
        for name in dict.fromkeys(_params([step.get("if"), step.get("do"), step.get("offer")])):
            if name not in (pattern.get("params") or {}):
                out.append(Issue(path, f"既定値の無い引数: $params.{name}"))
        for at, trigger in [("on", step["on"])] + [(f"done_on[{n}]", t) for n, t in enumerate(step.get("done_on") or [])]:
            _trigger_issues(trigger, f"{path}.{at}", sids, vocab, out)
        for n, call in enumerate(step.get("do") or []) if vocab else []:
            action = next((a for a in vocab["actions"] if a["name"] == call["action"]), None)
            if action is None:
                out.append(Issue(f"{path}.do[{n}].action", f"このアプリの知らない操作なので、このステップは止まる: {call['action']}", "warning"))
                continue
            args = call.get("args") or {}
            out += [Issue(f"{path}.do[{n}].args.{a}", "必須の引数が無い") for a in action["args"] if a not in args]
    return out


def _role_issues(step: dict[str, Any], path: str, vocab: dict[str, Any] | None, out: list[Issue]) -> None:
    """担い手（actor）と確かめ方（confirm）と操作の組み合わせ。"""
    actions, by_user = step.get("do") or [], step["actor"] == "user"
    if step["confirm"] == "none":
        if actions:
            out.append(Issue(path + ".confirm", "none は記録だけなので、do を持てない"))
        if not by_user:
            out.append(Issue(path + ".confirm", "none はユーザーのステップにだけ使える"))
    elif step["confirm"] == "chip" and step.get("offer") is None:
        out.append(Issue(path + ".offer", "チップには offer（文言と場所）が要る"))
    elif not actions and not by_user:
        out.append(Issue(path + ".do", "アプリか LLM のステップには操作が要る"))
    if step.get("done_on") and not by_user:
        out.append(Issue(path + ".done_on", "done_on はユーザーのステップにだけ使える"))
    costly = {a["name"] for a in vocab["actions"] if a.get("cost") == "llm"} if vocab else set()
    if step["actor"] == "app" and (found := next((a["action"] for a in actions if a["action"] in costly), None)):
        out.append(Issue(path + ".actor", f"費用のかかる操作（{found}）を含むステップの担い手は llm"))


def _params(value: Any) -> Iterator[str]:
    """`$params.<名前>` で読んでいる引数。"""
    if isinstance(value, str) and value.startswith("$params."):
        yield value.removeprefix("$params.")
    for child in value.values() if isinstance(value, dict) else value if isinstance(value, list) else ():
        yield from _params(child)


def _trigger_issues(trigger: dict[str, Any], path: str, sids: list[str], vocab: dict[str, Any] | None, out: list[Issue]) -> None:
    where = trigger.get("where") or {}
    if trigger["event"] == "step.ended" and isinstance(sid := where.get("sid"), str) and not sid.startswith("$") and sid not in sids:
        out.append(Issue(path + ".where.sid", f"無いステップを指している: {sid}"))
    if vocab is None:
        return
    event = next((e for e in vocab["events"] if e["name"] == trigger["event"]), None)
    if event is None:
        out.append(Issue(path + ".event", f"語彙に無い事象: {trigger['event']}"))
    elif trigger["event"] != "step.ended":  # step.ended は、終わったステップを始めた事象の引数も持つ
        out += [Issue(f"{path}.where.{k}", f"{trigger['event']} に無い引数") for k in where if k not in event["args"]]


_VOCAB = shapes.obj({
    "format": shapes.string,
    "events": shapes.array(shapes.obj({"name": shapes.string, "args": shapes.mapping(shapes.any_value)})),
    "actions": shapes.array(shapes.obj({"name": shapes.string, "args": shapes.mapping(shapes.any_value)})),
})


def load_vocab(vault: Vault) -> dict[str, Any] | None:
    """アプリが書き出した語彙。無いか読めなければ、名前は確かめられない。"""
    try:
        vocab = jsonio.parse((vault.flows / "vocab.json").read_bytes())
    except (OSError, JSONFormatError):
        return None
    issues: list[Issue] = []
    _VOCAB(vocab, "", issues)
    return None if issues else vocab


def check_edits(run: Run, pattern: dict[str, Any], edits: Any, vocab: dict[str, Any] | None) -> list[Issue]:
    """差し込みを、いま効いている定義に重ねて確かめる。もとからある問題は、差し込みのせいにしない。"""
    out: list[Issue] = []
    shapes.array(edit_shape, 1)(edits, "edits", out)
    if out:
        return out
    base = copy.deepcopy(pattern)
    for patch in run.patches:
        trial = copy.deepcopy(base)
        for edit in patch["edits"]:
            broken: list[Issue] = []
            edit_shape(edit, "", broken)
            try:
                if not broken:
                    apply_edit(trial, edit)
            except EditError:
                pass  # 対象が無くなった編集だけを飛ばす
        if not any(i.severity == "error" for i in pattern_issues(trial, vocab)):
            base = trial
    known = {str(i) for i in pattern_issues(base, vocab)}
    for i, edit in enumerate(edits):
        if edit["edit"] == "insert" and not re.fullmatch(r"u-[0-9]+", edit["step"]["sid"], re.ASCII):
            out.append(Issue(f"edits[{i}].step.sid", f"足すステップの sid は u-<番号> の形にする: {edit['step']['sid']}"))
        try:
            apply_edit(base, edit)
        except EditError as e:
            out.append(Issue(f"edits[{i}].{e.issue.path}", e.issue.message))
    return out + [i for i in pattern_issues(base, vocab) if str(i) not in known]


def folder_issues(folder: Path, vocab: dict[str, Any] | None) -> list[Issue]:
    try:
        pattern = jsonio.parse((folder / "flow.json").read_bytes())
    except OSError:
        return [Issue("flow.json", "ファイルが無い")]
    except JSONFormatError as e:
        return [Issue("flow.json", f"JSON として読めない: {e}")]
    issues = pattern_issues(pattern, vocab)
    if isinstance(pattern, dict) and isinstance(pattern.get("id"), str) and pattern["id"] != folder.name:
        issues.append(Issue("id", f"置き場所の名前（{folder.name}）と違う"))
    return [Issue(f"flow.json {i.path}".rstrip(), i.message, i.severity) for i in issues]
