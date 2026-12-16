import Foundation
import CoreLocation
import Combine

enum NavigationStatus: Equatable {
    case idle
    case active
    case arrived
}

/// لقطة موحّدة لحالة الملاحة تستهلكها واجهة الآيفون/الآيباد وواجهة CarPlay معًا،
/// فيرى السائق في السيارة الوجهة والتقدم نفسيهما الظاهرين في الهاتف.
struct NavigationSnapshot: Equatable {
    var status: NavigationStatus = .idle
    var plan: NavigationPlan?
    var progress: NavigationProgress?
    var instruction: String = ""
    var roadRoute: RoadRoute?
    var roadStepIndex: Int = 0
    /// موضع السائق على خط الطريق (لتلوين الجزء المقطوع بالرمادي).
    var roadProgressIndex: Int = 0
    var notice: String?
    /// يزيد مع كل تغيير في الخطة لتعرف CarPlay متى تعيد إنشاء رحلة جديدة.
    var planRevision: Int = 0

    var isNavigating: Bool { status != .idle }
    var currentRoadStep: RoadStep? {
        guard let r = roadRoute, roadStepIndex < r.steps.count else { return nil }
        return r.steps[roadStepIndex]
    }

    /// تجاوز نهاية الطريق المعروف إلى وجهة في البر (الإرشاد بعدها بخط مستقيم).
    var isPastRoadEnd: Bool {
        guard isNavigating, status != .arrived, let r = roadRoute, r.offRoadTail > 0 else { return false }
        return roadStepIndex >= r.steps.count
    }
}

/// معاينة الطرق قبل الانطلاق (مثل Google Maps): الطرق البديلة واختيار أحدها أو الخط المباشر.
struct RoutePreview: Equatable {
    var destination: Waypoint
    var routes: [RoadRoute] = []
    var selected: Int = 0
    var loading = true
    var error: String?
    /// اقتراح تنزيل طرق الملاحة لهذه المنطقة.
    var suggestedRegion: String?
    var tripID: UUID?
    var selectedRoute: RoadRoute? { routes.indices.contains(selected) ? routes[selected] : nil }
}

/// مدير الملاحة المشترك (مصدر الحقيقة الوحيد) بين الآيفون وCarPlay داخل نفس العملية.
@MainActor
final class SharedNavigationState: ObservableObject {
    static let shared = SharedNavigationState()

    @Published private(set) var snapshot = NavigationSnapshot()
    @Published private(set) var preview: RoutePreview?
    private var previewTask: Task<Void, Never>?

    private weak var location: LocationManager?
    private var subscription: AnyCancellable?
    private var lastRouteRequest = Date.distantPast
    private var offRouteCount = 0
    private var routingTask: Task<Void, Never>?
    private let storeKey = "activeNavigationPlan"
    private static let backgroundReason = "navigation"

    private init() {}

