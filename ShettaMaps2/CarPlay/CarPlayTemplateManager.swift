import UIKit
import CarPlay
import MapKit
import Combine
import SwiftData

/// يدير واجهة CarPlay الرئيسية: قالب الخريطة وأزراره، ومعاينة الوجهة قبل الانطلاق، وجلسة الملاحة.
///
/// للواجهة ثلاث حالات فقط:
/// - تصفح: الخريطة تتبع موقعك، وأزرار الوجهات والبحث والطبقات والمزيد.
/// - معاينة: تظهر الوجهة وزر «ابدأ» فورًا، وطرق السيارة تُضاف حين تجهز دون انتظارها.
/// - ملاحة: جلسة ملاحة رسمية بالمناورات والمسافة والوقت (CarPlayGuidance)، وزر «إنهاء».
@MainActor
final class CarPlayTemplateManager: NSObject {
    let interfaceController: CPInterfaceController
    let mapViewController: CarPlayMapViewController
    let mapTemplate = CPMapTemplate()
    let env = AppEnvironment.shared
    private(set) lazy var guidance = CarPlayGuidance(mapTemplate: mapTemplate)

    /// الوجهة المعروضة للمعاينة قبل بدء الملاحة.
    var previewWaypoint: Waypoint?
    /// طرق السيارة المحسوبة للمعاينة الحالية.
    var previewRoutes: [RoadRoute] = []
    private var previewTask: Task<Void, Never>?
    /// سبب عدم توفر طرق السيارة للمعاينة الحالية (يظهر تحت خيار «خط مباشر»).
    private var previewNote: String?

    /// قوائم مفتوحة تُحدَّث في مكانها.
    weak var layersTemplate: CPListTemplate?
    weak var regionsTemplate: CPListTemplate?
    weak var moreTemplate: CPListTemplate?
    weak var kindsTemplate: CPListTemplate?
    var cancellables = Set<AnyCancellable>()

    private var lastWeakAlert = Date.distantPast
    private var barState: String?
    private var waitingForFix = false

