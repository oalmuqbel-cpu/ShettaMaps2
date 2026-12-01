import Foundation
import CoreLocation
import MapLibre
import SQLite3

/// منطقة خرائط منزّلة عبر حزم MapLibre دون اتصال.
struct OfflineRegionItem: Identifiable, Equatable {
    var id: String
    var name: String
    var sw: CLLocationCoordinate2D
    var ne: CLLocationCoordinate2D
    var minZoom: Double
    var maxZoom: Double
    var styleURL: String
    var completed: UInt64
    var expected: UInt64
    var bytes: UInt64
    var state: State

    enum State: Equatable { case downloading, paused, interrupted, complete, invalid, unknown }

    var fraction: Double { expected > 0 ? min(1, Double(completed) / Double(expected)) : 0 }

    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.completed == b.completed && a.state == b.state && a.bytes == b.bytes && a.name == b.name
    }

    func contains(_ c: CLLocationCoordinate2D) -> Bool {
        (sw.latitude...ne.latitude).contains(c.latitude) && (sw.longitude...ne.longitude).contains(c.longitude)
    }
}

/// ملف مربعات محلي (MBTiles) مستورد من المستخدم.
struct LocalTileset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var fileName: String
    var format: String          // png / jpg / webp / pbf
    var minZoom: Int
    var maxZoom: Int
    var swLat: Double, swLon: Double, neLat: Double, neLon: Double
    var attribution: String

    var isRaster: Bool { format != "pbf" }

    func contains(_ c: CLLocationCoordinate2D) -> Bool {
        (swLat...neLat).contains(c.latitude) && (swLon...neLon).contains(c.longitude)
    }
}

enum OfflineMapError: LocalizedError {
    case invalidStyleURL, tooLarge(Int), invalidMBTiles(String), vectorNeedsStyle, incompatibleStyle, styleUnreachable
    var errorDescription: String? {
        switch self {
        case .incompatibleStyle: return "مصدر الخرائط هذا غير متوافق مع التنزيل دون إنترنت. استخدم المصدر الافتراضي من إعدادات مصدر الخرائط."
        case .styleUnreachable: return "تعذّر الوصول إلى مصدر الخرائط. تأكد من الاتصال بالإنترنت ثم حاول مرة أخرى."
        case .invalidStyleURL: return "رابط نمط الخريطة غير صالح. راجعه في الإعدادات."
        case .tooLarge(let n): return "المنطقة كبيرة جدًا (\(n) مربع تقريبًا). صغّر المنطقة أو خفّض أعلى مستوى تكبير."
        case .invalidMBTiles(let m): return "تعذّر قراءة ملف MBTiles: \(m)"
        case .vectorNeedsStyle: return "ملف MBTiles متجهي يحتاج إلى ملف نمط (style.json) مخصص. استخدم ملفًا نقطيًا (PNG/JPG) أو أضف النمط وفق الدليل."
        }
    }
}

/// إدارة الخرائط دون إنترنت باستخدام MapLibre Native (رخصة BSD).
///
/// ملاحظة مهمة: MapLibre محرك عرض فقط. بيانات الخرائط يجب أن تأتي من مصدر يسمح ترخيصه بالتخزين
/// دون اتصال (خادم مربعات خاص بك، أو مزوّد تجاري يمنح هذا الحق، أو ملفات MBTiles من بيانات مفتوحة مثل OpenStreetMap بموجب ODbL).
@MainActor
final class OfflineMapManager: ObservableObject {
    static let shared = OfflineMapManager()

