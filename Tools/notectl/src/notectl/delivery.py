"""kocr の配送フォルダの検証（§8.2〜§8.4）と、目録作り。

RKBooks の `DeliveryValidator` と同じ検査を、同じ符号（`check`）・場所（`file`・`line`・`path`）・重さで返す。
2 つがずれないことは、共通の例 `Packages/RKBooks/Tests/RKBooksTests/Fixtures/delivery-cases.json` で確かめている。
"""

import re
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from . import ids, jsonio, shapes
from .jsonio import JSONFormatError, NotectlError
from .shapes import Issue, as_int, is_number, type_name

FORMAT = "kocr-note/1"
MANIFEST = "delivery.json"
MAX_PROBLEMS_PER_CHECK = 20
BLOCK_KINDS = ("h", "p", "list", "table", "fig", "code", "math", "note", "toc", "index", "remark")

_ID = re.compile(r"[A-Za-z0-9_-]{1,64}", re.ASCII)


def is_id(text: str) -> bool:
    return _ID.fullmatch(text) is not None


@dataclass(frozen=True)
class Problem:
    check: str
    severity: str  # error / waiting / warning
    file: str | None
    message: str
    line: int | None = None
    path: str | None = None
    expected: str | None = None
    actual: str | None = None

    def __str__(self) -> str:
        place = (self.file or "") + (f":{self.line}" if self.line else "") + (f" {self.path}" if self.path else "")
        return f"[{self.check}] " + (f"{place}: " if place else "") + self.message

    @property
    def json(self) -> dict[str, Any]:
        out = {"check": self.check, "severity": self.severity, "file": self.file, "line": self.line, "path": self.path,
               "expected": self.expected, "actual": self.actual, "message": self.message}
        return {k: v for k, v in out.items() if v is not None}


@dataclass
class Report:
    manifest: dict[str, Any] | None = None
    problems: list[Problem] = field(default_factory=list)
    omitted: int = 0

    @property
    def status(self) -> str:
        severities = {p.severity for p in self.problems}
        return "invalid" if "error" in severities else "receiving" if "waiting" in severities else "complete"

    @property
    def json(self) -> dict[str, Any]:
        out: dict[str, Any] = {"status": self.status}
        if self.manifest:
            out |= {"book_id": self.manifest["book_id"], "delivery_version": as_int(self.manifest["delivery_version"])}
        return out | {
            "missing": [p.file for p in self.problems if p.severity == "waiting"],
            "hash_mismatch": [p.file for p in self.problems if p.check in ("file.hash", "file.size")],
            "problems": [p.json for p in self.problems],
            "omitted": self.omitted,
        }


def validate(directory: Path) -> Report:
    run = _Run(directory)
    run.start()
    return run.report


# --- 中身の読み取り。最初に見つかった、合わない項目で止まる（1 行につき問題は 1 つ）


class _FieldError(Exception):
    def __init__(self, path: str, message: str):
        self.path, self.message = path, message


def _object(value: Any, path: str) -> dict[str, Any]:
    if not isinstance(value, dict):
        raise _FieldError(path, f"オブジェクトでなければならない（{type_name(value)}）")
    return value


def _get(o: dict[str, Any], key: str, base: str, test, expected: str) -> Any:
    path = f"{base}.{key}" if base else key
    if key not in o:
        raise _FieldError(path, "必須の項目が無い")
    if not test(o[key]):
        raise _FieldError(path, f"{expected}でなければならない（{type_name(o[key])}）")
    return o[key]


def _str(o, key, base=""):
    return _get(o, key, base, lambda v: isinstance(v, str) and v != "", "空でない文字列")


def _int(o, key, base=""):
    return as_int(_get(o, key, base, lambda v: as_int(v) is not None, "整数"))


def _natural(o, key, base=""):
    n = _int(o, key, base)
    if n < 0:
        raise _FieldError(f"{base}.{key}" if base else key, f"0 以上でなければならない（{n}）")
    return n


