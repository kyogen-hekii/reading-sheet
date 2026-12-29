"""Vault（§4.2）の場所と、この端末の設定。"""

import os
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import ids, jsonio
from .jsonio import JSONFormatError, NotectlError


def config_path() -> Path:
    if explicit := os.environ.get("NOTECTL_CONFIG"):
        return Path(explicit)
    if sys.platform == "win32":
        return Path(os.environ.get("APPDATA") or Path.home() / "AppData/Roaming") / "notectl/config.json"
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "notectl/config.json"


def read_config() -> dict[str, Any]:
    path = config_path()
    if not path.exists():
        return {}
    try:
        value = jsonio.parse(path.read_bytes())
    except JSONFormatError as e:
        raise NotectlError(f"設定が読めない（{path}）: {e}") from e
    if not isinstance(value, dict):
        raise NotectlError(f"設定が読めない（{path}）: オブジェクトではない")
    return value


def device() -> str:
    """この端末の ID。初めて書き込むときに決めて設定に残す。変わると、自分の書いた行為を undo できなくなる。"""
    config = read_config()
    found = config.get("device")
    if found is None:
        found = ids.new_device()
        jsonio.write_atomic(config_path(), jsonio.pretty(config | {"device": found}))
    if not isinstance(found, str) or not found or any(c in found for c in "~./\\"):
        raise NotectlError(f"設定の device が使えない形（{config_path()}）: {found}")
    return found


@dataclass(frozen=True)
class Vault:
    root: Path

    @property
    def patterns(self) -> Path:
        return self.root / "_system/bible/patterns"

    @property
    def skills(self) -> Path:
        return self.root / "_system/skills"

    @property
    def flows(self) -> Path:
        return self.root / "_system/flows"

    @property
    def sheets(self) -> list[Path]:
        return sorted(p for p in (self.root / "library").rglob("*.sheet") if (p / "sheet.json").is_file())

    @staticmethod
    def containing(path: Path) -> "Vault | None":
        path = path.resolve()
        return next((Vault(p) for p in (path, *path.parents) if (p / "vault.json").is_file()), None)

    @staticmethod
    def find(explicit: str | None = None) -> "Vault":
        """`--vault` → 環境変数 `NOTECTL_VAULT` → 今いるフォルダの親 → 設定の `vault`。"""
        chosen = explicit or os.environ.get("NOTECTL_VAULT")
        if not chosen and (here := Vault.containing(Path.cwd())):
            return here
        if not (chosen := chosen or read_config().get("vault")):
            raise NotectlError("Vault が分からない。--vault か環境変数 NOTECTL_VAULT で指す（vault.json のあるフォルダ）")
        root = Path(chosen).expanduser()
        if not (root / "vault.json").is_file():
            raise NotectlError(f"vault.json が無い: {root}")
        return Vault(root)

    def sheet(self, name: str) -> Path:
        """シートのフォルダ。`book_id`、またはフォルダの名前の一部（1 つに決まるとき）で指す。"""
        found = []
        for path in self.sheets:
            try:
                manifest = jsonio.parse((path / "sheet.json").read_bytes())
            except JSONFormatError:
                continue
            if isinstance(manifest, dict) and manifest.get("book_id") == name:
                return path
            if name in path.name:
                found.append(path)
        if len(found) == 1:
            return found[0]
        if found:
            raise NotectlError(f"「{name}」に当たるシートが {len(found)} つある: " + "、".join(p.name for p in found))
        raise NotectlError(f"シートが見つからない: {name}")
