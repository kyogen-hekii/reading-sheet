"""型コレクション（§7）とスキル文書（§7.11）の編集補助。

型の中身は `pattern.json`・`skeleton.json` をテキストエディタで直す。ここが受け持つのは、その後の手続き（検査、版を上げる、
理由を残す、写しを取る、一覧を作り直す）である。検査は RKBible の `Pattern.problems()`・`Skeleton.problems()` に合わせてある。
"""

import re
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

from . import ids, jsonio, printdoc, shapes
from .jsonio import JSONFormatError, NotectlError
from .shapes import Issue
from .vault import Vault

STATUSES = ("active", "paused", "retired")
_ELEMENTS = {f"E{n}" for n in range(1, 13)}
_REPEATABLE = {"cases": {"items"}, "steps": {"items"}, "list": {"items"}, "strip": {"frames"}, "figtable": {"cols", "rows"}, "example": {"solutions"}}
_STATS = shapes.obj({k: shapes.integer(0) for k in ("offered", "used", "adopted", "akapen_marks")}, {"last_used_at": shapes.string})


@dataclass
class Entry:
    path: Path
    pattern: dict[str, Any]
    skeleton: Any
    issues: list[Issue] = field(default_factory=list)

    @property
    def id(self) -> str:
        return self.pattern["id"]

    @property
    def has_errors(self) -> bool:
        return any(i.severity == "error" for i in self.issues)

    def revision(self, rev: int) -> Path:
        return self.path / "revisions" / f"{rev}.json"


def _number(value: float) -> str:
    return str(int(value)) if float(value).is_integer() else str(value)


def _handout_uri(place: dict[str, Any]) -> str:
    box = place.get("bbox")
    return f"rs://origin/{place['doc']}#page={place['page']}" + ("&bbox=" + ",".join(map(_number, box)) if box else "")


def pattern_issues(p: Any) -> list[Issue]:
    out: list[Issue] = []
    shapes.PATTERN(p, "", out)
    if isinstance(p, dict):
        _STATS(p.get("stats"), "stats", out)
    if out:
        return out  # 形が違えば、その先は調べられない

    def bad(path: str, message: str) -> None:
        out.append(Issue(path, message))

    out += [Issue("elements", f"知らない要素: {e}") for e in p["elements"] if e not in _ELEMENTS]
    if [c["rev"] for c in p["changelog"]] != list(range(1, p["rev"] + 1)):
        bad("changelog", f"1 から rev（{p['rev']}）まで、版ごとに 1 つ要る")
    if p.get("superseded_by") is not None and p["status"] != "retired":
        bad("superseded_by", "後継を指せるのは引退した型だけ")
    o, status = p["origin"], p["status"]
    if o["kind"] == "handout":
        shapes.string(o.get("candidate_id"), "origin.candidate_id", out)
        more = o.get("more") if isinstance(o.get("more"), list) else []
        for i, place in enumerate([o, *more]):
            path = "origin" if i == 0 else f"origin.more[{i - 1}]"
            before = len(out)
            if i:
                shapes.obj({"relation": shapes.one_of("continuation", "instance"), "doc": shapes.string, "doc_sha256": shapes.sha256,
                            "page": shapes.integer(1), "bbox": shapes.numbers(4), "uri": shapes.string})(place, path, out)
            if len(out) > before:
                continue
            if place["uri"] != _handout_uri(place):
                bad(path + ".uri", f"doc・page・bbox と合わない（{_handout_uri(place)} のはず）")
            if (box := place.get("bbox")) and (min(box[0], box[1]) < 0 or min(box[2], box[3]) <= 0):
                bad(path + ".bbox", "矩形がページの外か、大きさが無い")
        if status == "withdrawn":
            bad("status", "withdrawn は、昇格した型の指名を取り消したときだけ")
        if status not in ("candidate", "rejected"):
            for key in ("bbox", "doc_sha256", "registered_at", "registered_by"):
                if o.get(key) is None:
                    bad(f"origin.{key}", "登録した型には要る")
    else:
        for key in ("book_title", "nominated_by"):
            shapes.string(o.get(key), f"origin.{key}", out)
        shapes.lap_kind(o.get("lap_kind"), "origin.lap_kind", out)
        if status in ("candidate", "rejected"):
            bad("status", f"{status} は初期在庫だけの状態")
        if not o["uri"].startswith(f"rs://sheet/{o['sheet_id']}/r/{o['rid']}"):
            bad("origin.uri", "sheet_id・rid と合わない")
        if not any(o.get(k) for k in ("bids", "sids", "oids")):
            bad("origin", "出所の部分（bids・sids・oids）が空")
    return out


