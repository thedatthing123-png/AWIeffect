import SwiftUI

/// Alight Motion-style category strip at the bottom of the editor. With nothing selected it offers what you can add;
/// with a layer selected it lists only the property groups that layer type actually has. Tapping one opens its panel
/// above the strip, below the canvas and timeline.
struct NavStrip: View {
    @ObservedObject var state: EditorState
    @Binding var showPhotoPicker: Bool
    var startPen: (PenTarget, PenStyle) -> Void
    @EnvironmentObject private var drawLauncher: DrawLauncher
    @EnvironmentObject private var mediaLauncher: MediaLauncher
    @State private var showTools = false
    @State private var toolSearch = ""

    struct Item: Identifiable {
        let id: String
        let icon: String
        var panel: ToolPanel? = nil
        var action: (() -> Void)? = nil
    }

    var body: some View {
        let tools = items
        HStack(spacing: 4) {
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(tools) { item in
                            let active = item.panel != nil && item.panel == state.panel
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                if let panel = item.panel { state.panel = active ? .none : panel }
                                item.action?()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: item.icon).font(.system(size: 16, weight: .medium))
                                    Text(item.id).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                                }
                                .foregroundStyle(active ? Theme.accentGlow : Theme.text)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 53, minHeight: 44)
                                .background {
                                    if active { RoundedRectangle(cornerRadius: 8).fill(Theme.action).opacity(0.5) }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.id)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .id(item.id)
                        }
                    }
                }
                .accessibilityIdentifier("editor-tool-strip")
                // Reveal only the clipped portion. Fully visible shortcuts stay
                // under the finger, including after a change from another studio.
                .onChange(of: tools.first(where: { $0.panel == state.panel })?.id, initial: true) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
            if tools.count > 1 {
                Button {
                    toolSearch = ""
                    showTools = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accentGlow)
                .accessibilityLabel("Browse tool panels")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 48)
        .background(Theme.panel)
        .awiSheet(isPresented: $showTools) { toolBrowser.presentationDetents([.medium, .large]) }
    }

    private var toolBrowser: some View {
        let panels = items.filter {
            $0.panel != nil && (toolSearch.isEmpty || $0.id.localizedCaseInsensitiveContains(toolSearch))
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tool panels").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { showTools = false }.frame(minHeight: 44)
            }
            TextField("Find a panel", text: $toolSearch)
                .padding(.horizontal, 10).frame(minHeight: 44).glass(radius: 8)
            if panels.isEmpty {
                Text("No matching panels").foregroundStyle(Theme.textDim)
                Spacer()
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) {
                        ForEach(panels) { item in
                            ToolTile(icon: item.icon, title: item.id, active: item.panel == state.panel) {
                                if let panel = item.panel { state.panel = panel }
                                showTools = false
                            }
                            .glass(radius: 8)
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .foregroundStyle(Theme.text)
        .padding(14)
        .background(Theme.shell.ignoresSafeArea())
    }

    private var items: [Item] {
        if state.isMultiSelecting {
            return [Item(id: "Selection", icon: "checklist", panel: .multi)]
        }
        guard let l = state.selectedLayer else { return addItems }
        var out: [Item] = []
        let c = l.content
        let visual = c != .camera && c != .light && !l.isAudioOnly
        out.append(Item(id: c == .camera ? "Camera" : "Transform", icon: "arrow.up.and.down.and.arrow.left.and.right", panel: .transform))
        if (visual && c != .adjustment) || c == .camera { out.append(Item(id: "Motion Path", icon: "point.topleft.down.to.point.bottomright.curvepath", panel: .motionPath)) }
        switch c {
        case .text: out.append(Item(id: "Text", icon: "textformat", panel: .text))
        case .shape: out.append(Item(id: "Edit Shape", icon: "skew", panel: .shape))
        case .model: out.append(Item(id: "3D Model", icon: "cube.transparent", panel: .model))
        case .precomp: out.append(Item(id: "Open Comp", icon: "arrow.down.right.and.arrow.up.left") { state.openPrecomp() })
        default: break
        }
        if l.drawingID != nil { out.append(Item(id: "Drawing", icon: "paintbrush.pointed.fill") { drawLauncher.open(state.selectedLayerID) }) }
        else if l.mediaFile != nil, !l.isAudioOnly { out.append(Item(id: "Redraw", icon: "paintbrush.pointed.fill") { drawLauncher.open(state.selectedLayerID) }) }
        if visual { out.append(Item(id: "Effects", icon: "sparkles", panel: .effects)) }
        if visual, c != .text { out.append(Item(id: "Puppet", icon: "hand.point.up.braille", panel: .puppet)) }
        if visual || c == .adjustment { out.append(Item(id: "CC Studio", icon: "camera.filters", panel: .ccStudio)) }
        if l.supportsRelight { out.append(Item(id: "Relight", icon: "lightbulb.led.wide", panel: .relight)) }
        if visual { out.append(Item(id: "Rig Studio", icon: "figure.arms.open", panel: .rig)) }
        if visual { out.append(Item(id: "Presets", icon: "wand.and.rays", panel: .presets)) }
        switch c {
        case .shape, .solid, .text: out.append(Item(id: "Color & Fill", icon: "paintpalette", panel: .fill))
        default: break
        }
        if visual && c != .adjustment {
            out.append(Item(id: "Border & Shadow", icon: "square.dashed", panel: .style))
            out.append(Item(id: "Blending", icon: "circle.lefthalf.filled", panel: .blending))
            out.append(Item(id: "Masks", icon: "theatermask.and.paintbrush", panel: .masks))
        }
        // Background removal right after Transform for photos and videos, so it's easy to find.
        if l.isImage || (l.isMedia && !l.isAudioOnly) { out.insert(Item(id: "Remove BG", icon: "person.crop.rectangle.badge.plus", panel: .cutout), at: 1) }
        if !l.isGroup { out.append(Item(id: "Speed & Reverse", icon: "speedometer", panel: .clip)) }
        if visual || c == .camera { out.append(Item(id: "Motion Blur", icon: "wind", panel: .motionBlur)) }
        if visual { out.append(Item(id: "Time", icon: "timer", panel: .time)) }
        if !l.isAudioOnly { out.append(Item(id: c == .camera ? "Lens" : (c == .light ? "Light" : "3D"), icon: c == .camera ? "camera.aperture" : (c == .light ? "lightbulb.fill" : "cube"), panel: .threeD)) }
        out.append(Item(id: "Graph", icon: "point.topleft.down.to.point.bottomright.curvepath", panel: .graph))
        if visual && c != .adjustment { out.append(Item(id: "Physics", icon: "atom", panel: .physics)) }
        out.append(Item(id: "Layer", icon: "square.3.layers.3d", panel: .layerMenu))
        out.insert(Item(id: "Tools", icon: "square.grid.2x2", panel: .layerHome), at: 0)
        return out
    }

    private var addItems: [Item] {
        [Item(id: "Add", icon: "plus.circle.fill", panel: .add),
         Item(id: "Text", icon: "textformat") { state.addText() },
         Item(id: "Shapes", icon: "star.fill", panel: .addShapes),
         Item(id: "Media", icon: "photo.on.rectangle") { showPhotoPicker = true },
         Item(id: "Draw", icon: "paintbrush.pointed.fill") { drawLauncher.open(nil) },
         Item(id: "Music", icon: "music.note") { mediaLauncher.pickAudio = true },
         Item(id: "Library", icon: "books.vertical.fill", panel: .overlays),
         Item(id: "3D Scene", icon: "square.3.layers.3d", panel: .scene3D),
         Item(id: "CC Studio", icon: "camera.filters", panel: .ccStudio),
         Item(id: "Beats", icon: "metronome", panel: .beats),
         Item(id: "Scene", icon: "gearshape", panel: .scene)]
    }
}
