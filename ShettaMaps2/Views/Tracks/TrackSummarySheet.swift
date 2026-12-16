import SwiftUI
import SwiftData
import MapKit

/// ملخص المسار بعد إنهاء التسجيل: الإحصائيات، حفظ مكان الوقوف، الرجوع من نفس الطريق، وإرسال المسار أو مشاركته.
struct TrackSummarySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var navigation: SharedNavigationState
    @EnvironmentObject private var location: LocationManager
    @Query private var places: [SavedPlace]
    let track: RecordedTrack
    /// حفظ نقطة (يُفتح بعد إغلاق الملخص).
    let onSavePoint: (CLLocationCoordinate2D) -> Void

    @State private var points: [TrackPoint] = []
    @State private var shareURL: URL?
    @State private var sharingCommunity = false
    @State private var position: MapCameraPosition = .automatic

    private var segments: [[CLLocationCoordinate2D]] { TrackAccumulator.segments(of: points) }
    private var end: CLLocationCoordinate2D? { points.last?.coordinate }

    /// مكان الوقوف (آخر نقطة) محفوظ إذا كان هناك موقع محفوظ على بعد ١٠٠ م منه.
    private var endIsSaved: Bool {
        guard let e = end else { return true }
        return places.contains { GeoMath.distance($0.coordinate, e) < 100 }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.l) {
                Map(position: $position, interactionModes: [.pan, .zoom]) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                        MapPolyline(coordinates: seg).stroke(Theme.desertOrange, lineWidth: 4)
                    }
                    if let f = points.first { Marker("البداية", systemImage: "flag", coordinate: f.coordinate).tint(.green) }
                    if let e = end { Marker("وقفت هنا", systemImage: "mappin", coordinate: e).tint(.red) }
                }
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("تم حفظ المسار").font(.caption.weight(.semibold)).foregroundStyle(.green)
                    Text(track.name).font(.title2.weight(.bold))
                }

                HStack(spacing: DS.s) {
                    stat("المسافة", Fmt.distance(track.distanceMeters))
                    stat("المدة", Fmt.duration(track.elapsedSeconds))
                    stat("أعلى سرعة", Fmt.speed(track.maxSpeed > 0 ? track.maxSpeed : nil))
                }

                if !endIsSaved, let e = end {
                    HStack(spacing: DS.m) {
                        Image(systemName: "mappin.and.ellipse").font(.title3).foregroundStyle(Theme.desertOrange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("مكان وقوفك غير محفوظ").font(.subheadline.weight(.semibold))
                            Text("احفظه لتعرف طريقك إليه لاحقًا.").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button("حفظ") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { onSavePoint(e) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.desertOrange)
                    }
                    .padding(DS.m)
                    .background(RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous).fill(Theme.sand))
                }

                Button {
                    if let plan = TrackBack.plan(from: points, current: location.location?.coordinate, name: track.name) {
                        navigation.start(plan)
                    }
                    dismiss()
                } label: {
                    Label("اتبع طريق الرجوع", systemImage: "arrow.uturn.backward")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.desertOrange)
                .disabled(points.count < 2)

                HStack(spacing: DS.s) {
                    Button {
                        let xml = GPXService.export(trackName: track.name, points: points)
                        shareURL = try? GPXService.writeTemporaryFile(xml, baseName: track.name)
                    } label: {
                        Label("أرسل المسار", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    if track.publicID == nil && points.count > 2 {
                        Button { sharingCommunity = true } label: {
                            Label("شارك مع المجتمع", systemImage: "person.2").frame(maxWidth: .infinity, minHeight: 44)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .tint(Theme.brown)
                .font(.subheadline.weight(.semibold))

                Text("يُرسل المسار ملف GPX يفتح في أغلب تطبيقات الخرائط والملاحة. المسار محفوظ في «المسارات» ويمكنك الرجوع إليه في أي وقت.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(DS.l)
        }
        .navigationTitle("ملخص المسار")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } } }
        .onAppear {
            points = track.points
            if let box = GeoMath.boundingBox(points.map(\.coordinate)) {
                let center = CLLocationCoordinate2D(latitude: (box.sw.latitude + box.ne.latitude) / 2,
                                                    longitude: (box.sw.longitude + box.ne.longitude) / 2)
                let span = MKCoordinateSpan(latitudeDelta: max(0.005, (box.ne.latitude - box.sw.latitude) * 1.4),
                                            longitudeDelta: max(0.005, (box.ne.longitude - box.sw.longitude) * 1.4))
                position = .region(MKCoordinateRegion(center: center, span: span))
            }
        }
        .sheet(item: Binding(get: { shareURL.map(ShareItem.init) }, set: { shareURL = $0?.url })) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $sharingCommunity) { NavigationStack { ShareTrackView(track: track, points: points) } }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(DS.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous).fill(Color(.secondarySystemBackground)))
    }
}
