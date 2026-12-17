import SwiftUI

/// Contextual shortcuts stay within reach even when the inspector is short.
struct LayerHomePanel: View {
    @ObservedObject var state: EditorState
    @EnvironmentObject private var drawLauncher: DrawLauncher
    @EnvironmentObject private var trackLauncher: TrackLauncher
    @EnvironmentObject private var mediaLauncher: MediaLauncher
    @State private var captionsSource: CaptionsSource?

    struct CaptionsSource: Identifiable { let id: UUID }

    struct Tile: Identifiable {
        let id: String
        let icon: String
        var panel: ToolPanel? = nil
        var action: (() -> Void)? = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(state: state, title: state.selectedLayer?.name ?? "Layer", showKeyNav: false)
            if let selected = state.selectedLayer {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        let sections = groups
                        if let primary = sections.first {
                            HStack(spacing: 6) {
                                ForEach(primary.1) { tool in tile(tool, primary: true) }
                            }
                        }
                        if let missing = selected.importedFootage {
                            Button {
                                mediaLauncher.relinkFileTarget = FootageBatch(missing, in: state.project.id, layer: selected.id)
                            } label: {
                                HStack {
                                    Label(missing.soundOnly == true ? "Relink Audio" : "Relink Footage",
                                          systemImage: missing.soundOnly == true ? "waveform" : "link")
                                    Spacer()
                                    Text(missing.name).lineLimit(1).foregroundStyle(Theme.textDim)
                                }
                                .font(.caption.bold()).padding(.horizontal, 10).frame(minHeight: 44).glass(radius: 9)
                            }
                            .buttonStyle(.plain).foregroundStyle(Theme.text).disabled(selected.isLocked)
                            .accessibilityIdentifier("relink-imported-footage")
                        }
                        if case .precomp = selected.content { PrecompRenderControls(state: state) }
                        ForEach(Array(sections.dropFirst()), id: \.0) { section in
                            if !section.1.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        Text(section.0.uppercased()).font(.caption2.bold()).tracking(0.8)
                                            .foregroundStyle(Theme.textDim)
                                        Rectangle().fill(Theme.stroke).frame(height: 1)
                                    }
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 6)], spacing: 6) {
                                        ForEach(section.1) { tile($0, primary: false) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6).padding(.bottom, 6)
                }
                .id(selected.id)
                .accessibilityIdentifier("layer-overview")
            }
        }
        .sheet(item: $captionsSource) { src in CaptionsStudio(state: state, sourceLayerID: src.id) }
    }

    private func tile(_ t: Tile, primary: Bool) -> some View {
        LayerActionButton(icon: t.icon, title: t.id, primary: primary) {
            if let p = t.panel { state.panel = p }
            t.action?()
        }
        .accessibilityIdentifier("overview-" + t.id)
    }

    private var groups: [(String, [Tile])] {
        guard let l = state.selectedLayer else { return [] }
        let c = l.content
        let visual = c != .camera && c != .light && !l.isAudioOnly
        var move: [Tile] = []
        if !l.isAudioOnly {
            move.append(Tile(id: c == .camera ? "Camera" : "Move & Transform",
                             icon: "arrow.up.and.down.and.arrow.left.and.right", panel: .transform))
            if (visual && c != .adjustment) || c == .camera {
                move.append(Tile(id: "Motion Path", icon: "point.topleft.down.to.point.bottomright.curvepath", panel: .motionPath))
            }
        }
        var look: [Tile] = []
        var fx: [Tile] = []
        var timing: [Tile] = []
        var layer: [Tile] = []
        var quick: [Tile] = []
        if l.supportsMediaReplacement && !l.isLocked {
            quick.append(Tile(id: "Replace Media", icon: "arrow.triangle.2.circlepath") { mediaLauncher.replaceTarget = l.id })
        }
        let isPrecomp: Bool
        if case .precomp = c { isPrecomp = true } else { isPrecomp = false }
        if l.isGroup {
            layer.append(Tile(id: "Edit Group", icon: "folder") { state.openGroup() })
            layer.append(Tile(id: "Ungroup", icon: "folder.badge.minus") { state.ungroupSelected() })
        }
        if case .video = c { layer.append(Tile(id: "Motion Tracking", icon: "scope") { trackLauncher.active = true }) }
        switch c {
        case .text: look.append(Tile(id: "Text Studio", icon: "textformat", panel: .text))
        case .shape: look.append(Tile(id: "Edit Shape", icon: "skew", panel: .shape))
        case .model: look.append(Tile(id: "3D Model", icon: "cube.transparent", panel: .model))
        case .precomp:
            layer.append(Tile(id: "Edit Precomp", icon: "arrow.down.right.and.arrow.up.left") { state.openPrecomp() })
            layer.append(Tile(id: "Un-precompose", icon: "square.stack.3d.down.right") { state.unpackSelectedPrecomp() })
        default: break
        }
        switch c {
        case .solid where l.isGroup || l.isNull: break
        case .shape, .solid, .text: look.append(Tile(id: "Color & Fill", icon: "paintpalette", panel: .fill))
        default: break
        }
        if visual && c != .adjustment {
            look.append(Tile(id: "Border & Shadow", icon: "square.dashed", panel: .style))
            look.append(Tile(id: "Blending", icon: "circle.lefthalf.filled", panel: .blending))
        }
        if l.isImage || (l.isMedia && !l.isAudioOnly) { look.append(Tile(id: "Remove BG", icon: "person.crop.rectangle.badge.plus", panel: .cutout)) }
        if l.drawingID != nil || (l.mediaFile != nil && !l.isAudioOnly) {
            look.append(Tile(id: l.drawingID != nil ? "Drawing" : "Redraw", icon: "paintbrush.pointed.fill") { drawLauncher.open(state.selectedLayerID) })
        }
        if l.supportsRelight { fx.append(Tile(id: "Relight Studio", icon: "lightbulb.led.wide", panel: .relight)) }
        if visual { fx.append(Tile(id: "Effects", icon: "sparkles", panel: .effects)) }
        if visual || c == .adjustment { fx.append(Tile(id: "CC Studio", icon: "camera.filters", panel: .ccStudio)) }
        if visual { fx.append(Tile(id: "Presets", icon: "wand.and.rays", panel: .presets)) }
        if visual && c != .adjustment { fx.append(Tile(id: "Masks", icon: "theatermask.and.paintbrush", panel: .masks)) }
        if visual || c == .camera { fx.append(Tile(id: "Motion Blur", icon: "wind", panel: .motionBlur)) }
        move.append(Tile(id: "Graph", icon: "chart.xyaxis.line", panel: .graph))
        if !l.isAudioOnly {
            move.append(Tile(id: c == .camera ? "Lens & 3D" : (c == .light ? "Lighting Studio" : "3D"),
                             icon: c == .camera ? "camera.aperture" : (c == .light ? "lightbulb.fill" : "cube"), panel: .threeD))
        }
        if visual && c != .text { move.append(Tile(id: "Puppet", icon: "hand.point.up.braille", panel: .puppet)) }
        if visual { move.append(Tile(id: "Rig Studio", icon: "figure.arms.open", panel: .rig)) }
        if visual && c != .adjustment { move.append(Tile(id: "Physics", icon: "atom", panel: .physics)) }
        if c == .light || c == .camera {
            move.append(Tile(id: "3D Scene", icon: "view.3d", panel: .scene3D))
        }
        var hasSound = l.isAudioOnly
        if case .video(_, _, _, let a) = c { hasSound = a }
        if hasSound { timing.append(Tile(id: "Captions", icon: "captions.bubble") { captionsSource = CaptionsSource(id: l.id) }) }
        if !l.isGroup && c != .camera && c != .light {
            timing.append(Tile(id: l.isAudioOnly ? "Audio & Speed" : "Speed & Reverse",
                               icon: l.isAudioOnly ? "waveform" : "speedometer", panel: .clip))
        }
        if case .video = c { timing.append(Tile(id: "Twixtor", icon: "tortoise.fill", panel: .clip)) }
        if visual { timing.append(Tile(id: "Time", icon: "timer", panel: .time)) }
        if !l.isLocked {
            if c != .camera && c != .light && !l.isGroup {
                layer.append(Tile(id: "Group", icon: "folder.badge.plus") { state.groupSelected() })
            }
            if !isPrecomp {
                layer.append(Tile(id: "Pre-compose", icon: "square.stack.3d.up") { state.precomposeSelected() })
            }
        }
        layer.append(Tile(id: "Select Many", icon: "checklist") { state.beginMultiSelect(l.id) })
        layer.append(Tile(id: "Duplicate", icon: "plus.square.on.square") { state.duplicateSelected() })
        layer.append(Tile(id: "Parent & More", icon: "square.3.layers.3d", panel: .layerMenu))
        // Promote the relevant tools without duplicating them below.
        if l.isLocked {
            quick.append(Tile(id: "Unlock", icon: "lock.open") { state.toggleLock(l.id) })
        }
        if (l.isGroup || isPrecomp), !layer.isEmpty {
            quick.append(layer.removeFirst())
        }
        if c == .light, let index = move.firstIndex(where: { $0.panel == .threeD }) {
            quick.append(move.remove(at: index))
        }
        if !move.isEmpty { quick.append(move.removeFirst()) }
        if c == .camera, let i = move.firstIndex(where: { $0.panel == .threeD }), quick.count < 3 {
            quick.append(move.remove(at: i))
        }
        if l.mediaFile == nil, !look.isEmpty, quick.count < 3, !l.isGroup {
            quick.append(look.removeFirst())
        }
        if let i = fx.firstIndex(where: { $0.panel == .effects }), quick.count < 3 {
            quick.append(fx.remove(at: i))
        }
        while quick.count < 3 && !move.isEmpty { quick.append(move.removeFirst()) }
        while quick.count < 3 && !timing.isEmpty { quick.append(timing.removeFirst()) }
        return [("Quick", quick), ("Motion & space", move), ("Appearance", look),
                ("Effects & masking", fx), ("Timing & audio", timing), ("Layer & links", layer)]
    }
}

struct LayerActionButton: View {
    let icon: String
    let title: String
    var primary = false
    var active = false
    var destructive = false
    let action: () -> Void

    var body: some View {
        let layout = primary ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 8))
        let highlight = primary || active
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            layout {
                Image(systemName: icon).font(.system(size: primary ? 17 : 14, weight: .medium))
                    .frame(width: 20).foregroundStyle(highlight ? Theme.accentGlow : Theme.textDim)
                Text(title).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(destructive ? Color.red : Theme.text).lineLimit(2).minimumScaleFactor(0.89)
                    .multilineTextAlignment(primary ? .center : .leading)
            }
            .padding(.horizontal, primary ? 4 : 9)
            .frame(maxWidth: .infinity, minHeight: primary ? 60 : 44, alignment: primary ? .center : .leading)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [highlight ? Theme.accent.opacity(0.34) : Theme.raised, Theme.raised.opacity(0.7)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(highlight ? Theme.accent.opacity(0.5) : Theme.stroke, lineWidth: 0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
