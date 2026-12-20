import XCTest
@testable import ShettaMaps2

/// طور القمر وقراءة أحوال المكان من استجابة Open-Meteo.
final class PlaceInsightsTests: XCTestCase {
    private func utc(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    func testFullMoonDuringLunarEclipse2000() {
        // خسوف القمر الكلي ٢١ يناير ٢٠٠٠ (بدر)
        let d = utc("2000-01-21T04:40:00Z")
        XCTAssertGreaterThan(MoonPhase.illumination(at: d), 0.98)
        XCTAssertEqual(MoonPhase.name(at: d), "بدر")
    }

    func testNewMoonDuringSolarEclipse2024() {
        // كسوف الشمس الكلي ٨ أبريل ٢٠٢٤ (محاق)
        let d = utc("2024-04-08T18:21:00Z")
        XCTAssertLessThan(MoonPhase.illumination(at: d), 0.02)
        XCTAssertEqual(MoonPhase.name(at: d), "محاق")
    }

    func testFirstQuarterAboutSevenDaysAfterNewMoon() {
        let d = utc("2024-04-08T18:21:00Z").addingTimeInterval(7.4 * 86_400)
        XCTAssertEqual(MoonPhase.name(at: d), "تربيع أول")
        XCTAssertEqual(MoonPhase.illumination(at: d), 0.5, accuracy: 0.1)
    }

    func testParseConditions() {
        let json: [String: Any] = ["elevation": 612.0,
                                   "current": ["temperature_2m": 19.4, "weather_code": 1, "wind_speed_10m": 12.0, "wind_direction_10m": 350.0]]
        let c = PlaceConditionsService.parse(json)
        XCTAssertEqual(c?.elevation, 612)
        XCTAssertEqual(c?.temperature, 19.4)
        XCTAssertEqual(c?.weatherCode, 1)
        XCTAssertEqual(c?.windDirection, 350)
    }

    func testConditionsKeyGroupsNearbyPoints() {
        let a = PlaceConditionsService.key(.init(latitude: 25.3815, longitude: 47.2780))
        let b = PlaceConditionsService.key(.init(latitude: 25.3820, longitude: 47.2790))
        XCTAssertEqual(a, b)
    }
}

/// لوحة ملخص المسارات.
final class TracksSummaryTests: XCTestCase {
    func testWeekTotalsAndDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Riyadh")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        func ago(_ d: Int) -> Date { cal.date(byAdding: .day, value: -d, to: now)! }
        let s = TracksSummary.make([(ago(0), 10_000, 600), (ago(2), 5_000, 300), (ago(8), 20_000, 1200)], now: now, calendar: cal)
        XCTAssertEqual(s.days.count, 7)
        XCTAssertEqual(s.days.last?.meters, 10_000)
        XCTAssertEqual(s.weekMeters, 15_000)
        XCTAssertEqual(s.lastWeekMeters, 20_000)
        XCTAssertEqual(s.totalMeters, 35_000)
        XCTAssertEqual(s.longestMeters, 20_000)
        XCTAssertEqual(s.count, 3)
        // ٢٠ ديسمبر ٢٠٢٦ يوم أحد
        XCTAssertEqual(s.days.last?.label, "أحد")
    }

    func testGreeting() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Riyadh")!
        XCTAssertEqual(TracksSummary.greeting(at: cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 8))!, calendar: cal), "صباح الخير")
        XCTAssertEqual(TracksSummary.greeting(at: cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 20))!, calendar: cal), "مساء الخير")
    }
}

/// ساعة حركة الافتتاح لا تقفز إذا انشغل الجهاز.
final class IntroClockTests: XCTestCase {
    func testClockClampsLongGaps() {
        let c = IntroClock()
        let t0 = Date()
        XCTAssertEqual(c.tick(t0), 0)
        XCTAssertEqual(c.tick(t0.addingTimeInterval(1.0 / 60)), 1.0 / 60, accuracy: 1e-9)
        // توقف ٣ ثوانٍ (تجهيز التطبيق) يُحسب كخطوة صغيرة فقط
        XCTAssertEqual(c.tick(t0.addingTimeInterval(3)), 1.0 / 60 + 1.0 / 20, accuracy: 1e-9)
    }
}
