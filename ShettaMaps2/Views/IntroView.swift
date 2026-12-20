import SwiftUI

/// حركة الافتتاح: تبدأ من شاشة الإطلاق نفسها (الخلفية والشعار)، ثم خريطة صحراوية تمشي فيها سيارة على ردمية
/// وتترك أثرها، ثم يظهر الشعار واسم التطبيق وتنتقل للخريطة. تُتخطى بلمسة، وتُختصر مع «تقليل الحركة».
struct IntroView: View {
    /// للصور فقط: يثبت الحركة عند لحظة معينة (بالثواني).
    var frozenTime: Double? = nil
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = IntroClock()
    @State private var finished = false

    /// مدة الحركة كاملة.
    static let duration: Double = 3.4

    var body: some View {
        TimelineView(.animation(paused: frozenTime != nil || finished)) { context in
            let t = frozenTime ?? clock.tick(context.date)
            IntroFrame(t: reduceMotion ? max(t, 2.4) : t)
                .onChange(of: t >= (reduceMotion ? 1.0 : Self.duration)) { _, done in
                    if done && frozenTime == nil { finish() }
                }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .task {
            // احتياط: لا تبقى الحركة أكثر من ١٥ ثانية مهما حدث (الجهاز البطيء يبطئ الحركة ولا يقطعها)
            guard frozenTime == nil else { return }
            try? await Task.sleep(for: .seconds(15))
            finish()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("سَمْت، الملاحة البرية")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("اضغط للتخطي")
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinish()
    }
}

/// ساعة الحركة: تعد الزمن من أول إطار يظهر فعلًا، ولا تقفز إذا انشغل الجهاز لحظة (أقصى خطوة ١/٢٠ ثانية)،
/// حتى لا تفوت الحركة على المستخدم أثناء تجهيز التطبيق.
final class IntroClock {
    private var last: Date?
    private(set) var elapsed: Double = 0

    func tick(_ now: Date) -> Double {
        if let last { elapsed += min(max(now.timeIntervalSince(last), 0), 1.0 / 20) }
        last = now
        return elapsed
    }
}

/// إطار واحد من الحركة عند الزمن t.
private struct IntroFrame: View {
    let t: Double

    private func phase(_ a: Double, _ b: Double) -> Double { min(max((t - a) / (b - a), 0), 1) }
    private func ease(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }

    var body: some View {
        // ٠ - ٠٫٦: شعار شاشة الإطلاق يصغر ويختفي، والخريطة تظهر
        let logoOut = ease(phase(0.15, 0.6))
        // ٠٫٤ - ٢٫٤: السيارة تمشي على الردمية والكاميرا تقترب ببطء
        let drive = ease(phase(0.4, 2.4))
        // ٢٫٢ - ٢٫٩: الخريطة تبهت والشعار مع الاسم يظهر
        let reveal = ease(phase(2.2, 2.9))

        ZStack {
            Color("LaunchBackground")

            DesertMapCanvas(progress: drive)
                .scaleEffect(1.18 - 0.18 * drive)
                .opacity(min(1, logoOut * 1.4) * (1 - 0.75 * reveal))

            // طبقة فاتحة فوق الخريطة عند ظهور الاسم
            Color("LaunchBackground").opacity(0.55 * reveal)

            // شعار شاشة الإطلاق (نفس المقاس والمكان حتى يكون الانتقال من الإطلاق سلسًا)
            Image("LaunchLogo")
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .scaleEffect(1 - 0.35 * logoOut)
                .opacity(1 - logoOut)

            // الشعار مع الاسم في النهاية
            HStack(spacing: 14) {
                Image("LaunchLogo")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 0) {
                    Text("سَمْت")
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(Theme.brown)
                    Text("الملاحة البرية")
                        .font(.system(size: 13, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Theme.desertOrange)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .scaleEffect(0.92 + 0.08 * reveal)
            .opacity(reveal)
        }
    }
}

/// خريطة صحراوية مرسومة: كثبان وخطوط كنتور، وادٍ، طريق معبّد، وردمية تمشي عليها السيارة.
private struct DesertMapCanvas: View {
    /// تقدم السيارة على الردمية (٠ إلى ١).
    let progress: Double

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * w, y: y * h) }

            // الأرضية
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.953, green: 0.902, blue: 0.824)))

            // بقع رملية أغمق (نفود)
            for (cx, cy, rx, ry) in [(0.22, 0.30, 0.34, 0.16), (0.80, 0.62, 0.30, 0.20), (0.35, 0.85, 0.40, 0.12)] {
                ctx.fill(Path(ellipseIn: CGRect(x: (cx - rx) * w, y: (cy - ry) * h, width: rx * 2 * w, height: ry * 2 * h)),
                         with: .color(Color(red: 0.925, green: 0.835, blue: 0.706).opacity(0.8)))
            }

            // خطوط الكثبان (كنتور متموج)
            for i in 0..<14 {
                let y0 = Double(i) / 13
                var dune = Path()
                dune.move(to: p(-0.05, y0))
                var x = -0.05
                while x <= 1.05 {
                    let y = y0 + 0.018 * sin(x * 11 + Double(i) * 1.7) + 0.01 * sin(x * 23 + Double(i))
                    dune.addLine(to: p(x, y))
                    x += 0.02
                }
                ctx.stroke(dune, with: .color(Color(red: 0.80, green: 0.66, blue: 0.48).opacity(0.35)), lineWidth: 1)
            }

            // وادٍ
            var wadi = Path()
            wadi.move(to: p(1.05, 0.08))
            wadi.addCurve(to: p(0.55, 0.42), control1: p(0.85, 0.12), control2: p(0.70, 0.40))
            wadi.addCurve(to: p(-0.05, 0.58), control1: p(0.35, 0.45), control2: p(0.15, 0.62))
            ctx.stroke(wadi, with: .color(Color(red: 0.62, green: 0.70, blue: 0.55).opacity(0.55)),
                       style: StrokeStyle(lineWidth: 9, lineCap: .round))

            // طريق معبّد
            var road = Path()
            road.move(to: p(-0.05, 0.16))
            road.addCurve(to: p(1.05, 0.30), control1: p(0.35, 0.10), control2: p(0.70, 0.36))
            ctx.stroke(road, with: .color(.white), style: StrokeStyle(lineWidth: 9, lineCap: .round))
            ctx.stroke(road, with: .color(Color(red: 0.87, green: 0.80, blue: 0.70)), style: StrokeStyle(lineWidth: 1))

            // الردمية: من الطريق المعبّد إلى داخل النفود (نقاط محسوبة مسبقًا بطول متساوٍ)
            let pts = Self.trackPoints.map { p($0.x, $0.y) }
            var track = Path()
            track.addLines(pts)
            ctx.stroke(track, with: .color(Color(red: 0.55, green: 0.38, blue: 0.22).opacity(0.55)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [7, 6]))

            // أثر السيارة حتى موقعها الحالي
            let f = max(0, min(1, progress)) * Double(pts.count - 1)
            let i = min(Int(f), pts.count - 2)
            let frac = f - Double(i)
            let here = CGPoint(x: pts[i].x + (pts[i + 1].x - pts[i].x) * frac, y: pts[i].y + (pts[i + 1].y - pts[i].y) * frac)
            var trail = Path()
            trail.addLines(Array(pts[0...i]) + [here])
            ctx.stroke(trail, with: .color(Theme.desertOrange), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))

            // الوجهة
            if let end = pts.last {
                ctx.fill(Path(ellipseIn: CGRect(x: end.x - 9, y: end.y - 9, width: 18, height: 18)), with: .color(Theme.brown))
                ctx.fill(Path(ellipseIn: CGRect(x: end.x - 4, y: end.y - 4, width: 8, height: 8)), with: .color(.white))
            }

            // السيارة: مؤشر اتجاه في دائرة، يتجه مع اتجاه الحركة (الرؤوس محسوبة مباشرة من اتجاه الحركة)
            let a = pts[i], b = pts[i + 1]
            let len = max(hypot(b.x - a.x, b.y - a.y), 0.0001)
            let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len   // اتجاه الحركة
            let nx = -uy, ny = ux                                 // العمودي عليه
            func pt(_ along: Double, _ side: Double) -> CGPoint {
                CGPoint(x: here.x + ux * along + nx * side, y: here.y + uy * along + ny * side)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: here.x - 26, y: here.y - 26, width: 52, height: 52)),
                     with: .color(Theme.desertOrange.opacity(0.18)))
            ctx.fill(Path(ellipseIn: CGRect(x: here.x - 15, y: here.y - 15, width: 30, height: 30)), with: .color(.white))
            var arrow = Path()
            arrow.move(to: pt(10, 0))
            arrow.addLine(to: pt(-8, 7.5))
            arrow.addLine(to: pt(-4, 0))
            arrow.addLine(to: pt(-8, -7.5))
            arrow.closeSubpath()
            ctx.fill(arrow, with: .color(Theme.desertOrange))
        }
        .accessibilityHidden(true)
    }

    /// مسار الردمية بإحداثيات نسبية (٠-١)، منحنيات بيزيه مقسومة إلى نقاط متساوية البعد تقريبًا.
    static let trackPoints: [CGPoint] = {
        typealias Seg = (CGPoint, CGPoint, CGPoint, CGPoint)
        let segs: [Seg] = [
            (CGPoint(x: 0.30, y: 0.135), CGPoint(x: 0.28, y: 0.25), CGPoint(x: 0.48, y: 0.30), CGPoint(x: 0.42, y: 0.42)),
            (CGPoint(x: 0.42, y: 0.42), CGPoint(x: 0.36, y: 0.55), CGPoint(x: 0.62, y: 0.52), CGPoint(x: 0.62, y: 0.66)),
            (CGPoint(x: 0.62, y: 0.66), CGPoint(x: 0.62, y: 0.74), CGPoint(x: 0.52, y: 0.74), CGPoint(x: 0.50, y: 0.80))
        ]
        func bez(_ s: Seg, _ t: Double) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * s.0.x + b * s.1.x + c * s.2.x + d * s.3.x, y: a * s.0.y + b * s.1.y + c * s.2.y + d * s.3.y)
        }
        var dense: [CGPoint] = []
        for s in segs { for k in 0..<100 { dense.append(bez(s, Double(k) / 100)) } }
        dense.append(segs.last!.3)
        // إعادة التقسيم بطول متساوٍ حتى تكون سرعة السيارة ثابتة
        var cum: [Double] = [0]
        for k in 1..<dense.count { cum.append(cum[k - 1] + hypot(dense[k].x - dense[k - 1].x, dense[k].y - dense[k - 1].y)) }
        let total = cum.last!
        var out: [CGPoint] = []
        var j = 0
        for n in 0...160 {
            let target = total * Double(n) / 160
            while j < cum.count - 2 && cum[j + 1] < target { j += 1 }
            let span = cum[j + 1] - cum[j]
            let f = span > 0 ? (target - cum[j]) / span : 0
            out.append(CGPoint(x: dense[j].x + (dense[j + 1].x - dense[j].x) * f, y: dense[j].y + (dense[j + 1].y - dense[j].y) * f))
        }
        return out
    }()
}
