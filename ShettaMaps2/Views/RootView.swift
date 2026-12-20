import SwiftUI
import Combine

/// يختار التخطيط: شريط تبويبات للآيفون، وتخطيط متعدد الأعمدة للآيباد.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var location: LocationManager
    @State private var showIntro = true
    /// شاشة الترحيب تظهر مرة واحدة فقط عند أول تشغيل.
    @AppStorage("onboardingDone") private var onboardingDone = false

    /// في صور الدليل: لا ترحيب، والحركة تُثبَّت عند لحظة معينة إذا طُلبت.
    private var guide: String? {
        #if DEBUG
        return GuideScreens.requested
        #else
        return nil
        #endif
    }

    private var showOnboarding: Bool {
        if guide == "onboarding" { return true }
        return guide == nil && !onboardingDone
    }

    private var frozenIntro: Double? {
        guard let g = guide, g.hasPrefix("intro"), let v = Double(g.dropFirst(5)) else { return nil }
        return v
    }

    var body: some View {
        ZStack {
            Group {
                if UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular {
                    PadRootView()
                } else {
                    PhoneRootView()
                }
            }
            if showOnboarding && !showIntro {
                OnboardingView { withAnimation(.easeInOut(duration: 0.35)) { onboardingDone = true } }
                    .transition(.opacity).zIndex(1)
            }
            if showIntro {
                IntroView(frozenTime: frozenIntro) {
                    withAnimation(.easeInOut(duration: 0.45)) { showIntro = false }
                }
                .transition(.opacity).zIndex(2)
            }
            #if DEBUG
            if GuideScreens.requested == "gauge" { GaugePreviewBoard().zIndex(3) }
            #endif
        }
        .onAppear {
            // إذن الموقع يُطلب من زر «ابدأ» في شاشة الترحيب، لا فور فتح التطبيق
            if !showOnboarding || location.authorization != .notDetermined { location.start() }
        }
        .task {
            // صور الدليل العادية: لا حاجة للحركة
            if guide != nil && frozenIntro == nil && guide != "introvideo" { showIntro = false }
        }
    }
}

extension EnvironmentValues {
    /// البحث موجود في شريط التبويبات (زر دائري بجانبه)، فلا يتكرر في الشريط العلوي للخريطة.
    @Entry var searchInTabBar: Bool = false
}

struct PhoneRootView: View {
    var body: some View {
        if #available(iOS 18.0, *) {
            PhoneTabsView()
        } else {
            LegacyPhoneTabsView()
        }
    }
}

/// الجوال (iOS 18 وأحدث): شريط تبويبات عائم، والبحث زر دائري مستقل بجانبه.
@available(iOS 18.0, *)
private struct PhoneTabsView: View {
    @EnvironmentObject private var router: AppRouter
    @State private var searching = false

    private enum Tag: Hashable { case section(AppSection), search }

    private var selection: Binding<Tag> {
        Binding(get: { searching ? .search : .section(router.selectedSection) },
                set: { tag in
                    switch tag {
                    case .search: searching = true
                    case .section(let s): searching = false; router.selectedSection = s
                    }
                })
    }

    var body: some View {
        TabView(selection: selection) {
            Tab(AppSection.map.title, systemImage: AppSection.map.icon, value: Tag.section(.map)) {
                MapScreen().environment(\.searchInTabBar, true)
            }
            Tab("مواقعي", systemImage: AppSection.places.icon, value: Tag.section(.places)) {
                NavigationStack { PlacesListView() }
            }
            Tab(AppSection.tracks.title, systemImage: AppSection.tracks.icon, value: Tag.section(.tracks)) {
                NavigationStack { TracksListView() }
            }
            Tab(AppSection.trips.title, systemImage: AppSection.trips.icon, value: Tag.section(.trips)) {
                NavigationStack { TripsListView() }
            }
            Tab("البحث", systemImage: "magnifyingglass", value: Tag.search, role: .search) {
                NavigationStack {
                    SearchView(onFinish: { searching = false })
                }
            }
        }
        // فتح البحث من داخل التطبيق (مثل «بحث شامل» من التصفية) ينقل إلى تبويب البحث
        .onChange(of: router.mapSheet?.id) { _, id in
            if id == MapSheet.search.id { router.mapSheet = nil; searching = true }
        }
        // الانتقال لقسم آخر من داخل التطبيق (عرض على الخريطة، استيراد مسار) يغلق البحث
        .onReceive(router.$selectedSection.dropFirst()) { _ in searching = false }
        // الإعدادات ليست تبويبًا في الجوال (أربعة تبويبات والبحث): تُفتح ورقةً فوق الخريطة
        .onChange(of: router.selectedSection) { _, s in
            if s == .settings { router.selectedSection = .map; router.mapSheet = .settings }
        }
    }
}

