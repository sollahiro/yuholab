import SwiftUI

/// 地域別カードの世界地図。塗る国は開示の行（地理タグ）で決まり、色は一覧の行の色と同じ。
/// 形状は `WorldMapShapes`（Natural Earth 110m）。投影は正距円筒で、枠に収まる大きさで中央に置く。
struct RegionMapPanel: View {
    var model: RegionMapModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RegionMapCanvas(fills: model.fills)
                .frame(height: ChartStyle.height)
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
            AnalysisNote(text: "最新年度の地域別売上の構成比です。地図は開示された区分の範囲を塗っています（「その他」は塗りません）。")
        }
    }
}

private struct RegionMapCanvas: View {
    var fills: [String: Int]

    private static let lonSpan = 360.0
    private static let latTop = 84.0
    private static let latBottom = -58.0

    var body: some View {
        Canvas { context, size in
            let latSpan = Self.latTop - Self.latBottom
            let scale = min(size.width / Self.lonSpan, size.height / latSpan)
            let originX = (size.width - Self.lonSpan * scale) / 2
            let originY = (size.height - latSpan * scale) / 2
            func point(_ lonLat: [Double]) -> CGPoint {
                CGPoint(
                    x: originX + (lonLat[0] + 180) * scale,
                    y: originY + (Self.latTop - lonLat[1]) * scale)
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