def skeleton_issues(s: Any) -> list[Issue]:
    """骨格（rs-skeleton/1）。rs-print/1 のブロック列で、内容が役割名（`〈…〉`）になっている。

    役割名を仮の値に、省いた `bid` を仮の番号に置き換えてから、版と同じ検査に通す。
    """
    out: list[Issue] = []
    shapes.obj({"format": shapes.one_of("rs-skeleton/1"), "blocks": shapes.array(shapes.obj({"k": shapes.string}), 1)})(s, "", out)
    if out:
        return out
    count = 0

    def fill(node: Any, path: str, key: str | None = None) -> Any:
        nonlocal count
        if isinstance(node, list):
            return [fill(v, f"{path}[{i}]", key) for i, v in enumerate(node)]
        if isinstance(node, str):
            return "obj:" + node if key in ("fig", "ref") and node.startswith("〈") else node
        if not isinstance(node, dict):
            return node
        for name in ("src", "lineage"):
            if node.get(name):
                out.append(Issue(f"{path}.{name}", "骨格に出典や系譜が残っている"))
        filled = {k: fill(v, f"{path}.{k}", k) for k, v in node.items() if k != "repeat"}
        if not filled.get("bid"):
            count += 1
            filled["bid"] = f"〈{count}〉"
        return filled

    for i, block in enumerate(s["blocks"]):
        repeat = block.get("repeat")
        if repeat is not None and not (isinstance(repeat, str) and repeat in _REPEATABLE.get(block["k"], ())):
            out.append(Issue(f"blocks[{i}].repeat", f"{block['k']} の「{repeat}」は繰り返せない"))
    found: list[Issue] = []
    blocks = fill(s["blocks"], "blocks")
    printdoc.check({"format": "rs-print/1", "eid": "-", "rid": "-", "sections": [{"sid": "-", "blocks": blocks}]}, "", found)
    return out + [Issue(i.path.removeprefix("sections[0]."), i.message, i.severity) for i in found]


def load(path: Path) -> Entry:
    """型を 1 つ読んで検査する。読めなければ `issues` に理由が入る。"""
    entry = Entry(path, {}, None)

    def read(name: str) -> Any:
        try:
            return jsonio.parse((path / name).read_bytes())
        except OSError:
            entry.issues.append(Issue(name, "ファイルが無い"))
        except JSONFormatError as e:
            entry.issues.append(Issue(name, f"JSON として読めない: {e}"))
        return None

    if (pattern := read("pattern.json")) is None:
        return entry
    entry.issues += [Issue(f"pattern.json {i.path}".rstrip(), i.message, i.severity) for i in pattern_issues(pattern)]
    if isinstance(pattern, dict):
        entry.pattern = pattern
    if entry.has_errors:
        return entry
    if pattern["id"] != path.name:
        entry.issues.append(Issue("pattern.json id", f"置き場所の名前（{path.name}）と違う"))
    name = pattern["skeleton"]
    if "/" in name or name.startswith("."):
        entry.issues.append(Issue("pattern.json skeleton", "骨格は同じフォルダのファイル名で書く"))
        return entry
    if (skeleton := read(name)) is None:
        return entry
    entry.skeleton = skeleton
    entry.issues += [Issue(f"{name} {i.path}".rstrip(), i.message, i.severity) for i in skeleton_issues(skeleton)]
    if entry.has_errors or pattern["status"] in ("candidate", "rejected"):
        return entry
    for rev in range(1, pattern["rev"] + 1):
        place = f"revisions/{rev}.json"
        try:
            copied = _copy(entry, rev)
        except NotectlError:
            entry.issues.append(Issue(place, "版の写しが壊れている", "warning"))
            continue
        if copied is None:
            entry.issues.append(Issue(place, "版の写しが無い", "warning"))
        elif rev == pattern["rev"] and _content(copied["pattern"], copied["skeleton"]) != _content(pattern, skeleton):
            entry.issues.append(Issue(place, "今の中身と違う。直したのなら `notectl patterns commit` で版を上げる", "warning"))
    return entry


def load_all(vault: Vault) -> list[Entry]:
    if not vault.patterns.is_dir():
        return []
    return [load(p) for p in sorted(vault.patterns.iterdir()) if p.is_dir() and not p.name.startswith(".")]


def _content(pattern: dict[str, Any], skeleton: Any) -> Any:
    """版を上げるかどうかを決める中身。使われた回数は、型を直したことにはならない。"""
    return {k: v for k, v in pattern.items() if k not in ("stats", "rev", "changelog") and v is not None}, skeleton


# --- 版を上げる


def find(vault: Vault, pattern_id: str) -> Path:
    path = vault.patterns / pattern_id
    if not re.fullmatch(r"[A-Za-z0-9-]+", pattern_id, re.ASCII) or not path.is_dir():
        raise NotectlError(f"型が無い: {pattern_id}")
    return path


