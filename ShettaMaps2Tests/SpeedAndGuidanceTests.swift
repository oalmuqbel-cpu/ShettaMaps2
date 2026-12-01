import XCTest
import CoreLocation
import MapKit
@testable import ShettaMaps2

/// اختبارات منطق السرعة والإرشاد المستخدم في الهاتف وCarPlay.
final class OverspeedMonitorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

    func testNoAlertWithoutLimitData() {
        var m = OverspeedMonitor()
        for i in 0..<10 { XCTAssertNil(m.update(limit: nil, speedKmh: 180, at: at(Double(i)))) }
        XCTAssertFalse(m.isOver)
    }

    func testMarginControlsAlertTimingOnly() {
        var m = OverspeedMonitor(margin: 10)
        // ١٠٨ على طريق حده ١٠٠ وهامش ١٠: لا تنبيه
        for i in 0..<5 { XCTAssertNil(m.update(limit: 100, speedKmh: 108, at: at(Double(i)))) }
        XCTAssertFalse(m.isOver)
        // ١١٢ لمدة ثانيتين: تنبيه بالحد النظامي نفسه (١٠٠) وليس بالحد + الهامش
        XCTAssertNil(m.update(limit: 100, speedKmh: 112, at: at(10)))
        XCTAssertNil(m.update(limit: 100, speedKmh: 112, at: at(11)))
        XCTAssertEqual(m.update(limit: 100, speedKmh: 112, at: at(12)), .alert(limit: 100))
        XCTAssertTrue(m.isOver)
    }

    func testShortSpikeDoesNotAlert() {
        var m = OverspeedMonitor(margin: 5)
        XCTAssertNil(m.update(limit: 80, speedKmh: 95, at: at(0)))
        XCTAssertNil(m.update(limit: 80, speedKmh: 95, at: at(1)))
        XCTAssertNil(m.update(limit: 80, speedKmh: 70, at: at(1.5)))
        XCTAssertNil(m.update(limit: 80, speedKmh: 95, at: at(2.5)))
        XCTAssertFalse(m.isOver)
    }

    func testSingleAlertPerEpisodeAndNoRepeatWhileOscillating() {
        var m = OverspeedMonitor(margin: 5, sustain: 2, cooldown: 30)
        var alerts = 0
        // يتذبذب حول عتبة التنبيه دون النزول تحت الحد النظامي لمدة دقيقة
        for i in 0..<60 {
            let v: Double = i % 4 < 2 ? 130 : 123   // الحد ١٢٠: فوق العتبة ثم بين الحد والعتبة
            if m.update(limit: 120, speedKmh: v, at: at(Double(i))) != nil { alerts += 1 }
        }
        XCTAssertLessThanOrEqual(alerts, 1)
    }

    func testCooldownAfterEpisodeEnds() {
        var m = OverspeedMonitor(margin: 0, sustain: 2, cooldown: 30)
        XCTAssertNil(m.update(limit: 100, speedKmh: 110, at: at(0)))
        XCTAssertEqual(m.update(limit: 100, speedKmh: 110, at: at(2)), .alert(limit: 100))
        XCTAssertNil(m.update(limit: 100, speedKmh: 90, at: at(5)))     // انتهى التجاوز
        XCTAssertNil(m.update(limit: 100, speedKmh: 110, at: at(10)))
        XCTAssertNil(m.update(limit: 100, speedKmh: 110, at: at(12)))   // داخل المهلة: بلا تكرار
        XCTAssertNil(m.update(limit: 100, speedKmh: 90, at: at(15)))
        XCTAssertNil(m.update(limit: 100, speedKmh: 110, at: at(40)))
        XCTAssertEqual(m.update(limit: 100, speedKmh: 110, at: at(42)), .alert(limit: 100))   // بعد المهلة
    }

    /// الانتقال بين طرق بحدود مختلفة.
    func testEnteringLowerLimitRoadWhileOverAlertsOnceForNewLimit() {
        var m = OverspeedMonitor(margin: 5)
        XCTAssertNil(m.update(limit: 120, speedKmh: 130, at: at(0)))
        XCTAssertEqual(m.update(limit: 120, speedKmh: 130, at: at(2)), .alert(limit: 120))
        // دخول طريق حده ٨٠ بنفس السرعة: تنبيه فوري واحد للحد الجديد
        XCTAssertEqual(m.update(limit: 80, speedKmh: 128, at: at(3)), .alert(limit: 80))
        XCTAssertNil(m.update(limit: 80, speedKmh: 128, at: at(4)))
        XCTAssertNil(m.update(limit: 80, speedKmh: 128, at: at(10)))
    }

    func testEnteringHigherLimitRoadClearsOverState() {
        var m = OverspeedMonitor(margin: 5)
        _ = m.update(limit: 80, speedKmh: 100, at: at(0))
        XCTAssertEqual(m.update(limit: 80, speedKmh: 100, at: at(2)), .alert(limit: 80))
        XCTAssertNil(m.update(limit: 120, speedKmh: 100, at: at(3)))
        XCTAssertFalse(m.isOver)
    }

    /// فقد GPS: لا تجاوز معروض، ولا تنبيه مكرر عند عودة الإشارة لنفس التجاوز.
    func testGPSLossClearsDisplayWithoutRepeatingAlert() {
        var m = OverspeedMonitor(margin: 5)
        _ = m.update(limit: 100, speedKmh: 120, at: at(0))
        XCTAssertEqual(m.update(limit: 100, speedKmh: 120, at: at(2)), .alert(limit: 100))
        XCTAssertNil(m.update(limit: 100, speedKmh: nil, at: at(3)))
        XCTAssertFalse(m.isOver)
        XCTAssertNil(m.update(limit: 100, speedKmh: 120, at: at(8)))
        XCTAssertNil(m.update(limit: 100, speedKmh: 120, at: at(10)))
        XCTAssertTrue(m.isOver)
    }

    func testMarginOptionsAndText() {
        XCTAssertEqual(SpeedAlertSettings.marginOptions, [0, 5, 10, 15, 20])
        XCTAssertTrue(SpeedAlertSettings.marginText(10).contains("10"))
    }
}

final class SpeedLimitMatcherTests: XCTestCase {
    // طريق يتجه شرقًا عند خط عرض ٢٥
    private let east = [CLLocationCoordinate2D(latitude: 25, longitude: 46.0), CLLocationCoordinate2D(latitude: 25, longitude: 46.01)]
    // طريق يتجه شمالًا يتقاطع معه
    private let north = [CLLocationCoordinate2D(latitude: 24.995, longitude: 46.005), CLLocationCoordinate2D(latitude: 25.005, longitude: 46.005)]
    private let here = CLLocationCoordinate2D(latitude: 25.00005, longitude: 46.005)

    func testDirectionSelectsForwardOrBackwardLimit() {
        let road = SpeedLimitMatcher.Road(forward: 120, backward: 100, oneway: false, name: "طريق", points: east)
        XCTAssertEqual(SpeedLimitMatcher.best(at: here, course: 90, roads: [road])?.limit, 120)
        XCTAssertEqual(SpeedLimitMatcher.best(at: here, course: 270, roads: [road])?.limit, 100)
    }

    func testOnewayAgainstDirectionIsIgnored() {
        let road = SpeedLimitMatcher.Road(forward: 120, backward: 120, oneway: true, name: nil, points: east)
        XCTAssertNil(SpeedLimitMatcher.best(at: here, course: 270, roads: [road]))
    }

    func testCrossingRoadIsNotMatchedAtIntersection() {
        let main = SpeedLimitMatcher.Road(forward: 120, backward: 120, oneway: false, name: "رئيسي", points: east)
        let cross = SpeedLimitMatcher.Road(forward: 60, backward: 60, oneway: false, name: "فرعي", points: north)
        // عند التقاطع ونحن نتجه شرقًا: حد الطريق الرئيسي وليس الفرعي
        let r = SpeedLimitMatcher.best(at: CLLocationCoordinate2D(latitude: 25, longitude: 46.005), course: 88, roads: [cross, main])
        XCTAssertEqual(r?.limit, 120)
        XCTAssertEqual(r?.name, "رئيسي")
    }

    func testTooFarFromRoadMeansUnknown() {
        let road = SpeedLimitMatcher.Road(forward: 80, backward: 80, oneway: false, name: nil, points: east)
        let far = CLLocationCoordinate2D(latitude: 25.001, longitude: 46.005)   // ~١١٠ م
        XCTAssertNil(SpeedLimitMatcher.best(at: far, course: 90, roads: [road]))
    }