def _optional(o, key, test, expected):
    return _get(o, key, "", test, expected) if o.get(key) is not None else None


type Key = tuple[int, int]


def key_text(key: Key) -> str:
    return f"{key[0]}-{key[1]}"


@dataclass(frozen=True)
class Block:
    line: int
    key: Key
    kind: str
    chapter: str | None
    text: str
    sha256: str
    figure: str | None
    cont: tuple[Key, ...]


def _read_block(value: Any, line: int) -> Block:
    o = _object(value, "")
    key = (_natural(o, "seq"), _natural(o, "idx"))
    kind = _str(o, "type")
    if kind not in BLOCK_KINDS:
        raise _FieldError("type", f"{' / '.join(BLOCK_KINDS)} のどれかでなければならない（{kind}）")
    level = _optional(o, "level", lambda v: as_int(v) is not None, "整数")
    if kind == "h" and (level or 0) < 1:
        raise _FieldError("level", "見出しには 1 以上の level が要る")
    is_text = lambda v: isinstance(v, str)
    chapter = _optional(o, "chapter_id", is_text, "文字列")
    text = _get(o, "text", "", is_text, "文字列")
    sha256 = _str(o, "sha256").lower()
    _optional(o, "printed_page", is_text, "文字列")
    figure = _optional(o, "fig_id", is_text, "文字列")
    cont = []
    for i, item in enumerate(_optional(o, "cont", lambda v: isinstance(v, list), "配列") or []):
        part = _object(item, f"cont[{i}]")
        cont.append((_natural(part, "seq", f"cont[{i}]"), _natural(part, "idx", f"cont[{i}]")))
    return Block(line, key, kind, chapter, text, sha256, figure, tuple(cont))


@dataclass(frozen=True)
class _Timing:
    chapter: str
    audio: str
    keys: tuple[Key, ...]


def _read_timing(value: Any) -> _Timing:
    o = _object(value, "")
    chapter, audio = _str(o, "chapter_id"), _str(o, "audio")
    keys, end = [], 0
    for i, item in enumerate(_get(o, "segments", "", lambda v: isinstance(v, list), "配列")):
        base = f"segments[{i}]"
        s = _object(item, base)
        keys.append((_int(s, "seq", base), _int(s, "idx", base)))
        t0, t1 = _get(s, "t0", base, is_number, "数"), _get(s, "t1", base, is_number, "数")
        if t0 < end or t0 > t1:
            raise _FieldError(base, "時刻が前の区間と重なるか、逆になっている")
        end = t1
    return _Timing(chapter, audio, tuple(keys))


