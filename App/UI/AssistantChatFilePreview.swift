import QuickLook
import SwiftUI
import UIKit

struct AssistantChatFilePreview: View {
    let file: AssistantChatFile
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var available = true
    @State private var loading = true
    @State private var showSource = false
    @State private var saving = false

    private var isMarkdown: Bool {
        ["md", "markdown", "mdown", "mkd"].contains(file.url.pathExtension.lowercased())
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView()
                } else if !available {
                    ContentUnavailableView("File unavailable", systemImage: "doc.badge.ellipsis")
                } else if let text {
                    ScrollView {
                        if isMarkdown && !showSource {
                            AssistantMarkdownPreview(text: text)
                        } else {
                            Text(text)
                                .font(.body.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(20)
                                .textSelection(.enabled)
                        }
                    }
                } else if QLPreviewController.canPreview(file.url as NSURL) {
                    AssistantDocumentQuickLook(url: file.url)
                } else {
                    ContentUnavailableView("Preview unavailable", systemImage: "doc",
                                           description: Text("Save a copy to open it in another app."))
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Save to Files", systemImage: "folder") { saving = true }
                        ShareLink(item: file.url)
                        if isMarkdown, text != nil {
                            Button(showSource ? "Read Markdown" : "View Source",
                                   systemImage: showSource ? "doc.text" : "chevron.left.forwardslash.chevron.right") {
                                showSource.toggle()
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel("File options")
                    }
                    .disabled(!available)
                }
            }
        }
        .task(id: file.id) {
            let url = file.url
            available = FileManager.default.fileExists(atPath: url.path)
            defer { loading = false }
            guard available else { return }
            text = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= 1_000_000,
                      !data.contains(where: { $0 < 32 && ![9, 10, 12, 13].contains($0) }) else { return nil as String? }
                return String(data: data, encoding: .utf8)
            }.value
        }
        .sheet(isPresented: $saving) {
            AssistantSaveCopy(url: file.url)
        }
    }
}

private struct AssistantMarkdownPreview: View {
    struct Line {
        let text: String
        var code = false
    }

    let lines: [Line]

    init(text: String) {
        var fence: String?
        var parsed: [Line] = []
        for fragment in text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            let line = String(fragment)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let active = fence, trimmed == active {
                fence = nil
                continue
            }
            if fence == nil, let character = trimmed.first, character == "`" || character == "~" {
                let marker = String(trimmed.prefix(while: { $0 == character }))
                if marker.count >= 3 {
                    fence = marker
                    continue
                }
            }
            parsed.append(Line(text: line, code: fence != nil))
        }
        lines = parsed
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                if line.code {
                    Text(verbatim: line.text.isEmpty ? " " : line.text)
                        .font(.callout.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .background(.quaternary)
                } else if line.text.isEmpty {
                    Spacer(minLength: 8)
                } else {
                    paragraph(line.text)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil ? .systemAction : .discarded
        })
    }

    private func paragraph(_ source: String) -> some View {
        let hashes = source.prefix(while: { $0 == "#" }).count
        let heading = (1...6).contains(hashes) && source.dropFirst(hashes).first == " "
        let value = heading ? String(source.dropFirst(hashes + 1)) : source
        let formatted: String
        if value.hasPrefix("- ") || value.hasPrefix("* ") || value.hasPrefix("+ ") {
            formatted = "• " + value.dropFirst(2)
        } else if value.hasPrefix("> ") {
            formatted = "│ " + value.dropFirst(2)
        } else {
            formatted = value
        }
        let inline = try? AttributedString(markdown: formatted,
                                           options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(inline ?? AttributedString(formatted))
            .font(heading ? (hashes == 1 ? .title2.bold() : .headline) : .body)
            .padding(.top, heading ? 8 : 0)
    }
}

private struct AssistantDocumentQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

private struct AssistantSaveCopy: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(onDismiss: { dismiss() }) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onDismiss: () -> Void
        init(onDismiss: @escaping () -> Void) { self.onDismiss = onDismiss }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onDismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}
