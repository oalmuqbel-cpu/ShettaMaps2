import SwiftUI
import CoreLocation

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case map, places, tracks, trips, offlineMaps, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .map: return "الخريطة"
        case .places: return "المواقع"
        case .tracks: return "المسارات"
        case .trips: return "الرحلات"
        case .offlineMaps: return "الخرائط المحفوظة"
        case .settings: return "الإعدادات"
        }
    }
    var icon: String {
        switch self {
        case .map: return "map"
        case .places: return "mappin.and.ellipse"
        case .tracks: return "point.topleft.down.to.point.bottomright.curvepath"
        case .trips: return "car"
        case .offlineMaps: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }
}

enum MapSheet: Identifiable {
    case savePlace(CLLocationCoordinate2D)
    case search
    case coordinates
    case offlineMaps
    case trips
    case routePlanner
    case recording
    case safeTrip
    case emergency
    case following
    case convoy
    case weather
    case reviews(String, String)
    case reserve(String)
    case placeDetail(UUID)
    case settings

    var id: String {
        switch self {
        case .savePlace(let c): return "save-\(c.latitude)-\(c.longitude)"
        case .search: return "search"
        case .coordinates: return "coordinates"
        case .offlineMaps: return "offline"
        case .trips: return "trips"
        case .routePlanner: return "planner"
        case .recording: return "recording"
        case .safeTrip: return "safeTrip"
        case .emergency: return "emergency"
        case .following: return "following"
        case .convoy: return "convoy"
        case .weather: return "weather"
        case .reviews(let k, _): return "reviews-\(k)"
        case .reserve(let id): return "reserve-\(id)"
        case .placeDetail(let id): return "place-\(id.uuidString)"
        case .settings: return "settings"
        }
    }
}

/// حالة التنقل في الواجهة (التبويب المحدد، الأوراق المنبثقة، الملفات الواردة).
@MainActor
final class AppRouter: ObservableObject {
    @Published var selectedSection: AppSection = .map
    @Published var mapSheet: MapSheet?
    /// نص يُمرَّر من فلتر الخريطة إلى شاشة البحث الشامل.
    @Published var pendingSearchQuery = ""
    /// نص إحداثيات يُمرَّر إلى شاشة الإدخال.
    @Published var pendingCoordinateText = ""
    /// مسار معروض على الخريطة الرئيسية مع علامتي البداية والنهاية.
    @Published var shownTrack: ShownTrack?
    @Published var incomingGPX: URL?
    @Published var plannerDraft = RoutePlannerDraft()
    /// المسار الذي انتهى تسجيله للتو (يُعرض ملخصه فوق الخريطة).
    @Published var finishedTrack: RecordedTrack?

    func showOnMap() {
        // على الآيباد الخريطة ظاهرة دائمًا في العمود الأيمن؛ على الآيفون ننتقل لتبويب الخريطة
        if UIDevice.current.userInterfaceIdiom != .pad { selectedSection = .map }
    }

    func handleIncomingFile(_ url: URL) {
        if ["gpx", "kml", "kmz"].contains(url.pathExtension.lowercased()) {
            incomingGPX = url
            selectedSection = .tracks
        }
    }
}

/// مسودة مخطط المسار متعدد النقاط (مشتركة بين شاشة الإحداثيات وشاشة المخطط).
struct RoutePlannerDraft: Equatable {
    var useCurrentLocationAsOrigin = true
    var origin: Waypoint?
    var waypoints: [Waypoint] = []
    var destination: Waypoint?
}

struct ShownTrack: Equatable {
    var name: String
    var segments: [[CLLocationCoordinate2D]]
    /// الوقفات داخل الرحلة (علامات صغيرة بين البداية والنهاية الكبيرتين).
    var stops: [TrackStop] = []
    static func == (a: ShownTrack, b: ShownTrack) -> Bool { a.name == b.name && a.segments.count == b.segments.count }
}
