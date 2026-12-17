import UIKit
import CarPlay
import MapKit

/// جلسة الملاحة على شاشة السيارة (CPNavigationSession): تبدأ فور بدء الملاحة، وتعرض المناورة الحالية
/// والتي تليها، وتحدّث المسافة والوقت. مصدر الحقيقة هو حالة الملاحة المشتركة مع الهاتف.
///
/// قواعد ثابتة لتفادي توقف الإرشاد في السيارة:
/// - الجلسة تبدأ دائمًا بمناورة أولية (حتى قبل وصول أول قراءة GPS)، فلا تبقى السيارة على شاشة فارغة.
/// - لا نستخدم pauseTrip أبدًا: كانت توقف الإرشاد ولا يعود إلا بعد تغيّر نص التعليمة.
/// - كل تحديث للحالة يُطبَّق على الطابور الرئيسي فورًا (لا على RunLoop الذي يتوقف أثناء اللمس).
@MainActor
final class CarPlayGuidance {
    private unowned let mapTemplate: CPMapTemplate
    private let env = AppEnvironment.shared

    private(set) var session: CPNavigationSession?
    private var trip: CPTrip?
    private var revision: Int?
    private var maneuverKey = ""
    private var lastEstimates = Date.distantPast
    private var arrivedShown = false

    /// يُستدعى عند ظهور تنبيه يحتاج السائق (الوصول، الخط المباشر).
    var onAlert: ((_ title: String, _ subtitle: String, _ duration: TimeInterval) -> Void)?

    init(mapTemplate: CPMapTemplate) {
        self.mapTemplate = mapTemplate
    }

    var isActive: Bool { session != nil }

    /// يطابق الجلسة مع حالة الملاحة: يبدأ أو ينهي أو يحدّث.
    func sync(_ snap: NavigationSnapshot) {
        guard snap.isNavigating, let plan = snap.plan else {
            finish()
            return
        }
        if session == nil || revision != snap.planRevision {
            begin(plan: plan, revision: snap.planRevision)
        }
        guard let session else { return }

        if snap.status == .arrived {
            if !arrivedShown {
                arrivedShown = true
                let m = Self.maneuver(text: "وصلت إلى \(plan.destination.name)", symbol: Self.turnImage(nil), distance: 0)
                session.upcomingManeuvers = [m]
                maneuverKey = "arrived"
                onAlert?("وصلت إلى الوجهة", plan.destination.name, 8)
            }
            return
        }
        arrivedShown = false

        let here = env.location.location?.coordinate
        let maneuvers = Self.maneuvers(for: snap, here: here, heading: env.location.currentHeadingDegrees)
        guard let first = maneuvers.first else { return }
        if first.key != maneuverKey {
            maneuverKey = first.key
            session.upcomingManeuvers = maneuvers.map(\.maneuver)
            lastEstimates = .distantPast
        }
        // المسافة والوقت: مرة كل ثانية على الأكثر
        guard Date().timeIntervalSince(lastEstimates) >= 1, let current = session.upcomingManeuvers.first else { return }
        lastEstimates = Date()
        session.updateEstimates(CPTravelEstimates(distanceRemaining: Self.measure(first.distance), timeRemaining: 0), for: current)
        if let trip, let p = snap.progress {
            mapTemplate.update(CPTravelEstimates(distanceRemaining: Self.measure(p.remainingDistance),
                                                 timeRemaining: p.estimatedSeconds ?? 0),
                               for: trip, with: .default)
        }
    }

    /// انتهت الملاحة (أو انقطعت السيارة): تُغلق الجلسة على شاشة السيارة فقط.
    func finish(cancelled: Bool = false) {
        guard let session else { return }
        CarPlayConnectionMonitor.shared.log(cancelled ? "إغلاق جلسة الملاحة في السيارة (انقطاع)" : "انتهاء جلسة الملاحة في السيارة")
        #if DEBUG
        NSLog("CarPlayGuidance finish cancelled=%d", cancelled ? 1 : 0)
        #endif
        if cancelled { session.cancelTrip() } else { session.finishTrip() }
        self.session = nil
        trip = nil
        revision = nil
        maneuverKey = ""
        arrivedShown = false
    }

    /// السائق ألغى من واجهة السيارة: الجلسة انتهت من جهة النظام.
    func systemCancelled() {
        #if DEBUG
        NSLog("CarPlayGuidance systemCancelled")
        #endif
        session = nil
        trip = nil
        revision = nil
        maneuverKey = ""
    }

    private func begin(plan: NavigationPlan, revision: Int) {
        if let session { session.cancelTrip() }
        mapTemplate.hideTripPreviews()
        let trip = Self.trip(for: plan, from: env.location.location?.coordinate)
        self.trip = trip
        let s = mapTemplate.startNavigationSession(for: trip)
        session = s
        self.revision = revision
        maneuverKey = ""
        arrivedShown = false
        // مناورة أولية فورية: لا تظهر السيارة شاشة فارغة حتى أول قراءة موقع
        let initial = Self.maneuver(text: "توجّه إلى \(plan.destination.name)", symbol: Self.turnImage(0), distance: 0)
        s.upcomingManeuvers = [initial]
        CarPlayConnectionMonitor.shared.log("بدء جلسة ملاحة إلى \(plan.destination.name)")
        if plan.mode == .direct {
            onAlert?("إرشاد بخط مباشر", "يوضح الاتجاه والمسافة فقط وليس طريقًا مضمونًا. انتبه للتضاريس.", 8)
        }
    }

