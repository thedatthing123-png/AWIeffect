import Foundation

/// One chunk of an After Effects RIFX (.aep) file. Big-endian RIFF.
/// Layouts follow the reverse-engineered format documented by lottie-docs and py-aep (MIT).
final class RIFXChunk {
    let id: String
    /// For LIST chunks, the 4-char list type (e.g. "Layr", "tdgp").
    let listType: String?
    /// Raw payload (for LIST: bytes after the list type).
    let data: Data
    var children: [RIFXChunk]

    init(id: String, listType: String?, data: Data, children: [RIFXChunk]) {
        self.id = id
        self.listType = listType
        self.data = data
        self.children = children
    }

    var isList: Bool { id == "LIST" }
    /// Name used for lookups: list type for LISTs, id otherwise.
    var key: String { listType ?? id }

    func child(_ key: String) -> RIFXChunk? { children.first { $0.key == key } }

    /// Mask info chunks (`mkif`) sit beside each mask's property group; returns them in order of appearance.
    var allMkif: [RIFXChunk] {
        var out: [RIFXChunk] = []
        func walk(_ c: RIFXChunk) { if c.id == "mkif" { out.append(c) }; c.children.forEach(walk) }
        walk(self)
        return out
    }
    func children(_ key: String) -> [RIFXChunk] { children.filter { $0.key == key } }

    /// NUL-terminated ASCII/UTF-8 string payload (tdmn, Utf8...).
    var string: String {
        let trimmed = data.prefix { $0 != 0 }
        return String(decoding: trimmed, as: UTF8.self)
    }

    func u8(_ o: Int) -> UInt8 { o >= 0 && o < data.count ? data[data.startIndex + o] : 0 }
    func u16(_ o: Int) -> UInt16 { o >= 0 && o <= data.count - 2 ? data.withUnsafeBytes { UInt16(bigEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt16.self)) } : 0 }
    func u32(_ o: Int) -> UInt32 { o >= 0 && o <= data.count - 4 ? data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self)) } : 0 }
    func s32(_ o: Int) -> Int32 { Int32(bitPattern: u32(o)) }
    func f32(_ o: Int) -> Float { Float(bitPattern: u32(o)) }
    func f64(_ o: Int) -> Double {
        guard o >= 0, o <= data.count - 8 else { return 0 }
        return data.withUnsafeBytes { Double(bitPattern: UInt64(bigEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt64.self))) }
    }
    /// Rational time stored as dividend/divisor.
    func ratio(_ o: Int, signed: Bool = true) -> Double {
        guard o >= 0, o <= data.count - 8 else { return 0 }
        let num = signed ? Double(s32(o)) : Double(u32(o))
        let den = Double(u32(o + 4))
        return den == 0 ? 0 : num / den
    }
}

enum RIFXError: LocalizedError {
    case notAEP, truncated
    var errorDescription: String? {
        switch self {
        case .notAEP: return "This isn't an After Effects project (.aep)."
        case .truncated: return "The project file is incomplete or damaged."
        }
    }
}

enum RIFXParser {
    /// Chunks that contain sub-chunks even though they are not LISTs.
    private static let containerIDs: Set<String> = ["tdsn", "fnam", "pdnm"]
    /// LIST types that are NOT real RIFF and must be kept raw.
    private static let rawLists: Set<String> = ["btdk"]

    /// `form` = expected RIFX form type ("Egg!" for .aep); nil accepts any (e.g. .ffx presets).
    static func parse(_ data: Data, form expected: String? = "Egg!") throws -> RIFXChunk {
        guard data.count >= 12, String(decoding: data.prefix(4), as: UTF8.self) == "RIFX" else { throw RIFXError.notAEP }
        let form = String(decoding: data[data.startIndex + 8 ..< data.startIndex + 12], as: UTF8.self)
        if let expected { guard form == expected else { throw RIFXError.notAEP } }
        let size = Int(data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        // AE appends a separate XMP packet after the declared container. Ignore it,
        // but never present a clipped project as if every dependency were present.
        guard size >= 4, size <= data.count - 8 else { throw RIFXError.truncated }
        let kids = try parseChunks(data, from: 12, to: 8 + size, depth: 0)
        return RIFXChunk(id: "RIFX", listType: form, data: Data(), children: kids)
    }

    private static func parseChunks(_ data: Data, from start: Int, to end: Int, depth: Int) throws -> [RIFXChunk] {
        var out: [RIFXChunk] = []
        var o = start
        let base = data.startIndex
        while o + 8 <= end {
            let id = String(decoding: data[base + o ..< base + o + 4], as: UTF8.self)
            let size = Int(data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self)) })
            let bodyStart = o + 8
            guard size <= end - bodyStart, id != "LIST" || size >= 4 else { throw RIFXError.truncated }
            let bodyEnd = bodyStart + size
            if id == "LIST", bodyEnd - bodyStart >= 4 {
                let type = String(decoding: data[base + bodyStart ..< base + bodyStart + 4], as: UTF8.self)
                let payload = data[base + bodyStart + 4 ..< base + bodyEnd]
                var kids: [RIFXChunk] = []
                if !rawLists.contains(type), depth <= 64 {
                    kids = try parseChunks(data, from: bodyStart + 4, to: bodyEnd, depth: depth + 1)
                }
                out.append(RIFXChunk(id: id, listType: type, data: payload, children: kids))
            } else {
                let payload = data[base + bodyStart ..< base + bodyEnd]
                // Legacy display-name records may be raw strings rather than nested Utf8.
                let kids = depth <= 64 && containerIDs.contains(id) ? ((try? parseChunks(data, from: bodyStart, to: bodyEnd, depth: depth + 1)) ?? []) : []
                out.append(RIFXChunk(id: id, listType: nil, data: payload, children: kids))
            }
            // Chunks are padded to even sizes.
            o = bodyStart + size + (size & 1)
        }
        guard o == end || o == end + 1 else { throw RIFXError.truncated }
        return out
    }
}