    func testMissingLimitValueIsNotGuessed() {
        let road = SpeedLimitMatcher.Road(forward: 0, backward: 0, oneway: false, name: nil, points: east)
        XCTAssertNil(SpeedLimitMatcher.best(at: here, course: 90, roads: [road]))
    }
}

final class LiveSpeedTests: XCTestCase {
    func testStaleOrInaccurateSpeedIsNotLive() {
        let now = Date()
        let fresh = CLLocation(coordinate: .init(latitude: 25, longitude: 46), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                               course: 90, courseAccuracy: 5, speed: 25, speedAccuracy: 1, timestamp: now)
        XCTAssertEqual(LiveSpeed.kmh(fresh, now: now) ?? 0, 90, accuracy: 0.01)
        let old = CLLocation(coordinate: .init(latitude: 25, longitude: 46), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                             course: 90, courseAccuracy: 5, speed: 25, speedAccuracy: 1, timestamp: now.addingTimeInterval(-10))
        XCTAssertNil(LiveSpeed.kmh(old, now: now))
        let noisy = CLLocation(coordinate: .init(latitude: 25, longitude: 46), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                               course: 90, courseAccuracy: 5, speed: 25, speedAccuracy: 9, timestamp: now)
        XCTAssertNil(LiveSpeed.kmh(noisy, now: now))
        XCTAssertNil(LiveSpeed.kmh(nil, now: now))
    }

    private func fix(_ c: CLLocationCoordinate2D, speed: Double, acc: Double = 1, at t: Date) -> CLLocation {
        CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                   course: 90, courseAccuracy: 5, speed: speed, speedAccuracy: acc, timestamp: t)
    }

    func testStandingStillShowsZero() {
        let now = Date()
        let here = CLLocationCoordinate2D(latitude: 24.7, longitude: 46.8)
        // سرعة ضمن خطأ القياس
        XCTAssertEqual(LiveSpeed.kmh(fix(here, speed: 1.5, acc: 2, at: now), now: now), 0)
        // قراءة 8 كم/س لكن الموقع لم يتحرك خلال 4 ثوانٍ
        let past = [fix(GeoMath.destination(from: here, distance: 2, bearing: 0), speed: 2, at: now.addingTimeInterval(-4))]
        XCTAssertEqual(LiveSpeed.kmh(fix(here, speed: 2.2, at: now), now: now, recent: past), 0)
        // يتحرك فعلًا 10 م/ث
        let moving = [fix(GeoMath.destination(from: here, distance: 40, bearing: 180), speed: 10, at: now.addingTimeInterval(-4))]
        XCTAssertEqual(LiveSpeed.kmh(fix(here, speed: 10, at: now), now: now, recent: moving) ?? 0, 36, accuracy: 0.01)
        // سرعة عالية لا تُصفَّر حتى لو كانت القراءات السابقة قريبة
        XCTAssertEqual(LiveSpeed.kmh(fix(here, speed: 20, at: now), now: now, recent: past) ?? 0, 72, accuracy: 0.01)
    }

    func testLimitStateNotes() {
        XCTAssertEqual(SpeedLimitState.known(80).limit, 80)
        XCTAssertNil(SpeedLimitState.noData.limit)
        XCTAssertNotNil(SpeedLimitState.noData.note)
        XCTAssertNotNil(SpeedLimitState.weakSignal.note)
        XCTAssertNil(SpeedLimitState.known(80).note)
    }
}

final class GuidanceTests: XCTestCase {
    private let a = CLLocationCoordinate2D(latitude: 25, longitude: 46)

    func testArabicDistancePhrases() {
        XCTAssertEqual(VoicePhrases.distance(800), "800 متر")
        XCTAssertEqual(VoicePhrases.distance(1000), "كيلومتر")
        XCTAssertEqual(VoicePhrases.distance(1500), "كيلومتر ونصف")
        XCTAssertEqual(VoicePhrases.distance(2000), "كيلومترين")
        XCTAssertEqual(VoicePhrases.distance(3000), "3 كيلومترات")
        XCTAssertEqual(VoicePhrases.distance(25_000), "25 كيلومتر")
    }

    private func snapshot(revision: Int, distance: Double, status: NavigationStatus = .active) -> NavigationSnapshot {
        var s = NavigationSnapshot()
        let dest = Waypoint(name: "روضة خريم", coordinate: .init(latitude: 25.4, longitude: 47.3))
        s.status = status
        s.plan = NavigationPlan(origin: nil, waypoints: [], destination: dest)
        s.planRevision = revision
        s.progress = NavigationProgress(targetIndex: 0, target: dest, distanceToTarget: distance, bearingToTarget: 45,
                                        remainingDistance: distance, relativeBearing: 0, estimatedSeconds: nil, isFinalTarget: true)
        return s
    }

    func testPlannerAnnouncesStartThresholdsAndArrivalOnce() {
        var p = VoiceGuidancePlanner()
        let start = p.phrases(for: snapshot(revision: 1, distance: 12_000), here: a)
        XCTAssertEqual(start.count, 1)
        XCTAssertTrue(start[0].hasPrefix("بدأت الملاحة"))
        XCTAssertTrue(p.phrases(for: snapshot(revision: 1, distance: 11_000), here: a).isEmpty)
        XCTAssertEqual(p.phrases(for: snapshot(revision: 1, distance: 4_900), here: a).count, 1)
        XCTAssertTrue(p.phrases(for: snapshot(revision: 1, distance: 4_800), here: a).isEmpty)   // لا تكرار
        XCTAssertEqual(p.phrases(for: snapshot(revision: 1, distance: 950), here: a).count, 1)
        XCTAssertEqual(p.phrases(for: snapshot(revision: 1, distance: 180), here: a).count, 1)
        let arrived = p.phrases(for: snapshot(revision: 1, distance: 20, status: .arrived), here: a)
        XCTAssertEqual(arrived, [VoicePhrases.arrived("روضة خريم")])
        XCTAssertTrue(p.phrases(for: snapshot(revision: 1, distance: 15, status: .arrived), here: a).isEmpty)
    }

    func testRemainingRoadDistanceUsesRouteNotStraightLine() {
        let s1 = RoadStep(instruction: "انعطف يمينًا", distance: 1000, endCoordinate: .init(latitude: 25.009, longitude: 46))
        let s2 = RoadStep(instruction: "استمر", distance: 3000, endCoordinate: .init(latitude: 25.009, longitude: 46.03))
        let route = RoadRoute(coordinates: [], steps: [s1, s2], distance: 4000, expectedTravelTime: 240)
        let d = SharedNavigationState.remainingRoadDistance(route: route, stepIndex: 0, at: a)
        XCTAssertEqual(d, GeoMath.distance(a, s1.endCoordinate) + 3000, accuracy: 1)
        XCTAssertEqual(SharedNavigationState.remainingRoadDistance(route: route, stepIndex: 5, at: a), 0)
    }

    func testRecentDestinationsDedupeAndCap() {
        let d = UserDefaults(suiteName: "test-recents-\(UUID().uuidString)")!
        RecentDestinations.record(Waypoint(name: "أ", coordinate: a), d)
        RecentDestinations.record(Waypoint(name: "أ مكرر", coordinate: .init(latitude: 25.0002, longitude: 46)), d)  // ~٢٢ م
        XCTAssertEqual(RecentDestinations.load(d).map(\.name), ["أ مكرر"])
        for i in 0..<12 { RecentDestinations.record(Waypoint(name: "\(i)", coordinate: .init(latitude: 20 + Double(i), longitude: 46)), d) }
        XCTAssertEqual(RecentDestinations.load(d).count, RecentDestinations.maxCount)
        XCTAssertEqual(RecentDestinations.load(d).first?.name, "11")
    }
}

final class NafudTests: XCTestCase {
    func testMajorSandNames() {
        XCTAssertTrue(SearchService.isMajorSand("نفود الثويرات"))
        XCTAssertTrue(SearchService.isMajorSand("الدهناء"))
        XCTAssertTrue(SearchService.isMajorSand("عروق بني معارض"))
        XCTAssertFalse(SearchService.isMajorSand("طعس ام عنيقر"))
        XCTAssertFalse(SearchService.isMajorSand("جبل طويق"))
    }

    func testBundledGazetteerHasNafud() throws {
        let url = try XCTUnwrap(Bundle(for: SearchService.self).url(forResource: "gazetteer", withExtension: "geojson")
            ?? Bundle.main.url(forResource: "gazetteer", withExtension: "geojson"))
        let entries = try SearchService.parseGeoJSON(Data(contentsOf: url))
        let nafud = entries.filter { $0.kind == .nafud }
        XCTAssertGreaterThan(nafud.count, 2500)
        XCTAssertTrue(nafud.contains { $0.name == "نفود الثويرات" })
        XCTAssertTrue(nafud.contains { $0.name == "الدهناء" })
    }
}

