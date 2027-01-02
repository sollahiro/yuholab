#!/usr/bin/env python3
"""assets/geo/*.json を Swift のソースに埋め込む（Sources/BltCore/Analysis/Geography/GeoTagSeed.generated.swift）。

JSON が正本。パッケージにリソースを足さず、Linux / macOS / iOS で同じように読める。
  python3 -I scripts/geo/generate_swift_seed.py          # 書き出し
  python3 -I scripts/geo/generate_swift_seed.py --check  # 同期の検査（差があれば終了コード 1）
"""
import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "Sources" / "BltCore" / "Analysis" / "GeoTagSeed.generated.swift"


def render() -> str:
    master = (ROOT / "assets" / "geo" / "master.json").read_text()
    aliases = (ROOT / "assets" / "geo" / "aliases.json").read_text()
    for name, body in (("master", master), ("aliases", aliases)):
        if '"""#' in body:
            raise SystemExit(f"{name}.json に生文字列の終端が含まれる")
    return (
        "// 自動生成。手で編集しない。\n"
        "// 正本は assets/geo/master.json と aliases.json。\n"
        "// 再生成: python3 -I scripts/geo/generate_swift_seed.py\n"
        "// 同期検査: python3 -I scripts/geo/generate_swift_seed.py --check\n\n"
        "enum GeoTagSeed {\n"
        '    static let masterJSON = #"""\n' + master + '"""#\n\n'
        '    static let aliasesJSON = #"""\n' + aliases + '"""#\n'
        "}\n"
    )


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args()
    text = render()
    if args.check:
        if not OUT.exists() or OUT.read_text() != text:
            print("GeoTagSeed.generated.swift が assets/geo と同期していない。"
                  "python3 -I scripts/geo/generate_swift_seed.py を実行する")
            return 1
        return 0
    OUT.write_text(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