    init(interfaceController: CPInterfaceController, window: CPWindow) {
        self.interfaceController = interfaceController
        self.mapViewController = CarPlayMapViewController(role: .main)
        super.init()
        window.rootViewController = mapViewController

        mapTemplate.mapDelegate = self
        mapTemplate.automaticallyHidesNavigationBar = false
        mapTemplate.hidesButtonsWithNavigationBar = false
        mapTemplate.guidanceBackgroundColor = UIColor(red: 0.33, green: 0.21, blue: 0.11, alpha: 1)
        mapTemplate.tripEstimateStyle = .dark
        guidance.onAlert = { [weak self] title, subtitle, duration in
            self?.presentAlert(title: title, subtitle: subtitle, duration: duration)
        }
        updateMapButtons()
        updateBarButtons()

        interfaceController.setRootTemplate(mapTemplate, animated: false, completion: { _, _ in })
        env.location.setAutomotive(true)
        env.location.beginBackgroundUpdates(reason: "carplay")
        bind()
        #if DEBUG
        Self.debugCurrent = self
        #endif
        // ملاحة بدأت على الهاتف قبل الاتصال: تظهر في السيارة فورًا
        guidance.sync(env.navigation.snapshot)
        updateBarButtons()
        checkLocationAccess()
        #if DEBUG
        // لقطات شاشة آلية: فتح قائمة محددة بعد الاتصال
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-CarPlayScreen"), i + 1 < args.count {
            let screen = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.debugOpen(screen) }
        }
        #endif
    }

    #if DEBUG
    /// آخر مدير أنشأه اتصال CarPlay (للفحص الآلي: يكشف إن أُعيد الاتصال أثناء الفحص).
    static weak var debugCurrent: CarPlayTemplateManager?
    private func debugOpen(_ screen: String) {
        switch screen {
        case "layers": showLayers()
        case "more": showMore()
        case "destinations": showDestinations()
        case "nearby": showNearbyKinds()
        case "rawdah": showNearby(.rawdah)
        case "regions": showRegions()
        case "preview":
            if let e = SearchService.shared.nearest(.rawdah, to: env.location.location?.coordinate
                ?? CLLocationCoordinate2D(latitude: 25.38, longitude: 47.25), count: 1).first?.0 {
                preview(Waypoint(name: e.name, coordinate: .init(latitude: e.lat, longitude: e.lon)))
            }
        case "selftest": runSelfTest()
        case "pan":
            mapViewController.beginPan()
            mapViewController.updatePan(CGPoint(x: 220, y: 0), velocity: .zero)
        default: break
        }
    }
    #endif

    func disconnect() {
        // الجلسة على CarPlay تنتهي، لكن حالة الملاحة على الهاتف تبقى كما هي
        cancellables.removeAll()
        previewTask?.cancel()
        previewTask = nil
        guidance.finish(cancelled: true)
        env.location.setAutomotive(false)
        env.location.endBackgroundUpdates(reason: "carplay")
    }

    // MARK: - الموقع

    /// إذن الموقع لا يُطلب من شاشة السيارة، فنوضح للسائق ما يفعله على الجوال بدل خريطة صامتة.
    private func checkLocationAccess() {
        let loc = env.location
        if loc.isDenied {
            presentAlert(title: "الموقع غير مسموح",
                         subtitle: "من إعدادات الجوال اسمح لسَمْت بالوصول إلى موقعك.", duration: 10)
        } else if !loc.isAuthorized {
            presentAlert(title: "افتح سَمْت في الجوال",
                         subtitle: "اسمح بالوصول إلى موقعك مرة واحدة حتى يظهر على الخريطة.", duration: 10)
        } else if loc.location == nil {
            waitingForFix = true
            // تنبيه واحد فقط إذا تأخرت أول قراءة
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self, self.waitingForFix, self.env.location.location == nil else { return }
                self.presentAlert(title: "بانتظار إشارة GPS",
                                  subtitle: "يظهر موقعك فور وصول أول قراءة.", duration: 6)
            }
        }
    }

    // MARK: - الأزرار

    private var isPanning = false

    /// أزرار الخريطة. في وضع التحريك تُخفي السيارة بعض الأزرار، فنبقي التكبير والتصغير وزر الخروج فقط
    /// حتى لا يختفي زر التكبير بعد استخدام الأسهم.
    func updateMapButtons() {
        let zoomIn = CPMapButton { [weak self] _ in self?.mapViewController.zoom(in: true) }
        zoomIn.image = UIImage(systemName: "plus.magnifyingglass")
        let zoomOut = CPMapButton { [weak self] _ in self?.mapViewController.zoom(in: false) }
        zoomOut.image = UIImage(systemName: "minus.magnifyingglass")
        if isPanning {
            let done = CPMapButton { [weak self] _ in self?.mapTemplate.dismissPanningInterface(animated: true) }
            done.image = UIImage(systemName: "checkmark")
            mapTemplate.mapButtons = [zoomIn, zoomOut, done]
        } else {
            let recenter = CPMapButton { [weak self] _ in self?.mapViewController.recenter() }
            recenter.image = UIImage(systemName: "location.fill")
            let pan = CPMapButton { [weak self] _ in self?.mapTemplate.showPanningInterface(animated: true) }
            pan.image = UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            mapTemplate.mapButtons = [recenter, zoomIn, zoomOut, pan]
        }
    }

    /// أزرار الشريط العلوي حسب الحالة: بحد أقصى زران في كل جهة (قيد CarPlay).
    func updateBarButtons() {
        let state = previewWaypoint != nil ? "preview" : (env.navigation.snapshot.isNavigating ? "nav" : "browse")
        guard state != barState else { return }
        barState = state
        let destinations = CPBarButton(title: "الوجهات") { [weak self] _ in self?.showDestinations() }
        let search = CPBarButton(title: "بحث") { [weak self] _ in self?.showSearch() }
        let layers = CPBarButton(title: "الطبقات") { [weak self] _ in self?.showLayers() }
        let more = CPBarButton(title: "المزيد") { [weak self] _ in self?.showMore() }
        switch state {
        case "preview":
            let cancel = CPBarButton(title: "إلغاء") { [weak self] _ in self?.cancelPreview() }
            mapTemplate.leadingNavigationBarButtons = [destinations, search]
            mapTemplate.trailingNavigationBarButtons = [cancel]
        case "nav":
            let end = CPBarButton(title: "إنهاء") { [weak self] _ in self?.confirmEndNavigation() }
            mapTemplate.leadingNavigationBarButtons = [destinations, layers]
            mapTemplate.trailingNavigationBarButtons = [end, more]
        default:
            mapTemplate.leadingNavigationBarButtons = [destinations, search]
            mapTemplate.trailingNavigationBarButtons = [layers, more]
        }
    }

    // MARK: - المزامنة

    private func bind() {
        // الطابور الرئيسي وليس RunLoop.main: RunLoop يؤجل التحديثات أثناء لمس الشاشة أو تدوير المقبض
        env.navigation.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snap in self?.navigationChanged(snap) }
            .store(in: &cancellables)

        env.location.locationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.waitingForFix = false }
            .store(in: &cancellables)

        env.location.locationPublisher
            .throttle(for: .seconds(15), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.checkGPSQuality() }
            .store(in: &cancellables)

        // سمح المستخدم بالموقع من الجوال أثناء الاتصال: نبدأ التحديثات ونعيد التمركز
        env.location.$authorization
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.env.location.isAuthorized else { return }
                self.env.location.start()
                self.env.location.beginBackgroundUpdates(reason: "carplay")
                self.mapViewController.recenter()
            }
            .store(in: &cancellables)

        // تنبيه تجاوز السرعة: تنبيه ملاحي قصير من قوالب CarPlay (لا يُرسم شيء فوق الخريطة)
        SpeedLimitStore.shared.alerts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] limit in self?.presentSpeedAlert(limit) }
            .store(in: &cancellables)

        // تقدم تنزيل الخرائط يظهر مباشرة في القوائم المفتوحة
        env.offlineMaps.$regions
            .throttle(for: .seconds(2), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                self?.reloadRegions()
                self?.reloadLayers()
            }
            .store(in: &cancellables)
    }

    private func navigationChanged(_ snap: NavigationSnapshot) {
        // بدأت ملاحة (من الهاتف مثلًا) أثناء معاينة وجهة: تُلغى المعاينة
        if snap.isNavigating, previewWaypoint != nil { endPreview() }
        guidance.sync(snap)
        updateBarButtons()
    }

    // MARK: - معاينة الوجهة

    /// يعرض الوجهة فورًا مع زر «ابدأ». الخط المباشر متاح دائمًا، وطرق السيارة تُضاف حين يكتمل حسابها.
    /// أثناء ملاحة نشطة يطلب تأكيد تغيير الوجهة.
    func preview(_ w: Waypoint) {
        // الرجوع للخريطة فقط إن كانت هناك قائمة مفتوحة (الرجوع من الخريطة نفسها يُسقط التطبيق)
        if interfaceController.templates.count > 1 {
            interfaceController.popToRootTemplate(animated: true, completion: { _, _ in })
        }
        if env.navigation.snapshot.isNavigating {
            let change = CPAlertAction(title: "تغيير الوجهة", style: .default) { [weak self] _ in
                self?.interfaceController.dismissTemplate(animated: true, completion: { _, _ in })
                self?.env.navigation.navigate(to: w)
            }
            let cancel = CPAlertAction(title: "إلغاء", style: .cancel) { [weak self] _ in
                self?.interfaceController.dismissTemplate(animated: true, completion: { _, _ in })
            }
            interfaceController.presentTemplate(CPAlertTemplate(titleVariants: ["الملاحة إلى \(w.name)؟"], actions: [change, cancel]),
                                                animated: true, completion: { _, _ in })
            return
        }
        previewTask?.cancel()
        previewWaypoint = w
        previewRoutes = []
        previewNote = nil
        mapViewController.showPreview(w.coordinate)
        updateBarButtons()
        guard let here = env.location.location?.coordinate else {
            // دون موقع لا يُحسب طريق، لكن الخط المباشر يبدأ ويتحدث فور وصول الإشارة
            previewNote = "بانتظار موقعك"
            showTripPreview(loading: false)
            return
        }
        showTripPreview(loading: true)
        let id = w.id
        previewTask = Task { [weak self] in
            let result = await Self.routes(from: here, to: w.coordinate, timeout: 12)
            guard let self, !Task.isCancelled, self.previewWaypoint?.id == id else { return }
            switch result {
            case .success(let list):
                self.previewRoutes = list
                self.previewNote = list.isEmpty ? "لا يوجد طريق معروف" : nil
            case .failure(let error):
                self.previewNote = Self.shortReason(error)
            }
            self.showTripPreview(loading: false)
        }
    }

    /// حساب الطرق بمهلة: لا تبقى المعاينة معلقة إذا تأخر الحساب أو تنزيل الطرق الترابية.
    /// النتيجة الأولى (الطرق أو انتهاء المهلة) هي المعتمدة، ويُترك الحساب المتأخر ليكمل دون انتظاره.
    static func routes(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                       timeout: TimeInterval) async -> Result<[RoadRoute], Error> {
        await withCheckedContinuation { continuation in
            let once = FirstResult(continuation)
            Task { @MainActor in
                do { once.resume(.success(try await RoadRoutingService.routes(from: from, to: to))) }
                catch { once.resume(.failure(error)) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                once.resume(.failure(RoutingTimeout()))
            }
        }
    }

    /// يمرر أول نتيجة فقط (كلا المصدرين على الطابور الرئيسي، فلا تزاحم بينهما).
    private final class FirstResult {
        private var continuation: CheckedContinuation<Result<[RoadRoute], Error>, Never>?
        init(_ c: CheckedContinuation<Result<[RoadRoute], Error>, Never>) { continuation = c }
        func resume(_ r: Result<[RoadRoute], Error>) {
            continuation?.resume(returning: r)
            continuation = nil
        }
    }

    struct RoutingTimeout: Error {}

    /// سبب قصير يُقرأ بلمحة تحت خيار «خط مباشر».
    static func shortReason(_ error: Error) -> String {
        switch error {
        case OfflineRouter.RouterError.noGraph: return "طرق المنطقة غير منزّلة في الجوال"
        case OfflineRouter.RouterError.notOnRoad: return "الوجهة بعيدة عن الطرق المعروفة"
        case is RoutingTimeout: return "تأخر حساب الطريق"
        default: return "لا يوجد طريق قيادة معروف"
        }
    }

    /// يعرض (أو يحدّث) بطاقة المعاينة بخياراتها: طرق السيارة أولًا ثم الخط المباشر.
    private func showTripPreview(loading: Bool) {
        guard let w = previewWaypoint else { return }
        let here = env.location.location?.coordinate
        let origin = MKMapItem(placemark: MKPlacemark(coordinate: here ?? w.coordinate))
        origin.name = "موقعي"
        let dest = MKMapItem(placemark: MKPlacemark(coordinate: w.coordinate))
        dest.name = w.name

        var choices: [CPRouteChoice] = []
        for (i, r) in previewRoutes.prefix(3).enumerated() {
            let time = Fmt.tripDuration(r.expectedTravelTime), dist = Fmt.distance(r.distance)
            let road = CPRouteChoice(summaryVariants: [r.name.isEmpty ? "طريق \(i + 1)" : "عبر \(r.name)", "طريق \(i + 1)"],
                                     additionalInformationVariants: ["\(time) · \(dist)" + (i == 0 ? " · الأسرع" : "")],
                                     selectionSummaryVariants: ["\(time) · \(dist)"])
            road.userInfo = "road:\(i)"
            choices.append(road)
        }
        let straight = distanceText(to: w.coordinate) ?? w.name
        var info = "اتجاه ومسافة فقط، وليس طريقًا مضمونًا. يعمل دون إنترنت"
        if loading { info = "جارٍ حساب طرق السيارة · " + info }
        else if let note = previewNote { info = note + " · " + info }
        let direct = CPRouteChoice(summaryVariants: ["خط مباشر", "مباشر"],
                                   additionalInformationVariants: [info],
                                   selectionSummaryVariants: ["خط مباشر · \(straight)"])
        direct.userInfo = GuidanceMode.direct.rawValue
        choices.append(direct)

        let trip = CPTrip(origin: origin, destination: dest, routeChoices: choices)
        mapTemplate.showTripPreviews([trip], textConfiguration: CPTripPreviewTextConfiguration(
            startButtonTitle: "ابدأ", additionalRoutesButtonTitle: "خيارات", overviewButtonTitle: nil))
        if let first = previewRoutes.first { mapViewController.showPreviewRoute(first.coordinates) }
    }

    func cancelPreview() { endPreview() }

    private func endPreview() {
        previewTask?.cancel()
        previewTask = nil
        mapTemplate.hideTripPreviews()
        previewWaypoint = nil
        previewNote = nil
        mapViewController.showPreview(nil)
        updateBarButtons()
    }

    /// بدء الملاحة من بطاقة المعاينة بالخيار الذي اختاره السائق.
    func startFromPreview(destination: CLLocationCoordinate2D, name: String?, choice: CPRouteChoice) {
        let w = previewWaypoint ?? Waypoint(name: name ?? "الوجهة", coordinate: destination)
        let info = choice.userInfo as? String ?? ""
        var route: RoadRoute?
        if info.hasPrefix("road:"), let i = Int(info.dropFirst(5)), previewRoutes.indices.contains(i) {
            route = previewRoutes[i]
        }
        endPreview()
        previewRoutes = []
        if let route {
            let origin = env.location.location.map { Waypoint(name: "موقعي", coordinate: $0.coordinate) }
            env.navigation.start(NavigationPlan(origin: origin, waypoints: [], destination: w, mode: .road), presetRoute: route)
        } else {
            env.navigation.navigate(to: w, mode: GuidanceMode(rawValue: info) ?? .direct)
        }
        // الجلسة تبدأ في السيارة فورًا دون انتظار دورة التحديث التالية
        guidance.sync(env.navigation.snapshot)
        updateBarButtons()
    }

    // MARK: - التنبيهات

    private func presentSpeedAlert(_ limit: Int) {
        // يستبدل أي تنبيه سرعة سابق ولا يحتاج لمسة: يختفي تلقائيًا
        if mapTemplate.currentNavigationAlert != nil { mapTemplate.dismissNavigationAlert(animated: false) { _ in } }
        let img = UIImage(systemName: "gauge.with.dots.needle.67percent",
                          withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold))?
            .withTintColor(.systemRed, renderingMode: .alwaysOriginal)
        let alert = CPNavigationAlert(titleVariants: ["تجاوزت حد السرعة \(limit)", "الحد \(limit)"],
                                      subtitleVariants: ["الحد النظامي لهذا الطريق \(limit) كم/س"],
                                      image: img, primaryAction: CPAlertAction(title: "حسنًا", style: .cancel) { _ in },
                                      secondaryAction: nil, duration: 5)
        mapTemplate.present(navigationAlert: alert, animated: true)
    }

    func presentAlert(title: String, subtitle: String, duration: TimeInterval) {
        guard mapTemplate.currentNavigationAlert == nil else { return }
        let ok = CPAlertAction(title: "حسنًا", style: .default) { _ in }
        let alert = CPNavigationAlert(titleVariants: [title], subtitleVariants: [subtitle], image: nil,
                                      primaryAction: ok, secondaryAction: nil, duration: duration)
        mapTemplate.present(navigationAlert: alert, animated: true)
    }

    private func checkGPSQuality() {
        guard env.navigation.snapshot.isNavigating || env.recorder.isActive else { return }
        guard env.location.gpsQuality == .weak, Date().timeIntervalSince(lastWeakAlert) > 120 else { return }
        lastWeakAlert = Date()
        presentAlert(title: "دقة GPS ضعيفة", subtitle: "قد تكون المسافة والاتجاه غير دقيقة حاليًا.", duration: 6)
    }

    func confirmEndNavigation() {
        let end = CPAlertAction(title: "إنهاء الملاحة", style: .destructive) { [weak self] _ in
            self?.interfaceController.dismissTemplate(animated: true, completion: { _, _ in })
            self?.env.navigation.stop()
        }
        let cancel = CPAlertAction(title: "متابعة", style: .cancel) { [weak self] _ in
            self?.interfaceController.dismissTemplate(animated: true, completion: { _, _ in })
        }
        interfaceController.presentTemplate(CPAlertTemplate(titleVariants: ["إنهاء الملاحة؟"], actions: [end, cancel]),
                                            animated: true, completion: { _, _ in })
    }
}