def _copy(entry: Entry, rev: int) -> Any:
    """版の写し。無ければ None。"""
    file = entry.revision(rev)
    if not file.exists():
        return None
    try:
        value = jsonio.parse(file.read_bytes())
        if value["pattern"]["id"] == entry.id and value["pattern"]["rev"] == rev and "skeleton" in value:
            return value
    except (JSONFormatError, KeyError, TypeError):
        pass
    raise NotectlError(f"版の写しが壊れているので、何を直したか分からない: {file}")


def commit(vault: Vault, pattern_id: str, reason: str, *, status: str | None = None, superseded_by: str | None = None) -> tuple[str, int]:
    """手で直した型を、新しい版にする。返すのは結果（`unchanged`・`copied`・`committed`）と版。"""
    path = find(vault, pattern_id)
    file = path / "pattern.json"
    before = file.read_bytes() if file.exists() else None
    entry = load(path)
    _refuse(entry.issues)
    rev, result = entry.pattern["rev"], "unchanged"
    if (last := _copy(entry, rev)) is None:
        # 前の中身が残っていないので、差は分からない。まず今の版の写しを取る（版と理由を手で書いてあった場合は、これで揃う）
        last = {"pattern": entry.pattern, "skeleton": entry.skeleton}
        jsonio.replace_checked(entry.revision(rev), jsonio.pretty(last), None)
        result = "copied"

    pattern = dict(entry.pattern)
    if status:
        if superseded_by:
            find(vault, superseded_by)
        pattern |= {"status": status, "superseded_by": superseded_by}
    if _content(pattern, entry.skeleton) != _content(last["pattern"], last["skeleton"]):
        rev, result = rev + 1, "committed"
        change = {"rev": rev, "at": ids.timestamp(ids.local_now()), "by": "user", "reason": reason}
        pattern |= {"rev": rev, "changelog": [*pattern["changelog"], change]}
        _refuse(pattern_issues(pattern))
        # 先に pattern.json を書く。途中で止まっても、写しが無いだけになり、もう一度 commit すれば揃う
        jsonio.replace_checked(file, jsonio.pretty(pattern), before)
        jsonio.replace_checked(entry.revision(rev), jsonio.pretty({"pattern": pattern, "skeleton": entry.skeleton}), None)
    write_lists(vault)
    return result, rev


def _refuse(issues: list[Issue]) -> None:
    if errors := [i for i in issues if i.severity == "error"]:
        raise NotectlError("直してからやり直す:\n" + "\n".join(f"  {i}" for i in errors))


# --- 人が読む一覧（生成物）


def _cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def index(entries: list[Entry]) -> str:
    titles = {"active": "使う型", "paused": "休ませている型", "candidate": "登録前の候補", "retired": "引退した型",
              "rejected": "登録しなかった候補", "withdrawn": "指名を取り消した型"}
    out = "# 型の一覧\n\n作り直されるファイルです。直すときは `patterns/<ID>/pattern.json` を編集します。\n"
    readable = [e.pattern for e in entries if not e.has_errors]
    for status, title in titles.items():
        chosen = [p for p in readable if p["status"] == status]
        if not chosen:
            continue
        out += f"\n## {title}\n\n| ID | 名前 | 単位 | 版 | 出所 | 使った回数 | 説明 |\n|---|---|---|---|---|---|---|\n"
        for p in chosen:
            o = p["origin"]
            origin = f"{o['doc']} p.{o['page']}" if o["kind"] == "handout" else f"『{o['book_title']}』{o['rid']}"
            out += f"| {p['id']} | {_cell(p['name'])} | {p['level']} | {p['rev']} | {_cell(origin)} | {p['stats']['used']} | {_cell(p['description'])} |\n"
    if broken := [e for e in entries if e.has_errors]:
        out += "\n## 読めない型\n\n" + "".join(f"- {e.path.name}: {_cell(str(e.issues[0]))}\n" for e in broken)
    return out


_LINE = re.compile(r"- (\S+) 〔(型|スキル) ([A-Za-z0-9_-]+).*")


def changelog(entries: list[Entry], old: str, added: tuple[str, ...] = ()) -> str:
    """型の行は、型の `changelog` から作り直す。スキルの理由はほかに記録が無いので、前の一覧の行を残す（読めない型の行も）。"""
    lines: list[tuple[str, str]] = []
    readable = {e.id: e.pattern for e in entries if not e.has_errors}
    for p in readable.values():
        for c in p["changelog"]:
            cases = "、" + "・".join(c["cases"]) if c.get("cases") else ""
            lines.append((c["at"], f"- {c['at']} 〔型 {p['id']}「{_cell(p['name'])}」〕rev {c['rev']}: {_cell(c['reason'])}（{c['by']}{cases}）"))
    for line in (*old.splitlines(), *added):
        if (m := _LINE.fullmatch(line)) and not (m[2] == "型" and m[3] in readable):
            lines.append((m[1], line))

    def when(item: tuple[str, str]) -> float:
        # 時差の違う書き方が混ざっても、時刻の順に並べる
        return datetime.fromisoformat(item[0]).timestamp() if ids.is_timestamp(item[0]) else 0

    lines.sort(key=when, reverse=True)
    return "# 型とスキルの変更履歴\n\n作り直されるファイルです。新しい順。\n\n" + "".join(line + "\n" for _, line in lines)