class _Run:
    def __init__(self, directory: Path):
        self.directory = directory
        self.report = Report()
        self.counts: Counter[str] = Counter()

    def add(self, check: str, file: str, message: str, severity: str = "error", **place: Any) -> None:
        self.counts[check] += 1
        if severity != "waiting" and self.counts[check] > MAX_PROBLEMS_PER_CHECK:
            self.report.omitted += 1
        else:
            self.report.problems.append(Problem(check, severity, file, message, **place))

    def start(self) -> None:
        manifest = self.read_manifest()
        if manifest is None:
            return
        self.report.manifest = manifest
        self.files = {f["path"] for f in manifest["files"]}
        self.check_manifest(manifest)
        for path in unlisted(self.directory, self.files):
            self.add("file.listed", path, "目録に無いファイル（使わない）", "warning")
        if not self.check_files(manifest):
            return
        book = self.read_book(manifest)
        if book is None:
            return
        blocks = self.read_blocks()
        self.check_chapters(book)
        # 読めない行があると、それを指しているだけの正しい参照まで「無い」ことになるので、参照は調べない。
        if self.counts["block.json"] or self.counts["block.shape"]:
            return
        self.check_figures(book, blocks)
        self.check_blocks(blocks, book)
        self.check_changes(manifest, book, blocks)
        self.check_timings(book, blocks)

    # 1. 目録

    def read_manifest(self) -> dict[str, Any] | None:
        try:
            data = (self.directory / MANIFEST).read_bytes()
        except OSError:
            self.add("manifest.exists", MANIFEST, "目録がまだ無い", "waiting")
            return None
        try:
            value = jsonio.parse(data)
        except JSONFormatError as e:
            self.add("manifest.json", MANIFEST, f"JSON として読めない: {e}")
            return None
        found = value.get("format") if isinstance(value, dict) else None
        if found != FORMAT:
            self.add("manifest.format", MANIFEST, "知らない形式の版", path="format", expected=FORMAT,
                     actual=found if isinstance(found, str) else None)
            return None
        issues: list[Issue] = []
        shapes.DELIVERY(value, "", issues)
        for issue in issues:
            self.add("manifest.shape", MANIFEST, issue.message, path=issue.path)
        return None if issues else value

    def check_manifest(self, manifest: dict[str, Any]) -> None:
        book_id, folder = manifest["book_id"], self.directory.resolve().name
        if not is_id(book_id):
            self.add("manifest.book_id", MANIFEST, "book_id は英数字と - _ だけの 64 文字以内にする", path="book_id", actual=book_id)
        elif book_id != folder:
            self.add("manifest.book_id", MANIFEST, "フォルダの名前と違う", path="book_id", expected=folder, actual=book_id)
        seen = {MANIFEST}
        for i, f in enumerate(manifest["files"]):
            if f["path"] in seen:
                reason = "目録は自分自身を載せない" if f["path"] == MANIFEST else "同じファイルが 2 度載っている"
                self.add("manifest.duplicate", MANIFEST, reason, path=f"files[{i}].path", actual=f["path"])
            seen.add(f["path"])
        for name in ("book.json", "blocks.jsonl"):
            if name not in self.files:
                self.add("manifest.required", MANIFEST, "必須のファイルが目録に無い", path="files", expected=name)
        gate: Any = manifest
        for key in ("kocr", "gates", "G5"):
            gate = gate.get(key) if isinstance(gate, dict) else None
        if not isinstance(gate, str):
            self.add("manifest.gate", MANIFEST, "最終受入の記録が無い", "warning", path="kocr.gates.G5", expected="accepted")
        elif gate != "accepted":
            self.add("manifest.gate", MANIFEST, "最終受入を通っていない", path="kocr.gates.G5", expected="accepted", actual=gate)

    def check_changes(self, manifest: dict[str, Any], book: dict[str, Any], blocks: list[Block]) -> None:
        changes = manifest.get("changes")
        if changes is None:
            return

        def warn(path: str, actual: str | None, message: str) -> None:
            self.add("manifest.changes", MANIFEST, message, "warning", path="changes." + path, actual=actual)

        since, version = as_int(changes.get("since")), as_int(manifest["delivery_version"])
        if since is not None and since >= version:
            warn("since", str(since), f"この配送の版（{version}）より前でなければならない")
        for name, known in (("blocks", {key_text(b.key) for b in blocks}), ("figures", {f["fig_id"] for f in book["figures"]})):
            group = changes.get(name)
            for change, should_exist in (("added", True), ("modified", True), ("removed", False)):
                items = group.get(change) if isinstance(group, dict) else None
                for item in items if isinstance(items, list) else []:
                    item = item if isinstance(item, str) else ""
                    if (item in known) != should_exist:
                        warn(f"{name}.{change}", item, "この配送に無い" if should_exist else "消えたはずなのに、この配送にある")

    # 2. ファイル

    def check_files(self, manifest: dict[str, Any]) -> bool:
        paths = [self.directory / f["path"] for f in manifest["files"]]
        for f, path in zip(manifest["files"], paths):
            if not path.is_file():
                self.add("file.exists", f["path"], "まだ届いていない", "waiting")
        if self.report.status != "complete":
            return False
        for f, path in zip(manifest["files"], paths):
            size, expected = path.stat().st_size, f["sha256"].lower()
            if size != as_int(f["bytes"]):
                self.add("file.size", f["path"], "大きさが目録と違う", expected=str(as_int(f["bytes"])), actual=str(size))
                continue
            try:
                actual = jsonio.sha256_file(path)
            except OSError:
                self.add("file.hash", f["path"], "読めない", expected=expected)
                continue
            if actual != expected:
                self.add("file.hash", f["path"], "ハッシュが目録と違う", expected=expected, actual=actual)
        return self.report.status == "complete"

    # 3. 中身

    def read_book(self, manifest: dict[str, Any]) -> dict[str, Any] | None:
        file = "book.json"
        try:
            book = jsonio.parse((self.directory / file).read_bytes())
        except JSONFormatError as e:
            self.add("book.json", file, f"JSON として読めない: {e}")
            return None
        issues: list[Issue] = []
        shapes.BOOK(book, "", issues)
        for issue in issues:
            self.add("book.shape", file, issue.message, path=issue.path)
        if issues:
            return None
        capture = book["capture"]
        if capture["first_seq"] > capture["last_seq"]:
            self.add("book.shape", file, "範囲の始まりが終わりより後にある", path="capture")
            return None
        for i, chapter in enumerate(book["chapters"]):
            if chapter["seq_start"] > chapter["seq_end"]:
                self.add("book.chapter", file, "範囲の始まりが終わりより後にある", path=f"chapters[{i}]")
                return None
        book["chapters"].sort(key=lambda c: c["index"])
        if book["book_id"] != manifest["book_id"]:
            self.add("book.book_id", file, "目録の book_id と違う", path="book_id", expected=manifest["book_id"], actual=book["book_id"])
        return book

    def read_blocks(self) -> list[Block]:
        file = "blocks.jsonl"
        out: list[Block] = []
        for number, line in enumerate((self.directory / file).read_bytes().split(b"\n"), 1):
            if not line.strip(b" \t\r"):
                continue
            try:
                block = _read_block(jsonio.parse(line), number)
            except JSONFormatError as e:
                self.add("block.json", file, f"JSON として読めない: {e}", line=number)
            except _FieldError as e:
                self.add("block.shape", file, e.message, line=number, path=e.path)
            else:
                if (actual := jsonio.sha256(block.text.encode())) != block.sha256:
                    self.add("block.hash", file, "text のハッシュと違う", line=number, path="sha256", expected=actual, actual=block.sha256)
                out.append(block)
        if not out and not self.counts["block.json"] and not self.counts["block.shape"]:
            self.add("block.shape", file, "ブロックが 1 つも無い")
        return out

    def check_chapters(self, book: dict[str, Any]) -> None:
        file, capture = "book.json", book["capture"]
        seen: set[str] = set()
        previous: dict[str, Any] | None = None
        for c in book["chapters"]:
            cid, path = c["chapter_id"], f"chapters[{c['chapter_id']}]"
            first, last = c["seq_start"], c["seq_end"]
            if not is_id(cid):
                self.add("book.chapter", file, "chapter_id は英数字と - _ だけの 64 文字以内にする", path=path, actual=cid)
            if cid in seen:
                self.add("book.chapter", file, "同じ chapter_id が 2 つある", path=path, actual=cid)
            seen.add(cid)
            if previous:
                if previous["index"] == c["index"]:
                    self.add("book.chapter", file, f"章 {previous['chapter_id']} と index が同じで、順番が決まらない",
                             path=path + ".index", actual=str(c["index"]))
                if first < previous["seq_end"]:
                    self.add("book.chapter", file, f"前の章 {previous['chapter_id']}（{previous['seq_end']} まで）と重なる", "warning",
                             path=path + ".seq_start", actual=str(first))
            if first < capture["first_seq"] or last > capture["last_seq"]:
                self.add("book.chapter", file, "capture の範囲の外にある", "warning", path=path,
                         expected=f"{capture['first_seq']}...{capture['last_seq']}", actual=f"{first}...{last}")
            for name in ("md", "audio", "timing"):
                if c.get(name) is not None and c[name] not in self.files:
                    self.add("book.file", file, "目録に無いファイルを指している", path=f"{path}.{name}", actual=c[name])
            previous = c

    def check_figures(self, book: dict[str, Any], blocks: list[Block]) -> None:
        file = "book.json"
        chapters, keys = {c["chapter_id"] for c in book["chapters"]}, {b.key for b in blocks}
        seen: set[str] = set()
        for f in book["figures"]:
            fid, path = f["fig_id"], f"figures[{f['fig_id']}]"
            expected = f"f{as_int(f['seq']):04d}-{as_int(f['order'])}"
            anchor = (as_int(f["anchor"]["seq"]), as_int(f["anchor"]["idx"]))
            if fid != expected:
                self.add("book.figure", file, "fig_id は f<seq 4 桁>-<ページ内の順番>", path=path + ".fig_id", expected=expected, actual=fid)
            if fid in seen:
                self.add("book.figure", file, "同じ fig_id が 2 つある", path=path, actual=fid)
            seen.add(fid)
            if f["chapter_id"] not in chapters:
                self.add("book.figure", file, "無い章を指している", path=path + ".chapter_id", actual=f["chapter_id"])
            if f["file"] not in self.files:
                self.add("book.file", file, "目録に無いファイルを指している", path=path + ".file", actual=f["file"])
            if anchor not in keys:
                self.add("book.figure", file, "無いブロックを指している", path=path + ".anchor", actual=key_text(anchor))

    def check_blocks(self, blocks: list[Block], book: dict[str, Any]) -> None:
        def add(check: str, block: Block, path: str, actual: str | None, message: str, severity: str = "error") -> None:
            self.add(check, "blocks.jsonl", message, severity, line=block.line, path=path, actual=actual)

        chapters: dict[str, dict[str, Any]] = {}
        for c in book["chapters"]:
            chapters.setdefault(c["chapter_id"], c)
        figures = {f["fig_id"] for f in book["figures"]}
        continued: dict[Key, bool] = {}
        for b in blocks:
            continued.setdefault(b.key, bool(b.cont))
        seen: set[Key] = set()
        claimed: set[Key] = set()
        last: Key | None = None
        for b in blocks:
            if b.key in seen:
                add("block.key", b, "seq", key_text(b.key), "同じキー（seq-idx）が 2 つある")
            seen.add(b.key)
            if last and b.key < last:
                add("block.order", b, "seq", key_text(b.key), f"前の行（{key_text(last)}）より前のブロック。本文の順に並べ直して読む", "warning")
            last = b.key
            if b.chapter is not None:
                if (chapter := chapters.get(b.chapter)) is None:
                    add("block.chapter", b, "chapter_id", b.chapter, "無い章を指している")
                elif not chapter["seq_start"] <= b.key[0] <= chapter["seq_end"]:
                    add("block.chapter", b, "chapter_id", b.chapter,
                        f"ページ {b.key[0]} は、この章の範囲（{chapter['seq_start']}...{chapter['seq_end']}）の外", "warning")
            if b.figure is None:
                if b.kind == "fig":
                    add("block.figure", b, "fig_id", None, "図のブロックには fig_id が要る")
            elif b.figure not in figures:
                add("block.figure", b, "fig_id", b.figure, "book.json に無い図を指している")
            for part in b.cont:
                match continued.get(part):
                    case None: reason = "無いブロックを続きにしている"
                    case True: reason = "続きのブロックが、さらに cont を持っている。代表のブロックに全部を並べる"
                    case _ if part <= b.key: reason = "続きは後ろのブロックでなければならない"
                    case _: reason = "2 つのブロックの続きになっている" if part in claimed else None
                if reason:
                    add("block.cont", b, "cont", key_text(part), reason)
                elif part > b.key:
                    claimed.add(part)

    def check_timings(self, book: dict[str, Any], blocks: list[Block]) -> None:
        """時刻対応は任意なので、壊れていても本は取り込む（§8.4）。"""
        keys = {b.key for b in blocks}
        for c in book["chapters"]:
            if (file := c.get("timing")) is None:
                continue

            def warn(message: str, path: str | None = None, **values: Any) -> None:
                self.add("timing", file, message, "warning", path=path, **values)

            try:
                timing = _read_timing(jsonio.parse((self.directory / file).read_bytes()))
            except _FieldError as e:
                warn(e.message, e.path)
                continue
            except (JSONFormatError, OSError) as e:
                warn(f"読めない: {e}")
                continue
            if timing.chapter != c["chapter_id"]:
                warn("章が違う", "chapter_id", expected=c["chapter_id"], actual=timing.chapter)
            if timing.audio != c.get("audio"):
                warn("book.json の音声と違う", "audio", expected=c.get("audio"), actual=timing.audio)
            for i, key in enumerate(timing.keys):
                if key not in keys:
                    warn("無いブロックを指している", f"segments[{i}]", actual=key_text(key))