/// iOS 17: شريط التبويبات التقليدي، والبحث من زر في الشريط العلوي للخريطة.
private struct LegacyPhoneTabsView: View {
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        TabView(selection: $router.selectedSection) {
            MapScreen()
                .tabItem { Label(AppSection.map.title, systemImage: AppSection.map.icon) }
                .tag(AppSection.map)
            NavigationStack { PlacesListView() }
                .tabItem { Label("مواقعي", systemImage: AppSection.places.icon) }
                .tag(AppSection.places)
            NavigationStack { TracksListView() }
                .tabItem { Label(AppSection.tracks.title, systemImage: AppSection.tracks.icon) }
                .tag(AppSection.tracks)
            NavigationStack { TripsListView() }
                .tabItem { Label(AppSection.trips.title, systemImage: AppSection.trips.icon) }
                .tag(AppSection.trips)
            NavigationStack { SettingsView() }
                .tabItem { Label(AppSection.settings.title, systemImage: AppSection.settings.icon) }
                .tag(AppSection.settings)
        }
    }
}

/// الآيباد: الأقسام في الشريط الجانبي، القائمة والتفاصيل في العمود الأوسط، والخريطة دائمًا في العمود الأكبر.
struct PadRootView: View {
    @EnvironmentObject private var router: AppRouter
    /// تبدأ الخريطة بكامل الشاشة؛ القوائم تُفتح من زر الشريط الجانبي وتطفو فوق الخريطة.
    @State private var columns: NavigationSplitViewVisibility = .detailOnly

    private var listSections: [AppSection] { AppSection.allCases.filter { $0 != .map } }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: Binding<AppSection?>(
                get: { router.selectedSection == .map ? .places : router.selectedSection },
                set: { router.selectedSection = $0 ?? .places })) {
                ForEach(listSections) { s in
                    Label(s.title, systemImage: s.icon).tag(s)
                }
            }
            .navigationTitle("سَمْت")
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 260)
        } content: {
            NavigationStack {
                switch router.selectedSection {
                case .map, .places: PlacesListView()
                case .tracks: TracksListView()
                case .trips: TripsListView()
                case .offlineMaps: OfflineMapsView()
                case .settings: SettingsView()
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 380)
        } detail: {
            MapScreen()
        }
        // الخريطة لا تنضغط عند فتح القوائم، بل تبقى كاملة والقوائم فوقها
        .navigationSplitViewStyle(.prominentDetail)
        // فتح قسم من داخل التطبيق (مثل استيراد مسار) يُظهر قائمته
        .onChange(of: router.selectedSection) { _, s in
            if s != .map, columns == .detailOnly { withAnimation { columns = .doubleColumn } }
        }
    }
}

#if DEBUG
/// لقطات الشاشة فقط: عداد السرعة في حالاته المختلفة على خلفية خريطة.
/// معاينة شاشة CarPlay بمقاسات سيارات شائعة: أزرار الخريطة في الزاوية السفلية والعداد بنفس حساب السيارة.
private struct GaugePreviewBoard: View {
    var body: some View {
        VStack(spacing: 14) {
            screen(width: 360, height: 216, kmh: 72, limit: 80, over: false)     // ٨٠٠×٤٨٠ مصغرة
            screen(width: 360, height: 135, kmh: 134, limit: 120, over: true)    // شاشة عريضة ١٩٢٠×٧٢٠ مصغرة
            HStack(spacing: 16) {
                SpeedGauge(kmh: 0, limit: 60).frame(width: 60, height: 60)
                SpeedGauge(kmh: 45, limit: nil, limitUnknown: true).frame(width: 60, height: 60)
                SpeedGauge(kmh: nil, limit: nil).frame(width: 60, height: 60)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.15))
        .environment(\.layoutDirection, .rightToLeft)
    }

    /// شاشة سيارة مصغرة: نرسمها بمقاسها الحقيقي (نقاط CarPlay) ثم نصغّرها لتناسب الجوال.
    private func screen(width: CGFloat, height: CGFloat, kmh: Double, limit: Int, over: Bool) -> some View {
        let real = CGSize(width: width == 360 && height == 216 ? 800 : 1920 / 1.5, height: height == 216 ? 480 : 720 / 1.5)
        let inset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        let g = CarPlayMapViewController.gaugeFrame(in: CGRect(origin: .zero, size: real), inset: inset)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(red: 0.93, green: 0.89, blue: 0.80))
            // عمود أزرار الخريطة (موقعي، تقريب، تبعيد، تحريك) أسفل جهة النهاية
            VStack(spacing: 8) {
                ForEach(["location.fill", "plus", "minus", "arrow.up.and.down.and.arrow.left.and.right"], id: \.self) { s in
                    Image(systemName: s).font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.7)))
                        .foregroundStyle(.white)
                }
            }
            .position(x: real.width - 6 - 24, y: real.height - 10 - (4 * 48 + 3 * 8) / 2)
            SpeedGauge(kmh: kmh, limit: limit, over: over)
                .frame(width: g.width, height: g.height)
                .position(x: g.midX, y: g.midY)
        }
        .frame(width: real.width, height: real.height)
        .environment(\.layoutDirection, .leftToRight)
        .scaleEffect(width / real.width)
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
#endif
