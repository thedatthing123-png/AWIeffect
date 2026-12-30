import Foundation

extension SceneRecipe {
    static let fitTitle = """
    {"layers":[
      {"kind":"rectangle","id":"plate","name":"Ink · inset","corner":24,"color":"#18211B",
       "drive":{
         "size":"var b=@{word}.sourceRectAtTime(time,false); [b.width+68,b.height+28]",
         "position":"var t=@{word}; var b=t.sourceRectAtTime(); [t.position[0]+b.left+b.width/2,t.position[1]+b.top+b.height/2]"
       }},
      {"kind":"text","id":"word","name":"Type · replace me","text":"after hours","fontSize":72,"color":"#F6F1DF",
       "ease":[0.16,0.72,0.17,1],"keys":{"tracking":[[0,8],[0.8,0]]}}
    ]}
    """

    static func ease(_ raw: Any?, tag: String) throws -> (EaseHandle,EaseHandle)? {
        guard let raw else { return nil }
        guard let a = raw as? [Double], a.count == 4, a.allSatisfy({ $0.isFinite && abs($0) <= 100 }),
              (0...1).contains(a[0]), (0...1).contains(a[2]) else {
            throw Failure("\(tag) · Use four Bézier coordinates with time controls between 0 and 1.")
        }
        return (EaseHandle(x:a[0],y:a[1]),EaseHandle(x:a[2],y:a[3]))
    }

    static func linked(_ expression: String, ids: [String:UUID]) throws -> String {
        guard expression.contains("@{") else { return expression }
        var rest = expression[...], result = ""
        while let start = rest.range(of:"@{") {
            result += rest[..<start.lowerBound]
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of:"}"), let id = ids[String(rest[..<end])] else {
                throw Failure("Unknown layer reference. Use @{id} with a layer alias from this build.")
            }
            result += "thisComp.layerById(\"\(id.uuidString)\")"
            rest = rest[rest.index(after:end)...]
        }
        return result + String(rest)
    }

    static func driveEffects(_ list: [Fields], layer: inout Layer, tag: String, ids: [String:UUID]) throws {
        guard layer.effects.count == list.count else { throw Failure("\(tag) · Unexpected effect count.") }
        for (index, entry) in list.enumerated() {
            guard let value = entry["drive"] else { continue }
            guard let map = value as? [String:String] else { throw Failure("\(tag) · Check the effect driver map.") }
            var effect = layer.effects[index]
            for (id,code) in map {
                let source = try linked(code, ids: ids)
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
