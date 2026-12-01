import UIKit
import MapKit
import MapLibre

// MARK: - MapLibre

final class TaggedPolyline: MLNPolyline {
    var kind: MapOverlaySet.LineKind = .track
}

final class TaggedPointAnnotation: MLNPointAnnotation {
    var kind: MapOverlaySet.PinKind = .saved
    var symbol: String?
    var pinID: String = ""
}

/// يرسم MapOverlaySet على MLNMapView ويحدّثه فقط عند التغيّر.
enum MapLibreOverlayRenderer {
    /// يحدّث ما تغيّر فقط: العلامات التي لم تتغير تبقى، والخطوط تُستبدل عند تغيّرها.
    /// (حذف كل العناصر وإعادة إضافتها مع كل قراءة موقع كان يسبب تقطعًا عند التقريب والتحريك.)
    @MainActor static func apply(_ set: MapOverlaySet, to mapView: MLNMapView, previous: MapOverlaySet? = nil) {
        let existing = mapView.annotations ?? []
        if previous?.lines != set.lines || previous == nil {
            let old = existing.filter { $0 is TaggedPolyline }
            if !old.isEmpty { mapView.removeAnnotations(old) }
            var lines: [MLNAnnotation] = []
            for line in set.lines where line.coordinates.count > 1 {
                let coords = line.coordinates
                let poly = TaggedPolyline(coordinates: coords, count: UInt(coords.count))
                poly.kind = line.kind
                lines.append(poly)
            }
            if !lines.isEmpty { mapView.addAnnotations(lines) }
        }
        // العلامات: نحذف ما اختفى أو تغيّر ونضيف الجديد فقط
        let wanted = Dictionary(set.pins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var kept = Set<String>()
        var remove: [MLNAnnotation] = []
        for case let a as TaggedPointAnnotation in existing {
            if let p = wanted[a.pinID], p.kind == a.kind, p.title == (a.title ?? ""),
               p.coordinate.latitude == a.coordinate.latitude, p.coordinate.longitude == a.coordinate.longitude, !kept.contains(a.pinID) {
                kept.insert(a.pinID)
            } else {
                remove.append(a)
            }
        }
        if !remove.isEmpty { mapView.removeAnnotations(remove) }
        let add: [MLNAnnotation] = set.pins.filter { !kept.contains($0.id) }.map { pin in
            let a = TaggedPointAnnotation()
            a.coordinate = pin.coordinate
            a.title = pin.title
            a.subtitle = pin.subtitle
            a.kind = pin.kind
            a.symbol = pin.symbol
            a.pinID = pin.id
            return a
        }
        if !add.isEmpty { mapView.addAnnotations(add) }
    }

    static func strokeColor(for annotation: MLNShape) -> UIColor {
        guard let p = annotation as? TaggedPolyline else { return Theme.trackUI }
        return color(for: p.kind)
    }

    static func lineWidth(for annotation: MLNShape) -> CGFloat {
        guard let p = annotation as? TaggedPolyline else { return 4 }
        return width(for: p.kind)
    }

    /// صورة العلامة: دائرة ملونة حسب النوع.
    @MainActor static func image(for annotation: MLNAnnotation, mapView: MLNMapView) -> MLNAnnotationImage? {
        guard let a = annotation as? TaggedPointAnnotation else { return nil }
        let reuse = "pin-\(a.kind)-\(a.symbol ?? "")"
        if let cached = mapView.dequeueReusableAnnotationImage(withIdentifier: reuse) { return cached }
        let img = PinImageFactory.image(kind: a.kind, symbol: a.symbol)
        return MLNAnnotationImage(image: img, reuseIdentifier: reuse)
    }
}

// MARK: - MapKit (UIKit) — تستخدمه CarPlay

final class TaggedMKPolyline: MKPolyline {
    var kind: MapOverlaySet.LineKind = .track
}

final class TaggedMKAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    let kind: MapOverlaySet.PinKind
    let symbol: String?
    init(pin: MapOverlaySet.Pin) {
        coordinate = pin.coordinate; title = pin.title; subtitle = pin.subtitle; kind = pin.kind; symbol = pin.symbol
    }
}

enum MapKitOverlayRenderer {
    @MainActor static func apply(_ set: MapOverlaySet, to mapView: MKMapView) {
        // طبقات البيانات (الردميات والتغطية والأمطار) لها مُحدِّث مستقل فلا تُحذف هنا
        mapView.removeOverlays(mapView.overlays.filter { $0 is TaggedMKPolyline })
        mapView.removeAnnotations(mapView.annotations.filter { $0 is TaggedMKAnnotation })
        for line in set.lines where line.coordinates.count > 1 {
            let coords = line.coordinates
            let count = coords.count
            let poly = TaggedMKPolyline(coordinates: coords, count: count)
            poly.kind = line.kind
            mapView.addOverlay(poly, level: .aboveRoads)
        }
        mapView.addAnnotations(set.pins.map(TaggedMKAnnotation.init))
    }