    /// النمط الافتراضي: OpenFreeMap (بيانات OpenStreetMap، مجاني بلا مفتاح).
    /// شروطه للتنزيل دون اتصال: حتى 3000 مربع أو 50 ميجابايت لكل تنزيل، و4 طلبات متوازية كحد أقصى، مع User-Agent يعرّف التطبيق.
    nonisolated static let defaultStyleURL = "https://tiles.openfreemap.org/styles/liberty"
    static let defaultStyleTileLimit = 3_000
    static let customStyleTileLimit = 120_000
    nonisolated static let userAgent = "Samt/1.0 (iOS; com.almuqbel.ShettaMaps2; offline-navigation)"
    /// نمط MapLibre التجريبي يسبب انهيار التنزيل دون اتصال في MapLibre Native (خطأ في معالجة رابط الخطوط)، لذا يُمنع.
    nonisolated static let blockedStyleHosts = ["demotiles.maplibre.org"]

    /// الحد الأقصى للمربعات حسب مصدر الخرائط الحالي.
    var maxTilesPerRegion: Int {
        styleURLString == Self.defaultStyleURL ? Self.defaultStyleTileLimit : Self.customStyleTileLimit
    }

    @Published private(set) var regions: [OfflineRegionItem] = []
    @Published private(set) var tilesets: [LocalTileset] = []
    @Published var selectedTilesetID: UUID? {
        didSet { UserDefaults.standard.set(selectedTilesetID?.uuidString, forKey: "selectedTileset") }
    }
    @Published private(set) var lastError: String?

    private var observers: [NSObjectProtocol] = []
    private var packsObservation: NSKeyValueObservation?
    private var didRestorePacks = false
    private var progressRequested: Set<ObjectIdentifier> = []
    private let tilesetsKey = "localTilesets"
    private let pausedKey = "pausedOfflinePacks"