    func attach(location: LocationManager) {
        self.location = location
        subscription = location.locationPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] loc in self?.update(with: loc) }
        restorePersistedPlan()
    }

    var plan: NavigationPlan? { snapshot.plan }

    // MARK: - التحكم

    // MARK: - المعاينة قبل الانطلاق

    /// يعرض الطرق المتاحة إلى الوجهة مع الخط المباشر، ولا تبدأ الملاحة حتى يختار المستخدم.
    func previewRoutes(to destination: Waypoint, tripID: UUID? = nil) {
        previewTask?.cancel()
        preview = RoutePreview(destination: destination, tripID: tripID)
        guard let from = location?.location?.coordinate else {
            preview?.loading = false
            preview?.error = "بانتظار تحديد موقعك."
            return
        }
        previewTask = Task { [weak self] in
            do {
                let list = try await RoadRoutingService.routes(from: from, to: destination.coordinate)
                guard let self, !Task.isCancelled, self.preview?.destination.id == destination.id else { return }
                self.preview?.routes = list
                self.preview?.selected = 0
                self.preview?.loading = false
            } catch {
                guard let self, !Task.isCancelled, self.preview?.destination.id == destination.id else { return }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-DemoRoad") {
                    self.preview?.routes = [RoadRoutingService.sampleRoute()]
                    self.preview?.loading = false
                    return
                }
                #endif
                self.preview?.loading = false
                self.preview?.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if case OfflineRouter.RouterError.noGraph = error {
                    self.preview?.suggestedRegion = RouteGraphStore.shared.suggestedRegion(for: from, destination.coordinate)?.id
                }
            }
        }
    }

    /// أثناء القيادة: يعرض الطرق الثلاثة المقترحة من موقعك الحالي إلى الوجهة دون إيقاف الملاحة.
    var canShowAlternatives: Bool { snapshot.isNavigating && snapshot.plan?.waypoints.isEmpty == true }

    func previewAlternatives() {
        guard canShowAlternatives, let plan = snapshot.plan else { return }
        previewRoutes(to: plan.destination, tripID: plan.tripID)
    }

    func selectPreviewRoute(_ i: Int) { if preview?.routes.indices.contains(i) == true { preview?.selected = i } }

    func cancelPreview() { previewTask?.cancel(); preview = nil }

    /// يبدأ الملاحة من المعاينة: بالطريق المختار أو بالخط المباشر.
    func startFromPreview(mode: GuidanceMode) {
        guard let p = preview else { return }
        let origin = location?.location.map { Waypoint(name: "موقعي", coordinate: $0.coordinate) }
        let route = mode == .road ? p.selectedRoute : nil
        preview = nil
        start(NavigationPlan(origin: origin, waypoints: [], destination: p.destination, mode: route == nil ? .direct : .road,
                             tripID: p.tripID), presetRoute: route)
    }

    func start(_ plan: NavigationPlan) { start(plan, presetRoute: nil) }

    func start(_ plan: NavigationPlan, presetRoute: RoadRoute?) {
        var s = NavigationSnapshot()
        s.status = .active
        s.plan = plan
        s.planRevision = snapshot.planRevision + 1
        if plan.mode == .direct {
            s.notice = "إرشاد بخط مباشر: يوضح الاتجاه والمسافة فقط، وليس طريقًا مضمونًا للقيادة. انتبه للتضاريس."
        }
        snapshot = s
        persist(plan, targetIndex: 0)
        RecentDestinations.record(plan.destination)
        location?.requestFullAccuracyIfNeeded()
        location?.beginBackgroundUpdates(reason: Self.backgroundReason)
        if let route = presetRoute {
            // الطريق المختار من المعاينة: نستخدمه مباشرة دون حساب جديد
            snapshot.roadRoute = route
            snapshot.notice = nil
            lastRouteRequest = Date()
            snapshot.roadStepIndex = location?.location.map {
                RoadRoutingService.currentStepIndex(steps: route.steps, from: 0, at: $0.coordinate)
            } ?? 0
        }
        if let loc = location?.location { update(with: loc) }
        if plan.mode == .road, presetRoute == nil { requestRoadRoute(force: true) }
    }

    /// يبدأ الملاحة إلى نقطة واحدة من الموقع الحالي.
    func navigate(to destination: Waypoint, mode: GuidanceMode = .direct, tripID: UUID? = nil) {
        let origin = location?.location.map { Waypoint(name: "موقعي", coordinate: $0.coordinate) }
        start(NavigationPlan(origin: origin, waypoints: [], destination: destination, mode: mode, tripID: tripID))
    }

    func stop() {
        routingTask?.cancel()
        arrivalTask?.cancel()
        let rev = snapshot.planRevision + 1
        snapshot = NavigationSnapshot()
        snapshot.planRevision = rev
        UserDefaults.standard.removeObject(forKey: storeKey)
        location?.endBackgroundUpdates(reason: Self.backgroundReason)
    }

    func skipToNextTarget() {
        guard let plan = snapshot.plan, let p = snapshot.progress else { return }
        guard p.targetIndex + 1 < plan.targets.count else { return }
        setTarget(p.targetIndex + 1)
    }

    func setMode(_ mode: GuidanceMode) {
        guard var plan = snapshot.plan, plan.mode != mode else { return }
        plan.mode = mode
        start(plan)
    }

    // MARK: - التحديث

    private func setTarget(_ index: Int) {
        guard let plan = snapshot.plan, let loc = location?.location else { return }
        snapshot.roadRoute = nil
        snapshot.roadStepIndex = 0
        snapshot.roadProgressIndex = 0
        let p = NavigationEngine.progress(plan: plan, targetIndex: index, current: loc.coordinate,
                                          heading: location?.currentHeadingDegrees, speed: speed(of: loc))
        snapshot.progress = p
        snapshot.instruction = NavigationEngine.instruction(for: p)
        snapshot.status = .active
        persist(plan, targetIndex: index)
        if plan.mode == .road { requestRoadRoute(force: true) }
    }

    private func update(with loc: CLLocation) {
        guard let plan = snapshot.plan, snapshot.status != .idle else { return }
        let index = snapshot.progress?.targetIndex ?? persistedTargetIndex()
        let ahead = NavigationEngine.skipAhead(plan: plan, targetIndex: index, current: loc.coordinate)
        if ahead != index { setTarget(ahead); return }
        var p = NavigationEngine.progress(plan: plan, targetIndex: index, current: loc.coordinate,
                                          heading: location?.currentHeadingDegrees, speed: speed(of: loc))
        if NavigationEngine.hasArrived(p, accuracy: loc.horizontalAccuracy) {
            if p.isFinalTarget {
                snapshot.progress = p
                if snapshot.status != .arrived { scheduleArrivalEnd() }
                snapshot.status = .arrived
                snapshot.instruction = "وصلت إلى \(p.target.name)"
                return
            } else {
                setTarget(index + 1)
                return
            }
        }
        if snapshot.status == .arrived, p.distanceToTarget > NavigationEngine.arrivalRadius * 3 {
            snapshot.status = .active
        }
        // تعليمات الطريق إن وجدت
        if let route = snapshot.roadRoute {
            advanceRoadStep(route: route, current: loc.coordinate)
            let pi = RoadRoutingService.progressIndex(on: route.coordinates, from: snapshot.roadProgressIndex, at: loc.coordinate)
            if pi != snapshot.roadProgressIndex { snapshot.roadProgressIndex = pi }
            // تحديث الطريق كل 5 دقائق (قد يظهر طريق أسرع)، والحساب داخل الجوال لا يحتاج إنترنت
            if Date().timeIntervalSince(lastRouteRequest) > 300 { requestRoadRoute(force: false, minInterval: 300) }
            if let step = snapshot.currentRoadStep {
                snapshot.instruction = step.instruction
            } else {
                snapshot.instruction = NavigationEngine.instruction(for: p)
            }
            // الخروج عن المسار: قراءتان متتاليتان بعيدتان (تجنب إعادة الحساب بسبب قفزة GPS)، ثم إعادة الحساب خلال ثوانٍ
            // بعد نهاية الطريق إلى وجهة في البر يكون الابتعاد عن الطريق مقصودًا، فلا يُعاد الحساب
            let pastRoadEnd = route.offRoadTail > 0 && snapshot.roadStepIndex >= route.steps.count
            if !pastRoadEnd, offRoute(route, loc.coordinate), loc.horizontalAccuracy < 50 {
                offRouteCount += 1
                if offRouteCount >= 2 { requestRoadRoute(force: false, minInterval: 8) }
            } else {
                offRouteCount = 0
            }
            // المسافة والوقت المتبقيان على الطريق نفسه (لا بالخط المباشر)
            let remaining = pastRoadEnd ? p.distanceToTarget
                : Self.remainingRoadDistance(route: route, stepIndex: snapshot.roadStepIndex, at: loc.coordinate)
            if pastRoadEnd {
                // في البر: تقدير بسرعة ٣٠ كم/س تقريبًا
                p.remainingDistance = remaining
                p.estimatedSeconds = remaining / 8.3
            } else if remaining > 0 {
                p.remainingDistance = remaining
                p.estimatedSeconds = route.distance > 0 ? route.expectedTravelTime * min(1, remaining / route.distance) : nil
            } else {
                p.estimatedSeconds = route.expectedTravelTime
            }
        } else {
            snapshot.instruction = NavigationEngine.instruction(for: p)
        }
        snapshot.progress = p
    }

    private func speed(of loc: CLLocation) -> Double? { loc.speed >= 0 ? loc.speed : nil }

    private func advanceRoadStep(route: RoadRoute, current: CLLocationCoordinate2D) {
        let i = RoadRoutingService.currentStepIndex(steps: route.steps, from: snapshot.roadStepIndex, at: current)
        if i != snapshot.roadStepIndex { snapshot.roadStepIndex = i }
    }

    private func offRoute(_ route: RoadRoute, _ c: CLLocationCoordinate2D) -> Bool {
        // أقرب مسافة إلى أي قطعة من خط الطريق أبعد من 150 م
        let pts = route.coordinates
        guard pts.count > 1 else { return false }
        let stride = max(1, pts.count / 600)
        var i = 0
        while i < pts.count - 1 {
            let j = min(pts.count - 1, i + stride)
            if RoadRoutingService.segmentDistance(c, pts[i], pts[j]) < 150 { return false }
            i = j
        }
        return true
    }

    /// المسافة المتبقية على الطريق: حتى نهاية الخطوة الحالية ثم بقية الخطوات.
    nonisolated static func remainingRoadDistance(route: RoadRoute, stepIndex: Int, at c: CLLocationCoordinate2D) -> Double {
        guard stepIndex < route.steps.count else { return 0 }
        let current = GeoMath.distance(c, route.steps[stepIndex].endCoordinate)
        return current + route.steps.dropFirst(stepIndex + 1).reduce(0) { $0 + $1.distance } + route.offRoadTail
    }

    /// عند عودة الإنترنت أثناء ملاحة «عبر الطرق» بلا مسار: يُحسب المسار فورًا.
    func networkBecameAvailable() {
        guard snapshot.isNavigating, snapshot.plan?.mode == .road, snapshot.roadRoute == nil else { return }
        requestRoadRoute(force: true)
    }

    private func requestRoadRoute(force: Bool, minInterval: TimeInterval = 30) {
        guard let from = location?.location?.coordinate, let target = snapshot.progress?.target ?? snapshot.plan?.targets.first else { return }
        guard force || Date().timeIntervalSince(lastRouteRequest) > minInterval else { return }
        offRouteCount = 0
        lastRouteRequest = Date()
        routingTask?.cancel()
        let revision = snapshot.planRevision
        routingTask = Task { [weak self] in
            do {
                let route = try await RoadRoutingService.route(from: from, to: target.coordinate)
                guard let self, !Task.isCancelled, self.snapshot.planRevision == revision else { return }
                self.snapshot.roadRoute = route
                self.snapshot.roadProgressIndex = 0
                self.snapshot.roadStepIndex = self.location?.location.map {
                    RoadRoutingService.currentStepIndex(steps: route.steps, from: 0, at: $0.coordinate)
                } ?? 0
                self.snapshot.notice = nil
            } catch {
                guard let self, !Task.isCancelled, self.snapshot.planRevision == revision else { return }
                #if DEBUG
                // لقطات الشاشة على المحاكي فقط: خدمة اتجاهات Apple غير متاحة هناك، فيُستخدم مسار نموذجي
                if ProcessInfo.processInfo.arguments.contains("-DemoRoad") {
                    let sample = RoadRoutingService.sampleRoute()
                    self.snapshot.roadRoute = sample
                    self.snapshot.roadStepIndex = self.location?.location.map {
                        RoadRoutingService.currentStepIndex(steps: sample.steps, from: 0, at: $0.coordinate)
                    } ?? 0
                    self.snapshot.notice = nil
                    return
                }
                #endif
                self.snapshot.roadRoute = nil
                self.snapshot.notice = error.localizedDescription
            }
        }
    }

    // MARK: - الاستمرارية بعد إعادة التشغيل

    private struct Persisted: Codable { var plan: NavigationPlan; var targetIndex: Int; var savedAt: Date? }

    /// بعد الوصول للوجهة النهائية تنتهي الملاحة تلقائيًا بعد دقيقتين (ما لم يبتعد المستخدم ويرجع الإرشاد)،
    /// حتى لا يبقى التطبيق يستخدم الموقع في الخلفية بعد انتهاء المشوار.
    nonisolated static let arrivalEndDelay: TimeInterval = 120
    /// الملاحة المحفوظة لا تُستعاد إذا مر عليها أكثر من ٦ ساعات (مشوار انتهى ولم يُضغط «إنهاء»).
    nonisolated static let restoreMaxAge: TimeInterval = 6 * 3600

    private var arrivalTask: Task<Void, Never>?

    private func scheduleArrivalEnd() {
        arrivalTask?.cancel()
        let rev = snapshot.planRevision
        arrivalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.arrivalEndDelay))
            guard let self, !Task.isCancelled, self.snapshot.planRevision == rev, self.snapshot.status == .arrived else { return }
            self.stop()
        }
    }

    nonisolated static func shouldRestore(savedAt: Date?, now: Date = Date()) -> Bool {
        guard let savedAt else { return false }
        return now.timeIntervalSince(savedAt) < restoreMaxAge
    }

    private func persist(_ plan: NavigationPlan, targetIndex: Int) {
        if let data = try? JSONEncoder().encode(Persisted(plan: plan, targetIndex: targetIndex, savedAt: Date())) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    private func persistedTargetIndex() -> Int {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let p = try? JSONDecoder().decode(Persisted.self, from: data) else { return 0 }
        return p.targetIndex
    }

    private func restorePersistedPlan() {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let p = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        guard Self.shouldRestore(savedAt: p.savedAt) else {
            UserDefaults.standard.removeObject(forKey: storeKey)
            return
        }
        var s = NavigationSnapshot()
        s.status = .active
        s.plan = p.plan
        s.planRevision = 1
        s.notice = "تمت استعادة الملاحة النشطة من الجلسة السابقة."
        snapshot = s
        location?.beginBackgroundUpdates(reason: Self.backgroundReason)
        if p.plan.mode == .road { requestRoadRoute(force: true) }
    }
}
