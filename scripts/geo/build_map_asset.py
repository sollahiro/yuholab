#!/usr/bin/env python3
"""世界地図の形状アセットを作る（アプリ同梱用）。

入力: Natural Earth の ne_110m_admin_0_countries.geojson（パブリックドメイン）。
出力: {"countries": {ISO2: [ring, ...]}, "markers": {ISO2: [lon, lat]}}。
  - ring は [lon, lat] を小数1桁に丸めた点列（外周と穴を区別せず、塗りは even-odd）。国は辞書に無いものも全部入れる（下地用）。
  - 110m に無い小さな国・地域は markers に点で入れる（辞書の国キーのうち形状の無いもの）。
使い方: python3 -I scripts/geo/build_map_asset.py <geojson> <out.json> [<out.swift>]
  out.swift を渡すと、アプリ同梱用の Swift ソース（`WorldMapShapes`）も書く。
"""
import json
import sys
from pathlib import Path

# 110m に形状が無い辞書の国キー（経度, 緯度）。
MARKERS = {
    "HK": (114.17, 22.32), "MO": (113.55, 22.20), "SG": (103.82, 1.35),
    "MV": (73.50, 3.20), "WS": (-172.10, -13.76), "FM": (158.20, 6.92),
    "BM": (-64.75, 32.30), "KY": (-81.25, 19.31), "MH": (171.18, 7.13),
    "BH": (50.55, 26.07),
}


def rings(geometry):
    polys = geometry["coordinates"] if geometry["type"] == "MultiPolygon" else [geometry["coordinates"]]
    for poly in polys:
        for ring in poly:
            yield [[round(x, 1), round(y, 1)] for x, y in ring]


SWIFT_TEMPLATE = '''// 自動生成: python3 -I scripts/geo/build_map_asset.py <Natural Earth 110m geojson> <out.json> <この Swift>
// 元データは Natural Earth（パブリックドメイン）。手で編集しない。
import Foundation

/// 世界地図の形状。国は ISO alpha-2 → 外周・穴の点列（[経度, 緯度]。塗りは even-odd）、
/// 110m に形状が無い小さな国・地域は点（`markers`）。
enum WorldMapShapes {
    struct Shapes: Decodable {
        var countries: [String: [[[Double]]]]
        var markers: [String: [Double]]
    }

    static let shapes: Shapes = {
        guard let data = json.data(using: .utf8),
            let shapes = try? JSONDecoder().decode(Shapes.self, from: data)
        else { return Shapes(countries: [:], markers: [:]) }
        return shapes
    }()

    private static let json = #"""
%s
"""#
}
'''


def main(src, dst, swift_dst=None):
    data = json.loads(Path(src).read_text())
    master = json.loads((Path(__file__).resolve().parents[2] / "assets/geo/master.json").read_text())
    keys = {e["key"] for e in master["entities"] if e["type"] == "COUNTRY"}
    countries = {}
    for f in data["features"]:
        p = f["properties"]
        iso = p.get("ISO_A2_EH") or p.get("ISO_A2")
        # 辞書に無い国も下地として全部描く。ISO が付かない地域（コソボなど）は 3 文字コードで持つ。
        if not iso or iso == "-99":
            iso = p["ADM0_A3"]
        countries[iso] = list(rings(f["geometry"]))
    missing = sorted(keys - set(countries))
    unknown = [k for k in missing if k not in MARKERS]
    if unknown:
        sys.exit(f"形状も点も無い国キー: {unknown}")
    out = {"countries": countries, "markers": {k: list(MARKERS[k]) for k in missing}}
    text = json.dumps(out, separators=(",", ":"))
    Path(dst).write_text(text)
    if swift_dst:
        Path(swift_dst).write_text(SWIFT_TEMPLATE % text)
    print(f"countries={len(countries)} markers={len(missing)} bytes={Path(dst).stat().st_size}")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    main(*sys.argv[1:])
