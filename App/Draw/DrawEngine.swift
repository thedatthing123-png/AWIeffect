import Foundation
import Metal
import CoreGraphics
import UIKit
import simd
import CoreImage
import Vision

/// Must match DabParams / LayerCompositeParams in Draw.metal.
struct MergeParams { var color: SIMD4<Float>; var flags: SIMD4<Float>; var region: SIMD4<UInt32> }
struct DabParams { var color: SIMD4<Float>; var dab: SIMD4<Float>; var extra: SIMD4<Float>; var region: SIMD4<UInt32> }
struct LayerCompositeParams { var info: SIMD4<Float>; var mode: SIMD4<UInt32> }

enum BrushKind: String, Codable, CaseIterable, Identifiable {
    case pen, pencil, marker, airbrush, ink, flat, spray, glow, watercolor, charcoal, screentone, eraser
    var id: String { rawValue }
    var title: String { self == .flat ? "Flat Chisel" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .marker: return "highlighter"
        case .airbrush: return "aqi.medium"
        case .ink: return "paintbrush.pointed"
        case .flat: return "paintbrush"
        case .spray: return "aqi.high"
        case .glow: return "sun.max"
        case .watercolor: return "drop"
        case .charcoal: return "scribble.variable"
        case .screentone: return "circle.grid.3x3.fill"
        case .eraser: return "eraser"
        }
    }
}

struct Brush: Equatable {
    var kind: BrushKind = .pen
    var size: Double = 12
    var opacity: Double = 1
    var hardness: Double = 0.85
    /// 0 = raw input, 1 = very smooth (lazy-mouse stabilizer).
    var stabilizer: Double = 0.4
    var color: RGBA = .black
    /// Size follows Apple Pencil pressure.
    var pressureSize = true
    /// Opacity follows pressure too.
    var pressureOpacity = false
    /// Dab spacing as a fraction of the brush size (lower = smoother, denser strokes). 0 = the brush's own default.
    var spacing = 0.0
    /// Stroke start grows in over this many px (pointed start, like ibis Paint "Start" taper).
    var taperStart = 0.0
    /// Random size variation per dab (0-1).
    var sizeJitter = 0.0
    /// Stroke end thins out over this many px after lift-off.
    var taperEnd = 0.0
    /// Fast movement thins the line (gives finger drawing line weight, 0-1).
    var speedThin = 0.0
    /// Random dab offset as a fraction of the radius.
    var scatter = 0.0
}

/// Live layer filter values.
struct DrawFilter: Equatable {
    var brightness = 0.0, contrast = 1.0, saturation = 1.0, hue = 0.0, blur = 0.0, sharpen = 0.0
}

/// What a stroke does to the layer.
enum StrokeMode { case paint, smudge, blur }

/// Drawing helpers that bend strokes (ibis Paint rulers).
enum DrawSymmetry: String, CaseIterable, Identifiable {
    case none, vertical, horizontal, quad, radial
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "Off"
        case .vertical: return "Mirror |"
        case .horizontal: return "Mirror —"
        case .quad: return "Quad"
        case .radial: return "Radial 6"
        }
    }
}

enum DrawRuler: String, CaseIterable, Identifiable {
    case none, line
    var id: String { rawValue }
}

/// How a new selection combines with the current one.
enum SelectionMode: String, CaseIterable, Identifiable {
    case replace, add, subtract, intersect
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Which pixels the wand / fill look at.
enum SampleSource: String, CaseIterable, Identifiable {
    case canvas, layer
    var id: String { rawValue }
    var title: String { self == .canvas ? "All Layers" : "This Layer" }
}

/// One Draw Studio layer: a GPU texture plus its settings.
final class DrawLayer: Identifiable {
    let id: UUID
    var name: String
    var opacity: Double = 1
    var blend: BlendMode = .normal
    var visible = true
    var clipping = false
    var alphaLock = false
    let texture: MTLTexture

    init(id: UUID = UUID(), name: String, texture: MTLTexture) {
        self.id = id; self.name = name; self.texture = texture
    }
}

/// Saved drawing (live-linked to a timeline image layer).
struct DrawingDoc: Codable, Equatable {
    struct LayerInfo: Codable, Equatable {
        var id: UUID; var name: String; var opacity: Double; var blend: BlendMode
        var visible: Bool; var clipping: Bool; var alphaLock: Bool; var file: String
    }
    var id = UUID()
    var width: Int
    var height: Int
    var layers: [LayerInfo]
    var placementSource: UUID? = nil
    var sourceInfo: DrawSourceInfo? = nil
    var selection: DrawSelectionArchive? = nil
    var activeLayerID: UUID? = nil
    var referenceLayerID: UUID? = nil
    var animating: Bool? = nil
    var fps: Double? = nil
}

/// Original dimensions survive a draft reopen. A reduced working copy must
/// always be sent separately, never silently substituted for the original.
struct DrawSourceInfo: Codable, Equatable {
    let width: Int
    let height: Int
    let frameTime: Double?
    static let pixelBudget = 12_582_912

    var workingSize: (Int, Int)? {
        guard width > 0, height > 0 else { return nil }
        let w = Double(width), h = Double(height)
        let ratio = min(1, 8192 / max(w, h), sqrt(Double(Self.pixelBudget) / (w * h)))
        return (max(1, Int((w * ratio).rounded(.down))), max(1, Int((h * ratio).rounded(.down))))
    }
}

/// Raster painting engine on Metal (ibisPaint-style): brushes, layers, selections, fill, undo.
final class DrawEngine: ObservableObject {
    var placementSource: UUID?
    var sourceInfo: DrawSourceInfo?
    var reducedArtwork: Bool {
        guard let sourceInfo else { return false }
        return width != sourceInfo.width || height != sourceInfo.height
    }
    let device: MTLDevice
    let queue: MTLCommandQueue
    let width: Int, height: Int
    @Published private(set) var layers: [DrawLayer] = []
    @Published var activeIndex = 0
    @Published private(set) var hasSelection = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var revision = 0
    @Published private(set) var isSelectingSubject = false
    @Published private(set) var selectionMessage: String?
    private var selectionTask: Task<Void, Never>?
    private var selectionGeneration = UUID()
    var brush = Brush()
    /// The eraser paints transparency with any brush shape (works on every layer, imported photos included).
    var erasing = false
    var symmetry: DrawSymmetry = .none
    var ruler: DrawRuler = .none
    var selectionMode: SelectionMode = .replace
    var sampleSource: SampleSource = .canvas
    /// Fill grows this many px under the line art so no white halo is left.
    var fillExpand = 1
    let canvas: MTLTexture
    private(set) var selection: MTLTexture
    var strokeMode: StrokeMode = .paint
    private let stampPSO, compositePSO, fillPSO: MTLComputePipelineState
    private let thumbnailPSO: MTLComputePipelineState?
    private let mergePSO, clearWetPSO, smudgePSO, carryPSO, pickupPSO: MTLComputePipelineState
    private lazy var smudgeTip: MTLTexture? = Self.makeTexture(device, 256, 256, .rgba8Unorm)
    private lazy var spareTip: MTLTexture? = Self.makeTexture(device, 256, 256, .rgba8Unorm)
    private var tipFresh = true
    private var tipRadius = 1
    let floatPSO: MTLComputePipelineState
    private let wet: MTLTexture
    private let strokeBase: MTLTexture
    private lazy var smudgeSnapshot: MTLTexture? = Self.makeTexture(device, width, height, .rgba8Unorm)
    /// The transform in progress (lifted pixels, see DrawTransform.swift).
    var floating: FloatingPixels?
    @Published var isFloating = false
    let displayPSO: MTLRenderPipelineState
    private struct UndoState {
        var layer: UUID?
        var bytes: [UInt8] = []
        var selection: [UInt8]?
        /// The layer stack before a delete or merge (textures are kept alive, so nothing is copied).
        var structure: [DrawLayer]?
        var activeIndex = 0
        var reference: UUID?
        var cost: Int { bytes.count + (selection?.count ?? 0) }
    }
    private var undoStack: [UndoState] = []
    private var redoStack: [UndoState] = []
    private static let historyBudget = 96 * 1024 * 1024
    private var lastPoint: SIMD2<Double>?
    private var smoothed: SIMD2<Double>?
    private var residual = 0.0
    private var strokeStart: SIMD2<Double>?
    private var strokeLength = 0.0
    private var lineDir: SIMD2<Double>?
    private var pen: SIMD2<Double>?
    private var lastRaw: SIMD2<Double>?
    private var lastRadius = 0.0
    private var lastMoveTime = 0.0
    private var lastStrokePressure = 1.0
    private var speed = 0.0
    private var lastDab: SIMD2<Double>?
    static let maxUndo = 30

    init?(width: Int, height: Int) {
        guard DrawSelectionArchive.validCanvas(width: width, height: height),
              let r = Renderer.shared, let lib = r.device.makeDefaultLibrary() else { return nil }
        device = r.device
        queue = r.queue
        self.width = width; self.height = height
        func pso(_ n: String) -> MTLComputePipelineState? { lib.makeFunction(name: n).flatMap { try? r.device.makeComputePipelineState(function: $0) } }
        guard let s = pso("stampWet"), let mg = pso("mergeStroke"), let cw = pso("clearWet"), let sm = pso("smudgeDab"), let fl = pso("composeFloating"), let ca = pso("smudgeCarry"), let pick = pso("smudgePickup"),
              let c = pso("compositeDrawLayer"), let f = pso("fillCanvas") else { return nil }
        thumbnailPSO = pso("drawLayerThumbnail")
        stampPSO = s; compositePSO = c; fillPSO = f; mergePSO = mg; clearWetPSO = cw; smudgePSO = sm; floatPSO = fl; carryPSO = ca; pickupPSO = pick
        let rp = MTLRenderPipelineDescriptor()
        rp.vertexFunction = lib.makeFunction(name: "drawDisplayVertex")
        rp.fragmentFunction = lib.makeFunction(name: "drawDisplayFragment")
        rp.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let dp = try? r.device.makeRenderPipelineState(descriptor: rp) else { return nil }
        displayPSO = dp
        guard let cv = Self.makeTexture(r.device, width, height, .rgba8Unorm),
              let sel = Self.makeTexture(r.device, width, height, .r8Unorm),
              let wt = Self.makeTexture(r.device, width, height, .r32Float),
              let sb = Self.makeTexture(r.device, width, height, .rgba8Unorm) else { return nil }
        wet = wt; strokeBase = sb
        canvas = cv
        selection = sel
        clearSelection()
        guard addLayer(name: "Layer 1") != nil else { return nil }
    }

    static func makeTexture(_ d: MTLDevice, _ w: Int, _ h: Int, _ f: MTLPixelFormat) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: max(1, w), height: max(1, h), mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        return d.makeTexture(descriptor: desc)
    }

    var activeLayer: DrawLayer? { layers.indices.contains(activeIndex) ? layers[activeIndex] : nil }

    // MARK: Layers

