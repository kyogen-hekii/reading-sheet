"""シートのパッケージ（§4.4）の読み書き。

書くのは自分のデバイスの `ops/<device_id>/<session_id>.jsonl` と `assets/` だけで、ほかの書き手のファイルには触れない（§4.19）。
"""

import re
import struct
from dataclasses import dataclass, field
from functools import cached_property
from pathlib import Path
from typing import Any

from . import fracidx, ids, jsonio, replay, shapes, smd
from .jsonio import JSONFormatError, NotectlError
from .replay import Op, State

FORMAT = "rs-sheet/1"
_NAME = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9_.-]*", re.ASCII)


@dataclass(frozen=True)
class LineIssue:
    """読めなかった行、または中身が壊れている op。"""

    file: str
    line: int
    issue: shapes.Issue


@dataclass
class Sheet:
    path: Path
    manifest: dict[str, Any]
    ops: list[Op] = field(default_factory=list)
    issues: list[LineIssue] = field(default_factory=list)

    @staticmethod
    def open(path: Path) -> "Sheet":
        file = path / "sheet.json"
        if not file.is_file():
            raise NotectlError(f"シートではない（sheet.json が無い）: {path}")
        try:
            manifest = jsonio.parse(file.read_bytes())
        except JSONFormatError as e:
            raise NotectlError(f"sheet.json が読めない: {e}") from e
        issues: list[shapes.Issue] = []
        shapes.SHEET(manifest, "", issues)
        # 知らない大版は、読めるところまで読む（書き込みは `check_writable` が止める）
        if broken := [i for i in issues if i.path != "format"]:
            raise NotectlError(f"sheet.json の形が違う: {broken[0]}")
        sheet = Sheet(path, manifest)
        for ops_file in sorted((path / "ops").glob("*/*.jsonl"), key=lambda p: (p.parent.name.encode(), p.name.encode())):
            if not ops_file.name.startswith("."):
                sheet._load(ops_file)
        return sheet

    def _load(self, file: Path) -> None:
        name = f"ops/{file.parent.name}/{file.name}"
        lines = file.read_bytes().split(b"\n")
        for number, line in enumerate(lines, 1):
            if not line.strip(b" \t\r"):
                continue
            found: list[shapes.Issue] = []
            op: Any = None
            try:
                op = jsonio.parse(line)
                shapes.op(op, "", found)
            except JSONFormatError as e:
                found.append(shapes.Issue("", f"JSON として読めない: {e}"))
            readable = shapes.has_envelope(op)
            if not readable and number == len(lines):
                continue  # 末尾の書きかけの行は、異常終了の跡なので読み飛ばす（§4.20）
            if readable:
                self.ops.append(op)
            self.issues += [LineIssue(name, number, i) for i in found]

    @cached_property
    def state(self) -> State:
        return replay.replay(self.ops)

    @property
    def book_id(self) -> str:
        return self.manifest["book_id"]

    @property
    def sheet_id(self) -> str:
        return self.manifest["sheet_id"].lower()

    @property
    def title(self) -> str:
        title = self.state.fields.get("title")
        return title if isinstance(title, str) and title else self.manifest.get("title") or ""

    @property
    def content_width(self) -> float:
        g = self.manifest["geometry"]
        return g["width"] - 2 * g["margin"]

    # --- 版

    def edition_file(self, eid: str, name: str) -> Any:
        """`eid` は同期されたファイルから来るので、フォルダの外を指せないことを確かめる。"""
        if not _NAME.fullmatch(eid):
            raise NotectlError(f"フォルダの名前に使えない版の ID: {eid}")
        path = self.path / "editions" / eid / name
        try:
            return jsonio.parse(path.read_bytes())
        except FileNotFoundError as e:
            raise NotectlError(f"版のファイルがまだ届いていない: editions/{eid}/{name}") from e
        except JSONFormatError as e:
            raise NotectlError(f"版のファイルが読めない（editions/{eid}/{name}）: {e}") from e

    def texts(self, eid: str) -> list[smd.PrintText]:
        from . import printdoc

        document = self.edition_file(eid, "print.json")
        issues: list[shapes.Issue] = []
        printdoc.check(document, "", issues)
        if issues:
            raise NotectlError(f"版 {eid} の print.json の形が違う: {issues[0]}")
        return smd.print_texts(document)

    # --- 書き込み

    def check_writable(self) -> None:
        if self.manifest["format"] != FORMAT or self.manifest["min_reader"] != FORMAT:
            raise NotectlError(f"このシートは新しい形式（{self.manifest['min_reader']}）なので、読むだけにする")
        if self.state.unknown:
            raise NotectlError("知らない op を含むシートなので、読むだけにする（§4.5）: " + "、".join(sorted(self.state.unknown)))

    def append(self, device: str, bodies: list[Op], assets: dict[str, bytes] | None = None) -> list[Op]:
        """ユーザーの 1 回の行為として書く。まとめて 1 つのグループにするので、1 回の undo で全部が戻る。"""
        self.check_writable()
        now = ids.local_now()
        session = ids.new_session(now)
        clock = ids.Clock(device, self.state.latest)
        group = str(ids.ScopedID(device, session, "g", 1))
        lap = self.state.lap
        ops: list[Op] = []
        for number, body in enumerate(bodies, 1):
            envelope: Op = {"v": 1, "id": str(ids.ScopedID(device, session, "", number)), "hlc": clock.next()}
            if body["op"] not in ("undo", "redo"):
                envelope["grp"] = group
            if lap is not None:
                envelope["lap"] = lap
            op = envelope | body
            issues: list[shapes.Issue] = []
            shapes.op(op, "", issues)
            if issues:
                raise NotectlError(f"{body['op']} を書けない: {issues[0]}")
            ops.append(op)
        file = self.path / "ops" / device / f"{session}.jsonl"
        if file.exists():
            raise NotectlError(f"同じ名前のログがもうある: {file}")
        data = b"".join(map(jsonio.line, ops))
        # アセットを先に置く。途中で止まっても、どの op からも指されていないファイルが残るだけで済む（§4.20）
        for name, content in (assets or {}).items():
            asset = self.path / "assets" / name
            if not asset.exists():
                jsonio.write_atomic(asset, content)
        jsonio.write_atomic(file, data)
        self.ops += ops
        self.__dict__.pop("state", None)
        return ops

    # --- 置き場所

    def region(self, name: str | None) -> replay.Region:
        """リージョン。`rid` か `chapter_id` で指す。省けるのは、見えているリージョンが 1 つのときだけ。"""
        shown = [r for r in self.state.ordered_regions() if r.fields.get("hidden") is not True]
        if name is None:
            if len(shown) == 1:
                return shown[0]
            listed = "、".join(f"{r.rid}（{r.title}）" if r.title else r.rid for r in shown)
            raise NotectlError("--region でリージョンを選ぶ: " + (listed or "このシートにはまだリージョンが無い"))
        for region in self.state.regions.values():
            if name in (region.rid, region.fields.get("chapter_id")):
                return region
        raise NotectlError(f"リージョンが無い: {name}")

    def _objects_in(self, rid: str):
        for o in self.state.objects.values():
            where, anchor = self.state.region_of(o.oid)
            if where == rid:
                yield o, anchor

    def next_z(self, rid: str) -> str:
        """リージョンのいちばん手前。"""
        values = [o.fields.get("z") for o, _ in self._objects_in(rid)]
        top = max((z for z in values if isinstance(z, str) and fracidx.is_valid(z)), default=None)
        return fracidx.between(top, None) or "a0"

    def free_anchor(self, rid: str, at: tuple[float, float] | None) -> dict[str, Any]:
        """自由領域のアンカー。場所を決めないときは、今ある自由領域のものの下に置く。

        高さの決まっていないもの（文字のカードは 0 と書いてある）は、字数からおよその高さを見る。重なっても、動かすのは 1 回の移動で済む。
        """
        if at is None:
            bottom = 0.0
            for o, anchor in self._objects_in(rid):
                if anchor and anchor["k"] == "region" and anchor.get("band") == "free":
                    bottom = max(bottom, anchor["y"] + self._height(o) + 12)
            at = (self.manifest["geometry"]["margin"], bottom)
        return {"k": "region", "rid": rid, "band": "free", "x": at[0], "y": at[1]}

    def _height(self, o: replay.Object) -> float:
        size = o.fields.get("size")
        width, height = size if isinstance(size, list) and len(size) == 2 and all(map(shapes.is_number, size)) else (0, 0)
        if height > 0:
            return height
        answer = o.props.get("a")
        texts = [o.props.get("smd"), answer.get("smd") if isinstance(answer, dict) else None]
        columns = max(1, int((width or self.content_width) / 11))
        rows = sum(-(-len(line) // columns) or 1 for t in texts if isinstance(t, str) for line in smd.display(t).split("\n"))
        return max(24, 18 * (rows + 1))

    def block(self, region: replay.Region, bid: str) -> smd.PrintText:
        if region.edition is None:
            raise NotectlError(f"{region.rid} にはまだ版が無いので、ブロックを指せない")
        for text in self.texts(region.edition):
            if text.bid == bid:
                return text
        raise NotectlError(f"版 {region.edition} に無いブロック: {bid}")

    def quote_anchor(self, region: replay.Region, quote: str, bid: str | None, nth: int | None, at: tuple[float, float]) -> dict[str, Any]:
        """本文の語に付けるアンカー。範囲は、装飾を外した表示の文字列のスカラ値の番号（半開区間）。"""
        if region.edition is None:
            raise NotectlError(f"{region.rid} にはまだ版が無いので、本文の語を指せない")
        texts = [self.block(region, bid)] if bid else self.texts(region.edition)
        found = [(t.bid, m.start()) for t in texts for m in re.finditer(f"(?={re.escape(quote)})", t.text)] if quote else []
        if not found:
            raise NotectlError(f"本文に無い語: {quote}")
        if len(found) > 1 and nth is None:
            raise NotectlError(f"「{quote}」は {len(found)} か所にある。--nth で何番目かを指す: " + "、".join(f"{i}={b}" for i, (b, _) in enumerate(found, 1)))
        if not 1 <= (nth or 1) <= len(found):
            raise NotectlError(f"「{quote}」は {len(found)} か所しか無い")
        block, start = found[(nth or 1) - 1]
        return {"k": "text", "rid": region.rid, "eid": region.edition, "bid": block, "r": [start, start + len(quote)], "q": quote,
                "dx": at[0], "dy": at[1]}

    def insert_after(self, region: replay.Region, bid: str | None) -> tuple[dict[str, Any], dict[str, Any]]:
        """流れへの差し込み（`ed.insert` の `after` までと、中身のアンカー）。`bid` が None なら流れの末尾（§5.6）。

        差し込めるのはブロックの後ろだけなので、場合分けの 1 つなど、要素を指されたらそれを含むブロックの後ろにする。
        アンカーは指された所そのものに付ける。版が変わったとき、差し込みはこのアンカーの行き先から作り直される（§7.7）。
        """
        texts = self.texts(region.edition)
        by_bid = {t.bid: t for t in texts}
        if bid is None:
            target = next((t for t in reversed(texts) if t.parent is None), None)
            if target is None:
                raise NotectlError(f"版 {region.edition} にブロックが無い")
        elif (target := by_bid.get(bid)) is None:
            raise NotectlError(f"版 {region.edition} に無いブロック: {bid}")
        holder = target
        while "." in holder.kind:
            holder = by_bid[holder.parent]
        anchor = {"k": "block", "rid": region.rid, "eid": region.edition, "bid": target.bid, "dx": 0, "dy": 0}
        return {"rid": region.rid, "eid": region.edition, "iid": ids.new_insert(), "after": holder.bid}, anchor

    def block_uri(self, region: replay.Region, bid: str) -> str:
        return f"rs://sheet/{self.sheet_id}/r/{region.rid}/b/{bid}?e={region.edition}"


# --- 画像


@dataclass(frozen=True)
class ImageInfo:
    ext: str
    mime: str
    width: int
    height: int


def image_info(data: bytes) -> ImageInfo:
    """画像の種類と、見たときの向きの寸法（px）。"""
    try:
        if data.startswith(b"\x89PNG\r\n\x1a\n"):
            return _sized("png", "image/png", *struct.unpack(">II", data[16:24]))
        if data[:6] in (b"GIF87a", b"GIF89a"):
            return _sized("gif", "image/gif", *struct.unpack("<HH", data[6:10]))
        if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
            return _sized("webp", "image/webp", *_webp_size(data))
        if data.startswith(b"\xff\xd8"):
            return _sized("jpg", "image/jpeg", *_jpeg_size(data))
    except (struct.error, IndexError) as e:
        raise NotectlError("画像が途中で切れている") from e
    raise NotectlError("使えるのは PNG・JPEG・WebP・GIF だけ（HEIC などは変換してから）")


def _sized(ext: str, mime: str, width: int, height: int) -> ImageInfo:
    if width < 1 or height < 1:
        raise NotectlError("画像の寸法が読めない")
    return ImageInfo(ext, mime, width, height)


def _webp_size(data: bytes) -> tuple[int, int]:
    match data[12:16]:
        case b"VP8X":
            return int.from_bytes(data[24:27], "little") + 1, int.from_bytes(data[27:30], "little") + 1
        case b"VP8L":
            bits = struct.unpack("<I", data[21:25])[0]
            return (bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1
        case _:
            width, height = struct.unpack("<HH", data[26:30])
            return width & 0x3FFF, height & 0x3FFF


def _jpeg_size(data: bytes) -> tuple[int, int]:
    i, rotated = 2, False
    while True:
        while data[i] == 0xFF and data[i + 1] == 0xFF:
            i += 1
        marker, length = data[i + 1], struct.unpack(">H", data[i + 2 : i + 4])[0]
        if marker == 0xE1 and data[i + 4 : i + 10] == b"Exif\0\0":
            rotated = _exif_orientation(data[i + 10 : i + 2 + length]) >= 5
        if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
            height, width = struct.unpack(">HH", data[i + 5 : i + 9])
            return (height, width) if rotated else (width, height)
        if data[i] != 0xFF or marker == 0xDA:
            raise NotectlError("JPEG の寸法が読めない")
        i += 2 + length


def _exif_orientation(tiff: bytes) -> int:
    """5 以上なら 90 度回して見せる画像で、縦と横が入れ替わる。"""
    try:
        order = "<" if tiff[:2] == b"II" else ">"
        start = struct.unpack(order + "I", tiff[4:8])[0]
        for n in range(struct.unpack(order + "H", tiff[start : start + 2])[0]):
            entry = tiff[start + 2 + 12 * n :][:12]
            if struct.unpack(order + "H", entry[:2])[0] == 0x0112:
                return struct.unpack(order + "H", entry[8:10])[0]
    except struct.error:
        pass
    return 1