final class ColdWaterTests: XCTestCase {
    func testColdWaterKindAndSourceLinkParse() throws {
        let json = """
        {"type":"FeatureCollection","sourceURL":"https://maps.app.goo.gl/PSo5R6xbqBdGNV5j9","features":[
          {"type":"Feature","geometry":{"type":"Point","coordinates":[46.1,24.2]},
           "properties":{"id":"mared-1","name":"ماء بارد","kind":"coldWater","source":"مارد ماء"}}]}
        """
        let e = try SearchService.parseGeoJSON(Data(json.utf8))
        XCTAssertEqual(e.first?.kind, .coldWater)
        XCTAssertEqual(e.first?.url, "https://maps.app.goo.gl/PSo5R6xbqBdGNV5j9")
        XCTAssertEqual(PlaceKind.coldWater.title, "ماء بارد")
        // الماء البارد داخل «مياه وآبار» في الفلتر (لا زر مستقل)
        XCTAssertFalse(PlaceKind.mapKinds.contains(.coldWater))
        XCTAssertTrue(PlaceKind.expand([.water]).contains(.coldWater))
    }
}

final class WaterSubTests: XCTestCase {
    private func e(_ name: String, _ kind: PlaceKind) -> GazetteerEntry {
        GazetteerEntry(id: name, name: name, altNames: [], kind: kind, lat: 24, lon: 46, region: nil, source: "t")
    }
    func testWaterSubClassification() {
        XCTAssertEqual(WaterSub.of(e("ماء بارد", .coldWater)), .cold)
        XCTAssertEqual(WaterSub.of(e("بئر الحماد", .water)), .well)
        XCTAssertEqual(WaterSub.of(e("قليب العشار", .water)), .well)
        XCTAssertEqual(WaterSub.of(e("عين ماء", .water)), .spring)
        XCTAssertEqual(WaterSub.of(e("نقطة تعبئة ماء", .water)), .filling)
        XCTAssertEqual(WaterSub.of(e("ماء شرب", .water)), .filling)
        XCTAssertEqual(WaterSub.of(e("الخفس", .water)), .other)
        XCTAssertEqual(WaterSub.of(e("قلبان الشيحية", .water)), .well)
        XCTAssertEqual(WaterSub.of(e("عد الحسو", .water)), .well)
        XCTAssertNil(WaterSub.of(e("جبل طويق", .mountain)))
        XCTAssertEqual(PlaceKind.expand([.water]), [.water, .coldWater])
        XCTAssertEqual(WaterSub.decode(WaterSub.encode([.cold, .well])), [.cold, .well])
    }
}

final class TrackPartsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func pt(_ i: Int, _ minutes: Double, seg: Int = 0) -> TrackPoint {
        TrackPoint(lat: 25 + Double(i) * 0.001, lon: 46, time: t0.addingTimeInterval(minutes * 60), segment: seg)
    }

    /// مسار فيه وقفة تلقائية (مقطع جديد) ووقفة طويلة لم تُوقف التسجيل (فجوة زمنية).
    private var sample: [TrackPoint] {
        [pt(0, 0), pt(1, 1), pt(2, 2),                 // جزء ١
         pt(3, 20, seg: 1), pt(4, 21, seg: 1),         // جزء ٢ بعد إيقاف تلقائي
         pt(5, 40, seg: 1), pt(6, 41, seg: 1)]         // جزء ٣ بعد فجوة ١٩ دقيقة
    }

    func testSplitsAtAutoPauseAndLongGaps() {
        let n = TrackParts.normalized(sample, stopThreshold: 15 * 60)
        let parts = TrackParts.parts(n)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts.map(\.index), [1, 2, 3])
        XCTAssertEqual(parts[0].stopAfter ?? 0, 18 * 60, accuracy: 1)
        XCTAssertNil(parts[2].stopAfter)
        XCTAssertGreaterThan(parts[0].distance, 200)
    }

    func testShortGapDoesNotSplit() {
        let n = TrackParts.normalized(sample, stopThreshold: 30 * 60)
        XCTAssertEqual(TrackParts.parts(n).count, 2)
    }

    func testDeletingOnePartLeavesOthersAndAGap() {
        let n = TrackParts.normalized(sample, stopThreshold: 15 * 60)
        let parts = TrackParts.parts(n)
        let after = TrackParts.removing(parts[1], from: n)
        let remaining = TrackParts.parts(after)
        XCTAssertEqual(remaining.count, 2)
        // المفاتيح ثابتة: الجزء الأول والثالث كما هما
        XCTAssertEqual(remaining.map(\.key), [parts[0].key, parts[2].key])
        // لا يُوصل الجزء الأول بالثالث: مقطعان منفصلان
        XCTAssertEqual(TrackAccumulator.segments(of: after).count, 2)
    }
}

final class PanTranslationTrackerTests: XCTestCase {
    /// سحب ثابت لليسار ٣٠٠ نقطة/ث، تحديث كل ٠٫٠٥ ث (١٥ نقطة لكل تحديث).
    private func run(cumulative: Bool, velocity: CGPoint = CGPoint(x: -300, y: 0)) -> CGFloat {
        var tr = PanTranslationTracker()
        var prev = CGPoint.zero, total: CGFloat = 0
        for i in 1...20 {
            let t = cumulative ? CGPoint(x: -15 * CGFloat(i), y: 0) : CGPoint(x: -15, y: 0)
            total += tr.step(translation: t, previous: prev, velocity: velocity, dt: i == 1 ? nil : 0.05).x
            prev = t
        }
        return total
    }

    func testCumulativeFollowsFinger() {
        XCTAssertEqual(run(cumulative: true), -300, accuracy: 1)
    }

    func testDeltaUpdatesDetectedAndFollowFinger() {
        // دون الاكتشاف كانت الخريطة تتحرك ١٥ نقطة فقط ثم تقف
        XCTAssertLessThan(run(cumulative: false), -250)
    }

    func testRightAndDownWorkToo() {
        var tr = PanTranslationTracker()
        var prev = CGPoint.zero, sum = CGPoint.zero
        for i in 1...10 {
            let t = CGPoint(x: 10 * CGFloat(i), y: 20 * CGFloat(i))
            let d = tr.step(translation: t, previous: prev, velocity: CGPoint(x: 200, y: 400), dt: 0.05)
            sum.x += d.x; sum.y += d.y; prev = t
        }
        XCTAssertEqual(sum.x, 100, accuracy: 1)
        XCTAssertEqual(sum.y, 200, accuracy: 1)
    }

    func testNoVelocityKeepsDocumentedCumulativeBehaviour() {
        XCTAssertEqual(run(cumulative: true, velocity: .zero), -300, accuracy: 1)
    }
}

final class CoordinateBarTests: XCTestCase {
    func testFormatIsShortLatinAndOrdered() {
        let t = CarPlayCoordinateBar.text(CLLocationCoordinate2D(latitude: 24.7136123, longitude: 46.6752957))
        XCTAssertEqual(t, "24.71361, 46.67530")
    }
}

final class RainNowTests: XCTestCase {
    func testLatestTimeFromCapabilities() {
        let xml = #"<Dimension name="time" default="2026-11-19T05:30:00Z" units="ISO8601" nearestValue="1">2022-12-09T08:00:00.000Z/2026-11-19T05:30:00.000Z/PT15M</Dimension>"#
        let d = RainNowService.latestTime(inCapabilities: xml)
        XCTAssertEqual(d, ISO8601DateFormatter().date(from: "2026-11-19T05:30:00Z"))
    }

    func testPaletteIntensityOrdering() {
        XCTAssertLessThan(RainNowService.intensity(r: 255, g: 255, b: 204), 1)
        XCTAssertEqual(RainScale.level(RainNowService.intensity(r: 126, g: 204, b: 186)), 2)
        XCTAssertEqual(RainScale.level(RainNowService.intensity(r: 12, g: 44, b: 133)), 4)
    }

    func testBoxClampedToRegionAndPixelsBounded() {
        let b = RainNowService.requestBox(sw: .init(latitude: 5, longitude: 20), ne: .init(latitude: 40, longitude: 70))
        XCTAssertEqual(b.0, 10); XCTAssertEqual(b.1, 32); XCTAssertEqual(b.2, 36); XCTAssertEqual(b.3, 62)
        let (w, h) = RainNowService.pixels(for: b)
        XCTAssertLessThanOrEqual(max(w, h), 401)
    }

