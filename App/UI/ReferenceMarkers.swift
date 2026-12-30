import SwiftUI

extension ShotEvidence {
    /// Evaluate the same source clock as playback, including reversed and repeated ranges.
    /// One source cue can land several times when the artist loops a speed curve.
    func markers(for layer: Layer, fps: Double) -> [TimelineMarker] {
        guard fps.isFinite, fps > 0, !cues.isEmpty,
              layer.inPoint.isFinite, layer.outPoint.isFinite, layer.outPoint > layer.inPoint else { return [] }
        let frames = (layer.outPoint - layer.inPoint) * fps
        guard frames.isFinite, frames <= 10_000_000 else { return [] }
        var result = [TimelineMarker]()
        var prior = layer.sourceTime(at: layer.inPoint)
        for i in 1..<max(1, Int(ceil(frames))) {
            let offset = Double(i) / fps
            let now = layer.sourceTime(at: layer.inPoint + offset)
            defer { prior = now }
            guard now.isFinite, prior.isFinite, now != prior else { continue }
            let lo = min(now, prior), hi = max(now, prior)
            var a = 0, b = cues.count
            while a < b {
                let m = (a + b) / 2
                if cues[m].time <= lo + 0.000001 { a = m + 1 } else { b = m }
            }
            guard a < cues.count, cues[a].time <= hi + 0.000001 else { continue }
            let cue = cues[a]
            result.append(TimelineMarker(time: offset, name: cue.kind.rawValue,
                                         tag: cue.kind == .cut ? .teal : .amber))
        }
        return result
    }
}

struct ReferenceMarkers: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    @State private var busy = false
    @State private var message = ""
    @State private var candidates = [TimelineMarker]()
    @State private var ignored = Set<UUID>()
    @State private var job: Task<Void, Never>?
    @State private var ticket: UUID?
    @State private var showList = false
    @State private var snapshot: Layer?
    @State private var projectID: UUID?
    @State private var fps = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if busy {
                HStack {
                    ProgressView()
                    Text("Scanning frames…")
                    Spacer()
                    Button("Cancel") { cancel() }.frame(minHeight: 44)
                }
            } else {
                Button(action: scan) {
                    Label("Find cuts and accents", systemImage: "film.stack")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.bordered)
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Theme.textDim) }
            if !candidates.isEmpty {
                HStack {
                    Button("Review") { showList = true }.frame(minHeight: 44)
                    Spacer()
                    Button("Add \(candidates.count - ignored.count) markers") { apply() }
                        .disabled(ignored.count == candidates.count).frame(minHeight: 44)
                }
            }
        }
        .awiSheet(isPresented: $showList) {
            NavigationStack {
                List(candidates) { cue in
                    HStack {
                        Button {
                            if !ignored.insert(cue.id).inserted { ignored.remove(cue.id) }
                        } label: {
                            Image(systemName: ignored.contains(cue.id) ? "circle" : "checkmark.circle.fill")
                                .frame(width: 44, height: 44)
                        }.buttonStyle(.plain).accessibilityLabel("Include \(cue.name)").accessibilityValue(ignored.contains(cue.id) ? "Off" : "On")
                        Text(cue.name)
                        Spacer()
                        Button(String(format: "%.3f s", layer.inPoint + cue.time)) {
                            if valid { state.seek(layer.inPoint + cue.time) }
                            showList = false
                        }.buttonStyle(.borderless)
                    }
                }
                .navigationTitle("Review markers")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { showList = false } }
            }.presentationDetents([.medium, .large])
        }
        .onDisappear { cancel() }
    }

    private var valid: Bool {
        guard let s = snapshot, let l = state.selectedLayer else { return false }
        return state.project.id == projectID && state.project.fps == fps &&
            l.id == s.id && l.content == s.content && l.sourceStart == s.sourceStart &&
            l.inPoint == s.inPoint && l.outPoint == s.outPoint &&
            l.timeRemap == s.timeRemap && l.speed == s.speed
    }

    private func cancel() {
        ticket = nil
        job?.cancel()
        job = nil
        if busy { message = "Scan cancelled." }
        busy = false
    }

    private func scan() {
        guard let file = layer.mediaFile else { return }
        cancel()
        state.pause()
        let url = state.mediaURL(file), key = UUID()
        let rate = state.project.fps
        snapshot = layer
        projectID = state.project.id
        fps = rate
        ticket = key
        ignored.removeAll()
        busy = true
        message = ""
        candidates = []
        let a = layer.sourceTime(at: layer.inPoint), b = layer.sourceTime(at: layer.outPoint)
        let range = layer.timeRemap == nil && a.isFinite && b.isFinite && a != b ? min(a,b)...max(a,b) : nil
        job = Task {
            defer { if ticket == key { busy = false; job = nil } }
            do {
                let evidence = try await ReferenceScan.analyze(url, window: range)
                guard !Task.isCancelled, ticket == key else { return }
                guard valid else { message = "Timing changed. Scan the new range."; return }
                candidates = evidence.markers(for: layer, fps: rate)
                message = "\(evidence.scanned) frames · \(candidates.count) possible cues. Review before adding."
            } catch {
                if ticket == key { message = error.localizedDescription }
            }
        }
    }
    private func apply() {
        guard valid, let l = state.selectedLayer else {
            candidates = []
            message = "Timing changed. Scan the new range."
            return
        }
        let old = l.layerMarkers ?? []
        let selected = candidates.filter { cue in
            !ignored.contains(cue.id) && !old.contains { abs($0.time - cue.time) < 0.5 / fps }
        }
        if !selected.isEmpty {
            state.mutate("Add shot markers") { project in
                guard let i = project.layers.firstIndex(where: { $0.id == l.id }) else { return }
                project.layers[i].layerMarkers = (old + selected).sorted { $0.time < $1.time }
            }
        }
        message = "Added \(selected.count) layer markers."
        candidates = []
    }
}
