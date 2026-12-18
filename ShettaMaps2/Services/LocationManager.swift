import Foundation
import CoreLocation
import Combine
import UIKit

/// أوضاع استهلاك البطارية أثناء التتبع.
enum BatteryMode: String, CaseIterable, Identifiable {
    case precise, balanced, saver
    var id: String { rawValue }
    var title: String {
        switch self {
        case .precise: return "دقة عالية"
        case .balanced: return "متوازن"
        case .saver: return "توفير البطارية"
        }
    }
    var detail: String {
        switch self {
        case .precise: return "أفضل دقة وتحديث كل 5 أمتار تقريبًا. الأعلى استهلاكًا."
        case .balanced: return "دقة جيدة وتحديث كل 15 مترًا تقريبًا. مناسب لمعظم الرحلات."
        case .saver: return "تحديث كل 50 مترًا تقريبًا. المسار المسجّل أقل تفصيلًا."
        }
    }
    var desiredAccuracy: CLLocationAccuracy {
        switch self {
        case .precise: return kCLLocationAccuracyBestForNavigation
        case .balanced: return kCLLocationAccuracyBest
        case .saver: return kCLLocationAccuracyNearestTenMeters
        }
    }
    var distanceFilter: CLLocationDistance {
        switch self {
        case .precise: return 5
        case .balanced: return 15
        case .saver: return 50
        }
    }
}

/// حالة جودة إشارة تحديد الموقع.
enum GPSQuality: Equatable {
    case unavailable, weak, fair, good
    var title: String {
        switch self {
        case .unavailable: return "لا توجد إشارة"
        case .weak: return "إشارة ضعيفة"
        case .fair: return "إشارة متوسطة"
        case .good: return "إشارة جيدة"
        }
    }
}

/// مدير الموقع المشترك بين الآيفون/الآيباد وCarPlay.
/// يستخدم CoreLocation فقط: إشارات أنظمة الملاحة بالأقمار الصناعية (GPS وغيرها) تُستقبل عبر شريحة الجهاز،
/// ولا يملك التطبيق وصولًا إلى عدد الأقمار أو أي اتصال فضائي.
@MainActor
final class LocationManager: NSObject, ObservableObject {
    static let shared = LocationManager()

    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var isFullAccuracy: Bool = true
    @Published private(set) var location: CLLocation?
    /// آخر قراءات الموقع (10 ثوانٍ) لتمييز الوقوف عن السير في عرض السرعة.
    private(set) var recentLocations: [CLLocation] = []
    @Published private(set) var heading: CLHeading?
    @Published private(set) var lastError: String?
    @Published private(set) var isUpdating = false
    @Published private(set) var backgroundEnabled = false

    /// يبث كل تحديث موقع مقبول لمكوّنات أخرى (التسجيل، الملاحة، CarPlay).
    let locationPublisher = PassthroughSubject<CLLocation, Never>()

    private let manager = CLLocationManager()
    private var backgroundSession: CLBackgroundActivitySession?
    /// آخر مرة تحرك فيها الجهاز أكثر من ١٥٠ م (لإيقاف الموقع في الخلفية عند الوقوف الطويل أثناء ملاحة فقط).
    private var moveAnchor: CLLocation?
    private var lastMovedAt = Date()
    nonisolated static let idleSuspendAfter: TimeInterval = 20 * 60

    /// المصدر الوحيد لقرار استخدام الموقع في الخلفية: يُحسب من الحالة الفعلية للتطبيق في كل مرة
    /// (ملاحة نشطة لم تصل، أو تسجيل مسار شغال)، لا من عدّاد أسباب قد يبقى معلقًا. يضبطه AppEnvironment.
    var backgroundNeed: (@MainActor () -> BackgroundNeed)?

    struct BackgroundNeed: Equatable {
        var navigating = false
        var recording = false
        /// سَمْت ظاهر على شاشة السيارة الآن (مشهد CarPlay في المقدمة).
        var carPlay = false
        var any: Bool { navigating || recording || carPlay }
        var titles: [String] {
            (navigating ? ["ملاحة نشطة"] : []) + (recording ? ["تسجيل مسار"] : []) + (carPlay ? ["شاشة السيارة"] : [])
        }
    }

    /// سبب استخدام الموقع في الخلفية الآن (لشاشة الإعدادات).
    @Published private(set) var backgroundUse = BackgroundNeed()
    /// أوقفه المستخدم يدويًا من الإعدادات: لا يعمل في الخلفية حتى تبدأ ملاحة أو تسجيل جديد.
    private var userDisabledBackground = false

    nonisolated static func shouldRunInBackground(need: BackgroundNeed, stationaryFor: TimeInterval) -> Bool {
        if need.recording { return true }
        // الخريطة ظاهرة على شاشة السيارة: لازم تتبع موقعك حتى لو الجوال مقفول (السيارة شغالة أصلًا)
        if need.carPlay { return true }
        // الملاحة وحدها: إذا الجوال واقف ٢٠ دقيقة لا داعي لاستمرار الموقع في الخلفية
        return need.navigating && stationaryFor < idleSuspendAfter
    }

