"""Sheet Markdown（§4.10）の表示の文字列。

`text` アンカーの `r` は、装飾を外した表示の文字列の上の、Unicode スカラ値の番号（半開区間）である。Python の文字列の番号は
そのままスカラ値の番号になる。規則は RKTypeset の `SMDText.display` と、`Layout` が欄をつなぐ順番に合わせてある。
"""

from collections.abc import Iterator
from dataclasses import dataclass
from typing import Any


@dataclass
class Item:
    """字句 1 つ。`text` は、装飾の印でなければ表示の文字列、印なら元の書き方。"""

    kind: str  # text / math / ruby / cite / open / close / toggle
    text: str
    mark: str = ""
    source: str = ""  # 出典の印の URI
    live: bool = False


def _tokens(s: str) -> list[Item]:
    items: list[Item] = []
    buffer: list[str] = []

    def push(item: Item) -> None:
        if buffer:
            items.append(Item("text", "".join(buffer)))
            buffer.clear()
        items.append(item)

    i = 0
    while i < len(s):
        if s.startswith(("\\[[", "\\{{"), i):
            buffer.append(s[i + 1 : i + 3])
            i += 3
        elif s[i] == "\\" and i + 1 < len(s) and s[i + 1] in "\\[{*_$｜《":
            buffer.append(s[i + 1])
            i += 2
        elif s.startswith("[[box:", i):
            push(Item("open", "[[box:", "box"))
            i += 6
        elif s.startswith("]]", i):
            push(Item("close", "]]", "box"))
            i += 2
        elif s.startswith("{{v:", i):
            push(Item("open", "{{v:", "voice"))
            i += 4
        elif s.startswith("}}", i):
            push(Item("close", "}}", "voice"))
            i += 2
        elif s.startswith(("**", "__"), i):
            push(Item("toggle", s[i : i + 2], s[i]))
            i += 2
        elif s[i] == "$" and (end := s.find("$", i + 1)) > i + 1:
            push(Item("math", s[i + 1 : end]))
            i = end + 1
        elif s.startswith("[^kocr://", i) and (end := s.find("]", i)) >= 0:
            push(Item("cite", "", source=s[i + 2 : end]))
            i = end + 1
        elif s[i] == "｜" and (ruby := _ruby(s, i)):
            base, i = ruby
            push(Item("ruby", base))
        else:
            buffer.append(s[i])
            i += 1
    if buffer:
        items.append(Item("text", "".join(buffer)))
    return items


def _ruby(s: str, i: int) -> tuple[str, int] | None:
    """`｜漢字《かんじ》` の親文字と、その後の位置。"""
    a = s.find("《", i + 1)
    b = s.find("》", a + 1) if a > i + 1 else -1
    if b <= a + 1 or "｜" in s[i + 1 : b] or "\n" in s[i + 1 : b]:
        return None
    return s[i + 1 : a], b + 1


def marked(source: str) -> list[Item]:
    """字句に分け、組になっている装飾の印に `live` を付ける。閉じていない記法は文字どおりに読む。"""
    items = _tokens(source)
    stack: list[Item] = []
    for item in items:
        is_open = any(o.mark == item.mark for o in stack)
        if item.kind == "open" or (item.kind == "toggle" and not is_open):
            stack.append(item)
        elif item.kind in ("close", "toggle") and is_open:
            # 交差したら、内側の開きは記法とみなさない
            while (top := stack.pop()).mark != item.mark:
                pass
            top.live = item.live = True
    return items


def display(source: str) -> str:
    """装飾を外した表示の文字列。数式は TeX、ルビは親文字、出典の印は空。"""
    return "".join(item.text for item in marked(source) if not item.live)


# --- 版の本文

#: 種類ごとの、本文に入る欄（順番どおり改行でつなぐ）。番号・記号・ラベルなど、入らない欄は載せない。
_FIELDS: dict[str, tuple[str, ...]] = {
    "title": ("text",), "h": ("text",), "p": ("smd",), "lead": ("smd",), "link": ("smd",), "callout": ("smd",),
    "ref": ("label",), "example": ("problem_smd",), "figslot": ("hint",), "pair": ("bracket_smd",),
    "figtable.cols": ("head",), "cases.items": ("cond_smd", "smd", "result_smd"), "strip.frames": ("caption_smd",),
    "pair.left": ("head", "caption"), "pair.right": ("head", "caption"), "steps.items": ("smd",), "list.items": ("smd",),
    "example.solutions": ("label",),
}


@dataclass(frozen=True)
class PrintText:
    bid: str
    kind: str
    parent: str | None
    text: str
    src: tuple[str, ...]


def print_texts(document: dict[str, Any]) -> list[PrintText]:
    """版（rs-print/1）のブロックと要素の表示の文字列。本文の順。"""
    return [t for section in document["sections"] for b in section["blocks"] for t in _block(b, None)]


def _own_text(block: dict[str, Any], kind: str) -> str:
    match kind:
        case "formula":
            return block["tex"]
        case "fig":
            labels = "／".join(block.get("labels") or [])
            parts = [display(block.get("caption") or ""), display(labels)]
        case "figtable.rows":
            parts = [display(block.get("head") or "")] + [display(c) for c in block["cells"]]
        case "strip":
            parts = [display((block.get("arrow") or {}).get("text") or "")]
        case "linked":
            parts = [display(block["link"].get("label_smd") or "")]
        case _:
            parts = [display(block.get(key) or "") for key in _FIELDS.get(kind, ())]
    return "\n".join(p for p in parts if p)


def _block(block: dict[str, Any], parent: str | None, kind: str | None = None) -> Iterator[PrintText]:
    kind = kind or block["k"]
    bid = block["bid"]
    yield PrintText(bid, kind, parent, _own_text(block, kind), tuple(block.get("src") or ()))
    for key in {"figtable": ("cols", "rows"), "cases": ("items",), "steps": ("items",), "list": ("items",),
                "strip": ("frames",), "example": ("solutions",)}.get(kind, ()):
        for element in block[key]:
            yield from _block(element, bid, f"{kind}.{key}")
    for key in {"pair": ("left", "right"), "linked": ("a", "b")}.get(kind, ()):
        yield from _block(block[key], bid, f"{kind}.{key}")
    for child in block.get("after" if kind == "strip" else "blocks") or []:
        yield from _block(child, bid)


def cites(source: str) -> list[str]:
    """出典の印 `[^kocr://…]` の URI（出てきた順、重なりなし）。"""
    return list(dict.fromkeys(item.source for item in marked(source) if item.kind == "cite"))
