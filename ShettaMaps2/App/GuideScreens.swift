#if DEBUG
import SwiftUI
import CoreLocation
import SwiftData

/// لالتقاط صور دليل الاستخدام آليًا على المحاكي فقط (نسخة التطوير): يفتح شاشة محددة عبر الوسيط -GuideScreen <اسم>.
@MainActor
enum GuideScreens {
    static var requested: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-GuideScreen"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// سجل خطوات اللقطات (يقرؤه خادم البناء).
    static func glog(_ m: String) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("guide.log")
        let line = "\(Date()) \(m)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    static func applyIfRequested(router: AppRouter, mapManager: MapManager) async {
        glog("apply \(requested ?? "-")")
        guard let screen = requested else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let env = AppEnvironment.shared
        let here = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)  // ثابت حتى لا يعتمد على موقع المحاكي الافتراضي
        UserDefaults.standard.set("", forKey: SettingsKeys.landmarkKinds)
        // كل لقطة تبدأ من إعدادات العرض الافتراضية
        let d = UserDefaults.standard
        d.set(UserMarkerStyle.dot.rawValue, forKey: SettingsKeys.userMarkerStyle)
        d.set(AppearanceMode.light.rawValue, forKey: SettingsKeys.appearanceMode)
        d.set(false, forKey: SettingsKeys.showMyTracks)
        d.set(false, forKey: SettingsKeys.showCoverage)
        d.set(false, forKey: SettingsKeys.showRainMap)
        mapManager.layer = .standard
        AppearanceController.shared.update()
        switch screen {
        case "map":
            UserDefaults.standard.set(false, forKey: "showPlaceFilterBar")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            mapManager.send(.focus(here, spanMeters: 40_000))
        case "record":
            mapManager.send(.focus(here, spanMeters: 8_000))
            env.recorder.start(trip: nil)
        case "places":
            seedPlaces(around: here)
            router.selectedSection = .places
        case "summary":
            // ملخص ما بعد التسجيل
            let ctx = env.container.mainContext
            let t = RecordedTrack(name: "مسار 16 ديسمبر")
            t.points = demoTrackPoints(around: here, bearing: 40, legs: 2)
            t.distanceMeters = 12_400
            t.elapsedSeconds = 38 * 60
            t.maxSpeed = 54 / 3.6
            t.endedAt = Date()
            t.isComplete = true
            ctx.insert(t)
            try? ctx.save()
            mapManager.send(.focus(here, spanMeters: 12_000))
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            router.finishedTrack = t
        case "filter":
            UserDefaults.standard.set(true, forKey: "showPlaceFilterBar")
            UserDefaults.standard.set("rawdah,valley", forKey: SettingsKeys.landmarkKinds)
            mapManager.send(.focus(here, spanMeters: 160_000))
        case "corruptstyle":
            // محاكاة تحديث التطبيق: iOS يغيّر مسار مجلد التطبيق فيصير المسار المحفوظ في النمط قديمًا.
            // التشغيل التالي يجب أن يصلحه تلقائيًا وتظهر الخريطة.
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
            let files = (try? FileManager.default.contentsOfDirectory(atPath: dir + "/OfflineMaps")) ?? []
            for f in files where f.hasSuffix("-style.json") {
                let p = dir + "/OfflineMaps/" + f
                if var text = try? String(contentsOfFile: p, encoding: .utf8) {
                    text = text.replacingOccurrences(of: dir, with: "/var/old-container/Library/Application Support")
                    text = text.replacingOccurrences(of: dir.replacingOccurrences(of: "/", with: "\\/"),
                                                     with: "\\/var\\/old-container\\/Library\\/Application Support")
                    try? text.write(toFile: p, atomically: true, encoding: .utf8)
                    glog("corrupted \(f) stillHasPath=\(text.contains(dir))")
                }
            }
        case "resume":
            // تسجيل انقطع (كأن النظام أغلق التطبيق): يظهر سؤال «تكمل على مسارك؟»
            let ctx = env.container.mainContext
            let t = RecordedTrack(name: "طلعة الثمامة")
            t.points = demoTrackPoints(around: here, bearing: 40, legs: 1)
            t.distanceMeters = 5200
            ctx.insert(t)
            try? ctx.save()
            mapManager.send(.focus(here, spanMeters: 12_000))
            env.recorder.recoverUnfinishedTrackIfNeeded()
        case "names":
            // أسماء البر نصًا على الخريطة (جبال طويق والأودية والشعبان غرب الرياض)
            mapManager.send(.focus(.init(latitude: 24.80, longitude: 46.35), spanMeters: 45_000))
        case "sand":
            // نقشة الرمل وأسماء النفود على الخريطة المنزلة (الدهناء والثمامة)
            let rp = RegionPackService.shared
            await rp.loadManifest()
            if let p = rp.manifest?.regions.first(where: { $0.id == "central" }) {
                if !rp.isInstalled(p) { rp.download(p) }
                for _ in 0..<160 where !rp.isInstalled(p) { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                if let t = OfflineMapManager.shared.regionTileset(id: p.id) { OfflineMapManager.shared.selectedTilesetID = t.id }
            }
            mapManager.layer = .offline
            mapManager.send(.focus(.init(latitude: 25.25, longitude: 47.10), spanMeters: 60_000))
        case "pick":
            mapManager.send(.focus(here, spanMeters: 20_000))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            mapManager.pickedCoordinate = GeoMath.destination(from: here, distance: 3_000, bearing: 45)
        case "search":
            router.pendingSearchQuery = "روضة"
            router.mapSheet = .search
        case "coords":
            router.pendingCoordinateText = "24 42.816 ش 46 40.518 ق"
            router.mapSheet = .coordinates
        case "save":
            router.mapSheet = .savePlace(GeoMath.destination(from: here, distance: 2_000, bearing: 80))
        case "offline":
            mapManager.send(.focus(here, spanMeters: 15_000))
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            router.mapSheet = .offlineMaps
        case "trips":
            if env.trips.activeTrip == nil { _ = env.trips.startTrip(name: "طلعة البر", autoRecord: false) }
            router.mapSheet = .trips
        case "tracks":
            router.selectedSection = .tracks
        case "dashboard":
            // مسارات تجريبية موزعة على آخر أسبوعين لعرض لوحة الملخص
            let ctx = env.container.mainContext
            let cal = Calendar.current
            for (daysBack, km, mins) in [(0, 18.4, 52.0), (1, 6.2, 20.0), (3, 42.0, 95.0), (5, 12.5, 35.0), (9, 30.0, 80.0), (12, 22.0, 60.0)] {
                let start = cal.date(byAdding: .day, value: -daysBack, to: Date())!.addingTimeInterval(-3600)
                let t = RecordedTrack(name: "طلعة \(daysBack + 1)", startedAt: start)
                t.points = demoTrackPoints(around: GeoMath.destination(from: here, distance: km * 300, bearing: Double(daysBack) * 40), bearing: 40, legs: 2)
                t.distanceMeters = km * 1000
                t.elapsedSeconds = mins * 60
                t.isComplete = true
                ctx.insert(t)
            }
            try? ctx.save()
            router.selectedSection = .tracks
        case "settings":
            router.selectedSection = .settings
        // لقطات التحقق من الميزات الجديدة
        case "vehicle":
            UserDefaults.standard.set(UserMarkerStyle.suv.rawValue, forKey: SettingsKeys.userMarkerStyle)
            UserDefaults.standard.set(UserMarkerColor.sand.rawValue, forKey: SettingsKeys.userMarkerColor)
            mapManager.send(.focus(here, spanMeters: 1_500))
        case "caravan":
            UserDefaults.standard.set(UserMarkerStyle.caravan.rawValue, forKey: SettingsKeys.userMarkerStyle)
            UserDefaults.standard.set(UserMarkerColor.white.rawValue, forKey: SettingsKeys.userMarkerColor)
            mapManager.send(.focus(here, spanMeters: 1_500))
        case "map3d":
            mapManager.send(.focus(here, spanMeters: 3_000))
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            mapManager.send(.pitch(true))
        case "mytracks":
            seedTracks(around: here)
            UserDefaults.standard.set(true, forKey: SettingsKeys.showMyTracks)
            mapManager.send(.focus(here, spanMeters: 30_000))
        case "tripstops":
            let pts = demoTrackPoints(around: here, bearing: 40, legs: 3)
            router.shownTrack = ShownTrack(name: "طلعة البر", segments: TrackAccumulator.segments(of: pts), stops: TrackStops.stops(from: pts))
            mapManager.send(.fit(pts.map(\.coordinate)))
        case "pintap":
            UserDefaults.standard.set("rawdah", forKey: SettingsKeys.landmarkKinds)
            mapManager.send(.focus(here, spanMeters: 160_000))
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            mapManager.selectedPin = .init(id: "g-demo", title: "روضة خريم", subtitle: "روضة",
                                           coordinate: .init(latitude: 25.3815, longitude: 47.2780), kind: .landmark, symbol: "leaf")
        case "dirt":
            UserDefaults.standard.set(true, forKey: SettingsKeys.showDirtRoads)
            UserDefaults.standard.set(true, forKey: SettingsKeys.showDetectedRoads)
            mapManager.send(.focus(.init(latitude: 25.18, longitude: 46.60), spanMeters: 9_000))
        case "dirtsat":
            mapManager.layer = .hybrid
            UserDefaults.standard.set(true, forKey: SettingsKeys.showDirtRoads)
            mapManager.send(.focus(.init(latitude: 25.18, longitude: 46.60), spanMeters: 9_000))
        case "coverage":
            UserDefaults.standard.set(Carrier.stc.rawValue, forKey: SettingsKeys.coverageCarrier)
            UserDefaults.standard.set(true, forKey: SettingsKeys.showCoverage)
            UserDefaults.standard.set(false, forKey: SettingsKeys.coverageOnlyMine)
            CoverageService.shared.injectDemo(around: here)
            mapManager.send(.focus(here, spanMeters: 9_000))
        case "safetrip":
            router.mapSheet = .safeTrip
        case "following":
            FollowService.shared.injectDemo(around: here)
            mapManager.send(.focus(here, spanMeters: 20_000))
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            router.mapSheet = .following
        case "followmap":
            FollowService.shared.injectDemo(around: here)
            mapManager.send(.focus(here, spanMeters: 20_000))
        case "emergency":
            router.mapSheet = .emergency
        case "regions":
            router.mapSheet = .offlineMaps
        case "regionzoom":
            // تحقق: الخريطة دون إنترنت عند موقع شرق الرياض بتقريب الشوارع
            let rp = RegionPackService.shared
            await rp.loadManifest()
            if let p = rp.manifest?.regions.first(where: { $0.id == "central" }) {
                if !rp.isInstalled(p) { rp.download(p) }
                for _ in 0..<160 where !rp.isInstalled(p) { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                glog("region installed=\(rp.isInstalled(p))")
                if let t = OfflineMapManager.shared.regionTileset(id: p.id) { OfflineMapManager.shared.selectedTilesetID = t.id }
            }
            mapManager.layer = .offline
            glog("style=\(OfflineMapManager.shared.activeStyleURL?.lastPathComponent ?? "nil")")
            mapManager.send(.focus(.init(latitude: 24.679021, longitude: 46.814185), spanMeters: 6_000))
        case "regioninstall":
            // تحقق شامل: تنزيل منطقة جاهزة (الوسطى) وتثبيتها ثم عرضها بالخطوط والرموز المحلية
            let rp = RegionPackService.shared
            await rp.loadManifest()
            if let p = rp.manifest?.regions.first(where: { $0.id == "central" }) {
                if !rp.isInstalled(p) { rp.download(p) }
                for _ in 0..<160 where !rp.isInstalled(p) { try? await Task.sleep(nanoseconds: 1_000_000_000) }
                if let t = OfflineMapManager.shared.regionTileset(id: p.id) { OfflineMapManager.shared.selectedTilesetID = t.id }
            }
            mapManager.layer = .offline
            mapManager.send(.focus(here, spanMeters: 12_000))
        case "towns":
            UserDefaults.standard.set("town,service", forKey: SettingsKeys.landmarkKinds)
            mapManager.send(.focus(.init(latitude: 25.45, longitude: 45.9), spanMeters: 60_000))
        case "rain":
            UserDefaults.standard.set(true, forKey: SettingsKeys.showRainMap)
            UserDefaults.standard.set(false, forKey: RainNowService.modeKey)
            mapManager.layer = .hybrid
            mapManager.send(.focus(.init(latitude: 22.5, longitude: 44.0), spanMeters: 1_800_000))
        case "weather":
            await WeatherService.shared.refresh(at: here, force: true)
            router.mapSheet = .weather
        case "convoy":
            let members = FollowService.shared.injectDemoConvoy(around: here)
            SafeTripManager.shared.injectDemoConvoy(watchers: members)
            router.mapSheet = .convoy
        case "elevation":
            seedTracks(around: here)
            router.selectedSection = .tracks
        case "nightsky":
            await WeatherService.shared.refresh(at: here, force: true)
            router.mapSheet = .weather
        case "proximity":
            UserDefaults.standard.set(true, forKey: ProximityAlerts.savedKey)
            UserDefaults.standard.set(true, forKey: ProximityAlerts.waterKey)
            router.selectedSection = .settings
        case "reserves":
            await ReserveService.shared.refresh(force: true)
            UserDefaults.standard.set(true, forKey: SettingsKeys.showReserves)
            mapManager.layer = .hybrid
            mapManager.send(.focus(.init(latitude: 25.9, longitude: 46.6), spanMeters: 260_000))
        case "reserveinfo":
            await ReserveService.shared.refresh(force: true)
            if let r = ReserveService.shared.reserves.first(where: { $0.name.contains("الإمام عبدالعزيز بن محمد") })
                ?? ReserveService.shared.reserves.first {
                mapManager.send(.focus(r.labelPoint, spanMeters: 120_000))
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                router.mapSheet = .reserve(r.id)
            }
        case "routepreview", "roadnav", "offroad":
            glog("start \(screen)")
            await RouteGraphStore.shared.installForGuide("central")
            glog("graph installed=\(RouteGraphStore.shared.isInstalled("central"))")
            mapManager.layer = .standard
            // «offroad»: نقطة في البر غرب الرياض (جبال طويق) لا يصلها طريق
            let dest = screen == "offroad"
                ? Waypoint(name: "نقطة في البر", coordinate: .init(latitude: 24.6050, longitude: 46.3200))
                : Waypoint(name: "مهرجان الجنادرية", coordinate: .init(latitude: 24.7840, longitude: 46.8020))
            if screen == "routepreview" || screen == "offroad" {
                env.navigation.stop()  // لا ملاحة مستعادة من لقطة سابقة
                env.navigation.previewRoutes(to: dest)
            } else {
                do {
                    let routes = try await RoadRoutingService.routes(from: here, to: dest.coordinate)
                    glog("routes \(routes.count) first=\(Int(routes[0].distance))m steps=\(routes[0].steps.count)")
                    env.navigation.start(NavigationPlan(origin: Waypoint(name: "موقعي", coordinate: here), waypoints: [],
                                                        destination: dest, mode: .road), presetRoute: routes[0])
                    glog("navigating=\(env.navigation.snapshot.isNavigating) road=\(env.navigation.snapshot.roadRoute != nil)")
                    mapManager.send(.followCourse)
                    for t in [2, 6, 12, 20] {
                        try? await Task.sleep(nanoseconds: UInt64(t) * 1_000_000_000 / 2)
                        let s = env.navigation.snapshot
                        glog("t+\(t) status=\(s.status) nav=\(s.isNavigating) road=\(s.roadRoute != nil) step=\(s.roadStepIndex) loc=\(env.location.location.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" } ?? "nil") instr=\(s.instruction)")
                    }
                } catch { glog("route error \(error)") }
            }
        case "qibla":
            mapManager.showQibla = true
            mapManager.send(.focus(here, spanMeters: 6_000))
        case "night":
            UserDefaults.standard.set(AppearanceMode.dark.rawValue, forKey: SettingsKeys.appearanceMode)
            AppearanceController.shared.update()
            mapManager.send(.focus(here, spanMeters: 20_000))
        default:
            break
        }
    }

    /// نقاط مسار تجريبي بعدة مقاطع (وقفات) لعرض علامات البداية والنهاية والوقفات.
    static func demoTrackPoints(around c: CLLocationCoordinate2D, bearing: Double, legs: Int) -> [TrackPoint] {
        var pts: [TrackPoint] = []
        var p = c
        var t = Date().addingTimeInterval(-4 * 3600)
        for seg in 0..<legs {
            for i in 0..<40 {
                p = GeoMath.destination(from: p, distance: 120, bearing: bearing + Double(seg) * 35 + sin(Double(i) / 5) * 12)
                let n = Double(seg * 40 + i)
                pts.append(TrackPoint(lat: p.latitude, lon: p.longitude, alt: 640 + 35 * sin(n / 9) + n * 0.6, time: t, speed: 8, hAcc: 5, segment: seg))
                t = t.addingTimeInterval(15)
            }
            t = t.addingTimeInterval(25 * 60)
            p = GeoMath.destination(from: p, distance: 60, bearing: 90)
        }
        return pts
    }

    private static func seedTracks(around c: CLLocationCoordinate2D) {
        let ctx = AppEnvironment.shared.container.mainContext
        guard ((try? ctx.fetchCount(FetchDescriptor<RecordedTrack>())) ?? 0) == 0 else { return }
        for (i, b) in [20.0, 140.0, 250.0].enumerated() {
            let start = GeoMath.destination(from: c, distance: 2_000 + Double(i) * 1_500, bearing: b)
            let pts = demoTrackPoints(around: start, bearing: b, legs: 2)
            let t = RecordedTrack(name: "مسار \(i + 1)", startedAt: pts.first?.time ?? Date())
            t.points = pts
            t.isComplete = true
            ctx.insert(t)
        }
        try? ctx.save()
    }

    private static func seedPlaces(around c: CLLocationCoordinate2D) {
        let ctx = AppEnvironment.shared.container.mainContext
        guard ((try? ctx.fetchCount(FetchDescriptor<SavedPlace>())) ?? 0) == 0 else { return }
        for (name, d, b, fav, pub) in [("المخيم", 9_000.0, 60.0, true, false), ("نقطة التزود", 4_200.0, 200.0, false, false),
                                       ("روضة الربيع", 15_000.0, 300.0, true, true), ("الاستراحة", 12_000.0, 120.0, false, false)] {
            let p = SavedPlace(name: name, coordinate: GeoMath.destination(from: c, distance: d, bearing: b))
            p.isFavorite = fav
            p.isPublic = pub
            ctx.insert(p)
        }
        try? ctx.save()
    }
}
#endif
