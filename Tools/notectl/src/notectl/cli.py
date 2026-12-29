"""コマンドの入り口。終了コードは、0＝よい（警告はあってよい）、1＝問題があるか失敗した、2＝使い方の誤り。"""

import argparse
import json
import sys
from pathlib import Path
from typing import Any

from . import bible, check, delivery, exportmd, flow, ids, jsonio, replay, smd
from .jsonio import JSONFormatError, NotectlError
from .sheet import Sheet, image_info
from .vault import Vault, device


def say(*lines: object) -> None:
    for line in lines:
        print(line)


def emit(value: Any) -> None:
    print(json.dumps(value, ensure_ascii=False, indent=1))


# --- 検証


def cmd_validate(a: argparse.Namespace) -> int:
    path = Path(a.path) if a.path else Vault.find(a.vault).root
    findings = check.check(path, a.kind)
    errors = sum(f.severity == "error" for f in findings)
    if a.json:
        emit({"ok": errors == 0, "findings": [f.json for f in findings]})
    else:
        say(*(f"{'誤り' if f.severity == 'error' else '注意'}  {f}" for f in findings))
        say(f"誤り {errors} 件、注意 {len(findings) - errors} 件: {path}")
    return 1 if errors else 0


def cmd_delivery_check(a: argparse.Namespace) -> int:
    report = delivery.validate(Path(a.path))
    if a.json:
        emit(report.json)
    else:
        marks = {"error": "誤り", "waiting": "未着", "warning": "注意"}
        say(*(f"{marks[p.severity]}  {p}" for p in report.problems))
        if report.omitted:
            say(f"（ほかに {report.omitted} 件）")
        say({"complete": "合格。取り込める", "receiving": "受信中。揃うまで待つ", "invalid": "不合格。取り込まない"}[report.status])
    return 0 if report.status == "complete" else 1


def cmd_delivery_seal(a: argparse.Namespace) -> int:
    manifest, written = delivery.seal(Path(a.path), a.book_id)
    state = "作った" if written else "ファイルが変わっていないので、目録はそのまま"
    say(f"{state}: {manifest['book_id']} 版 {manifest['delivery_version']}（{len(manifest['files'])} ファイル）")
    a.json = False
    return cmd_delivery_check(a)


# --- シート


def open_sheet(a: argparse.Namespace) -> Sheet:
    """パスでも、`book_id` や名前の一部でもよい。"""
    path = Path(a.sheet)
    return Sheet.open(path if (path / "sheet.json").is_file() else Vault.find(a.vault).sheet(a.sheet))


def point(text: str) -> tuple[float, float]:
    try:
        x, y = (jsonio.parse(p) for p in text.split(","))
        if all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in (x, y)):
            return x, y
    except ValueError:
        pass
    raise argparse.ArgumentTypeError(f"x,y の形で書く: {text}")


def smd_text(a: argparse.Namespace, name: str) -> str:
    """引数の文。`-` なら標準入力から読む。"""
    value = getattr(a, name)
    if value == "-":
        value = sys.stdin.read()
    if not (value := value.replace("\r\n", "\n").strip("\n")).strip():
        raise NotectlError("文が空")
    return value


def cmd_sheets(a: argparse.Namespace) -> int:
    out = []
    vault = Vault.find(a.vault)
    for path in vault.sheets:
        try:
            sheet = Sheet.open(path)
        except NotectlError as e:
            print(f"読めないシート {path.name}: {e}", file=sys.stderr)
            continue
        out.append({"book_id": sheet.book_id, "title": sheet.title, "lap": sheet.state.lap, "path": path.relative_to(vault.root).as_posix()})
    if a.json:
        emit(out)
    else:
        say(*(f"{s['book_id']}  {s['title']}（{s['lap'] or 0}周目）  {s['path']}" for s in out))
    return 0