    func testImageToCellsMergesRuns() {
        // صورة ٤×٢: الصف العلوي ثلاث نقاط بنفس اللون، والسفلي فارغ
        let w = 4, h = 2
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for x in 0..<3 { let i = x * 4; px[i] = 32; px[i + 1] = 120; px[i + 2] = 180; px[i + 3] = 255 }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let img = ctx.makeImage()!
        let cells = RainNowService.cells(from: img, box: (20, 40, 22, 44))
        XCTAssertEqual(cells.count, 1)
        XCTAssertEqual(cells[0].lat, 21.5, accuracy: 0.001)      // الصف العلوي = الشمال
        XCTAssertEqual(cells[0].width ?? 0, 3, accuracy: 0.001)  // ثلاث نقاط بعرض درجة
        XCTAssertEqual(RainScale.level(cells[0].hourly[0]), 4)
    }
}

final class RainForecastTests: XCTestCase {
    func testParseFramesShapesAndHoles() throws {
        let json = """
        {"source":"NOAA GFS 0.25°","run":1763510400,"frames":[
          {"t":1763517600,"max":3.2,"levels":[
            {"l":1,"p":[[[[46,24],[47,24],[47,25],[46,25],[46,24]],[[46.4,24.4],[46.6,24.4],[46.6,24.6],[46.4,24.4]]]]},
            {"l":2,"p":[[[[46.2,24.2],[46.5,24.2],[46.5,24.5],[46.2,24.2]]]]}]},
          {"t":1763514000,"max":0,"levels":[]}]}
        """
        let r = try RainForecastService.parse(Data(json.utf8))
        XCTAssertEqual(r.frames.count, 2)
        XCTAssertEqual(r.frames[0].time.timeIntervalSince1970, 1763514000)   // مرتبة زمنيًا
        let shapes = r.frames[1].shapes
        XCTAssertEqual(shapes.count, 2)
        XCTAssertEqual(shapes[0].level, 1)
        XCTAssertEqual(shapes[0].rings.count, 2)                              // حد خارجي وثقب
        XCTAssertEqual(shapes[0].rings[0][1].longitude, 47)                   // [lon, lat]
        XCTAssertEqual(shapes[0].polygon.interiorPolygons?.count, 1)
        XCTAssertNotEqual(shapes[0].id, shapes[1].id)
    }
}

final class WeatherDaysTests: XCTestCase {
    func testDailyForecastParsed() {
        let now = Date().timeIntervalSince1970
        let day = (now / 86_400).rounded(.down) * 86_400
        let json: [String: Any] = [
            "current": ["time": now, "temperature_2m": 25, "wind_speed_10m": 10, "wind_direction_10m": 0, "weather_code": 0],
            "hourly": ["time": [now, now + 3600], "temperature_2m": [25, 26], "weather_code": [0, 1]],
            "daily": ["time": [day, day + 86_400], "weather_code": [0, 61], "temperature_2m_max": [29, 30],
                      "temperature_2m_min": [15, 16], "precipitation_sum": [0, 4.2], "precipitation_probability_max": [0, 70],
                      "wind_speed_10m_max": [18, 35], "wind_gusts_10m_max": [30, 55], "wind_direction_10m_dominant": [350, 200]]
        ]
        let r = WeatherService.parse(json, at: .init(latitude: 24.7, longitude: 46.7))
        XCTAssertEqual(r?.days.count, 2)
        XCTAssertEqual(r?.days[1].tempMax, 30)
        XCTAssertEqual(r?.days[1].precipitationProbability, 70)
        XCTAssertEqual(r?.days[1].weatherCode, 61)
        XCTAssertEqual(r?.allHours.count, 2)
        XCTAssertEqual(WeatherService.forecastDays, 14)
    }
}

final class QiblaTests: XCTestCase {
    func testQiblaFromRiyadhPointsWestSouthWest() {
        // القبلة من الرياض قرابة 244° (غرب جنوب غرب) والمسافة قرابة ٧٩٠ كم
        let riyadh = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)
        XCTAssertEqual(Qibla.bearing(from: riyadh), 244, accuracy: 2)
        XCTAssertEqual(Qibla.distance(from: riyadh) / 1000, 790, accuracy: 10)
    }

    func testQiblaFromMadinahPointsSouth() {
        let madinah = CLLocationCoordinate2D(latitude: 24.4672, longitude: 39.6111)
        XCTAssertEqual(Qibla.bearing(from: madinah), 176, accuracy: 3)
    }
}

final class DeclutterTests: XCTestCase {
    func testNearbyPinsCollapseFarOnesStay() {
        let r = MKCoordinateRegion(center: .init(latitude: 24.7, longitude: 46.7),
                                   span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.14))
        func pin(_ id: String, _ la: Double, _ lo: Double) -> MapOverlaySet.Pin {
            .init(id: id, title: id, subtitle: nil, coordinate: .init(latitude: la, longitude: lo), kind: .landmark, symbol: nil)
        }
        let pins = [pin("a", 24.700, 46.700), pin("b", 24.7001, 46.7001), pin("c", 24.75, 46.75)]
        let out = MapScreen.declutter(pins, region: r)
        XCTAssertEqual(out.map(\.id), ["a", "c"])   // الأول (الأهم) يبقى، والملاصق له يختفي
    }
}

final class StoredZipTests: XCTestCase {
    /// ملف zip مخزّن بلا ضغط فيه ملف واحد داخل مجلد.
    func testExtractStoredEntry() throws {
        var z = Data()
        func u16(_ v: Int) { z.append(UInt8(v & 0xff)); z.append(UInt8(v >> 8 & 0xff)) }
        func u32(_ v: Int) { u16(v & 0xffff); u16(v >> 16 & 0xffff) }
        let name = Array("fonts/a.pbf".utf8), body = Array("hello".utf8)
        u32(0x04034b50); u16(10); u16(0); u16(0); u16(0); u16(0); u32(0); u32(body.count); u32(body.count)
        u16(name.count); u16(0); z.append(contentsOf: name); z.append(contentsOf: body)
        u32(0x02014b50)   // بداية الفهرس المركزي (يتوقف عنده الاستخراج)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try StoredZip.extract(z, to: dir)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("fonts/a.pbf"), encoding: .utf8), "hello")
    }

    func testRejectsPathTraversal() {
        var z = Data()
        func u16(_ v: Int) { z.append(UInt8(v & 0xff)); z.append(UInt8(v >> 8 & 0xff)) }
        func u32(_ v: Int) { u16(v & 0xffff); u16(v >> 16 & 0xffff) }
        let name = Array("../x".utf8)
        u32(0x04034b50); u16(10); u16(0); u16(0); u16(0); u16(0); u32(0); u32(1); u32(1)
        u16(name.count); u16(0); z.append(contentsOf: name); z.append(0x41)
        XCTAssertThrowsError(try StoredZip.extract(z, to: FileManager.default.temporaryDirectory))
    }
}

final class TrackBackTests: XCTestCase {
    private func line(_ n: Int, step: Double) -> [CLLocationCoordinate2D] {
        (0..<n).map { CLLocationCoordinate2D(latitude: 24.7 + Double($0) * step, longitude: 46.7) }
    }

    func testReversedSampledEndsAtStart() {
        let coords = line(101, step: 0.0005)   // قرابة ٥٫٥ كم بنقطة كل ٥٥ م
        let plan = TrackBack.plan(coordinates: coords, current: coords.last, name: "مسار")!
        XCTAssertEqual(plan.breadcrumb, true)
        XCTAssertEqual(plan.destination.coordinate.latitude, coords[0].latitude, accuracy: 1e-9)
        XCTAssertGreaterThan(plan.waypoints.count, 20)
        XCTAssertLessThan(plan.waypoints.count, 35)
        // الأولى قريبة من النهاية (موقعي الحالي)
        XCTAssertGreaterThan(plan.waypoints[0].coordinate.latitude, coords[90].latitude)
    }

    func testSkipAheadWhenPassedWaypoint() {
        let coords = line(101, step: 0.0005)
        let plan = TrackBack.plan(coordinates: coords, current: coords.last, name: "مسار")!
        // تجاوزت النقطة الأولى قليلًا وأنا بجانب الثالثة
        let near3 = plan.waypoints[2].coordinate
        XCTAssertEqual(NavigationEngine.skipAhead(plan: plan, targetIndex: 0, current: near3), 2)
        // خطة عادية لا تتجاوز
        var normal = plan; normal.breadcrumb = nil
        XCTAssertEqual(NavigationEngine.skipAhead(plan: normal, targetIndex: 0, current: near3), 0)
    }
}

