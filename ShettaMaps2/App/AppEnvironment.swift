import UIKit
import Combine
import Foundation
import SwiftData
import OSLog

enum SettingsKeys {
    static let highContrast = "highContrast"
    static let coordinateFormat = "coordinateFormat"
    static let batteryMode = "batteryMode"
    static let autoRecordTrips = "autoRecordTrips"
    static let iCloudSync = "iCloudSync"
    static let offlineStyleURL = "offlineStyleURL"
    static let preferOfflineMap = "preferOfflineMap"
    static let mapLayer = "mapLayer"
    static let useRoadRouting = "useRoadRouting"
    static let didSeedCategories = "didSeedCategories"
    static let weakGPSThreshold = "weakGPSThreshold"
    static let showLandmarks = "showLandmarks"
    static let showCommunity = "showCommunity"
    static let landmarkKinds = "landmarkKinds"
    static let autoPauseMinutes = "autoPauseMinutes"
    static let sunsetReminder = "sunsetReminder"
    static let showDirtRoads = "showDirtRoads"
    static let showDetectedRoads = "showDetectedRoads"
    static let emergencyNumber = "emergencyNumber"
    static let userMarkerStyle = "userMarkerStyle"
    static let userMarkerColor = "userMarkerColor"
    static let appearanceMode = "appearanceMode"
    static let showMyTracks = "showMyTracks"
    static let showCoverage = "showCoverage"
    static let coverageCarrier = "coverageCarrier"
    static let coverageContribute = "coverageContribute"
    static let coverageOnlyMine = "coverageOnlyMine"
    static let showSpeed = "showSpeed"
    static let showWind = "showWind"
    static let showRainMap = "showRainMap"
    static let showReserves = "showReserves"
    static let reserveAlerts = "reserveAlerts"
}

let appLog = Logger(subsystem: "com.almuqbel.ShettaMaps2", category: "app")

/// الحاوية المشتركة لكل مشاهد التطبيق (الآيفون/الآيباد وCarPlay) حتى تتطابق البيانات.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let container: ModelContainer
    /// رسالة توضح سبب العودة للتخزين المحلي إذا فشل تفعيل iCloud.
    private(set) var storageNotice: String?
    let isCloudSyncActive: Bool

    let location = LocationManager.shared
    let navigation = SharedNavigationState.shared
    let recorder: RouteRecordingManager
    let trips: TripManager
    let network = NetworkMonitor.shared
    let offlineMaps = OfflineMapManager.shared
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        let schema = Schema(AppSchema.models)
        // مزامنة iCloud معطلة حتى تُفعَّل قدرة CloudKit للتطبيق في حساب المطوّر: بدون الصلاحية يُنهي النظام
        // التطبيق فورًا عند فتح الحاوية (خطأ لا يمكن التقاطه). نمسح أي تفعيل سابق حتى لا يتعطل التشغيل.
        UserDefaults.standard.set(false, forKey: SettingsKeys.iCloudSync)
        let wantsCloud = false
        var made: ModelContainer?
        var cloud = false

        if wantsCloud {
            do {
                let config = ModelConfiguration("ShettaMaps2", schema: schema,
                                                cloudKitDatabase: .private("iCloud.com.almuqbel.ShettaMaps2"))
                made = try ModelContainer(for: schema, configurations: config)
                cloud = true
            } catch {
                appLog.error("CloudKit container failed: \(error.localizedDescription)")
                storageNotice = "تعذّر تفعيل مزامنة iCloud، ويعمل التطبيق بالتخزين المحلي. تأكد من إضافة قدرة iCloud وتسجيل الدخول."
            }
        }
        if made == nil {
            do {
                let config = ModelConfiguration("ShettaMaps2", schema: schema, cloudKitDatabase: .none)
                made = try ModelContainer(for: schema, configurations: config)
            } catch {
                // آخر حل: تخزين في الذاكرة حتى لا يتوقف التطبيق، مع إشعار المستخدم.
                appLog.fault("Local store failed: \(error.localizedDescription)")
                storageNotice = "تعذّر فتح قاعدة البيانات المحلية. لن تُحفظ التغييرات بعد إغلاق التطبيق."
                made = try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            }
        }
        let finalContainer = made!
        container = finalContainer
        isCloudSyncActive = cloud

        let loc = LocationManager.shared
        let nav = SharedNavigationState.shared
        let rec = RouteRecordingManager(context: finalContainer.mainContext, location: loc)
        recorder = rec
        trips = TripManager(context: finalContainer.mainContext, recorder: rec, navigation: nav, location: loc)
        nav.attach(location: loc)
        // كل سبب لاستخدام الموقع في الخلفية يُتحقق منه مقابل الحالة الفعلية، فلا يبقى سبب منتهٍ شغالًا
        loc.reasonIsActive = { [weak rec, weak nav] reason in
            switch reason {
            case "navigation": return nav?.snapshot.isNavigating ?? false
            case "recording": return rec?.isActive ?? false
            case "carplay":
                // نتحقق من وجود مشهد CarPlay فعليًا، لا من آخر حدث وصل (قد لا يصل حدث الانقطاع عند فصل السلك)
                let scene = UIApplication.shared.connectedScenes.contains {
                    $0.session.role == .carTemplateApplication && $0.activationState != .unattached
                }
                return scene
            default: return true
            }
        }
        seedIfNeeded()
        recorder.recoverUnfinishedTrackIfNeeded()
        NavigationVoice.shared.start()
        LiveActivityController.shared.start()
        // قياس تغطية الشبكة وتحديث موقع الرحلة الآمنة مع كل تحديث للموقع (حتى في الخلفية أثناء التسجيل)
        loc.$location.compactMap { $0 }
            .sink { l in
                CoverageService.shared.observe(l)
                SafeTripManager.shared.observe(l)
                SpeedLimitStore.shared.observe(l)
            }
            .store(in: &cancellables)
        NetworkMonitor.shared.$isOnline.removeDuplicates().filter { $0 }
            .sink { _ in
                SafeTripManager.shared.networkBecameAvailable()
                SharedNavigationState.shared.networkBecameAvailable()
                Task { await FollowService.shared.refresh() }
                Task { await CoverageService.shared.uploadPending() }
            }
            .store(in: &cancellables)
    }

    private func seedIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: SettingsKeys.didSeedCategories) else { return }
        let ctx = container.mainContext
        let existing = (try? ctx.fetchCount(FetchDescriptor<PlaceCategory>())) ?? 0
        if existing == 0 {
            for (i, c) in PlaceCategory.defaults.enumerated() {
                ctx.insert(PlaceCategory(name: c.0, iconName: c.1, colorHex: c.2, sortOrder: i))
            }
            try? ctx.save()
        }
        defaults.set(true, forKey: SettingsKeys.didSeedCategories)
    }
}
