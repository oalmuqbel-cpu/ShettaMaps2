import SwiftUI

/// شاشة الترحيب عند أول تشغيل: رسمة صحراوية، ثلاث مزايا، ثم «ابدأ» الذي يطلب إذن الموقع.
struct OnboardingView: View {
    @EnvironmentObject private var location: LocationManager
    let onDone: () -> Void

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    DesertIllustration()
                    HStack(spacing: 8) {
                        Image("LaunchLogo").resizable().frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("سَمْت").font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(Theme.brown)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, geo.safeAreaInsets.top + 12)
                }
                .frame(height: geo.size.height * 0.42 + geo.safeAreaInsets.top)

                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("رفيقك في البر").font(.system(size: 30, weight: .bold))
                        Text("خرائط ودليل للطرق البرية في المملكة ودول الخليج، تعمل حتى بدون شبكة.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("ماذا تقدم لك سَمْت").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            FeatureTile(icon: "arrow.down.circle", title: "خرائط بدون إنترنت", caption: "نزّل منطقتك قبل الطلعة")
                            FeatureTile(icon: "record.circle", title: "سجّل مسارك", caption: "وارجع من نفس الطريق")
                            FeatureTile(icon: "road.lanes", title: "ملاحة الردميات", caption: "حتى نهاية الطريق المعروف")
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: DS.cardRadius, style: .continuous).fill(Theme.sand.opacity(0.7)))

                    Spacer(minLength: 0)

                    Button {
                        location.start()
                        onDone()
                    } label: {
                        Text("ابدأ").font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.desertOrange)
                    .clipShape(Capsule())

                    Text("يطلب سَمْت إذن الموقع لعرض مكانك على الخريطة وتسجيل مساراتك.")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, max(geo.safeAreaInsets.bottom, 16))
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
    }
}

private struct FeatureTile: View {
    let icon: String
    let title: String
    let caption: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.desertOrange)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color(.systemBackground)))
            Text(title).font(.footnote.weight(.bold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
            Text(caption).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// رسمة مسطحة: سماء وشمس، جبل، طبقات كثبان، وسيارة دفع رباعي على ردمية.
struct DesertIllustration: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }

            // السماء
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(Gradient(colors: [Color(red: 0.98, green: 0.90, blue: 0.78), Color(red: 0.96, green: 0.80, blue: 0.62)]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            // الشمس
            ctx.fill(Path(ellipseIn: CGRect(x: 0.70 * w, y: 0.18 * h, width: 0.16 * w, height: 0.16 * w)),
                     with: .color(Color(red: 1.0, green: 0.95, blue: 0.85)))

            // جبل
            var mountain = Path()
            mountain.move(to: p(0.02, 0.62))
            mountain.addLine(to: p(0.20, 0.30))
            mountain.addLine(to: p(0.27, 0.38))
            mountain.addLine(to: p(0.36, 0.24))
            mountain.addLine(to: p(0.58, 0.62))
            mountain.closeSubpath()
            ctx.fill(mountain, with: .color(Color(red: 0.72, green: 0.48, blue: 0.33)))
            var shade = Path()
            shade.move(to: p(0.36, 0.24))
            shade.addLine(to: p(0.58, 0.62))
            shade.addLine(to: p(0.40, 0.62))
            shade.addLine(to: p(0.34, 0.40))
            shade.closeSubpath()
            ctx.fill(shade, with: .color(Color(red: 0.62, green: 0.40, blue: 0.27)))

            // طبقات الكثبان
            func dune(_ y: Double, _ amp: Double, _ phase: Double, _ color: Color) {
                var d = Path()
                d.move(to: p(0, 1))
                d.addLine(to: p(0, y))
                var x = 0.0
                while x <= 1.0001 {
                    d.addLine(to: p(x, y - amp * sin(x * .pi * 1.6 + phase)))
                    x += 0.02
                }
                d.addLine(to: p(1, 1))
                d.closeSubpath()
                ctx.fill(d, with: .color(color))
            }
            dune(0.62, 0.05, 0.4, Color(red: 0.90, green: 0.68, blue: 0.45))
            dune(0.74, 0.06, 2.1, Color(red: 0.82, green: 0.55, blue: 0.33))
            dune(0.88, 0.04, 1.0, Color(red: 0.66, green: 0.42, blue: 0.24))

            // الردمية
            var track = Path()
            track.move(to: p(1.02, 0.95))
            track.addCurve(to: p(0.30, 0.79), control1: p(0.75, 0.86), control2: p(0.50, 0.84))
            ctx.stroke(track, with: .color(Color(red: 0.98, green: 0.88, blue: 0.72).opacity(0.8)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [8, 7]))

            // سيارة دفع رباعي (جانبية)
            let cw = 0.30 * w
            let ox = 0.52 * w, oy = 0.77 * h
            func c(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: ox + x * cw, y: oy + y * cw) }
            let brown = Color(red: 0.25, green: 0.17, blue: 0.11)
            // الهيكل
            ctx.fill(Path(roundedRect: CGRect(x: c(0, -0.30).x, y: c(0, -0.30).y, width: cw, height: 0.24 * cw), cornerRadius: 0.05 * cw),
                     with: .color(.white))
            // الكابينة
            var cabin = Path()
            cabin.move(to: c(0.10, -0.30))
            cabin.addLine(to: c(0.22, -0.52))
            cabin.addLine(to: c(0.78, -0.52))
            cabin.addLine(to: c(0.84, -0.30))
            cabin.closeSubpath()
            ctx.fill(cabin, with: .color(.white))
            // النوافذ
            var win1 = Path()
            win1.move(to: c(0.17, -0.32)); win1.addLine(to: c(0.26, -0.48)); win1.addLine(to: c(0.47, -0.48)); win1.addLine(to: c(0.47, -0.32)); win1.closeSubpath()
            var win2 = Path()
            win2.move(to: c(0.51, -0.32)); win2.addLine(to: c(0.51, -0.48)); win2.addLine(to: c(0.75, -0.48)); win2.addLine(to: c(0.79, -0.32)); win2.closeSubpath()
            ctx.fill(win1, with: .color(Color(red: 0.55, green: 0.70, blue: 0.80)))
            ctx.fill(win2, with: .color(Color(red: 0.55, green: 0.70, blue: 0.80)))
            // حامل السقف
            ctx.fill(Path(roundedRect: CGRect(x: c(0.20, -0.58).x, y: c(0.20, -0.58).y, width: 0.60 * cw, height: 0.035 * cw), cornerRadius: 2),
                     with: .color(brown))
            // شريط جانبي بلون سمت
            ctx.fill(Path(CGRect(x: c(0, -0.17).x, y: c(0, -0.17).y, width: cw, height: 0.03 * cw)), with: .color(Theme.desertOrange))
            // الإطارات
            for x in [0.22, 0.80] {
                let r = 0.12 * cw
                let center = c(x, -0.06)
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)), with: .color(brown))
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - r * 0.45, y: center.y - r * 0.45, width: r * 0.9, height: r * 0.9)),
                         with: .color(Color(red: 0.75, green: 0.72, blue: 0.68)))
            }
            // غبار خلف السيارة
            for (dx, dy, r) in [(1.08, -0.10, 0.07), (1.20, -0.16, 0.05), (1.16, -0.03, 0.045)] {
                let center = c(dx, dy)
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - r * cw, y: center.y - r * cw, width: 2 * r * cw, height: 2 * r * cw)),
                         with: .color(Color(red: 0.98, green: 0.90, blue: 0.78).opacity(0.85)))
            }
        }
        .accessibilityHidden(true)
    }
}
