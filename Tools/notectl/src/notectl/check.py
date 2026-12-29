"""`notectl validate`: Vault・シート・配送・型・運び方・単体の JSON を検証する。何も書き換えない。"""

from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import bible, delivery, flow, ids, jsonio, printdoc, shapes, smd
from .jsonio import JSONFormatError, NotectlError
from .shapes import Issue
from .sheet import Sheet
from .vault import Vault


@dataclass(frozen=True)
class Finding:
    file: str
    issue: Issue
    line: int | None = None

    @property
    def severity(self) -> str:
        return self.issue.severity

    def __str__(self) -> str:
        return f"{self.file}{f':{self.line}' if self.line else ''}: {self.issue}"

    @property
    def json(self) -> dict[str, Any]:
        out = {"severity": self.severity, "file": self.file, "line": self.line, "path": self.issue.path or None, "message": self.issue.message}
        return {k: v for k, v in out.items() if v is not None}


SHAPES = {
    "sheet": shapes.SHEET, "op": shapes.op, "print": printdoc.check, "pattern": shapes.PATTERN, "flow": shapes.FLOW,
    "delivery": shapes.DELIVERY, "book": shapes.BOOK, "routing": shapes.ROUTING, "budget": shapes.BUDGET,
}
_FORMATS = {"rs-sheet/1": "sheet", "rs-print/1": "print", "rs-pattern/1": "pattern", "rs-flow/1": "flow", "rs-routing/1": "routing",
            "rs-budget/1": "budget"}


def _warn(path: str, message: str) -> Issue:
    return Issue(path, message, "warning")


def check(path: Path, kind: str | None = None) -> list[Finding]:
    """`path` が何かを見分けて検証する。`kind` は単体の JSON の種類（見分けられないとき）。"""
    if not path.exists():
        raise NotectlError(f"無い: {path}")
    if path.is_file():
        return list(_file(path, kind))
    if (path / "vault.json").is_file():
        return list(_vault(Vault(path)))
    if (path / "sheet.json").is_file():
        return list(_sheet(path, ""))
    if (path / "pattern.json").is_file():
        return [Finding(path.name, i) for i in bible.load(path).issues]
    if (path / "flow.json").is_file():
        vault = Vault.containing(path)
        return [Finding(path.name, i) for i in flow.folder_issues(path, flow.load_vocab(vault) if vault else None)]
    if any((path / name).is_file() for name in ("delivery.json", "book.json", "blocks.jsonl")):
        return list(_delivery(path, ""))
    raise NotectlError(f"何のフォルダか分からない（vault.json・sheet.json・delivery.json などが無い）: {path}")


def _file(path: Path, kind: str | None) -> Iterator[Finding]:
    data = path.read_bytes()
    if path.suffix == ".jsonl" and kind in (None, "op"):
        for n, line in enumerate(data.split(b"\n"), 1):
            if line.strip():
                yield from (Finding(path.name, i, n) for i in _json(line, shapes.op))
        return
    if kind is None:
        try:
            value = jsonio.parse(data)
        except JSONFormatError as e:
            yield Finding(path.name, Issue("", f"JSON として読めない: {e}"))
            return
        found = value.get("format") if isinstance(value, dict) else None
        if found == delivery.FORMAT:
            kind = "delivery" if "files" in value else "book"
        elif isinstance(found, str):
            kind = _FORMATS.get(found)
        if kind is None:
            raise NotectlError(f"何のファイルか分からない（format: {found}）。--kind で指す: {' / '.join(SHAPES)}")
    yield from (Finding(path.name, i) for i in _json(data, SHAPES[kind]))


def _json(data: bytes, shape: shapes.Check) -> list[Issue]:
    out: list[Issue] = []
    try:
        shape(jsonio.parse(data), "", out)
    except JSONFormatError as e:
        out.append(Issue("", f"JSON として読めない: {e}"))
    return out


def _delivery(folder: Path, prefix: str) -> Iterator[Finding]:
    for p in delivery.validate(folder).problems:
        # 届いていないだけのものは、待てば直る
        severity = "error" if p.severity == "error" else "warning"
        yield Finding(prefix + (p.file or ""), Issue(p.path or "", f"{p.message} [{p.check}]", severity), p.line)


