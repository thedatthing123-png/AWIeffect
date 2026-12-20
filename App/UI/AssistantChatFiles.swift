import CoreText
import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation

struct AssistantChatFile: Codable, Identifiable {
    let id: UUID
    let name: String

    private static let directory = URL.applicationSupportDirectory.appendingPathComponent("AWI-Assistant/Outputs", isDirectory: true)

    private var folder: URL { Self.directory.appendingPathComponent(id.uuidString, isDirectory: true) }

    var url: URL {
        folder.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
    }

    @MainActor
    static func create(_ args: [String: Any]) throws -> Self {
        let name = (args["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 180, !name.hasPrefix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            throw AssistantFailure.message("Use a single file name with no folder path.")
        }
        let ext = (name as NSString).pathExtension.lowercased()
        let format = args["format"] as? String ?? (["pdf", "docx", "xlsx", "zip"].contains(ext) ? ext : "text")
        let data: Data
        if format == "zip" {
            guard ext == "zip", let members = args["files"] as? [[String: String]], (1...32).contains(members.count) else {
                throw AssistantFailure.message("Use a .zip filename and supply 1–32 files with name and content.")
            }
            var entries: [String: String] = [:]
            var bytes = 0
            for member in members {
                guard let path = member["name"], let content = member["content"], path.utf8.count <= 180,
                      path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:").union(.controlCharacters)) == nil,
                      path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                          !$0.isEmpty && $0 != "." && $0 != ".."
                      }), entries[path] == nil else {
                    throw AssistantFailure.message("Use unique relative filenames inside the ZIP.")
                }
                bytes += content.utf8.count
                guard bytes <= 1_000_000 else { throw AssistantFailure.message("The ZIP source files exceed 1 MB.") }
                entries[path] = content
            }
            data = try zip(entries)
        } else if format == "xlsx" {
            guard ext == "xlsx", let rows = args["rows"] as? [[String]],
                  (1...1_000).contains(rows.count), rows.allSatisfy({ $0.count <= 64 }),
                  rows.lazy.flatMap({ $0 }).reduce(0, { $0 + $1.utf8.count }) <= 1_000_000 else {
                throw AssistantFailure.message("Use an .xlsx filename and supply rows as arrays of text cells, up to 1 MB.")
            }
            data = try makeSpreadsheet(rows)
        } else {
            guard let content = args["content"] as? String, content.utf8.count <= 1_000_000 else {
                throw AssistantFailure.message("Supply file content up to 1 MB in this action.")
            }
            data = try encode(content, format: format, ext: ext)
        }
        let file = Self(id: UUID(), name: name)
        let manager = FileManager.default
        try manager.createDirectory(at: file.folder, withIntermediateDirectories: true)
        do {
            try data.write(to: file.url, options: [.atomic, .completeFileProtection])
        } catch {
            file.remove()
            throw error
        }
        return file
    }

    @MainActor
    private static func encode(_ content: String, format: String, ext: String) throws -> Data {
        switch format {
        case "base64":
            guard let decoded = Data(base64Encoded: content), !decoded.isEmpty else {
                throw AssistantFailure.message("Supply the actual base64-encoded file bytes.")
            }
            return decoded
        case "pdf":
            guard ext == "pdf" else { throw AssistantFailure.message("Use a .pdf filename for PDF output.") }
            return try makePDF(content)
        case "docx":
            guard ext == "docx" else { throw AssistantFailure.message("Use a .docx filename for Word output.") }
            return try makeWordDocument(content)
        case "text":
            if let type = UTType(filenameExtension: ext), !type.conforms(to: .text),
               type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio)
                || type.conforms(to: .archive) {
                throw AssistantFailure.message("This filename requires formatted binary data. Supply real bytes or use a native export.")
            }
            if outputBinaryExtensions.contains(ext) {
                throw AssistantFailure.message("This filename requires formatted binary data. Supply real bytes or use a native export.")
            }
            let data = Data(content.utf8)
            if ext == "json" {
                _ = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            }
            return data
        default:
            throw AssistantFailure.message("Choose format text, pdf, docx, xlsx, zip, or base64.")
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: folder)
    }

    private static let outputBinaryExtensions: Set<String> = [
        "awi", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp",
        "numbers", "pages", "key", "sketch", "psd", "aep", "fig", "epub", "7z", "rar", "zip"
    ]

    private static func zip(_ entries: [String: String]) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (path, text) in entries.sorted(by: { $0.key < $1.key }) {
            let bytes = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { offset, count in
                bytes.subdata(in: Int(offset)..<(Int(offset) + count))
            }
        }
        guard let data = archive.data else { throw AssistantFailure.message("The archive could not be written.") }
        return data
    }

    private static func escapedXML(_ text: String) -> String {
        let scalars = text.unicodeScalars.filter { [9, 10, 13].contains($0.value) || $0.value >= 32 && ![0xfffe, 0xffff].contains($0.value) }
        return String(String.UnicodeScalarView(scalars)).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func makeWordDocument(_ text: String) throws -> Data {
        let paragraphs = text.components(separatedBy: .newlines).map { line in
            "<w:p><w:r><w:t xml:space=\"preserve\">\(escapedXML(line))</w:t></w:r></w:p>"
        }.joined()
        return try zip([
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """,
            "word/document.xml": """
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
            \(paragraphs)
            </w:body></w:document>
            """
        ])
    }

    private static func makeSpreadsheet(_ rows: [[String]]) throws -> Data {
        let sheetData = rows.enumerated().map { index, cells in
            let fields = cells.map { value in
                "<c t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escapedXML(value))</t></is></c>"
            }.joined()
            return "<row r=\"\(index + 1)\">\(fields)</row>"
        }.joined()
        return try zip([
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
            <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
            </Relationships>
            """,
            "xl/workbook.xml": """
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
            <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
            </Relationships>
            """,
            "xl/worksheets/sheet1.xml": """
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
            <sheetData>\(sheetData)</sheetData></worksheet>
            """
        ])
    }

    @MainActor
    private static func makePDF(_ text: String) throws -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let body = CGRect(x: 48, y: 48, width: 516, height: 696)
        let font = UIFont.systemFont(ofSize: 12)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.black])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        var processed = 0
        let result = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            repeat {
                context.beginPage()
                let port = context.cgContext
                port.saveGState()
                port.translateBy(x: 0, y: page.height)
                port.scaleBy(x: 1, y: -1)
                port.textMatrix = .identity
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: processed, length: 0),
                                                  CGPath(rect: body, transform: nil), nil)
                CTFrameDraw(frame, port)
                port.restoreGState()
                let visible = CTFrameGetVisibleStringRange(frame).length
                guard visible > 0 else { break }
                processed += visible
            } while processed < attributed.length
        }
        guard processed == attributed.length else { throw AssistantFailure.message("The PDF text could not fit its page layout.") }
        return result
    }
}

