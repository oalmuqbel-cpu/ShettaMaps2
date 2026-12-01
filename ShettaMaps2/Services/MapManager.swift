import Foundation
import MapKit
import SwiftUI

/// طبقات الخريطة المتاحة. طبقات MapKit تحتاج إلى الإنترنت (مع تخزين مؤقت محدود يديره النظام)،
/// وطبقة "دون إنترنت" تعرض حزم MapLibre أو ملفات MBTiles المحملة مسبقًا.
enum MapLayer: String, CaseIterable, Identifiable {
    case standard, terrain, satellite, hybrid, dirt, offline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "عادية"
        case .terrain: return "تضاريس"
        case .satellite: return "أقمار صناعية"
        case .hybrid: return "هجينة"
        case .dirt: return "طرق ترابية وردميات"
        case .offline: return "دون إنترنت"
        }
    }
    var icon: String {
        switch self {
        case .standard: return "map"
        case .terrain: return "mountain.2"
        case .satellite: return "globe.asia.australia"
        case .hybrid: return "square.2.layers.3d"
        case .dirt: return "road.lanes"
        case .offline: return "arrow.down.circle"
        }
    }
    var needsInternet: Bool { self != .offline }
    /// الطبقات التي تُعرض بمحرك MapLibre بدل MapKit.
    var usesMapLibre: Bool { self == .offline || self == .dirt }

    /// نمط MapKit المقابل. "تضاريس" تستخدم الارتفاعات الواقعية حيث توفرها Apple.
    var mapStyle: MapStyle { mapStyle(threeD: false) }

    /// في المنظور ثلاثي الأبعاد نفعّل الارتفاعات حتى يقبل MapKit ميلان الكاميرا ويظهر المجسم.
    func mapStyle(threeD: Bool) -> MapStyle {
        switch self {
        case .standard, .offline, .dirt:
            // تلقائي: مسطح عند النظر من أعلى، ومجسم عند إمالة الكاميرا (دون تغيير النمط أثناء الإمالة)
            return .standard(elevation: .automatic, pointsOfInterest: .all)
        case .terrain: return .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll)
        case .satellite: return .imagery(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        }
    }

    var mkMapType: MKMapType {
        switch self {
        case .standard, .offline, .terrain, .dirt: return .standard
        case .satellite: return .satellite
        case .hybrid: return .hybrid
        }
    }
}

/// أوامر للخريطة تُرسل من الأزرار إلى المحرك النشط (MapKit أو MapLibre).
enum MapCommand: Equatable {
    case zoomIn, zoomOut, centerOnUser, resetNorth
    /// تتبع موقعي مع تدوير الخريطة على اتجاهك (رأسك أو اتجاه السير)، بنفس مستوى التقريب.
    case followHeading
    /// وضع القيادة: تتبع قريب من السيارة بمنظور مائل والخريطة باتجاه السير (مثل قوقل وويز).
    case followCourse
    case focus(CLLocationCoordinate2D, spanMeters: Double)
    case fit([CLLocationCoordinate2D])
    /// منظور ثلاثي الأبعاد (ميلان الكاميرا) أو مسطح.
    case pitch(Bool)

    static func == (a: MapCommand, b: MapCommand) -> Bool {
        switch (a, b) {
        case (.zoomIn, .zoomIn), (.zoomOut, .zoomOut), (.centerOnUser, .centerOnUser), (.resetNorth, .resetNorth), (.followCourse, .followCourse),
             (.followHeading, .followHeading): return true
        case let (.focus(c1, s1), .focus(c2, s2)): return c1.latitude == c2.latitude && c1.longitude == c2.longitude && s1 == s2
        case let (.fit(x), .fit(y)): return x.count == y.count
        case let (.pitch(x), .pitch(y)): return x == y
        default: return false
        }
    }
}