def cmd_info(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    state = sheet.state
    regions = []
    for r in state.ordered_regions():
        inside = [o for o in state.objects.values() if state.region_of(o.oid)[0] == r.rid]
        info: dict[str, Any] = {
            "rid": r.rid, "title": r.title, "hidden": r.fields.get("hidden") is True, "edition": r.edition,
            "objects": {k: sum(o.kind == k for o in inside) for k in sorted({o.kind for o in inside})},
            "strokes": sum(rid == r.rid for rid in state.strokes.values()),
        }
        if a.blocks and r.edition:
            info["blocks"] = [{"bid": t.bid, "kind": t.kind, "text": t.text} for t in sheet.texts(r.edition)]
        regions.append(info)
    out = {
        "book_id": sheet.book_id, "sheet_id": sheet.sheet_id, "title": sheet.title, "lap": state.lap, "ops": len(sheet.ops),
        "read_only": bool(state.unknown), "unknown_ops": sorted(state.unknown), "invalid_ops": len(state.invalid), "regions": regions,
    }
    if a.json:
        emit(out)
        return 0
    say(f"{out['title']}（{out['book_id']}）  {out['lap'] or 0}周目、op {out['ops']} 件")
    if state.unknown:
        say("読み取り専用（知らない op がある）: " + "、".join(out["unknown_ops"]))
    if state.invalid:
        say(f"反映できない op が {len(state.invalid)} 件ある（notectl validate で見る）")
    for r in regions:
        objects = "、".join(f"{k} {n}" for k, n in r["objects"].items())
        say(f"\n{r['rid']}  {r['title']}{'（隠してある）' if r['hidden'] else ''}",
            f"  版: {r['edition'] or 'なし'}  手書き {r['strokes']} 本" + (f"、{objects}" if objects else ""))
        for b in r.get("blocks", []):
            say(f"  {b['bid']:<6} {b['kind']:<16} {b['text'].replace(chr(10), ' ⏎ ')}")
    return 0


def cmd_log(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    unique = {op["id"]: op for op in sheet.ops}
    ops = sorted(unique.values(), key=replay.stamp)[-a.limit :]
    if a.json:
        emit(ops)
        return 0
    for op in ops:
        rest = {k: v for k, v in op.items() if k not in ("v", "id", "hlc", "grp", "lap", "op")}
        detail = json.dumps(rest, ensure_ascii=False)
        off = "（取り消し済み）" if op.get("grp") in sheet.state.disabled and op["op"] not in ("undo", "redo") else ""
        say(f"{op['hlc']}  {op['op']}{off}  {op.get('grp', '')}\n    {detail[:200]}{'…' if len(detail) > 200 else ''}")
    return 0


def write(a: argparse.Namespace, sheet: Sheet, bodies: list[dict[str, Any]], assets: dict[str, bytes] | None = None) -> int:
    if a.dry_run:
        sheet.check_writable()
        emit(bodies)
        return 0
    ops = sheet.append(device(), bodies, assets)
    grp = ops[0].get("grp")
    if a.json:
        emit(ops)
    else:
        say(*(f"{op['op']}  {op.get('oid') or op.get('patch_id') or op.get('iid') or op.get('sha256') or grp}" for op in ops))
        if bodies[0]["op"] not in ("undo", "redo"):
            say(f'取り消すとき: notectl undo "{a.sheet}" --grp {grp}')
    return 0


def place(a: argparse.Namespace, sheet: Sheet, kind: str) -> tuple[Any, dict[str, Any], list[dict[str, Any]]]:
    """置く場所の指定から、リージョン・アンカー・差し込みの op を決める。差し込みの `ref` は後で入れる。"""
    region = sheet.region(a.region)
    if a.after:
        if not region.edition:
            raise NotectlError(f"{region.rid} にはまだ版が無いので、流れに差し込めない。--at で置く")
        insert, anchor = sheet.insert_after(region, None if a.after == "end" else a.after)
        return region, anchor, [{"op": "ed.insert", **insert, "item": {"kind": kind}}]
    if a.quote is not None or a.block:
        if a.at is None:
            raise NotectlError("--quote と --block には、そこからのずれ --at dx,dy が要る（流れに入れるなら --after <bid>）")
        if a.quote is not None:
            return region, sheet.quote_anchor(region, a.quote, a.block, a.nth, a.at), []
        block = sheet.block(region, a.block)
        return region, {"k": "block", "rid": region.rid, "eid": region.edition, "bid": block.bid, "dx": a.at[0], "dy": a.at[1]}, []
    return region, sheet.free_anchor(region.rid, a.at), []


def add_object(a, sheet, region, anchor, inserts, kind, size, props) -> list[dict[str, Any]]:
    oid = ids.new_uuid()
    for insert in inserts:
        insert["item"]["ref"] = oid
    return [{"op": "obj.add", "oid": oid, "kind": kind, "rid": region.rid, "anchor": anchor, "size": size, "z": sheet.next_z(region.rid),
             "props": props}, *inserts]


def cmd_add_text(a: argparse.Namespace) -> int:
    sheet, text = open_sheet(a), smd_text(a, "text")
    region, anchor, inserts = place(a, sheet, "obj")
    width = a.width or (sheet.content_width if inserts else min(260, sheet.content_width))
    return write(a, sheet, add_object(a, sheet, region, anchor, inserts, "text", [width, 0], {"smd": text, "style": a.style, "w": width}))


def cmd_add_qa(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    if (a.q, a.a).count("-") > 1:
        raise NotectlError("標準入力から読めるのは 1 つだけ")
    question, answer = smd_text(a, "q"), smd_text(a, "a")
    region = sheet.region(a.region)
    targets = []
    if a.after is None and a.at is None and region.edition:
        a.after = "end"  # 対象なし → リージョンの流れの末尾（§5.6）
    if a.after not in (None, "end"):
        targets.append({"kind": "block", "ref": sheet.block_uri(region, a.after)})
    region, anchor, inserts = place(a, sheet, "qa")
    props = {
        "q": {"text": question}, "a": {"smd": answer, "state": "done"} | ({"model": a.model} if a.model else {}),
        "targets": targets, "cites": smd.cites(answer), "vis": "shown", "locked": False, "thread": ids.new_thread(),
    }
    return write(a, sheet, add_object(a, sheet, region, anchor, inserts, "qa", [sheet.content_width, 0], props))


def cmd_add_image(a: argparse.Namespace) -> int:
    sheet, data = open_sheet(a), Path(a.image).read_bytes()
    info, sha = image_info(data), jsonio.sha256(data)
    region, anchor, inserts = place(a, sheet, "obj")
    # 画面の写しは 1pt に 2px 入っているので、半分の大きさで原寸になる
    width = a.width or min(info.width / 2, sheet.content_width)
    size = [round(width, 2), round(width * info.height / info.width, 2)]
    props = {"asset": sha, "origin": {"kind": a.origin}} | ({"caption": a.caption} if a.caption else {})
    asset = {"op": "asset.add", "sha256": sha, "ext": info.ext, "bytes": len(data), "mime": info.mime}
    known = sheet.state.assets.get(sha)
    bodies = add_object(a, sheet, region, anchor, inserts, "image", size, props)
    ext = known["ext"] if known else info.ext
    return write(a, sheet, bodies if known else [asset, *bodies], {f"{sha}.{ext}": data})


def cmd_undo(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    grp = a.grp or replay.undo_target(sheet.ops, device())
    if grp is None:
        raise NotectlError("この端末から取り消せる行為が無い")
    if not any(op.get("grp") == grp and op["op"] not in ("undo", "redo") for op in sheet.ops):
        raise NotectlError(f"このシートに無いグループ: {grp}")
    if (grp in sheet.state.disabled) != a.redo:
        raise NotectlError(f"{'取り消されていない' if a.redo else 'もう取り消してある'}: {grp}")
    return write(a, sheet, [{"op": "redo" if a.redo else "undo", "grp": grp}])


def cmd_export_md(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    if not a.output:
        sys.stdout.write(exportmd.export(sheet))
        return 0
    out = Path(a.output)
    if out.resolve().is_relative_to(sheet.path.resolve()):
        raise NotectlError("シートの中には書き出さない（view/ はアプリが作る）")
    jsonio.write_atomic(out, exportmd.export(sheet, out).encode())
    say(out)
    return 0


# --- 型とスキル


def cmd_patterns_list(a: argparse.Namespace) -> int:
    entries = [e for e in bible.load_all(Vault.find(a.vault)) if a.status is None or e.pattern.get("status") == a.status]
    if a.json:
        emit([{"id": e.path.name, "ok": not e.has_errors} | {k: e.pattern.get(k) for k in ("name", "level", "status", "rev", "when", "stats")}
              for e in entries])
        return 0
    for e in entries:
        p = e.pattern
        mark = "  ← " + str(e.issues[0]) if e.issues else ""
        say(f"{e.path.name}  {p.get('status', '?'):<9} rev {p.get('rev', '?')}  {p.get('level', '?'):<7} {p.get('name', '')}{mark}")
    return 0


def cmd_patterns_show(a: argparse.Namespace) -> int:
    entry = bible.load(bible.find(Vault.find(a.vault), a.id))
    emit({"pattern": entry.pattern, "skeleton": entry.skeleton, "issues": [str(i) for i in entry.issues]})
    return 0


def _report(named: list[tuple[str, list[Any]]]) -> int:
    issues = [(name, i) for name, found in named for i in found]
    say(*(f"{'誤り' if i.severity == 'error' else '注意'}  {name}: {i}" for name, i in issues))
    errors = sum(i.severity == "error" for _, i in issues)
    say(f"{len(named)} 件を調べた。誤り {errors} 件、注意 {len(issues) - errors} 件")
    return 1 if errors else 0


def cmd_patterns_validate(a: argparse.Namespace) -> int:
    vault = Vault.find(a.vault)
    entries = [bible.load(bible.find(vault, i)) for i in a.id] if a.id else bible.load_all(vault)
    return _report([(e.path.name, e.issues) for e in entries])


def cmd_patterns_commit(a: argparse.Namespace) -> int:
    result, rev = bible.commit(Vault.find(a.vault), a.id, a.reason)
    say({"unchanged": f"変わっていない（rev {rev}）", "copied": f"版の写しが無かったので、今の中身を rev {rev} の写しとして残した",
         "committed": f"rev {rev} にした"}[result])
    return 0


def cmd_patterns_status(a: argparse.Namespace) -> int:
    if a.superseded_by and a.status != "retired":
        raise NotectlError("後継を指せるのは retired にするときだけ")
    result, rev = bible.commit(Vault.find(a.vault), a.id, a.reason, status=a.status, superseded_by=a.superseded_by)
    say(f"{a.status}（rev {rev}）" + ("" if result == "committed" else "。もとからこの状態"))
    return 0


def cmd_patterns_index(a: argparse.Namespace) -> int:
    vault = Vault.find(a.vault)
    bible.write_lists(vault)
    say(vault.patterns.parent / "INDEX.md", vault.patterns.parent / "CHANGELOG.md")
    return 0


def cmd_skills_list(a: argparse.Namespace) -> int:
    vault = Vault.find(a.vault)
    for name in bible.skill_names(vault):
        path = bible.skill_file(vault, name)
        say(f"{name}  {jsonio.sha256_file(path)[:12]}  {path.stat().st_size} バイト")
    return 0


def cmd_skills_check(a: argparse.Namespace) -> int:
    vault = Vault.find(a.vault)
    return _report([(name, bible.skill_issues(vault, name)) for name in bible.skill_names(vault)])


def cmd_skills_commit(a: argparse.Namespace) -> int:
    say(bible.commit_skill(Vault.find(a.vault), a.name, a.reason))
    return 0


def cmd_skills_add_rule(a: argparse.Namespace) -> int:
    say(bible.add_rule(Vault.find(a.vault), a.name, a.rule, a.case))
    return 0


# --- 運び方


def cmd_flow_runs(a: argparse.Namespace) -> int:
    for r in flow.runs(open_sheet(a).state):
        say(f"{r.id}  {r.slot}  {r.lap}周目  {r.pattern[0]} rev {r.pattern[1]}  差し込み {len(r.patches)} 件  " + (f"終わり（{r.ended}）" if r.ended else "実行中"))
    return 0


def cmd_flow_patch(a: argparse.Namespace) -> int:
    sheet = open_sheet(a)
    vault = Vault.containing(sheet.path) or Vault.find(a.vault)
    active = [r for r in flow.runs(sheet.state) if not r.ended]
    if a.run is None and len(active) != 1:
        raise NotectlError("--run で実行を選ぶ: " + ("、".join(r.id for r in active) or "実行中の運び方が無い"))
    run = next((r for r in active if a.run in (None, r.id)), None)
    if run is None:
        raise NotectlError(f"実行中ではない: {a.run}")
    try:
        edits = jsonio.parse(sys.stdin.buffer.read() if a.file == "-" else Path(a.file).read_bytes())
    except JSONFormatError as e:
        raise NotectlError(f"編集が JSON として読めない: {e}") from e
    if isinstance(edits, dict):
        edits = edits.get("edits", [edits])
    vocab = flow.load_vocab(vault)
    issues = flow.check_edits(run, flow.load_pattern(vault, run.pattern), edits, vocab)
    if errors := [i for i in issues if i.severity == "error"]:
        raise NotectlError("差し込めない:\n" + "\n".join(f"  {i}" for i in errors))
    for i in issues:
        print(f"注意  {i}", file=sys.stderr)
    if vocab is None:
        print("注意  vocab.json が無いので、事象と操作の名前は確かめていない", file=sys.stderr)
    body = {"op": "flow.run.patch", "run": run.id, "patch_id": ids.dated("fp", ids.local_now()), "edits": edits, "via": "notectl"}
    if a.reason:
        body["reason"] = a.reason
    return write(a, sheet, [body])


# --- 引数


def parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--vault", help="Vault のフォルダ（既定: 環境変数 NOTECTL_VAULT、今いるフォルダの親、設定の順に探す）")
    root = argparse.ArgumentParser(prog="notectl", description="ReadingSheet の Vault を検証・編集する")

    def group(name: str, text: str):
        return top.add_parser(name, help=text).add_subparsers(required=True, metavar="操作")

    def command(where, name: str, run, text: str, *, output: bool = False, sheet: bool = False, writes: bool = False):
        p = where.add_parser(name, help=text, description=text, parents=[common])
        p.set_defaults(func=run)
        if sheet:
            p.add_argument("sheet", help="シートのフォルダ、book_id、または名前の一部")
        if output or writes:
            p.add_argument("--json", action="store_true", help="JSON で出す")
        if writes:
            p.add_argument("--dry-run", action="store_true", help="書かずに、書く op を見せる")
        return p

    top = root.add_subparsers(required=True, metavar="コマンド")

    p = command(top, "validate", cmd_validate, "検証する（Vault・シート・配送・型・運び方・単体の JSON）", output=True)
    p.add_argument("path", nargs="?", help="既定は Vault 全体")
    p.add_argument("--kind", choices=list(check.SHAPES), help="単体の JSON の種類（format から分からないとき）")

    command(top, "sheets", cmd_sheets, "シートの一覧", output=True)
    p = command(top, "info", cmd_info, "シートの様子（リージョン・版・ブロック）", output=True, sheet=True)
    p.add_argument("--blocks", action="store_true", help="版のブロックの bid と表示の文字列も出す")
    p = command(top, "log", cmd_log, "操作の履歴（新しいものが下）", output=True, sheet=True)
    p.add_argument("--limit", type=int, default=20)

    def placing(p) -> None:
        p.add_argument("--region", help="rid か chapter_id（リージョンが 1 つなら省ける）")
        p.add_argument("--after", metavar="BID", help="版の流れの、このブロックの直後に差し込む（end なら末尾）")
        p.add_argument("--at", type=point, metavar="X,Y", help="自由領域の中の位置。--block・--quote と使うと、そこからのずれ（pt）")

    def anchoring(p) -> None:
        placing(p)
        p.add_argument("--block", metavar="BID", help="このブロックに付ける（--at が要る）")
        p.add_argument("--quote", metavar="語", help="本文のこの語に付ける（--at が要る）")
        p.add_argument("--nth", type=int, help="同じ語がいくつもあるとき、何番目か")

    p = command(top, "add-text", cmd_add_text, "テキストを置く", sheet=True, writes=True)
    p.add_argument("text", help="本文（SMD）。- なら標準入力")
    p.add_argument("--style", choices=("body", "note", "title"), default="note")
    p.add_argument("--width", type=float, help="幅（pt）")
    anchoring(p)

    p = command(top, "add-qa", cmd_add_qa, "問いと答えのカードを置く（アプリは答えを作り直さない）", sheet=True, writes=True)
    p.add_argument("--q", required=True, help="問い。- なら標準入力")
    p.add_argument("--a", required=True, help="答え（SMD）。- なら標準入力")
    p.add_argument("--model", help="答えを作ったモデル")
    placing(p)
    p.set_defaults(quote=None, block=None, nth=None)

    p = command(top, "add-image", cmd_add_image, "画像を貼る", sheet=True, writes=True)
    p.add_argument("image", help="PNG・JPEG・WebP・GIF")
    p.add_argument("--width", type=float, help="幅（pt）。既定は画素の半分（段の幅まで）")
    p.add_argument("--caption")
    p.add_argument("--origin", choices=("paste", "photo", "screenshot", "camera", "scan", "pdf"), default="paste")
    anchoring(p)

    for name, redo, text in (("undo", False, "行為を取り消す（既定は、この端末の最後の行為）"), ("redo", True, "取り消した行為を戻す")):
        p = command(top, name, cmd_undo, text, sheet=True, writes=True)
        p.add_argument("--grp", required=redo, help="行為のグループ（log で見られる）")
        p.set_defaults(redo=redo)

    p = command(top, "export-md", cmd_export_md, "シートを Markdown で書き出す", sheet=True)
    p.add_argument("-o", "--output", help="書き出すファイル（既定は標準出力）")

    where = group("patterns", "型の一覧・検査・改訂")
    p = command(where, "list", cmd_patterns_list, "型の一覧", output=True)
    p.add_argument("--status")
    command(where, "show", cmd_patterns_show, "型の中身").add_argument("id")
    command(where, "validate", cmd_patterns_validate, "型を検査する").add_argument("id", nargs="*")
    p = command(where, "commit", cmd_patterns_commit, "手で直した pattern.json・skeleton.json を新しい版にする")
    p.add_argument("id")
    p.add_argument("--reason", required=True, help="直した理由（changelog に残る）")
    p = command(where, "status", cmd_patterns_status, "使う・休ませる・引退させる")
    p.add_argument("id")
    p.add_argument("status", choices=bible.STATUSES)
    p.add_argument("--reason", required=True)
    p.add_argument("--superseded-by", metavar="ID", help="後継の型（retired のとき）")
    command(where, "index", cmd_patterns_index, "INDEX.md と CHANGELOG.md を作り直す")

    where = group("skills", "スキル文書の検査・改訂")
    command(where, "list", cmd_skills_list, "スキルの一覧")
    command(where, "check", cmd_skills_check, "スキルを検査する")
    p = command(where, "commit", cmd_skills_commit, "手で直した理由を CHANGELOG.md に残す")
    p.add_argument("name")
    p.add_argument("--reason", required=True)
    p = command(where, "add-rule", cmd_skills_add_rule, "「学んだ規則」に 1 つ足す")
    p.add_argument("name")
    p.add_argument("rule")
    p.add_argument("--case", help="もとになった赤ペンのケースの ID")

    where = group("flow", "運び方の実行と差し込み")
    command(where, "runs", cmd_flow_runs, "シートの運び方の実行", sheet=True)
    p = command(where, "patch", cmd_flow_patch, "実行中の周回に差し込む", sheet=True, writes=True)
    p.add_argument("--run", help="実行の ID（実行中が 1 つなら省ける）")
    p.add_argument("--file", required=True, help="編集の配列の JSON（§15.4.7）。- なら標準入力")
    p.add_argument("--reason")

    where = group("delivery", "kocr の配送の検証と目録作り")
    p = command(where, "check", cmd_delivery_check, "配送フォルダを契約（§8）どおりに検証する", output=True)
    p.add_argument("path")
    p = command(where, "seal", cmd_delivery_seal, "今あるファイルから delivery.json を作り直す")
    p.add_argument("path")
    p.add_argument("--book-id", help="既定はフォルダの名前")
    return root


def main(argv: list[str] | None = None) -> int:
    a = parser().parse_args(argv)
    try:
        return a.func(a)
    except (NotectlError, OSError) as e:
        print(f"notectl: {e}", file=sys.stderr)
        return 1


def entry() -> None:
    # Windows の既定の文字コードでは、日本語の出力が落ちるか化ける
    for stream in (sys.stdin, sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    sys.exit(main())
