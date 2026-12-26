#!/usr/bin/env python3
"""hapis/catalog.json の検査。

static        : 重複（operation_id / method+path）、visibility の値、public ルートの description。違反は失敗。
diff --base R : R との merge-base からの破壊的変更と description の変更を表示する。失敗にしない。
"""

import argparse
import collections
import json
import os
import subprocess
import sys

CATALOG = "hapis/catalog.json"


def route(ep: dict) -> str:
    return f"{str(ep.get('method', '')).upper()} {ep.get('path', '')}"


def static_errors(catalog: dict) -> list[str]:
    endpoints = catalog.get("endpoints") or []
    if not endpoints:
        return ["endpoints が空です"]
    errors = []
    for name, keys in (
        ("method + path", [route(e) for e in endpoints]),
        ("operation_id", [e["operation_id"] for e in endpoints if e.get("operation_id")]),
    ):
        errors += [f"{name} が重複: {k}" for k, n in collections.Counter(keys).items() if n > 1]
    for ep in endpoints:
        # 省略は HAPIS 側で public になる。
        visibility = ep.get("visibility", "public")
        if visibility not in ("public", "private"):
            errors.append(f"visibility は public か private: {route(ep)} = {visibility!r}")
        if visibility == "public" and not str(ep.get("description") or "").strip():
            errors.append(f"public ルートに description がない: {route(ep)}")
    return errors


def parameters(ep: dict) -> dict:
    return {(p.get("in"), p.get("name")): p for p in ep.get("parameters") or []}


def breaking_changes(old: dict, new: dict) -> list[str]:
    after = {route(e): e for e in new.get("endpoints") or []}
    out = []
    for ep in old.get("endpoints") or []:
        key = route(ep)
        cur = after.get(key)
        if cur is None:
            out.append(f"ルートの削除（method / path の変更を含む）: {key}")
            continue
        if ep.get("operation_id") != cur.get("operation_id"):
            out.append(f"operation_id の削除・改名: {key} {ep.get('operation_id')} → {cur.get('operation_id')}")
        if ep.get("visibility", "public") == "public" and cur.get("visibility") == "private":
            out.append(f"public → private: {key}")
        before_params, after_params = parameters(ep), parameters(cur)
        for pk, p in before_params.items():
            q = after_params.get(pk)
            if q is None:
                out.append(f"パラメータの削除: {key} {pk[1]}")
                continue
            a, b = p.get("schema") or {}, q.get("schema") or {}
            if a.get("type") != b.get("type"):
                out.append(f"パラメータの型変更: {key} {pk[1]} {a.get('type')} → {b.get('type')}")
            if "enum" in b:
                gone = [v for v in a.get("enum", []) if v not in b["enum"]]
                if gone or "enum" not in a:
                    detail = f"削除 {gone}" if gone else "制限を追加"
                    out.append(f"パラメータの選択肢を狭めた: {key} {pk[1]} {detail}")
        for pk, q in after_params.items():
            if q.get("required") and not before_params.get(pk, {}).get("required"):
                out.append(f"必須パラメータの追加: {key} {pk[1]}")
    return out


def descriptions(catalog: dict) -> dict[str, str]:
    out = {"api": (catalog.get("api") or {}).get("description", "")}
    for ep in catalog.get("endpoints") or []:
        out[route(ep)] = ep.get("description", "")
        for (_, name), p in parameters(ep).items():
            out[f"{route(ep)} ?{name}"] = p.get("description", "")
    return out


def description_changes(old: dict, new: dict) -> list[tuple[str, str, str]]:
    before, after = descriptions(old), descriptions(new)
    return [
        (k, before.get(k, ""), after.get(k, ""))
        for k in sorted(before.keys() | after.keys())
        if before.get(k, "") != after.get(k, "")
    ]


def load_base(base: str) -> dict | None:
    merge_base = subprocess.run(
        ["git", "merge-base", base, "HEAD"], check=True, capture_output=True, text=True
    ).stdout.strip()
    shown = subprocess.run(["git", "show", f"{merge_base}:{CATALOG}"], capture_output=True, text=True)
    return json.loads(shown.stdout) if shown.returncode == 0 else None


def report(old: dict, new: dict) -> None:
    breaking = breaking_changes(old, new)
    described = description_changes(old, new)
    if not breaking and not described:
        print("カタログの破壊的変更・説明文の変更はありません")
        return
    lines = ["### hapis/catalog.json の変更", ""]
    if breaking:
        lines += ["**破壊的変更の可能性（意図したものか確認）**", ""] + [f"- {b}" for b in breaking] + [""]
        for b in breaking:
            print(f"::warning file={CATALOG}::{b}")
    if described:
        lines += ["**説明文の変更（AI のツール選択に影響）**", ""]
        for key, a, b in described:
            lines += [f"- `{key}`", f"  - 前: {a or '（なし）'}", f"  - 後: {b or '（なし）'}"]
        print(f"::warning file={CATALOG}::説明文の変更が {len(described)} 件あります（run の Summary を確認）")
    text = "\n".join(lines) + "\n"
    print(text)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write(text)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("static")
    sub.add_parser("diff").add_argument("--base", required=True)
    ns = parser.parse_args()

    with open(CATALOG, encoding="utf-8") as f:
        new = json.load(f)
    if ns.command == "static":
        errors = static_errors(new)
        for e in errors:
            print(f"::error file={CATALOG}::{e}")
        if not errors:
            print(f"OK: {CATALOG}（{len(new['endpoints'])} ルート）")
        return 1 if errors else 0
    old = load_base(ns.base)
    if old is not None:
        report(old, new)
    return 0


if __name__ == "__main__":
    sys.exit(main())
