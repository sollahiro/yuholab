import SwiftUI

/// 地域別カードの世界地図。塗る国は開示の行（地理タグ）で決まり、色は一覧の行の色と同じ。
/// 形状は `WorldMapShapes`（Natural Earth 110m）。投影は正距円筒で、枠に収まる大きさで中央に置く。
struct RegionMapPanel: View {
    var model: RegionMapModel
    /// ダブルタップで拡大した倍率（1 は全体）と、拡大の中心（タップした位置。地図の枠の座標）。
    @State private var zoom: CGFloat = 1
    @State private var focus: CGPoint = .zero

    private static let zoomedScale: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RegionMapCanvas(fills: model.fills, items: model.items, zoom: zoom, focus: focus)
                .frame(height: ChartStyle.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { location in
                    // 全体表示ならタップした位置を中心に拡大、拡大中なら全体に戻す。
                    if zoom == 1 {
                        focus = location
                        zoom = Self.zoomedScale
                    } else {
                        zoom = 1
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "地域別売上の世界地図。"
                        + model.items.map { "\($0.label) \(Format.percent($0.share * 100))" }.joined(separator: "、"))
            VStack(spacing: 8) {
                ForEach(model.items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(item.isOthers ? Theme.textMuted.opacity(0.35) : BreakdownPalette.color(item.id))
                            .frame(width: 10, height: 10)
                        Text(item.label)
                            .font(.subheadline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        Text(Format.percent(item.share * 100))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                }
            }
            AnalysisNote(text: "最新年度の地域別売上の構成比です。地図は開示された区分の範囲を塗っています（「その他」は塗りません）。ダブルタップで拡大、もう一度で戻ります。")
        }
    }
}

private struct RegionMapCanvas: View {
    var fills: [String: Int]
    var items: [RegionMapModel.Item]
    var zoom: CGFloat
    var focus: CGPoint

    /// 構成比がこれ未満の行は、地図に数値を置かない（小さい塗りに文字が収まらない）。
    private static let labelMinShare = 0.03

    /// 国ごとの「最も大きい外周」の面積と重心（経度・緯度）。数値の置き場所に使う。形状は変わらないので 1 回だけ計算する。
    private static let anchors: [String: (area: Double, lon: Double, lat: Double)] = {
        var result: [String: (area: Double, lon: Double, lat: Double)] = [:]
        for (iso, rings) in WorldMapShapes.shapes.countries {
            var best: (area: Double, lon: Double, lat: Double)?
            for ring in rings where ring.count > 2 {
                var twiceArea = 0.0, cx = 0.0, cy = 0.0
                for index in ring.indices {
                    let a = ring[index], b = ring[(index + 1) % ring.count]
                    let cross = a[0] * b[1] - b[0] * a[1]
                    twiceArea += cross
                    cx += (a[0] + b[0]) * cross
                    cy += (a[1] + b[1]) * cross
                }
                let area = abs(twiceArea) / 2
                guard area > 0 else { continue }
                if best == nil || area > best!.area {
                    best = (area, cx / (3 * twiceArea), cy / (3 * twiceArea))
                }
            }
            if let best { result[iso] = best }
        }
        return result
    }()

    /// 行ごとの数値の置き場所（その行で塗る国のうち、最も大きい外周の重心）。
    private func labelPositions() -> [(item: RegionMapModel.Item, lon: Double, lat: Double)] {
        items.compactMap { item in
            guard !item.isOthers, item.share >= Self.labelMinShare else { return nil }
            let anchor = fills.filter { $0.value == item.id }.compactMap { Self.anchors[$0.key] }
                .max { $0.area < $1.area }
            guard let anchor else { return nil }
            return (item, anchor.lon, anchor.lat)
        }
    }

    private static let lonSpan = 360.0
    private static let latTop = 84.0
    private static let latBottom = -58.0

    var body: some View {
        Canvas { context, size in
            let latSpan = Self.latTop - Self.latBottom
            let scale = min(size.width / Self.lonSpan, size.height / latSpan)
            let originX = (size.width - Self.lonSpan * scale) / 2
            let originY = (size.height - latSpan * scale) / 2
            // 拡大は、タップした位置が動かないように、その点を中心に広げる（枠からはみ出た分は切れる）。
            func point(_ lonLat: [Double]) -> CGPoint {
                let x = originX + (lonLat[0] + 180) * scale
                let y = originY + (Self.latTop - lonLat[1]) * scale
                return CGPoint(x: focus.x + (x - focus.x) * zoom, y: focus.y + (y - focus.y) * zoom)
            }
            let shapes = WorldMapShapes.shapes
            let base = Theme.textMuted.opacity(0.18)
            // 先に全部を下地の色で塗り、そのあと塗る国だけ上から重ねる。
            for (iso, rings) in shapes.countries {
                var path = Path()
                for ring in rings where ring.count > 2 {
                    path.move(to: point(ring[0]))
                    for lonLat in ring.dropFirst() { path.addLine(to: point(lonLat)) }
                    path.closeSubpath()
                }
                let color = fills[iso].map { BreakdownPalette.color($0) } ?? base
                context.fill(path, with: .color(color), style: FillStyle(eoFill: true))
                context.stroke(path, with: .color(Color.black.opacity(0.25)), lineWidth: 0.4)
            }
            // 構成比の数値を、塗った範囲の上に置く（黒の縁取り＋白）。
            for label in labelPositions() {
                let text = Text(Format.percent(label.item.share * 100))
                    .font(.caption.bold())
                let center = point([label.lon, label.lat])
                let black = context.resolve(text.foregroundStyle(Color.black))
                for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                    context.draw(black, at: CGPoint(x: center.x + dx, y: center.y + dy))
                }
                context.draw(context.resolve(text.foregroundStyle(Color.white)), at: center)
            }
            // 110m に形状が無い小さな国・地域は点で出す（塗る国だけ）。
            for (iso, lonLat) in shapes.markers where lonLat.count == 2 {
                guard let rank = fills[iso] else { continue }
                let center = point(lonLat)
                let dot = Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
                context.fill(dot, with: .color(BreakdownPalette.color(rank)))
                context.stroke(dot, with: .color(Color.black.opacity(0.4)), lineWidth: 0.6)
            }
        }
    }
}

/// 地図とグラフの切り替え（アイコン 2 つ）。
struct RegionViewToggle: View {
    @Binding var showMap: Bool

    var body: some View {
        Picker("地域別の表示", selection: $showMap) {
            Image(systemName: "globe.asia.australia.fill")
                .accessibilityLabel("世界地図")
                .tag(true)
            Image(systemName: "chart.bar.fill")
                .accessibilityLabel("グラフ")
                .tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}
