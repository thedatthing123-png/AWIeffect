import Foundation

enum ImportedProjectFormat: String, Codable, Equatable {
    case afterEffects, alightMotion

    var title: String {
        switch self {
        case .afterEffects: return "After Effects"
        case .alightMotion: return "Alight Motion"
        }
    }
}

/// Source-native data lives beside the editable adapter tracks. It is inert and
/// can outlive a missing renderer without dropping the source effect from the stack.
struct ImportedProperty: Codable, Equatable {
    var name: String
    var attributes: [String: String]? = nil
    var text: String? = nil
    var bytes: Data? = nil
    var children: [ImportedProperty] = []
}

struct ImportedEffect: Codable, Equatable {
    enum Support: String, Codable { case nativeAdapter, approximation, unavailable, layerSettings }
    var format: ImportedProjectFormat
    var matchName: String
    var displayName: String
    var support: Support
    var version = 1
    var properties: [ImportedProperty] = []
    var sourceCurves: [UInt8]? = nil
    var editedCurves: [UInt8]? = nil
    var phaseOrigin: Double? = nil
    var rateScale: Double? = nil
    /// Authored length before a paste, trim, reverse or speed change.
    var sourceDuration: Double? = nil

    var sourceID: String { "\(format.rawValue):\(matchName)" }

    /// Format only the fallback XML identifier. A supplied title, plug-in name
    /// or vendor ID in the source record must survive a save unchanged.
    var stackTitle: String {
        let label = displayName.isEmpty ? matchName : displayName
        guard format == .alightMotion, label == matchName, matchName.contains("."),
              let tail = matchName.split(separator: ".").last else { return label }
        var title = ""
        var previous: Character?
        for c in tail.prefix(128) {
            if c == "_" || c == "-" || c.isWhitespace {
                previous = " "
                continue
            }
            let boundary = previous == " " || (c.isUppercase && previous?.isLowercase == true)
            if boundary && !title.isEmpty { title.append(" ") }
            title += title.isEmpty || boundary ? c.uppercased() : String(c)
            previous = c
        }
        return title.isEmpty ? label : title
    }

    /// Read from the immutable original only when inspecting a source. Keep
    /// duplicate properties, unknown keys and their order, including easing.
    var xmlControls: [ImportedProperty] {
        guard format == .alightMotion else { return [] }
        return properties.flatMap { $0.children.filter { $0.name == "property" } }
    }

}

struct ImportedFootage: Codable, Equatable {
    var name: String
    var sourceReference: String
    /// Numeric AEP footage IDs are only unique within their originating document.
    var sourceDocument: UUID? = nil
    /// A missing audio track occupies time, without drawing a solid or
    /// asking AVFoundation to open a file that hasn't been linked yet.
    var soundOnly: Bool? = nil
}
