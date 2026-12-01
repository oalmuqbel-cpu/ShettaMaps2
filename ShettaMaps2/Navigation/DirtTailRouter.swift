import Foundation
import CoreLocation

/// يكمل طريق السيارة على الردميات حين تكون الوجهة في البر بعيدة عن الطرق المعروفة:
/// يبني شبكة صغيرة من الردميات حول الوجهة (المسجلة في OpenStreetMap والمرصودة من الأقمار الصناعية)،
/// ويربطها بالطريق المحسوب، ثم يختار أقصر وقت: الطريق حتى نقطة التفرّع، ثم الردمية حتى أقرب نقطة للوجهة.
/// ما يبقى بعد نهاية الردمية يُرشد إليه بخط مستقيم (مع تنبيه نهاية الطريق المعروف).
enum DirtTailRouter {
    struct Track {
        var coordinates: [CLLocationCoordinate2D]
        /// ردمية مؤكدة (OSM) أو مرصودة (أقمار صناعية).
        var detected: Bool
    }

    /// سرعات تقديرية (م/ث): الردمية المؤكدة ٢٥ كم/س، المرصودة ١٨ كم/س، والبر خارج الطرق ٢٠ كم/س.
    static let trackSpeed = 25 / 3.6, detectedSpeed = 18 / 3.6, offRoadSpeed = 20 / 3.6
    /// أبعد مسافة لربط ردمية بالطريق أو بردمية أخرى، ولاعتبار نهاية الردمية قريبة من الوجهة.
    static let joinRadius = 45.0, attachRadius = 80.0, reachRadius = 600.0

    /// يُرجع طريقًا ممتدًا على الردميات إن قرّب الوجهة فعلًا (وإلا nil ويبقى الطريق كما هو).
    static func extend(_ route: RoadRoute, to destination: CLLocationCoordinate2D, tracks: [Track]) -> RoadRoute? {
        guard route.coordinates.count > 1, let end = route.coordinates.last else { return nil }
        let originalGap = GeoMath.distance(end, destination)
        guard originalGap > RoadRoutingService.offRoadThreshold, !tracks.isEmpty else { return nil }

        // ١) عقد الشبكة: رؤوس الردميات (موحّدة كل ~١٠ م) وحوافها على امتدادها
        var nodes: [CLLocationCoordinate2D] = []
        var index: [Int64: Int] = [:]
        var adj: [[(to: Int, cost: Double, len: Double)]] = []
        let grid = SpatialGrid(cell: 0.001)
        func key(_ c: CLLocationCoordinate2D) -> Int64 {
            Int64((c.latitude * 1e4).rounded()) << 32 ^ Int64((c.longitude * 1e4).rounded() + 2_000_000)
        }
        func node(_ c: CLLocationCoordinate2D) -> Int {
            let k = key(c)
            if let i = index[k] { return i }
            nodes.append(c); adj.append([]); index[k] = nodes.count - 1
            grid.insert(c, id: nodes.count - 1)
            return nodes.count - 1
        }
        func link(_ a: Int, _ b: Int, speed: Double) {
            guard a != b else { return }
            let len = GeoMath.distance(nodes[a], nodes[b])
            adj[a].append((b, len / speed, len)); adj[b].append((a, len / speed, len))
        }
        var endpoints: [Int] = []
        for t in tracks where t.coordinates.count > 1 {
            let speed = t.detected ? detectedSpeed : trackSpeed
            var prev = node(t.coordinates[0])
            endpoints.append(prev)
            for c in t.coordinates.dropFirst() {
                let n = node(c)
                link(prev, n, speed: speed)
                prev = n
            }
            endpoints.append(prev)
        }
        guard !nodes.isEmpty else { return nil }
        // ٢) وصل الردميات المتقاطعة أو المتقاربة (البيانات المرصودة مقطّعة)
        for e in endpoints {
            for j in grid.near(nodes[e], radius: joinRadius) where j != e && !adj[e].contains(where: { $0.to == j }) {
                link(e, j, speed: offRoadSpeed)
            }
        }

        // ٣) المصادر: نقاط الطريق المحسوب القريبة من الردميات، بتكلفة الوصول إليها على الطريق
        let total = max(route.distance, 1)
        var cumulative = [0.0]
        for (a, b) in zip(route.coordinates, route.coordinates.dropFirst()) { cumulative.append(cumulative.last! + GeoMath.distance(a, b)) }
        let scale = route.distance > 0 ? route.distance / max(cumulative.last!, 1) : 1
        var dist = [Double](repeating: .infinity, count: nodes.count)
        var from = [Int](repeating: -1, count: nodes.count)
        var source = [Int](repeating: -1, count: nodes.count)   // رقم نقطة الطريق التي خرجنا منها
        var heap = MinHeap()
        for (i, c) in route.coordinates.enumerated() {
            for n in grid.near(c, radius: attachRadius) {
                let t = route.expectedTravelTime * (cumulative[i] * scale / total) + GeoMath.distance(c, nodes[n]) / offRoadSpeed
                if t < dist[n] { dist[n] = t; source[n] = i; from[n] = -1; heap.push(t, n) }
            }
        }
        guard !heap.isEmpty else { return nil }

        // ٤) أقصر وقت على الردميات (Dijkstra)
        while let (d, u) = heap.pop() {
            guard d <= dist[u] else { continue }
            for e in adj[u] where d + e.cost < dist[e.to] {
                dist[e.to] = d + e.cost; from[e.to] = u; source[e.to] = source[u]
                heap.push(dist[e.to], e.to)
            }
        }

        // ٥) أفضل نقطة نهاية: أقل وقت كلي حتى الوجهة (الردمية ثم ما تبقى في البر)
        let originalTime = route.expectedTravelTime + originalGap / offRoadSpeed
        var best: (node: Int, time: Double, gap: Double)?
        for n in grid.near(destination, radius: max(reachRadius, 0)) where dist[n].isFinite {
            let gap = GeoMath.distance(nodes[n], destination)
            let t = dist[n] + gap / offRoadSpeed
            if best == nil || t < best!.time { best = (n, t, gap) }
        }
        // الأقرب للوجهة إن لم تصل ردمية لنطاق ٦٠٠ م: نقبله فقط إن قرّب المسافة كثيرًا
        if best == nil {
            for n in nodes.indices where dist[n].isFinite {
                let gap = GeoMath.distance(nodes[n], destination)
                let t = dist[n] + gap / offRoadSpeed
                if gap < originalGap * 0.5, best == nil || t < best!.time { best = (n, t, gap) }
            }
        }
        guard let b = best, b.gap < originalGap - 150, b.time < originalTime * 1.6 + 600 else { return nil }

        // ٦) بناء الطريق الجديد: جزء الطريق حتى التفرّع ثم الردمية
        var path: [Int] = []
        var cur = b.node
        while cur >= 0 { path.append(cur); cur = from[cur] }
        path.reverse()
        let junctionIndex = source[path[0]]
        guard junctionIndex >= 0 else { return nil }
        let roadPart = Array(route.coordinates[0...junctionIndex])
        let dirtPart = path.map { nodes[$0] }
        let roadLen = cumulative[junctionIndex] * scale
        let dirtLen = GeoMath.pathLength([roadPart.last!] + dirtPart)
        let dirtTime = b.time - b.gap / offRoadSpeed - route.expectedTravelTime * (roadLen / total)

        // التعليمات: نبقي منعطفات الطريق قبل التفرّع، ثم «ادخل الردمية»، ثم الوصول لنهايتها
        var steps: [RoadStep] = []
        var walked = 0.0
        for s in route.steps {
            if walked + s.distance < roadLen - 30 { steps.append(s); walked += s.distance } else { break }
        }
        let junction = roadPart.last!
        let inBearing = roadPart.count > 1 ? GeoMath.bearing(from: roadPart[roadPart.count - 2], to: junction) : nil
        let outBearing = dirtPart.first(where: { GeoMath.distance($0, junction) > 15 }).map { GeoMath.bearing(from: junction, to: $0) }
        var angle = 0.0
        if let i = inBearing, let o = outBearing { angle = GeoMath.angleDelta(from: i, to: o) }
        let side = angle > 30 ? " يمينًا" : angle < -30 ? " يسارًا" : ""
        steps.append(RoadStep(instruction: "ادخل الردمية\(side)", distance: max(0, roadLen - walked), endCoordinate: junction,
                              turnAngle: angle, startCoordinate: steps.last?.endCoordinate ?? route.coordinates.first))
        steps.append(RoadStep(instruction: "الوصول إلى الوجهة", distance: dirtLen, endCoordinate: dirtPart.last!,
                              turnAngle: nil, startCoordinate: junction))

        var out = route
        out.coordinates = roadPart + dirtPart
        out.steps = steps
        out.distance = roadLen + dirtLen
        out.expectedTravelTime = route.expectedTravelTime * (roadLen / total) + max(0, dirtTime)
        out.usesDirt = true
        out.offRoadTail = 0
        return out
    }
}

