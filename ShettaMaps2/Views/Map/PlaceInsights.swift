import SwiftUI
import CoreLocation

/// أحوال مكان معين: الطقس الآن والرياح والارتفاع. المصدر Open-Meteo (CC BY 4.0).
struct PlaceConditions: Equatable {
    var temperature: Double?
    var weatherCode: Int?
    var windSpeed: Double?
    var windDirection: Double?
    /// ارتفاع الأرض عن سطح البحر (نموذج تضاريس بدقة ٩٠ م تقريبًا).
    var elevation: Double?
    var fetchedAt: Date
}

/// يجلب أحوال الأماكن التي يفتح المستخدم بطاقتها، مع ذاكرة مؤقتة نصف ساعة لكل مربع ٢ كم تقريبًا.
@MainActor
final class PlaceConditionsService: ObservableObject {
    static let shared = PlaceConditionsService()

    @Published private(set) var cache: [String: PlaceConditions] = [:]
    @Published private(set) var failed: Set<String> = []
    private var inFlight = Set<String>()
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()

    nonisolated static func key(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.2f,%.2f", (c.latitude * 50).rounded() / 50, (c.longitude * 50).rounded() / 50)
    }

    func conditions(at c: CLLocationCoordinate2D) -> PlaceConditions? {
        guard let v = cache[Self.key(c)], Date().timeIntervalSince(v.fetchedAt) < 1_800 else { return nil }
        return v
    }

