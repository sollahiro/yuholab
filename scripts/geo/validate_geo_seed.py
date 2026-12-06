#!/usr/bin/env python3
"""地理タグ seed（assets/geo/master.json, aliases.json）の整合性検査とカバー率の算出。

使い方:
  python3 -I scripts/geo/validate_geo_seed.py
  python3 -I scripts/geo/validate_geo_seed.py --labels labels.tsv   # label<TAB>行数<TAB>金額加重% の TSV

終了コード: 整合性エラーがあれば 1。カバー率は報告のみ（失敗にしない）。
"""
import argparse
import json
import re
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "assets" / "geo"
TYPES = {"COUNTRY", "REGION", "GROUP", "RELATIVE", "RESIDUAL"}
REL_TYPES = {"CONTAINS", "MEMBER_OF", "ALIAS_OF", "SIMILAR_TO", "OVERLAPS"}
KINDS = {"KEYS", "DIFFERENCE", "OTHERS", "RELATIVE", "NON_GEO", "UNRESOLVED"}


def norm(s: str) -> str:
    return unicodedata.normalize("NFKC", s).replace(" ", "").replace("　", "")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--labels")
    args = ap.parse_args()
    master = json.loads((ROOT / "master.json").read_text())
    aliases = json.loads((ROOT / "aliases.json").read_text())["aliases"]
    errors: list[str] = []

    ents = {e["key"]: e for e in master["entities"]}
    if len(ents) != len(master["entities"]):
        errors.append("master: key が重複している")
    for k, e in ents.items():
        if e["type"] not in TYPES:
            errors.append(f"master: {k} の type が不正 {e['type']}")
        if e["type"] == "COUNTRY" and not re.fullmatch(r"[A-Z]{2}", k):
            errors.append(f"master: 国キーが ISO alpha-2 でない {k}")
        if e["type"] == "REGION" and not k.startswith("R:"):
            errors.append(f"master: 地域キーが R: で始まらない {k}")
        if e["type"] == "GROUP" and not k.startswith("G:"):
            errors.append(f"master: グループキーが G: で始まらない {k}")

    contains: dict[str, list[str]] = {}
    for r in master["relations"]:
        if r["type"] not in REL_TYPES:
            errors.append(f"relation: type が不正 {r}")
        for side in ("from", "to"):
            if r[side] not in ents:
                errors.append(f"relation: 未登録キー {r[side]}")
        if r["type"] == "CONTAINS":
            contains.setdefault(r["from"], []).append(r["to"])

    # CONTAINS の循環検査と国集合への展開
    state: dict[str, int] = {}
    expansion: dict[str, set[str]] = {}

    def expand(k: str, stack: tuple[str, ...] = ()) -> set[str]:
        if k in expansion:
            return expansion[k]
        if k in stack:
            errors.append(f"relation: CONTAINS が循環 {' > '.join(stack + (k,))}")
            return set()
        e = ents.get(k)
        if e is None:
            return set()
        if e["type"] == "COUNTRY":
            expansion[k] = {k}
            return expansion[k]
        out: set[str] = set()
        for c in contains.get(k, []):
            out |= expand(c, stack + (k,))
        expansion[k] = out
        return out

    for k, e in ents.items():
        if e["type"] in ("REGION", "GROUP") and not expand(k):
            errors.append(f"master: {k} が国に展開できない")

    # 名前の衝突（別キーが同じ正規化名を持つ）
    seen: dict[str, str] = {}
    for k, e in ents.items():
        for n in [e["name"]] + e["names"]:
            nn = norm(n)
            if nn in seen and seen[nn] != k:
                errors.append(f"master: 名前 {n} が {seen[nn]} と {k} で衝突")
            seen.setdefault(nn, k)

    def check_key(label: str, k: str) -> None:
        if k not in ents:
            errors.append(f"aliases: {label} が未登録キー {k} を参照")

    for label, res in aliases.items():
        if label != norm(label):
            errors.append(f"aliases: {label} が正規化済みでない")
        kind = res.get("kind")
        if kind not in KINDS:
            errors.append(f"aliases: {label} の kind が不正 {kind}")
            continue
        if kind == "KEYS":
            for k in res["keys"]:
                check_key(label, k)
            if res.get("parent"):
                check_key(label, res["parent"])
                if res["parent"] in res["keys"]:
                    errors.append(f"aliases: {label} の parent が keys と同じ")
        elif kind == "DIFFERENCE":
            for k in ([res["base"]] if isinstance(res["base"], str) else res["base"]) + res["except"]:
                check_key(label, k)
        elif kind == "OTHERS":
            check_key(label, res["parent"])
        elif kind == "RELATIVE":
            check_key(label, res["key"])

    print(f"entities={len(ents)} relations={len(master['relations'])} aliases={len(aliases)}")

    if args.labels:
        total = 0.0
        by_kind: dict[str, float] = {}
        missing: list[str] = []
        for line in Path(args.labels).read_text().splitlines():
            label, _rows, pct = line.split("\t")[:3]
            res = aliases.get(norm(label))
            if res is None:
                missing.append(label)
                continue
            by_kind[res["kind"]] = by_kind.get(res["kind"], 0.0) + float(pct)
            total += float(pct)
        print("金額加重カバー率（辞書にある行のみ）")
        for k, v in sorted(by_kind.items(), key=lambda x: -x[1]):
            print(f"  {k}: {v:.3f}%")
        if missing:
            print(f"辞書に無いラベル {len(missing)} 件: {missing[:10]}")

    for e in errors:
        print("ERROR:", e)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
