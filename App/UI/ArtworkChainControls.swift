import SwiftUI

struct ArtworkChainControls: View {
    @ObservedObject var state: EditorState
    let layer: Layer
    let bone: ArtworkBone
    @State private var strength = 65.0
    @State private var frequency = 2.5
    @State private var baking: Task<ArtworkRig?, Never>?
    @State private var ticket = UUID()

    var body: some View {
        let rig = layer.artworkRig ?? ArtworkRig()
        let depths = rig.chainDepths(from: bone.id)
        let hasMotion = rig.bones.contains { depths[$0.id] != nil && $0.follow != nil }
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            TSSection(title: "Chain Follow")
            Text("Move \(bone.name) to drive \(max(0, depths.count - 1)) child joints. Applying replaces their spring settings and preserves hand-keyed rotations.")
                .font(.caption).foregroundStyle(Theme.textDim)
            HStack {
                Text("Strength")
                ValueScrubber(value: strength, range: 1...100, step: 1, unit: "%", onChange: { strength = $0 })
            }
            HStack {
                Text("Tip Speed")
                ValueScrubber(value: frequency, range: 0.75...6, step: 0.05, unit: " Hz", onChange: { frequency = $0 })
            }
            TSButton(title: "Apply to Child Joints", icon: "point.3.connected.trianglepath.dotted") {
                state.mutate("Apply Chain Follow") { p in
                    guard let i = p.layers.firstIndex(where: { $0.id == layer.id && !$0.isLocked }) else { return }
                    p.layers[i].artworkRig?.setChainDrag(from: bone.id, strength: strength / 100, tipFrequency: frequency)
                }
            }
            .disabled(baking != nil || depths.count < 2)
            if baking != nil {
                Button("Cancel Bake") { cancel() }.frame(minHeight: 44)
            } else if hasMotion {
                TSButton(title: "Bake Branch to Rotation Keys", icon: "diamond.fill") { bake(rig) }
                Text("Bake includes the selected joint and its descendants. Undo restores live springs.")
                    .font(.caption).foregroundStyle(Theme.textDim)
            }
        }
        .disabled(layer.isLocked)
        .onDisappear { cancel() }
    }

    private func cancel() {
        ticket = UUID()
        baking?.cancel()
        baking = nil
    }

    private func bake(_ rig: ArtworkRig) {
        let root = bone.id, id = layer.id, start = layer.inPoint, end = layer.outPoint
        let fps = state.project.fps, projectID = state.project.id
        let request = UUID()
        ticket = request
        let work = Task.detached(priority: .userInitiated) {
            rig.bakingBranch(root, from: start, to: end, fps: fps)
        }
        baking = work
        Task { @MainActor in
            let result = await work.value
            guard ticket == request else { return }
            baking = nil
            guard let result else {
                state.recoveryNotice = "Bake needs a positive layer duration of up to 3,600 frames and no active rotation expressions."
                return
            }
            guard state.project.id == projectID, state.project.fps == fps,
                  let index = state.project.layers.firstIndex(where: { $0.id == id }),
                  !state.project.layers[index].isLocked,
                  state.project.layers[index].inPoint == start, state.project.layers[index].outPoint == end,
                  state.project.layers[index].artworkRig == rig else {
                state.recoveryNotice = "The rig changed while baking. Your changes were kept."
                return
            }
            state.mutate("Bake Branch Springs") { p in
                guard let i = p.layers.firstIndex(where: { $0.id == id }) else { return }
                p.layers[i].artworkRig = result
            }
        }
    }
}