    @MainActor static func renderer(for overlay: MKOverlay) -> MKOverlayRenderer {
        guard let p = overlay as? TaggedMKPolyline else { return MKOverlayRenderer(overlay: overlay) }
        let r = MKPolylineRenderer(polyline: p)
        r.strokeColor = color(for: p.kind)
        r.lineWidth = width(for: p.kind)
        if p.kind == .direct { r.lineDashPattern = [10, 8] }
        r.lineCap = .round
        return r
    }

    @MainActor static func view(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        guard let a = annotation as? TaggedMKAnnotation else { return nil }
        let id = "pin-\(a.kind)"
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
            ?? MKMarkerAnnotationView(annotation: a, reuseIdentifier: id)
        v.annotation = a
        v.markerTintColor = PinImageFactory.color(kind: a.kind)
        v.glyphImage = UIImage(systemName: a.symbol ?? PinImageFactory.symbol(kind: a.kind))
        switch a.kind {
        case .destination, .friend: v.displayPriority = .required
        case .landmark, .reserve: v.displayPriority = .defaultLow
        case .stop, .resume: v.displayPriority = .defaultLow
        default: v.displayPriority = .defaultHigh
        }
        v.canShowCallout = true
        // أسماء الأماكن المعروفة تظهر عند توفر مساحة فقط حتى لا تزدحم الشاشة
        v.titleVisibility = a.kind == .landmark || a.kind == .community || a.kind == .reserve ? .adaptive : .visible
        return v
    }
}

// MARK: - مشترك

private func color(for kind: MapOverlaySet.LineKind) -> UIColor {
    switch kind {
    case .track: return Theme.trackUI
    case .importedTrack: return UIColor.systemPurple
    case .community: return UIColor(red: 0.55, green: 0.30, blue: 0.12, alpha: 0.85)
    case .myTracks: return Theme.myTracksUI
    case .qibla: return UIColor(red: 0.05, green: 0.45, blue: 0.25, alpha: 0.95)
    case .direct: return Theme.directLineUI
    case .road: return Theme.routeUI
    case .roadDone: return UIColor.systemGray.withAlphaComponent(0.75)
    case .routeAlt: return UIColor(red: 0.55, green: 0.62, blue: 0.72, alpha: 0.9)
    }
}

private func width(for kind: MapOverlaySet.LineKind) -> CGFloat {
    switch kind {
    case .road: return 5
    case .roadDone: return 4.5
    case .routeAlt: return 4.5
    case .direct: return 3
    case .track, .importedTrack: return 4
    case .community: return 3
    case .myTracks: return 3
    case .qibla: return 4
    }
}

enum PinImageFactory {
    static func color(kind: MapOverlaySet.PinKind) -> UIColor {
        switch kind {
        case .saved: return Theme.desertOrangeUI
        case .destination: return UIColor.systemRed
        case .waypoint: return Theme.directLineUI
        case .picked: return UIColor.systemPink
        case .start: return UIColor.systemGreen
        case .search: return Theme.brownUI
        case .landmark: return UIColor(red: 0.45, green: 0.36, blue: 0.27, alpha: 1)
        case .community: return UIColor(red: 0.18, green: 0.55, blue: 0.45, alpha: 1)
        case .stop: return UIColor(red: 0.85, green: 0.33, blue: 0.20, alpha: 1)
        case .resume: return UIColor(red: 0.20, green: 0.60, blue: 0.30, alpha: 1)
        case .coverage: return UIColor.systemTeal
        case .friend: return UIColor.systemIndigo
        case .reserve: return UIColor(red: 0.18, green: 0.49, blue: 0.20, alpha: 1)
        }
    }

    static func symbol(kind: MapOverlaySet.PinKind) -> String {
        switch kind {
        case .saved: return "mappin"
        case .destination: return "flag.checkered"
        case .waypoint: return "smallcircle.filled.circle"
        case .picked: return "scope"
        case .start: return "house"
        case .search: return "magnifyingglass"
        case .landmark: return "mappin.circle"
        case .community: return "person.2.fill"
        case .stop: return "pause.fill"
        case .resume: return "play.fill"
        case .coverage: return "antenna.radiowaves.left.and.right"
        case .friend: return "person.fill"
        case .reserve: return "leaf.fill"
        }
    }

    @MainActor static func image(kind: MapOverlaySet.PinKind, symbol custom: String? = nil) -> UIImage {
        // علامات الوقفات صغيرة حتى لا تزاحم بداية الرحلة ونهايتها
        let size = kind.isSmall ? CGSize(width: 18, height: 18) : CGSize(width: 30, height: 30)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            color(kind: kind).resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).setFill()
            UIBezierPath(ovalIn: rect).fill()
            UIColor.white.setStroke()
            let ring = UIBezierPath(ovalIn: rect)
            ring.lineWidth = kind.isSmall ? 2 : 2.5
            ring.stroke()
            if let glyph = UIImage(systemName: custom ?? symbol(kind: kind),
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: kind.isSmall ? 7 : 13, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let g = glyph.size
                glyph.draw(in: CGRect(x: (size.width - g.width) / 2, y: (size.height - g.height) / 2, width: g.width, height: g.height))
            }
        }
    }
}
