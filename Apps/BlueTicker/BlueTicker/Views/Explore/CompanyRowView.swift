import ImageIO
import SwiftUI
import UIKit

struct CompanyRowView: View {
    var company: CompanyRef
    var caption: String? = nil
    var showsIcon = true
    var showsSector = true
    /// 編集中など、社名の折り返しを非編集時の幅のままにする。
    var locksNameLayout = false

    @State private var nameWidth: CGFloat?

    var body: some View {
        HStack(spacing: 12) {
            if showsIcon {
                CompanyIconView(company)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.displayName(company.name, fallback: company.code))
                    .font(.headline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(3)
                    .truncationMode(.tail)
                codeLine
                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                }
            }
            .frame(width: locksNameLayout ? nameWidth : nil, alignment: .leading)
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onChange(of: geo.size.width, initial: true) { _, width in
                            guard !locksNameLayout, width > 0 else { return }
                            nameWidth = width
                        }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(0)
        .animation(nil, value: showsIcon)
        .animation(nil, value: showsSector)
        .animation(nil, value: locksNameLayout)
    }

    /// 銘柄コードの横に業種（アイコン＋業種名）。色分けはせず、コードと同じグレー。
    private var codeLine: some View {
        HStack(spacing: 8) {
            Text(company.code)
            if showsSector, !company.sector.isEmpty {
                let group = TOPIX17Sector(tseSector: company.sector)
                HStack(spacing: 3) {
                    if let group {
                        Image(systemName: group.symbol)
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    Text(group?.title ?? company.sector)
                        .lineLimit(1)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Theme.textMuted)
    }
}

struct SectorTag: View {
    var sector: String
    var selected: Bool = false
    var height: CGFloat? = nil
    var tint: Color = Theme.positive
    /// 業種アイコン（SF Symbols）。
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            Text(sector)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, height == nil ? 6 : 0)
        .frame(height: height)
        .background(selected ? tint.opacity(0.22) : Theme.idleTab)
        .foregroundStyle(selected ? tint : .white)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .stroke(selected ? tint : Color.clear, lineWidth: 1.5)
        }
    }
}

struct CompanyIconView: View {
    var code: String
    var url: String?
    var size: CGFloat = 36

    @State private var icon: CompanyIcon?

    init(_ company: CompanyRef, size: CGFloat = 36) {
        code = company.code
        url = company.iconURL
        self.size = size
    }

