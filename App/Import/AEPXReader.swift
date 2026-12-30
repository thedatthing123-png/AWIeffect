import Foundation

/// Probe the first actual element, including XML declarations, long comments and UTF-16 input.
/// A nested scene or an exporter name inside a comment does not identify the outer format.
private final class ProjectXMLProbe: NSObject, XMLParserDelegate {
    var root: String?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        root = elementName
        parser.abortParsing()
    }

    static func firstElement(_ data: Data) -> String? {
        guard !data.starts(with: "RIFX".utf8) else { return nil }
        let probe = ProjectXMLProbe()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = probe
        _ = parser.parse()
        return probe.root
    }
}

/// AEPX is a serialization of the AE chunk tree. Read directly into that representation
/// without building a second binary project or treating alias paths as local URLs.
/// Format observations: https://github.com/storytold/effectcraft/blob/main/docs/aep-format.md
final class AEPXReader: NSObject, XMLParserDelegate {
    enum Failure: LocalizedError {
        case malformed, tooDeep, invalidPayload(String)
        var errorDescription: String? {
            switch self {
            case .malformed: return "The After Effects XML project is incomplete or malformed."
            case .tooDeep: return "The After Effects XML project is nested too deeply."
            case .invalidPayload(let key): return "The After Effects XML project contains invalid \(key) data."
            }
        }
    }

    private struct Frame {
        let tag: String
        var payload: Data?
        var text = ""
        var children: [RIFXChunk] = []
    }

    private var frames: [Frame] = []
    private var project: RIFXChunk?
    private var error: Failure?

    static func isAlight(_ data: Data) -> Bool {
        ProjectXMLProbe.firstElement(data) == "scene"
    }

    static func read(_ data: Data) throws -> RIFXChunk {
        guard ProjectXMLProbe.firstElement(data) == "AfterEffectsProject" else { throw RIFXError.notAEP }
        let reader = AEPXReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        let parsed = parser.parse()
        if let error = reader.error { throw error }
        guard parsed, let project = reader.project, reader.frames.isEmpty else { throw Failure.malformed }
        return project
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard frames.count < 128 else { return fail(parser, .tooDeep) }
        var frame = Frame(tag: name)
        if let raw = attributes["bdata"] {
            guard let bytes = Self.hex(raw) else { return fail(parser, .invalidPayload(name)) }
            frame.payload = bytes
        } else if name == "fileReference" {
            // Only the basename is used for the missing-media UI. Never retain a host path.
            let path = attributes["fullpath"] ?? ""
            let leaf = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            frame.payload = try? JSONSerialization.data(withJSONObject: ["fullpath": leaf])
        }
        frames.append(frame)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard frames.last?.tag == "string" else { return }
        frames[frames.count - 1].text.append(string)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard frames.last?.tag == "string" else { return }
        frames[frames.count - 1].text.append(String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let frame = frames.popLast(), frame.tag == name else { return fail(parser, .malformed) }
        if frames.isEmpty {
            guard name == "AfterEffectsProject", project == nil else { return fail(parser, .malformed) }
            project = RIFXChunk(id: "RIFX", listType: "Egg!", data: Data(), children: frame.children)
            return
        }
        guard name != "ProjectXMPMetadata" else { return }
        let key = name.count < 4 ? name.padding(toLength: 4, withPad: " ", startingAt: 0) : name
        let chunk: RIFXChunk
        if let data = frame.payload {
            guard frame.children.isEmpty else { return fail(parser, .invalidPayload(name)) }
            if name == "btdk" {
                chunk = RIFXChunk(id: "LIST", listType: name, data: data, children: [])
            } else {
                chunk = RIFXChunk(id: name == "fileReference" ? "alas" : key, listType: nil, data: data, children: [])
            }
        } else if name == "string" {
            chunk = RIFXChunk(id: "Utf8", listType: nil, data: Data(frame.text.utf8), children: [])
        } else if name == "numS" || name == "ppSn" {
            guard let first = frame.children.first, first.id == "Utf8" else { return fail(parser, .invalidPayload(name)) }
            let literal = first.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let data: Data
            if name == "numS", let value = Int64(literal), value >= Int64(Int32.min), value <= Int64(UInt32.max) {
                data = withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { Data($0) }
            } else if name == "ppSn", let value = Double(literal), value.isFinite {
                data = withUnsafeBytes(of: value.bitPattern.bigEndian) { Data($0) }
            } else {
                return fail(parser, .invalidPayload(name))
            }
            chunk = RIFXChunk(id: key, listType: nil, data: data, children: [])
        } else if ["tdsn", "pdnm", "fnam"].contains(name) {
            // Some import paths inspect children and others read the original nested record.
            var data = Data()
            for child in frame.children where child.id == "Utf8" {
                guard let count = UInt32(exactly: child.data.count) else { return fail(parser, .invalidPayload(name)) }
                data.append(contentsOf: "Utf8".utf8)
                withUnsafeBytes(of: count.bigEndian) { data.append(contentsOf: $0) }
                data.append(child.data)
                if !count.isMultiple(of: 2) { data.append(0) }
            }
            chunk = RIFXChunk(id: key, listType: nil, data: data, children: frame.children)
        } else {
            chunk = RIFXChunk(id: "LIST", listType: key, data: Data(), children: frame.children)
        }
        frames[frames.count - 1].children.append(chunk)
    }

    private func fail(_ parser: XMLParser, _ failure: Failure) {
        if error == nil { error = failure }
        parser.abortParsing()
    }

    private static func hex(_ source: String) -> Data? {
        var data = Data()
        data.reserveCapacity(source.utf8.count / 2)
        var high: UInt8?
        for c in source.utf8 {
            let value: UInt8
            switch c {
            case 48...57: value = c - 48
            case 65...70: value = c - 55
            case 97...102: value = c - 87
            case 9, 10, 13, 32: continue
            default: return nil
            }
            if let first = high {
                data.append(first << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return high == nil ? data : nil
    }
}
