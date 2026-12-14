#if DEBUG
import UIKit
import CarPlay
import MapKit

/// فحص آلي لواجهة CarPlay في المحاكي (نسخ التطوير فقط): يعاين وجهة، يبدأ الملاحة،
/// ويسجل ما تعرضه شاشة السيارة مع صور للخريطة، في مجلد المستندات (CarPlaySelfTest).
extension CarPlayTemplateManager {
    private static var selfTestStarted = false

    func runSelfTest() {
        // مرة واحدة لكل تشغيل: إعادة اتصال السيارة لا تعيد الفحص ولا تمسح تقريره
        guard !Self.selfTestStarted else { return }
        Self.selfTestStarted = true
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CarPlaySelfTest", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var lines: [String] = []
        let started = Date()
        func log(_ s: String) {
            let line = String(format: "[%5.1fs] ", Date().timeIntervalSince(started)) + s
            lines.append(line)
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
            NSLog("CarPlaySelfTest %@", line)
        }
        func snap(_ name: String) {
            let v = mapViewController.view!
            let img = UIGraphicsImageRenderer(bounds: v.bounds).image { _ in
                v.drawHierarchy(in: v.bounds, afterScreenUpdates: false)
            }
            try? img.pngData()?.write(to: dir.appendingPathComponent("\(name).png"))
            log("صورة \(name) بحجم \(Int(v.bounds.width))x\(Int(v.bounds.height))")
        }
        func state(_ title: String) {
            let loc = env.location.location?.coordinate
            log("— \(title)")
            let monitor = CarPlayConnectionMonitor.shared
            let current = CarPlayTemplateManager.debugCurrent
            log("اتصال السيارة: \(monitor.isConnected ? "متصل" : "منقطع") · عدد الاتصالات: \(monitor.connectionCount) · نفس الاتصال: \(current === self)")
            if let current, current !== self {
                log("الاتصال الجديد: جلسة السيارة \(current.guidance.session != nil ? "قائمة" : "لا") · المناورة: \(current.guidance.session?.upcomingManeuvers.first?.instructionVariants.first ?? "-")")
            }
            log("الموقع: \(loc.map { String(format: "%.5f, %.5f", $0.latitude, $0.longitude) } ?? "لا يوجد") · الإذن مسموح: \(env.location.isAuthorized)")
            if let c = mapViewController.debugCenter {
                let d = loc.map { Int(GeoMath.distance($0, c)) }
                log(String(format: "مركز الخريطة: %.5f, %.5f", c.latitude, c.longitude) + " · بعده عن موقعك: \(d.map { "\($0) م" } ?? "-")"
                    + " · مسافة الكاميرا: \(mapViewController.debugCameraDistance.map { "\(Int($0)) م" } ?? "-")")
            }
            log("المحرك: \(mapViewController.engine.rawValue) · تتبع الموقع: \(mapViewController.isFollowing)")
            log("أزرار الشريط: \((mapTemplate.leadingNavigationBarButtons + mapTemplate.trailingNavigationBarButtons).compactMap(\.title).joined(separator: " | "))")
            log("معاينة: \(previewWaypoint?.name ?? "لا") · طرق السيارة: \(previewRoutes.count)")
            let snapNav = env.navigation.snapshot
            log("الملاحة: \(snapNav.isNavigating ? "نشطة" : "متوقفة") · جلسة السيارة: \(guidance.session != nil ? "قائمة" : "لا")")
            if let m = guidance.session?.upcomingManeuvers {
                for (i, x) in m.enumerated() {
                    let d = x.initialTravelEstimates.map { "\(Int($0.distanceRemaining.converted(to: .meters).value)) م" } ?? "-"
                    log("المناورة \(i + 1): \(x.instructionVariants.first ?? "") · \(d)")
                }
            }
            if let p = snapNav.progress {
                log("المتبقي: \(Int(p.remainingDistance)) م · إلى الهدف: \(Int(p.distanceToTarget)) م")
            }
        }

        state("بعد الاتصال بالسيارة")
        snap("1-map")
        let here = env.location.location?.coordinate ?? CLLocationCoordinate2D(latitude: 25.38, longitude: 47.25)
        let dest = Waypoint(name: "نقطة اختبار", coordinate: GeoMath.destination(from: here, distance: 12_000, bearing: 45))
        preview(dest)
        state("فور اختيار الوجهة")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self else { return }
            state("بعد ٤ ثوانٍ من المعاينة")
            snap("2-preview")
            let direct = CPRouteChoice(summaryVariants: ["خط مباشر"], additionalInformationVariants: [], selectionSummaryVariants: [])
            direct.userInfo = GuidanceMode.direct.rawValue
            self.startFromPreview(destination: dest.coordinate, name: dest.name, choice: direct)
            state("فور الضغط على ابدأ")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                state("بعد ٨ ثوانٍ من بدء الملاحة")
                snap("3-navigating")
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                    state("بعد ٢٣ ثانية من بدء الملاحة")
                    snap("4-navigating-later")
                    log("انتهى الفحص")
                }
            }
        }
    }
}
#endif