    var body: some View {
        let corner = max(6, size * 0.22)
        ZStack {
            Color.white
            if let icon {
                Image(uiImage: icon.image)
                    .resizable()
                    .scaledToFit()
                    // 端まで色がある画像に余白を足すと、白い枠に見える。
                    .padding(icon.fillsFrame ? 0 : size * 0.08)
            } else {
                Image(systemName: "building.2")
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(Color.gray.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: "\(code)|\(url ?? "")") {
            icon = await CompanyIconLoader.shared.icon(code: code, preferredURL: url)
        }
    }
}

/// REST の `icon_url` を優先し、無いときは公開 R2 の `company-icons/{code}.{ext}` を試す。
/// 格納の大半は ICO なので `UIImage(data:)` ではなく ImageIO で解码する。
/// 「無い」結果は `UserDefaults` に 1 日持ち、起動ごとに最大 5 回のプローブをやり直さない
/// （Feed / 検索結果の数十リクエストが本文の REST と帯域を争わないようにする）。
/// 取れた画像は生のバイト列を端末 Caches にも 7 日持つ。アイコン配信には `Cache-Control` が無く
/// Cloudflare でもキャッシュされないので、メモリだけだと起動ごとに取り直す。
/// 取得は行の `.task` から呼ぶので、List が画面に入れた行の分だけになる。
actor CompanyIconLoader {
    static let shared = CompanyIconLoader()

    private static let probeExtensions = ["ico", "png", "jpg", "gif", "bmp"]
    private static let missingStorageKey = "blt.icon.missing"
    private static let missingTTL: TimeInterval = 24 * 60 * 60
    private static let missingLimit = 2_000
    private static let diskTTL: TimeInterval = 7 * 24 * 60 * 60

    private var memory: [String: UIImage] = [:]
    private var frameFills: [String: Bool] = [:]
    private var missing: [String: Date]
    private var inflight: [String: Task<IconLoadOutcome, Never>] = [:]
    private let defaults: UserDefaults
    private let directory: URL

    init(defaults: UserDefaults = .standard, directory: URL? = nil, now: Date = Date()) {
        self.defaults = defaults
        if let directory {
            self.directory = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = caches
                .appendingPathComponent("blt-icons", isDirectory: true)
                .appendingPathComponent("v1", isDirectory: true)
        }
        let stored = defaults.dictionary(forKey: Self.missingStorageKey) as? [String: Date] ?? [:]
        missing = stored.filter { now.timeIntervalSince($0.value) < Self.missingTTL }
        // 期限切れのファイルは二度とヒットしないので起動時に捨てる（完了は待たない）。
        Task { await self.purgeExpiredDisk() }
    }

    func icon(code: String, preferredURL: String?) async -> CompanyIcon? {
        guard let image = await image(code: code, preferredURL: preferredURL) else { return nil }
        let key = cacheKey(code: code, preferredURL: preferredURL)
        let fills = frameFills[key] ?? image.cgImage.map(CompanyIconFraming.fillsFrame) ?? false
        frameFills[key] = fills
        return CompanyIcon(image: image, fillsFrame: fills)
    }

    func image(code: String, preferredURL: String?) async -> UIImage? {
        let key = cacheKey(code: code, preferredURL: preferredURL)
        if let cached = memory[key] { return cached }
        if let stored = diskImage(key: key) {
            memory[key] = stored
            return stored
        }
        if let checkedAt = missing[key], Date().timeIntervalSince(checkedAt) < Self.missingTTL {
            return nil
        }
        if let existing = inflight[key] {
            return await existing.value.image
        }
        let task = Task { await load(code: code, preferredURL: preferredURL) }
        inflight[key] = task
        let outcome = await task.value
        inflight[key] = nil
        if let loaded = outcome.image {
            memory[key] = loaded
            if let data = outcome.data {
                storeDisk(key: key, data: data)
            }
            if missing.removeValue(forKey: key) != nil {
                persistMissing()
            }
        } else if outcome.cacheAsMissing {
            missing[key] = Date()
            persistMissing()
        }
        return outcome.image
    }

    private func persistMissing() {
        if missing.count > Self.missingLimit {
            let oldest = missing.sorted { $0.value < $1.value }.prefix(missing.count - Self.missingLimit)
            for (key, _) in oldest {
                missing.removeValue(forKey: key)
            }
        }
        defaults.set(missing, forKey: Self.missingStorageKey)
    }

    private func load(code: String, preferredURL: String?) async -> IconLoadOutcome {
        var sawUnavailable = false
        if let preferredURL, let url = URL(string: preferredURL) {
            switch await fetchImage(url) {
            case .image(let image, let data):
                return IconLoadOutcome(image: image, data: data, cacheAsMissing: false)
            case .unavailable:
                sawUnavailable = true
            case .notFound:
                break
            }
        }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return IconLoadOutcome(image: nil, cacheAsMissing: !sawUnavailable)
        }
        for ext in Self.probeExtensions {
            let url = APIConfiguration.defaultIconBaseURL
                .appending(path: "company-icons/\(trimmed).\(ext)")
            switch await fetchImage(url) {
            case .image(let image, let data):
                return IconLoadOutcome(image: image, data: data, cacheAsMissing: false)
            case .unavailable:
                sawUnavailable = true
            case .notFound:
                break
            }
        }
        return IconLoadOutcome(image: nil, cacheAsMissing: !sawUnavailable)
    }

    private func fetchImage(_ url: URL) async -> IconFetchResult {
        var request = URLRequest(url: url)
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                return .notFound
            }
            guard (200..<300).contains(http.statusCode) else {
                return .unavailable
            }
            guard let image = CompanyIconDecoder.image(from: data) else {
                return .unavailable
            }
            return .image(image, data)
        } catch is CancellationError {
            return .unavailable
        } catch let error as URLError where error.code == .cancelled {
            return .unavailable
        } catch {
            return .unavailable
        }
    }

    private func cacheKey(code: String, preferredURL: String?) -> String {
        "\(code)|\(preferredURL ?? "")"
    }

    private func diskImage(key: String) -> UIImage? {
        let url = diskURL(for: key)
        guard let modified = Self.modificationDate(url),
            Date().timeIntervalSince(modified) < Self.diskTTL,
            let data = try? Data(contentsOf: url)
        else {
            return nil
        }
        return CompanyIconDecoder.image(from: data)
    }

    private func storeDisk(key: String, data: Data) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: diskURL(for: key), options: .atomic)
        } catch {
            return
        }
    }

    private func purgeExpiredDisk() {
        let now = Date()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            let url = directory.appendingPathComponent(name)
            if let modified = Self.modificationDate(url), now.timeIntervalSince(modified) < Self.diskTTL {
                continue
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func diskURL(for key: String) -> URL {
        let name = String(
            key.map { character in
                character.isLetter || character.isNumber || character == "-" || character == "_"
                    || character == "." ? character : "_"
            }
        )
        return directory.appendingPathComponent("\(name).img")
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

struct CompanyIcon: Sendable {
    var image: UIImage
    /// 端まで色がある画像。タイルの余白を付けずに表示する。
    var fillsFrame: Bool
}

/// 画像の外周から、余白なしで敷き詰める画像かを判定する。
/// 白地のロゴは四隅が白（透過も白地に重ねて白）。端まで色がある画像は四隅に色があり、
/// 白い模様が辺にかかっていても（例: 波形）外周の過半は色が残る。
enum CompanyIconFraming {
    static func fillsFrame(_ image: CGImage) -> Bool {
        // 正方形でない画像は余白をなくしても帯が残るので対象外。
        let aspect = Double(image.width) / Double(max(image.height, 1))
        guard (0.97...1.03).contains(aspect) else { return false }
        let side = 32
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(rect)
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { return false }
        func isColored(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * side + x) * 4
            return pixels[offset..<offset + 3].contains { $0 < 231 }
        }
        let last = side - 1
        let corners = [(0, 0), (last, 0), (0, last), (last, last)]
        guard corners.allSatisfy({ isColored($0.0, $0.1) }) else { return false }
        var colored = 0
        for i in 0..<last {
            for point in [(i, 0), (last, i), (last - i, last), (0, last - i)]
            where isColored(point.0, point.1) {
                colored += 1
            }
        }
        return Double(colored) / Double(last * 4) >= 0.6
    }
}

private struct IconLoadOutcome {
    var image: UIImage?
    /// ディスクに保存する生のバイト列（取れたときだけ）。
    var data: Data? = nil
    var cacheAsMissing: Bool
}

private enum IconFetchResult {
    case image(UIImage, Data)
    case notFound
    case unavailable
}

enum CompanyIconDecoder {
    static func image(from data: Data) -> UIImage? {
        if let image = UIImage(data: data), image.size.width > 0 {
            return image
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let count = CGImageSourceGetCount(source)
        var best: CGImage?
        var bestArea = 0
        for index in 0..<count {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let area = cgImage.width * cgImage.height
            if area > bestArea {
                best = cgImage
                bestArea = area
            }
        }
        guard let best else { return nil }
        return UIImage(cgImage: best)
    }
}

/// アイコン・社名・銘柄コードのタイル。リストタブで 3 列に並べ、縦にスクロールする。
struct CompanyTile: View {
    var company: CompanyRef

    var body: some View {
        VStack(spacing: 6) {
            CompanyIconView(company, size: 44)
            Text(Format.displayName(company.name, fallback: company.code))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.85)
            Text(company.code)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.groupedInnerCornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.groupedInnerCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

