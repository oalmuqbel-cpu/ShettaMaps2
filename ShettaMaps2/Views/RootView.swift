import SwiftUI

/// يختار التخطيط: شريط تبويبات للآيفون، وتخطيط متعدد الأعمدة للآيباد.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @EnvironmentObject private var location: LocationManager
    @State private var showSplash = true

    var body: some View {
        ZStack {
            Group {
                if UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular {
                    PadRootView()
                } else {
                    PhoneRootView()
                }
            }
            if showSplash {
                SplashView().transition(.opacity).zIndex(1)
            }
            #if DEBUG
            if GuideScreens.requested == "gauge" { GaugePreviewBoard().zIndex(2) }
            #endif
        }
        .onAppear { location.start() }
        .task {
            // وقت قصير تتجهز فيه الخريطة خلف الشاشة ثم تختفي بانسياب
            try? await Task.sleep(for: .milliseconds(1100))
            withAnimation(.easeInOut(duration: 0.4)) { showSplash = false }
        }
    }
}

struct PhoneRootView: View {
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        TabView(selection: $router.selectedSection) {
            MapScreen()
                .tabItem { Label(AppSection.map.title, systemImage: AppSection.map.icon) }
                .tag(AppSection.map)
            NavigationStack { PlacesListView() }
                .tabItem { Label(AppSection.places.title, systemImage: AppSection.places.icon) }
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
