import Foundation

extension SceneRecipe {
    static func ease(_ raw: Any?, tag: String) throws -> (EaseHandle,EaseHandle)? {
        guard let raw else { return nil }
        guard let a = raw as? [Double], a.count == 4, a.allSatisfy({ $0.isFinite && abs($0) <= 100 }),
              (0...1).contains(a[0]), (0...1).contains(a[2]) else {
            throw Failure("\(tag) · Use four Bézier coordinates with time controls between 0 and 1.")
        }
        return (EaseHandle(x:a[0],y:a[1]),EaseHandle(x:a[2],y:a[3]))
    }

    static func driveEffects(_ list: [Fields], layer: inout Layer, tag: String) throws {
        guard layer.effects.count == list.count else { throw Failure("\(tag) · Unexpected effect count.") }
        for (index, entry) in list.enumerated() {
            guard let value = entry["drive"] else { continue }
            guard let map = value as? [String:String] else { throw Failure("\(tag) · Check the effect driver map.") }
            var effect = layer.effects[index]
            for (id,source) in map {
                guard !source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                      let param = effect.params[id] else { throw Failure("\(tag) · Check effect control \(id).") }
                switch param {
                case .number(var a): a.expression = source; effect.params[id] = .number(a)
                case .color(var a): a.expression = source; effect.params[id] = .color(a)
                case .point(var a): a.expression = source; effect.params[id] = .point(a)
                default: throw Failure("\(tag) · \(id) is not an animatable effect parameter.")
                }
            }
            layer.effects[index] = effect
        }
    }
}