def _vault(vault: Vault) -> Iterator[Finding]:
    root = vault.root
    yield from (Finding("vault.json", i) for i in _json((root / "vault.json").read_bytes(), shapes.obj({"vault_id": shapes.uuid})))
    if (root / "books").is_dir():
        for folder in sorted(p for p in (root / "books").iterdir() if p.is_dir() and not p.name.startswith(".")):
            yield from _delivery(folder, f"books/{folder.name}/")
    seen: dict[str, str] = {}
    for path in vault.sheets:
        name = path.relative_to(root).as_posix()
        yield from _sheet(path, name + "/")
        try:
            book_id = jsonio.parse((path / "sheet.json").read_bytes())["book_id"]
        except (JSONFormatError, KeyError, TypeError):
            continue
        if book_id in seen:
            yield Finding(name, _warn("book_id", f"同じ本のシートが 2 つある: {seen[book_id]}"))
        seen[book_id] = name
    entries = bible.load_all(vault)
    for e in entries:
        yield from (Finding(e.path.relative_to(root).as_posix(), i) for i in e.issues)
    known = {e.path.name for e in entries}
    for e in entries:
        for link in [*e.pattern.get("parents", []), e.pattern.get("superseded_by")] if not e.has_errors else []:
            if link is not None and link not in known:
                yield Finding(e.path.relative_to(root).as_posix(), _warn("pattern.json", f"指している型が無い: {link}"))
    for name in bible.skill_names(vault):
        yield from (Finding(f"_system/skills/{name}", i) for i in bible.skill_issues(vault, name))
    vocab = flow.load_vocab(vault)
    if (flows := vault.flows / "patterns").is_dir():
        for folder in sorted(p for p in flows.iterdir() if p.is_dir() and not p.name.startswith(".")):
            yield from (Finding(folder.relative_to(root).as_posix(), i) for i in flow.folder_issues(folder, vocab))
    for name in ("routing", "budget"):
        if (path := root / f"_system/llm/{name}.json").is_file():
            yield from (Finding(path.relative_to(root).as_posix(), i) for i in _json(path.read_bytes(), SHAPES[name]))


def _sheet(path: Path, prefix: str) -> Iterator[Finding]:
    def at(name: str, issue: Issue, line: int | None = None) -> Finding:
        return Finding(prefix + name, issue, line)

    shape = _json((path / "sheet.json").read_bytes(), shapes.SHEET)
    yield from (at("sheet.json", i) for i in shape)
    if any(i.path != "format" for i in shape):
        return
    sheet = Sheet.open(path)
    if ids.sheet_id(sheet.book_id) != sheet.sheet_id:
        yield at("sheet.json", _warn("sheet_id", f"book_id から決まる値（{ids.sheet_id(sheet.book_id)}）と違う。別の端末で作ると、別のシートになる"))
    yield from (at(i.file, i.issue, i.line) for i in sheet.issues)

    seen: dict[str, Any] = {}
    for op in sheet.ops:
        if seen.setdefault(op["id"], op) != op:
            yield at("ops", Issue("id", f"同じ ID で中身の違う op がある: {op['id']}"))

    state = sheet.state
    editions: dict[str, dict[str, str]] = {}  # 版 → ブロックの表示の文字列
    for folder in sorted((path / "editions").glob("*")):
        if folder.name.startswith(".") or not folder.is_dir():
            continue
        name = f"editions/{folder.name}/print.json"
        if not (path / name).is_file():
            yield at(name, _warn("", "まだ届いていない"))
            continue
        issues = _json((path / name).read_bytes(), printdoc.check)
        yield from (at(name, i) for i in issues)
        if any(i.severity == "error" for i in issues):
            continue
        document = jsonio.parse((path / name).read_bytes())
        if document["eid"] != folder.name:
            yield at(name, Issue("eid", f"フォルダの名前と違う: {document['eid']}"))
        editions[folder.name] = {t.bid: t.text for t in smd.print_texts(document)}

    for region in state.ordered_regions():
        if region.edition and not (path / "editions" / region.edition).is_dir():
            yield at("editions", _warn(region.rid, f"現在の版がまだ届いていない: {region.edition}"))
    yield from _anchors(sheet, editions, at)
    for sha, op in state.assets.items():
        name = f"assets/{sha}.{op['ext']}"
        if not (path / name).is_file():
            yield at(name, _warn("", "まだ届いていない"))
        elif jsonio.sha256_file(path / name) != sha.lower():
            yield at(name, Issue("", "中身が名前のハッシュと違う"))


def _anchors(sheet: Sheet, editions: dict[str, dict[str, str]], at) -> Iterator[Finding]:
    """版を指すアンカーが、その版の中のものを指しているか。数え方のずれ（UTF-16 など）は、`q` との違いとして見つかる。"""
    for op in sheet.ops:
        match op["op"]:
            case "ink.add" | "obj.add": anchors = [op.get("anchor")]
            case "ink.anchor": anchors = [i.get("anchor") for i in op.get("items") or [] if isinstance(i, dict)]
            case "obj.set": anchors = [op["set"].get("anchor")] if isinstance(op.get("set"), dict) else []
            case _: continue
        for a in anchors:
            broken: list[Issue] = []
            shapes.anchor(a, "anchor", broken)
            if a is None or broken or a["k"] not in ("block", "text") or (blocks := editions.get(a["eid"])) is None:
                continue
            where = f"ops（{op['id']}）"
            if (text := blocks.get(a["bid"])) is None:
                yield at(where, _warn("anchor.bid", f"版 {a['eid']} に無いブロック: {a['bid']}"))
            elif a["k"] == "text":
                start, end = map(shapes.as_int, a["r"])
                if end > len(text):
                    yield at(where, _warn("anchor.r", f"本文（{len(text)} 文字）の外を指している: {a['r']}"))
                elif a.get("q") is not None and text[start:end] != a["q"]:
                    yield at(where, _warn("anchor.r", f"範囲の文字（{text[start:end]}）が q（{a['q']}）と違う"))