def write_lists(vault: Vault, *added: str) -> None:
    """INDEX.md と CHANGELOG.md を作り直す。"""
    entries = load_all(vault)
    for name, make in (("INDEX.md", lambda old: index(entries)), ("CHANGELOG.md", lambda old: changelog(entries, old, added))):
        path = vault.patterns.parent / name
        old = path.read_bytes() if path.exists() else None
        new = make(old.decode("utf-8", "replace") if old else "").encode()
        if new != old:
            jsonio.replace_checked(path, new, old)


# --- スキル

_RULES = "学んだ規則"
_HEADING = re.compile(r"(#{1,6})\s+(.*)")


def skill_file(vault: Vault, name: str) -> Path:
    path = vault.skills / name / "SKILL.md"
    if not re.fullmatch(r"[A-Za-z0-9_-]+", name, re.ASCII) or not path.is_file():
        raise NotectlError(f"スキルが無い: {name}")
    return path


def skill_names(vault: Vault) -> list[str]:
    return sorted(p.parent.name for p in vault.skills.glob("*/SKILL.md"))


def skill_issues(vault: Vault, name: str) -> list[Issue]:
    folder = vault.skills / name
    out: list[Issue] = []
    try:
        text = (folder / "SKILL.md").read_bytes().decode("utf-8")
        if not text.strip():
            out.append(Issue("SKILL.md", "空になっている"))
        elif _rules_section(text.split("\n")) is None:
            out.append(Issue("SKILL.md", f"「{_RULES}」の節が無い（add-rule が作る）", "warning"))
    except UnicodeDecodeError:
        out.append(Issue("SKILL.md", "UTF-8 として正しくない"))
    if (marks := folder / "marks.json").exists():
        try:
            jsonio.parse(marks.read_bytes())
        except JSONFormatError as e:
            out.append(Issue("marks.json", f"JSON として読めない: {e}"))
    return out


def _rules_section(lines: list[str]) -> tuple[int, int] | None:
    """「学んだ規則」の節の、見出しの行と終わりの行。"""
    start = level = None
    fenced = False
    for i, line in enumerate(lines):
        if line.lstrip().startswith("```"):
            fenced = not fenced
        if fenced or not (m := _HEADING.fullmatch(line)):
            continue
        if start is None:
            if _RULES in m[2]:
                start, level = i, len(m[1])
        elif len(m[1]) <= level:
            return start, i
    return (start, len(lines)) if start is not None else None


def add_rule(vault: Vault, name: str, rule: str, case: str | None) -> str:
    """「学んだ規則」の節の終わりに、日付とケースの ID を付けて足す（§7.11）。"""
    path = skill_file(vault, name)
    if issues := [i for i in skill_issues(vault, name) if i.severity == "error"]:
        raise NotectlError(str(issues[0]))
    rule = " ".join(rule.split())
    if not rule:
        raise NotectlError("規則が空")
    data = path.read_bytes()
    text = data.decode("utf-8")
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.replace("\r\n", "\n").rstrip("\n").split("\n")
    added = f"- {ids.local_now():%Y-%m-%d} {rule}" + (f"（{case}）" if case else "")
    if (section := _rules_section(lines)) is None:
        lines += ["", f"## {_RULES}", ""]
        section = len(lines) - 2, len(lines)
    end = section[1]
    while end > section[0] + 1 and not lines[end - 1].strip():
        end -= 1
    lines[end:end] = [added] if end > section[0] + 1 else ["", added]
    jsonio.replace_checked(path, (newline.join(lines) + newline).encode(), data)
    commit_skill(vault, name, f"規則を足した: {rule}" + (f"（{case}）" if case else ""))
    return added


def commit_skill(vault: Vault, name: str, reason: str) -> str:
    """スキルを直した理由を CHANGELOG.md に残す。版はハッシュで表す（§7.11）。"""
    path = skill_file(vault, name)
    if issues := [i for i in skill_issues(vault, name) if i.severity == "error"]:
        raise NotectlError(str(issues[0]))
    digest = jsonio.sha256_file(path)[:12]
    line = f"- {ids.timestamp(ids.local_now())} 〔スキル {name}〕{digest}: {_cell(reason)}（user）"
    write_lists(vault, line)
    return line