    func load(at c: CLLocationCoordinate2D) async {
        let k = Self.key(c)
        guard conditions(at: c) == nil, !inFlight.contains(k) else { return }
        inFlight.insert(k)
        defer { inFlight.remove(k) }
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            .init(name: "latitude", value: String(format: "%.4f", c.latitude)),
            .init(name: "longitude", value: String(format: "%.4f", c.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,wind_speed_10m,wind_direction_10m"),
            .init(name: "timezone", value: "auto"),
            .init(name: "wind_speed_unit", value: "kmh")
        ]
        do {
            let (data, resp) = try await session.data(from: comps.url!)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let v = Self.parse(json) else { throw URLError(.badServerResponse) }
            cache[k] = v
            failed.remove(k)
        } catch {
            failed.insert(k)
        }
    }

    nonisolated static func parse(_ json: [String: Any]) -> PlaceConditions? {
        func d(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let cur = json["current"] as? [String: Any]
        let elevation = d(json["elevation"])
        guard cur != nil || elevation != nil else { return nil }
        return PlaceConditions(temperature: d(cur?["temperature_2m"]), weatherCode: d(cur?["weather_code"]).map { Int($0) },
                               windSpeed: d(cur?["wind_speed_10m"]), windDirection: d(cur?["wind_direction_10m"]),
                               elevation: elevation, fetchedAt: Date())
    }
}

/// طور القمر محسوبًا فلكيًا على الجهاز (لا يحتاج إنترنت).
enum MoonPhase {
    static let synodicMonth = 29.530588853
    /// محاق معروف: ٦ يناير ٢٠٠٠ الساعة ١٨:١٤ بالتوقيت العالمي.
    static let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    /// عمر القمر بالأيام منذ آخر محاق.
    static func age(at date: Date) -> Double {
        let days = date.timeIntervalSince(referenceNewMoon) / 86_400
        let a = days.truncatingRemainder(dividingBy: synodicMonth)
        return a < 0 ? a + synodicMonth : a
    }

    /// نسبة الجزء المضيء من القرص (٠ محاق، ١ بدر).
    static func illumination(at date: Date) -> Double {
        (1 - cos(2 * .pi * age(at: date) / synodicMonth)) / 2
    }

    static func name(at date: Date) -> String { info(age(at: date)).name }
    static func symbol(at date: Date) -> String { info(age(at: date)).symbol }

    private static func info(_ a: Double) -> (name: String, symbol: String) {
        let step = synodicMonth / 8
        switch a {
        case ..<(step * 0.5): return ("محاق", "moonphase.new.moon")
        case ..<(step * 1.5): return ("هلال متزايد", "moonphase.waxing.crescent")
        case ..<(step * 2.5): return ("تربيع أول", "moonphase.first.quarter")
        case ..<(step * 3.5): return ("أحدب متزايد", "moonphase.waxing.gibbous")
        case ..<(step * 4.5): return ("بدر", "moonphase.full.moon")
        case ..<(step * 5.5): return ("أحدب متناقص", "moonphase.waning.gibbous")
        case ..<(step * 6.5): return ("تربيع ثانٍ", "moonphase.last.quarter")
        case ..<(step * 7.5): return ("هلال متناقص", "moonphase.waning.crescent")
        default: return ("محاق", "moonphase.new.moon")
        }
    }
}

/// تفاصيل المكان داخل بطاقته: الصور (للمواقع المحفوظة)، الطقس والرياح، القمر، الارتفاع، التغطية، وأقرب ماء.
struct PlaceInsightsView: View {
    let coordinate: CLLocationCoordinate2D
    var savedPlace: SavedPlace?
    /// رابط للإبلاغ عن خطأ في بيانات المكان (للأماكن المأخوذة من OpenStreetMap).
    var reportURL: URL?
    var onOpenPlace: (() -> Void)?

    @EnvironmentObject private var network: NetworkMonitor
    @EnvironmentObject private var coverage: CoverageService
    @EnvironmentObject private var search: SearchService
    @StateObject private var service = PlaceConditionsService.shared

    private var key: String { PlaceConditionsService.key(coordinate) }
    private var conditions: PlaceConditions? { service.conditions(at: coordinate) }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.m) {
            if let place = savedPlace { photosRow(place) }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: DS.s), GridItem(.flexible(), spacing: DS.s)], spacing: DS.s) {
                weatherTile
                windTile
                moonTile
                elevationTile
                coverageTile
                waterTile
            }
            HStack(spacing: DS.s) {
                Text(conditions != nil ? "الطقس والارتفاع: Open-Meteo" : " ")
                    .font(.caption2).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                if let reportURL {
                    Link(destination: reportURL) {
                        Label("إبلاغ عن خطأ في المكان", systemImage: "exclamationmark.bubble")
                            .font(.caption.weight(.semibold))
                    }
                    .tint(Theme.desertOrange)
                }
            }
        }
        .task(id: key) {
            if network.isOnline { await service.load(at: coordinate) }
        }
    }

    // MARK: - الصور

    private func photosRow(_ place: SavedPlace) -> some View {
        let photos = (place.photos ?? []).sorted { $0.createdAt < $1.createdAt }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DS.s) {
                ForEach(photos.prefix(8)) { p in
                    if let data = p.thumbnailData ?? p.imageData, let img = UIImage(data: data) {
                        Image(uiImage: img).resizable().scaledToFill()
                            .frame(width: 76, height: 76)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .onTapGesture { onOpenPlace?() }
                    }
                }
                Button { onOpenPlace?() } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "camera").font(.system(size: 18, weight: .semibold))
                        Text(photos.isEmpty ? "إضافة صورة" : "كل الصور").font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(Theme.desertOrange)
                    .frame(width: 76, height: 76)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.desertOrange.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - المعلومات

    private var needsInternetText: String {
        service.failed.contains(key) ? "تعذّر الجلب" : (network.isOnline ? "جارٍ التحميل…" : "يحتاج إنترنت")
    }

    private var weatherTile: some View {
        let c = conditions
        let text: String
        if let t = c?.temperature {
            text = "\(Int(t.rounded()))° · " + WeatherText.describe(c?.weatherCode ?? 0)
        } else { text = needsInternetText }
        return InfoTile(icon: c?.weatherCode.map { WeatherText.icon($0) } ?? "thermometer.medium", title: "الطقس الآن", value: text)
    }

    private var windTile: some View {
        let c = conditions
        let text: String
        if let s = c?.windSpeed, let d = c?.windDirection {
            text = "\(WeatherText.windFrom(d)) · \(Int(s.rounded())) كم/س"
        } else { text = needsInternetText }
        return InfoTile(icon: "wind", title: "الرياح", value: text)
    }

    private var moonTile: some View {
        let now = Date()
        let pct = Int((MoonPhase.illumination(at: now) * 100).rounded())
        return InfoTile(icon: MoonPhase.symbol(at: now), title: "القمر الليلة", value: "\(MoonPhase.name(at: now)) · \(pct)٪")
    }

    private var elevationTile: some View {
        let e = conditions?.elevation ?? savedPlace?.altitude
        return InfoTile(icon: "mountain.2", title: "الارتفاع", value: e.map { Fmt.altitude($0) } ?? needsInternetText)
    }

    private var coverageTile: some View {
        let best = coverage.cells(at: coordinate).max { $0.level.rank < $1.level.rank }
        return InfoTile(icon: best?.level.icon ?? "antenna.radiowaves.left.and.right", title: "تغطية الشبكة",
                        value: best?.level.title ?? "لا توجد بلاغات هنا")
    }

    private var waterTile: some View {
        let near = search.nearest(.water, to: coordinate, count: 3).first { $0.1 > 80 }
        return InfoTile(icon: "drop", title: "أقرب ماء معروف",
                        value: near.map { "\($0.0.name) · \(Fmt.distance($0.1))" } ?? "غير معروف قريبًا")
    }
}

/// مربع معلومة صغير داخل بطاقة المكان.
struct InfoTile: View {
    let icon: String
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.desertOrange)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value).font(.footnote.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.sand.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }
}
