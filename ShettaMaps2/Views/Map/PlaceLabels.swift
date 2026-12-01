import UIKit
import SwiftUI
import MapLibre

/// أسماء البر على الخريطة نفسها كنص (مثل الخرائط الطبوغرافية): الجبال والأودية والشعبان والفياض والنفود،
/// مرتبة حسب الأهمية حتى لا تتداخل، وبقية الأماكن (ماء، وقود، غار…) برمز صغير مع الاسم.
enum PlaceLabelStyle {
    static func kind(forSymbol symbol: String?) -> PlaceKind? {
        guard let symbol else { return nil }
        return PlaceKind.allCases.first { $0.icon == symbol }
    }

    /// معالم طبيعية تُكتب أسماؤها نصًا بلا دبوس.
    static func isNatural(_ k: PlaceKind?) -> Bool {
        guard let k else { return false }
        return [.nafud, .mountain, .valley, .shaib, .rawdah].contains(k)
    }

    /// الأولوية عند التزاحم (الأصغر يظهر أولًا): النفود ثم الجبال ثم الأودية ثم الفياض ثم الشعبان.
    static func rank(_ k: PlaceKind?) -> Int {
        switch k {
        case .nafud: return 0
        case .mountain: return 1
        case .valley: return 2
        case .rawdah: return 3
        case .water, .coldWater, .fuel: return 4
        case .shaib: return 5
        default: return 6
        }
    }

    static func uiColor(_ k: PlaceKind?) -> UIColor {
        switch k {
        case .nafud: return UIColor(red: 0.66, green: 0.40, blue: 0.12, alpha: 1)
        case .mountain: return UIColor(red: 0.38, green: 0.26, blue: 0.17, alpha: 1)
        case .valley, .shaib: return UIColor(red: 0.13, green: 0.38, blue: 0.68, alpha: 1)
        case .rawdah: return UIColor(red: 0.16, green: 0.47, blue: 0.20, alpha: 1)
        default: return UIColor(red: 0.25, green: 0.22, blue: 0.20, alpha: 1)
        }
    }

    static func color(_ k: PlaceKind?) -> Color { Color(uiColor: uiColor(k)) }

    /// يستبعد الأسماء غير الصالحة للعرض، مثل معرّفات ويكي بيانات الخام («Q11926190») أو الأرقام وحدها.
    static func isCleanName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard n.count >= 2, n.contains(where: \.isLetter) else { return false }
        if n.range(of: #"^[A-Za-z]{0,2}\d{3,}$"#, options: .regularExpression) != nil { return false }
        if n.range(of: #"\bQ\d{4,}\b"#, options: .regularExpression) != nil { return false }
        return true
    }

    private static func hex(_ c: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    static let textLayerID = "samt-places-text"
    static let iconLayerID = "samt-places-icon"

    /// طبقة الأسماء في MapLibre: يرسمها محرك الخريطة نفسه (سريعة، وتمنع التداخل حسب الأولوية).
    @MainActor static func apply(_ pins: [MapOverlaySet.Pin], on map: MLNMapView) {
        guard let style = map.style else { return }
        var feats: [MLNPointFeature] = []
        var icons = Set<String>()
        for p in pins {
            let k = kind(forSymbol: p.symbol)
            let f = MLNPointFeature()
            f.coordinate = p.coordinate
            let natural = isNatural(k)
            var attrs: [String: Any] = ["id": p.id, "name": p.title, "rank": rank(k), "color": hex(uiColor(k)), "n": natural ? 1 : 0]
            if !natural {
                let icon = "samt-place-\(p.symbol ?? "pin")"
                attrs["icon"] = icon
                icons.insert(p.symbol ?? "")
            }
            f.attributes = attrs
            feats.append(f)
        }
        for s in icons where style.image(forName: "samt-place-\(s)") == nil {
            style.setImage(PinImageFactory.image(kind: .landmark, symbol: s.isEmpty ? nil : s), forName: "samt-place-\(s)")
        }
        let shape = MLNShapeCollectionFeature(shapes: feats)
        if let src = style.source(withIdentifier: "samt-places") as? MLNShapeSource {
            src.shape = shape
            return
        }
        let src = MLNShapeSource(identifier: "samt-places", shape: shape, options: nil)
        style.addSource(src)

        let font = NSExpression(forConstantValue: ["Noto Sans Bold"])
        let textColor = NSExpression(mglJSONObject: ["to-color", ["get", "color"]])
        let size = NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], 7, 11, 12, 13, 16, 15])