/// حالة الخريطة المشتركة للشاشة الرئيسية.
@MainActor
final class MapManager: ObservableObject {
    @Published var layer: MapLayer {
        didSet { UserDefaults.standard.set(layer.rawValue, forKey: SettingsKeys.mapLayer) }
    }
    @Published var followsUser = true
    /// الخريطة تدور مع اتجاهك (وإلا الشمال للأعلى).
    @Published var headingUp = false
    @Published var isPickingPoint = false
    @Published var pickedCoordinate: CLLocationCoordinate2D? {
        didSet { if pickedCoordinate != nil { stopFollowing() } }
    }
    /// مركز الخريطة ومنطقتها الظاهرة (تستخدم لتنزيل منطقة دون إنترنت والبحث).
    @Published var visibleRegion: MKCoordinateRegion?
    @Published var cameraHeading: Double = 0
    /// المنظور ثلاثي الأبعاد مفعل.
    @Published var is3D = false
    /// علامة ضغط عليها المستخدم على الخريطة (مكان معروف، روضة، مكان محفوظ...).
    /// عند اختيار مكان على الخريطة يتوقف تتبع موقعي حتى تبقى الخريطة على المكان (مثل خرائط Apple وقوقل).
    @Published var selectedPin: MapOverlaySet.Pin? {
        didSet { if selectedPin != nil { stopFollowing() } }
    }
    /// نتيجة بحث معروضة على الخريطة كعلامة مؤقتة (مثل نتائج خرائط Apple التي لا يُسمح بتخزينها)، حتى يحفظها المستخدم أو يغلقها.
    @Published var searchPin: MapOverlaySet.Pin? {
        didSet { if searchPin != nil { stopFollowing() } }
    }

    private func stopFollowing() {
        if followsUser { followsUser = false }
        if headingUp { headingUp = false }
    }
    @Published private(set) var command: MapCommand?
    /// عرض اتجاه القبلة (سطر القبلة في الشريط العلوي وخطها على الخريطة).
    @Published var showQibla = false
    @Published private(set) var commandID = 0

    init() {
        layer = MapLayer(rawValue: UserDefaults.standard.string(forKey: SettingsKeys.mapLayer) ?? "") ?? .standard
    }

    func send(_ c: MapCommand) {
        switch c {
        case .centerOnUser: followsUser = true; headingUp = false
        case .followHeading, .followCourse: followsUser = true; headingUp = true
        case .resetNorth: headingUp = false
        case .zoomIn, .zoomOut: break
        case .pitch(let on): is3D = on
        case .focus, .fit: followsUser = false; headingUp = false
        }
        command = c
        commandID += 1
    }

    var visibleBounds: (sw: CLLocationCoordinate2D, ne: CLLocationCoordinate2D)? {
        guard let r = visibleRegion else { return nil }
        let sw = CLLocationCoordinate2D(latitude: r.center.latitude - r.span.latitudeDelta / 2,
                                        longitude: r.center.longitude - r.span.longitudeDelta / 2)
        let ne = CLLocationCoordinate2D(latitude: r.center.latitude + r.span.latitudeDelta / 2,
                                        longitude: r.center.longitude + r.span.longitudeDelta / 2)
        return (sw, ne)
    }
}

/// التقريب التلقائي أثناء القيادة (مثل قوقل): يبتعد في الطريق الطويل الفاضي وعلى السرعات العالية،
/// ويقترب قبل المنعطف. القيمة مسافة الكاميرا بالمتر (MapKit)، وتُحوَّل لمستوى تكبير في MapLibre.
enum DrivingZoom {
    static func distance(speedKmh: Double?, toNextTurn: Double?) -> Double {
        let v = max(0, speedKmh ?? 0)
        var d: Double
        switch v {
        case ..<25: d = 500
        case ..<60: d = 700
        case ..<90: d = 1_000
        case ..<115: d = 1_400
        default: d = 1_800
        }
        if let t = toNextTurn {
            if t < 350 { d = min(d, 450) }
            else if t < 900 { d = min(d, 700) }
            else if t > 4_000, v >= 60 { d *= 1.25 }
        }
        return min(max(d, 400), 2_300)
    }

    /// مستوى تكبير MapLibre المقابل لمسافة الكاميرا (٧٠٠ م ≈ ١٦٫٥).
    static func zoomLevel(forDistance d: Double) -> Double {
        min(18, max(12, 16.5 - log2(d / 700)))
    }
}
