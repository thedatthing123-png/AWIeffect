import SwiftUI

struct ProjectMediaReport {
    var totalBytes: Int64 = 0
    var present = 0
    var missing = [String]()
    var unresolved = [String]()
    var layers = 0
    var missingEffects = Set<String>()

    static func inspect(_ p: Project, media: URL) -> Self {
        var result = Self()
        var files = Set<String>()
        var remaining = [p]
        while let comp = remaining.popLast() {
            remaining.append(contentsOf:comp.precomps)
            result.layers += comp.layers.count
            for layer in comp.layers {
                if let name = layer.mediaFile { files.insert(name) }
                if let name = layer.model3D?.fileName { files.insert(name) }
                for fx in layer.effects where EffectRegistry.definition(fx.typeID) == nil {
                    result.missingEffects.insert(fx.typeID)
                }
            }
            result.unresolved += comp.missingFootageBatches(includeLibrary:false).map(\.label)
        }
        let base = media.standardizedFileURL.resolvingSymlinksInPath()
        for file in files.sorted() {
            let url = base.appendingPathComponent(file).standardizedFileURL.resolvingSymlinksInPath()
            guard url.path.hasPrefix(base.path + "/"),
                  let values = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),
                  values.isRegularFile == true else { result.missing.append(file); continue }
            result.present += 1
            result.totalBytes += Int64(values.fileSize ?? 0)
        }
        return result
    }

    static func read(id: UUID) async throws -> Self {
        let store = ProjectStore.shared
        return try await Task.detached(priority:.utility) {
            let file = store.folder(for:id).appendingPathComponent("project.json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let project = try decoder.decode(Project.self,from:Data(contentsOf:file,options:.mappedIfSafe))
            return inspect(project,media:store.mediaFolder(for:id))
        }.value
    }
}

struct ProjectMediaSheet: View {
    let item: ProjectSummary
    @State private var report: ProjectMediaReport?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let r = report {
                    Section(item.name) {
                        LabeledContent("Layers including nested", value:String(r.layers))
                        LabeledContent("Local media", value:String(r.present))
                        LabeledContent("Referenced media size",value:ByteCountFormatter.string(fromByteCount:r.totalBytes,countStyle:.file))
                    }
                    entries("Missing local files",r.missing)
                    entries("Unlinked imports",r.unresolved)
                    entries("Unregistered effects",r.missingEffects.sorted())
                    Text("Checks project images, sound, video and model files. Fonts, external textures and decoded playback still need review.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let failure { Text(failure) }
                else { ProgressView("Checking media…") }
            }
            .navigationTitle("Project media")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .task(id:item.id) {
            do { report = try await ProjectMediaReport.read(id:item.id) }
            catch { failure = error.localizedDescription }
        }
    }
    private func entries(_ title: String, _ list: [String]) -> some View {
        Section(title) {
            if list.isEmpty { Label("None",systemImage:"checkmark.circle").foregroundStyle(.secondary) }
            else { ForEach(list.indices,id:\.self) { i in Text(list[i]).textSelection(.enabled) } }
        }
    }
}