// MARK: - CPMapTemplateDelegate

extension CarPlayTemplateManager: CPMapTemplateDelegate {
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        MainActor.assumeIsolated { mapViewController.pan(direction) }
    }

    // السحب باللمس على شاشات السيارات التي تدعمه
    nonisolated func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated { mapViewController.beginPan() }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        MainActor.assumeIsolated { mapViewController.updatePan(translation, velocity: velocity) }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didEndPanGestureWithVelocity velocity: CGPoint) {
        MainActor.assumeIsolated { mapViewController.endPan(velocity: velocity) }
    }

    // الضغط المستمر على أسهم التحريك
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panBeganWith direction: CPMapTemplate.PanDirection) {
        MainActor.assumeIsolated { mapViewController.beginContinuousPan(direction) }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, panEndedWith direction: CPMapTemplate.PanDirection) {
        MainActor.assumeIsolated { mapViewController.endContinuousPan() }
    }

    // التكبير والتصغير بإصبعين (iOS 26 وما بعده، في السيارات التي تدعم اللمس المتعدد).
    // التدوير بإصبعين غير مفعّل عمدًا: يربك السائق، والخريطة تدور مع اتجاه السير تلقائيًا.
    @available(iOS 26.0, *)
    nonisolated func mapTemplateDidBeginZoomGesture(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated { mapViewController.beginZoom() }
    }

    @available(iOS 26.0, *)
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        MainActor.assumeIsolated { mapViewController.updateZoom(scale: scale) }
    }

    @available(iOS 26.0, *)
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, didEndZoomGestureWithVelocity velocity: CGFloat) {
        MainActor.assumeIsolated { mapViewController.endZoom() }
    }

    nonisolated func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated { isPanning = true; updateMapButtons() }
    }

    nonisolated func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated { isPanning = false; updateMapButtons() }
    }

    nonisolated func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        MainActor.assumeIsolated {
            guidance.systemCancelled()
            env.navigation.stop()
        }
    }

    /// عند اختيار طريق في المعاينة: نرسمه على خريطة السيارة.
    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {
        MainActor.assumeIsolated {
            let info = routeChoice.userInfo as? String ?? ""
            if info.hasPrefix("road:"), let i = Int(info.dropFirst(5)), previewRoutes.indices.contains(i) {
                mapViewController.showPreviewRoute(previewRoutes[i].coordinates)
            } else {
                mapViewController.showPreviewRoute(nil)
            }
        }
    }

    nonisolated func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        MainActor.assumeIsolated {
            startFromPreview(destination: trip.destination.placemark.coordinate, name: trip.destination.name, choice: routeChoice)
        }
    }
}