    // MARK: - بناء المناورات (منطق خالص قابل للاختبار)

    struct Item {
        let key: String
        let distance: Double
        let maneuver: CPManeuver
    }

    static func maneuvers(for snap: NavigationSnapshot, here: CLLocationCoordinate2D?, heading: Double?) -> [Item] {
        // على الطريق: المناورة الحالية والتي تليها
        if let route = snap.roadRoute, let step = snap.currentRoadStep {
            let d = here.map { GeoMath.distance($0, step.endCoordinate) } ?? step.distance
            var list = [Item(key: "road|\(snap.roadStepIndex)|\(step.instruction)", distance: d,
                             maneuver: maneuver(text: step.instruction, symbol: turnImage(step.turnAngle), distance: d))]
            let ni = snap.roadStepIndex + 1
            if ni < route.steps.count {
                let n = route.steps[ni]
                list.append(Item(key: "next", distance: n.distance,
                                 maneuver: maneuver(text: n.instruction, symbol: turnImage(n.turnAngle), distance: n.distance)))
            }
            return list
        }
        // خط مباشر (أو بعد نهاية الطريق إلى البر): سهم يدور باتجاه الهدف
        guard let p = snap.progress else { return [] }
        let relative: Double? = {
            if let here, let heading { return GeoMath.angleDelta(from: heading, to: GeoMath.bearing(from: here, to: p.target.coordinate)) }
            return p.relativeBearing
        }()
        // يتغير السهم كل ٢٠ درجة فقط حتى لا يرتجف
        let bucket = Int(((relative ?? 0) / 20).rounded())
        let text = snap.instruction.isEmpty ? "توجّه إلى \(p.target.name)" : snap.instruction
        let detail = "\(Fmt.bearing(p.bearingToTarget))"
        let m = maneuver(text: text, detail: detail, symbol: arrowImage(relative: Double(bucket) * 20), distance: p.distanceToTarget)
        return [Item(key: "direct|\(p.targetIndex)|\(bucket)|\(text)", distance: p.distanceToTarget, maneuver: m)]
    }

    static func trip(for plan: NavigationPlan, from here: CLLocationCoordinate2D?) -> CPTrip {
        let originCoord = here ?? plan.origin?.coordinate ?? plan.destination.coordinate
        let origin = MKMapItem(placemark: MKPlacemark(coordinate: originCoord))
        origin.name = "موقعي"
        let dest = MKMapItem(placemark: MKPlacemark(coordinate: plan.destination.coordinate))
        dest.name = plan.destination.name
        let summary = plan.mode == .direct ? "خط مباشر \(Fmt.distance(GeoMath.distance(originCoord, plan.destination.coordinate)))"
                                           : "عبر الطرق"
        let info = plan.mode == .direct ? ["إرشاد جغرافي وليس طريقًا مضمونًا"] : ["تعليمات الطرق"]
        let choice = CPRouteChoice(summaryVariants: [summary], additionalInformationVariants: info, selectionSummaryVariants: [summary])
        return CPTrip(origin: origin, destination: dest, routeChoices: [choice])
    }

    static func maneuver(text: String, detail: String? = nil, symbol: UIImage, distance: Double) -> CPManeuver {
        let m = CPManeuver()
        m.instructionVariants = detail.map { [text + " · " + $0, text] } ?? [text]
        m.symbolImage = symbol
        m.initialTravelEstimates = CPTravelEstimates(distanceRemaining: measure(distance), timeRemaining: 0)
        return m
    }

    /// المسافة بوحدة مناسبة للقراءة السريعة: كم بعد الكيلومتر الأول، ومتر مقرّب قبله.
    nonisolated static func measure(_ m: Double) -> Measurement<UnitLength> {
        if m >= 1000 {
            let km = m / 1000
            return Measurement(value: km < 10 ? (km * 10).rounded() / 10 : km.rounded(), unit: .kilometers)
        }
        return Measurement(value: max(0, (m / 10).rounded() * 10), unit: .meters)
    }

    /// رمز المناورة على الطريق حسب زاوية الانعطاف (موجبة لليمين)، وعلم الوصول عند nil.
    static func turnImage(_ angle: Double?) -> UIImage {
        let name: String
        switch angle {
        case nil: name = "flag.checkered"
        case let a? where abs(a) < 20: name = "arrow.up"
        case let a? where abs(a) < 60: name = a > 0 ? "arrow.up.right" : "arrow.up.left"
        case let a? where abs(a) < 150: name = a > 0 ? "arrow.turn.up.right" : "arrow.turn.up.left"
        case let a?: name = a > 0 ? "arrow.uturn.right" : "arrow.uturn.left"
        }
        let config = UIImage.SymbolConfiguration(pointSize: 44, weight: .bold)
        let img = UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "arrow.up", withConfiguration: config)!
        return img.withTintColor(.white, renderingMode: .alwaysOriginal)
    }

    /// سهم يدور حسب الاتجاه النسبي للهدف (للإرشاد بالخط المباشر).
    static func arrowImage(relative: Double) -> UIImage {
        let size = CGSize(width: 64, height: 64)
        let config = UIImage.SymbolConfiguration(pointSize: 44, weight: .bold)
        let symbol = UIImage(systemName: "arrow.up", withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            guard let symbol else { return }
            let cg = ctx.cgContext
            cg.translateBy(x: size.width / 2, y: size.height / 2)
            cg.rotate(by: CGFloat(relative * .pi / 180))
            let s = symbol.size
            symbol.draw(in: CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height))
        }
    }
}
