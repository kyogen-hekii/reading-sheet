import json

import pytest

from conftest import BOOKS, load
from notectl import jsonio

CASES = load(BOOKS / "delivery-cases.json")
REMOVE = object()


def put(node, at, value):
    *parents, last = [int(k) if k.isdigit() else k for k in at.split(".")]
    for key in parents:
        node = node[key] if isinstance(node, list) else node.setdefault(key, {})
    if value is REMOVE:
        del node[last]
    elif isinstance(node, list) and last == len(node):
        node.append(value)
    else:
        node[last] = value


def apply(folder, step):
    kind = step["do"]
    path = folder / step.get("path", "blocks.jsonl")
    if kind == "delete":
        path.unlink()
    elif kind == "write":
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(step["text"].encode())
    elif kind == "append_text":
        with path.open("ab") as f:
            f.write(step["text"].encode())
    elif kind == "line":
        lines = path.read_text("utf-8").split("\n")
        i = step["n"] - 1
        block = json.loads(lines[i])
        put(block, step["at"], step["value"])
        if step.get("rehash") and isinstance(block.get("text"), str):
            block["sha256"] = jsonio.sha256(block["text"].encode())
        lines[i] = json.dumps(block, ensure_ascii=False)
        path.write_bytes("\n".join(lines).encode())
    else:
        value = load(path)
        if kind == "append":
            node = value
            for key in step["at"].split("."):
                node = node[key]
            node.append(step["value"])
        else:
            put(value, step["at"], REMOVE if kind == "unset" else step["value"])
        path.write_bytes(json.dumps(value, ensure_ascii=False).encode())


def reseal(folder):
    manifest = load(folder / "delivery.json")
    for f in manifest["files"]:
        if (folder / f["path"]).is_file():
            data = (folder / f["path"]).read_bytes()
            f |= {"sha256": jsonio.sha256(data), "bytes": len(data)}
    (folder / "delivery.json").write_text(json.dumps(manifest, ensure_ascii=False), "utf-8")


def brief(p):
    file = p.file + (f":{p.line}" if p.line else "") if p.file else None
    return " ".join(x for x in (p.severity, p.check, file, p.path) if x)


@pytest.mark.parametrize("case", CASES, ids=lambda c: c["name"])
def test_shared_cases(delivery, case):
    """RKBooks の `testSharedCases` と同じ例で、同じ答えになる。"""
    from notectl.delivery import validate

    for step in case["do"]:
        apply(delivery, step)
    if case["seal"]:
        reseal(delivery)
    report = validate(delivery)
    assert report.status == case["status"]
    assert sorted(map(brief, report.problems)) == sorted(case["problems"])


def test_report_json(delivery):
    (delivery / "chapters/ch01.md").write_bytes(b"?")
    (delivery / "audio/ch01.m4a").write_bytes(b"?" * 41)
    from notectl.delivery import validate

    out = validate(delivery).json
    assert list(out) == ["status", "book_id", "delivery_version", "missing", "hash_mismatch", "problems", "omitted"]
    assert (out["status"], out["hash_mismatch"]) == ("invalid", ["chapters/ch01.md", "audio/ch01.m4a"])
    assert out["problems"][0] == {
        "check": "file.size", "severity": "error", "file": "chapters/ch01.md", "expected": "26", "actual": "1", "message": "大きさが目録と違う"}


def test_many_problems_are_cut(delivery):
    from notectl.delivery import validate

    (delivery / "blocks.jsonl").write_bytes(b"{\n" * 100)
    reseal(delivery)
    report = validate(delivery)
    assert (len([p for p in report.problems if p.check == "block.json"]), report.omitted) == (20, 80)


def test_seal(tmp_path, delivery):
    from notectl.delivery import seal, validate

    before = (delivery / "delivery.json").read_bytes()
    assert seal(delivery)[1] is False
    assert (delivery / "delivery.json").read_bytes() == before

    (delivery / "chapters/ch01.md").write_text("# 直した\n", "utf-8")
    (delivery / ".DS_Store").write_bytes(b"x")
    manifest, written = seal(delivery)
    assert written and manifest["delivery_version"] == 2
    assert manifest["kocr"]["gates"]["G5"] == "accepted"
    assert ".DS_Store" not in {f["path"] for f in manifest["files"]}
    assert validate(delivery).problems == []

    # 目録が無いところから作ると、受入の記録は無いままで、警告になる
    (delivery / "delivery.json").unlink()
    assert seal(delivery)[0]["delivery_version"] == 1
    assert [brief(p) for p in validate(delivery).problems] == ["warning manifest.gate delivery.json kocr.gates.G5"]


def test_seal_refuses_unreadable_manifest(delivery):
    (delivery / "delivery.json").write_text("{", "utf-8")
    with pytest.raises(jsonio.NotectlError):
        from notectl.delivery import seal
        seal(delivery)
    assert (delivery / "delivery.json").read_text() == "{"