    @discardableResult
    func addLayer(name: String? = nil, bytes: [UInt8]? = nil, at index: Int? = nil,
                  id: UUID = UUID(), recordHistory: Bool = false) -> DrawLayer? {
        guard !layers.contains(where: { $0.id == id }) else { return nil }
        guard let t = Self.makeTexture(device, width, height, .rgba8Unorm) else { return nil }
        if let bytes {
            guard bytes.count == width * height * 4 else { return nil }
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 4)
        } else {
            clearNewTexture(t)
        }
        if recordHistory && !layers.isEmpty { recordStructure() }
        return insertLayer(t, name: name, at: index, id: id)
    }

    private func clearNewTexture(_ t: MTLTexture) {
        // Reuse a single stripe instead of allocating another full RGBA canvas.
        let rows = max(1, min(height, 1_048_576 / (width * 4)))
        let blank = [UInt8](repeating: 0, count: width * rows * 4)
        for y in stride(from: 0, to: height, by: rows) {
            t.replace(region: MTLRegionMake2D(0, y, width, min(rows, height-y)), mipmapLevel: 0,
                      withBytes: blank, bytesPerRow: width * 4)
        }
    }

    @discardableResult
    private func insertLayer(_ t: MTLTexture, name: String?, at index: Int?, id: UUID = UUID()) -> DrawLayer {
        let l = DrawLayer(id: id, name: name ?? "Layer \(layers.count + 1)", texture: t)
        let i = max(0, min(index ?? (layers.isEmpty ? 0 : activeIndex + 1), layers.count))
        layers.insert(l, at: i)
        activeIndex = i
        revision += 1
        return l
    }

    func deleteActiveLayer() {
        guard layers.count > 1, layers.indices.contains(activeIndex) else { return }
        recordStructure()
        if layers.remove(at: activeIndex).id == referenceLayerID { referenceLayerID = nil }
        trimHistory()
        activeIndex = max(0, activeIndex - 1)
        revision += 1
    }

    @MainActor
    func partitionActive(_ regions: [ArtPartition.Region], remainder: String) async throws -> [[String: Any]] {
        guard let layer = activeLayer, layer.id != referenceLayerID, layer.visible, !layer.clipping, layer.blend == .normal,
              !hasActiveStroke, !isSelectingSubject, !isFloating, !hasSelection else {
            throw AssistantFailure.message("Choose a visible normal layer and clear selections or transforms before separating it.")
        }
        guard !regions.contains(where: { $0.inkOnWhite == true }) || layer.opacity == 1 else {
            throw AssistantFailure.message("Ink on white requires a fully opaque layer. Check the paper before separating.")
        }
        let source = bytes(of: layer), expected = revision, w = width, h = height
        let task = Task.detached(priority: .userInitiated) {
            try ArtPartition(width: w, height: h, rgba: source, regions: regions)
        }
        let map = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
        var stack = [DrawLayer](), report = [[String: Any]]()
        let names = [remainder] + regions.map { $0.name }
        for id in [0] + Array(regions.indices.reversed().map { $0+1 }) where map.counts[id] > 0 {
            try Task.checkCancellation()
            guard let texture = Self.makeTexture(device, w, h, .rgba8Unorm) else { throw ArtPartition.Problem.memory }
            let pixels = await Task.detached(priority: .userInitiated) { map.pixels(id, from: source) }.value
            texture.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: w*4)
            let piece = DrawLayer(name: names[id], texture: texture)
            piece.opacity = layer.opacity
            stack.append(piece)
            report.append(["name": names[id], "part": piece.id.uuidString, "pixels": map.counts[id],
                           "touchingSeamPixels": map.seamPixels[id]])
        }
        try Task.checkCancellation()
        guard revision == expected, activeLayer?.id == layer.id, !hasActiveStroke, !isFloating,
              !hasSelection, !isSelectingSubject else {
            throw AssistantFailure.message("Artwork changed during separation. Review the draft before retrying.")
        }
        recordStructure()
        let index = activeIndex
        layers.replaceSubrange(index...index, with: stack)
        trimHistory()
        activeIndex = index + stack.count - 1
        revision += 1
        return report
    }

    func duplicateActiveLayer() {
        guard let l = activeLayer else { return }
        let copy = addLayer(name: l.name + " copy", bytes: bytes(of: l), recordHistory: true)
        copy?.opacity = l.opacity; copy?.blend = l.blend
        copy?.alphaLock = l.alphaLock; copy?.clipping = l.clipping; copy?.visible = l.visible
    }

    private func recordStructure(changing layer: DrawLayer? = nil) {
        record(UndoState(layer: layer?.id, bytes: layer.map { bytes(of: $0) } ?? [], selection: hasSelection ? selectionBytes() : nil,
                         structure: layers, activeIndex: activeIndex))
    }

    /// Drag-to-reorder in the layers panel. Indices are stack positions (0 = bottom).
    func moveLayer(from: Int, to: Int) {
        guard layers.indices.contains(from), layers.indices.contains(to), from != to else { return }
        recordStructure()
        let active = activeLayer?.id
        let l = layers.remove(at: from)
        layers.insert(l, at: to)
        activeIndex = layers.firstIndex { $0.id == active } ?? to
        revision += 1
    }

    /// Deletes several layers as one undo step (at least one always stays).
    func deleteLayers(_ ids: Set<UUID>) {
        let remaining = layers.filter { !ids.contains($0.id) }
        guard !remaining.isEmpty, remaining.count != layers.count else { return }
        recordStructure()
        let active = activeLayer?.id
        layers = remaining
        trimHistory()
        if let ref = referenceLayerID, ids.contains(ref) { referenceLayerID = nil }
        activeIndex = layers.firstIndex { $0.id == active } ?? layers.count - 1
        revision += 1
    }

    /// Merges several layers into the lowest one, in stack order, as one undo step.
    func mergeLayers(_ ids: Set<UUID>) {
        let picked = layers.filter { ids.contains($0.id) }
        guard picked.count > 1, !picked.contains(where: { $0.id == referenceLayerID }),
              let bottom = picked.first, let cb = queue.makeCommandBuffer() else { return }
        recordStructure(changing: bottom)
        for l in picked.dropFirst() where l.visible { composite(l, onto: bottom.texture, clipBase: bottom.texture, cb: cb) }
        cb.commit(); cb.waitUntilCompleted()
        layers = layers.filter { $0.id == bottom.id || !ids.contains($0.id) }
        trimHistory()
        activeIndex = layers.firstIndex { $0.id == bottom.id } ?? 0
        revision += 1
    }

    func moveActiveLayer(up: Bool) {
        let j = up ? activeIndex + 1 : activeIndex - 1
        moveLayer(from: activeIndex, to: j)
    }

    /// Merges the active layer into the one below it.
    func mergeDown() {
        guard activeIndex > 0, let top = activeLayer else { return }
        let below = layers[activeIndex - 1]
        guard top.id != referenceLayerID, below.id != referenceLayerID,
              let cb = queue.makeCommandBuffer() else { return }
        recordStructure(changing: below)
        composite(top, onto: below.texture, clipBase: below.texture, cb: cb)
        cb.commit(); cb.waitUntilCompleted()
        layers.remove(at: activeIndex)
        trimHistory()
        activeIndex -= 1
        revision += 1
    }

    func touch() { revision += 1 }

    // MARK: Pixels

    private func finishQueuedPainting() {
        guard let barrier = queue.makeCommandBuffer() else { return }
        barrier.commit(); barrier.waitUntilCompleted()
    }

    func bytes(of l: DrawLayer) -> [UInt8] {
        finishQueuedPainting()
        var b = [UInt8](repeating: 0, count: width * height * 4)
        l.texture.getBytes(&b, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return b
    }

    func setBytes(_ b: [UInt8], of l: DrawLayer) {
        guard b.count == width * height * 4, l.texture.width == width, l.texture.height == height else { return }
        finishQueuedPainting()
        l.texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: b, bytesPerRow: width * 4)
    }

    func selectionBytes() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: width * height)
        selection.getBytes(&b, bytesPerRow: width, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return b
    }

    // MARK: Undo

    private func record(_ state: UndoState) {
        cancelSubjectSelection()
        var entry = state
        if entry.structure != nil { entry.reference = referenceLayerID }
        undoStack.append(entry)
        redoStack.removeAll()
        trimHistory()
    }

    /// Deleted/merged layers can hold full-size Metal textures alive through a
    /// structural undo. Count them once, excluding live layers, on both stacks.
    private func trimHistory(prioritizeRedo: Bool = false) {
        func exceedsBudget() -> Bool {
            let count = undoStack.count + redoStack.count
            guard count > 1 else { return false }
            if count > Self.maxUndo { return true }
            var retained = Set(layers.map(\.id))
            var cost = 0
            for stack in [undoStack, redoStack] {
                for state in stack {
                    cost += state.cost
                    if let saved = state.structure {
                        for layer in saved where retained.insert(layer.id).inserted {
                            cost += width * height * 4
                        }
                    }
                    if cost > Self.historyBudget { return true }
                }
            }
            return false
        }
        // Keep at least the most recent operation even on a large canvas.
        while exceedsBudget() {
            if !undoStack.isEmpty && (prioritizeRedo || redoStack.isEmpty) { undoStack.removeFirst() }
            else { redoStack.removeFirst() }
        }
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func recordTransform(_ lift: FloatingPixels) {
        record(UndoState(layer: lift.layer.id, bytes: lift.original, selection: lift.mask))
    }

    func pushUndo(_ l: DrawLayer) {
        record(UndoState(layer: l.id, bytes: bytes(of: l), selection: hasSelection ? selectionBytes() : nil))
    }
    private func pushSelectionUndo() {
        record(UndoState(layer: nil, selection: hasSelection ? selectionBytes() : nil))
    }
    func restoreSelection(_ mask: [UInt8]?) {
        guard let mask else { clearSelection(); return }
        guard mask.count == width * height else { return }
        // Strokes still on the GPU read the selection, so they must finish before it changes.
        finishQueuedPainting()
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: mask, bytesPerRow: width)
        hasSelection = mask.contains { $0 > 0 }
        if !hasSelection { clearSelection() }
    }
    private func exchange(_ state: UndoState) -> UndoState? {
        let currentMask = hasSelection ? selectionBytes() : nil
        if let stack = state.structure {
            var inverse = UndoState(layer: nil, selection: currentMask, structure: layers,
                                    activeIndex: activeIndex, reference: referenceLayerID)
            if let id = state.layer, let l = stack.first(where: { $0.id == id }) {
                inverse.layer = id; inverse.bytes = bytes(of: l)
                setBytes(state.bytes, of: l)
            }
            layers = stack; activeIndex = min(state.activeIndex, stack.count - 1)
            referenceLayerID = state.reference
            restoreSelection(state.selection); revision += 1
            return inverse
        }
        if let id = state.layer {
            guard let l = layers.first(where: { $0.id == id }) else { return nil }
            let inverse = UndoState(layer: id, bytes: bytes(of: l), selection: currentMask)
            setBytes(state.bytes, of: l); restoreSelection(state.selection)
            revision += 1; return inverse
        }
        restoreSelection(state.selection); revision += 1
        return UndoState(layer: nil, selection: currentMask)
    }
    func undo() {
        guard !isFiltering, !hasActiveStroke else { return }
        if isFloating { cancelFloating(); return }
        while let state = undoStack.popLast() {
            if let inverse = exchange(state) { redoStack.append(inverse); break }
        }
        trimHistory(prioritizeRedo: true)
    }
    func dropLastUndo() { _ = undoStack.popLast(); canUndo = !undoStack.isEmpty }
    func redo() {
        guard !isFloating, !isFiltering, !hasActiveStroke else { return }
        while let state = redoStack.popLast() {
            if let inverse = exchange(state) { undoStack.append(inverse); break }
        }
        trimHistory()
    }

    // MARK: Strokes

    var hasActiveStroke: Bool { lastPoint != nil || selLast != nil || !quickSeeds.isEmpty }

    func selectionPreviewPNG() -> Data? {
        guard hasSelection, let png = flattenedPNG(includeReference: true), let image = UIImage(data: png) else { return nil }
        let mask = selectionBytes()
        var tint = [UInt8](repeating: 0, count: mask.count * 4)
        for index in mask.indices {
            let alpha = mask[index] / 2
            tint[4 * index] = alpha
            tint[4 * index + 2] = alpha
            tint[4 * index + 3] = alpha
        }
        guard let overlay = cgImage(tint) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rect = CGRect(origin: .zero, size: image.size)
        return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
            image.draw(in: rect)
            UIImage(cgImage: overlay).draw(in: rect)
        }
    }

    /// Navigation recognizers cancel drawing; roll back the partial mark instead of leaving a stray dot.
    func cancelStroke() {
        guard lastPoint != nil else { return }
        if let state = undoStack.last, state.layer == activeLayer?.id {
            undoStack.removeLast(); _ = exchange(state)
        }
        endStroke(); canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty
    }

    /// A second contact ends an already deliberate stroke without extrapolating
    /// a tapered tail or consuming an undo belonging to an earlier operation.
    func interruptStroke() {
        guard lastPoint != nil else { return }
        lastPoint = nil; smoothed = nil; pen = nil; lastRaw = nil; lastDab = nil
        revision += 1
    }

    func beginStroke(at p: SIMD2<Double>, pressure: Double, timestamp: TimeInterval? = nil) {
        guard let l = activeLayer else { return }
        pushUndo(l)
        lastPoint = p; smoothed = p; pen = p; lastRaw = p; lastDab = p
        residual = 0
        strokeStart = p; strokeLength = 0; lineDir = nil
        speed = 0; lastMoveTime = timestamp ?? CACurrentMediaTime(); tipFresh = true
        lastStrokePressure = pressure
        lastRadius = radiusFor(pressure)
        if strokeMode == .paint, let cb = queue.makeCommandBuffer() {
            if let blit = cb.makeBlitCommandEncoder() { blit.copy(from: l.texture, to: strokeBase); blit.endEncoding() }
            if let enc = cb.makeComputeCommandEncoder() {
                enc.setComputePipelineState(clearWetPSO); enc.setTexture(wet, index: 0)
                dispatch(enc, clearWetPSO); enc.endEncoding()
            }
            cb.commit()
        }
        stampBatch([(p, lastRadius)], pressure: pressure)
    }

    func continueStroke(to raw: SIMD2<Double>, pressure: Double, timestamp: TimeInterval? = nil) {
        guard let last = lastPoint, var s = smoothed, let m0 = pen else { return }
        var raw = raw
        // Straight-line ruler: the direction locks after a short drag, then the stroke stays on that line.
        if ruler == .line, let o = strokeStart {
            if lineDir == nil, simd_length(raw - o) > 14 { lineDir = simd_normalize(raw - o) }
            if let d = lineDir { raw = o + d * simd_dot(raw - o, d) }
        }
        let now = timestamp ?? CACurrentMediaTime()
        let dt = max(now - lastMoveTime, 1.0 / 480)
        lastStrokePressure = pressure
        speed += (simd_length(raw - (lastRaw ?? raw)) / dt - speed) * 0.25
        lastMoveTime = now; lastRaw = raw
        // Lazy-mouse stabilizer.
        let k = 1 - min(0.92, brush.stabilizer * 0.92)
        s = s + (raw - s) * k
        smoothed = s
        // Curve through the midpoints, so fast strokes stay round instead of turning into straight segments.
        walk(from: m0, control: last, to: (last + s) / 2, pressure: pressure)
        lastPoint = s
    }

    /// Stamps dabs at even spacing along a quadratic curve; the radius eases from the previous value to the new one.
    private func walk(from a: SIMD2<Double>, control c: SIMD2<Double>, to b: SIMD2<Double>, pressure: Double) {
        let target = radiusFor(pressure)
        let k2: Double
        switch brush.kind {
        case .airbrush, .glow, .watercolor: k2 = 0.12
        case .spray: k2 = 0.35
        case .screentone: k2 = 0.3
        default: k2 = 0.22
        }
        let startRadius = lastRadius
        let steps = max(1, min(64, Int((simd_length(c - a) + simd_length(b - c)) / 3)))
        var dabs: [(SIMD2<Double>, Double)] = []
        var prev = a
        for i in 1...steps {
            let t = Double(i) / Double(steps), u = 1 - t
            let q = a * (u * u) + c * (2 * u * t) + b * (t * t)
            let radius = startRadius + (target - startRadius) * t
            let spacing = max(0.75, radius * (brush.spacing > 0 ? brush.spacing : k2))
            let d = simd_length(q - prev)
            var along = spacing - residual
            while along <= d {
                dabs.append((prev + (q - prev) * (along / max(d, 1e-9)), radius))
                along += spacing
            }
            residual = d - (along - spacing)
            strokeLength += d
            prev = q
        }
        lastRadius = target; pen = b
        stampBatch(dabs, pressure: pressure)
    }

    func endStroke(at point: SIMD2<Double>? = nil, pressure: Double? = nil, timestamp: TimeInterval? = nil) {
        if let point, let lastRaw, simd_length_squared(point - lastRaw) > 0.25 {
            continueStroke(to: point, pressure: pressure ?? lastStrokePressure, timestamp: timestamp)
        }
        // Catch up to the finger: the stabilizer must not leave the line short of where it was lifted.
        if let last = lastPoint, let m = pen, let raw = lastRaw, simd_length(raw - m) > 0.5 {
            let direction = simd_normalize(raw - m)
            walk(from: m, control: last, to: raw, pressure: lastStrokePressure)
            if brush.taperEnd > 0, lastRadius > 0.6 {
                var dabs: [(SIMD2<Double>, Double)] = []
                var along = 0.0
                while along < brush.taperEnd {
                    let r = max(0.5, lastRadius * (1 - along / brush.taperEnd))
                    dabs.append((raw + direction * along, r))
                    along += max(0.75, r * 0.2)
                }
                stampBatch(dabs, pressure: lastStrokePressure)
            }
        }
        lastPoint = nil; smoothed = nil; pen = nil; lastRaw = nil; lastDab = nil
        revision += 1
    }

    private func radiusFor(_ pressure: Double) -> Double {
        let p = brush.pressureSize ? (0.25 + 0.75 * min(max(pressure, 0), 1)) : 1
        let taper = brush.taperStart > 0 ? min(1, 0.12 + strokeLength / brush.taperStart) : 1
        let thin = 1 - brush.speedThin * min(1, speed / 3000) * 0.8
        return max(0.5, brush.size / 2 * p * taper * thin)
    }

    /// A dab and its mirrored copies (symmetry rulers mirror around the canvas center).
    private func mirrored(_ p: SIMD2<Double>) -> [SIMD2<Double>] {
        let c = SIMD2(Double(width) / 2, Double(height) / 2)
        switch symmetry {
        case .none: return [p]
        case .vertical: return [p, SIMD2(2 * c.x - p.x, p.y)]
        case .horizontal: return [p, SIMD2(p.x, 2 * c.y - p.y)]
        case .quad: return [p, SIMD2(2 * c.x - p.x, p.y), SIMD2(p.x, 2 * c.y - p.y), 2 * c - p]
        case .radial:
            let d = p - c
            return (0..<6).map { k in
                let a = Double(k) * .pi / 3
                return c + SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))
            }
        }
    }

    /// Stamps every dab of a stroke segment in ONE command buffer (dabs stay in order, so overlaps build up right).
    private func stampBatch(_ input: [(SIMD2<Double>, Double)], pressure: Double) {
        guard !input.isEmpty, let l = activeLayer else { return }
        if strokeMode != .paint { smudgeBatch(input, layer: l); return }
        guard let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return }
        let dabs = input.flatMap { d in mirrored(d.0).map { ($0, d.1) } }
        let kind = brush.kind
        let flow: Double
        switch kind {
        case .airbrush: flow = 0.08
        case .glow: flow = 0.1
        case .watercolor: flow = 0.12
        case .marker: flow = 0.35
        case .charcoal: flow = 0.6
        default: flow = 1
        }
        let pOpacity = brush.pressureOpacity ? (0.2 + 0.8 * min(max(pressure, 0), 1)) : 1
        let color = SIMD4<Float>(0, 0, 0, Float(flow * pOpacity))
        let erase = erasing || kind == .eraser
        let texKind: Float
        switch kind {
        case .pencil: texKind = 1
        case .airbrush: texKind = 2
        case .spray: texKind = 3
        case .flat: texKind = 4
        case .glow: texKind = 5
        case .watercolor: texKind = 6
        case .screentone: texKind = 7
        case .charcoal: texKind = 8
        default: texKind = 0
        }
        let hard = kind == .ink ? 0.95 : (kind == .pencil ? 0.6 : brush.hardness)
        enc.setComputePipelineState(stampPSO)
        enc.setTexture(wet, index: 0)
        let tw = stampPSO.threadExecutionWidth, th = max(1, stampPSO.maxTotalThreadsPerThreadgroup / tw)
        var box = (x0: width, y0: height, x1: 0, y1: 0)
        for (center, r0) in dabs {
            let r = brush.sizeJitter > 0 ? max(0.5, r0 * (1 - brush.sizeJitter * Double.random(in: 0...1))) : r0
            var p = center
            if brush.scatter > 0 {
                p += SIMD2(Double.random(in: -1...1), Double.random(in: -1...1)) * (r0 * brush.scatter)
            }
            let x0 = max(0, Int(p.x - r - 1)), y0 = max(0, Int(p.y - r - 1))
            let x1 = min(width, Int(p.x + r + 2)), y1 = min(height, Int(p.y + r + 2))
            guard x1 > x0, y1 > y0 else { continue }
            box = (min(box.x0, x0), min(box.y0, y0), max(box.x1, x1), max(box.y1, y1))
            var params = DabParams(color: color, dab: SIMD4(Float(p.x), Float(p.y), Float(r), Float(hard)),
                                   extra: SIMD4(0, 0, texKind, Float.random(in: 0...100)),
                                   region: SIMD4(UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0)))
            enc.setBytes(&params, length: MemoryLayout<DabParams>.stride, index: 0)
            enc.dispatchThreadgroups(MTLSize(width: (x1 - x0 + tw - 1) / tw, height: (y1 - y0 + th - 1) / th, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            // Each dab reads what the previous one wrote.
            enc.memoryBarrier(scope: .textures)
        }
        if box.x1 > box.x0, box.y1 > box.y0 {
            var c = brush.color.simd
            c.w = Float(brush.opacity)
            var merge = MergeParams(color: c, flags: SIMD4(erase ? 1 : 0, l.alphaLock && !erase ? 1 : 0, 0, 0),
                                    region: SIMD4(UInt32(box.x0), UInt32(box.y0), UInt32(box.x1 - box.x0), UInt32(box.y1 - box.y0)))
            let mw = mergePSO.threadExecutionWidth, mh = max(1, mergePSO.maxTotalThreadsPerThreadgroup / mw)
            enc.setComputePipelineState(mergePSO)
            enc.setTexture(l.texture, index: 0); enc.setTexture(strokeBase, index: 1)
            enc.setTexture(wet, index: 2); enc.setTexture(selection, index: 3)
            enc.setBytes(&merge, length: MemoryLayout<MergeParams>.stride, index: 0)
            enc.dispatchThreadgroups(MTLSize(width: (box.x1 - box.x0 + mw - 1) / mw, height: (box.y1 - box.y0 + mh - 1) / mh, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: mw, height: mh, depth: 1))
        }
        enc.endEncoding()
        cb.commit()
    }

    /// Smudge and blur read their own previous result, so each dab first copies the box it can sample from.
    private func smudgeBatch(_ dabs: [(SIMD2<Double>, Double)], layer l: DrawLayer) {
        if strokeMode == .smudge { carryBatch(dabs, layer: l); return }
        guard let snapshot = smudgeSnapshot, let cb = queue.makeCommandBuffer() else { return }
        let tw = smudgePSO.threadExecutionWidth, th = max(1, smudgePSO.maxTotalThreadsPerThreadgroup / tw)
        for (p, r) in dabs {
            let x0 = max(0, Int(p.x - r - 2)), y0 = max(0, Int(p.y - r - 2))
            let x1 = min(width, Int(p.x + r + 3)), y1 = min(height, Int(p.y + r + 3))
            let pull = p - (lastDab ?? p)
            lastDab = p
            guard x1 > x0, y1 > y0, let blit = cb.makeBlitCommandEncoder() else { continue }
            let margin = Int(r * 0.25 + simd_length(pull)) + 4
            let cx = max(0, x0 - margin), cy = max(0, y0 - margin)
            let size = MTLSize(width: min(width, x1 + margin) - cx, height: min(height, y1 + margin) - cy, depth: 1)
            let origin = MTLOrigin(x: cx, y: cy, z: 0)
            blit.copy(from: l.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin, sourceSize: size,
                      to: snapshot, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
            blit.endEncoding()
            guard let enc = cb.makeComputeCommandEncoder() else { continue }
            var params = DabParams(color: SIMD4(0, 0, 0, Float(brush.opacity)), dab: SIMD4(Float(p.x), Float(p.y), Float(r), Float(brush.hardness)),
                                   extra: SIMD4(Float(pull.x), Float(pull.y), strokeMode == .blur ? 1 : 0, 0),
                                   region: SIMD4(UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0)))
            enc.setComputePipelineState(smudgePSO)
            enc.setTexture(l.texture, index: 0); enc.setTexture(snapshot, index: 1); enc.setTexture(selection, index: 2)
            enc.setBytes(&params, length: MemoryLayout<DabParams>.stride, index: 0)
            enc.dispatchThreadgroups(MTLSize(width: (x1 - x0 + tw - 1) / tw, height: (y1 - y0 + th - 1) / th, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            enc.endEncoding()
        }
        cb.commit()
    }

    /// Smudge: the tip picks up paint and carries it along the stroke, like a finger through wet paint.
    private func carryBatch(_ dabs: [(SIMD2<Double>, Double)], layer l: DrawLayer) {
        guard !dabs.isEmpty, brush.opacity > 0, var current = smudgeTip, var spare = spareTip,
              let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setTexture(l.texture, index: 0)
        enc.setTexture(selection, index: 2)
        func run(_ pipeline: MTLComputePipelineState, _ w: Int, _ h: Int) {
            let tw = pipeline.threadExecutionWidth, th = min(8, max(1, pipeline.maxTotalThreadsPerThreadgroup / tw))
            enc.setComputePipelineState(pipeline)
            enc.dispatchThreadgroups(MTLSize(width: (w + tw - 1) / tw, height: (h + th - 1) / th, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
            enc.memoryBarrier(scope: .textures)
        }
        for (p, r) in dabs {
            let x0 = max(0, Int(p.x - r - 1)), y0 = max(0, Int(p.y - r - 1))
            let x1 = min(width, Int(p.x + r + 2)), y1 = min(height, Int(p.y + r + 2))
            guard x1 > x0, y1 > y0 else { continue }
            if tipFresh { tipRadius = min(127, max(1, Int(ceil(r)))) }
            let side = 2 * (tipRadius + 1)
            var params = DabParams(color: SIMD4(0, 0, 0, Float(min(1, brush.opacity))),
                                   dab: SIMD4(Float(p.x), Float(p.y), Float(r), Float(brush.hardness)),
                                   extra: SIMD4(tipFresh ? 1 : 0, Float(side), Float(tipRadius), 0),
                                   region: SIMD4(UInt32(x0), UInt32(y0), UInt32(x1 - x0), UInt32(y1 - y0)))
            enc.setBytes(&params, length: MemoryLayout<DabParams>.stride, index: 0)
            enc.setTexture(current, index: 1)
            let pickup = tipFresh || brush.opacity < 1
            if pickup {
                enc.setTexture(spare, index: 3)
                run(pickupPSO, side, side)
            }
            if !tipFresh { run(carryPSO, x1 - x0, y1 - y0) }
            if pickup { swap(&current, &spare) }
            tipFresh = false
        }
        enc.endEncoding()
        cb.commit()
        smudgeTip = current
        spareTip = spare
    }

    // MARK: Composite

    private func composite(_ l: DrawLayer, onto target: MTLTexture, clipBase: MTLTexture, cb: MTLCommandBuffer) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        var p = LayerCompositeParams(info: SIMD4(Float(l.opacity), l.clipping ? 1 : 0, 0, 0), mode: SIMD4(l.blend.shaderIndex, 0, 0, 0))
        enc.setComputePipelineState(compositePSO)
        enc.setTexture(target, index: 0)
        enc.setTexture(l.texture, index: 1)
        enc.setTexture(clipBase, index: 2)
        enc.setBytes(&p, length: MemoryLayout<LayerCompositeParams>.stride, index: 0)
        dispatch(enc, compositePSO)
        enc.endEncoding()
    }

    func dispatch(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState) {
        let tw = pso.threadExecutionWidth, th = max(1, pso.maxTotalThreadsPerThreadgroup / tw)
        enc.dispatchThreadgroups(MTLSize(width: (width + tw - 1) / tw, height: (height + th - 1) / th, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    /// Flattens visible layers into `canvas` (transparent background).
    func encodeComposite(_ cb: MTLCommandBuffer, includeOnion: Bool = true) {
        if animating { encodeAnimationComposite(cb, includeOnion: includeOnion); return }
        if let enc = cb.makeComputeCommandEncoder() {
            var clear = SIMD4<Float>(0, 0, 0, 0)
            enc.setComputePipelineState(fillPSO)
            enc.setTexture(canvas, index: 0)
            enc.setBytes(&clear, length: 16, index: 0)
            dispatch(enc, fillPSO)
            enc.endEncoding()
        }
        // layers[0] is the bottom layer. Clipping layers clip to the nearest non-clipping layer below.
        var base: MTLTexture = canvas
        for l in layers where l.visible {
            if !l.clipping { base = l.texture }
            composite(l, onto: canvas, clipBase: base, cb: cb)
        }
    }

    // MARK: Selection

    /// Combines a new selection mask with the current one (Replace / Add / Subtract).
    private func applySelection(_ m: [UInt8]) {
        pushSelectionUndo()
        var out = m
        if hasSelection, selectionMode != .replace {
            let cur = selectionBytes()
            for i in out.indices {
                switch selectionMode {
                case .add: out[i] = max(cur[i], m[i])
                case .subtract: out[i] = min(cur[i], 255 - m[i])
                case .intersect: out[i] = min(cur[i], m[i])
                case .replace: break
                }
            }
        }
        // Strokes still on the GPU read the selection, so they must finish before it changes.
        finishQueuedPainting()
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: out, bytesPerRow: width)
        hasSelection = out.contains { $0 > 0 }
        if !hasSelection { clearSelection() }
        revision += 1
    }

    /// A box constrains additions and especially subtractions to the intended
    /// part. The result is an undoable selection, never a pixel edit.
    func selectPart(_ a: SIMD2<Double>, _ b: SIMD2<Double>) {
        guard let window = PartSelectionWindow(a, b, width: width, height: height),
              let layer = activeLayer else { return }
        cancelSubjectSelection()
        selectionMessage = nil
        let mode = selectionMode, sample = sampleSource
        guard mode != .subtract && mode != .intersect || hasSelection else {
            selectionMessage = "Select artwork before subtracting or intersecting."
            return
        }
        guard let image = cgImage(samplePixels()) else { return }
        let generation = selectionGeneration, expected = revision, id = layer.id
        isSelectingSubject = true
        selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = try? window.predict(image)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.selectionGeneration == generation else { return }
                self.isSelectingSubject = false
                self.selectionTask = nil
                guard self.revision == expected, self.activeLayer?.id == id,
                      self.selectionMode == mode, self.sampleSource == sample else { return }
                guard let result else {
                    self.selectionMessage = "No part selected. Center a tighter box on the detail or try Lasso."
                    return
                }
                self.applySelection(result)
            }
        }
    }

    /// Rectangle or ellipse selection from two canvas corners.
    func selectShape(_ a: SIMD2<Double>, _ b: SIMD2<Double>, ellipse: Bool) {
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        guard r.width > 1, r.height > 1 else { return }
        var mask = [UInt8](repeating: 0, count: width * height)
        mask.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            if ellipse { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
        }
        applySelection(mask)
    }

    /// Pixels the wand / fill read: the merged visible picture, or just the active layer.
    func samplePixels() -> [UInt8] {
        if sampleSource == .layer, let l = activeLayer { return bytes(of: l) }
        guard let cb = queue.makeCommandBuffer() else { return activeLayer.map(bytes) ?? [] }
        encodeComposite(cb)
        cb.commit(); cb.waitUntilCompleted()
        var b = [UInt8](repeating: 0, count: width * height * 4)
        canvas.getBytes(&b, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return b
    }

    func clearSelection(recordUndo: Bool = false) {
        if recordUndo && hasSelection { pushSelectionUndo() }
        // Strokes still on the GPU read the selection, so they must finish before it changes.
        finishQueuedPainting()
        let rows = max(1, min(height, 1_048_576 / width))
        let full = [UInt8](repeating: 255, count: width * rows)
        for y in stride(from: 0, to: height, by: rows) {
            selection.replace(region: MTLRegionMake2D(0, y, width, min(rows, height-y)), mipmapLevel: 0,
                              withBytes: full, bytesPerRow: width)
        }
        hasSelection = false
        revision += 1
    }

    /// Lasso selection from canvas-space points (antialiased).
    private func lassoMask(_ pts: [SIMD2<Double>]) -> [UInt8] {
        guard pts.count >= 3, pts.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return [UInt8](repeating: 0, count: width * height) }
        var mask = [UInt8](repeating: 0, count: width * height)
        mask.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            // Flip so canvas y-down matches.
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: pts[0].x, y: pts[0].y))
            for p in pts.dropFirst() { ctx.addLine(to: CGPoint(x: p.x, y: p.y)) }
            ctx.closePath(); ctx.fillPath()
        }
        return mask
    }

    func selectLasso(_ pts: [SIMD2<Double>]) {
        guard pts.count >= 3 else { return }
        applySelection(lassoMask(pts))
    }

    /// Lasso fill paints the closed polygon without replacing the user's selection.
    func fillLasso(_ pts: [SIMD2<Double>], color: RGBA, opacity: Double) {
        guard pts.count >= 3, let layer = activeLayer else { return }
        let mask = lassoMask(pts), selected = hasSelection ? selectionBytes() : [UInt8](repeating: 255, count: width * height)
        var pixels = bytes(of: layer)
        pushUndo(layer)
        let strength = min(1, max(0, opacity * color.a))
        for i in mask.indices {
            let coverage = Double(mask[i]) / 255 * Double(selected[i]) / 255 * strength
            guard coverage > 0 else { continue }
            let at = i * 4, oldAlpha = Double(pixels[at + 3]) / 255
            let newAlpha = layer.alphaLock ? oldAlpha : coverage + oldAlpha * (1 - coverage)
            let paintAlpha = layer.alphaLock ? coverage * oldAlpha : coverage
            for (c, value) in [color.r, color.g, color.b].enumerated() {
                let channel = value * paintAlpha + Double(pixels[at + c]) / 255 * (1 - coverage)
                pixels[at + c] = UInt8(min(255, max(0, (channel * 255).rounded())))
            }
            pixels[at + 3] = UInt8(min(255, max(0, (newAlpha * 255).rounded())))
        }
        setBytes(pixels, of: layer); revision += 1
    }

    /// Magic wand: contiguous pixels within `tolerance` of the tapped color, read from all layers or just this one
    /// (the old version only read the active layer, so on an empty layer it selected everything).
    func selectWand(at p: SIMD2<Double>, tolerance: Double, contiguous: Bool = true, gapClose: Int = 0) {
        let px = samplePixels()
        guard px.count == width * height * 4 else { return }
        var mask = contiguous ? Self.floodMask(px, width, height, Int(p.x), Int(p.y), tolerance, gapClose: gapClose)
                              : Self.colorRange(px, width, height, Int(p.x), Int(p.y), tolerance)
        Self.soften(&mask, width, height)
        applySelection(mask)
    }

    /// Every pixel of a similar color anywhere (wand with Contiguous off / Select Color Range).
    static func colorRange(_ px: [UInt8], _ w: Int, _ h: Int, _ x: Int, _ y: Int, _ tolerance: Double) -> [UInt8] {
        var m = [UInt8](repeating: 0, count: w * h)
        guard x >= 0, y >= 0, x < w, y < h else { return m }
        let s = (y * w + x) * 4
        let t = (Int(px[s]), Int(px[s + 1]), Int(px[s + 2]), Int(px[s + 3]))
        let tol = Int(tolerance * 255)
        for i in 0..<(w * h) {
            let o = i * 4
            let d = max(abs(Int(px[o]) - t.0), abs(Int(px[o + 1]) - t.1), abs(Int(px[o + 2]) - t.2), abs(Int(px[o + 3]) - t.3))
            if d <= tol { m[i] = 255 }
        }
        return m
    }

    // MARK: Quick Select (Photoshop style: brush over a part, the selection grows to its edges)

    private var quickSeeds: [SIMD2<Double>] = []
    private var quickPixels: [UInt8] = []
    private var quickBase: [UInt8] = []
    private var quickBefore: [UInt8]?
    var quickTolerance = 0.18

    private var quickReach = 120
    private var quickRadius = 10.0

    /// `reach` limits how far one touch can spread, so a touch on a part never leaks over the whole picture.
    func beginQuickSelect(at p: SIMD2<Double>, subtract: Bool, reach: Double = 120, radius: Double = 10) {
        quickReach = max(24, Int(reach))
        quickRadius = max(1, radius)
        quickBefore = hasSelection ? selectionBytes() : nil
        record(UndoState(layer: nil, selection: quickBefore))
        // Removing should not flood a same-colour shirt or hair mass when the
        // editor is just trimming a fingertip. It needs no image readback.
        quickPixels = subtract ? [] : samplePixels()
        quickBase = quickBefore ?? [UInt8](repeating: 0, count: width * height)
        quickSeeds = []
        quickSubtract = subtract
        continueQuickSelect(to: p)
    }

    private var quickSubtract = false

    /// Each new seed floods its region (bounded by line art and color changes) into the selection.
    func continueQuickSelect(to p: SIMD2<Double>) {
        guard quickBase.count == width * height, quickSubtract || quickPixels.count == width * height * 4 else { return }
        let previous = quickSeeds.last ?? p
        let x = Int(p.x), y = Int(p.y)
        guard x >= 0, y >= 0, x < width, y < height else { return }
        quickSeeds.append(p)
        // Region growing assists the brush. The swept disk remains authoritative over ink edges.
        if !quickSubtract && quickBase[y * width + x] <= 200 {
            Self.floodRegion(quickPixels, width, height, seeds: [(x, y)], tolerance: quickTolerance, reach: quickReach) { i in
                quickBase[i] = 255
            }
        }
        let steps = max(1, Int(ceil(simd_length(p - previous) / max(1, quickRadius * 0.4))))
        for k in 0...steps {
            let q = previous + (p - previous) * (Double(k) / Double(steps))
            let x0 = max(0, Int(q.x - quickRadius)), x1 = min(width - 1, Int(q.x + quickRadius))
            let y0 = max(0, Int(q.y - quickRadius)), y1 = min(height - 1, Int(q.y + quickRadius))
            guard x0 <= x1, y0 <= y1 else { continue }
            for yy in y0...y1 { for xx in x0...x1 {
                if hypot(Double(xx) + 0.5 - q.x, Double(yy) + 0.5 - q.y) <= quickRadius {
                    quickBase[yy * width + xx] = quickSubtract ? 0 : 255
                }
            } }
        }
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: quickBase, bytesPerRow: width)
        hasSelection = true
        revision += 1
    }

    /// Spreads from the seeds through similar colors, inside a box `reach` px around them. Stops at line art and color edges.
    /// Colors under the seeds set the target; more varied seeds widen the tolerance (shaded or striped parts).
    static func floodRegion(_ px: [UInt8], _ w: Int, _ h: Int, seeds: [(Int, Int)], tolerance: Double, reach: Int, visit: (Int) -> Void) {
        let valid = seeds.filter { $0.0 >= 0 && $0.1 >= 0 && $0.0 < w && $0.1 < h }
        guard !valid.isEmpty else { return }
        var sum = (0, 0, 0, 0)
        for (x, y) in valid {
            let o = (y * w + x) * 4
            sum.0 += Int(px[o]); sum.1 += Int(px[o + 1]); sum.2 += Int(px[o + 2]); sum.3 += Int(px[o + 3])
        }
        let n = valid.count
        let target = (sum.0 / n, sum.1 / n, sum.2 / n, sum.3 / n)
        func distance(_ o: Int) -> Int {
            abs(Int(px[o]) - target.0) + abs(Int(px[o + 1]) - target.1) + abs(Int(px[o + 2]) - target.2) + abs(Int(px[o + 3]) - target.3)
        }
        var spread = 0
        for (x, y) in valid { spread = max(spread, distance((y * w + x) * 4)) }
        let limit = Int(tolerance * 765) + min(150, spread)
        let x0 = max(0, valid.map(\.0).min()! - reach), x1 = min(w - 1, valid.map(\.0).max()! + reach)
        let y0 = max(0, valid.map(\.1).min()! - reach), y1 = min(h - 1, valid.map(\.1).max()! + reach)
        // A brush flood is local. Allocating an entire 4K-image bitmap on every touch sample
        // made quick selection stall even when the brush only touched a tiny finger or eye.
        let regionWidth = x1 - x0 + 1
        var seen = [Bool](repeating: false, count: regionWidth * (y1 - y0 + 1))
        var stack: [Int] = []
        func enqueue(_ x: Int, _ y: Int) {
            let local = (y - y0) * regionWidth + x - x0
            guard !seen[local] else { return }
            seen[local] = true
            stack.append(y * w + x)
        }
        for (x, y) in valid { enqueue(x, y) }
        while let i = stack.popLast() {
            if distance(i * 4) > limit { continue }
            visit(i)
            let x = i % w, y = i / w
            if x > x0 { enqueue(x - 1, y) }
            if x < x1 { enqueue(x + 1, y) }
            if y > y0 { enqueue(x, y - 1) }
            if y < y1 { enqueue(x, y + 1) }
        }
    }

    func cancelQuickSelect() {
        guard !quickBase.isEmpty else { return }
        restoreSelection(quickBefore); clearQuickStroke()
        if undoStack.last?.layer == nil { _ = undoStack.popLast() }
        canUndo = !undoStack.isEmpty; revision += 1
    }

    private func clearQuickStroke() {
        quickBase = []
        quickPixels = []
        quickBefore = nil
        quickSeeds = []
    }

    func endQuickSelect() {
        guard !quickBase.isEmpty else { return }
        if quickBase.contains(where: { $0 > 0 }) {
            // Filter only pixels changed by this gesture. Refiltering the previous
            // selection on each lift gradually destroyed unrelated fine lines.
            var show = quickBase
            Self.soften(&show, width, height)
            for i in show.indices {
                let old = quickBefore?[i] ?? 0
                if quickBase[i] == old { show[i] = old }
                else { show[i] = quickSubtract ? min(old, show[i]) : max(old, show[i]) }
            }
            restoreSelection(show)
        } else { clearSelection() }
        clearQuickStroke()
        revision += 1
    }

    // MARK: Selection refine (Select and Mask)

    /// Feather (blur), shift edge (grow + / shrink -), smooth (rounds jaggies) on the current selection.
    func refineSelection(feather: Int, shift: Int, smooth: Int) {
        guard hasSelection else { return }
        pushSelectionUndo()
        var m = selectionBytes()
        if shift > 0 { Self.grow(&m, width, height, shift) }
        if shift < 0 {
            var inv = m.map { 255 - $0 }
            Self.grow(&inv, width, height, -shift)
            m = inv.map { 255 - $0 }
        }
        for _ in 0..<max(0, smooth) {
            Self.soften(&m, width, height)
            for i in m.indices { m[i] = m[i] > 127 ? 255 : 0 }
        }
        for _ in 0..<max(0, feather) { Self.soften(&m, width, height) }
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: m, bytesPerRow: width)
        revision += 1
    }

    /// Delete everything outside the selection on the active layer (remove background).
    func deleteOutsideSelection() {
        guard hasSelection else { return }
        guard let l = activeLayer else { return }
        pushUndo(l)
        var pixels = bytes(of: l)
        let mask = selectionBytes()
        for i in 0..<(width * height) {
            for c in 0..<4 { pixels[i * 4 + c] = UInt8(UInt16(pixels[i * 4 + c]) * UInt16(mask[i]) / 255) }
        }
        setBytes(pixels, of: l); revision += 1
    }

    // MARK: Eraser Bucket (fill remove)

    /// Clears the tapped area of the active layer in one tap (ibis Paint's Eraser Bucket).
    func eraseFill(at p: SIMD2<Double>, tolerance: Double, gapClose: Int) {
        guard let l = activeLayer else { return }
        pushUndo(l)
        var px = bytes(of: l)
        let ref = samplePixels()
        var mask = Self.floodMask(ref.count == px.count ? ref : px, width, height, Int(p.x), Int(p.y), tolerance, gapClose: gapClose)
        Self.grow(&mask, width, height, fillExpand)
        Self.soften(&mask, width, height)
        let sel = selectionBytes()
        for i in 0..<(width * height) {
            let a = UInt16(mask[i]) * UInt16(sel[i]) / 255
            guard a > 0 else { continue }
            let keep = UInt16(255 - a)
            for c in 0..<4 { px[i * 4 + c] = UInt8(UInt16(px[i * 4 + c]) * keep / 255) }
        }
        setBytes(px, of: l)
        revision += 1
    }

    /// One-pixel box blur on a mask: anti-aliased selection / fill edges.
    static func soften(_ m: inout [UInt8], _ w: Int, _ h: Int) {
        let src = m
        for y in 1..<max(1, h - 1) { for x in 1..<max(1, w - 1) {
            let i = y * w + x
            let s = Int(src[i]) * 4 + Int(src[i - 1]) + Int(src[i + 1]) + Int(src[i - w]) + Int(src[i + w])
            m[i] = UInt8(s / 8)
        } }
    }

    /// Grows a mask by `r` px (fill expansion under line art).
    static func grow(_ m: inout [UInt8], _ w: Int, _ h: Int, _ r: Int) {
        guard r > 0 else { return }
        let src = m
        for y in 0..<h { for x in 0..<w where src[y * w + x] > 127 {
            for dy in -r...r { for dx in -r...r where dx * dx + dy * dy <= r * r {
                let nx = x + dx, ny = y + dy
                if nx >= 0, ny >= 0, nx < w, ny < h { m[ny * w + nx] = 255 }
            } }
        } }
    }

    func invertSelection() {
        pushSelectionUndo()
        let s = selectionBytes().map { 255 - $0 }
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: s, bytesPerRow: width)
        hasSelection = true
        revision += 1
    }

    /// Selects everything the active layer covers (select by opacity).
    func selectOpaque() {
        guard let l = activeLayer else { return }
        pushSelectionUndo()
        let px = bytes(of: l)
        var m = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) { m[i] = px[i * 4 + 3] }
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: m, bytesPerRow: width)
        hasSelection = true
        revision += 1
    }

    private var clipboard: [UInt8]?

    /// Copies the selected part of the active layer.
    func copySelection() {
        guard let l = activeLayer else { return }
        let px = bytes(of: l), sel = selectionBytes()
        var out = [UInt8](repeating: 0, count: px.count)
        for i in 0..<(width * height) {
            let m = UInt16(sel[i])
            for c in 0..<4 { out[i * 4 + c] = UInt8(UInt16(px[i * 4 + c]) * m / 255) }
        }
        clipboard = out
    }

    func deleteSelection() {
        // With no selection the paint mask is all-white. Treating that as an
        // explicit selection here would erase the entire layer.
        guard hasSelection, !isSelectingSubject, let l = activeLayer else { return }
        pushUndo(l)
        var px = bytes(of: l)
        let sel = selectionBytes()
        for i in 0..<(width * height) {
            let keep = UInt16(255 - sel[i])
            for c in 0..<4 { px[i * 4 + c] = UInt8(UInt16(px[i * 4 + c]) * keep / 255) }
        }
        setBytes(px, of: l)
        revision += 1
    }

    func cutSelection() {
        guard hasSelection, !isSelectingSubject else { return }
        copySelection()
        deleteSelection()
    }

    var hasClipboard: Bool { clipboard != nil }

    /// Pastes the clipboard as a new layer, in place.
    func paste() {
        guard let c = clipboard else { return }
        guard addLayer(name: "Pasted", bytes: c, recordHistory: true) != nil else { return }
        clearSelection()
    }

    /// Moves/scales/rotates the active layer's selected pixels (or the whole layer) around `pivot`.
    func transformActive(translate: SIMD2<Double>, scale: Double, rotation: Double, pivot: SIMD2<Double>) {
        guard translate.x.isFinite, translate.y.isFinite, scale.isFinite, scale > 0, rotation.isFinite,
              pivot.x.isFinite, pivot.y.isFinite, let l = activeLayer else { return }
        let original = bytes(of: l)
        let mask = hasSelection ? selectionBytes() : nil
        var moving = original
        var out = [UInt8](repeating: 0, count: width * height * 4)
        if let mask {
            for i in 0..<(width * height) { for c in 0..<4 {
                moving[i * 4 + c] = UInt8(UInt16(original[i * 4 + c]) * UInt16(mask[i]) / 255)
                out[i * 4 + c] = original[i * 4 + c] - moving[i * 4 + c]
            } }
        }
        guard let src = cgImage(moving) else { return }
        pushUndo(l)
        func place(_ context: CGContext, image: CGImage) {
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
            context.translateBy(x: CGFloat(pivot.x + translate.x), y: CGFloat(pivot.y + translate.y))
            context.rotate(by: CGFloat(rotation)); context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.translateBy(x: CGFloat(-pivot.x), y: CGFloat(-pivot.y))
            context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        out.withUnsafeMutableBytes { buf in
            guard let context = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            place(context, image: src)
        }
        setBytes(out, of: l)
        if let mask, let provider = CGDataProvider(data: Data(mask) as CFData),
           let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            var movedMask = [UInt8](repeating: 0, count: width * height)
            movedMask.withUnsafeMutableBytes { buf in
                guard let context = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                place(context, image: image)
            }
            restoreSelection(movedMask)
        }
        revision += 1
    }

    // MARK: Fill

    /// Bucket fill on the active layer. Gaps up to `gapClose` px in line art are bridged by growing the boundary first.
    func fill(at p: SIMD2<Double>, tolerance: Double, gapClose: Int = 0) {
        guard let l = activeLayer else { return }
        pushUndo(l)
        var px = bytes(of: l)
        let ref = samplePixels()
        var mask = Self.floodMask(ref.count == px.count ? ref : px, width, height, Int(p.x), Int(p.y), tolerance, gapClose: gapClose)
        Self.grow(&mask, width, height, fillExpand)
        Self.soften(&mask, width, height)
        let sel = selectionBytes()
        let c = brush.color
        for i in 0..<(width * height) {
            mask[i] = UInt8(UInt16(mask[i]) * UInt16(sel[i]) / 255)
            let a = Double(mask[i]) / 255 * c.a
            if a <= 0 { continue }
            for (k, v) in [c.r, c.g, c.b].enumerated() {
                px[i * 4 + k] = UInt8(min(255, v * a * 255 + Double(px[i * 4 + k]) * (1 - a)))
            }
            px[i * 4 + 3] = UInt8(min(255, a * 255 + Double(px[i * 4 + 3]) * (1 - a)))
        }
        setBytes(px, of: l)
        revision += 1
    }

    /// Scanline flood fill returning a 0/255 mask of the region connected to (x, y).
    static func floodMask(_ px: [UInt8], _ w: Int, _ h: Int, _ x: Int, _ y: Int, _ tolerance: Double, gapClose: Int = 0) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: w * h)
        guard x >= 0, y >= 0, x < w, y < h else { return mask }
        let seed = (y * w + x) * 4
        let target = (Int(px[seed]), Int(px[seed + 1]), Int(px[seed + 2]), Int(px[seed + 3]))
        let tol = Int(tolerance * 255)
        var blocked = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            let d = max(abs(Int(px[o]) - target.0), abs(Int(px[o + 1]) - target.1), abs(Int(px[o + 2]) - target.2), abs(Int(px[o + 3]) - target.3))
            blocked[i] = d > tol
        }
        if gapClose > 0 {
            // Dilate boundaries so small gaps in line art don't leak.
            var grown = blocked
            for yy in 0..<h { for xx in 0..<w where blocked[yy * w + xx] {
                for dy in -gapClose...gapClose { for dx in -gapClose...gapClose {
                    let nx = xx + dx, ny = yy + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h { grown[ny * w + nx] = true }
                } }
            } }
            grown[y * w + x] = false
            blocked = grown
        }
        var stack = [(x, y)]
        while let (sx, sy) = stack.popLast() {
            var lx = sx
            while lx > 0, !blocked[sy * w + lx - 1], mask[sy * w + lx - 1] == 0 { lx -= 1 }
            var rx = sx
            while rx < w - 1, !blocked[sy * w + rx + 1], mask[sy * w + rx + 1] == 0 { rx += 1 }
            for xx in lx...rx {
                let i = sy * w + xx
                if blocked[i] || mask[i] != 0 { continue }
                mask[i] = 255
                if sy > 0, !blocked[i - w], mask[i - w] == 0 { stack.append((xx, sy - 1)) }
                if sy < h - 1, !blocked[i + w], mask[i + w] == 0 { stack.append((xx, sy + 1)) }
            }
        }
        if gapClose > 0 {
            // Grow the fill back under the dilated boundary so it meets the line.
            var out = mask
            for yy in 0..<h { for xx in 0..<w where mask[yy * w + xx] == 255 {
                for dy in -gapClose...gapClose { for dx in -gapClose...gapClose {
                    let nx = xx + dx, ny = yy + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h, out[ny * w + nx] == 0 {
                        let o = (ny * w + nx) * 4
                        if Int(px[o + 3]) < 200 { out[ny * w + nx] = 255 }
                    }
                } }
            } }
            return out
        }
        return mask
    }

    // MARK: Layer tools

    func clearActiveLayer() {
        guard let l = activeLayer else { return }
        pushUndo(l)
        setBytes([UInt8](repeating: 0, count: width * height * 4), of: l)
        revision += 1
    }

    /// Flip the active layer (or its selected part when there is a selection).
    func flipActive(horizontal: Bool) {
        guard let l = activeLayer, let src = cgImage(bytes(of: l)) else { return }
        pushUndo(l)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            if horizontal { ctx.translateBy(x: CGFloat(width), y: 0); ctx.scaleBy(x: -1, y: 1) }
            else { ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1) }
            ctx.draw(src, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        setBytes(out, of: l)
        revision += 1
    }

    /// Color adjustments / filters on the active layer (Core Image), baked in one undo step.
    private static let filterContext:CIContext = {
        #if targetEnvironment(simulator)
        return CIContext(options:[.useSoftwareRenderer:true])
        #else
        return CIContext()
        #endif
    }()
    private let filterQueue = DispatchQueue(label: "awi.draw.filter", qos: .userInteractive)
    private var filterBase: (id: UUID, layer: DrawLayer, bytes: [UInt8], mask: [UInt8]?, image: CGImage)?
    private var filterPending: DrawFilter?
    private var filterBusy = false
    private var displayedFilter: (session: UUID, settings: DrawFilter, revision: Int)?
    var isFiltering: Bool { filterBase != nil }
    var canCheckpoint: Bool { !isFiltering && !isFloating && !hasActiveStroke && !isSelectingSubject }
    var isFilterUpdating:Bool { filterBusy || filterPending != nil }

    /// Starts a live filter on the active layer: the canvas updates while the sliders move.
    func beginFilter() {
        guard canCheckpoint, let l = activeLayer else { return }
        let b = bytes(of: l)
        guard let cg = cgImage(b) else { return }
        filterBase = (UUID(), l, b, hasSelection ? selectionBytes() : nil, cg)
    }

    /// Only the newest slider value is rendered, so dragging never queues up work.
    func updateFilter(_ f: DrawFilter) {
        guard filterBase != nil else { return }
        filterPending = f
        if !filterBusy { renderNextFilter() }
    }

    private func renderNextFilter() {
        guard let f = filterPending, let base = filterBase else { filterBusy = false; return }
        filterPending = nil; filterBusy = true
        let w = width, h = height
        filterQueue.async { [weak self] in
            let out = Self.filtered(base.image, base.bytes, mask: base.mask, f, w, h)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.filterBase?.id == base.id, self.filterPending == nil {
                    self.setBytes(out, of: base.layer)
                    self.revision += 1
                    self.displayedFilter = (base.id, f, self.revision)
                }
                self.renderNextFilter()
            }
        }
    }

    func commitFilter(_ f: DrawFilter) {
        guard let base = filterBase else { return }
        filterPending = nil
        // When the requested revision is already on the layer there is no
        // reason to synchronously render a second full canvas on the UI thread.
        // Invalidate the session before any stale callback can publish.
        record(UndoState(layer: base.layer.id, bytes: base.bytes, selection: base.mask))
        let preview = displayedFilter
        displayedFilter = nil
        filterBase = nil
        if preview?.session != base.id || preview?.settings != f || preview?.revision != revision {
            filterQueue.sync {}
            setBytes(Self.filtered(base.image, base.bytes, mask: base.mask, f, width, height), of: base.layer)
        }
        revision += 1
    }

    func cancelFilter() {
        guard let base = filterBase else { return }
        filterPending = nil
        displayedFilter = nil
        filterBase = nil
        setBytes(base.bytes, of: base.layer)
        revision += 1
    }

    private static func filtered(_ cg: CGImage, _ original: [UInt8], mask: [UInt8]?, _ f: DrawFilter, _ w: Int, _ h: Int) -> [UInt8] {
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        var img = CIImage(cgImage: cg)
        img = img.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: f.brightness, kCIInputContrastKey: f.contrast, kCIInputSaturationKey: f.saturation])
        if abs(f.hue) > 0.001 { img = img.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: f.hue]) }
        if f.blur > 0.1 { img = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: f.blur]).cropped(to: extent) }
        if f.sharpen > 0.01 { img = img.applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: f.sharpen]).cropped(to: extent) }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        filterContext.render(img, toBitmap: &out, rowBytes: w * 4, bounds: extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        if let mask {
            // A selection limits the filter.
            for i in 0..<(w * h) where mask[i] < 255 {
                let m = Int(mask[i])
                for c in 0..<4 { out[i * 4 + c] = UInt8((Int(out[i * 4 + c]) * m + Int(original[i * 4 + c]) * (255 - m)) / 255) }
            }
        }
        return out
    }

    func adjustActive(brightness: Double = 0, contrast: Double = 1, saturation: Double = 1, hue: Double = 0, blur: Double = 0) {
        guard let l = activeLayer, let cg = cgImage(bytes(of: l)) else { return }
        pushUndo(l)
        var img = CIImage(cgImage: cg)
        img = img.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation])
        if abs(hue) > 0.001 { img = img.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue]) }
        if blur > 0.1 { img = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur]).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)) }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        CIContext().render(img, toBitmap: &out, rowBytes: width * 4, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        setBytes(out, of: l)
        revision += 1
    }

    /// Extract Line Drawing (ibis Paint): dark lines stay, light paper turns transparent, so a photo or scan becomes
    /// line art to color under.
    func extractLines(threshold: Double = 0.75) {
        guard let l = activeLayer else { return }
        pushUndo(l)
        var px = bytes(of: l)
        for i in 0..<(width * height) {
            let o = i * 4
            let a = Double(px[o + 3]) / 255
            guard a > 0 else { continue }
            let lum = (0.299 * Double(px[o]) + 0.587 * Double(px[o + 1]) + 0.114 * Double(px[o + 2])) / 255 / a
            let ink = min(1, max(0, (threshold - lum) / max(0.05, threshold))) * a
            let v = UInt8(ink * 255)
            px[o] = 0; px[o + 1] = 0; px[o + 2] = 0; px[o + 3] = v
        }
        setBytes(px, of: l)
        revision += 1
    }

    /// Small preview of a layer for the layer panel.
    func thumbnail(of layer: DrawLayer, side: Int = 64) async -> UIImage? {
        let scale = Double(side) / Double(max(width, height))
        let w = max(1, Int(Double(width) * scale)), h = max(1, Int(Double(height) * scale))
        guard let thumbnailPSO, let output = Self.makeTexture(device, w, h, .rgba8Unorm),
              let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(thumbnailPSO)
        encoder.setTexture(layer.texture, index: 0)
        encoder.setTexture(output, index: 1)
        let groupWidth = thumbnailPSO.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: w, height: h, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: groupWidth, height: 1, depth: 1))
        encoder.endEncoding()
        // Painting uses this same queue. Read just the thumbnail once its GPU work completes.
        return await withCheckedContinuation { continuation in
            buffer.addCompletedHandler { [self] completed in
                guard completed.status == .completed else { continuation.resume(returning: nil); return }
                var bytes = [UInt8](repeating: 0, count: w * h * 4)
                output.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                continuation.resume(returning: cgImage(bytes, width: w, height: h).map { UIImage(cgImage: $0) })
            }
            buffer.commit()
        }
    }

    func renameActive(_ name: String) {
        guard let l = activeLayer, !name.isEmpty else { return }
        l.name = name
        revision += 1
    }

    // MARK: Frame-by-frame animation (each layer = one frame, bottom layer = frame 1)

    @Published var animating = false
    @Published var onionSkin = true
    @Published var fps = 12.0
    /// Frame shown while playing back (nil = edit mode, shows the active frame).
    var playFrame: Int?

    /// Layers that are frames (everything except the tracing reference).
    var frameLayers: [DrawLayer] { layers.filter { $0.id != referenceLayerID } }

    /// Animation composite: only the current frame, ghosted neighbours (onion skin) and the reference.
    private func encodeAnimationComposite(_ cb: MTLCommandBuffer, includeOnion: Bool) {
        if let enc = cb.makeComputeCommandEncoder() {
            var clear = SIMD4<Float>(0, 0, 0, 0)
            enc.setComputePipelineState(fillPSO)
            enc.setTexture(canvas, index: 0)
            enc.setBytes(&clear, length: 16, index: 0)
            dispatch(enc, fillPSO)
            enc.endEncoding()
        }
        let frames = frameLayers
        guard !frames.isEmpty else { return }
        if let ref = layers.first(where: { $0.id == referenceLayerID }), ref.visible { composite(ref, onto: canvas, clipBase: canvas, cb: cb) }
        let cur: Int = {
            if let p = playFrame { return p % frames.count }
            if let a = activeLayer, let i = frames.firstIndex(where: { $0.id == a.id }) { return i }
            return 0
        }()
        if includeOnion && onionSkin && playFrame == nil {
            for (j, alpha) in [(cur - 1, 0.28), (cur + 1, 0.18)] where frames.indices.contains(j) {
                let f = frames[j], o = f.opacity
                f.opacity = alpha
                composite(f, onto: canvas, clipBase: canvas, cb: cb)
                f.opacity = o
            }
        }
        composite(frames[cur], onto: canvas, clipBase: canvas, cb: cb)
    }

    /// Adds a new empty frame after the current one (optionally a copy of it, to trace small changes).
    func addFrame(copyCurrent: Bool) {
        let src = copyCurrent ? activeLayer.map(bytes) : nil
        addLayer(name: "Frame \(frameLayers.count + 1)", bytes: src, recordHistory: true)
    }

    func stepFrame(_ d: Int) {
        let frames = frameLayers
        guard let a = activeLayer, let i = frames.firstIndex(where: { $0.id == a.id }) else { return }
        let j = (i + d + frames.count) % frames.count
        if let k = layers.firstIndex(where: { $0.id == frames[j].id }) { activeIndex = k; revision += 1 }
    }

    /// Every frame as a full-canvas PNG, in order (for the timeline).
    func framePNGs() -> [Data] {
        frameLayers.compactMap { l in cgImage(bytes(of: l)).flatMap { UIImage(cgImage: $0).pngData() } }
    }

    // MARK: Import / export

    func cgImage(_ b: [UInt8], width: Int? = nil, height: Int? = nil) -> CGImage? {
        let width = width ?? self.width
        let height = height ?? self.height
        guard let provider = CGDataProvider(data: Data(b) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// A traced-over video frame: shown while painting, left out of the saved drawing.
    var referenceLayerID: UUID?
    typealias PartPNG = (name: String, png: Data, rect: CGRect)

    /// Each visible layer (except the tracing reference) cropped to what's painted on it:
    /// (name, PNG, crop rect in canvas px). Empty layers are skipped. Top layer first.
    func partPNGs() -> [PartPNG] {
        layers.reversed().compactMap { partPNG(for: $0.id) }
    }

    func partPNG(for id: UUID) -> PartPNG? {
        guard id != referenceLayerID, let layer = layers.first(where: { $0.id == id && $0.visible }),
              layer.opacity.isFinite, layer.opacity > 0 else { return nil }
        let pixels = bytes(of: layer)
        let opacity = min(1, layer.opacity)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width where Double(pixels[row + x * 4 + 3]) * opacity >= 0.5 {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let cropWidth = maxX - minX + 1, cropHeight = maxY - minY + 1
        var cropped = [UInt8]()
        cropped.reserveCapacity(cropWidth * cropHeight * 4)
        for y in minY...maxY {
            let start = (y * width + minX) * 4
            let row = pixels[start..<(start + cropWidth * 4)]
            if opacity == 1 { cropped.append(contentsOf: row) }
            else { cropped.append(contentsOf: row.lazy.map { UInt8((Double($0) * opacity).rounded()) }) }
        }
        guard let image = cgImage(cropped, width: cropWidth, height: cropHeight),
              let png = UIImage(cgImage: image).pngData() else { return nil }
        return (layer.name, png, CGRect(x: minX, y: minY, width: cropWidth, height: cropHeight))
    }

    /// Vision runs off the drawing/UI thread. Results are applied only to the unchanged selection/layer.
    func selectSubjectAsync(refineEdges: Bool = false) { beginSubjectSelection(brush: false, refineEdges: refineEdges) }

    /// Move disconnected selected islands into aligned, editable layers. All
    /// outputs must be ready before changing the source or recording history.
    func separateSelectedPieces() {
        guard let layer = activeLayer, hasSelection, !isFloating, !isSelectingSubject else { return }
        guard layer.visible, layer.id != referenceLayerID, !animating, !layer.clipping,
              !(layers.indices.contains(activeIndex + 1) && layers[activeIndex + 1].clipping) else {
            selectionMessage = "Use a visible artwork layer outside clipping groups and frame animation."
            return
        }
        let w = width, h = height, pixels = w * h
        // Leave room for source readback, labels, selection, flood stack and one
        // upload. Never allocate the full layer stack on both CPU and GPU.
        let limit = min(32, (128 * 1024 * 1024 / max(pixels, 1) - 10) / 4)
        guard limit >= 2, pixels <= 12_000_000, max(w,h) <= 8192 else {
            selectionMessage = "This canvas is too large to separate safely."
            return
        }
        cancelSubjectSelection()
        let source = bytes(of: layer), mask = selectionBytes(), id = layer.id
        let generation = selectionGeneration, expected = revision, gpu = device
        selectionMessage = nil
        isSelectingSubject = true
        selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let plan = try SelectionPieces.plan(source, mask: mask, width: w, height: h, maxPieces: limit)
                var outputs: [DrawLayer] = []
                for i in 1..<plan.count {
                    guard !Task.isCancelled else { return }
                    guard let texture = Self.makeTexture(gpu, w, h, .rgba8Unorm) else {
                        throw SelectionPieces.Problem.size
                    }
                    let bytes = plan.pixels(for: i, source: source)
                    texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                                    withBytes: bytes, bytesPerRow: w * 4)
                    outputs.append(DrawLayer(name: "Piece \(i)", texture: texture))
                }
                let base = plan.pixels(for: 0, source: source)
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self, outputs] in
                    guard let self, self.selectionGeneration == generation else { return }
                    self.isSelectingSubject = false
                    guard self.revision == expected, let original = self.activeLayer, original.id == id,
                          original.visible, !original.clipping, !self.animating, self.referenceLayerID != id,
                          !(self.layers.indices.contains(self.activeIndex + 1) && self.layers[self.activeIndex + 1].clipping),
                          !self.isFloating, self.hasSelection, self.selectionBytes() == mask else { return }
                    for piece in outputs {
                        piece.name = original.name + " · " + piece.name
                        piece.opacity = original.opacity
                        piece.blend = original.blend
                        piece.alphaLock = original.alphaLock
                    }
                    self.record(UndoState(layer: id, bytes: source, selection: mask,
                                          structure: self.layers, activeIndex: self.activeIndex))
                    self.setBytes(base, of: original)
                    let index = self.activeIndex
                    self.layers.insert(contentsOf: outputs, at: index + 1)
                    self.activeIndex = index + outputs.count
                    self.clearSelection()
                    self.selectionMessage = "\(plan.count) aligned layers. Rename them in Layers."
                }
            } catch {
                guard !Task.isCancelled else { return }
                let message: String
                switch error {
                case SelectionPieces.Problem.noSplit:
                    message = "Select part of the artwork or leave a gap between pieces."
                case SelectionPieces.Problem.tooMany:
                    message = "Too many islands. Select a smaller group of parts."
                default:
                    message = "Couldn’t separate this selection. Artwork unchanged."
                }
                await MainActor.run { [weak self] in
                    guard let self, self.selectionGeneration == generation else { return }
                    self.isSelectingSubject = false
                    self.selectionMessage = message
                }
            }
        }
    }

    func repairInkSelection() { repairSelection(.ink) }
    func repairTextureSelection() { repairSelection(.texture) }
    func repairSmoothSelection() { repairSelection(.smooth) }
    func repairEdgeSelection() { repairSelection(.edge) }

    private func repairSelection(_ mode: RepairMode) {
        guard let layer = activeLayer, hasSelection, !isFloating else {
            selectionMessage = "Select a small gap on the artwork first."
            return
        }
        guard width * height <= 12_000_000, max(width, height) <= 8192 else {
            selectionMessage = "Use a smaller canvas for repair (up to 12 MP)."
            return
        }
        cancelSubjectSelection()
        finishQueuedPainting()
        let mask = selectionBytes()
        let w = width, h = height, layerID = layer.id
        let generation = selectionGeneration, expected = revision
        selectionMessage = nil
        isSelectingSubject = true
        selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            let region = RepairRegion.enclosing(mask, width: w, height: h, mode: mode)
            var result: [UInt8]?
            if let region, !Task.isCancelled {
                let source: [UInt8]? = await MainActor.run { [weak self] in
                    guard let self, self.selectionGeneration == generation, self.revision == expected,
                          let active = self.activeLayer, active.id == layerID, self.width == w, self.height == h else { return nil }
                    var bytes = [UInt8](repeating: 0, count: 4 * region.width * region.height)
                    let rect = MTLRegionMake2D(region.x, region.y, region.width, region.height)
                    active.texture.getBytes(&bytes, bytesPerRow: region.width * 4, from: rect, mipmapLevel: 0)
                    return bytes
                }
                if let source, !Task.isCancelled {
                    let local = region.croppedMask(mask, stride: w)
                    switch mode {
                    case .texture: result = TextureRepair.patch(source, mask: local, width: region.width, height: region.height)
                    case .ink: result = InkRepair.patch(source, mask: local, width: region.width, height: region.height)
                    case .smooth, .edge:
                        result = SmoothRepair.patch(source, mask: local, width: region.width, height: region.height,
                                                    followEdge: mode == .edge)
                    }
                }
            }
            let patch = result
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.selectionGeneration == generation else { return }
                self.isSelectingSubject = false
                guard self.revision == expected, self.activeLayer?.id == layerID,
                      self.hasSelection, !self.isFloating, self.selectionBytes() == mask else { return }
                guard let region, let patch else {
                    switch mode {
                    case .texture: self.selectionMessage = "Select a smaller gap with unselected, opaque texture nearby."
                    case .ink: self.selectionMessage = "Choose a gap up to 128 px across with artwork on both sides."
                    case .smooth: self.selectionMessage = "Select up to 128 × 128 px surrounded by opaque paint on this layer."
                    case .edge: self.selectionMessage = "Select a gap up to 24 × 24 px across one color boundary, surrounded by opaque paint on this layer."
                    }
                    return
                }
                guard let output = Self.makeTexture(self.device, w, h, .rgba8Unorm) else {
                    self.selectionMessage = "Unable to create the repair layer."
                    return
                }
                if region.width != w || region.height != h { self.clearNewTexture(output) }
                output.replace(region: MTLRegionMake2D(region.x, region.y, region.width, region.height),
                               mipmapLevel: 0, withBytes: patch, bytesPerRow: region.width * 4)
                self.record(UndoState(layer: nil, selection: mask, structure: self.layers, activeIndex: self.activeIndex))
                self.insertLayer(output, name: mode.rawValue, at: nil)
                self.clearSelection()
            }
        }
    }

    func cancelSubjectSelection() {
        selectionTask?.cancel(); selectionTask = nil
        selectionGeneration = UUID(); isSelectingSubject = false
    }

    private func beginSubjectSelection(brush: Bool, refineEdges: Bool = false) {
        // Reads the picture you see (or just this layer, with This Layer on).
        guard let layer = activeLayer, let image = cgImage(samplePixels()) else { return }
        cancelSubjectSelection()
        selectionMessage = nil
        let generation = selectionGeneration, expectedRevision = revision
        let layerID = layer.id, width = width, height = height
        let before = selBefore, painted = brush ? selBuf : nil
        isSelectingSubject = true
        selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
            let inferred = Self.subjectMask(image, width: width, height: height, touched: painted, previous: before)
            let result = inferred.map { refineEdges ? IllustrationEdgeModel.refine($0, image: image, width: width, height: height) : $0 }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.selectionGeneration == generation else { return }
                self.isSelectingSubject = false
                guard self.revision == expectedRevision, self.activeLayer?.id == layerID else { return }
                guard var mask = result else {
                    self.selectionMessage = brush ? "No subject found under the brush. Your painted selection is kept." : "No subject found. Try Select Brush or Wand."
                    return
                }
                if brush {
                    // Subject inference assists the stroke; it must never erase explicit paint on
                    // thin ink outlines, fingertips or details the model did not recognise.
                    mask = Self.assistedSelection(mask, previous: before, painted: painted)
                } else { self.pushSelectionUndo() }
                self.restoreSelection(mask); self.revision += 1
            }
        }
    }

    private static func subjectMask(_ image: CGImage, width: Int, height: Int, touched: [UInt8]?, previous: [UInt8]) -> [UInt8]? {
        guard !Task.isCancelled else { return nil }
        if let paper = PaperMatte.buffer(image, touched: touched, previous: previous, inkScan: true) {
            return rasterSelectionMask(paper, width: width, height: height)
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil, let observation = request.results?.first,
              !observation.allInstances.isEmpty, !Task.isCancelled else {
            guard let buffer = PaperMatte.buffer(image, touched: touched, previous: previous) else { return nil }
            return rasterSelectionMask(buffer, width: width, height: height)
        }
        let instances: IndexSet
        if let touched {
            let labels = observation.instanceMask
            guard CVPixelBufferLockBaseAddress(labels, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
            guard CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
                  let base = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let w = CVPixelBufferGetWidth(labels), h = CVPixelBufferGetHeight(labels), row = CVPixelBufferGetBytesPerRow(labels)
            let hits = BoxedSubject.brushed(UnsafeBufferPointer(start: base, count: h * row),
                                            width: w, height: h, stride: row, touched: touched, previous: previous,
                                            canvasWidth: width, canvasHeight: height)
            let picked = IndexSet(hits).intersection(observation.allInstances)
            guard !picked.isEmpty else { return nil }
            instances = picked
        } else { instances = observation.allInstances }
        guard !instances.isEmpty, let pixelBuffer = try? observation.generateScaledMaskForImage(forInstances: instances, from: handler), !Task.isCancelled else { return nil }
        let mask = rasterSelectionMask(pixelBuffer, width: width, height: height)
        return mask.contains(where: { $0 > 128 }) ? mask : nil
    }

    static func assistedSelection(_ inferred: [UInt8], previous: [UInt8], painted: [UInt8]?) -> [UInt8] {
        var result = inferred
        guard previous.count == inferred.count, painted == nil || painted?.count == inferred.count else { return result }
        for i in result.indices { result[i] = max(previous[i], max(result[i], painted?[i] ?? 0)) }
        return result
    }

    /// Vision's pixel-buffer rows and the selection texture share top-down storage.
    static func rasterSelectionMask(_ pixelBuffer: CVPixelBuffer, width: Int, height: Int) -> [UInt8] {
        let input = CIImage(cvPixelBuffer: pixelBuffer)
        let image = input.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / input.extent.width,
                                                           y: CGFloat(height) / input.extent.height))
        var mask = [UInt8](repeating: 0, count: width * height)
        mask.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            CIContext().render(image, toBitmap: base, rowBytes: width, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        }
        return mask
    }

    // MARK: Select Brush

    private var selBuf: [UInt8] = []
    private var selBefore: [UInt8] = []
    private var selBeforeHadSelection = false
    private var selStroke: [SIMD2<Double>] = []
    private var selRadius = 10.0
    private var selSubtract = false
    private var selLast: SIMD2<Double>?

    /// Starts painting the selection (add or remove). Brushed areas can then snap to the subject under them.
    func beginSelectStroke(at p: SIMD2<Double>, radius: Double, subtract: Bool) {
        cancelSubjectSelection()
        selBeforeHadSelection = hasSelection
        selBefore = hasSelection ? selectionBytes() : [UInt8](repeating: 0, count: width * height)
        selBuf = selBefore
        selStroke = [p]; selRadius = max(2, radius); selSubtract = subtract; selLast = p
        paintSelection(at: p)
        uploadSelection()
    }

    func continueSelectStroke(to p: SIMD2<Double>) {
        guard let last = selLast else { return }
        let d = simd_length(p - last), step = max(1, selRadius * 0.35)
        var t = step
        while t <= d { paintSelection(at: last + (p - last) * (t / d)); t += step }
        // Each event's endpoint matters, including slow sub-spacing movement.
        paintSelection(at: p)
        selStroke.append(p); selLast = p
        uploadSelection()
    }

    func endSelectStroke(snapToSubject: Bool, snapToEdges: Bool = false) {
        guard selLast != nil else { return }
        record(UndoState(layer: nil, selection: selBeforeHadSelection ? selBefore : nil))
        if snapToEdges { snapStrokeToEdges() }
        uploadSelection()
        hasSelection = selBuf.contains { $0 > 0 }
        if !hasSelection { clearSelection() }
        selLast = nil
        revision += 1
        if snapToSubject && !selSubtract { beginSubjectSelection(brush: true) }
        selBefore = []; selBuf = []; selStroke = []
    }

    /// Grow short pieces independently so a diagonal gesture can't flood its
    /// entire bounding box. Soft coverage belongs to the new stroke only.
    private func snapStrokeToEdges() {
        // Remove is a local correction even on an unbroken area of flat colour.
        guard !selSubtract, !selStroke.isEmpty else { return }
        let px = samplePixels()
        guard px.count == width * height * 4 else { return }
        let reach = min(max(width, height), Int(selRadius * 2.5))
        let strideLimit = max(3, reach / 2)
        var seeds: [(Int, Int)] = []
        func grow() {
            guard let seed = seeds.first else { return }
            let left = max(0, seed.0 - strideLimit - reach - 1)
            let top = max(0, seed.1 - strideLimit - reach - 1)
            let w = min(width, seed.0 + strideLimit + reach + 2) - left
            let h = min(height, seed.1 + strideLimit + reach + 2) - top
            var delta = [UInt8](repeating: 0, count: w * h)
            Self.floodRegion(px, width, height, seeds: seeds, tolerance: 0.1, reach: reach) { i in
                delta[(i / width - top) * w + i % width - left] = 255
            }
            Self.soften(&delta, w, h)
            for y in 0..<h {
                let offset = (y + top) * width + left
                for x in 0..<w where delta[y * w + x] > 0 {
                    selBuf[offset + x] = max(selBuf[offset + x], delta[y * w + x])
                }
            }
            seeds.removeAll(keepingCapacity: true)
        }
        for (a, b) in zip(selStroke, selStroke.dropFirst() + [selStroke.last ?? .zero]) {
            let steps = max(1, Int(ceil(simd_length(b - a) / 3)))
            for k in 0..<steps {
                let q = a + (b - a) * (Double(k) / Double(steps))
                let x = Int(q.x), y = Int(q.y)
                guard x >= 0, y >= 0, x < width, y < height else { continue }
                if let first = seeds.first, max(abs(first.0 - x), abs(first.1 - y)) > strideLimit { grow() }
                seeds.append((x, y))
            }
        }
        grow()
    }

    private func paintSelection(at p: SIMD2<Double>) {
        let r = selRadius, r2 = r * r
        let x0 = max(0, Int(p.x - r)), x1 = min(width - 1, Int(p.x + r)), y0 = max(0, Int(p.y - r)), y1 = min(height - 1, Int(p.y + r))
        guard x1 >= x0, y1 >= y0 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let dx = Double(x) + 0.5 - p.x, dy = Double(y) + 0.5 - p.y
                let dd = dx * dx + dy * dy
                guard dd <= r2 else { continue }
                let a = UInt8(255 * min(1, (r - sqrt(dd)) / 1.5))
                let i = y * width + x
                selBuf[i] = selSubtract ? min(selBuf[i], 255 - a) : max(selBuf[i], a)
            }
        }
    }

    func cancelSelectStroke() {
        guard selLast != nil else { return }
        selLast = nil
        restoreSelection(selBeforeHadSelection ? selBefore : nil)
        selBefore = []; selBuf = []; selStroke = []
        revision += 1
    }

    private func uploadSelection() {
        guard selBuf.count == width * height else { return }
        hasSelection = selBuf.contains { $0 > 0 }
        selection.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: selBuf, bytesPerRow: width)
    }

    /// Copy a selected part in place. Leave both the source and clipboard alone,
    /// and record the stack and mask together only after allocation succeeds.
    @discardableResult
    func liftSelectionToLayer(name: String? = nil) -> DrawLayer? {
        guard hasSelection, !isSelectingSubject, !isFloating, let layer = activeLayer,
              layer.visible, layer.opacity.isFinite, layer.opacity > 0 else { return nil }
        let mask = selectionBytes()
        var pixels = bytes(of: layer)
        var visible = false
        for i in mask.indices {
            let weight = UInt16(mask[i])
            for c in 0..<4 {
                let k = i * 4 + c
                pixels[k] = UInt8((UInt16(pixels[k]) * weight + 127) / 255)
            }
            if pixels[i * 4 + 3] != 0 { visible = true }
        }
        guard visible else {
            selectionMessage = "Select painted pixels on the active layer."
            return nil
        }
        guard let texture = Self.makeTexture(device, width, height, .rgba8Unorm) else {
            selectionMessage = "Couldn’t create a part layer. Selection unchanged."
            return nil
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: width * 4)
        record(UndoState(layer: nil, selection: mask, structure: layers, activeIndex: activeIndex))
        let part = insertLayer(texture, name: name ?? layer.name + " · Part", at: nil)
        part.opacity = layer.opacity
        selectionMessage = nil
        clearSelection()
        return part
    }

    /// Flattened drawing as PNG (transparent background).
    func flattenedPNG(includeReference: Bool = false) -> Data? {
        flattenedImage(includeReference: includeReference).flatMap { UIImage(cgImage: $0).pngData() }
    }

    func flattenedImage(includeReference: Bool = false, region: CGRect? = nil) -> CGImage? {
        let ref = layers.first { $0.id == referenceLayerID }
        let wasVisible = ref?.visible ?? false
        if !includeReference { ref?.visible = false }
        defer { ref?.visible = wasVisible }
        guard let cb = queue.makeCommandBuffer() else { return nil }
        encodeComposite(cb)
        cb.commit(); cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        return previewImage(from: canvas, region: region)
    }

    /// Preview an integer offset in stack order. Separate render target, no document
    /// mutations, texture readback of the requested crop only, no timeline keys.
    func jointPreview(part id: UUID, dx: Int, dy: Int, region: CGRect) -> CGImage? {
        guard !animating, !isFloating, !hasActiveStroke, !isSelectingSubject,
              dx > -width, dx < width, dy > -height, dy < height,
              let source = layers.first(where: { $0.id == id && $0.visible && $0.id != referenceLayerID }),
              let moved = Self.makeTexture(device, width, height, .rgba8Unorm),
              let target = Self.makeTexture(device, width, height, .rgba8Unorm),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
        clearNewTexture(moved)
        clearNewTexture(target)
        blit.copy(from: source.texture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: max(0,-dx), y: max(0,-dy), z: 0),
                  sourceSize: MTLSize(width: width-abs(dx), height: height-abs(dy), depth: 1),
                  to: moved, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: max(0,dx), y: max(0,dy), z: 0))
        blit.endEncoding()
        let pose = DrawLayer(name: source.name, texture: moved)
        pose.opacity = source.opacity
        pose.blend = source.blend
        pose.clipping = source.clipping
        var base = target
        for part in layers where part.visible && part.id != referenceLayerID {
            let l = part.id == id ? pose : part
            if !l.clipping { base = l.texture }
            composite(l, onto: target, clipBase: base, cb: cb)
        }
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        return previewImage(from: target, region: region)
    }

    func partImage(for id: UUID, region: CGRect? = nil) -> CGImage? {
        guard let layer = layers.first(where: { $0.id == id }) else { return nil }
        return previewImage(from: layer.texture, region: region)
    }

    private func previewImage(from texture: MTLTexture, region: CGRect?) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let crop = (region ?? bounds).integral.intersection(bounds)
        guard !crop.isEmpty else { return nil }
        let w = Int(crop.width), h = Int(crop.height)
        let pixels = MTLRegionMake2D(Int(crop.minX), Int(crop.minY), w, h)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: pixels, mipmapLevel: 0)
        return cgImage(bytes, width: w, height: h)
    }

    /// Imports an image as a new layer, fitted to the canvas.
    func importImage(_ image: UIImage, recordHistory: Bool = false) {
        // UIImage.draw applies all EXIF rotations and reflections. Normalise
        // directly into the bounded document rather than allocating a second
        // full-resolution photograph first.
        if image.imageOrientation != .up || image.cgImage == nil {
            guard image.size.width > 0, image.size.height > 0 else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let canvas = CGSize(width: width, height: height)
            let factor = min(canvas.width / image.size.width, canvas.height / image.size.height)
            let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
            let normal = UIGraphicsImageRenderer(size: canvas, format: format).image { context in
                context.cgContext.interpolationQuality = .high
                image.draw(in: CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                                      width: size.width, height: size.height))
            }
            guard normal.cgImage != nil, normal.imageOrientation == .up else { return }
            importImage(normal, recordHistory: recordHistory)
            return
        }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = image.cgImage else { return }
            let s = min(Double(width) / Double(cg.width), Double(height) / Double(cg.height))
            let w = Double(cg.width) * s, h = Double(cg.height) * s
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: (Double(width) - w) / 2, y: (Double(height) - h) / 2, width: w, height: h))
        }
        addLayer(name: "Image", bytes: out, recordHistory: recordHistory)
    }

    /// Saves the layered document next to the project media (for live re-editing).
    func save(doc id: UUID, folder: URL) throws -> DrawingDoc {
        guard canCheckpoint, !layers.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var infos: [DrawingDoc.LayerInfo] = []
        for l in layers {
            let file = "draw-\(id.uuidString)-\(l.id.uuidString).png"
            guard let img = cgImage(bytes(of: l)), let data = UIImage(cgImage: img).pngData() else {
                throw CocoaError(.fileWriteUnknown)
            }
            try data.write(to: folder.appendingPathComponent(file), options: .atomic)
            infos.append(.init(id: l.id, name: l.name, opacity: l.opacity, blend: l.blend, visible: l.visible,
                               clipping: l.clipping, alphaLock: l.alphaLock, file: file))
        }
        let doc = DrawingDoc(id: id, width: width, height: height, layers: infos,
                             placementSource: placementSource, sourceInfo: sourceInfo,
                             selection: hasSelection ? DrawSelectionArchive(selectionBytes()) : nil,
                             activeLayerID: activeLayer?.id, referenceLayerID: referenceLayerID,
                             animating: animating, fps: fps)
        try JSONEncoder().encode(doc).write(to: folder.appendingPathComponent("draw-\(id.uuidString).json"), options: .atomic)
        return doc
    }

    static func load(doc id: UUID, folder: URL, requireComplete: Bool = false) -> DrawEngine? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("draw-\(id.uuidString).json")),
              let doc = try? JSONDecoder().decode(DrawingDoc.self, from: data),
              doc.id == id, !doc.layers.isEmpty, Set(doc.layers.map(\.id)).count == doc.layers.count,
              let e = DrawEngine(width: doc.width, height: doc.height) else { return nil }
        e.placementSource = doc.placementSource
        e.sourceInfo = doc.sourceInfo
        e.layers.removeAll()
        for info in doc.layers {
            guard !info.file.isEmpty, info.file == (info.file as NSString).lastPathComponent,
                  info.file != "..", info.file != "." else { return nil }
            var bytes = [UInt8](repeating: 0, count: doc.width * doc.height * 4)
            if let img = UIImage(contentsOfFile: folder.appendingPathComponent(info.file).path)?.cgImage {
                if requireComplete && (img.width != doc.width || img.height != doc.height) { return nil }
                let decoded = bytes.withUnsafeMutableBytes { buf -> Bool in
                    guard let ctx = CGContext(data: buf.baseAddress, width: doc.width, height: doc.height,
                                              bitsPerComponent: 8, bytesPerRow: doc.width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: doc.width, height: doc.height))
                    return true
                }
                if !decoded { return nil }
            } else if requireComplete { return nil }
            if let l = e.addLayer(name: info.name, bytes: bytes, at: e.layers.count, id: info.id) {
                l.opacity = info.opacity; l.blend = info.blend; l.visible = info.visible
                l.clipping = info.clipping; l.alphaLock = info.alphaLock
            } else if requireComplete { return nil }
        }
        guard !e.layers.isEmpty else { return nil }
        e.activeIndex = e.layers.firstIndex { $0.id == doc.activeLayerID } ?? (e.layers.count - 1)
        e.referenceLayerID = e.layers.first { $0.id == doc.referenceLayerID }?.id
        e.animating = doc.animating ?? false
        if let fps = doc.fps, fps.isFinite, fps > 0 { e.fps = fps }
        if let archived = doc.selection {
            if let mask = archived.decode(width: doc.width, height: doc.height) { e.restoreSelection(mask) }
            else { e.selectionMessage = "Saved selection is damaged. Artwork layers are intact." }
        }
        return e
    }
}