final class FuelRangeTests: XCTestCase {
    func testLevels() {
        // أقرب محطة ١٠٠ كم ← نحتاج ١٢٥ كم مع هامش الترابي
        XCTAssertEqual(FuelRangeMonitor.level(remainingKm: 120, nearestKm: 100), .critical)
        XCTAssertEqual(FuelRangeMonitor.level(remainingKm: 140, nearestKm: 100), .low)
        XCTAssertEqual(FuelRangeMonitor.level(remainingKm: 200, nearestKm: 100), .ok)
        XCTAssertEqual(FuelRangeMonitor.level(remainingKm: 40, nearestKm: nil), .low)
    }
}

final class ElevationProfileTests: XCTestCase {
    func testGainLossWithNoise() {
        // صعود ١٠٠ م ثم نزول ٥٠ م مع ذبذبة ±١ م
        var pts: [TrackPoint] = []
        let t = Date()
        for i in 0..<200 {
            let base = i < 100 ? Double(i) : 100 - Double(i - 100) * 0.5
            pts.append(TrackPoint(lat: 24 + Double(i) * 0.0005, lon: 46, alt: 500 + base + (i % 2 == 0 ? 1 : -1), time: t))
        }
        let p = ElevationProfile.make(from: pts)!
        XCTAssertEqual(p.gain, 100, accuracy: 8)
        XCTAssertEqual(p.loss, 50, accuracy: 8)
        XCTAssertLessThanOrEqual(p.samples.count, 302)
        XCTAssertGreaterThan(p.totalDistance, 10_000)
    }

    func testNoAltitudeReturnsNil() {
        let pts = (0..<20).map { TrackPoint(lat: 24 + Double($0) * 0.001, lon: 46, time: Date()) }
        XCTAssertNil(ElevationProfile.make(from: pts))
    }
}

final class ProximityTests: XCTestCase {
    func testNearestDueWithCooldown() {
        let here = CLLocationCoordinate2D(latitude: 24, longitude: 46)
        let a = ProximityAlerts.Candidate(id: "a", name: "أ", kind: "ماء", coordinate: GeoMath.destination(from: here, distance: 800, bearing: 0))
        let b = ProximityAlerts.Candidate(id: "b", name: "ب", kind: "ماء", coordinate: GeoMath.destination(from: here, distance: 300, bearing: 90))
        let far = ProximityAlerts.Candidate(id: "c", name: "ج", kind: "ماء", coordinate: GeoMath.destination(from: here, distance: 3000, bearing: 90))
        let now = Date()
        XCTAssertEqual(ProximityAlerts.due([a, b, far], at: here, radius: 1000, alerted: [:], now: now)?.0.id, "b")
        XCTAssertEqual(ProximityAlerts.due([a, b, far], at: here, radius: 1000, alerted: ["b": now.addingTimeInterval(-60)], now: now)?.0.id, "a")
        XCTAssertEqual(ProximityAlerts.due([a, b], at: here, radius: 1000, alerted: ["b": now.addingTimeInterval(-13 * 3600)], now: now)?.0.id, "b")
        XCTAssertNil(ProximityAlerts.due([far], at: here, radius: 1000, alerted: [:], now: now))
    }
}

final class NightSkyTests: XCTestCase {
    private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func testKnownPhases() {
        // بدر ٢٣ أبريل ٢٠٢٤ ٢٣:٤٩ UTC، ومحاق ٨ أبريل ٢٠٢٤ ١٨:٢١ UTC
        let full = MoonCalculator.phase(at: utc("2024-04-23T23:49:00Z"))
        XCTAssertGreaterThan(full.illumination, 0.98)
        XCTAssertEqual(MoonCalculator.phaseName(elongation: full.elongation), "بدر")
        let new = MoonCalculator.phase(at: utc("2024-04-08T18:21:00Z"))
        XCTAssertLessThan(new.illumination, 0.02)
        XCTAssertEqual(MoonCalculator.phaseName(elongation: new.elongation), "محاق")
        // تربيع أول ١٥ أبريل ٢٠٢٤ ١٩:١٣ UTC
        let q = MoonCalculator.phase(at: utc("2024-04-15T19:13:00Z"))
        XCTAssertEqual(q.illumination, 0.5, accuracy: 0.06)
    }

    func testDesertNightOrdering() {
        let riyadh = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)
        let tz = TimeZone(identifier: "Asia/Riyadh")!
        let n = DesertNight.make(at: riyadh, now: utc("2024-04-08T15:00:00Z"), timeZone: tz)!
        XCTAssertLessThan(n.sunset, n.civilDusk!)
        XCTAssertLessThan(n.civilDusk!, n.astroDusk!)
        XCTAssertLessThan(n.astroDusk!, n.astroDawn!)
        XCTAssertLessThan(n.astroDawn!, n.sunrise)
        // ليلة محاق: الظلام الكامل كله بلا قمر (قرابة ٨ ساعات)
        XCTAssertGreaterThan(n.darkHours, 7)
        XCTAssertNotNil(n.bestDark)
        // بعد منتصف الليل تبقى نفس الليلة
        let late = DesertNight.make(at: riyadh, now: utc("2024-04-08T23:30:00Z"), timeZone: tz)!
        XCTAssertEqual(late.sunset, n.sunset)
    }

    func testFullMoonNightHasLittleDarkness() {
        let riyadh = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)
        let n = DesertNight.make(at: riyadh, now: utc("2024-04-23T14:00:00Z"), timeZone: TimeZone(identifier: "Asia/Riyadh")!)!
        XCTAssertGreaterThan(n.illumination, 0.95)
        XCTAssertLessThan(n.darkHours, 1.5)
    }
}

final class KMLTests: XCTestCase {
    static let kmz = Data(base64Encoded: "UEsDBBQAAAAIAEqBc10sm3kGLQEAAOIBAAAHAAAAZG9jLmttbG2QwU7CQBCG7z5F7Rl3oZbGkGEJkXjyQCKeCIfSbuqG7i5pV+nZ4IW38CJ4IIF4ML7J7NuYVhFQbzOZb+b/MtApZOo88CwXWrXdBqm7DleRjoVK2u7t4Orswu0wmMjUKWSq8rZ7Z8y0RelsNiN6ylUicqK4oROZUo947hfWSoojMtE6STmJtKxAXpgKZtDT0b3kyjBQoeQMt7i2c3wFWrUn0E/DiMswm+yAFb7g1sGlnePaLvDNLn5oiHkeZWJqhFYMToeXve6gO7RPuMRnB8YMP3CDK6BjNhoxoEd0X4tSItI6i4UKDc+ZH5CGd17zfOI3g1pQrwM9HAP93qF7x398S9F33NqFfdxpXgvFb0wmVPI3sIpz/IB4ZdUsq0oh+B1+eOTIgO5fWv6afQJQSwECFAMUAAAACABKgXNdLJt5Bi0BAADiAQAABwAAAAAAAAAAAAAAgAEAAAAAZG9jLmttbFBLBQYAAAAAAQABADUAAABSAQAAAAA=")!

    func testKMZDeflate() throws {
        let doc = try KMLService.parseKMZ(Self.kmz)
        XCTAssertEqual(doc.waypoints.count, 1)
        XCTAssertEqual(doc.waypoints[0].name, "بئر الحيسية")
        XCTAssertEqual(doc.waypoints[0].lat, 24.456, accuracy: 1e-9)
        XCTAssertEqual(doc.waypoints[0].lon, 46.123, accuracy: 1e-9)
        XCTAssertEqual(doc.waypoints[0].elevation, 600)
        XCTAssertEqual(doc.waypoints[0].notes, "ماء عذب")
        XCTAssertEqual(doc.tracks.count, 1)
        XCTAssertEqual(doc.tracks[0].points.count, 3)
    }

    func testGxTrackAndMultiGeometry() throws {
        let kml = """
        <kml xmlns="http://www.opengis.net/kml/2.2" xmlns:gx="http://www.google.com/kml/ext/2.2"><Document>
        <Placemark><name>تسجيل</name><gx:Track><when>2024-01-01T10:00:00Z</when><when>2024-01-01T10:01:00Z</when>
        <gx:coord>46.0 24.0 700</gx:coord><gx:coord>46.01 24.01 710</gx:coord></gx:Track></Placemark>
        <Placemark><name>متعدد</name><MultiGeometry><LineString><coordinates>46,24 46.1,24.1</coordinates></LineString>
        <LineString><coordinates>47,25 47.1,25.1</coordinates></LineString></MultiGeometry></Placemark>
        </Document></kml>
        """
        let doc = try KMLService.parse(data: Data(kml.utf8))
        XCTAssertEqual(doc.tracks.count, 2)
        XCTAssertEqual(doc.tracks[0].points.last?.alt, 710)
        XCTAssertEqual(doc.tracks[0].points.last?.time, ISO8601DateFormatter().date(from: "2024-01-01T10:01:00Z"))
        XCTAssertEqual(Set(doc.tracks[1].points.map(\.segment)), [0, 1])
    }

