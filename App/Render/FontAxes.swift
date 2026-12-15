import Foundation
import CoreText

struct EditableFontAxis: Identifiable {
    let id: Int
    let name: String
    let range: ClosedRange<Double>
    let initial: Double

    static func available(_ font: CTFont) -> [Self] {
        guard let axes = CTFontCopyVariationAxes(font) as? [[String: Any]] else { return [] }
        let current = CTFontCopyVariation(font) as? [NSNumber: NSNumber]
        return axes.compactMap { info -> Self? in
            guard let key = info[kCTFontVariationAxisIdentifierKey as String] as? NSNumber,
                  let start = info[kCTFontVariationAxisMinimumValueKey as String] as? NSNumber,
                  let end = info[kCTFontVariationAxisMaximumValueKey as String] as? NSNumber,
                  let value = info[kCTFontVariationAxisDefaultValueKey as String] as? NSNumber,
                  start.doubleValue.isFinite, end.doubleValue.isFinite, start.doubleValue < end.doubleValue else { return nil }
            let name = info[kCTFontVariationAxisNameKey as String] as? String ?? "Axis " + key.stringValue
            return Self(id: key.intValue, name: name, range: start.doubleValue...end.doubleValue,
                        initial: current?[key]?.doubleValue ?? value.doubleValue)
        }
    }

    static func coordinates(_ font: CTFont) -> [Int: Double] {
        guard let actual = CTFontCopyVariation(font) as? [NSNumber: NSNumber] else { return [:] }
        var result = [Int: Double]()
        for (k, v) in actual where v.doubleValue.isFinite { result[k.intValue] = v.doubleValue }
        return result
    }

    static func key(_ coordinates: [Int: Double]) -> String {
        coordinates.keys.sorted().map { String($0) + "=" + String(coordinates[$0] ?? 0) }.joined(separator: ",")
    }

    static func font(_ name: String, size: CGFloat, coordinates: [Int: Double]) -> CTFont {
        let base = CTFontCreateWithName(name as CFString, size, nil)
        guard !coordinates.isEmpty else { return base }
        var values = (CTFontCopyVariation(base) as? [NSNumber: NSNumber]) ?? [:]
        var changed = false
        for axis in available(base) {
            guard let value = coordinates[axis.id], value.isFinite else { continue }
            values[NSNumber(value: axis.id)] = NSNumber(value: min(axis.range.upperBound, max(axis.range.lowerBound, value)))
            changed = true
        }
        guard changed else { return base }
        let attrs = [kCTFontVariationAttribute as String: values] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes(attrs)
        return CTFontCreateCopyWithAttributes(base, size, nil, descriptor)
    }
}
