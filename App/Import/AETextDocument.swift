// Read the first editable document in AE's COS-style btdk list. Match the
// numbered character run, not the unrelated dictionaries of default styles.
// Keep UTF-16 values opaque during token matching, including escaped delimiters.
struct AETextDocument {
    var text: String
    var font: String?
    var size: Double?
    var fill: RGBA?
    var stroke: RGBA?
    var strokeWidth: Double?
    var alignment: TextAlignment?
    var tracking: Double?
    var leading: Double?
    var boxWidth: Double?
    var baseline: Vec2?

    static func read(_ bytes: [UInt8]) -> AETextDocument? {
        guard !bytes.isEmpty, bytes.count <= 4_194_304 else { return nil }
        var tokens: [String] = []
        var values: [Int:String] = [:]
        var i = 0
        while i < bytes.count {
            if bytes[i] <= 32 { i += 1; continue }
            guard tokens.count < 65536 else { return nil }
            if bytes[i] == 40 {
                i += 1
                var raw: [UInt8] = []
                while i < bytes.count && bytes[i] != 41 {
                    if bytes[i] == 92 { i += 1 }
                    guard i < bytes.count, raw.count < 262144 else { return nil }
                    raw.append(bytes[i])
                    i += 1
                }
                guard i < bytes.count else { return nil }
                i += 1
                if raw.starts(with: [254,255]), raw.count.isMultiple(of: 2) {
                    var units: [UInt16] = []
                    for j in stride(from: 2, to: raw.count, by: 2) {
                        units.append(UInt16(raw[j]) << 8 | UInt16(raw[j+1]))
                    }
                    values[tokens.count] = String(decoding: units, as: UTF16.self)
                }
                tokens.append("()")
            } else {
                let start = i
                while i < bytes.count, bytes[i] > 32, bytes[i] != 40 { i += 1 }
                tokens.append(String(decoding: bytes[start..<i], as: UTF8.self))
            }
        }
        func match(_ sequence: [String], from index: Int, before end: Int) -> Int? {
            guard index >= 0, index < end, end <= tokens.count else { return nil }
            for j in index..<end where tokens[j] == sequence[0] && tokens[j..<end].starts(with: sequence) {
                return j + sequence.count
            }
            return nil
        }
        guard let start = match(["/1","[","<<","/0","<<","/0","()","/5","<<"], from: 0, before: tokens.count),
              var text = values[start-3], text.utf16.last == 13 else { return nil }
        text.removeLast()
        var document = AETextDocument(text: String(text.map { $0 == "\r" ? "\n" : $0 }))
        var fonts: [String?] = [], cursor = 0
        while let f = match(["/CoolTypeFont","/0","<<","/0","()"], from: cursor, before: start) {
            fonts.append(values[f-1])
            cursor = f
        }
        guard let style = match(["/5","0","/6","<<","/0"], from: start, before: tokens.count),
              style + 2 < tokens.count, tokens[style+1] == "/1" else { return document }
        if let font = Int(tokens[style]), fonts.indices.contains(font) { document.font = fonts[font] }
        if let size = Double(tokens[style+2]), (0.1...4096).contains(size) { document.size = size }
        // Match only the first active paragraph and character run. Defaults
        // and unused style sheets can contain identical numbered keys.
        func numeric(_ index: Int) -> Double? {
            guard tokens.indices.contains(index), let v = Double(tokens[index]), v.isFinite else { return nil }
            return v
        }
        if let paragraph = match(["/0","[","<<","/0","<<","/0","<<","/0","()","/5","<<","/0"],
                                 from: start, before: style), paragraph < style {
            switch tokens[paragraph] {
            case "0": document.alignment = .left
            case "1": document.alignment = .right
            case "2": document.alignment = .center
            default: break
            }
            if let auto = match(["/7"], from: paragraph, before: min(style, paragraph + 18)),
               let amount = numeric(auto), (0.1...10).contains(amount), let size = document.size {
                document.leading = amount * size
            }
        }
        let runEnd = min(style + 24, tokens.count)
        if let at = match(["/4","false","/5"], from: style, before: runEnd),
           let value = numeric(at), (0.1...8192).contains(value) { document.leading = value }
        if let at = match(["/8"], from: style, before: runEnd),
           let value = numeric(at), abs(value) <= 10000, let size = document.size {
            document.tracking = value * size / 1000
        }
        if let frame = match(["/99","/F","/10","0"], from: style, before: tokens.count) {
            if let box = match(["/0","<<","/0","["], from: frame, before: min(frame + 4, tokens.count)),
               let x = numeric(box), let y = numeric(box + 1),
               let rect = match(["]",">>","/1","["], from: box + 2, before: min(box + 6, tokens.count)),
               let left = numeric(rect), let right = numeric(rect + 2), (1...32768).contains(right - left),
               let line = match(["/99","/L","/10"], from: rect, before: min(rect + 96, tokens.count)),
               let offset = numeric(line), abs(x) < 1e6, abs(y) < 1e6, abs(offset) < 1e6 {
                document.boxWidth = right - left
                document.baseline = Vec2(x + (left + right) * 0.5, y + offset)
            } else if frame < tokens.count, tokens[frame] == "/5" {
                document.baseline = .zero
            }
        }
        let end = match([">>",">>",">>","/1"], from: style, before: tokens.count) ?? min(tokens.count,style+400)
        func color(_ key: String) -> RGBA? {
            guard let paint = match([key,"<<","/99","/SimplePaint","/0","<<","/0","1","/1","["], from: style, before: end),
                  paint+4 < end, tokens[paint+4] == "]" else { return nil }
            let components = tokens[paint..<(paint+4)].compactMap { Double($0) }
            guard components.count == 4, components.allSatisfy({ (0...1).contains($0) }) else { return nil }
            return RGBA(components[1],components[2],components[3],components[0])
        }
        if match(["/56","true"], from: style, before: end) != nil { document.fill = color("/53") }
        if match(["/57","true"], from: style, before: end) != nil,
           let at = match(["/63"], from: style, before: end), at < end,
           let width = Double(tokens[at]), width > 0, width <= 1024, let paint = color("/54") {
            document.stroke = paint
            document.strokeWidth = width
        }
        return document
    }
}
