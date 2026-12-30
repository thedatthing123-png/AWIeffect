import Foundation

extension ArtworkRig {
    /// Preserve authored rotation on the driver. Each descendant receives
    /// progressively lower spring frequency and a share of the overall mix.
    /// A fork has independent tips. Siblings outside this branch stay intact.
    func chainDepths(from root: UUID) -> [UUID: Int] {
        guard bones.count <= 128, bones.contains(where: { $0.id == root }) else { return [:] }
        var depths = [root: 0]
        var queue = [root]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            for child in bones where child.parentID == current {
                guard depths[child.id] == nil else { return [:] }
                depths[child.id] = (depths[current] ?? 0) + 1
                queue.append(child.id)
            }
        }
        return depths
    }

    mutating func setChainDrag(from root: UUID, strength: Double, tipFrequency: Double) {
        let depths = chainDepths(from: root)
        guard let last = depths.values.max(), last > 0, strength.isFinite, tipFrequency.isFinite else { return }
        let count = Double(last)
        let mix = min(1, max(0, strength))
        let tip = min(6, max(0.75, tipFrequency))
        for index in bones.indices {
            guard let depth = depths[bones[index].id], depth > 0 else { continue }
            let t = Double(depth) / count
            let frequency = min(8, tip * pow(2, 1 - t))
            let share = mix * 2 * Double(depth) / (count * (count + 1))
            bones[index].follow = FollowMotion(mix: share, frequency: frequency, damping: 0.66 + 0.18 * t, limit: 45)
            bones[index].followDriver = .parent
        }
    }

    /// Every sample reads the same unchanged branch. Baking upstream bones
    /// in-place would cause the next joint to apply their spring a second time.
    func bakingBranch(_ root: UUID, from start: Double, to end: Double, fps: Double) -> ArtworkRig? {
        let depths = chainDepths(from: root)
        var result = self
        var changed = false
        for i in bones.indices where depths[bones[i].id] != nil {
            let bone = bones[i]
            guard bone.follow != nil else { continue }
            guard !Task.isCancelled, bone.rotation?.hasActiveExpression != true,
                  let keys = FollowMotion.bake(bone.rotation ?? Animated(0), from: start, to: end,
                                               fps: fps, value: { authoredRotation(bone, at: $0) }),
                  keys.keyframes.allSatisfy({ $0.value.isFinite }) else { return nil }
            result.bones[i].rotation = keys
            result.bones[i].follow = nil
            result.bones[i].followDriver = nil
            changed = true
        }
        return changed ? result : nil
    }
}