def _walk(directory: Path) -> list[str]:
    """フォルダの中のファイルの相対パス。隠しファイルと、OS が勝手に置くものは除く。"""
    out = []
    for path in directory.rglob("*"):
        parts = path.relative_to(directory).parts
        if not any(p.startswith(".") or p in ("desktop.ini", "Thumbs.db") for p in parts) and not path.is_dir():
            out.append("/".join(parts))
    return sorted(out)


def unlisted(directory: Path, listed: set[str]) -> list[str]:
    return [p for p in _walk(directory) if p not in listed and p != MANIFEST]


# --- 目録作り


def seal(directory: Path, book_id: str | None = None) -> tuple[dict[str, Any], bool]:
    """今あるファイルから目録を作り直す。ファイルがどれも変わっていなければ書かない。返すのは目録と、書いたかどうか。

    手で直した配送や、kocr の deliver を通さない配送のためのもの。受入の記録（`kocr`）は前の目録のものを引き継ぎ、作り出さない。
    変更の一覧（`changes`）は前の版の中身が残っていないと作れないので載せない（RKBooks は手元の版と比べて求める）。
    """
    if not directory.is_dir():
        raise NotectlError(f"フォルダが無い: {directory}")
    path = directory / MANIFEST
    previous, data = {}, None
    if path.exists():
        data = path.read_bytes()
        try:
            previous = jsonio.parse(data)
        except JSONFormatError as e:
            raise NotectlError(f"今の {MANIFEST} が読めない。版の番号が分からないので、直すか消してからやり直す: {e}") from e
        issues: list[Issue] = []
        shapes.DELIVERY(previous, "", issues)
        if issues:
            raise NotectlError(f"今の {MANIFEST} の形が違う: {issues[0]}")
    files = [{"path": p, "sha256": jsonio.sha256_file(directory / p), "bytes": (directory / p).stat().st_size}
             for p in _walk(directory) if p != MANIFEST]
    if not files:
        raise NotectlError(f"載せるファイルが無い: {directory}")
    book_id = book_id or previous.get("book_id") or directory.resolve().name

    def signature(items: list[dict[str, Any]]) -> set[tuple[str, str]]:
        return {(f["path"], f["sha256"].lower()) for f in items}

    if previous and previous["book_id"] == book_id and signature(previous["files"]) == signature(files):
        return previous, False
    manifest = {"format": FORMAT, "book_id": book_id, "delivery_version": as_int(previous.get("delivery_version", 0)) + 1,
                "generated_at": ids.timestamp(ids.local_now())}
    manifest |= {k: v for k, v in previous.items() if k not in manifest and k not in ("files", "changes")}
    manifest["files"] = files
    jsonio.replace_checked(path, jsonio.pretty(manifest), data)
    return manifest, True