    func testEmptyThrows() {
        XCTAssertThrowsError(try KMLService.parse(data: Data("<kml><Document/></kml>".utf8)))
    }
}

final class ReserveTests: XCTestCase {
    private let json = """
    {"type":"FeatureCollection","features":[
     {"type":"Feature","properties":{"name":"محمية كبيرة","kind":"royal","area_km2":1000,"osm":"https://www.openstreetmap.org/relation/1","website":"example.gov.sa","country":"SA"},
      "geometry":{"type":"Polygon","coordinates":[[[46,24],[47,24],[47,25],[46,25],[46,24]],[[46.4,24.4],[46.6,24.4],[46.6,24.6],[46.4,24.6],[46.4,24.4]]]}},
     {"type":"Feature","properties":{"name":"محمية صغيرة","kind":"wildlife","area_km2":10,"osm":"https://www.openstreetmap.org/way/2"},
      "geometry":{"type":"MultiPolygon","coordinates":[[[[46.8,24.8],[46.9,24.8],[46.9,24.9],[46.8,24.9],[46.8,24.8]]]]}}
    ]}
    """

    func testParseContainsAndHoles() throws {
        let list = try ReserveService.parse(Data(json.utf8))
        XCTAssertEqual(list.count, 2)
        let big = list[0]
        XCTAssertEqual(big.kind, .royal)
        XCTAssertEqual(big.website?.absoluteString, "https://example.gov.sa")
        XCTAssertEqual(big.source?.absoluteString, "https://www.openstreetmap.org/relation/1")
        XCTAssertTrue(big.contains(.init(latitude: 24.2, longitude: 46.2)))
        XCTAssertFalse(big.contains(.init(latitude: 24.5, longitude: 46.5)))   // داخل الثقب
        XCTAssertFalse(big.contains(.init(latitude: 23.9, longitude: 46.5)))
        XCTAssertTrue(big.contains(big.labelPoint))
        XCTAssertTrue(list[1].contains(.init(latitude: 24.85, longitude: 46.85)))
        XCTAssertEqual(list[1].kind, .wildlife)
    }
}

/// فحص خدمة اتجاهات Apple من بيئة الاختبار (لا يُفشل البناء إن تعذّر الاتصال).
final class AppleDirectionsProbe: XCTestCase {
    func testProbeRiyadhRoute() async throws {
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 24.7136, longitude: 46.6753)))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: 24.6765, longitude: 46.8243)))
        req.transportType = .automobile
        req.requestsAlternateRoutes = true
        do {
            let r = try await MKDirections(request: req).calculate()
            print("DIRPROBE routes=\(r.routes.count)", r.routes.map { "\(Int($0.distance))m \(Int($0.expectedTravelTime))s steps=\($0.steps.count) name=\($0.name)" })
            for s in r.routes.first?.steps.prefix(6) ?? [] { print("DIRPROBE step:", s.instructions, Int(s.distance)) }
        } catch {
            print("DIRPROBE error:", (error as NSError).domain, (error as NSError).code, error.localizedDescription)
            throw XCTSkip("directions unavailable")
        }
    }
}

/// شبكة طرق صغيرة مكتوبة بنفس صيغة samtroute لاختبار حساب الطريق داخل الجوال.
enum TestGraphWriter {
    struct E { var a: Int; var b: Int; var speed: UInt8; var cls: UInt8; var flags: UInt8; var name: String }

    static func write(vertices: [CLLocationCoordinate2D], edges: [E]) throws -> URL {
        var names = Data([0]); var nameOff: [String: UInt32] = ["": 0]
        var info = Data(); var out: [Int: [(UInt32, UInt32)]] = [:]
        func put<T>(_ v: T, _ d: inout Data) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        for (i, e) in edges.enumerated() {
            if nameOff[e.name] == nil { nameOff[e.name] = UInt32(names.count); names.append(contentsOf: Array(e.name.utf8) + [0]) }
            let len = Float(GeoMath.distance(vertices[e.a], vertices[e.b]))
            put(len, &info); info.append(contentsOf: [e.speed, e.cls, e.flags, 0])
            put(nameOff[e.name]!, &info); put(UInt32(0), &info); put(UInt32(0), &info); put(UInt32(e.a), &info); put(UInt32(e.b), &info)
            let oneway = e.flags & 1 != 0, rev = e.flags & 2 != 0
            if !oneway || !rev { out[e.a, default: []].append((UInt32(e.b), UInt32(i))) }
            if !oneway || rev { out[e.b, default: []].append((UInt32(e.a), UInt32(i) | 0x8000_0000)) }
        }
        var first = Data(), directed = Data(); var count: UInt32 = 0
        for v in 0..<vertices.count {
            put(count, &first)
            for (t, inf) in out[v] ?? [] { put(t, &directed); put(inf, &directed); count += 1 }
        }
        put(count, &first)
        let lats = vertices.map(\.latitude), lons = vertices.map(\.longitude)
        let minLon = lons.min()! - 0.01, minLat = lats.min()! - 0.01, cell = 0.01
        let cols = Int((lons.max()! + 0.01 - minLon) / cell) + 1, rows = Int((lats.max()! + 0.01 - minLat) / cell) + 1
        var buckets: [Int: [UInt32]] = [:]
        for (i, e) in edges.enumerated() {
            for v in [e.a, e.b] {
                let c = Int((vertices[v].longitude - minLon) / cell), r = Int((vertices[v].latitude - minLat) / cell)
                if !(buckets[r * cols + c]?.contains(UInt32(i)) ?? false) { buckets[r * cols + c, default: []].append(UInt32(i)) }
            }
        }
        var cellStart = Data(), items = Data(); var n: UInt32 = 0
        for k in 0..<(cols * rows) { put(n, &cellStart); for x in buckets[k] ?? [] { put(x, &items); n += 1 } }
        put(n, &cellStart)

        var d = Data("SAMTRT1\0".utf8)
        for x in [UInt32(1), UInt32(vertices.count), UInt32(edges.count), count, UInt32(0), UInt32(names.count)] { put(x, &d) }
        put(minLon, &d); put(minLat, &d); put(cell, &d); put(UInt32(cols), &d); put(UInt32(rows), &d)
        for v in vertices { put(Int32((v.latitude * 1e6).rounded()), &d); put(Int32((v.longitude * 1e6).rounded()), &d) }
        d.append(first); d.append(directed); d.append(info); d.append(names); d.append(cellStart); d.append(items)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).samtroute")
        try d.write(to: url)
        return url
    }
}

final class OfflineRouterTests: XCTestCase {
    /// شبكة 3×3 في الرياض: طريق سريع على الصف السفلي، وشوارع سكنية، وشارع باتجاه واحد.
    private func grid() throws -> RouteGraph {
        var v: [CLLocationCoordinate2D] = []
        for r in 0..<3 { for c in 0..<3 { v.append(.init(latitude: 24.70 + Double(r) * 0.01, longitude: 46.60 + Double(c) * 0.01)) } }
        func id(_ r: Int, _ c: Int) -> Int { r * 3 + c }
        var e: [TestGraphWriter.E] = []
        for c in 0..<2 { e.append(.init(a: id(0, c), b: id(0, c + 1), speed: 110, cls: 0, flags: 0, name: "طريق الملك فهد")) }
        for r in 1..<3 { for c in 0..<2 { e.append(.init(a: id(r, c), b: id(r, c + 1), speed: 30, cls: 6, flags: 0, name: "شارع \(r)")) } }
        for c in 0..<3 { for r in 0..<2 { e.append(.init(a: id(r, c), b: id(r + 1, c), speed: 40, cls: 6, flags: 0, name: "طريق \(c)")) } }
        // اتجاه واحد من (2,2) إلى (2,1) فقط
        e[e.firstIndex { $0.a == id(2, 1) && $0.b == id(2, 2) }!].flags = 1
        return try RouteGraph(url: TestGraphWriter.write(vertices: v, edges: e))
    }

    func testFastestUsesHighwayAndHasInstructions() throws {
        let g = try grid()
        let from = CLLocationCoordinate2D(latitude: 24.7201, longitude: 46.6000)   // أعلى اليسار
        let to = CLLocationCoordinate2D(latitude: 24.7001, longitude: 46.6199)     // أسفل اليمين على الطريق السريع
        let routes = try OfflineRouter.routes(on: g, from: from, to: to)
        XCTAssertFalse(routes.isEmpty)
        let best = routes[0]
        XCTAssertGreaterThan(best.distance, 1_500)
        XCTAssertGreaterThan(best.expectedTravelTime, 0)
        XCTAssertFalse(best.steps.isEmpty)
        XCTAssertEqual(best.steps.last?.instruction, "الوصول إلى الوجهة")
        XCTAssertTrue(best.steps.contains { $0.instruction.contains("انعطف") }, "\(best.steps.map(\.instruction))")
        // البدائل أبطأ أو مساوية
        for r in routes.dropFirst() { XCTAssertGreaterThanOrEqual(r.expectedTravelTime, best.expectedTravelTime) }
    }

