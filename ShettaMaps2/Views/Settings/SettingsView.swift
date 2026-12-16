import SwiftUI
import SwiftData
import CoreLocation
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var location: LocationManager
    @EnvironmentObject private var carPlay: CarPlayConnectionMonitor
    @AppStorage(LiveActivityController.enabledKey) private var liveActivity = true
    @AppStorage(SettingsKeys.batteryMode) private var batteryRaw = BatteryMode.balanced.rawValue
    @AppStorage(SettingsKeys.autoRecordTrips) private var autoRecord = true
    @AppStorage(SettingsKeys.autoPauseMinutes) private var autoPauseMinutes = 15.0
    @AppStorage(SettingsKeys.sunsetReminder) private var sunsetReminder = true
    @AppStorage(SettingsKeys.emergencyNumber) private var emergencyNumber = ""
    @EnvironmentObject private var offlineStorage: OfflineMapManager
    @AppStorage(SettingsKeys.highContrast) private var highContrast = false
    @AppStorage(SettingsKeys.coordinateFormat) private var formatRaw = CoordinateFormat.decimal.rawValue
    @AppStorage(SettingsKeys.iCloudSync) private var iCloudSync = false
    @AppStorage(SettingsKeys.weakGPSThreshold) private var weakThreshold = 50.0
    @AppStorage(SettingsKeys.appearanceMode) private var appearanceRaw = AppearanceMode.sun.rawValue
    @AppStorage(SettingsKeys.userMarkerStyle) private var markerStyleRaw = UserMarkerStyle.dot.rawValue
    @AppStorage(SettingsKeys.showSpeed) private var showSpeed = true
    @AppStorage(SpeedAlertSettings.enabledKey) private var speedAlert = true
    @AppStorage(SpeedAlertSettings.marginKey) private var speedMargin = 5
    @AppStorage(SpeedAlertSettings.soundKey) private var speedSound = true
    @AppStorage(VoicePrompter.enabledKey) private var voiceGuidance = true

    @State private var backupURL: URL?
    @State private var restoring = false
    @State private var message: String?

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section("الموقع") {
                LabeledContent("الإذن", value: authorizationText)
                LabeledContent("الدقة", value: location.isFullAccuracy ? "كاملة" : "تقريبية")
                if location.authorization == .authorizedWhenInUse {
                    Button("السماح بالموقع دائمًا (للتسجيل في الخلفية)") { location.requestAlwaysIfNeeded() }
                }
                Button("فتح إعدادات النظام") { location.openSystemSettings() }
                NavigationLink("الأقمار الصناعية والاتصال") { SatelliteInfoView() }
                LabeledContent("الموقع في الخلفية", value: backgroundUseText)
                if !location.activeBackgroundReasons.isEmpty {
                    Button("إيقاف الموقع في الخلفية الآن", role: .destructive) { location.disableBackground() }
                }
            }

            Section {
                Picker("وضع التتبع", selection: $batteryRaw) {
                    ForEach(BatteryMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: batteryRaw) { _, _ in location.applyBatteryMode() }
                Text(BatteryMode(rawValue: batteryRaw)?.detail ?? "").font(.caption).foregroundStyle(.secondary)
                Stepper("تنبيه ضعف GPS عند دقة أسوأ من \(Int(weakThreshold)) م", value: $weakThreshold, in: 20...200, step: 10)
            } header: { Text("البطارية والدقة") }

            Section("الرحلات والعرض") {
                Toggle("تسجيل المسار تلقائيًا عند بدء رحلة", isOn: $autoRecord)
                Toggle("تنبيه قبل الغروب بـ 45 دقيقة أثناء الرحلة", isOn: $sunsetReminder)
                Picker("إيقاف التسجيل عند الوقوف", selection: $autoPauseMinutes) {
                    Text("بدون").tag(0.0)
                    ForEach([5.0, 10, 15, 30], id: \.self) { Text("بعد \(Int($0)) دقيقة").tag($0) }
                }
                Picker("النمط النهاري والليلي", selection: $appearanceRaw) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .onChange(of: appearanceRaw) { _, _ in AppearanceController.shared.update() }
                NavigationLink { UserMarkerSettingsView() } label: {
                    LabeledContent("شكل موقعي على الخريطة", value: (UserMarkerStyle(rawValue: markerStyleRaw) ?? .dot).title)
                }
                Toggle("عرض سرعتي وحد السرعة", isOn: $showSpeed)
                Toggle("تباين عالٍ للاستخدام تحت الشمس", isOn: $highContrast)
                Picker("صيغة الإحداثيات", selection: $formatRaw) {
                    ForEach(CoordinateFormat.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }

            Section {
                Toggle("الإرشاد الصوتي", isOn: $voiceGuidance)
                Toggle("تنبيه تجاوز حد السرعة", isOn: $speedAlert)
                    .disabled(!showSpeed)
                if speedAlert && showSpeed {
                    Picker("ينبّه عند", selection: $speedMargin) {
                        ForEach(SpeedAlertSettings.marginOptions, id: \.self) { Text(SpeedAlertSettings.marginText($0)).tag($0) }
                    }
                    Toggle("صوت مع التنبيه", isOn: $speedSound)
                    Toggle("الملاحة على شاشة القفل", isOn: $liveActivity)
                }
            } header: { Text("الملاحة والسرعة") } footer: {
                Text("الهامش يحدد متى يصدر التنبيه فقط، ولا يغيّر الحد النظامي المعروض. الحدود من بيانات OpenStreetMap، ولا يُعرض حد لطريق ليس له حد مسجل. تُطبَّق هذه الإعدادات على الهاتف وشاشة السيارة معًا، والتزم دائمًا باللوحات على الطريق.")
            }

            FuelRangeSection()

            ProximitySection().id("proximity")

            Section {
                NavigationLink("مصدر الخرائط دون إنترنت") { MapSourceSettingsView() }
                NavigationLink("الخرائط المحفوظة") { OfflineMapsView() }
            } header: { Text("الخرائط") }

            Section {
                Toggle("المزامنة عبر iCloud بين أجهزتك (قريبًا)", isOn: .constant(false))
                    .disabled(true)
                LabeledContent("الحالة", value: AppEnvironment.shared.isCloudSyncActive ? "مفعلة" : "التخزين محلي فقط")
                if let n = AppEnvironment.shared.storageNotice { Text(n).font(.caption).foregroundStyle(.orange) }
            } header: { Text("المزامنة") } footer: {
                Text("اختيارية وتعمل عبر حسابك الخاص في iCloud (CloudKit)؛ تبقى البيانات على جهازك وتعمل دون إنترنت، وتُزامن عند توفر الاتصال. يتطلب تفعيلها إعادة تشغيل التطبيق وإضافة قدرة iCloud في المشروع.")
            }

            Section {
                TextField("رقم جوال لإرسال موقعك إليه", text: $emergencyNumber)
                    .keyboardType(.phonePad)
                    .environment(\.layoutDirection, .leftToRight)
                NavigationLink { SafeTripView() } label: { Label("الرحلة الآمنة", systemImage: "shield.lefthalf.filled") }
                NavigationLink { FollowingView() } label: { Label("أتابعهم", systemImage: "person.2.wave.2") }
                NavigationLink { EmergencyView() } label: { Label("أرقام الطوارئ وفريق إنجاد", systemImage: "sos") }
            } header: { Text("الطوارئ") } footer: {
                Text("من زر الطبقات في الخريطة اختر «إرسال موقعي برسالة»: تُجهَّز رسالة SMS بموقعك ورابط خرائط، وتصل بإشارة الجوال حتى دون إنترنت. يبقى الرقم على جهازك فقط.")
            }

            MyCodeSection()

            CoverageSettingsSection()

            Section {
                NavigationLink { StorageUsageView() } label: {
                    LabeledContent("الخرائط المنزّلة", value: Fmt.bytes(Int64(offlineStorage.totalDownloadedBytes)))
                }
            } header: { Text("التخزين") } footer: {
                Text("الخرائط المنزّلة هي أكبر ما يستهلك المساحة. المواقع والمسارات صغيرة، وتُنسخ إلى iCloud إذا فعّلت المزامنة.")
            }

            Section("النسخ الاحتياطي") {
                Button { makeBackup() } label: { Label("إنشاء نسخة احتياطية ومشاركتها", systemImage: "externaldrive.badge.plus") }
                Button { restoring = true } label: { Label("استعادة من نسخة احتياطية", systemImage: "externaldrive.badge.timemachine") }
            }

            Section("المجتمع") {
                NavigationLink("المشاركة المجتمعية") { CommunitySettingsView() }
            }

            Section("CarPlay") {
                NavigationLink("حالة الاتصال والاختبار") { CarPlayDiagnosticsView() }
                LabeledContent("الحالة", value: carPlay.isConnected ? "متصل" : "غير متصل")
            }

            Section("الخصوصية") {
                Text("تُحفظ مواقعك ومساراتك ورحلاتك وصورك على جهازك فقط. لا يُرسل أي مكان إلى خادم إلا إذا اخترت له «عام» عند الحفظ، وحينها يُرسل الاسم والإحداثيات والنوع والملاحظات فقط دون أي معلومات عنك. وعند مشاركة مسار مع المجتمع يُرسل خطه بعد إخفاء أوله وآخره بالطول الذي تختاره (400 متر افتراضيًا)، مع الاسم والملاحظات التي تكتبها. وإذا فعّلت المساهمة في خريطة التغطية يُرسل مربع تقريبي (قرابة 550 م) مع حالة الشبكة ونوعها وشركتك فقط. وفي الرحلة الآمنة يُرفع آخر موقع لك فقط، ولا يراه إلا من معه رابطها. عند استخدام خرائط الإنترنت أو البحث عبر الإنترنت أو توجيهات الطرق، تُرسل Apple أو مزوّد الخرائط الطلبات اللازمة لتلك الخدمة فقط.")
                    .font(.footnote)
            }

            Section("حول") {
                LabeledContent("الإصدار", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                Text("محرك الخرائط دون إنترنت: MapLibre Native (رخصة BSD-2). الخرائط دون إنترنت: OpenFreeMap. الخرائط عبر الإنترنت: Apple MapKit.").font(.footnote)
                Text("أسماء الأماكن المعروفة: © OpenStreetMap contributors، متاحة بموجب رخصة Open Database License (ODbL).").font(.footnote)
            }
        }
        #if DEBUG
        .task {
            guard GuideScreens.requested == "proximity" else { return }
            try? await Task.sleep(for: .seconds(3))
            proxy.scrollTo("proximity", anchor: .top)
        }
        #endif
        }
        .navigationTitle("الإعدادات")
        .sheet(item: Binding(get: { backupURL.map(ShareItem.init) }, set: { backupURL = $0?.url })) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result {
                do {
                    let s = try BackupService.restore(from: url, context: context)
                    message = "تمت الاستعادة: \(s.places) موقع، \(s.tracks) مسار، \(s.trips) رحلة. تم تجاهل \(s.skipped) عنصر موجود مسبقًا."
                } catch { message = "تعذّرت الاستعادة: \(error.localizedDescription)" }
            }
        }
        .alert("النسخ الاحتياطي", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("حسنًا", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private var authorizationText: String {
        switch location.authorization {
        case .authorizedAlways: return "دائمًا"
        case .authorizedWhenInUse: return "أثناء الاستخدام"
        case .denied: return "مرفوض"
        case .restricted: return "مقيد"
        case .notDetermined: return "لم يُحدد"
        @unknown default: return "غير معروف"
        }
    }

    /// سبب استخدام الموقع في الخلفية الآن (لا يُستخدم إلا أثناء ملاحة أو تسجيل مسار أو اتصال CarPlay).
    private var backgroundUseText: String {
        let names: [String: String] = ["navigation": "ملاحة نشطة", "recording": "تسجيل مسار", "carplay": "CarPlay"]
        let list = location.activeBackgroundReasons.map { names[$0] ?? $0 }
        return list.isEmpty ? "لا يُستخدم" : list.joined(separator: "، ")
    }

    private func makeBackup() {
        do { backupURL = try BackupService.makeBackup(context: context) }
        catch { message = "تعذّر إنشاء النسخة: \(error.localizedDescription)" }
    }
}

/// توضيح الفرق بين استقبال إشارات الأقمار الصناعية وصور الأقمار الصناعية والاتصال الفضائي.
struct SatelliteInfoView: View {
    @EnvironmentObject private var location: LocationManager

    var body: some View {
        List {
            Section("استقبال إشارات تحديد الموقع") {
                Text("يحدد الآيفون موقعك عبر شريحة استقبال أنظمة الملاحة بالأقمار الصناعية (مثل GPS وGLONASS وGalileo وBeiDou حسب الجهاز). هذا الاستقبال لا يحتاج إلى إنترنت أو شبكة جوال، لذلك تعمل الإحداثيات والتسجيل والملاحة في الصحراء.")
                Text("لا يتيح نظام iOS للتطبيقات معرفة عدد الأقمار أو قوة الإشارة لكل قمر، لذلك يعرض التطبيق الدقة الأفقية التي يقدرها النظام بالأمتار.")
                    .foregroundStyle(.secondary)
                if let loc = location.location {
                    LabeledContent("الدقة الحالية", value: Fmt.accuracy(loc.horizontalAccuracy))
                    LabeledContent("جودة الإشارة", value: location.gpsQuality.title)
                    if location.isSimulatedLocation {
                        Label("الموقع الحالي محاكى برمجيًا (وضع تطوير أو جهاز ملحق).", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }
            Section("صور الأقمار الصناعية") {
                Text("طبقة «أقمار صناعية» صور جوية تقدمها Apple Maps عبر الإنترنت، وهي منفصلة تمامًا عن تحديد الموقع، ولا تتوفر دون اتصال.")
            }
            Section("الاتصال الفضائي") {
                Text("بعض أجهزة الآيفون تدعم ميزات Apple للاتصال عبر الأقمار الصناعية (مثل طوارئ SOS ومشاركة الموقع في تطبيق «تحديد الموقع») في الدول المدعومة. هذه الميزات تابعة لنظام iOS وحده، ولا يستطيع هذا التطبيق أو أي تطبيق آخر تفعيلها أو استخدامها لنقل البيانات أو الاتصال بالإنترنت.")
                Text("في حالة الطوارئ استخدم ميزات النظام أو أرقام الطوارئ المحلية.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("الأقمار الصناعية")
    }
}

/// استهلاك التخزين: ما الذي يأخذ مساحة على الجهاز، مع اختصارات للتنظيف.
struct StorageUsageView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var offline: OfflineMapManager
    @State private var photoCount = 0
    @State private var photoBytes: Int64 = 0
    @State private var trackCount = 0
    @State private var placeCount = 0
    @State private var cacheBytes: Int64 = 0

    var body: some View {
        List {
            Section("الخرائط") {
                LabeledContent("المناطق المنزّلة (\(offline.regions.count))", value: Fmt.bytes(Int64(offline.totalDownloadedBytes)))
                ForEach(offline.tilesets) { t in LabeledContent("ملف: \(t.name)", value: Fmt.bytes(offline.fileSize(of: t))) }
                NavigationLink("إدارة الخرائط المحفوظة") { OfflineMapsView() }
            }
            Section("بياناتك") {
                LabeledContent("المواقع", value: "\(placeCount)")
                LabeledContent("المسارات", value: "\(trackCount)")
                LabeledContent("صور الأماكن (\(photoCount))", value: Fmt.bytes(photoBytes))
            }
            Section {
                LabeledContent("ذاكرة مؤقتة للمشاركات", value: Fmt.bytes(cacheBytes))
                Button("مسح الذاكرة المؤقتة") { clearCaches() }
            } footer: {
                Text("الذاكرة المؤقتة تحفظ مشاركات المجتمع لتظهر دون إنترنت، وتُعاد تعبئتها تلقائيًا.")
            }
        }
        .navigationTitle("التخزين")
        .task { await measure() }
    }

    private func measure() async {
        placeCount = (try? context.fetchCount(FetchDescriptor<SavedPlace>())) ?? 0
        trackCount = (try? context.fetchCount(FetchDescriptor<RecordedTrack>())) ?? 0
        let photos = (try? context.fetch(FetchDescriptor<PlacePhoto>())) ?? []
        photoCount = photos.count
        photoBytes = photos.reduce(Int64(0)) { $0 + Int64(($1.imageData?.count ?? 0) + ($1.thumbnailData?.count ?? 0)) }
        cacheBytes = Self.cacheFiles.reduce(Int64(0)) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    private static var cacheFiles: [URL] {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ["community-cache.json", "community-tracks-cache.json"].map { dir.appendingPathComponent($0) }
    }

    private func clearCaches() {
        Self.cacheFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        cacheBytes = 0
    }
}


/// مدى الوقود: مدى الخزان الكامل والمتبقي الآن، وزر «عبّأت».
struct ProximitySection: View {
    @AppStorage(ProximityAlerts.savedKey) private var saved = false
    @AppStorage(ProximityAlerts.waterKey) private var water = false
    @AppStorage(ProximityAlerts.radiusKey) private var radius: Double = 1000
    @AppStorage(SettingsKeys.reserveAlerts) private var reserveAlerts = true

    var body: some View {
        Section {
            Toggle("الأماكن المحفوظة", isOn: $saved)
            Toggle("موارد الماء والآبار", isOn: $water)
            Toggle("دخول نطاق محمية", isOn: $reserveAlerts)
            if saved || water {
                Picker("التنبيه على بعد", selection: $radius) {
                    Text("500 م").tag(500.0)
                    Text("1 كم").tag(1000.0)
                    Text("2 كم").tag(2000.0)
                    Text("5 كم").tag(5000.0)
                }
            }
        } header: {
            Text("تنبيه الاقتراب")
        } footer: {
            Text("ينبهك صوتيًا وبإشعار عند الاقتراب من المكان، مرة واحدة كل 12 ساعة لكل مكان، وعند دخول نطاق محمية أثناء السير. لا ينبه عن مكان كنت فيه عند فتح التطبيق.")
        }
    }
}

struct FuelRangeSection: View {
    @ObservedObject private var fuel = FuelRangeMonitor.shared
    @State private var rangeText = ""

    var body: some View {
        Section {
            HStack {
                Text("مدى الخزان الكامل")
                Spacer()
                TextField("مثال 600", text: $rangeText)
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 90)
                    .onChange(of: rangeText) { _, v in
                        fuel.tankRangeKm = Double(v) ?? 0
                        // أول مرة: نفترض أن الخزان ممتلئ حتى يعدّله المستخدم
                        if fuel.remainingKm == nil, fuel.tankRangeKm > 0 { fuel.filledUp() }
                    }
                Text("كم").foregroundStyle(.secondary)
            }
            if fuel.tankRangeKm > 0 {
                if let r = fuel.remainingKm {
                    LabeledContent("المتبقي تقريبًا", value: "\(Int(r)) كم")
                    Stepper("تعديل المتبقي", onIncrement: { fuel.setRemaining(r + 10) }, onDecrement: { fuel.setRemaining(r - 10) })
                }
                Button { fuel.filledUp() } label: { Label("عبّأت الخزان الآن", systemImage: "fuelpump.fill") }
            }
        } header: {
            Text("مدى الوقود")
        } footer: {
            Text("يطرح التطبيق المسافة المقطوعة من المتبقي، وينبهك إذا صارت أقرب محطة معروفة أبعد من الوقود المتبقي (مع هامش للطرق الترابية واحتياط 20 كم). تقديري؛ راقب عداد السيارة دائمًا.")
        }
        .onAppear { if fuel.tankRangeKm > 0 { rangeText = String(Int(fuel.tankRangeKm)) } }
    }
}
