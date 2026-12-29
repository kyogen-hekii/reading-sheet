"""識別子（§4.3）と HLC（§4.5）。形は RSFormat の `RSID`・`ScopedID`・`HLC` と同じ。"""

import re
import secrets
import socket
import time
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

# UUIDv5 の名前空間「RS」（uuid5(NAMESPACE_URL, "rs://")）。RSFormat と共有する正式の値で、変えると今あるシートの ID と合わなくなる。
NAMESPACE = uuid.UUID("6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1")

_BASE36 = "0123456789abcdefghijklmnopqrstuvwxyz"
_HEX = "0123456789abcdef"


def sheet_id(book_id: str) -> str:
    return str(uuid.uuid5(NAMESPACE, "sheet:" + book_id))


def _random(count: int, alphabet: str = _BASE36) -> str:
    return "".join(secrets.choice(alphabet) for _ in range(count))


def new_device() -> str:
    """`win-<host>-<8桁>`。ID は「.」と「~」で区切って使うので、ホスト名からは英数字だけを取る。"""
    host = re.sub(r"[^a-z0-9]", "", socket.gethostname().split(".")[0].lower())[:16] or "pc"
    return f"win-{host}-{_random(8, _HEX)}"


def new_session(now: datetime) -> str:
    return f"{now:%Y%m%dT%H%M%S}-{_random(4)}"


def dated(prefix: str, now: datetime) -> str:
    """`fp-<yyyymmdd>-<4桁>` など。"""
    return f"{prefix}-{now:%Y%m%d}-{_random(4)}"


def new_thread() -> str:
    return "th-" + _random(8)


def new_insert() -> str:
    return "i-" + _random(8)


def new_uuid() -> str:
    return str(uuid.uuid4())


_UUID = re.compile(r"[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")


def is_uuid(text: object) -> bool:
    return isinstance(text, str) and _UUID.fullmatch(text) is not None


_SCOPED = re.compile(r"(?P<device>.+)\.(?P<session>[^.]+)\.(?P<kind>[ga]?)(?P<number>[0-9]+)", re.DOTALL)


@dataclass(frozen=True)
class ScopedID:
    """`<device_id>.<session_id>.<連番>`。グループは連番の前に `g`（ユーザーの行為）か `a`（アプリが自動で出したもの）が付く。"""

    device: str
    session: str
    kind: str
    number: int

    @staticmethod
    def parse(text: str) -> "ScopedID | None":
        m = _SCOPED.fullmatch(text)
        return ScopedID(m["device"], m["session"], m["kind"], int(m["number"])) if m else None

    def __str__(self) -> str:
        return f"{self.device}.{self.session}.{self.kind}{self.number}"


# --- 時刻

_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)
_HLC = re.compile(r"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z)~(\d{4})~([^~]+)", re.ASCII)
_RFC3339 = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})", re.ASCII)


def is_timestamp(text: str) -> bool:
    if not _RFC3339.fullmatch(text):
        return False
    try:
        datetime.fromisoformat(re.sub(r"\.\d+", "", text))
        return True
    except ValueError:
        return False


def local_now() -> datetime:
    return datetime.now().astimezone()


def timestamp(now: datetime) -> str:
    """`2026-12-30T09:12:03+09:00`"""
    return now.isoformat(timespec="seconds")


def is_hlc(text: str) -> bool:
    m = _HLC.fullmatch(text)
    return bool(m) and is_timestamp(m[1])


def hlc_key(text: str) -> bytes:
    """比べるときの鍵。文字列のバイト順が時刻の順になる（§4.5）。"""
    return text.encode("utf-8")


class Clock:
    """ハイブリッド論理時刻。シートにあるどの op よりも後の時刻を出す。"""

    def __init__(self, device: str, last: str | None = None, now_ms: Callable[[], int] = lambda: time.time_ns() // 1_000_000):
        self.device = device
        self._now = now_ms
        self._wall, self._counter = -1, -1
        if last:
            wall, counter, _ = last.split("~")
            self._wall = (datetime.fromisoformat(wall) - _EPOCH) // timedelta(milliseconds=1)
            self._counter = int(counter)

    def next(self) -> str:
        now = self._now()
        if now > self._wall:
            self._wall, self._counter = now, 0
        elif self._counter < 9999:
            self._counter += 1
        else:
            self._wall, self._counter = self._wall + 1, 0
        t = _EPOCH + timedelta(milliseconds=self._wall)
        return f"{t:%Y-%m-%dT%H:%M:%S}.{t.microsecond // 1000:03d}Z~{self._counter:04d}~{self.device}"