    func testOnewayRespected() throws {
        let g = try grid()
        // الشارع باتجاه واحد من (2,1) إلى (2,2): السير معه مباشر
        let nearB = CLLocationCoordinate2D(latitude: 24.72, longitude: 46.6105), nearA = CLLocationCoordinate2D(latitude: 24.72, longitude: 46.6195)
        let with = try OfflineRouter.routes(on: g, from: nearB, to: nearA, alternatives: 1)[0]
        XCTAssertLessThan(with.distance, 1_500)
        // عكسه ممنوع: يلتف من شارع آخر
        let against = try OfflineRouter.routes(on: g, from: nearA, to: nearB, alternatives: 1)[0]
        XCTAssertGreaterThan(against.distance, 1_500)
    }

    func testFarPointIsNotOnRoad() throws {
        let g = try grid()
        XCTAssertThrowsError(try OfflineRouter.routes(on: g, from: .init(latitude: 25.5, longitude: 47.5), to: .init(latitude: 24.71, longitude: 46.61)))
    }

    func testTurnAngle() {
        let a = [CLLocationCoordinate2D(latitude: 24.70, longitude: 46.60), .init(latitude: 24.71, longitude: 46.60)]   // شمالًا
        let right = [CLLocationCoordinate2D(latitude: 24.71, longitude: 46.60), .init(latitude: 24.71, longitude: 46.61)] // شرقًا
        XCTAssertEqual(OfflineRouter.turnAngle(a, right), 90, accuracy: 3)
    }
}

/// اختبار على شبكة الطرق الحقيقية للمنطقة الوسطى (يُنزَّل من إصدار road-graph؛ يُتخطى إن تعذّر التنزيل).
final class RealRoadGraphTests: XCTestCase {
    private static var cached: RouteGraph?

    private func central() async throws -> RouteGraph {
        if let g = Self.cached { return g }
        let url = URL(string: "https://github.com/oalmuqbel-cpu/ShettaMaps2/releases/download/road-graph/roads-central.samtroute")!
        guard let (tmp, resp) = try? await URLSession.shared.download(from: url), (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw XCTSkip("road graph not published yet")
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("roads-central-test.samtroute")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        let g = try RouteGraph(url: dest)
        Self.cached = g
        return g
    }

    private func check(_ name: String, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) async throws {
        let g = try await central()
        let t0 = Date()
        let routes = try OfflineRouter.routes(on: g, from: a, to: b)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        XCTAssertFalse(routes.isEmpty)
        for r in routes {
            print("REALROUTE \(name): \(Int(r.distance / 1000)) km \(Int(r.expectedTravelTime / 60)) min via \(r.name) steps=\(r.steps.count) [\(ms) ms]")
        }
        for s in routes[0].steps.prefix(12) { print("REALSTEP \(name): \(Int(s.distance)) m -> \(s.instruction)") }
        let straight = GeoMath.distance(a, b)
        XCTAssertGreaterThan(routes[0].distance, straight * 0.95)
        XCTAssertLessThan(routes[0].distance, straight * 2.2)
    }

    func testRiyadhCity() async throws {
        // من وسط الرياض (العليا) إلى شرق الرياض (قرب طريق الجنادرية)
        try await check("riyadh", .init(latitude: 24.6905, longitude: 46.6853), .init(latitude: 24.7840, longitude: 46.8020))
    }

    func testRiyadhToKharj() async throws {
        try await check("kharj", .init(latitude: 24.7136, longitude: 46.6753), .init(latitude: 24.1556, longitude: 47.3346))
    }

    func testRiyadhToQassim() async throws {
        try await check("buraidah", .init(latitude: 24.7136, longitude: 46.6753), .init(latitude: 26.3260, longitude: 43.9750))
    }
}

final class NavFormatTests: XCTestCase {
    func testNavDistance() {
        XCTAssertEqual(Fmt.navDistance(1912), "1.9 كم")
        XCTAssertEqual(Fmt.navDistance(17170), "17 كم")
        XCTAssertEqual(Fmt.navDistance(143), "150 م")
        XCTAssertEqual(Fmt.navDistance(47), "50 م")
        XCTAssertEqual(Fmt.navDistance(3), "10 م")
    }

    func testTripDuration() {
        XCTAssertEqual(Fmt.tripDuration(13 * 60), "13 د")
        XCTAssertEqual(Fmt.tripDuration(66 * 60), "1 س 6 د")
    }
}

final class QiblaReferenceTests: XCTestCase {
    func testQiblaBearingFromRiyadh() {
        let b = Qibla.bearing(from: .init(latitude: 24.7136, longitude: 46.6753))
        XCTAssertEqual(b, 244, accuracy: 2)
    }

    func testQiblaBearingFromJeddah() {
        // جدة غرب مكة: القبلة شرقًا تقريبًا
        let b = Qibla.bearing(from: .init(latitude: 21.5433, longitude: 39.1728))
        XCTAssertEqual(b, 100, accuracy: 6)
    }

    func testHeadingFollowsInterfaceNotDevice() {
        XCTAssertEqual(LocationManager.headingOrientation(for: .portrait), .portrait)
        XCTAssertEqual(LocationManager.headingOrientation(for: .landscapeLeft), .landscapeRight)
        XCTAssertEqual(LocationManager.headingOrientation(for: .landscapeRight), .landscapeLeft)
        XCTAssertEqual(LocationManager.headingOrientation(for: .unknown), .portrait)
    }
}

final class QiblaLineTests: XCTestCase {
    func testLineStartsAlongQiblaBearingAndEndsAtKaaba() {
        let here = CLLocationCoordinate2D(latitude: 24.812631, longitude: 46.620366)
        let line = Qibla.line(from: here)
        XCTAssertGreaterThan(line.count, 10)
        XCTAssertEqual(line.first!.latitude, here.latitude, accuracy: 1e-9)
        XCTAssertLessThan(GeoMath.distance(line.last!, Qibla.kaaba), 1)
        // أول مقطع من الخط يتجه باتجاه القبلة نفسه (المرجع: قرابة 243° شمال الرياض، و244° لوسطها)
        XCTAssertEqual(GeoMath.bearing(from: line[0], to: line[1]), Qibla.bearing(from: here), accuracy: 0.5)
        XCTAssertEqual(Qibla.bearing(from: here), 243, accuracy: 1)
    }
}

final class OffRoadTailTests: XCTestCase {
    private func route(endingAt end: CLLocationCoordinate2D) -> RoadRoute {
        let start = CLLocationCoordinate2D(latitude: 24.70, longitude: 46.60)
        let steps = [RoadStep(instruction: "انعطف يمينًا", distance: 1000, endCoordinate: end, turnAngle: 90),
                     RoadStep(instruction: "الوصول إلى الوجهة", distance: 500, endCoordinate: end, turnAngle: nil)]
        return RoadRoute(coordinates: [start, end], steps: steps, distance: 1500, expectedTravelTime: 120)
    }

    func testDestinationNearRoadUnchanged() {
        let end = CLLocationCoordinate2D(latitude: 24.71, longitude: 46.61)
        let r = RoadRoutingService.withOffRoadTail(route(endingAt: end), to: GeoMath.destination(from: end, distance: 60, bearing: 90))
        XCTAssertEqual(r.offRoadTail, 0)
        XCTAssertEqual(r.steps.last?.instruction, "الوصول إلى الوجهة")
    }

    func testDesertDestinationGetsStraightTail() {
        let end = CLLocationCoordinate2D(latitude: 24.71, longitude: 46.61)
        let dest = GeoMath.destination(from: end, distance: 4200, bearing: 250)
        let r = RoadRoutingService.withOffRoadTail(route(endingAt: end), to: dest)
        XCTAssertEqual(r.offRoadTail, 4200, accuracy: 30)
        XCTAssertTrue(r.steps.last!.instruction.contains("خط مستقيم"))
        XCTAssertTrue(r.steps.last!.instruction.contains("4.2 كم"))
        // المتبقي يشمل الجزء المستقيم
        let remaining = SharedNavigationState.remainingRoadDistance(route: r, stepIndex: 1, at: end)
        // عند نهاية آخر مقطع لا يبقى إلا الجزء المستقيم
        XCTAssertEqual(remaining, 4200, accuracy: 40)
    }

