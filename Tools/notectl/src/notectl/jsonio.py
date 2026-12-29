"""JSON とファイルの読み書き。

RSFormat（Swift）の読み手と同じところで落ちるように、重なったキー・NaN・対になっていないサロゲートを受けない。
"""

import hashlib
import json
import os
import secrets
from pathlib import Path
from typing import Any


class NotectlError(Exception):
    """使う人に見せる失敗。書き込みは何も行われていない。"""


class JSONFormatError(ValueError):
    pass


def _no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out = dict(pairs)
    if len(out) != len(pairs):
        seen: set[str] = set()
        key = next(k for k, _ in pairs if k in seen or seen.add(k))
        raise JSONFormatError(f"同じキーが 2 つある: {key}")
    return out


def _no_constant(name: str) -> Any:
    raise JSONFormatError(f"JSON に無い数: {name}")


def parse(data: bytes | str) -> Any:
    try:
        text = data.decode("utf-8") if isinstance(data, bytes) else data
        value = json.loads(text, object_pairs_hook=_no_duplicates, parse_constant=_no_constant)
        if "\\u" in text:
            # エスケープで書かれた、対になっていないサロゲートを見つける
            json.dumps(value, ensure_ascii=False).encode("utf-8")
        return value
    except UnicodeEncodeError as e:
        raise JSONFormatError("対になっていないサロゲートがある") from e
    except UnicodeDecodeError as e:
        raise JSONFormatError("UTF-8 として正しくない") from e
    except json.JSONDecodeError as e:
        raise JSONFormatError(f"{e.msg}（{e.lineno} 行 {e.colno} 文字目）") from e
    except RecursionError as e:
        raise JSONFormatError("入れ子が深すぎる") from e


def line(value: Any) -> bytes:
    """1 行の JSON（改行を含む）。"""
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8") + b"\n"


def pretty(value: Any) -> bytes:
    return json.dumps(value, ensure_ascii=False, indent=1, allow_nan=False).encode("utf-8") + b"\n"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def write_atomic(path: Path, data: bytes) -> None:
    """隣に書いてから名前を変える。同期の途中で書きかけのファイルが見えることは無い。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{secrets.token_hex(4)}.tmp")
    try:
        with temporary.open("wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def replace_checked(path: Path, data: bytes, expected: bytes | None) -> None:
    """読んだときの中身（無かったなら None）のままなら書き換える（§3.4 の `expectedHash` と同じ考え方）。"""
    current = path.read_bytes() if path.exists() else None
    if current != expected:
        raise NotectlError(f"読んだ後に、ほかの書き手が変えていた。もう一度実行する: {path}")
    write_atomic(path, data)
