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
    private var backgroundReasons = Set<String>()
    /// آخر مرة تحرك فيها الجهاز أكثر من ١٥٠ م (لإيقاف الموقع في الخلفية عند الوقوف الطويل أثناء ملاحة فقط).
    private var moveAnchor: CLLocation?
    private var lastMovedAt = Date()
    /// أُوقف الموقع في الخلفية بسبب الوقوف الطويل؛ يعود تلقائيًا عند فتح التطبيق.
    private var idleSuspended = false
    nonisolated static let idleSuspendAfter: TimeInterval = 20 * 60
    /// يتحقق هل السبب ما زال قائمًا فعلًا (الملاحة/التسجيل/CarPlay). يضبطه AppEnvironment.
    var reasonIsActive: (@MainActor (String) -> Bool)?
    /// الأسباب الحالية لاستخدام الموقع في الخلفية (لشاشة الإعدادات).
    @Published private(set) var activeBackgroundReasons: [String] = []

    /// يزيل الأسباب المنتهية، وفي الخلفية بلا أي سبب يوقف الموقع تمامًا.
    func reconcileBackgroundReasons() {
        if let check = reasonIsActive {
            for r in backgroundReasons where !check(r) { endBackgroundUpdates(reason: r) }
        }
        if backgroundReasons.isEmpty, UIApplication.shared.applicationState == .background, isUpdating {
            stopAll()
        }
    }

    /// إيقاف استخدام الموقع في الخلفية يدويًا من الإعدادات؛ يبقى الموقع شغالًا ما دام التطبيق مفتوحًا.
    func disableBackground() {
        backgroundReasons.removeAll()
        activeBackgroundReasons = []
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        backgroundEnabled = false
    }

    /// إيقاف الموقع كليًا (في الخلفية بلا أي سبب).
    func stopAll() {
        backgroundReasons.removeAll()
        activeBackgroundReasons = []
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        backgroundEnabled = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        isUpdating = false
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
            MainActor.assumeIsolated { self?.reconcileBackgroundReasons() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateHeadingOrientation()
                self?.resumeAfterIdleIfNeeded()
                // أُوقف الموقع في الخلفية لعدم وجود سبب: يعود عند فتح التطبيق
                if let self, !self.isUpdating { self.start() }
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
        guard backgroundReasons.isEmpty else { return } // لا نوقف التحديثات أثناء تسجيل أو ملاحة
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        isUpdating = false
    }

    private var automotive = false

    func applyBatteryMode() {
        let mode = batteryMode
        // في السيارة (الجهاز يشحن): أعلى دقة وتحديث كل ثانية حتى لو كانت السيارة واقفة أو بطيئة،
        // وإلا يتوقف وصول القراءات بسبب مسافة التحديث فتظهر السرعة «—» بدل الرقم
        manager.desiredAccuracy = automotive ? kCLLocationAccuracyBestForNavigation : mode.desiredAccuracy
        manager.distanceFilter = automotive ? kCLDistanceFilterNone : mode.distanceFilter
    }

    /// يُستخدم عند الاتصال بـ CarPlay لتحسين تقدير اتجاه السيارة وقراءة السرعة كل ثانية.
    func setAutomotive(_ automotive: Bool) {
        self.automotive = automotive
        manager.activityType = automotive ? .automotiveNavigation : .otherNavigation
        applyBatteryMode()
    }

    /// يفعّل الاستمرار في الخلفية لسبب محدد (تسجيل، ملاحة، CarPlay). يعود للوضع العادي بعد زوال كل الأسباب.
    func beginBackgroundUpdates(reason: String) {
        backgroundReasons.insert(reason)
        activeBackgroundReasons = backgroundReasons.sorted()
        if reason != "navigation" { idleSuspended = false }
        lastMovedAt = Date()
        guard isAuthorized else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        if backgroundSession == nil {
            // iOS 17: يحافظ على صلاحية "أثناء الاستخدام" في الخلفية مع إظهار مؤشر للمستخدم.
            backgroundSession = CLBackgroundActivitySession()
        }
        backgroundEnabled = true
        if !isUpdating { start() }
    }

    func endBackgroundUpdates(reason: String) {
        backgroundReasons.remove(reason)
        activeBackgroundReasons = backgroundReasons.sorted()
        guard backgroundReasons.isEmpty else { return }
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        backgroundEnabled = false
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
        if UIApplication.shared.applicationState == .background { reconcileBackgroundReasons() }
        suspendIfIdleInBackground()
    }

    /// أسباب يكفي فيها الوقوف الطويل لإيقاف الموقع في الخلفية (الملاحة فقط). التسجيل وCarPlay لا يوقفان.
    nonisolated static func canIdleSuspend(reasons: Set<String>, stationaryFor: TimeInterval) -> Bool {
        !reasons.isEmpty && reasons.isSubset(of: ["navigation"]) && stationaryFor >= idleSuspendAfter
    }

    /// في الخلفية وأثناء ملاحة فقط: إذا لم يتحرك الجهاز ٢٠ دقيقة نوقف الموقع حتى يُفتح التطبيق مرة أخرى.
    private func suspendIfIdleInBackground() {
        guard !idleSuspended, backgroundEnabled, UIApplication.shared.applicationState == .background,
              Self.canIdleSuspend(reasons: backgroundReasons, stationaryFor: Date().timeIntervalSince(lastMovedAt)) else { return }
        idleSuspended = true
        backgroundSession?.invalidate()
        backgroundSession = nil
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        backgroundEnabled = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        isUpdating = false
    }

    private func resumeAfterIdleIfNeeded() {
        guard idleSuspended else { return }
        idleSuspended = false
        lastMovedAt = Date()
        moveAnchor = nil
        if let any = backgroundReasons.first { beginBackgroundUpdates(reason: any) }
        start()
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
            if !backgroundReasons.isEmpty {
                let reasons = backgroundReasons
                reasons.forEach { beginBackgroundUpdates(reason: $0) }
            }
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
