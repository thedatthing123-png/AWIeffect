import SwiftUI

/// Preset browser for the Text Studio's Presets tab: Animation / Look kinds, category chips, a two-column grid of
/// live previews rendered with the selected layer's own text and font, duration + snap-to-beats, Apply / Remove.
/// Applying adds a removable preset group; the user's own animators and styles are never deleted.
struct TextPresetBrowser: View {
    @ObservedObject var state: EditorState

    @State private var kind: TextPresetKind = .animation
    @State private var category: String? = nil
    @State private var search = ""
    @State private var showClassic = false
    @State private var showTitleTemplates = false
    @State private var selectedID: String?
    @State private var duration: Double?
    @State private var snapToBeats = false

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    private var layer: Layer? { state.selectedLayer.flatMap { $0.text != nil ? $0 : nil } }
    private var previewSource: TextPresetPreviewSource { TextPresetPreviewSource(layer: layer) }
    private var start: Double { max(layer?.inPoint ?? 0, state.currentTime) }
    private var shownDuration: Double {
        if let duration { return duration }
        guard let layer else { return 1 }
        return TextPresetLibrary.defaultDuration(for: layer, start: start)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    TSSegmented(options: TextPresetKind.allCases.map { ($0, $0.title) }, selection: kind,
                                label: "Text Premades") { kind = $0 }
                    HStack(spacing: 7) {
                        searchField
                        Button { showTitleTemplates = true } label: {
                            Label("Templates", systemImage: "rectangle.stack")
                                .font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                                .padding(.horizontal, 10).frame(minHeight: 44)
                                .background(Theme.accent.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
                        }.foregroundStyle(Theme.accentGlow).accessibilityLabel("My Templates")
                    }
                    chips
                    if kind != .look { timingControls }
                    grid
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .fullScreenCover(isPresented: $showTitleTemplates) { TitleTemplateShelf(state: state) }
            .accessibilityIdentifier("text-premades-scroll")
            .scrollDismissesKeyboard(.interactively)
            Divider().overlay(Theme.stroke)
            actionBar
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Theme.panel)
        }
        .disabled(layer?.isLocked == true)
        .onChange(of: kind) { _, _ in category = nil; selectedID = nil }
        .onChange(of: search) { _, _ in selectedID = nil }
        .onChange(of: layer?.id) { _, _ in selectedID = nil; duration = nil }
    }

    // MARK: Parts

    private var candidateMotions: [TextPreset] {
        TextPresetLibrary.animations.filter {
            ($0.category.hasPrefix("3D") == (kind == .dimensional)) &&
                (showClassic || $0.id.hasPrefix("premade."))
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.textDim)
            TextField("Search premades", text: $search)
                .autocorrectionDisabled().submitLabel(.search)
            if !search.isEmpty {
                TSIconButton(icon: "xmark.circle.fill", label: "Clear Search") { search = "" }
            }
            if kind != .look {
                Menu {
                    Toggle("Include Classic Premades", isOn: $showClassic)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Premade Filters")
                .onChange(of: showClassic) { _, _ in category = nil; selectedID = nil }
            }
        }
        .padding(.leading, 10).frame(minHeight: 44)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                let motionCategories = Set(candidateMotions.map(\.category))
                let list = kind == .look ? TextPresetLibrary.lookCategories :
                    TextPresetLibrary.allCategories.filter { motionCategories.contains($0) }
                ForEach(["All"] + list, id: \.self) { c in
                    let choice = c == "All" ? nil : c
                    let on = choice == category
                    Button {
                        category = choice
                        selectedID = nil
                    } label: {
                        Text(c)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(on ? Color.white : Theme.text)
                            .fixedSize()
                            .padding(.horizontal, 14)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(on ? Theme.accent : Theme.raised))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private var timingControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Duration")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize()
                ValueScrubber(value: shownDuration, range: 0.1...6, step: 0.05, unit: "s", onChange: { duration = $0 })
                    .frame(minHeight: 44)
            }
            Toggle(isOn: $snapToBeats) {
                Text("Snap to beats")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            .tint(Theme.accent)
            .frame(minHeight: 44)
            .disabled(state.textPresetBeats.isEmpty)
        }
    }

    private var grid: some View {
        let source = previewSource
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items: [TextPresetPreviewItem]
        if kind == .look {
            items = TextPresetLibrary.looks
                .filter { (category == nil || $0.category == category) && matches($0.name, $0.category, term) }
                .map(TextPresetPreviewItem.look)
        } else {
            items = candidateMotions
                .filter { (category == nil || $0.category == category) && matches($0.name, $0.category, term) }
                .map(TextPresetPreviewItem.animation)
        }
        return Group {
            if items.isEmpty {
                Text("No matching premades").font(.subheadline)
                    .foregroundStyle(Theme.textDim).frame(maxWidth: .infinity, minHeight: 86)
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(items, id: \.id) { item in
                        tile(id: item.id, name: item.name, preview: item, source: source)
                    }
                }
            }
        }
    }

    private func matches(_ name: String, _ family: String, _ term: String) -> Bool {
        term.isEmpty || name.localizedCaseInsensitiveContains(term) || family.localizedCaseInsensitiveContains(term)
    }

    private func tile(id: String, name: String, preview: TextPresetPreviewItem,source:TextPresetPreviewSource) -> some View {
        let applied = layer.flatMap { TextPresetLibrary.latestGroup(for: id, in: $0) } != nil
        return Button { selectedID = selectedID == id ? nil : id } label: {
            TextPresetBrowserTile(item: preview, name: name, source: source,
                                  selected: selectedID == id, applied: applied)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selectedID == id ? .isSelected : [])
    }

    private var actionBar: some View {
        let id = selectedID
        let appliedGroup = id.flatMap { g in layer.flatMap { TextPresetLibrary.latestGroup(for: g, in: $0) } }
        let applied = appliedGroup != nil
        return HStack(spacing: 10) {
            Button { apply() } label: {
                Label(applied ? "Reapply" : "Apply", systemImage: "wand.and.stars")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(id == nil || layer == nil ? Theme.raised : Theme.accent))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("text-premade-apply")
            .disabled(id == nil || layer == nil)

            Button { if let appliedGroup { state.removeTextPresetGroup(appliedGroup) } } label: {
                Label("Remove", systemImage: "minus.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.raised))
                    .foregroundStyle(applied ? Theme.danger : Theme.textDim)
            }
            .buttonStyle(.plain)
            .disabled(!applied)
        }
    }

    private func apply() {
        guard let id = selectedID else { return }
        if kind != .look, let p = TextPresetLibrary.animation(id) {
            state.applyLibraryPreset(p, duration: duration, snapToBeats: snapToBeats)
        } else if let l = TextPresetLibrary.look(id) {
            state.applyTextLook(l)
        }
    }
}