    /// يطبّق القرار: يسمح بالخلفية فقط عند الحاجة، وفي الخلفية بلا حاجة يوقف الموقع كليًا.
    func applyBackgroundPolicy() {
        let need = backgroundNeed?() ?? BackgroundNeed()
        navigatingNow = need.navigating
        applyBatteryMode()
        let inBackground = UIApplication.shared.applicationState == .background
        let run = !userDisabledBackground && isAuthorized
            && Self.shouldRunInBackground(need: need, stationaryFor: inBackground ? Date().timeIntervalSince(lastMovedAt) : 0)
        backgroundUse = run ? need : BackgroundNeed()
        if run {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            if backgroundSession == nil { backgroundSession = CLBackgroundActivitySession() }
            backgroundEnabled = true
            if !isUpdating { start() }
        } else {
            backgroundSession?.invalidate()
            backgroundSession = nil
            manager.allowsBackgroundLocationUpdates = false
            manager.showsBackgroundLocationIndicator = false
            backgroundEnabled = false
            if inBackground && isUpdating {
                manager.stopUpdatingLocation()
                manager.stopUpdatingHeading()
                isUpdating = false
            }
        }
    }

    /// إيقاف استخدام الموقع في الخلفية يدويًا من الإعدادات؛ يبقى الموقع شغالًا ما دام التطبيق مفتوحًا.
    func disableBackground() {
        userDisabledBackground = true
        applyBackgroundPolicy()
    }
    private var lastKnownKey = "lastKnownLocation"

    var weakThreshold: Double {
        let v = UserDefaults.standard.double(forKey: SettingsKeys.weakGPSThreshold)
        return v > 0 ? v : 50
    }

