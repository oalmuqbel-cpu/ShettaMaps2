import XCTest
@testable import ShettaMaps2

/// الموقع في الخلفية لا يبقى شغالًا بعد انتهاء المشوار.
final class BackgroundLocationTests: XCTestCase {
    func testOldOrUndatedNavigationIsNotRestored() {
        let now = Date()
        XCTAssertFalse(SharedNavigationState.shouldRestore(savedAt: nil, now: now))
        XCTAssertFalse(SharedNavigationState.shouldRestore(savedAt: now.addingTimeInterval(-7 * 3600), now: now))
        XCTAssertTrue(SharedNavigationState.shouldRestore(savedAt: now.addingTimeInterval(-20 * 60), now: now))
    }

    func testBackgroundOnlyWhileNavigatingOrRecording() {
        typealias N = LocationManager.BackgroundNeed
        // لا ملاحة ولا تسجيل: لا موقع في الخلفية أبدًا
        XCTAssertFalse(LocationManager.shouldRunInBackground(need: N(), stationaryFor: 0))
        // تسجيل: يستمر حتى لو واقف (لاكتشاف الحركة بعد الإيقاف التلقائي)
        XCTAssertTrue(LocationManager.shouldRunInBackground(need: N(recording: true), stationaryFor: 3600))
        // ملاحة: تستمر أثناء السير، وتتوقف بعد ٢٠ دقيقة وقوف
        XCTAssertTrue(LocationManager.shouldRunInBackground(need: N(navigating: true), stationaryFor: 5 * 60))
        XCTAssertFalse(LocationManager.shouldRunInBackground(need: N(navigating: true), stationaryFor: 21 * 60))
    }
}