/// شبكة مكانية بسيطة للبحث عن النقاط القريبة.
final class SpatialGrid {
    private let cell: Double
    private var buckets: [Int64: [Int]] = [:]
    private var points: [Int: CLLocationCoordinate2D] = [:]
    init(cell: Double) { self.cell = cell }
    private func k(_ la: Int, _ lo: Int) -> Int64 { Int64(la) << 32 ^ Int64(lo + 1_000_000) }
    func insert(_ c: CLLocationCoordinate2D, id: Int) {
        points[id] = c
        buckets[k(Int(floor(c.latitude / cell)), Int(floor(c.longitude / cell))), default: []].append(id)
    }
    func near(_ c: CLLocationCoordinate2D, radius: Double) -> [Int] {
        let r = Int(ceil(radius / (cell * 100_000))) + 1
        let la = Int(floor(c.latitude / cell)), lo = Int(floor(c.longitude / cell))
        var out: [Int] = []
        for i in -r...r { for j in -r...r {
            for id in buckets[k(la + i, lo + j)] ?? [] where GeoMath.distance(points[id]!, c) <= radius { out.append(id) }
        } }
        return out
    }
}

/// كومة صغرى لـ Dijkstra.
struct MinHeap {
    private var a: [(Double, Int)] = []
    var isEmpty: Bool { a.isEmpty }
    mutating func push(_ p: Double, _ v: Int) {
        a.append((p, v)); var i = a.count - 1
        while i > 0 { let pa = (i - 1) / 2; if a[pa].0 <= a[i].0 { break }; a.swapAt(pa, i); i = pa }
    }
    mutating func pop() -> (Double, Int)? {
        guard !a.isEmpty else { return nil }
        let top = a[0]; let last = a.removeLast()
        if !a.isEmpty {
            a[0] = last; var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1; var m = i
                if l < a.count, a[l].0 < a[m].0 { m = l }
                if r < a.count, a[r].0 < a[m].0 { m = r }
                if m == i { break }
                a.swapAt(i, m); i = m
            }
        }
        return top
    }
}