    var batteryMode: BatteryMode {
        BatteryMode(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.batteryMode) ?? "") ?? .balanced
    }

    private override init() {
        super.init()
        authorization = manager.authorizationStatus
        isFullAccuracy = manager.accuracyAuthorization == .fullAccuracy
        manager.delegate = self
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.headingFilter = 2
        // الاتجاه بالنسبة لأعلى الشاشة حسب وضع الجهاز (عمودي أو أفقي على الآيباد)
        manager.headingOrientation = .portrait
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            // ننتظر اكتمال دوران الواجهة (أو عدمه عند قفل الدوران) ثم نقرأ اتجاهها الفعلي
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { self?.updateHeadingOrientation() } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBackgroundPolicy() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateHeadingOrientation()
                // أُوقف الموقع في الخلفية: يعود عند فتح التطبيق
                if let self {
                    self.lastMovedAt = Date()
                    if !self.isUpdating { self.start() }
                    self.applyBackgroundPolicy()
                }
            }
        }
        applyBatteryMode()
    }

    /// الاتجاه يُحسب بالنسبة لأعلى الواجهة كما تظهر فعلًا، لا لوضع الجهاز الفيزيائي:
    /// مع قفل الدوران أو حامل السيارة الأفقي تبقى الواجهة عمودية بينما الجهاز مائل، فكانت البوصلة
    /// والقبلة تنحرفان 90° (أو 180° عند قلب الجوال).
    private func updateHeadingOrientation() {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.session.role == .windowApplication }
        let o = Self.headingOrientation(for: scene?.interfaceOrientation ?? .portrait)
        if manager.headingOrientation != o { manager.headingOrientation = o }
    }

    /// يحوّل اتجاه الواجهة إلى اتجاه الجهاز المقابل (الأفقي معكوس بين النظامين في UIKit).
    nonisolated static func headingOrientation(for interface: UIInterfaceOrientation) -> CLDeviceOrientation {
        switch interface {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default: return .portrait
        }
    }

    // MARK: - الأذونات

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    var isDenied: Bool { authorization == .denied || authorization == .restricted }

    func requestWhenInUse() {
        manager.requestWhenInUseAuthorization()
    }

    /// يطلب إذن "دائمًا" لاستمرار التسجيل في الخلفية؛ لا يُطلب إلا بعد منح "أثناء الاستخدام".
    func requestAlwaysIfNeeded() {
        if authorization == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
    }

    func requestFullAccuracyIfNeeded() {
        guard manager.accuracyAuthorization == .reducedAccuracy else { return }
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Navigation")
    }

    func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - التشغيل

    func start() {
        if authorization == .notDetermined { requestWhenInUse(); return }
        guard isAuthorized else { return }
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        isUpdating = true
    }

    func stop() {
        guard !backgroundUse.any else { return } // لا نوقف التحديثات أثناء تسجيل أو ملاحة
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        isUpdating = false
    }

    private var automotive = false
    /// آخر حالة ملاحة معروفة (تُحدّث مع كل حساب لقرار الخلفية).
    private var navigatingNow = false

    func applyBatteryMode() {
        let mode = batteryMode
        // في السيارة (الجهاز يشحن): أعلى دقة وتحديث كل ثانية حتى لو كانت السيارة واقفة أو بطيئة،
        // وإلا يتوقف وصول القراءات بسبب مسافة التحديث فتظهر السرعة «—» بدل الرقم
        // أعلى دقة (دمج الحساسات) فقط أثناء الملاحة؛ في السيارة بلا ملاحة دقة عالية عادية أخف على الجهاز وأقل حرارة
        let accuracy = automotive ? (navigatingNow ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyBest) : mode.desiredAccuracy
        if manager.desiredAccuracy != accuracy { manager.desiredAccuracy = accuracy }
        let filter = automotive ? kCLDistanceFilterNone : mode.distanceFilter
        if manager.distanceFilter != filter { manager.distanceFilter = filter }
        // في السيارة اتجاه السير يؤخذ من حركة السيارة، فلا حاجة لتحديث البوصلة مع كل درجتين
        let hf: CLLocationDegrees = automotive ? 10 : 2
        if manager.headingFilter != hf { manager.headingFilter = hf }
    }

    /// يُستخدم عند الاتصال بـ CarPlay لتحسين تقدير اتجاه السيارة وقراءة السرعة كل ثانية.
    func setAutomotive(_ automotive: Bool) {
        self.automotive = automotive
        manager.activityType = automotive ? .automotiveNavigation : .otherNavigation
        applyBatteryMode()
    }

    /// تُستدعى عند بدء ملاحة أو تسجيل: تلغي الإيقاف اليدوي وتعيد حساب القرار.
    func beginBackgroundUpdates(reason: String) {
        userDisabledBackground = false
        lastMovedAt = Date()
        moveAnchor = nil
        applyBackgroundPolicy()
    }

    /// تُستدعى عند انتهاء ملاحة أو تسجيل: يعاد حساب القرار من الحالة الفعلية.
    func endBackgroundUpdates(reason: String) {
        applyBackgroundPolicy()
    }

    // MARK: - الحالة المشتقة

    var gpsQuality: GPSQuality {
        guard let loc = location, loc.horizontalAccuracy >= 0 else { return .unavailable }
        if Date().timeIntervalSince(loc.timestamp) > 30 { return .weak }
        switch loc.horizontalAccuracy {
        case ..<15: return .good
        case ..<weakThreshold: return .fair
        default: return .weak
        }
    }

    /// الاتجاه الحالي: البوصلة إن توفرت، وإلا اتجاه الحركة عند السير.
    var currentHeadingDegrees: Double? {
        if let h = heading, h.headingAccuracy >= 0 {
            return h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
        }
        if let loc = location, loc.course >= 0, loc.speed > 1.5 { return loc.course }
        return nil
    }

    var isSimulatedLocation: Bool {
        location?.sourceInformation?.isSimulatedBySoftware ?? false
    }

    /// آخر موقع معروف محفوظ (يبقى بعد إغلاق التطبيق).
    var lastKnownCoordinate: (CLLocationCoordinate2D, Date)? {
        guard let dict = UserDefaults.standard.dictionary(forKey: lastKnownKey),
              let lat = dict["lat"] as? Double, let lon = dict["lon"] as? Double,
              let t = dict["t"] as? Double else { return nil }
        return (CLLocationCoordinate2D(latitude: lat, longitude: lon), Date(timeIntervalSince1970: t))
    }

    private func persistLastKnown(_ loc: CLLocation) {
        UserDefaults.standard.set(["lat": loc.coordinate.latitude, "lon": loc.coordinate.longitude,
                                   "t": loc.timestamp.timeIntervalSince1970], forKey: lastKnownKey)
    }

    fileprivate func handle(locations: [CLLocation]) {
        for loc in locations {
            // نتجاهل القراءات غير الصالحة والقديمة جدًا
            guard loc.horizontalAccuracy >= 0,
                  abs(loc.timestamp.timeIntervalSinceNow) < 120 else { continue }
            recentLocations.append(loc)
            recentLocations.removeAll { loc.timestamp.timeIntervalSince($0.timestamp) > 10 }
            location = loc
            lastError = nil
            persistLastKnown(loc)
            locationPublisher.send(loc)
            if moveAnchor.map({ loc.distance(from: $0) > 150 }) ?? true {
                moveAnchor = loc
                lastMovedAt = Date()
            }
        }
        if UIApplication.shared.applicationState == .background { applyBackgroundPolicy() }
    }

    fileprivate func handle(error: Error) {
        let code = (error as? CLError)?.code
        switch code {
        case .locationUnknown:
            lastError = "جارٍ البحث عن إشارة الأقمار الصناعية. اخرج إلى مكان مكشوف."
        case .denied:
            lastError = "تم رفض إذن الموقع. فعّله من الإعدادات."
            isUpdating = false
        case .headingFailure:
            break // تشويش مغناطيسي مؤقت
        default:
            lastError = "تعذّر تحديد الموقع: \(error.localizedDescription)"
        }
    }

    fileprivate func handleAuthorizationChange() {
        authorization = manager.authorizationStatus
        isFullAccuracy = manager.accuracyAuthorization == .fullAccuracy
        if isAuthorized {
            start()
            applyBackgroundPolicy()
        } else if isDenied {
            isUpdating = false
        }
    }
}

extension LocationManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated { self.handle(locations: locations) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        MainActor.assumeIsolated { self.heading = newHeading }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated { self.handle(error: error) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated { self.handleAuthorizationChange() }
    }

    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        true
    }
}
