import Foundation

/// Small restart record. A partial movie is never presented as a usable file.
/// The project, original media and cached frames do not enter UserDefaults.
struct ExportRecipe: Codable, Equatable {
    let settings: ExportSettings
    let name: String
    let pending: Bool

    static func key(_ id: UUID) -> String { "awi.export.recipe.\(id.uuidString)" }

    func save(_ id: UUID, to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(id))
    }

    static func load(_ id: UUID, from defaults: UserDefaults = .standard) -> ExportRecipe? {
        guard let data = defaults.data(forKey: key(id)),
              let copy = try? JSONDecoder().decode(Self.self, from: data),
              copy.settings.scale > 0, copy.settings.scale <= 4320,
              (1...240).contains(copy.settings.fps ?? 30) else { return nil }
        return copy
    }

    func adjusted(for project: Project) -> ExportSettings? {
        guard settings.hasOutput(in: project.duration) else { return nil }
        var copy = settings
        copy.start = max(0, settings.start)
        if let end = settings.end { copy.end = min(end, project.duration) }
        return copy
    }
}

extension Exporter {
    /// Approximate temporary disk use for the disk-backed audio passes. The
    /// movie itself streams to its final volume and is moved, never duplicated.
    /// Nested repetitions, compression and decoder caches vary by device.
    static func estimatedAudioScratch(_ project: Project, format: ExportFormat) -> Double {
        guard format != .gif, format != .pngSequence else { return 0 }
        var outputs = 0.0, longestInput = 0.0
        for layer in project.layers where layer.hasAudio && layer.isVisible {
            let duration = max(0, layer.outPoint - layer.inPoint)
            if layer.speed < 0 || layer.timeRemap != nil {
                outputs += duration
                var decoded = duration * abs(layer.speed)
                if layer.timeRemap != nil, case .audio(_, let length) = layer.content { decoded = length }
                longestInput = max(longestInput, decoded)
            }
            if layer.audioFX?.needsProcessing == true { outputs += duration }
        }
        return (outputs + longestInput) * 48_000 * 2 * 4
    }
}
