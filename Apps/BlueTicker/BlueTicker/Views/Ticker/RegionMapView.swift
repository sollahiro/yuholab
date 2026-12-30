import SwiftUI

/// 地域別カードの世界地図。塗る国は開示の行（地理タグ）で決まり、色は一覧の行の色と同じ。
/// 形状は `WorldMapShapes`（Natural Earth 110m）。投影は正距円筒で、枠に収まる大きさで中央に置く。
struct RegionMapPanel: View {
    var model: RegionMapModel
    /// 売上高の呼び名。銀行は「経常収益」。
    var salesName = "売上高"
    @Environment(\.chartColumnLeading) private var columnLeading
    @Environment(\.shortCharts) private var short
    @Environment(\.tightCharts) private var tight
    /// 拡大の倍率（1 は全体）、拡大の中心（地図の枠の座標）、拡大中にドラッグで動かした量。
    @State private var zoom: CGFloat = 1
    @State private var focus: CGPoint = .zero
    @State private var pan: CGSize = .zero
    /// ドラッグ・ピンチを始めたときの値（ジェスチャの途中で基準にする）。
    @State private var dragStart: CGSize?
    @State private var pinchStart: CGFloat?

    private static let zoomedScale: CGFloat = 3

    /// 地図を固定して出す範囲（国の ISO コード）。日本だけを塗る会社は日本、塗った国がひとまとまりの地域（日本と中国のあたりなど）に
    /// 収まるときはその範囲。世界じゅうに散らばるときは空（世界全体で、拡大・ドラッグができる）。
    private var fitCountries: [String] {
        if let fit = model.fit { return [fit] }
        return RegionMapFit.compactCountries(painted: Array(model.fills.keys))
    }
    private static let maxScale: CGFloat = 8

    /// 地図が枠から外へ動かないよう、動かす量を端で止める。
    private func clamped(_ pan: CGSize, zoom z: CGFloat, size: CGSize) -> CGSize {
        func limit(_ value: CGFloat, focus f: CGFloat, length: CGFloat) -> CGFloat {
            let upper = f * (z - 1)
            let lower = length * (1 - z) + f * (z - 1)
            return min(max(value, lower), upper)
        }
        return CGSize(
            width: limit(pan.width, focus: focus.x, length: size.width),
            height: limit(pan.height, focus: focus.y, length: size.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GeometryReader { proxy in
                let size = proxy.size
                RegionMapCanvas(fills: model.fills, items: model.items, fit: fitCountries, zoom: zoom, focus: focus, pan: pan)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { location in
                        guard fitCountries.isEmpty else { return }
                        // 全体表示ならタップした位置を中心に拡大、拡大中なら全体に戻す。
                        if zoom == 1 {
                            focus = location
                            pan = .zero
                            zoom = Self.zoomedScale
                        } else {
                            zoom = 1
                            pan = .zero
                        }
                    }
                    // 拡大しているときだけドラッグで動かす（全体表示では画面のスクロールに任せる）。
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                let start = dragStart ?? pan
                                dragStart = start
                                pan = clamped(
                                    CGSize(
                                        width: start.width + value.translation.width,
                                        height: start.height + value.translation.height),
                                    zoom: zoom, size: size)
                            }
                            .onEnded { _ in dragStart = nil },
                        including: zoom > 1 && fitCountries.isEmpty ? .all : .none)
                    .simultaneousGesture(
                        MagnifyGesture()
                            .onChanged { value in
                                guard fitCountries.isEmpty else { return }
                                if pinchStart == nil {
                                    pinchStart = zoom
                                    if zoom == 1 {
                                        focus = value.startLocation
                                        pan = .zero
                                    }
                                }
                                let next = min(max((pinchStart ?? 1) * value.magnification, 1), Self.maxScale)
                                zoom = next
                                pan = next == 1 ? .zero : clamped(pan, zoom: next, size: size)
                            }
                            .onEnded { _ in
                                pinchStart = nil
                                if zoom < 1.05 {
                                    zoom = 1
                                    pan = .zero
                                }
                            })
            }
            .modifier(MapFrame(wide: columnLeading != nil || short, height: tight ? 96 : nil))
            .clipped()
            // 拡大中は、地図のドラッグでストーリーのカードが動かないようにする（親に伝える）。
            .preference(key: StoryMapZoomedKey.self, value: zoom > 1 && fitCountries.isEmpty)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "地域別\(salesName)の世界地図。"
                    + model.items.map { "\($0.label) \(Format.percent($0.share * 100))" }.joined(separator: "、"))
            // 大画面は下の年度の表が構成を示すので、一覧と注記は出さない。
            if short {
                Color.clear.frame(height: 0).preference(
                    key: StorySideItemsKey.self,
                    value: model.items.map { item in
                        StorySideItem(
                            title: item.label,
                            color: item.isOthers ? Theme.textMuted.opacity(0.35) : BreakdownPalette.color(item.id),
                            value: item.shareText ?? Format.percent(item.share * 100))
                    })
            } else if columnLeading == nil {
                itemList
            }
        }
    }

    @ViewBuilder private var itemList: some View {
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
                    Text(item.shareText ?? Format.percent(item.share * 100))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.textMuted)
                }
            }
        }
        if fitCountries.isEmpty {
            AnalysisNote(text: "最新年度の構成比です。「その他」は塗りません。")
        }
    }
}

