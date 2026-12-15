import SwiftUI

/// The live effect controls stay in the stack. The inspector is a snapshot
/// of import-time values, including keys which the current renderer can't play.
struct SourceEffectInfo: View {
    let source: ImportedEffect
    @State private var inspecting = false

    private var note: String? {
        switch source.support {
        case .unavailable: return "Saved with this layer. This effect has no renderer yet."
        case .layerSettings:
            if let tags = source.properties.first?.attributes,
               tags["hidden"] == "true" || tags["enabled"] == "false" {
                return "Disabled in the source. No layer settings were applied."
            }
            return source.matchName.contains("motionblur")
                ? "Edit this on the layer in Motion Blur."
                : "Edit the imported settings in Text Studio."
        case .approximation: return "Compatibility preview. Motion or appearance may differ."
        case .nativeAdapter: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(source.format.title).font(.caption.bold())
                    Text(source.matchName).font(.caption2).lineLimit(1)
                        .truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if source.format == .alightMotion && source.properties.contains(where: {
                    $0.children.contains(where: { $0.name == "property" })
                }) {
                    Button { inspecting = true } label: {
                        Label("Original", systemImage: "list.bullet.rectangle")
                            .font(.caption.weight(.semibold)).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.accentGlow)
                    .accessibilityLabel("Original XML settings")
                    .accessibilityIdentifier("source-xml-settings")
                }
            }
            if let note {
                Text(note).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.textDim)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $inspecting) {
            OriginalXMLSettings(title: source.stackTitle, identifier: source.matchName,
                                controls: source.xmlControls)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct OriginalXMLSettings: View {
    let title: String
    let identifier: String
    let controls: [ImportedProperty]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Original XML settings").font(.caption.bold()).foregroundStyle(Theme.accentGlow)
                    Text(title).font(.headline).lineLimit(2)
                }
                Spacer()
                Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(Theme.accentGlow)
            }
            .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text(identifier).font(.caption.monospaced()).textSelection(.enabled)
                    Text("Read-only values from import. Key times run from 0 at the start of the layer to 1 at the end.")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                    ForEach(controls.indices, id: \.self) { index in
                        XMLControlRow(item: controls[index])
                    }
                }
                .padding(16)
            }
        }
        .foregroundStyle(Theme.text).background(Theme.shell).preferredColorScheme(.dark)
    }
}

private struct XMLControlRow: View {
    let item: ImportedProperty
    @State private var expanded = false
    private let keys: [ImportedProperty]

    init(item: ImportedProperty) {
        self.item = item
        keys = item.children.filter { $0.name == "kf" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.attributes?["name"] ?? item.name).font(.subheadline.bold())
                Spacer(minLength: 6)
                if let type = item.attributes?["type"] {
                    Text(type).font(.caption).foregroundStyle(Theme.textDim)
                }
            }
            if let value = item.attributes?["value"] ?? item.text {
                Text(value).font(.callout.monospaced()).textSelection(.enabled)
            }
            if !keys.isEmpty {
                Button { expanded.toggle() } label: {
                    HStack {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        Text("Keyframes (\(keys.count))")
                        Spacer()
                    }
                    .font(.footnote.bold()).frame(minHeight: 44).contentShape(Rectangle())
                }.foregroundStyle(Theme.accentGlow).buttonStyle(.plain)
                if expanded {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(keys.indices, id: \.self) { index in
                            let key = keys[index]
                            Divider()
                            HStack(alignment: .firstTextBaseline) {
                                Text(key.attributes?["t"] ?? key.name).foregroundStyle(Theme.playhead)
                                Spacer(minLength: 8)
                                Text(key.attributes?["v"] ?? key.text ?? "")
                            }
                            if let curve = key.attributes?["e"] {
                                Text(curve).foregroundStyle(Theme.textDim)
                            }
                        }
                    }.font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
        .padding(12).glass(radius: 12)
    }
}
