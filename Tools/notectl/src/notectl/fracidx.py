"""分数インデックス（`region.add` の `order`、`obj.add` の `z`）。RSFormat の `FractionalIndex` の移植。

先頭の 1 文字が整数部の桁数（`a`＝1 桁、`b`＝2 桁、…、`Z`＝負の 1 桁、…）、続いて整数部、残りが小数部。62 進で、バイト順が並び順になる。
"""

DIGITS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
_VALUE = {c: i for i, c in enumerate(DIGITS)}


def _integer_length(head: str) -> int | None:
    if "a" <= head <= "z":
        return ord(head) - ord("a") + 2
    if "A" <= head <= "Z":
        return ord("Z") - ord(head) + 2
    return None


def is_valid(text: str) -> bool:
    length = _integer_length(text[:1]) if text else None
    if length is None or len(text) < length or any(c not in _VALUE for c in text):
        return False
    return len(text) == length or text[-1] != "0"


def _split(text: str) -> tuple[str, str]:
    length = _integer_length(text[0])
    return text[:length], text[length:]


def _step(integer: str, by: int) -> str | None:
    digits = [_VALUE[c] for c in integer[1:]]
    for i in reversed(range(len(digits))):
        digits[i] += by
        if 0 <= digits[i] < 62:
            return integer[0] + "".join(DIGITS[d] for d in digits)
        digits[i] %= 62
    # 桁が変わる
    if by > 0:
        if integer[0] == "Z":
            return "a0"
        if integer[0] == "z":
            return None
    else:
        if integer[0] == "a":
            return "Zz"
        if integer[0] == "A":
            return None
    head = chr(ord(integer[0]) + by)
    return head + ("0" if by > 0 else "z") * (_integer_length(head) - 1)


def _midpoint(a: str, b: str | None) -> str:
    if b is not None:
        n = 0
        while n < len(b) and (a[n] if n < len(a) else "0") == b[n]:
            n += 1
        if n:
            return b[:n] + _midpoint(a[n:], b[n:])
    low = _VALUE[a[0]] if a else 0
    high = _VALUE[b[0]] if b else 62
    if high - low > 1:
        return DIGITS[(low + high) // 2]
    if b is not None and len(b) > 1:
        return b[0]
    return DIGITS[low] + _midpoint(a[1:], None)


def between(lower: str | None, upper: str | None) -> str | None:
    """2 つの間の値。None は端。形が違うか、lower < upper でなければ None。"""
    if (lower is not None and not is_valid(lower)) or (upper is not None and not is_valid(upper)):
        return None
    if lower is not None and upper is not None and not lower < upper:
        return None
    if lower is None and upper is None:
        return "a0"
    if lower is None:
        integer, fraction = _split(upper)
        return integer if fraction else _step(integer, -1)
    if upper is None:
        integer, fraction = _split(lower)
        return _step(integer, 1) or integer + _midpoint(fraction, None)
    (ai, af), (bi, bf) = _split(lower), _split(upper)
    if ai == bi:
        return ai + _midpoint(af, bf)
    following = _step(ai, 1)
    return following if following is not None and following < upper else ai + _midpoint(af, None)