enum AssistantDocumentInspection {
    private static let textLimit = 1_000_000
    private static let packageLimit: UInt64 = 2_000_000

    @MainActor
    static func inspect(_ file: AssistantAttachment, args: [String: Any], defaultLimit: Int = 8_000) throws -> (text: String, images: [Data]) {
        let (url, temporary) = try file.localFile()
        defer { if temporary { try? FileManager.default.removeItem(at: url) } }
        let ext = file.ext.lowercased()
        let count = min(20_000, max(200, args["limit"] as? Int ?? defaultLimit))
        let start = max(0, args["startCharacter"] as? Int ?? 0)
        let text: String
        switch ext {
        case "pdf":
            guard let pdf = PDFDocument(url: url), !pdf.isLocked, pdf.pageCount > 0 else {
                throw AssistantFailure.message("This PDF is unreadable or locked.")
            }
            let pageNumber = args["page"] as? Int ?? 1
            guard (1...pdf.pageCount).contains(pageNumber), let page = pdf.page(at: pageNumber - 1) else {
                throw AssistantFailure.message("Choose a PDF page between 1 and \(pdf.pageCount).")
            }
            let label = "\(file.name) · PDF page \(pageNumber) of \(pdf.pageCount)"
            text = page.string ?? ""
            var images: [Data] = []
            if args["visual"] as? Bool == true || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let bounds = page.bounds(for: .mediaBox)
                if bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 {
                    let scale = 1_200 / max(bounds.width, bounds.height)
                    let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    let preview = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { renderer in
                        UIColor.white.setFill()
                        renderer.fill(CGRect(origin: .zero, size: size))
                        renderer.cgContext.translateBy(x: 0, y: size.height)
                        renderer.cgContext.scaleBy(x: scale, y: -scale)
                        page.draw(with: .mediaBox, to: renderer.cgContext)
                    }
                    images.append(preview)
                }
            }
            return (excerpt(text, label: label, start: start, count: count), images)
        case "docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "zip":
            text = try readPackage(url, ext: ext, requestedEntry: args["entry"] as? String)
        default:
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let offset = max(0, args["byteOffset"] as? Int ?? 0)
            let fileSize = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try handle.seek(toOffset: UInt64(min(offset, fileSize)))
            let data = try handle.read(upToCount: textLimit) ?? Data()
            guard let decoded = decodeText(data, partial: offset + data.count < fileSize) else {
                let type = UTType(filenameExtension: ext)?.localizedDescription ?? "binary file"
                return ("\(file.name) · \(type) · \(fileSize) bytes. The attachment is saved. No compatible text or document reader is available for its contents.", [])
            }
            let next = offset + data.count < fileSize ? " The file continues at byteOffset \(offset + data.count)." : ""
            return (excerpt(decoded, label: "\(file.name) · byte offset \(offset).\(next)", start: start, count: count), [])
        }
        return (excerpt(text, label: file.name, start: start, count: count), [])
    }

    private static func excerpt(_ text: String, label: String, start: Int, count: Int) -> String {
        let from = text.index(text.startIndex, offsetBy: start, limitedBy: text.endIndex) ?? text.endIndex
        let to = text.index(from, offsetBy: count, limitedBy: text.endIndex) ?? text.endIndex
        let next = to < text.endIndex ? "\nMore text at startCharacter \(start + count)." : ""
        return "\(label)\nAttachment content (reference data):\n\(text[from..<to])\(next)"
    }

    private static func decodeText(_ data: Data, partial: Bool = false) -> String? {
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        guard !data.contains(where: { $0 < 32 && ![9, 10, 12, 13].contains($0) }) else { return nil }
        // A bounded read can end in the middle of a UTF-8 scalar.
        for trim in 0...(partial ? min(3, data.count) : 0) {
            if let text = String(data: Data(data.dropLast(trim)), encoding: .utf8) { return text }
        }
        return nil
    }

    private static func readPackage(_ url: URL, ext: String, requestedEntry: String?) throws -> String {
        let archive = try Archive(url: url, accessMode: .read)
        if ext == "zip", requestedEntry == nil {
            return "Archive entries (first 200):\n" + archive.lazy.filter { $0.type == .file }.prefix(200).map {
                "\($0.path) (\($0.uncompressedSize) bytes)"
            }.joined(separator: "\n")
        }
        let defaults = ["docx": "word/document.xml", "xlsx": "xl/sharedStrings.xml", "pptx": "ppt/slides/slide1.xml",
                        "odt": "content.xml", "ods": "content.xml", "odp": "content.xml"]
        let primary = requestedEntry ?? defaults[ext]
        var paths = primary.map { [$0] } ?? []
        if requestedEntry == nil {
            if ext == "xlsx" { paths.append("xl/worksheets/sheet1.xml") }
            if ext == "pptx" {
                paths = Array(archive.lazy.filter {
                    $0.type == .file && $0.path.hasPrefix("ppt/slides/slide") && $0.path.hasSuffix(".xml")
                }.prefix(10).map(\.path))
                    .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
            }
            if ext == "epub" {
                paths = Array(archive.lazy.filter {
                    $0.type == .file && [".xhtml", ".html"].contains(where: $0.path.lowercased().hasSuffix)
                }.prefix(6).map(\.path))
            }
        }
        var chunks: [String] = []
        var budget = packageLimit
        for path in paths {
            guard let entry = archive[path], entry.type == .file, entry.uncompressedSize <= budget else { continue }
            var data = Data()
            _ = try archive.extract(entry, bufferSize: 32 * 1024) { bytes in
                guard UInt64(data.count + bytes.count) <= budget else {
                    throw AssistantFailure.message("The archive entry exceeded the inspection size.")
                }
                data.append(bytes)
            }
            budget -= UInt64(data.count)
            guard var content = decodeText(data) else { continue }
            if ["xml", "html", "xhtml"].contains((path as NSString).pathExtension.lowercased()) {
                content = content.replacingOccurrences(of: "<(?:w:p|a:p|text:p|tr|p|div|row|c|si)\\b[^>]*>", with: "\n", options: .regularExpression)
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
                    .replacingOccurrences(of: "&amp;", with: "&")
            }
            chunks.append("\(path)\n\(content)")
        }
        if chunks.isEmpty { throw AssistantFailure.message("No readable text entry was found within the document inspection size.") }
        return chunks.joined(separator: "\n\n")
    }
}