        let text = MLNSymbolStyleLayer(identifier: textLayerID, source: src)
        text.predicate = NSPredicate(format: "n == 1")
        text.text = NSExpression(forKeyPath: "name")
        text.textFontNames = font
        text.textFontSize = size
        text.textColor = textColor
        text.textHaloColor = NSExpression(forConstantValue: UIColor.white.withAlphaComponent(0.92))
        text.textHaloWidth = NSExpression(forConstantValue: 1.6)
        text.maximumTextWidth = NSExpression(forConstantValue: 8)
        text.symbolSortKey = NSExpression(forKeyPath: "rank")
        text.textPadding = NSExpression(forConstantValue: 4)

        let icon = MLNSymbolStyleLayer(identifier: iconLayerID, source: src)
        icon.predicate = NSPredicate(format: "n == 0")
        icon.iconImageName = NSExpression(forKeyPath: "icon")
        icon.iconScale = NSExpression(forConstantValue: 0.8)
        icon.text = NSExpression(forKeyPath: "name")
        icon.textFontNames = font
        icon.textFontSize = NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], 7, 10, 14, 12.5])
        icon.textColor = textColor
        icon.textHaloColor = NSExpression(forConstantValue: UIColor.white.withAlphaComponent(0.92))
        icon.textHaloWidth = NSExpression(forConstantValue: 1.4)
        icon.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.6)))
        icon.textOptional = NSExpression(forConstantValue: true)
        icon.symbolSortKey = NSExpression(forKeyPath: "rank")

        style.addLayer(text)
        style.addLayer(icon)
    }

    /// المعرّف الذي ضغط عليه المستخدم (اسم أو رمز) في طبقة الأسماء.
    @MainActor static func pinID(at point: CGPoint, on map: MLNMapView) -> String? {
        let rect = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        let feats = map.visibleFeatures(in: rect, styleLayerIdentifiers: [textLayerID, iconLayerID])
        return feats.first?.attribute(forKey: "id") as? String
    }
}

/// نقشة الرمل فوق مناطق النفود والعروق في الخرائط المنزلة (طبقة landcover: class=sand).
enum SandPattern {
    static let imageName = "samt-sand-pattern"

    static func image() -> UIImage {
        let size = CGSize(width: 36, height: 24)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            c.setStrokeColor(UIColor(red: 0.80, green: 0.58, blue: 0.30, alpha: 0.55).cgColor)
            c.setLineWidth(1.3)
            c.setLineCap(.round)
            // أقواس صغيرة تشبه الكثبان، متداخلة بين الصفين
            for (x, y) in [(4.0, 8.0), (22.0, 8.0), (13.0, 20.0), (31.0, 20.0)] {
                c.move(to: CGPoint(x: x - 4, y: y))
                c.addQuadCurve(to: CGPoint(x: x + 4, y: y), control: CGPoint(x: x, y: y - 4.5))
            }
            c.strokePath()
        }
    }

    @MainActor static func apply(on map: MLNMapView) {
        guard let style = map.style, style.layer(withIdentifier: "samt-sand") == nil,
              let source = style.sources.first(where: { ($0 as? MLNVectorTileSource) != nil }) else { return }
        style.setImage(image(), forName: imageName)
        let layer = MLNFillStyleLayer(identifier: "samt-sand", source: source)
        layer.sourceLayerIdentifier = "landcover"
        layer.predicate = NSPredicate(format: "class == 'sand'")
        layer.fillPattern = NSExpression(forConstantValue: imageName)
        layer.fillOpacity = NSExpression(mglJSONObject: ["interpolate", ["linear"], ["zoom"], 6, 0.5, 10, 0.9])
        if let base = style.layer(withIdentifier: "landcover_sand") {
            style.insertLayer(layer, above: base)
        } else if let water = style.layers.first(where: { $0.identifier.hasPrefix("water") }) {
            style.insertLayer(layer, below: water)
        }
    }
}