    /// المناطق التي أوقفها المستخدم بنفسه؛ لا تُستأنف تلقائيًا عند فتح التطبيق.
    private var pausedIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: pausedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: pausedKey) }
    }

    var styleURLString: String {
        let s = UserDefaults.standard.string(forKey: SettingsKeys.offlineStyleURL) ?? ""
        if s.isEmpty { return Self.defaultStyleURL }
        if let host = URL(string: s)?.host, Self.blockedStyleHosts.contains(host) { return Self.defaultStyleURL }
        return s
    }

    var isUsingDefaultStyle: Bool { styleURLString == Self.defaultStyleURL && selectedTilesetID == nil }

    private init() {
        Self.configureNetwork()
        loadTilesets()
        refreshRegionStylesIfNeeded()
        if let s = UserDefaults.standard.string(forKey: "selectedTileset"), let id = UUID(uuidString: s),
           tilesets.contains(where: { $0.id == id }) {
            selectedTilesetID = id
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .MLNOfflinePackProgressChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshRegions() }
        })
        observers.append(center.addObserver(forName: .MLNOfflinePackError, object: nil, queue: .main) { [weak self] note in
            let message = (note.userInfo?[MLNOfflinePackUserInfoKey.error] as? NSError)?.localizedDescription
            MainActor.assumeIsolated {
                self?.lastError = "خطأ في تنزيل الخريطة: \(message ?? "غير معروف")"
                self?.refreshRegions()
            }
        })
        // MapLibre يحمّل الحزم المحفوظة بشكل غير متزامن بعد فتح التطبيق، ويعيد تحميلها أحيانًا (فتصبح الكائنات
        // القديمة غير صالحة). المعالجة تتم دائمًا لاحقًا على الخيط الرئيسي، لا داخل إشعار التغيير نفسه.
        packsObservation = MLNOfflineStorage.shared.observe(\.packs, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.restorePacksIfNeeded() } }
        }
    }

    // MARK: - الوصول الآمن للحزم
    //
    // قاعدة أساسية: أي حزمة حُذفت أو أُعيد تحميلها تصبح غير صالحة (invalid)، وأي استدعاء لـ region أو context
    // أو resume عليها يرمي استثناء يُنهي التطبيق. لذلك لا نحتفظ بكائنات الحزم، ونقرأ بياناتها مرة واحدة
    // في لقطة (PackInfo) بعد التحقق من صلاحيتها، ونعيد البحث عنها بالمعرّف قبل أي عملية.

    private struct PackInfo {
        let pack: MLNOfflinePack
        let id: String
        let name: String
        let region: MLNTilePyramidOfflineRegion
        var styleHost: String? { region.styleURL.host }
        var isBlocked: Bool { styleHost.map { OfflineMapManager.blockedStyleHosts.contains($0) } ?? false }
        var usesDefaultStyle: Bool { region.styleURL.absoluteString == OfflineMapManager.defaultStyleURL }
    }

    private static func isValid(_ pack: MLNOfflinePack) -> Bool { pack.state != .invalid }

    private func info(_ pack: MLNOfflinePack) -> PackInfo? {
        guard Self.isValid(pack), let region = pack.region as? MLNTilePyramidOfflineRegion else { return nil }
        let meta = try? JSONDecoder().decode(PackContext.self, from: pack.context)
        let fallbackID = String(format: "pack-%.5f-%.5f-%.5f-%.5f-%.0f-%.0f", region.bounds.sw.latitude, region.bounds.sw.longitude,
                                region.bounds.ne.latitude, region.bounds.ne.longitude, region.minimumZoomLevel, region.maximumZoomLevel)
        return PackInfo(pack: pack, id: meta?.id ?? fallbackID, name: meta?.name ?? "منطقة", region: region)
    }

    /// لقطة لكل الحزم الصالحة حاليًا.
    private func snapshot() -> [PackInfo] {
        (MLNOfflineStorage.shared.packs ?? []).compactMap { info($0) }
    }

    /// يعيد الحزمة الصالحة الحالية بهذا المعرّف (لا يُستخدم كائن قديم أبدًا).
    private func livePack(id: String) -> MLNOfflinePack? {
        snapshot().first { $0.id == id }?.pack
    }

    // MARK: - الاستعادة بعد فتح التطبيق

    /// حماية من حلقة الانهيار: إن انتهى التطبيق أثناء الاستئناف التلقائي في المرة السابقة، لا نستأنف تلقائيًا هذه المرة.
    private let resumeGuardKey = "offlineAutoResumeInProgress"

    /// يعيد تنفيذ خطوات ما بعد فتح التطبيق (للاختبارات).
    func runLaunchRestoreForTesting() {
        didRestorePacks = false
        restorePacksIfNeeded()
    }

    private func restorePacksIfNeeded() {
        guard MLNOfflineStorage.shared.packs != nil else { return }
        if !didRestorePacks {
            didRestorePacks = true
            let infos = snapshot()
            let blocked = infos.filter(\.isBlocked)
            let previousLaunchCrashed = UserDefaults.standard.bool(forKey: resumeGuardKey)

            if previousLaunchCrashed {
                lastError = "توقف التنزيل التلقائي للمناطق لأن التطبيق أُغلق بشكل غير متوقع أثناءه. يمكنك استئناف كل منطقة يدويًا أو حذفها."
            } else {
                let paused = pausedIDs
                // الاستئناف التلقائي فقط لمناطق المصدر الافتراضي المعروف أنه آمن
                let toResume = infos.filter { !$0.isBlocked && $0.usesDefaultStyle && $0.pack.state != .complete && !paused.contains($0.id) }
                if !toResume.isEmpty {
                    UserDefaults.standard.set(true, forKey: resumeGuardKey)
                    for i in toResume where Self.isValid(i.pack) { i.pack.resume() }
                    let key = resumeGuardKey
                    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { UserDefaults.standard.set(false, forKey: key) }
                }
            }
            if previousLaunchCrashed {
                UserDefaults.standard.set(false, forKey: resumeGuardKey)
            }
            // الحذف آخرًا: بعده تصبح هذه الكائنات غير صالحة فلا نلمسها
            for b in blocked { removePackSafely(b.pack) }
            if !blocked.isEmpty {
                lastError = "حُذفت \(blocked.count) منطقة نُزّلت بمصدر خرائط قديم غير متوافق. أعد تنزيلها من شاشة الخرائط المحفوظة."
            }
        }
        refreshRegions()
    }

    /// يحذف الحزم القديمة المنزّلة بنمط محظور دون تشغيلها؛ استئنافها يسبب انهيار MapLibre. يعيد عددها.
    @discardableResult
    func removeIncompatiblePacks() -> Int {
        let blocked = snapshot().filter(\.isBlocked)
        for b in blocked { removePackSafely(b.pack) }
        return blocked.count
    }

    private func removePackSafely(_ pack: MLNOfflinePack) {
        guard Self.isValid(pack) else { return }
        if pack.state == .active { pack.suspend() }
        MLNOfflineStorage.shared.removePack(pack) { [weak self] error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let error { self?.lastError = "تعذّر حذف المنطقة: \(error.localizedDescription)" }
                    self?.refreshRegions()
                }
            }
        }
    }

    // MARK: - النمط النشط

    /// رابط النمط المستخدم لعرض الخريطة دون إنترنت (ملف محلي أو رابط حزم).
    var activeStyleURL: URL? {
        if let id = selectedTilesetID, let t = tilesets.first(where: { $0.id == id }) {
            return styleFileURL(for: t)
        }
        return URL(string: styleURLString)
    }

    // MARK: - حزم التنزيل

    func refreshRegions() {
        let infos = snapshot().filter { !$0.isBlocked }
        for i in infos where i.pack.state == .unknown && !progressRequested.contains(ObjectIdentifier(i.pack)) {
            // بعد إعادة فتح التطبيق تكون حالة الحزمة وتقدمها غير معروفين حتى نطلبهما
            progressRequested.insert(ObjectIdentifier(i.pack))
            i.pack.requestProgress()
        }
        let paused = pausedIDs
        regions = infos.map { i in
            let p = i.pack.progress
            let state: OfflineRegionItem.State
            switch i.pack.state {
            case .active: state = .downloading
            case .inactive: state = paused.contains(i.id) ? .paused : .interrupted
            case .complete: state = .complete
            case .invalid: state = .invalid
            default: state = .unknown
            }
            return OfflineRegionItem(id: i.id, name: i.name,
                                     sw: i.region.bounds.sw, ne: i.region.bounds.ne,
                                     minZoom: i.region.minimumZoomLevel, maxZoom: i.region.maximumZoomLevel,
                                     styleURL: i.region.styleURL.absoluteString,
                                     completed: p.countOfResourcesCompleted, expected: p.countOfResourcesExpected,
                                     bytes: p.countOfBytesCompleted, state: state)
        }
    }

    private struct PackContext: Codable { var id: String; var name: String }

    /// قاعدة MapLibre الافتراضية: أي رابط خطوط يبدأ بها يُعالَج بتعبير نمطي معطوب فينهار التنزيل.
    nonisolated static let crashingGlyphsPrefix = "https://demotiles.maplibre.org"

    /// يتحقق من ملف النمط قبل التنزيل: يجب أن يكون JSON صالحًا ولا يستخدم خطوط demotiles.
    nonisolated static func validateStyleForOffline(_ data: Data) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["sources"] != nil else { throw OfflineMapError.invalidStyleURL }
        if let glyphs = obj["glyphs"] as? String, glyphs.hasPrefix(crashingGlyphsPrefix) {
            throw OfflineMapError.incompatibleStyle
        }
        if let sprite = obj["sprite"] as? String, sprite.hasPrefix(crashingGlyphsPrefix) {
            throw OfflineMapError.incompatibleStyle
        }
    }

    func download(name: String, sw: CLLocationCoordinate2D, ne: CLLocationCoordinate2D,
                  minZoom: Int, maxZoom: Int) async throws {
        guard let style = URL(string: styleURLString), style.scheme?.hasPrefix("http") == true else {
            throw OfflineMapError.invalidStyleURL
        }
        let estimate = GeoMath.estimatedTileCount(sw: sw, ne: ne, minZoom: minZoom, maxZoom: maxZoom)
        guard estimate <= maxTilesPerRegion else { throw OfflineMapError.tooLarge(estimate) }
        if let host = style.host, Self.blockedStyleHosts.contains(host) { throw OfflineMapError.incompatibleStyle }

        // فحص النمط قبل إعطائه لـ MapLibre
        var request = URLRequest(url: style, timeoutInterval: 20)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let styleData: Data
        do { styleData = try await URLSession.shared.data(for: request).0 } catch { throw OfflineMapError.styleUnreachable }
        try Self.validateStyleForOffline(styleData)

        // حدود صالحة دائمًا (خطوط العرض والطول ضمن المدى)
        let safeSW = CLLocationCoordinate2D(latitude: max(-85, min(85, sw.latitude)), longitude: max(-180, min(180, sw.longitude)))
        let safeNE = CLLocationCoordinate2D(latitude: max(-85, min(85, ne.latitude)), longitude: max(-180, min(180, ne.longitude)))
        let bounds = MLNCoordinateBounds(sw: safeSW, ne: safeNE)
        let region = MLNTilePyramidOfflineRegion(styleURL: style, bounds: bounds,
                                                 fromZoomLevel: Double(minZoom), toZoomLevel: Double(maxZoom))
        let ctx = PackContext(id: UUID().uuidString, name: name.isEmpty ? "منطقة" : name)
        let data = (try? JSONEncoder().encode(ctx)) ?? Data()
        MLNOfflineStorage.shared.addPack(for: region, withContext: data) { [weak self] pack, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let error {
                        self?.lastError = "تعذّر بدء التنزيل: \(error.localizedDescription)"
                        return
                    }
                    if let pack, Self.isValid(pack) { pack.resume() }
                    self?.refreshRegions()
                }
            }
        }
    }

    func toggle(_ item: OfflineRegionItem) {
        guard let i = snapshot().first(where: { $0.id == item.id }), !i.isBlocked else { refreshRegions(); return }
        if i.pack.state == .active {
            i.pack.suspend()
            pausedIDs.insert(item.id)
        } else if i.pack.state != .complete {
            pausedIDs.remove(item.id)
            i.pack.resume()
        }
        refreshRegions()
    }

    func delete(_ item: OfflineRegionItem) {
        pausedIDs.remove(item.id)
        regions.removeAll { $0.id == item.id }   // إخفاء فوري
        if let pack = livePack(id: item.id) { removePackSafely(pack) } else { refreshRegions() }
    }

    /// حذف كل المناطق المنزلة.
    func deleteAll() {
        let ids = snapshot().map(\.id)
        regions = []
        pausedIDs = []
        // نعيد البحث عن كل حزمة قبل حذفها، لأن حذف واحدة قد يعيد تحميل القائمة
        for id in ids { if let pack = livePack(id: id) { removePackSafely(pack) } }
    }

    /// يعرّف التطبيق لخوادم الخرائط ويحدّ الاتصالات المتوازية بأربعة (شروط OpenFreeMap).
    private static func configureNetwork() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        MLNNetworkConfiguration.sharedManager.sessionConfiguration = config
    }

    // MARK: - ملفات MBTiles المحلية

    private var tilesDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("OfflineMaps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // ملفات كبيرة: لا تُنسخ احتياطيًا إلى iCloud
        var mutable = dir
        try? mutable.setResourceValues(values)
        return dir
    }

    func importMBTiles(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let fileName = "\(UUID().uuidString).mbtiles"
        let dest = tilesDirectory.appendingPathComponent(fileName)
        try FileManager.default.copyItem(at: source, to: dest)

        do {
            let meta = try readMetadata(dest)
            let format = (meta["format"] ?? "png").lowercased()
            if format == "pbf" { throw OfflineMapError.vectorNeedsStyle }
            let b = (meta["bounds"] ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            let bounds = b.count == 4 ? b : [-180, -85, 180, 85]
            let t = LocalTileset(name: meta["name"] ?? source.deletingPathExtension().lastPathComponent,
                                 fileName: fileName, format: format,
                                 minZoom: Int(meta["minzoom"] ?? "") ?? 0,
                                 maxZoom: Int(meta["maxzoom"] ?? "") ?? 14,
                                 swLat: bounds[1], swLon: bounds[0], neLat: bounds[3], neLon: bounds[2],
                                 attribution: meta["attribution"] ?? "")
            try writeRasterStyle(for: t)
            tilesets.append(t)
            saveTilesets()
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
    }

    // MARK: - مناطق جاهزة (متجهية)

    /// معرّف ملف المنطقة الجاهزة كما يُحفظ في اسم الملف.
    private func regionFileName(_ id: String) -> String { "region-\(id).mbtiles" }

    func regionTileset(id: String) -> LocalTileset? { tilesets.first { $0.fileName == regionFileName(id) } }

    /// يثبّت ملف منطقة متجهية مع نمط يشير إليه وإلى الخطوط والرموز المحلية.
    func installRegionTileset(id: String, title: String, from file: URL, bbox: [Double], minZoom: Int, maxZoom: Int,
                              styleDir: URL) throws {
        let name = regionFileName(id)
        let dest = tilesDirectory.appendingPathComponent(name)
        // تحديث: يحل محل القديم
        if let old = regionTileset(id: id) { tilesets.removeAll { $0.id == old.id } }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: file, to: dest)
        let previousSelection = selectedTilesetID
        let t = LocalTileset(name: title, fileName: name, format: "pbf", minZoom: minZoom, maxZoom: maxZoom,
                             swLat: bbox[1], swLon: bbox[0], neLat: bbox[3], neLon: bbox[2],
                             attribution: "© OpenMapTiles © OpenStreetMap contributors")
        try writeVectorStyle(for: t, styleDir: styleDir)
        tilesets.append(t)
        saveTilesets()
        if previousSelection == nil { selectedTilesetID = t.id }
    }

    /// ملف مستورد من المستخدم (لا منطقة جاهزة) هو المعروض حاليًا.
    var isUsingImportedFile: Bool {
        guard let id = selectedTilesetID, let t = tilesets.first(where: { $0.id == id }) else { return false }
        return !t.fileName.hasPrefix("region-")
    }

    /// يختار المنطقة الجاهزة المناسبة للموقع تلقائيًا، أو يعود لحزم «المنطقة الظاهرة» إن لم تغطه منطقة.
    func autoSelectRegion(at c: CLLocationCoordinate2D) {
        guard !isUsingImportedFile else { return }
        let regions = tilesets.filter { $0.fileName.hasPrefix("region-") && $0.contains(c) }
        let best = regions.min { ($0.neLat - $0.swLat) * ($0.neLon - $0.swLon) < ($1.neLat - $1.swLat) * ($1.neLon - $1.swLon) }
        if selectedTilesetID != best?.id { selectedTilesetID = best?.id }
    }

    func removeRegionTileset(id: String) {
        if let t = regionTileset(id: id) { deleteTileset(t) }
    }

    /// إصدار تعديلات أنماط المناطق المنزلة؛ زيادته تعيد كتابة أنماط المناطق المثبتة عند التشغيل.
    static let regionStyleVersion = 2

    /// النص المعروض للأسماء: العربي أولًا، وإلا الاسم المحلي، وإلا اللاتيني.
    nonisolated static let arabicLabelExpression: [Any] = ["coalesce", ["get", "name:ar"], ["get", "name"], ["get", "name:latin"]]

    /// نمط liberty يدمج الاسم اللاتيني والعربي في نص واحد، ومعالجة هذا النص المختلط الاتجاه تفشل في MapLibre
    /// فتُترك مربعات كاملة فارغة (لا شوارع ولا طرق) عند التقريب ١٠ فما فوق. نعرض اسمًا واحدًا بالعربية.
    nonisolated static func useArabicLabels(_ style: inout [String: Any]) {
        guard var layers = style["layers"] as? [[String: Any]] else { return }
        for i in layers.indices {
            guard var layout = layers[i]["layout"] as? [String: Any], let tf = layout["text-field"] else { continue }
            let text = (try? JSONSerialization.data(withJSONObject: tf, options: [.fragmentsAllowed]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "\(tf)"
            guard text.contains("name") else { continue }
            layout["text-field"] = arabicLabelExpression
            layers[i]["layout"] = layout
        }
        style["layers"] = layers
    }

    /// يعيد كتابة أنماط المناطق المثبتة سابقًا بالتعديلات الجديدة (دون إعادة تنزيل الخرائط).
    /// ملف النمط يحفظ مسار الخريطة والخطوط كاملًا، ونظام iOS يغيّر مسار مجلد التطبيق عند كل تحديث،
    /// فيبقى النمط يشير لمجلد لم يعد موجودًا وتظهر الخريطة بيضاء دون إنترنت. لذلك يُعاد كتابته عند التشغيل
    /// كلما تغيّر المسار (أو تغيّر إصدار تعديلات النمط).
    private func refreshRegionStylesIfNeeded() {
        let key = "regionStyleVersion"
        let versionChanged = UserDefaults.standard.integer(forKey: key) < Self.regionStyleVersion
        let dir = RegionPackService.styleDir
        let hasStylePack = FileManager.default.fileExists(atPath: dir.appendingPathComponent("style.json").path)
        for t in tilesets {
            guard let url = styleFileURL(for: t) else { continue }
            let current = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let tilesPath = tilesDirectory.appendingPathComponent(t.fileName).path
            // المسار مكتوب في JSON بشرطات مائلة مهربة أحيانًا
            let pathOK = current.contains(tilesPath) || current.contains(tilesPath.replacingOccurrences(of: "/", with: "\\/"))
            guard versionChanged || !pathOK else { continue }
            if t.fileName.hasPrefix("region-") {
                if hasStylePack { try? writeVectorStyle(for: t, styleDir: dir) }
            } else if t.format != "pbf" {
                try? writeRasterStyle(for: t)
            }
        }
        UserDefaults.standard.set(Self.regionStyleVersion, forKey: key)
    }

    /// نمط liberty نفسه، مع مصدر المربعات من الملف المحلي، والخطوط والرموز من مجلد النمط على الجهاز.
    private func writeVectorStyle(for t: LocalTileset, styleDir: URL) throws {
        let data = try Data(contentsOf: styleDir.appendingPathComponent("style.json"))
        guard var style = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OfflineMapError.incompatibleStyle }
        let path = tilesDirectory.appendingPathComponent(t.fileName).path
        var sources = style["sources"] as? [String: Any] ?? [:]
        for (k, v) in sources {
            guard var src = v as? [String: Any], src["type"] as? String == "vector" else { continue }
            src["url"] = "mbtiles://\(path)"
            src.removeValue(forKey: "tiles")
            sources[k] = src
        }
        style["sources"] = sources
        Self.useArabicLabels(&style)
        style["glyphs"] = styleDir.appendingPathComponent("fonts").absoluteString + "/{fontstack}/{range}.pbf"
        style["sprite"] = styleDir.appendingPathComponent("sprites/sprite").absoluteString
        let out = try JSONSerialization.data(withJSONObject: style)
        guard let url = styleFileURL(for: t) else { return }
        try out.write(to: url, options: .atomic)
    }

    /// أنسب ملف محلي للموقع: المنطقة الأصغر التي تغطيه (أدق من «السعودية كاملة» إن وُجدت الاثنتان بنفس التفاصيل).
    func bestTileset(at c: CLLocationCoordinate2D) -> LocalTileset? {
        tilesets.filter { $0.contains(c) }.min { ($0.neLat - $0.swLat) * ($0.neLon - $0.swLon) < ($1.neLat - $1.swLat) * ($1.neLon - $1.swLon) }
    }

    func fileSize(of t: LocalTileset) -> Int64 {
        let url = tilesDirectory.appendingPathComponent(t.fileName)
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    func deleteTileset(_ t: LocalTileset) {
        try? FileManager.default.removeItem(at: tilesDirectory.appendingPathComponent(t.fileName))
        if let style = styleFileURL(for: t) { try? FileManager.default.removeItem(at: style) }
        tilesets.removeAll { $0.id == t.id }
        if selectedTilesetID == t.id { selectedTilesetID = nil }
        saveTilesets()
    }

    private func styleFileURL(for t: LocalTileset) -> URL? {
        tilesDirectory.appendingPathComponent("\(t.id.uuidString)-style.json")
    }

    /// ينشئ نمطًا نقطيًا يشير إلى ملف MBTiles محليًا عبر مخطط mbtiles:// المدعوم في MapLibre Native.
    private func writeRasterStyle(for t: LocalTileset) throws {
        let path = tilesDirectory.appendingPathComponent(t.fileName).path
        let style: [String: Any] = [
            "version": 8,
            "name": t.name,
            "sources": [
                "local": [
                    "type": "raster",
                    "url": "mbtiles://\(path)",
                    "tileSize": 256,
                    "attribution": t.attribution
                ]
            ],
            "layers": [
                ["id": "background", "type": "background", "paint": ["background-color": "#EFE3CF"]],
                ["id": "local-raster", "type": "raster", "source": "local"]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: style, options: [.prettyPrinted])
        guard let url = styleFileURL(for: t) else { return }
        try data.write(to: url, options: .atomic)
    }

    private func readMetadata(_ url: URL) throws -> [String: String] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw OfflineMapError.invalidMBTiles("لا يمكن فتح قاعدة البيانات")
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT name, value FROM metadata", -1, &stmt, nil) == SQLITE_OK else {
            throw OfflineMapError.invalidMBTiles("جدول metadata غير موجود")
        }
        defer { sqlite3_finalize(stmt) }
        var result: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let k = sqlite3_column_text(stmt, 0), let v = sqlite3_column_text(stmt, 1) {
                result[String(cString: k)] = String(cString: v)
            }
        }
        return result
    }

    private func loadTilesets() {
        guard let data = UserDefaults.standard.data(forKey: tilesetsKey),
              let list = try? JSONDecoder().decode([LocalTileset].self, from: data) else { return }
        tilesets = list.filter { FileManager.default.fileExists(atPath: tilesDirectory.appendingPathComponent($0.fileName).path) }
    }

    private func saveTilesets() {
        if let data = try? JSONEncoder().encode(tilesets) {
            UserDefaults.standard.set(data, forKey: tilesetsKey)
        }
    }

    // MARK: - التغطية

    /// هل تتوفر خريطة دون إنترنت تغطي هذه النقطة؟
    func hasOfflineCoverage(at c: CLLocationCoordinate2D) -> Bool {
        regions.contains { $0.state == .complete && $0.contains(c) } || tilesets.contains { $0.contains(c) }
    }

    func reportStyleError(_ error: Error) {
        lastError = "تعذّر تحميل نمط الخريطة دون إنترنت. تأكد من تنزيل المنطقة أو من صحة رابط النمط. (\(error.localizedDescription))"
    }

    func clearError() { lastError = nil }

    var totalDownloadedBytes: UInt64 { regions.reduce(0) { $0 + $1.bytes } }
}