// MARK: - Tile

enum TextPresetPreviewItem {
    case animation(TextPreset)
    case look(TextLookPreset)

    var name: String {
        switch self {
        case .animation(let preset): return preset.name
        case .look(let preset): return preset.name
        }
    }

    var id: String {
        switch self {
        case .animation(let p): return p.id
        case .look(let l): return l.id
        }
    }
}

/// What the previews draw: the selected layer's own text (first line, trimmed), font and style.
struct TextPresetPreviewSource: Equatable {
    var string: String
    var fontName: String
    var style: TextStyleStack?
    private var styleFingerprint:String

    init(layer: Layer?) {
        let raw = layer?.text?.string ?? ""
        let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        string = trimmed.isEmpty ? "Text" : String(trimmed.prefix(14))
        fontName = layer?.text?.fontName ?? "Helvetica-Bold"
        style = layer?.text?.style
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        // Store the canonical payload, not a process-local hash. Explicit self
        // also makes the captured input unambiguous during initialization.
        styleFingerprint=(try? encoder.encode(self.style)).map{$0.base64EncodedString()} ?? "-"
    }

    var key: String { "\(string)|\(fontName)|\(styleFingerprint)" }
}

struct TextPresetBrowserTile: View {
    let item: TextPresetPreviewItem
    let name: String
    let source: TextPresetPreviewSource
    var selected = false
    var applied = false
    @State private var frames: [UIImage] = []
    @State private var loadedKey = ""
    @State private var request:TextPresetPreviewRequest?

    private var key: String { item.id + "#" + source.key + (selected ? "#motion":"#poster") }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 12).fill(Color.black)
                if frames.isEmpty {
                    ProgressView().tint(Theme.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if frames.count == 1 || isUITesting || !selected {
                    Image(uiImage: frames[0]).resizable().scaledToFit()
                } else {
                    SwiftUI.TimelineView(.periodic(from: .now, by: 1.0 / 12)) { ctx in
                        let i = Int(ctx.date.timeIntervalSinceReferenceDate * 12) % frames.count
                        Image(uiImage: frames[max(0, i)]).resizable().scaledToFit()
                    }
                }
                if applied {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.ok)
                        .padding(6)
                }
            }
            .frame(height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Theme.accent : Theme.stroke, lineWidth: selected ? 3 : 1))
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Theme.accentGlow : Theme.text)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onAppear(perform: load)
        .onChange(of: key) { _, _ in load() }
        .onDisappear { request?.cancel(); request=nil; loadedKey = ""; frames = [] }
    }

    private func load() {
        let k = key
        guard loadedKey != k else { return }
        request?.cancel();request=nil
        loadedKey = k
        if let cached = TextPresetBrowserPreviews.cache.get(k) { frames = cached; return }
        frames = []
        request = TextPresetBrowserPreviews.frames(for: item, source: source, key: k, animated: selected) { imgs in
            if loadedKey == k { frames = imgs }
        }
    }
}