    func testProjectionStaysOnSegment() {
        let a = CLLocationCoordinate2D(latitude: 24.70, longitude: 46.60)
        let b = CLLocationCoordinate2D(latitude: 24.70, longitude: 46.61)
        let p = CLLocationCoordinate2D(latitude: 24.7003, longitude: 46.605)  // ~33 م شمال منتصف القطعة
        let q = RoadRoutingService.project(p, onto: a, b)
        XCTAssertEqual(q.latitude, 24.70, accuracy: 1e-9)
        XCTAssertEqual(q.longitude, 46.605, accuracy: 1e-6)
        let beyond = RoadRoutingService.project(CLLocationCoordinate2D(latitude: 24.70, longitude: 46.62), onto: a, b)
        XCTAssertEqual(beyond.longitude, 46.61, accuracy: 1e-9)
    }
}

final class OfflineStyleLabelTests: XCTestCase {
    func testMixedLabelsReplacedWithArabic() throws {
        let mixed: [Any] = ["case", ["has", "name:nonlatin"], ["concat", ["get", "name:latin"], " ", ["get", "name:nonlatin"]], ["get", "name:latin"]]
        var style: [String: Any] = ["layers": [
            ["id": "road-name", "type": "symbol", "layout": ["text-field": mixed]],
            ["id": "shield", "type": "symbol", "layout": ["text-field": ["to-string", ["get", "ref"]]]],
            ["id": "water", "type": "fill"]
        ]]
        OfflineMapManager.useArabicLabels(&style)
        let layers = try XCTUnwrap(style["layers"] as? [[String: Any]])
        let road = try XCTUnwrap((layers[0]["layout"] as? [String: Any])?["text-field"] as? [Any])
        XCTAssertEqual(road.first as? String, "coalesce")
        XCTAssertEqual((road[1] as? [Any])?.last as? String, "name:ar")
        // أرقام الطرق لا تتغير
        let shield = try XCTUnwrap((layers[1]["layout"] as? [String: Any])?["text-field"] as? [Any])
        XCTAssertEqual(shield.first as? String, "to-string")
        XCTAssertNil(layers[2]["layout"])
    }
}

final class PlaceLabelAndZoomTests: XCTestCase {
    func testRawIDsAreNotShown() {
        XCTAssertFalse(PlaceLabelStyle.isCleanName("Q11926190"))
        XCTAssertFalse(PlaceLabelStyle.isCleanName("حريملاء Q11926190"))
        XCTAssertFalse(PlaceLabelStyle.isCleanName("12345"))
        XCTAssertFalse(PlaceLabelStyle.isCleanName(" "))
        XCTAssertTrue(PlaceLabelStyle.isCleanName("شعيب أبا الحيران"))
        XCTAssertTrue(PlaceLabelStyle.isCleanName("نفود الثويرات"))
        XCTAssertTrue(PlaceLabelStyle.isCleanName("طريق 505"))
    }

    func testNaturalKindsAreTextLabelsAndRanked() {
        XCTAssertTrue(PlaceLabelStyle.isNatural(PlaceLabelStyle.kind(forSymbol: PlaceKind.nafud.icon)))
        XCTAssertTrue(PlaceLabelStyle.isNatural(.shaib))
        XCTAssertFalse(PlaceLabelStyle.isNatural(.fuel))
        XCTAssertLessThan(PlaceLabelStyle.rank(.nafud), PlaceLabelStyle.rank(.shaib))
        XCTAssertLessThan(PlaceLabelStyle.rank(.mountain), PlaceLabelStyle.rank(.rawdah))
    }

    func testDrivingZoomFollowsSpeedAndTurns() {
        let city = DrivingZoom.distance(speedKmh: 40, toNextTurn: 2_000)
        let highway = DrivingZoom.distance(speedKmh: 120, toNextTurn: 20_000)
        let nearTurn = DrivingZoom.distance(speedKmh: 120, toNextTurn: 250)
        XCTAssertLessThan(city, highway)
        XCTAssertLessThanOrEqual(nearTurn, 450)
        XCTAssertLessThanOrEqual(highway, 2_300)
        // ٧٠٠ م تقابل مستوى ١٦٫٥ وكل مضاعفة للمسافة تنقص مستوى واحدًا
        XCTAssertEqual(DrivingZoom.zoomLevel(forDistance: 700), 16.5, accuracy: 0.001)
        XCTAssertEqual(DrivingZoom.zoomLevel(forDistance: 1_400), 15.5, accuracy: 0.001)
    }

    func testPastRoadEndOnlyForOffRoadDestination() {
        let end = CLLocationCoordinate2D(latitude: 24.71, longitude: 46.61)
        var route = RoadRoute(coordinates: [CLLocationCoordinate2D(latitude: 24.70, longitude: 46.60), end],
                              steps: [RoadStep(instruction: "الوصول إلى الوجهة", distance: 1500, endCoordinate: end)],
                              distance: 1500, expectedTravelTime: 120)
        var s = NavigationSnapshot()
        s.status = .active
        s.plan = NavigationPlan(origin: nil, waypoints: [], destination: Waypoint(name: "نقطة", coordinate: end), mode: .road)
        s.roadRoute = route
        s.roadStepIndex = 1
        XCTAssertFalse(s.isPastRoadEnd, "وجهة على الطريق: لا تنبيه نهاية الطريق")
        route.offRoadTail = 3000
        s.roadRoute = route
        XCTAssertTrue(s.isPastRoadEnd)
        s.roadStepIndex = 0
        XCTAssertFalse(s.isPastRoadEnd)
    }
}

final class PlaceNameKeyTests: XCTestCase {
    func testSameNameDifferentSpelling() {
        XCTAssertEqual(MapScreen.nameKey("وادي لبن"), MapScreen.nameKey("وادي لبن "))
        XCTAssertEqual(MapScreen.nameKey("روضة أم الخيام"), MapScreen.nameKey("روضه ام الخيام"))
        XCTAssertNotEqual(MapScreen.nameKey("وادي لبن"), MapScreen.nameKey("وادي حنيفة"))
    }
}

final class DirtTailRouterTests: XCTestCase {
    /// طريق مستقيم شرقًا ١٠ كم، وردمية تتفرع منه عند منتصفه شمالًا ٣ كم، والوجهة قرب نهاية الردمية.
    private func setup() -> (RoadRoute, CLLocationCoordinate2D, [DirtTailRouter.Track]) {
        let start = CLLocationCoordinate2D(latitude: 24.0, longitude: 46.0)
        let road = (0...100).map { GeoMath.destination(from: start, distance: Double($0) * 100, bearing: 90) }
        let mid = road[50]
        let track = (0...30).map { GeoMath.destination(from: mid, distance: Double($0) * 100, bearing: 0) }
        let dest = GeoMath.destination(from: track.last!, distance: 120, bearing: 0)
        let steps = [RoadStep(instruction: "الوصول إلى الوجهة", distance: 10_000, endCoordinate: road.last!, startCoordinate: start)]
        let route = RoadRoutingService.withOffRoadTail(
            RoadRoute(coordinates: road, steps: steps, distance: 10_000, expectedTravelTime: 600), to: dest)
        return (route, dest, [DirtTailRouter.Track(coordinates: track, detected: false)])
    }

    func testContinuesOnDirtTrackToDestination() throws {
        let (route, dest, tracks) = setup()
        XCTAssertGreaterThan(route.offRoadTail, 3000, "قبل: الطريق ينتهي بعيدًا عن الوجهة")
        let ext = try XCTUnwrap(DirtTailRouter.extend(route, to: dest, tracks: tracks))
        let final = RoadRoutingService.withOffRoadTail(ext, to: dest)
        XCTAssertTrue(final.usesDirt)
        XCTAssertEqual(final.offRoadTail, 0, "بعد: الردمية توصل لقرب الوجهة")
        XCTAssertLessThan(GeoMath.distance(final.coordinates.last!, dest), 150)
        XCTAssertTrue(final.steps.contains { $0.instruction.hasPrefix("ادخل الردمية") })
        // التفرّع عند منتصف الطريق (٥ كم) لا في نهايته
        XCTAssertEqual(final.distance, 5_000 + 3_000, accuracy: 250)
    }

    func testIgnoresUnrelatedTracks() {
        let (route, dest, _) = setup()
        // ردمية بعيدة عن الطريق والوجهة لا تُستخدم
        let far = (0...10).map { GeoMath.destination(from: .init(latitude: 24.5, longitude: 46.5), distance: Double($0) * 100, bearing: 0) }
        XCTAssertNil(DirtTailRouter.extend(route, to: dest, tracks: [.init(coordinates: far, detected: true)]))
    }
}
