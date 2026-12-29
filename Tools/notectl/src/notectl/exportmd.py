"""シートを読むための Markdown（§4.15 の `sheet.md` の書式）。書き出すだけで、編集しても取り込まない。"""

import os
from collections.abc import Iterator
from pathlib import Path
from typing import Any

from . import ids, smd
from .jsonio import NotectlError
from .replay import Object, Region
from .sheet import Sheet

_MARKS = {"boxed": "{}", "circled": "{}", "paren": "({})", "black": "{}"}


def _inline(source: str | None) -> str:
    """1 行の文。装飾のうち、囲みは【】、太字はそのまま残し、語り・ルビ・出典の印は外す。"""
    if not source:
        return ""
    out = []
    for item in smd.marked(source):
        match item.kind, item.mark if item.live else None:
            case ("open", "box"): out.append("【")
            case ("close", "box"): out.append("】")
            case ("toggle", "*"): out.append("**")
            case ("open" | "close" | "toggle", str()): pass
            case ("math", _): out.append(f"${item.text}$")
            case _: out.append(item.text)
    return " ".join("".join(out).split("\n"))


class _Exporter:
    def __init__(self, sheet: Sheet, assets: str):
        self.sheet, self.state, self.assets = sheet, sheet.state, assets
        self.by_source = {op["src"]: sha for sha, op in self.state.assets.items() if op.get("src")}

    def image(self, ref: str, caption: str) -> str:
        """図の参照（`kocr://…/fig/…` か `obj:<oid>`）。"""
        name, sha = ref.rsplit("/", 1)[-1], self.by_source.get(ref)
        if ref.startswith("obj:") and (o := self.state.objects.get(ref[4:].lower())):
            sha = o.props.get("asset")
        return self.asset(sha, caption or name) or f"（図 {caption or name}: {ref}）"

    def asset(self, sha: Any, caption: str) -> str | None:
        op = self.state.assets.get(sha) if isinstance(sha, str) else None
        return f"![{caption}]({self.assets}/{sha}.{op['ext']})" if op else None

    def region(self, region: Region) -> Iterator[str]:
        parts = [region.rid]
        lines: list[str] = []
        inserts: dict[str | None, list[str]] = {}
        placed: set[str] = set()
        for op in self.state.region_inserts(region.rid):
            if ref := op["item"].get("ref"):
                placed.add(ref.lower())
                inserts.setdefault(op.get("after"), []).extend(self.object(self.state.objects[ref.lower()]))
        if region.edition:
            parts.append(f"版 {region.edition}")
            try:
                if lap := self.sheet.edition_file(region.edition, "edition.json").get("lap"):
                    parts.append(f"{lap}周目")
                self.sheet.texts(region.edition)  # 形を確かめる
                document = self.sheet.edition_file(region.edition, "print.json")
                lines += inserts.pop(None, [])
                for section in document["sections"]:
                    if head := section.get("head"):
                        lines.append(self.heading(3, head.get("num"), head.get("num_style"), head.get("text")))
                    for block in section["blocks"]:
                        lines += self.block(block, inserts)
            except NotectlError as e:
                lines.append(f"（{e}）")
        for rest in inserts.values():
            lines += rest
        for o in self.state.objects.values():
            if o.oid not in placed and self.state.region_of(o.oid)[0] == region.rid:
                lines += self.object(o)
        if strokes := sum(rid == region.rid for rid in self.state.strokes.values()):
            lines.append(f"✍ 手書き {strokes} 本（文字起こしなし）")
        yield f"## {region.title or region.rid}（{' ／ '.join(parts)}）"
        yield from lines

    @staticmethod
    def heading(level: int, number: str | None, style: str | None, text: str | None) -> str:
        shown = _MARKS.get(style or "", "{}").format(number) if number else ""
        return f"{'#' * level} " + " ".join(p for p in (shown, _inline(text)) if p)

    def block(self, b: dict[str, Any], inserts: dict[str | None, list[str]]) -> Iterator[str]:
        match b["k"]:
            case "title":
                yield self.heading(3, None, None, b["text"])
            case "h":
                yield self.heading(4, b.get("num"), b.get("num_style"), b["text"])
            case "p":
                yield ("> " if b.get("quote") else "") + _inline(b["smd"])
            case "lead":
                yield f"{b['sym']} {_inline(b['smd'])}"
            case "formula":
                yield f"$${b['tex']}$$" + (f" {b['label']}" if b.get("label") else "")
            case "fig":
                yield self.image(b["ref"], _inline(b.get("caption")))
            case "figtable":
                yield from self.table(b)
            case "cases":
                for item in b["items"]:
                    yield f"- {item['label']} {_inline(item['cond_smd'])}: {_inline(item['smd'])}" + self.arrow(item.get("result_smd"))
                    if item.get("fig"):
                        yield "  " + self.image(item["fig"], item["label"])
            case "strip":
                for frame in b["frames"]:
                    yield self.image(frame["fig"], " ".join(p for p in (frame.get("label"), _inline(frame.get("caption_smd"))) if p))
                if text := (b.get("arrow") or {}).get("text"):
                    yield f"→ {_inline(text)}"
                for child in b.get("after") or []:
                    yield from self.block(child, inserts)
            case "pair":
                for side in (b["left"], b["right"]):
                    yield self.image(side["fig"], " ".join(p for p in (_inline(side.get("head")), _inline(side.get("caption"))) if p))
                if b.get("bracket_smd"):
                    yield f"→ {_inline(b['bracket_smd'])}"
            case "linked":
                yield self.image(b["a"]["fig"], "")
                yield self.image(b["b"]["fig"], "")
                if b["link"].get("label_smd"):
                    yield f"→ {_inline(b['link']['label_smd'])}"
            case "callout":
                yield "> " + (f"**{b['label']}** " if b.get("label") else "") + _inline(b["smd"])
            case "ref":
                yield f"**{_inline(b['label'])}**"
                for child in b["blocks"]:
                    yield from self.block(child, inserts)
            case "steps":
                for item in b["items"]:
                    yield f"- {item['label']} {_inline(item['smd'])}"
            case "example":
                yield f"**例題** {_inline(b['problem_smd'])}"
                for solution in b["solutions"]:
                    yield f"**{_inline(solution['label'])}**"
                    for child in solution["blocks"]:
                        yield from self.block(child, inserts)
            case "list":
                for item in b["items"]:
                    yield f"- {_inline(item['smd'])}"
            case "keep":
                if (oid := b["ref"].removeprefix("obj:").lower()) in self.state.objects:
                    yield f"（ここに残したカード: {self.summary(self.state.objects[oid])}）"
            case "figslot":
                yield f"（図を描く枠{': ' + b['hint'] if b.get('hint') else ''}）"
            case "link":
                yield f"[{_inline(b['smd'])}]({b['to']})"
        yield from inserts.pop(b["bid"], [])

    @staticmethod
    def arrow(result: str | None) -> str:
        return f" → {_inline(result)}" if result else ""

    def table(self, b: dict[str, Any]) -> Iterator[str]:
        def cell(text: str) -> str:
            return text.replace("|", "\\|")

        heads = [" ".join(p for p in (_inline(c.get("head")), self.image(c["fig"], "") if c.get("fig") else "") if p) for c in b["cols"]]
        rows = ["| | " + " | ".join(map(cell, heads)) + " |", "|---" * (len(heads) + 1) + "|"]
        for row in b["rows"]:
            cells = [cell(_inline(c)) for c in row["cells"]]
            for i, sign in enumerate(row.get("rel") or []):
                cells[i] += f" {cell(sign)}"
            rows.append(f"| {cell(_inline(row.get('head')))} | " + " | ".join(cells) + " |")
        yield "\n".join(rows)

    # --- オブジェクト

    def when(self, o: Object) -> str:
        return (f"{o.lap}周目 " if o.lap else "") + o.created[:10]

    def summary(self, o: Object) -> str:
        return " ".join(self.object(o)) or o.kind

    def object(self, o: Object) -> Iterator[str]:
        def text(value: Any, *keys: str) -> str:
            for key in keys:
                value = value.get(key) if isinstance(value, dict) else None
            return value if isinstance(value, str) else ""

        p = o.props
        match o.kind:
            case "qa":
                hidden = {"woven": "・本文に織り込み済み", "hidden": "・隠してある"}.get(text(p, "vis"), "")
                answer = _inline(text(p, "a", "smd")) or f"（{text(p, 'a', 'state') or '答えなし'}）"
                yield f"> Q（{self.when(o)}{hidden}）{_inline(text(p, 'q', 'text'))} ― A: {answer}"
            case "concl":
                yield f"> ✓ 結論（{self.when(o)}）: {_inline(text(p, 'smd'))}"
            case "text":
                yield f"✎ {_inline(text(p, 'smd'))}"
            case "pick":
                shown = _inline(text(p, "text"))
                if text(p, "pk") == "figure" and text(p, "fig"):
                    shown = self.asset(p.get("asset"), shown) or self.image(text(p, "fig"), shown)
                yield f"◇ 拾い（{self.when(o)}）: {shown}" + (f" [{text(p, 'src')}]" if text(p, "src") else "")
            case "figure" | "image":
                yield self.asset(p.get("asset"), text(p, "caption") or text(p, "src").rsplit("/", 1)[-1] or "画像") or "（画像がまだ届いていない）"
            case "audio":
                yield f"♪ 音声（{text(p, 'ak')}）"
            case "link":
                yield f"[{text(p, 'label') or text(p, 'to')}]({text(p, 'to')})"
            case "mindmap":
                yield f"（マインドマップ: {'、'.join(text(n, 'label') for n in p.get('nodes') or [] if isinstance(n, dict))}）"
            # 塗り・テープ・描く枠は、文にすることが無い


def export(sheet: Sheet, out: Path | None = None) -> str:
    """`out` を渡すと、画像へのリンクをそのファイルからの相対パスにする。渡さなければ `view/sheet.md` に置いたときの形。"""
    assets = "../assets"
    if out is not None:
        folder = (sheet.path / "assets").resolve()
        try:
            assets = Path(os.path.relpath(folder, out.resolve().parent)).as_posix()
        except ValueError:  # Windows で、別のドライブに書き出すとき
            assets = folder.as_uri()
    exporter = _Exporter(sheet, assets.replace(" ", "%20"))
    head = f"# {sheet.title}（book_id: {sheet.book_id}）\n> 生成物です。編集しても取り込まれません。最終更新 {ids.local_now():%Y-%m-%d %H:%M}\n"
    body = ["\n\n".join(exporter.region(r)) for r in sheet.state.ordered_regions() if r.fields.get("hidden") is not True]
    return head + "".join(f"\n{part}\n" for part in body)