/// 地図の枠。大画面は地図の範囲（北緯 84 度〜南緯 58 度）の縦横比に合わせ、範囲の外（南極）が下にはみ出て見えないようにする。
private struct MapFrame: ViewModifier {
    var wide: Bool
    /// 高さを決め打ちするとき（大画面の縦向き 2 社比較）。
    var height: CGFloat?

    func body(content: Content) -> some View {
        if let height {
            content.frame(height: height)
        } else if wide {
            content.aspectRatio(WorldFrame.span / 142, contentMode: .fit)
        } else {
            content.frame(height: ChartStyle.height)
        }
    }
}

private struct RegionMapCanvas: View {
    var fills: [String: Int]
    var items: [RegionMapModel.Item]
    /// 指定した国が枠いっぱいに入る大きさに固定する（ISO コード）。nil は世界全体（拡大・移動は呼び出し側の状態）。
    var fit: [String]
    var zoom: CGFloat
    var focus: CGPoint
    var pan: CGSize

    /// 国ごとの「最も大きい外周」の面積と重心（経度・緯度）。数値の置き場所に使う。形状は変わらないので 1 回だけ計算する。
    private static let anchors: [String: (area: Double, lon: Double, lat: Double)] = {
        var result: [String: (area: Double, lon: Double, lat: Double)] = [:]
        for (iso, rings) in WorldFrame.rings {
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

    /// 行ごとの数値の置き場所（その行で塗る国のうち、最も大きい外周の重心）。110m に形状が無い小さな国は、点の位置（少し上）に置く。
    private func labelPositions() -> [(item: RegionMapModel.Item, lon: Double, lat: Double, isMarker: Bool)] {
        items.compactMap { item in
            guard !item.isOthers else { return nil }
            let isos = fills.filter { $0.value == item.id }.map(\.key)
            let shaped = isos.compactMap { Self.anchors[$0] }.max { $0.area < $1.area }
            if let shaped { return (item, shaped.lon, shaped.lat, false) }
            let markers = WorldMapShapes.shapes.markers
            guard let iso = isos.first(where: { markers[$0]?.count == 2 }), let lonLat = markers[iso]
            else { return nil }
            let moved = WorldFrame.shifted(lonLat)
            return (item, moved[0], moved[1], true)
        }
    }

    private static let lonSpan = WorldFrame.span
    private static let latTop = 84.0
    private static let latBottom = -58.0

    var body: some View {
        Canvas { context, size in
            let latSpan = Self.latTop - Self.latBottom
            let scale = min(size.width / Self.lonSpan, size.height / latSpan)
            let originX = (size.width - Self.lonSpan * scale) / 2
            let originY = (size.height - latSpan * scale) / 2
            let shapes = WorldMapShapes.shapes
            // 拡大は、タップした位置が動かないように、その点を中心に広げ、ドラッグした分だけずらす（枠からはみ出た分は切れる）。
            var ez = zoom, ef = focus, ep = pan
            func base(_ lonLat: [Double]) -> CGPoint {
                CGPoint(x: originX + (lonLat[0] - WorldFrame.west) * scale, y: originY + (Self.latTop - lonLat[1]) * scale)
            }
            // 指定した国々の外周が枠の中央に収まる倍率にする（日本だけのときは、隣の大陸が見える程度まで引く）。
            if !fit.isEmpty, let box = RegionMapFit.bounds(of: fit) {
                let corners = [[box.minLon, box.maxLat], [box.maxLon, box.minLat]].map(base)
                let (minX, maxX) = (corners[0].x, corners[1].x)
                let (minY, maxY) = (corners[0].y, corners[1].y)
                if maxX > minX, maxY > minY {
                    if fit == ["JP"] {
                        ez = min(size.width * 0.7 / (maxX - minX), size.height * 0.75 / (maxY - minY)) * 0.5
                    } else {
                        ez = min(size.width * 0.85 / (maxX - minX), size.height * 0.8 / (maxY - minY), 8)
                    }
                    ef = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
                    ep = CGSize(width: size.width / 2 - ef.x, height: size.height / 2 - ef.y)
                }
            }
            func point(_ lonLat: [Double]) -> CGPoint {
                let p = base(lonLat)
                return CGPoint(
                    x: ef.x + (p.x - ef.x) * ez + ep.width,
                    y: ef.y + (p.y - ef.y) * ez + ep.height)
            }
            let baseColor = Theme.textMuted.opacity(0.18)
            // 先に全部を下地の色で塗り、そのあと塗る国だけ上から重ねる。
            // 南極は描かない。表示範囲（南緯 58 度まで）の外だが、枠が縦に長いと下に灰色の帯で出る。
            for (iso, rings) in WorldFrame.rings where iso != "AQ" || fills[iso] != nil {
                var path = Path()
                for ring in rings where ring.count > 2 {
                    path.move(to: point(ring[0]))
                    for lonLat in ring.dropFirst() { path.addLine(to: point(lonLat)) }
                    path.closeSubpath()
                }
                let color = fills[iso].map { BreakdownPalette.color($0) } ?? baseColor
                context.fill(path, with: .color(color), style: FillStyle(eoFill: true))
                context.stroke(path, with: .color(Color.black.opacity(0.25)), lineWidth: 0.4)
            }
            // 構成比の数値を、塗った範囲の上に置く（黒の縁取り＋白）。数値どうしが重ならないよう、
            // 構成比の大きい行から順に置き、先に置いた数値と重なるときは近くの空いた場所へずらす。
            let bounds = CGRect(origin: .zero, size: size)
            var placed: [CGRect] = []
            // 110m に形状が無い小さな国・地域は点で出す（塗る国だけ）。数値より先に描き、数値が点に重ならないよう点の位置を空けておく。
            for (iso, lonLat) in shapes.markers where lonLat.count == 2 {
                guard let rank = fills[iso] else { continue }
                let center = point(WorldFrame.shifted(lonLat))
                placed.append(CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
                let dot = Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7))
                context.fill(dot, with: .color(BreakdownPalette.color(rank)))
                context.stroke(dot, with: .color(Color.black.opacity(0.4)), lineWidth: 0.6)
            }
            for label in labelPositions().sorted(by: { $0.item.share > $1.item.share }) {
                let text = Text(label.item.shareText ?? Format.percent(label.item.share * 100))
                    .font(fit == ["JP"] ? .title2.bold() : .caption.bold())
                let white = context.resolve(text.foregroundStyle(Color.white))
                let black = context.resolve(text.foregroundStyle(Color.black))
                var base = point([label.lon, label.lat])
                let textSize = white.measure(in: size)
                if label.isMarker { base.y -= textSize.height / 2 + 7 }
                func frame(_ center: CGPoint) -> CGRect {
                    CGRect(
                        x: center.x - textSize.width / 2 - 1, y: center.y - textSize.height / 2 - 1,
                        width: textSize.width + 2, height: textSize.height + 2)
                }
                var center = base
                // 画面の外（拡大中に外へ出た行）は、ずらさずそのまま。
                if bounds.contains(base) {
                    search: for ring in 0...6 {
                        let distance = CGFloat(ring) * textSize.height * 0.8
                        let angles = ring == 0 ? [0.0] : stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 4).map { $0 }
                        for angle in angles {
                            let candidate = CGPoint(
                                x: base.x + distance * CGFloat(cos(angle)) * 1.6,
                                y: base.y + distance * CGFloat(sin(angle)))
                            let rect = frame(candidate)
                            if bounds.contains(rect), !placed.contains(where: { $0.intersects(rect) }) {
                                center = candidate
                                break search
                            }
                        }
                    }
                }
                placed.append(frame(center))
                for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                    context.draw(black, at: CGPoint(x: center.x + dx, y: center.y + dy))
                }
                context.draw(white, at: center)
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

/// 地図の東西の並べ方。太平洋を中心にして、日本が左、米国が右になるようにする（切れ目は大西洋）。
/// 形状は国の外周ごとに東西をまとめてずらす（外周の経度の平均が西経15°より西なら +360°）ので、国が切れない。
/// 表示範囲は西経18°（アフリカ西端）から東経348.6°（グリーンランド東端）まで。
enum WorldFrame {
    static let west = -18.0
    static let span = 367.0
    private static let threshold = -15.0

    /// 国ごとの外周（東西をずらしたあと）。
    static let rings: [String: [[[Double]]]] = {
        WorldMapShapes.shapes.countries.mapValues { rings in
            rings.map { ring in
                guard ring.count > 2 else { return ring }
                let mean = ring.reduce(0.0) { $0 + $1[0] } / Double(ring.count)
                guard mean < threshold else { return ring }
                return ring.map { [$0[0] + 360, $0[1]] }
            }
        }
    }()

    /// 1 点（経度・緯度）を同じ並びに合わせる。
    static func shifted(_ lonLat: [Double]) -> [Double] {
        lonLat[0] < threshold ? [lonLat[0] + 360, lonLat[1]] : lonLat
    }
}

/// 地図の固定表示の範囲。塗った国の外周（形状が無い小国は点）を囲む長方形から決める。
enum RegionMapFit {
    struct Bounds { var minLon: Double, maxLon: Double, minLat: Double, maxLat: Double }

    static func bounds(of isos: [String]) -> Bounds? {
        let shapes = WorldMapShapes.shapes
        var points: [[Double]] = []
        for iso in isos {
            if let rings = WorldFrame.rings[iso] {
                points += rings.flatMap { $0 }.filter { $0.count == 2 }
            } else if let marker = shapes.markers[iso], marker.count == 2 {
                points.append(WorldFrame.shifted(marker))
            }
        }
        guard let minLon = points.map({ $0[0] }).min(), let maxLon = points.map({ $0[0] }).max(),
            let minLat = points.map({ $0[1] }).min(), let maxLat = points.map({ $0[1] }).max()
        else { return nil }
        return Bounds(minLon: minLon, maxLon: maxLon, minLat: minLat, maxLat: maxLat)
    }

    /// 塗った国が、世界の一部（経度 230° 以内・緯度 80° 以内）に収まるときはその国々、散らばるときは空。
    static func compactCountries(painted: [String]) -> [String] {
        guard !painted.isEmpty, let box = bounds(of: painted) else { return [] }
        let compact = box.maxLon - box.minLon <= 230 && box.maxLat - box.minLat <= 80
        return compact ? painted : []
    }
}
