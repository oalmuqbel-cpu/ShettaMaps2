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

    func testIdleSuspendOnlyForNavigationAfterTwentyMinutes() {
        XCTAssertTrue(LocationManager.canIdleSuspend(reasons: ["navigation"], stationaryFor: 21 * 60))
        XCTAssertFalse(LocationManager.canIdleSuspend(reasons: ["navigation"], stationaryFor: 10 * 60))
        XCTAssertFalse(LocationManager.canIdleSuspend(reasons: ["navigation", "recording"], stationaryFor: 3600))
        XCTAssertFalse(LocationManager.canIdleSuspend(reasons: ["carplay"], stationaryFor: 3600))
        XCTAssertFalse(LocationManager.canIdleSuspend(reasons: [], stationaryFor: 3600))
    }
}
