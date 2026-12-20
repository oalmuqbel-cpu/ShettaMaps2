import SwiftUI
import Charts

/// أرقام ملخص المسارات المسجلة، محسوبة من المسارات نفسها.
struct TracksSummary: Equatable {
    struct Day: Equatable, Identifiable {
        let date: Date
        let label: String
        let meters: Double
        var id: Date { date }
    }

    var days: [Day]
    var weekMeters: Double
    var lastWeekMeters: Double
    var totalMeters: Double
    var totalSeconds: Double
    var count: Int
    var longestMeters: Double

    static let weekdayNames = ["أحد", "اثنين", "ثلاثاء", "أربعاء", "خميس", "جمعة", "سبت"]

    /// tracks: (بداية المسار، المسافة، المدة).
    static func make(_ tracks: [(start: Date, meters: Double, seconds: Double)], now: Date = Date(),
                     calendar: Calendar = .current) -> TracksSummary {
        let today = calendar.startOfDay(for: now)
        var days: [Day] = []
        for back in (0..<7).reversed() {
            let d = calendar.date(byAdding: .day, value: -back, to: today)!
            let next = calendar.date(byAdding: .day, value: 1, to: d)!
            let m = tracks.filter { $0.start >= d && $0.start < next }.reduce(0) { $0 + $1.meters }
            let wd = calendar.component(.weekday, from: d)
            days.append(Day(date: d, label: weekdayNames[wd - 1], meters: m))
        }
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today)!
        let lastWeekStart = calendar.date(byAdding: .day, value: -13, to: today)!
        let week = tracks.filter { $0.start >= weekStart }.reduce(0) { $0 + $1.meters }
        let lastWeek = tracks.filter { $0.start >= lastWeekStart && $0.start < weekStart }.reduce(0) { $0 + $1.meters }
        return TracksSummary(days: days, weekMeters: week, lastWeekMeters: lastWeek,
                             totalMeters: tracks.reduce(0) { $0 + $1.meters },
                             totalSeconds: tracks.reduce(0) { $0 + $1.seconds },
                             count: tracks.count,
                             longestMeters: tracks.map(\.meters).max() ?? 0)
    }

    /// تحية حسب وقت اليوم.
    static func greeting(at date: Date = Date(), calendar: Calendar = .current) -> String {
        let h = calendar.component(.hour, from: date)
        return (5..<12).contains(h) ? "صباح الخير" : "مساء الخير"
    }
}

/// لوحة الملخص أعلى قائمة المسارات: مسافة هذا الأسبوع بالأيام، ومجموع ما سجلته.
struct TracksSummaryCard: View {
    let summary: TracksSummary

    var body: some View {
        VStack(alignment: .leading, spacing: DS.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TracksSummary.greeting()).font(.title2.weight(.bold))
                Text("هذا ملخص طلعاتك المسجلة").font(.subheadline).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("هذا الأسبوع").font(.caption).foregroundStyle(.secondary)
                Text(Fmt.distance(summary.weekMeters)).font(.system(size: 34, weight: .bold, design: .rounded))
                if let change = changeText {
                    Text(change).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }

            Chart(summary.days) { d in
                BarMark(x: .value("اليوم", d.label), y: .value("كم", d.meters / 1000))
                    .foregroundStyle(d.date == summary.days.last?.date ? Theme.desertOrange : Theme.desertOrange.opacity(0.35))
                    .cornerRadius(5)
            }
            .chartYAxis {
                AxisMarks(position: .leading) { v in
                    AxisGridLine()
                    AxisValueLabel { if let km = v.as(Double.self) { Text("\(Int(km)) كم") } }
                }
            }
            .frame(height: 140)
            .accessibilityLabel("المسافة اليومية خلال آخر سبعة أيام")

            Grid(horizontalSpacing: DS.s, verticalSpacing: DS.s) {
                GridRow {
                    stat("المسارات", "\(summary.count)")
                    stat("المسافة الكلية", Fmt.distance(summary.totalMeters))
                }
                GridRow {
                    stat("الوقت في البر", Fmt.duration(summary.totalSeconds))
                    stat("أطول مسار", Fmt.distance(summary.longestMeters))
                }
            }
        }
        .padding(.vertical, DS.s)
    }

    private var changeText: String? {
        guard summary.lastWeekMeters > 0 else { return nil }
        let pct = Int(((summary.weekMeters - summary.lastWeekMeters) / summary.lastWeekMeters * 100).rounded())
        if pct == 0 { return "مثل الأسبوع الماضي" }
        return pct > 0 ? "أكثر من الأسبوع الماضي بـ \(pct)٪" : "أقل من الأسبوع الماضي بـ \(-pct)٪"
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(DS.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DS.controlRadius, style: .continuous).fill(Theme.sand.opacity(0.7)))
    }
}