// MARK: - Previews (bounded LRU)

/// Small thread-safe LRU cache.
final class TextPresetLRU<Value> {
    private var store: [String: Value] = [:]
    private var order: [String] = []
    private let capacity: Int
    private let lock = NSLock()

    init(capacity: Int) { self.capacity = max(1, capacity) }

    func get(_ key: String) -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let v = store[key] else { return nil }
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
        order.append(key)
        return v
    }

    func set(_ key: String, _ value: Value) {
        lock.lock(); defer { lock.unlock() }
        if store[key] != nil, let i = order.firstIndex(of: key) { order.remove(at: i) }
        store[key] = value
        order.append(key)
        while order.count > capacity { store[order.removeFirst()] = nil }
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return store.count }
}

/// A disappearing or superseded tile must not keep a queue of GPU jobs alive.
final class TextPresetPreviewRequest {
    private let lock=NSLock()
    private var stopped=false
    func cancel() { lock.lock();stopped=true;lock.unlock() }
    var isCancelled:Bool { lock.lock();defer{lock.unlock()};return stopped }
}

enum TextPresetBrowserPreviews {
    static let cache = TextPresetLRU<[UIImage]>(capacity: 48)
    static let frameCount = 20
    static let fps = 12.0
    // The simulator's 544 KiB dispatch stack overflowed in SmoothScene while
    // opening text. Serialize all title previews on one full render stack.
    static let renderStack = RenderStackExecutor(name: "AWIeffect Title Previews")
    private static var waiting: [String: [(TextPresetPreviewRequest,([UIImage]) -> Void)]] = [:]
    private static let waitLock = NSLock()

    /// Beat markers in preview projects so beat presets pulse.
    static let previewBeats: [Double] = [0.25, 0.75, 1.25]

    /// The preview text layer for a preset (also used by tests).
    static func project(for item: TextPresetPreviewItem, source: TextPresetPreviewSource) -> Project {
        var p = Project.new(name: "tpb", width: 320, height: 160, fps: fps, duration: Double(frameCount) / fps, background: .black)
        p.markers = previewBeats
        var l = p.makeLayer(name: "t", content: .text, size: Vec2(1, 1))
        let size = min(64, 440 / Double(max(3, source.string.count)))
        var t = TextData(string: source.string, fontName: source.fontName, fontSize: size)
        t.style = source.style
        l.text = t
        switch item {
        case .animation(let preset):
            TextPresetLibrary.applyPreset(preset, to: &l, start: 0.15, duration: 1.0)
        case .look(let look):
            TextPresetLibrary.applyLook(look, to: &l)
            l.text?.fontSize = size
        }
        p.layers = [l]
        return p
    }

    @discardableResult
    static func frames(for item: TextPresetPreviewItem, source: TextPresetPreviewSource, key: String, animated:Bool = true,
                       completion: @escaping ([UIImage]) -> Void) -> TextPresetPreviewRequest {
        let request=TextPresetPreviewRequest()
        waitLock.lock()
        if waiting[key] != nil { waiting[key]?.append((request,completion)); waitLock.unlock(); return request }
        waiting[key] = [(request,completion)]
        waitLock.unlock()
        renderStack.submit {
            var imgs: [UIImage] = cache.get(key) ?? []
            if imgs.isEmpty, let r = Renderer.shared {
                let p = project(for: item, source: source)
                let samples = animated ? Array(0..<frameCount) : [Int(fps*0.75)]
                for i in samples {
                    waitLock.lock();let active=waiting[key]?.contains(where:{!$0.0.isCancelled}) ?? false;waitLock.unlock()
                    guard active else { break }
                    autoreleasepool {
                        if let image=r.renderImage(project:p,time:Double(i)/fps,maxDimension:200,mediaURL:{URL(fileURLWithPath:$0)}) { imgs.append(image) }
                    }
                }
                if imgs.count==samples.count { cache.set(key, imgs) }
            }
            waitLock.lock()
            let done = waiting[key] ?? []
            waiting[key] = nil
            waitLock.unlock()
            DispatchQueue.main.async { done.forEach { ticket,callback in if !ticket.isCancelled { callback(imgs) } } }
        }
        return request
    }
}
