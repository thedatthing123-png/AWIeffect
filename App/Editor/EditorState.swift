import Foundation
import ImageIO
import SwiftUI
import QuartzCore
import AVFoundation

/// Which transform-ish property a panel edits (drives keyframe diamonds).
enum PropertyKey: String, CaseIterable, Identifiable {
    case position, scale, rotation, opacity, anchor, size, fill, cornerRadius, positionZ, rotationX, rotationY
    var id: String { rawValue }
    var title: String {
        switch self {
        case .position: return "Position"
        case .scale: return "Scale"
        case .rotation: return "Rotation"
        case .opacity: return "Opacity"
        case .anchor: return "Anchor"
        case .size: return "Size"
        case .fill: return "Fill"
        case .cornerRadius: return "Roundness"
        case .positionZ: return "Position Z"
        case .rotationX: return "Rotation X"
        case .rotationY: return "Rotation Y"
        }
    }
}

enum ToolPanel: String, CaseIterable {
    case none
    case add, addShapes
    case transform
    case motionPath
    case fill
    case blending
    case shape
    case layerMenu
    case effects
    case text
    case masks
    case clip
    case threeD
    case model
    case physics
    case presets
    case overlays
    case multi
    case beats
    case cutout
    case style
    case motionBlur
    case scene
    case time
    case scene3D
    case puppet
    case ccStudio
    case rig
    case boneWeight
    case relight
    /// Tile grid for the selected layer (opened by tapping its clip).
    case layerHome
    /// Flow-style easing / graph editor for the selected layer's keyframes.
    case graph
    case keyframeMover
}

/// The project as it looks mid-gesture. While a finger drags a layer on the canvas only the preview and the
/// selection box watch this; the rest of the editor (timeline, panels) updates once when the finger lifts.
@MainActor
final class LiveCanvas: ObservableObject {
    private(set) var revision: UInt64 = 0
    @Published var project: Project? { didSet { revision &+= 1 } }
}

/// Playback time on its own publisher: while playing only the preview and timeline redraw each frame,
/// not every panel in the editor.
@MainActor
final class PlayClock: ObservableObject {
    @Published var time: Double = 0
}

@MainActor
final class EditorState: ObservableObject {
    weak var assistantArtWorkspace: AssistantArtWorkspace?
    var assistantArtOpening = false

    @Published var project: Project {
        didSet {
            geometryRevision &+= 1
            propertyLaneCache.invalidate(old: oldValue, new: project)
            if let message = AssistantEditOrigin.messageID, oldValue.id == project.id {
                AssistantMessageUndo.shared.record(before: rootProject(using: oldValue), after: rootProject, message: message)
            }
            if project.id != oldValue.id || project.fps != oldValue.fps { previewArea = PreviewWorkArea() }
            if renderPreviewEnabled { clearRenderPreview() }
            scheduleAutosave()
        }
    }
    private(set) var geometryRevision: UInt64 = 0
    var rigGeometryCache: RigGeometryFrame?
    let propertyLaneCache = PropertyLaneCache()
    let clock = PlayClock()
    let live = LiveCanvas()
    let previewCache = PreviewCacheMonitor()
    let movieMonitor = PreviewCacheMonitor()
    private let movieOwner = UUID()
    private let moviePreview = CompositionMoviePreview()
    var usesMoviePreview: Bool { renderPreviewEnabled && previewQuality == .full }
    var transportMonitor: PreviewCacheMonitor { usesMoviePreview ? movieMonitor : previewCache }
    var previewPlayer: AVPlayer? { usesMoviePreview && isPlaying ? moviePreview.player : nil }
    private func publishMovieProgress(_ progress: Double, complete: Bool) {
        let area = previewFrames
        let count = min(area.count, max(0, Int(progress * Double(area.count))))
        let rendered = IndexSet(integersIn: area.lowerBound..<(area.lowerBound + count))
        movieMonitor.attachForMovie(movieOwner)
        movieMonitor.publish(.init(project: project.id, frames: complete ? rendered : IndexSet(),
                                  fps: project.fps, partial: complete ? IndexSet() : rendered,
                                  workArea: area, clearID: previewClearID), from: movieOwner)
    }
    /// Puppet: drags keyframe pins at the playhead.
    @Published var remapDragging = false
    @Published var puppetAnimate = true
    /// Puppet: taps add pins only while Place is on; off = pins stay put and drags only move them.
    @Published var puppetPlace = true
    /// Selected pin for the indirect X/Y position pad. UI-only; never serialized.
    @Published var selectedPuppetPin: Int? = nil
    /// Temporary handoff between the spring editors and Physics. Never saved in a project.
    @Published var physicsTarget: PhysicsSpringTarget?
    @Published var puppetCursor: Vec2?
    @Published var puppetPlacementKind: EffectRegistry.PuppetPinKind = .position
    /// Motion Sketch: moving the layer records position keyframes in real time.
    @Published var motionSketch = false
    /// Show the selected layer's motion path on the canvas.
    @Published var showMotionPath = true
    @Published var motionPathCapture: MotionPathShot?
    @Published var motionPathPlane = MotionPathPlane.front
    @Published var relightComparisonLayer: UUID?
    @Published var relightPreview: RelightPreview?
    @Published var relightSplit = 0.5
    @Published var relightLightID: UUID?
    @Published var snappingEnabled = true
    /// R2 snapping options: grid lines (when the grid is shown), rotation in 15 degree steps, user guides.
    @Published var snapToGrid = true
    @Published var gridDivisions = 3
    @Published var rotationSnap = false
    @Published var showGuides = true
    /// Tap-a-layer pick for something other than parenting (IK limbs, camera focus). nil = Link (parent).
    var layerPickHandler: ((UUID?) -> Void)?
    var layerPickReturnPanel: ToolPanel = .transform
    var layerPickPrompt = "Tap a layer"
    /// Make-IK picks (kept here: the Rig panel closes while you tap a layer on the canvas).
    @Published var rigOriginJointID: UUID?
    @Published var boneParentPicking: UUID?
    @Published var boneRestEditing = false { didSet { if boneRestEditing && !oldValue { boneRestDirty = false } } }
    var boneRestDirty = false
    @Published var rigCursor = Vec2.zero
    @Published var artworkRigDraftStart: Vec2?
    @Published var artworkRigWeightBone: UUID?
    @Published var artworkRigSelectedBone: UUID?
    var artworkRigBrush = BoneWeightBrush.paint
    var artworkRigBrushRadius = 40.0
    @Published var artworkRigAnimating = false
    @Published var artworkRigSettingUp = true
    @Published var boneMeshDetail = 32.0
    @Published var boneWeightArtworkID: UUID? { didSet { redrawToken &+= 1 } }
    @Published var boneWeightBoneID: UUID? { didSet { redrawToken &+= 1 } }
    @Published var boneWeightPreview: BoneMeshBinding?
    @Published var boneWeightRadius = 40.0
    @Published var boneWeightStrength = 25.0
    @Published var boneWeightHardness = 0.0
    @Published var boneWeightBrush: BoneWeightBrush = .paint
    @Published var boneViewportGesture = false
    @Published var meshInfluenceRadius = 60.0
    @Published var boneMeshCoverage: BoneMeshCoverage = .localized
    @Published var boneDrawingArtworkID: UUID?
    @Published var boneDrawingParentID: UUID?
    @Published var ikDraftUpper: UUID?
    @Published var ikDraftController: UUID?
    /// Optional artwork that should attach to the solved wrist/ankle joint on bind.
    @Published var ikDraftHand: UUID?
    /// Rest endpoint in artwork coordinates, owned by one layer; changing selection cannot reuse another limb's tip.
    @Published var ikDraftTip: (layerID: UUID, point: Vec2)?
    var sketchStartTime: Double?
    var sketchStartClock: CFTimeInterval = 0
    /// Motion Sketch samples per layer (multi-selection records every moved layer).
    var sketchSamples: [UUID: [(Double, Vec2)]] = [:]
    /// Position tracks as they were when the sketch began (the live drag writes into them).
    var sketchBase: [UUID: Animated<Vec2>] = [:]
    /// The searchable Add Light browser.
    @Published var showLightBrowser = false
    /// Cutout refine tools on the canvas.
    /// Ephemeral cutout preview: never autosaved or exported until an actual action commits.
    @Published var cutoutPreview: (layer: UUID, settings: CutoutSettings)? = nil
    @Published var cutoutPeekOriginal: UUID? = nil
    @Published var cutoutTool: CutoutTool = .none
    @Published var cutoutBrushSubtract = false
    @Published var cutoutBrushSize = 40.0
    @Published var cutoutWholeClip = false
    @Published var cutoutFixSpan = 0.5
    /// Smart brush: strokes snap to the edges of the part they're painted on.
    @Published var cutoutSmart = true
    /// Link mode: the panel steps aside and the next tap on a layer makes it this layer's parent.
    @Published var linkPicking = false
    /// Link pick is choosing a track matte layer (Blending) instead of a parent.
    @Published var isDetectingBeats = false
    @Published var recoveryNotice: String?
    @Published var saveError: String?
    @Published var beatStatus: String?
    var preRenderTask: Task<Void, Never>?
    var preRenderExporter: Exporter?
    @Published var preRenderProgress: Double?
    var motionTrackingTask: Task<Void, Never>?
    private var beatTask: Task<Void, Never>?
    /// Typing on the canvas: the timeline and panels step aside for the keyboard, the rest is dimmed.
    @Published var textTyping = false
    /// Camera view (what the export sees) vs free view (look around without the camera; the camera shows as a frame).
    @Published var cameraView = true
    /// Grid over the canvas.
    @Published var showGrid = false
    /// Effect setting the Graph is showing (nil = transform properties).
    @Published var inspectorGraph: InspectorGraph?
    var graphReturnPanel: ToolPanel = .none
    private var keyframeMoverReturnPanel: ToolPanel = .none

    func openKeyframeMover() {
        guard panel != .keyframeMover else { return }
        pause()
        keyframeMoverReturnPanel = panel
        panel = .keyframeMover
    }

    func closeKeyframeMover() {
        panel = keyframeMoverReturnPanel
    }

    func openInspectorGraph(_ target: InspectorGraph? = nil) {
        if panel != .graph { graphReturnPanel = panel }
        inspectorGraph = target
        panel = .graph
    }

    func closeInspectorGraph() {
        panel = graphReturnPanel
    }

    @Published var graphTimeRemap = false
    @Published var graphEffect: GraphEffectTarget? { didSet { if graphEffect != nil { graphTimeRemap = false } } }
    /// True while a canvas drag writes to `live` instead of `project`.
    private(set) var liveGesture = false
    var isLiveGesture: Bool { liveGesture }
    private var scrubbing = false
    /// Scale / rotation when a two-finger pinch began.
    var pinchStart: (scale: Vec2, rotation: Double)?
    /// Start positions of every selected layer while a multi-selection is dragged on the canvas.
    var multiDragStarts: [UUID: Vec2] = [:]
    /// What the canvas should draw right now (the live gesture copy, else the project).
    var canvasProject: Project { boneMeshDisplayProject(live.project ?? project) }
    var rigRestArtworkID: UUID? { boneWeightArtworkID ?? (boneRestEditing ? rigArtworkID : nil) }
    var usesArtworkRigStudio: Bool {
        guard let layer = selectedLayer, Self.isSceneArtwork(layer) else { return false }
        return layer.artworkRig != nil || !usesLegacyRigStudio
    }

    var usesLegacyRigStudio: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-uiTesting-rigAuthoring") { return true }
        #endif
        guard let layer = selectedLayer, layer.artworkRig == nil else { return false }
        return layer.bone != nil || layer.boneMesh != nil || selectedIKLayer != nil
            || project.layers.contains { $0.bone?.artworkID == layer.id }
    }
    func boneMeshDisplayProject(_ original: Project) -> Project {
        var shown = original
        if panel == .rig, usesArtworkRigStudio, !artworkRigAnimating, let id = selectedLayerID,
           let i = shown.layers.firstIndex(where: { $0.id == id }), let rig = shown.layers[i].artworkRig {
            if var mesh = rig.mesh {
                mesh.frameMatrices = Array(repeating: .identity, count: mesh.boneIDs.count)
                mesh.frameTime = currentTime
                mesh.previewWeightIndex = artworkRigWeightBone.flatMap { mesh.boneIDs.firstIndex(of: $0) }
                shown.layers[i].boneMesh = mesh
            }
            // Setup shows the rest pose. Imported project data stays untouched.
            for j in shown.layers.indices where shown.layers[j].parentID == id {
                shown.layers[j].artworkRigBoneID = nil
            }
        }
        if let artwork = rigRestArtworkID {
            for i in shown.layers.indices where shown.layers[i].bone?.artworkID == artwork { shown.layers[i].ik = nil }
            for i in shown.layers.indices where shown.layers[i].id == artwork { if let count = shown.layers[i].boneMesh?.boneIDs.count {
                shown.layers[i].boneMesh?.frameMatrices = Array(repeating: .identity,count: count)
                shown.layers[i].boneMesh?.frameTime = currentTime
            } }
        }
        if let id = boneWeightArtworkID,let i = shown.layers.firstIndex(where: { $0.id == id }),var mesh = boneWeightPreview ?? shown.layers[i].boneMesh {
            mesh.frameMatrices = Array(repeating: .identity,count: mesh.boneIDs.count); mesh.frameTime = currentTime
            mesh.previewWeightIndex = boneWeightBoneID.flatMap { mesh.boneIDs.firstIndex(of: $0) }
            shown.layers[i].boneMesh = mesh
            shown.layers[i].effects.removeAll { !(EffectRegistry.definition($0.typeID)?.isTransformEffect ?? false) }
            shown.motionBlurEnabled = false; shown.smoothMotion = false
        }
        return shown
    }
    var currentTime: Double = 0 {
        willSet { if !isPlaying && newValue != currentTime { objectWillChange.send() } }
        didSet { if clock.time != currentTime { clock.time = currentTime } }
    }
    @Published var isPlaying = false {
        didSet { if isPlaying != oldValue { CrashReporter.note(isPlaying ? "Play" : "Pause") } }
    }
    @Published var loop = true
    @Published var selectedShapeContentID: UUID? = nil
    @Published var selectedLayerID: UUID? {
        willSet {
            if newValue != selectedLayerID,boneRestEditing {
                let nextArtwork = project.layers.first(where: { $0.id == newValue })?.bone?.artworkID
                if nextArtwork == nil || nextArtwork != rigArtworkID {
                    finishBoneRestEditing(); boneRestEditing = false
                }
            }
        }
        didSet {
            if selectedLayerID != oldValue {
                rigOriginJointID = nil; keyframeFocusEffects = []; maskSelection = nil; selectedShapeContentID = nil
                physicsTarget = nil
            }
        }
    }
    /// Mask point being edited on the canvas (Masks panel). R2.
    @Published var maskSelection: MaskSelection?
    @Published var panel: ToolPanel = .none {
        didSet {
            if oldValue == .keyframeMover, panel != .keyframeMover { keyframeMoverReturnPanel = .none }
            if oldValue == .graph, panel != .graph {
                inspectorGraph = nil
                graphReturnPanel = .none
            }
            if panel != oldValue {
                CrashReporter.note("Opened \(panel)"); endScrub()
                transferPhysicsTarget(from: oldValue, to: panel)
            }
            if oldValue == .puppet, panel != .puppet, liveGesture { endPanelGesture() }
            if (oldValue == .rig || oldValue == .boneWeight),panel != .rig,panel != .boneWeight {
                if liveGesture { endPanelGesture() }
                if boneRestEditing { finishBoneRestEditing(); boneRestEditing = false }
                boneParentPicking = nil; finishBoneDrawing(); finishBoneWeights()
            }
            if panel != .effects && panel != .graph { keyframeFocusEffects = [] }
        }
    }
    /// Open effects, in the order they were opened: the timeline shows only their keyframes, each effect in its own
    /// color, and only those can be dragged.
    @Published var keyframeFocusEffects: [UUID] = []
    static let focusColors: [Color] = [Theme.ok, Color(red: 0.35, green: 0.75, blue: 1), Theme.warning, Color(red: 1, green: 0.45, blue: 0.75), Color(red: 0.75, green: 0.55, blue: 1)]
    private var undoBatchID: UUID?
    @Published private(set) var undoStack: [(label: String, project: Project)] = [] {
        didSet { undoBatchID = nil }
    }
    @Published private(set) var redoStack: [(label: String, project: Project)] = []
    @Published var redrawToken = 0 {
        didSet { if oldValue != redrawToken && renderPreviewEnabled { clearRenderPreview() } }
    }
    /// Canvas drag mode (Move / Scale / Rotate / Pivot) and whether scale keeps proportions.
    @Published var transformTool: TransformTool = .move
    @Published var scaleLinked = true
    /// Viewport: comp view or free 3D orbit view.
    @Published var viewMode: ViewMode = .comp
    /// Multi-select set (nil = normal single selection) and the row the range drag started from.
    @Published var multiSelection: Set<UUID>?
    var multiAnchor: UUID?
    /// Transform values copied with "Copy Keys".
    @Published var keyClipboard: KeyClipboard?
    /// The clipboard stays available when the source project is closed.
    var effectClipboard: [EffectInstance] { Self.copiedEffects?.payload.layers.first?.effects ?? [] }
    private static var copiedEffects: CopiedEffects?
    private struct CopiedEffects {
        let payload: LayerClipboardPayload
        let projectID: UUID
        let compositionID: UUID
        let start: Double
        let duration: Double
    }
    @Published var snapGuides = SnapGuides()
    @Published var previewQuality: PreviewQuality = .full {
        didSet { if previewQuality != oldValue && renderPreviewEnabled { clearRenderPreview() } }
    }
    @Published var renderPreviewEnabled = false {
        didSet {
            guard oldValue != renderPreviewEnabled else { return }
            let resume = isPlaying && !renderPreviewEnabled
            if isPlaying || previewRun != nil { pause() }
            clearRenderPreview()
            if resume { play() }
        }
    }
    @Published private(set) var previewArea = PreviewWorkArea()
    @Published private(set) var previewRun: RenderPreviewRun?
    @Published private(set) var previewClearID: UInt64 = 0
    @Published private(set) var previewError: String?
    private let renderedAudio = RenderPreviewAudio()
    var preparingPreview: Bool { previewRun != nil && !isPlaying }
    var previewFrames: Range<Int> { previewArea.frames(duration: project.duration, fps: project.fps) }
    @Published var orbit = OrbitCamera.home
    /// A 3D-view handle is being dragged (the view itself must not orbit meanwhile).
    @Published var orbitHandleDrag = false
    /// Parents of the currently open pre-comp (empty at the top level).
    @Published var compStack: [CompositionEditContext] = []

    let store: ProjectStore
    private var displayLink: CADisplayLink?
    private var playStartWall: CFTimeInterval = 0
    private var playStartTime: Double = 0
    private var autosaveTask: Task<Void, Never>?
    private var lastVersionSnapshot = Date.distantPast
    /// Coalesces continuous edits (slider drags) into one undo step.
    private(set) var editGroupOpen = false
    private var coalesceWork: DispatchWorkItem?
    private var savedUndo: [(undo: [(label: String, project: Project)], redo: [(label: String, project: Project)])] = []

    init(project: Project, store: ProjectStore = .shared) {
        CrashReporter.editorStage("EditorState init started", projectID: project.id)
        var initial = project
        initial.distinguishContainerTags()
        self.project = initial
        self.store = store
        if store.recoveredVersions[project.id] != nil {
            recoveryNotice = "Opened the latest readable saved version. The damaged project file has been kept in its project folder."
        }
        CrashReporter.editorStage("EditorState init finished", projectID: project.id)
    }

    // MARK: Selection

    private var lastTimelineTap:(id:UUID,time:TimeInterval)?
    private var lastTimelineWindowTap:(point:Vec2,time:TimeInterval,container:UUID?)?
    // Geometry cache does not publish state or rebuild property-lane contents.
    var timelineContainerFrames: [UUID: CGRect] = [:]

    /// Resolve a single tap immediately. Competing single/double recognizers
    /// otherwise hold every clip tap until the double-tap timeout has elapsed.
    /// A second tap still opens a group/precomp without delaying the first one.
    func tapTimelineLayer(_ id:UUID,timestamp:TimeInterval=ProcessInfo.processInfo.systemUptime) {
        guard let layer=project.layers.first(where:{$0.id==id}) else { lastTimelineTap=nil;return }
        if linkPicking { lastTimelineTap=nil;endLinkPick(parent:id);return }
        if isMultiSelecting { lastTimelineTap=nil;toggleInMulti(id);return }
        let doubleTap=lastTimelineTap.map{$0.id==id && timestamp >= $0.time && timestamp-$0.time<=0.32} ?? false
        lastTimelineTap=doubleTap ? nil:(id,timestamp)
        if selectedLayerID != id { selectedLayerID=id }
        if doubleTap && layer.isGroup { openGroup() }
        else if doubleTap,case .precomp=layer.content { openPrecomp() }
        else if panel != .layerHome { panel = .layerHome }
    }

    /// Single-touch observations survive a recognizer being recreated during
    /// panel reflow. Only a nearby second touch belonging to the recorded
    /// container tap may complete the open; unrelated window taps do nothing.
    func observeTimelineWindowTap(point: Vec2, timestamp: TimeInterval, container: UUID? = nil) {
        let previous = lastTimelineWindowTap
        lastTimelineWindowTap = (point, timestamp, container)
        guard let previous, let id = previous.container,
              container == nil || container == id,
              timestamp - previous.time >= 0.02,
              timestamp - previous.time <= (container == nil ? 0.60 : 0.40),
              hypot(point.x - previous.point.x, point.y - previous.point.y) <= 22 else { return }
        guard !isMultiSelecting, !linkPicking, let layer = project.layers.first(where: { $0.id == id }) else { return }
        if !layer.isGroup { guard case .precomp = layer.content else { return } }
        lastTimelineWindowTap = nil; lastTimelineTap = nil
        selectedLayerID = id
        if layer.isGroup { openGroup() } else { openPrecomp() }
    }
    func openTimelineContainer(_ id: UUID) {
        guard !isMultiSelecting, !linkPicking,
              let layer=project.layers.first(where: { $0.id == id }) else { return }
        guard layer.isGroup || { if case .precomp=layer.content { return true }; return false }() else { return }
        lastTimelineWindowTap=nil; lastTimelineTap=nil
        selectedLayerID=id
        if layer.isGroup { openGroup() } else { openPrecomp() }
    }
    func cancelTimelineWindowTap() { lastTimelineWindowTap=nil;lastTimelineTap=nil }

    /// Opening the panel changes the row's screen position after the first tap.
    /// The editor's stationary simultaneous double-tap recognizer can finish the
    /// original container action even when the second touch misses the moved row.
    func finishTimelineContainerDoubleTap(timestamp:TimeInterval=ProcessInfo.processInfo.systemUptime) {
        guard !isMultiSelecting,!linkPicking,let first=lastTimelineTap,
              timestamp>=first.time,timestamp-first.time<=0.6,
              let layer=project.layers.first(where:{$0.id==first.id}) else { return }
        if !layer.isGroup { guard case .precomp=layer.content else { return } }
        lastTimelineTap=nil
        if selectedLayerID != first.id { selectedLayerID=first.id }
        if layer.isGroup { openGroup() } else { openPrecomp() }
    }


    var selectedIndex: Int? {
        guard let id = selectedLayerID else { return nil }
        return project.layers.firstIndex { $0.id == id }
    }

    var selectedLayer: Layer? { selectedIndex.map { project.layers[$0] } }

    func select(_ id: UUID?) {
        if linkPicking { endLinkPick(parent: id); return }
        selectedLayerID = id
        if id == nil { panel = .none } else if panel == .none || panel == .add || panel == .addShapes { panel = .layerHome }
    }

    /// Tap on a clip or its row: select it and show its menu (the tile grid of everything that layer has).
    func openLayer(_ id: UUID) {
        guard project.layers.contains(where: { $0.id == id }) else { return }
        if linkPicking { endLinkPick(parent: id); return }
        if isMultiSelecting { toggleInMulti(id); return }
        if selectedLayerID != id { selectedLayerID = id }
        if panel != .layerHome { panel = .layerHome }
    }

    // MARK: Undo

    func beginEdit(_ label: String) {
        guard !editGroupOpen else { return }
        editGroupOpen = true
        pushUndo(label)
    }

    func endEdit() {
        editGroupOpen = false
        coalesceWork?.cancel(); coalesceWork = nil
    }

    private func pushUndo(_ label: String) {
        CrashReporter.note(label)
        let batch = AssistantEditOrigin.batchID
        if let batch, batch == undoBatchID { return }
        undoStack.append((batch == nil ? label : "Assistant Edit", project))
        if undoStack.count > 200 { undoStack.removeFirst() }
        undoBatchID = batch
        redoStack.removeAll()
    }

    /// One-shot mutation with its own undo step.
    func mutate(_ label: String, _ change: (inout Project) -> Void) {
        if AssistantEditOrigin.messageID != nil, AssistantMessageUndo.shared.suppressCurrentEdit { return }
        if !editGroupOpen { pushUndo(label) }
        // Mid-gesture (slider / pad / canvas drag): edit the live copy so only the preview redraws.
        if liveGesture, var lp = live.project {
            change(&lp)
            lp.modifiedAt = Date()
            live.project = lp
            return
        }
        var p = project
        change(&p)
        p.fitAutoLength()
        p.modifiedAt = Date()
        project = p
    }

    /// Continuous mutation (slider drag / canvas drag): call beginEdit first, endEdit after.
    func mutateLayer(_ change: (inout Layer) -> Void) {
        guard let i = selectedIndex else { return }
        let before = liveGesture ? (live.project ?? project) : project
        guard before.layers.indices.contains(i) else { return }
        var p = before
        change(&p.layers[i])
        let old = before.layers[i].transform
        if p.layers[i].transform.position != old.position || p.layers[i].transform.positionZ != old.positionZ {
            p.layers[i].transform.pairPositionKeys(previous: old, at: currentTime)
        }
        propagateSelectionTransform(before: before, into: &p, primary: before.layers[i].id)
        p.modifiedAt = Date()
        if liveGesture { live.project = p }
        else { p.fitAutoLength(); project = p }
    }

    /// The project as it was when the open edit group (drag) began; nil outside a drag.
    var editStartProject: Project? { editGroupOpen ? undoStack.last?.project : nil }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Panel controls (swipe pad, dial, rulers): one undo step, live edits until the finger lifts.
    func beginPanelGesture(_ label: String) {
        pause()
        beginEdit(label)
        if !liveGesture { beginLiveGesture() }
    }

    func endPanelGesture() {
        endLiveGesture()
        endEdit()
    }

    /// Slider drags anywhere in the app: edits stay in the live copy while the finger is down, so the rest of the
    /// editor doesn't rebuild on every tiny move (that made sliders lag).
    func beginScrub() {
        guard !liveGesture else { return }
        scrubbing = true
        beginLiveGesture()
    }

    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        endLiveGesture()
        endEdit()
    }

    /// Canvas drags: edits go to the lightweight live copy until `endLiveGesture`.
    func beginLiveGesture() {
        liveGesture = true
        live.project = project
    }

    func endLiveGesture() {
        guard liveGesture else { return }
        liveGesture = false
        if var p = live.project {
            p.fitAutoLength()
            p.modifiedAt = Date()
            project = p
        }
        live.project = nil
    }

    func undo() {
        endLiveGesture()
        guard let last = undoStack.popLast() else { return }
        redoStack.append((last.label, project))
        project = last.project
        validateSelection()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((next.label, project))
        project = next.project
        validateSelection()
    }

    func applyAssistantUndo(_ restored: Project) {
        while !compStack.isEmpty { closePrecomp() }
        pause()
        mutate("Undo Assistant Message") { $0 = restored }
        validateSelection()
        saveNow(thumbnail: true)
    }

    func jumpToHistory(index: Int) {
        while undoStack.count > index { undo() }
    }

    private func validateSelection() {
        if let id = selectedLayerID, !project.layers.contains(where: { $0.id == id }) { select(nil) }
        if let m = multiSelection {
            let alive = m.filter { id in project.layers.contains { $0.id == id } }
            if alive.isEmpty { endMultiSelect() } else if alive != m { multiSelection = alive }
        }
    }

    // MARK: Layers

    func addShape(_ kind: ShapeKind, startingAt: Double = 0) {
        let side = Double(min(project.width, project.height)) * 0.3
        mutate("Add \(kind.title)") { p in
            var l = p.makeLayer(name: "\(kind.title) \(p.layers.count + 1)", content: .shape(kind), size: Vec2(side, side))
            l.fill = Animated(RGBA(hex: [0x9B5CFF, 0x5CC8FF, 0xFF5CA8, 0xFFC75C, 0x5CFFB0][p.layers.count % 5]))
            if kind == .polygon { l.sides = Animated(6) }
            if kind == .star { l.sides = Animated(5) }
            l.inPoint = p.insertionTime(startingAt)
            p.layers.insert(l, at: 0)
            selectedLayerID = l.id
        }
        panel = .transform
    }

    func addSolid(startingAt: Double = 0) {
        mutate("Add Solid") { p in
            var l = p.makeLayer(name: "Solid \(p.layers.count + 1)", content: .solid, size: Vec2(Double(p.width), Double(p.height)))
            l.fill = Animated(RGBA(hex: 0x211A2D))
            l.inPoint = p.insertionTime(startingAt)
            p.layers.insert(l, at: 0)
            selectedLayerID = l.id
        }
        panel = .transform
    }

    @discardableResult
    func addImage(data: Data, ext: String, startingAt: Double = 0) -> Bool {
        let size: (Int, Int)
        let suffix: String
        if GIFMediaType.looksLikeGIF(data) {
            guard let dimensions = GIFMediaType.dimensions(data) else { return false }
            size = dimensions
            suffix = "gif"
        } else {
            guard let cg = UIImage(data: data)?.cgImage else { return false }
            size = (cg.width, cg.height)
            suffix = ext.lowercased() == "gif" ? "png" : ext
        }
        let root = rootProject.id
        guard let name = try? store.importMedia(data: data, ext: suffix, into: root) else { return false }
        let inserted = insertImportedMedia(.image(fileName: name, pixelWidth: size.0, pixelHeight: size.1),
                                           startingAt: startingAt)
        if !inserted { try? FileManager.default.removeItem(at: store.mediaURL(name, projectID: root)) }
        return inserted
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        let id = project.layers[i].id
        if project.layers[i].isGroup { deleteGroup(id); return }
        mutate("Delete Layer") { p in
            Self.unparentKeepingWorld(&p) { $0.parentID == id }
            p.layers.remove(at: i)
        }
        select(nil)
    }

    func duplicateSelected() {
        guard let i = selectedIndex else { return }
        if project.layers[i].isGroup { duplicateGroup(project.layers[i].id); return }
        let selectedID = project.layers[i].id
        let transferred = rigTransferIDs([selectedID])
        if transferred.count > 1 {
            let oldMulti = multiSelection
            multiSelection = [selectedID]; duplicateMulti()
            selectedLayerID = multiSelection?.first; multiSelection = oldMulti
            return
        }
        mutate("Duplicate Layer") { p in
            var copy = p.layers[i]
            copy.id = UUID()
            copy.name += " copy"
            if copy.isContainer { copy.tag = p.nextContainerTag() }
            p.layers.insert(copy, at: i)
            selectedLayerID = copy.id
        }
    }

    func moveSelected(up: Bool) {
        guard let id = selectedLayerID, let i = project.timelineLayers.firstIndex(where: { $0.id == id }) else { return }
        reorderTimelineLayer(id, to: up ? i - 1 : i + 1)
    }

    func toggleVisibility(_ id: UUID) {
        guard let i = project.layers.firstIndex(where: { $0.id == id }) else { return }
        mutate("Toggle Visibility") { $0.layers[i].isVisible.toggle() }
    }

    func splitSelected() {
        guard let i = selectedIndex else { return }
        let t = project.snapToFrame(currentTime)
        let l = project.layers[i]
        guard !l.isLocked, t > l.inPoint + project.frameDuration / 2, t < l.outPoint - project.frameDuration / 2 else { return }
        if l.isGroup {
            mutate("Split Group") { p in
                if let id = Self.splitGroup(l.id, at: t, in: &p) { selectedLayerID = id }
            }
            return
        }
        mutate("Split Layer") { p in
            var second = p.layers[i]
            second.id = UUID()
            if second.timeRemap == nil { second.sourceStart += (t - second.inPoint) * second.speed }
            second.inPoint = t
            p.layers[i].outPoint = t
            p.layers.insert(second, at: i)
            selectedLayerID = second.id
        }
    }

    /// Splits a group and every part inside it at `t`. Parts spanning `t` are cut in two, parts that start after `t`
    /// move to the second group, parts that end before it stay in the first. Nested groups and parent links inside
    /// the group are remapped to the second half's copies. Returns the second group's id.
    nonisolated static func splitGroup(_ gid: UUID, at t: Double, in p: inout Project) -> UUID? {
        guard let gi = p.layers.firstIndex(where: { $0.id == gid }) else { return nil }
        let members = descendantIDs(of: gid, in: p)
        let ids = members.union([gid])
        // Everything still running after t gets a second-half copy (the group itself, nested groups, parts).
        let copied = p.layers.filter { ids.contains($0.id) && $0.outPoint > t }
        let remap = Dictionary(uniqueKeysWithValues: copied.map { ($0.id, UUID()) })
        var seconds: [Layer] = []
        for layer in copied {
            var second = layer
            second.id = remap[layer.id]!
            if let g = layer.groupID, let mapped = remap[g] { second.groupID = mapped }
            if let parent = layer.parentID, let mapped = remap[parent] { second.parentID = mapped }
            second.remapRigReferences(remap)
            if layer.isGroup { second.tag = p.nextContainerTag() }
            if layer.inPoint < t {
                if second.timeRemap == nil { second.sourceStart += (t - layer.inPoint) * layer.speed }
                second.inPoint = t
            }
            seconds.append(second)
        }
        // First half: spanning layers end at t; layers that start at/after t live only in the second half.
        let movedOut = Set(copied.filter { $0.id != gid && $0.inPoint >= t }.map(\.id))
        p.layers.removeAll { movedOut.contains($0.id) }
        for k in p.layers.indices where ids.contains(p.layers[k].id) && p.layers[k].outPoint > t { p.layers[k].outPoint = t }
        // Links to a layer that moved wholly to the second half follow it.
        for k in p.layers.indices {
            if let parent = p.layers[k].parentID, movedOut.contains(parent) { p.layers[k].parentID = remap[parent] }
        }
        let insertAt = p.layers.firstIndex(where: { $0.id == gid }) ?? min(gi, p.layers.count)
        p.layers.insert(contentsOf: seconds, at: insertAt)
        return remap[gid]
    }

    // MARK: Effects

    func addEffect(_ def: EffectDefinition) {
        addAuditionedEffect(def, instance: def.makeInstance())
    }

    func addAuditionedEffect(_ def: EffectDefinition, instance: EffectInstance) {
        guard def.id == instance.typeID else { return }
        endScrub()
        guard let i = selectedIndex else { return }
        mutate("Add \(def.name)") { $0.layers[i].effects.append(instance) }
        panel = .effects
    }

    func removeEffect(_ id: UUID) {
        guard let i = selectedIndex else { return }
        mutate("Remove Effect") { $0.layers[i].effects.removeAll { $0.id == id } }
    }

    func toggleEffect(_ id: UUID) {
        guard let i = selectedIndex, let j = project.layers[i].effects.firstIndex(where: { $0.id == id }) else { return }
        mutate("Toggle Effect") { $0.layers[i].effects[j].isEnabled.toggle() }
    }

    func moveEffect(_ id: UUID, up: Bool) {
        guard let i = selectedIndex, let j = project.layers[i].effects.firstIndex(where: { $0.id == id }) else { return }
        let k = up ? j - 1 : j + 1
        guard project.layers[i].effects.indices.contains(k) else { return }
        mutate("Reorder Effect") { $0.layers[i].effects.swapAt(j, k) }
    }

    /// Copied effects (one or a whole stack), pasted onto any layer with fresh ids.
    func copyEffects(_ ids: [UUID]? = nil) {
        guard let l = selectedLayer else { return }
        let effects = ids.map { set in l.effects.filter { set.contains($0.id) } } ?? l.effects
        guard !effects.isEmpty else { return }
        var carrier = Layer(name: l.name, content: .solid, outPoint: l.outPoint, transform: l.transform, size: l.size)
        carrier.effects = effects
        do {
            let payload = try LayerClipboardFiles.snapshot(layers: [carrier], precomps: [], source: store.mediaFolder(for: rootProject.id))
            Self.copiedEffects = CopiedEffects(payload: payload, projectID: rootProject.id, compositionID: project.id,
                                               start: l.inPoint, duration: max(project.frameDuration, l.outPoint - l.inPoint))
            objectWillChange.send()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            recoveryNotice = "Couldn’t copy effects. Check the effect’s linked files."
        }
    }

    func pasteEffects() {
        guard let i = selectedIndex, !project.layers[i].isLocked, let clipboard = Self.copiedEffects else { return }
        let sameComposition = rootProject.id == clipboard.projectID && project.id == clipboard.compositionID
        let bindings = sameComposition ? Set(project.layers.map(\.id)) : []
        let items: [EffectInstance]
        do {
            items = try LayerClipboardFiles.imported(clipboard.payload,
                destination: store.mediaFolder(for: rootProject.id), existingLayerIDs: bindings).layers.first?.effects ?? []
        } catch {
            recoveryNotice = "Couldn’t paste the copied effects or their files."
            return
        }
        guard !items.isEmpty else { return }
        // Keyframes keep their normalized place in the clip. A key halfway through the copied carrier lands
        // halfway through the destination, even when the destination is shorter or longer.
        let destinationStart = project.layers[i].inPoint
        let destinationDuration = max(project.frameDuration, project.layers[i].outPoint - destinationStart)
        let sourceDuration = clipboard.duration
        let factor = destinationDuration / sourceDuration
        mutate(items.count == 1 ? "Paste Effect" : "Paste \(items.count) Effects") { p in
            var carrier = p.layers[i]
            carrier.effects = items
            var fit = AnimationTraversal(operation: .scaleTime(clipboard.start, factor))
            carrier.traverseAnimations(&fit)
            var shift = AnimationTraversal(operation: .shift(destinationStart - clipboard.start))
            carrier.traverseAnimations(&shift)
            p.layers[i].effects.append(contentsOf: carrier.effects)
        }
    }

    func duplicateEffect(_ id: UUID) {
        guard let i = selectedIndex, let j = project.layers[i].effects.firstIndex(where: { $0.id == id }) else { return }
        mutate("Duplicate Effect") { p in
            var e = p.layers[i].effects[j]
            e.id = UUID()
            p.layers[i].effects.insert(e, at: j + 1)
        }
    }

    /// Continuous param edit (slider drag): wrap with beginEdit/endEdit.
    func setEffectParam(_ effectID: UUID, _ key: String, _ change: (inout ParamValue, Double) -> Void) {
        // Reads / writes the live copy mid-drag, so the preview follows the slider without rebuilding the editor.
        let src = canvasProject
        guard let i = selectedIndex, src.layers.indices.contains(i),
              let j = src.layers[i].effects.firstIndex(where: { $0.id == effectID }) else { return }
        // Imported / older effects may lack a control: start it from the effect's default instead of ignoring the edit.
        let e = src.layers[i].effects[j]
        guard var v = e.params[key] ?? EffectRegistry.definition(e.typeID)?.params.first(where: { $0.id == key })?.defaultValue else { return }
        change(&v, currentTime)
        mutateLayer { l in if l.effects.indices.contains(j) { l.effects[j].params[key] = v } }
    }

    func effectParamHasKeyframe(_ effectID: UUID, _ key: String) -> (filled: Bool, animated: Bool) {
        guard let e = selectedLayer?.effects.first(where: { $0.id == effectID }), let v = e.params[key] else { return (false, false) }
        switch v {
        case .number(let a): return (a.hasKeyframe(at: currentTime), a.isAnimated)
        case .point(let a): return (a.hasKeyframe(at: currentTime), a.isAnimated)
        case .color(let a): return (a.hasKeyframe(at: currentTime), a.isAnimated)
        default: return (false, false)
        }
    }

    func toggleEffectKeyframe(_ effectID: UUID, _ key: String) {
        beginEdit("Keyframe")
        setEffectParam(effectID, key) { v, t in
            switch v {
            case .number(var a): a.toggleKeyframe(at: t); v = .number(a)
            case .point(var a): a.toggleKeyframe(at: t); v = .point(a)
            case .color(var a): a.toggleKeyframe(at: t); v = .color(a)
            default: break
            }
        }
        endEdit()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func addAdjustmentLayer(startingAt: Double = 0) {
        mutate("Add Adjustment Layer") { p in
            var l = p.makeLayer(name: "Adjustment \(p.layers.count + 1)", content: .adjustment,
                                size: Vec2(Double(p.width), Double(p.height)))
            l.fill = Animated(RGBA(1, 1, 1, 0))
            l.inPoint = p.insertionTime(startingAt)
            p.layers.insert(l, at: 0)
            selectedLayerID = l.id
        }
        panel = .effects
    }

    // MARK: Keyframes

    func hasKeyframe(_ key: PropertyKey) -> Bool {
        guard let l = selectedLayer else { return false }
        let t = currentTime
        switch key {
        case .position: return l.transform.position.hasKeyframe(at: t) || l.transform.positionZ.hasKeyframe(at: t)
        case .scale: return l.transform.scale.hasKeyframe(at: t)
        case .rotation: return l.transform.rotation.hasKeyframe(at: t)
        case .opacity: return l.transform.opacity.hasKeyframe(at: t)
        case .anchor: return l.transform.anchor.hasKeyframe(at: t)
        case .size: return l.size.hasKeyframe(at: t)
        case .fill: return l.fill.hasKeyframe(at: t)
        case .cornerRadius: return l.cornerRadius.hasKeyframe(at: t)
        case .positionZ: return l.transform.positionZ.hasKeyframe(at: t)
        case .rotationX: return l.transform.rotationX.hasKeyframe(at: t)
        case .rotationY: return l.transform.rotationY.hasKeyframe(at: t)
        }
    }

    func isAnimated(_ key: PropertyKey) -> Bool {
        guard let l = selectedLayer else { return false }
        switch key {
        case .position: return l.transform.position.isAnimated || l.transform.positionZ.isAnimated
        case .scale: return l.transform.scale.isAnimated
        case .rotation: return l.transform.rotation.isAnimated
        case .opacity: return l.transform.opacity.isAnimated
        case .anchor: return l.transform.anchor.isAnimated
        case .size: return l.size.isAnimated
        case .fill: return l.fill.isAnimated
        case .cornerRadius: return l.cornerRadius.isAnimated
        case .positionZ: return l.transform.positionZ.isAnimated
        case .rotationX: return l.transform.rotationX.isAnimated
        case .rotationY: return l.transform.rotationY.isAnimated
        }
    }

    func toggleKeyframe(_ key: PropertyKey) {
        guard let i = selectedIndex else { return }
        let t = currentTime
        mutate("Keyframe \(key.title)") { p in
            switch key {
            case .position, .positionZ:
                var tr = p.layers[i].transform
                let remove = tr.position.hasKeyframe(at: t) || tr.positionZ.hasKeyframe(at: t)
                if remove {
                    if tr.position.hasKeyframe(at: t) { tr.position.toggleKeyframe(at: t) }
                    if tr.positionZ.hasKeyframe(at: t) { tr.positionZ.toggleKeyframe(at: t) }
                } else {
                    tr.position.toggleKeyframe(at: t); tr.positionZ.toggleKeyframe(at: t)
                    tr.pairPositionKeys(previous: p.layers[i].transform, at: t)
                }
                p.layers[i].transform = tr
            case .scale: p.layers[i].transform.scale.toggleKeyframe(at: t)
            case .rotation: p.layers[i].transform.rotation.toggleKeyframe(at: t)
            case .opacity: p.layers[i].transform.opacity.toggleKeyframe(at: t)
            case .anchor: p.layers[i].transform.anchor.toggleKeyframe(at: t)
            case .size: p.layers[i].size.toggleKeyframe(at: t)
            case .fill: p.layers[i].fill.toggleKeyframe(at: t)
            case .cornerRadius: p.layers[i].cornerRadius.toggleKeyframe(at: t)
            case .rotationX: p.layers[i].transform.rotationX.toggleKeyframe(at: t)
            case .rotationY: p.layers[i].transform.rotationY.toggleKeyframe(at: t)
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func setInterpolation(_ interp: Interpolation) {
        guard let i = selectedIndex else { return }
        mutate("Easing") { p in
            p.layers[i].transform.position.setInterpolation(interp)
            p.layers[i].transform.scale.setInterpolation(interp)
            p.layers[i].transform.rotation.setInterpolation(interp)
            p.layers[i].transform.opacity.setInterpolation(interp)
            p.layers[i].transform.anchor.setInterpolation(interp)
            p.layers[i].size.setInterpolation(interp)
            p.layers[i].fill.setInterpolation(interp)
            p.layers[i].cornerRadius.setInterpolation(interp)
        }
    }

    /// Keyframe times of the selected layer for prev/next navigation.
    func jumpKeyframe(forward: Bool) {
        guard let l = selectedLayer else { return }
        let times = l.keyframeTimes
        let eps = 1e-4
        if forward, let t = times.first(where: { $0 > currentTime + eps }) { seek(t) }
        if !forward, let t = times.last(where: { $0 < currentTime - eps }) { seek(t) }
    }

    // MARK: Playback

    func seek(_ t: Double) {
        if previewRun != nil { pause() }
        currentTime = project.snapToFrame(t)
    }

    func stepFrame(_ delta: Int) {
        pause()
        seek(currentTime + Double(delta) * project.frameDuration)
    }

    func setPreviewBoundary(first: Bool) {
        let all = PreviewWorkArea().frames(duration: project.duration, fps: project.fps)
        guard !all.isEmpty, let frame = Int(exactly: (currentTime * project.fps).rounded()) else { return }
        clearRenderPreview()
        previewArea.setBoundary(first: first, frame: min(all.upperBound - 1, max(0, frame)))
    }

    func resetPreviewArea() {
        clearRenderPreview()
        previewArea = PreviewWorkArea()
    }

    func clearRenderPreview() {
        if previewRun != nil { pause() }
        moviePreview.clear()
        previewClearID &+= 1
        if usesMoviePreview { publishMovieProgress(0, complete: false) }
        if previewError != nil { previewError = nil }
    }

    private func failPreview(_ reason: RenderPreviewFailure) {
        pause()
        previewError = reason.message
    }

    private func prepareRenderPreview() {
        let area = previewFrames
        guard !area.isEmpty, canvasMode == .comp, live.project == nil, rigRestArtworkID == nil else {
            previewError = RenderPreviewFailure.unavailable.message
            return
        }
        previewError = nil
        let requested = Int((currentTime * project.fps).rounded())
        let frame = area.contains(requested) ? requested : area.lowerBound
        let request = RenderPreviewRun()
        request.startFrame = frame
        request.failed = { [weak self, weak request] reason in
            guard let self, let request, self.previewRun === request else { return }
            self.failPreview(reason)
        }
        if usesMoviePreview {
            let media = store.mediaFolder(for: compStack.first?.project.id ?? project.id)
            previewRun = request
            moviePreview.prepare(project, area: area, frame: frame, media: media, progress: { [weak self, weak request] p in
                guard let self, let request, self.previewRun === request else { return }
                self.publishMovieProgress(p, complete: false)
            }, ready: { [weak self, weak request] in
                guard let self, let request, self.previewRun === request else { return }
                self.publishMovieProgress(1, complete: true)
                self.currentTime = Double(frame) / self.project.fps
                self.startPlaybackClock()
            }, failed: { [weak self, weak request] reason in
                guard let self, let request, self.previewRun === request else { return }
                self.pause()
                self.previewError = reason
            })
            return
        }
        request.ready = { [weak self, weak request] in
            guard let self, let request, self.previewRun === request, !request.cancelled else { return }
            let media = self.store.mediaFolder(for: self.compStack.first?.project.id ?? self.project.id)
            self.renderedAudio.prepare(self.project, area: area, media: media, firstFrame: frame, ready: { [weak self, weak request] in
                guard let self, let request, self.previewRun === request, !request.cancelled else { return }
                self.currentTime = Double(frame) / self.project.fps
                self.startPlaybackClock()
            }, failed: { [weak request] in request?.failed(.audio) })
        }
        previewRun = request
    }

    func togglePlay() { isPlaying || preparingPreview ? pause() : play() }

    func play() {
        guard !isPlaying, !preparingPreview else { return }
        if renderPreviewEnabled { prepareRenderPreview(); return }
        if currentTime >= project.duration - project.frameDuration / 2 { currentTime = 0 }
        let pid = rootProject.id, st = store
        AudioPreview.shared.play(project, from: currentTime, mediaURL: { st.mediaURL($0, projectID: pid) })
        startPlaybackClock()
    }

    private func startPlaybackClock() {
        isPlaying = true
        playStartWall = CACurrentMediaTime()
        playStartTime = currentTime
        let link = CADisplayLink(target: DisplayLinkProxy { [weak self] in self?.tick() }, selector: #selector(DisplayLinkProxy.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: Float(min(120, max(30, project.fps))))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func pause() {
        if let previewRun {
            previewRun.cancel()
            self.previewRun = nil
            renderedAudio.stop()
            moviePreview.pause()
        }
        AudioPreview.shared.pause()
        if isPlaying { objectWillChange.send() }
        isPlaying = false
        displayLink?.invalidate()
        displayLink = nil
        currentTime = project.snapToFrame(currentTime)
    }

    private func tick() {
        var t = playStartTime + (CACurrentMediaTime() - playStartWall)
        if let request = previewRun {
            guard !request.cancelled else { return }
            let area = previewFrames
            let start = Double(area.lowerBound) / project.fps
            let end = Double(area.upperBound) / project.fps
            let audioTime: Double?
            do { audioTime = usesMoviePreview ? try moviePreview.time(start: start, end: end) : try renderedAudio.time() }
            catch { failPreview(.audio); return }
            if let audioTime { t = audioTime }
            if t >= end {
                guard loop else {
                    currentTime = Double(area.upperBound - 1) / project.fps
                    pause()
                    return
                }
                if audioTime != nil {
                    t = start
                    if usesMoviePreview { moviePreview.rewind { [weak request] in request?.failed(.read) } }
                    else { renderedAudio.restart(ready: {}, failed: { [weak request] in request?.failed(.audio) }) }
                } else {
                    t = start + (t - start).truncatingRemainder(dividingBy: end - start)
                }
                playStartTime = t
                playStartWall = CACurrentMediaTime()
            }
            let sample = max(area.lowerBound, min(area.upperBound - 1, Int((t * project.fps).rounded(.down))))
            let q = Double(sample) / project.fps
            if currentTime != q { currentTime = q }
            return
        }
        if t >= project.duration {
            if loop {
                t = t.truncatingRemainder(dividingBy: max(project.duration, 0.001))
                playStartWall = CACurrentMediaTime()
                playStartTime = t
            } else {
                currentTime = project.duration
                pause()
                return
            }
        }
        // Quantize to project frames so playback shows exactly the frames export will.
        let q = (t * project.fps).rounded(.down) / project.fps
        if q != currentTime { currentTime = q }
    }

    // MARK: Saving

    static let saveQueue = DispatchQueue(label: "awi.autosave", qos: .utility)

    private var saveGeneration = 0
    private func scheduleAutosave() {
        autosaveTask?.cancel(); saveGeneration += 1
        let generation = saveGeneration
        autosaveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
            guard !Task.isCancelled, let self, self.saveGeneration == generation else { return }
            let project = self.rootProject, store = self.store
            let snapshot = Date().timeIntervalSince(self.lastVersionSnapshot) > AppSettings.versionInterval
            let failure = await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
                Self.saveQueue.async {
                    do { try store.save(project, snapshotVersion: snapshot); continuation.resume(returning: nil) }
                    catch { continuation.resume(returning: "Changes could not be saved: " + error.localizedDescription) }
                }
            }
            guard !Task.isCancelled, self.saveGeneration == generation else { return }
            self.saveError = failure
            if failure == nil && snapshot { self.lastVersionSnapshot = Date() }
            // Keep the home-screen card current while editing (not only on close), at most every 30 s.
            if failure == nil, !self.isPlaying, Date().timeIntervalSince(self.lastThumbnailSave) > 30 { self.scheduleThumbnail(project,generation:generation) }
        }
    }

    private static let thumbnailQueue=DispatchQueue(label:"awi.project-thumbnail",qos:.utility)
    private var thumbnailWork:DispatchWorkItem?
    private func scheduleThumbnail(_ project:Project,generation:Int) {
        thumbnailWork?.cancel()
        lastThumbnailSave=Date()
        let time=Self.thumbnailTime(current:rootTime(currentTime),project:project),store=self.store
        let work=DispatchWorkItem { [weak self] in
            let done = DispatchSemaphore(value: 0)
            // A group/precomp recursively encodes its child composition. The default GCD worker stack
            // can overflow on the second encode in a debug build, even at thumbnail resolution.
            let renderer = Thread {
                defer { done.signal() }
                autoreleasepool {
                    guard let image = Renderer.shared?.renderImage(project: project, time: time, maxDimension: 360,
                            mediaURL: { store.mediaURL($0, projectID: project.id) }) else { return }
                    DispatchQueue.main.async { [weak self] in
                        if let self, self.saveGeneration != generation {
                            self.lastThumbnailSave = .distantPast
                            return
                        }
                        Self.saveQueue.async { store.saveThumbnail(image, for: project.id) }
                    }
                }
            }
            renderer.name = "AWIeffect Thumbnail Renderer"
            renderer.qualityOfService = .utility
            renderer.stackSize = 8 * 1024 * 1024
            renderer.start()
            // Keep thumbnail rendering serialized without blocking the editor or the save queue.
            done.wait()
        }
        thumbnailWork=work
        Self.thumbnailQueue.async(execute:work)
    }

    private var lastThumbnailSave = Date.distantPast

    /// Time the thumbnail shows: the playhead, kept inside the comp (the very end frame is often empty/black).
    nonisolated static func thumbnailTime(current: Double, project: Project) -> Double {
        let last = max(0, project.duration - project.frameDuration)
        return min(max(0, current), last)
    }

    /// Undo history belongs to one comp; switching comps starts a fresh history.
    func undoBarrier() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    /// Entering a pre-comp parks the parent's history; leaving it brings the history back.
    func pushUndoContext() {
        savedUndo.append((undoStack, redoStack))
        undoStack.removeAll(); redoStack.removeAll()
    }

    func popUndoContext() {
        guard let s = savedUndo.popLast() else { undoBarrier(); return }
        undoStack = s.undo; redoStack = s.redo
    }

    /// Leaving a group / pre-comp: brings the parent's history back and, when anything changed inside, records the
    /// whole inside session as ONE undo step on the parent (undo returns to `before`, redo re-applies the edits).
    func popUndoContext(committing label: String, before: Project, after: Project) {
        popUndoContext()
        guard before != after else { return }
        CrashReporter.note(label)
        undoStack.append((label, before))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    /// Value scrubbing / color dragging: one undo step per gesture (closes after a short pause), not one per event.
    func coalescedEdit(_ label: String, _ change: (inout Layer) -> Void) {
        beginEdit(label)
        mutateLayer(change)
        coalesceWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.endEdit() }
        coalesceWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    /// Project-level twin of `coalescedEdit` (scene background color drags etc.): one undo step per drag.
    func coalescedProjectEdit(_ label: String, _ change: (inout Project) -> Void) {
        beginEdit(label)
        mutate(label, change)
        coalesceWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.endEdit() }
        coalesceWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    func saveNow(thumbnail: Bool = false) {
        autosaveTask?.cancel(); saveGeneration += 1
        let snapshot = Date().timeIntervalSince(lastVersionSnapshot) > AppSettings.versionInterval
        let project = rootProject
        do {
            // Drain older queued snapshots before writing the newest project on close/export/retry.
            try Self.saveQueue.sync { try store.save(project, snapshotVersion: snapshot) }
            if snapshot { lastVersionSnapshot = Date() }
            saveError = nil
            if thumbnail { scheduleThumbnail(project, generation: saveGeneration) }
        } catch {
            saveError = "Changes could not be saved: " + error.localizedDescription
            NSLog("AWIeffect autosave failed: \(error)")
        }
    }

    func mediaURL(_ name: String) -> URL {
        store.mediaURL(name, projectID: compStack.first?.project.id ?? project.id)
    }
}

/// Breaks the CADisplayLink -> target retain cycle.
final class DisplayLinkProxy: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func fire() { action() }
}

// MARK: - Expressions

extension EditorState {
    func expression(_ key: PropertyKey) -> String? {
        guard let l = selectedLayer else { return nil }
        switch key {
        case .position: return l.transform.position.expression
        case .scale: return l.transform.scale.expression
        case .rotation: return l.transform.rotation.expression
        case .opacity: return l.transform.opacity.expression
        case .anchor: return l.transform.anchor.expression
        case .size: return l.size.expression
        case .fill: return l.fill.expression
        case .cornerRadius: return l.cornerRadius.expression
        case .positionZ: return l.transform.positionZ.expression
        case .rotationX: return l.transform.rotationX.expression
        case .rotationY: return l.transform.rotationY.expression
        }
    }

    func setExpression(_ key: PropertyKey, _ src: String?, enable: Bool = false) {
        guard let i = selectedIndex else { return }
        let e = (src?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? nil : src
        func apply<V: Interpolatable>(_ track: inout Animated<V>) {
            track.expression = e
            if enable, e != nil { track.expressionEnabled = true }
        }
        mutate(e == nil ? "Remove Expression" : "Expression") { p in
            switch key {
            case .position: apply(&p.layers[i].transform.position)
            case .scale: apply(&p.layers[i].transform.scale)
            case .rotation: apply(&p.layers[i].transform.rotation)
            case .opacity: apply(&p.layers[i].transform.opacity)
            case .anchor: apply(&p.layers[i].transform.anchor)
            case .size: apply(&p.layers[i].size)
            case .fill: apply(&p.layers[i].fill)
            case .cornerRadius: apply(&p.layers[i].cornerRadius)
            case .positionZ: apply(&p.layers[i].transform.positionZ)
            case .rotationX: apply(&p.layers[i].transform.rotationX)
            case .rotationY: apply(&p.layers[i].transform.rotationY)
            }
        }
    }

    func expressionError(_ key: PropertyKey) -> String? {
        guard let l = selectedLayer else { return nil }
        let name: String
        switch key {
        case .position, .scale, .rotation, .opacity, .anchor: name = key.rawValue
        case .size: name = "size"
        case .fill: name = "fill"
        case .cornerRadius: name = "cornerRadius"
        case .positionZ: name = "positionZ"
        case .rotationX: name = "rotationX"
        case .rotationY: name = "rotationY"
        }
        return ExpressionEngine.shared.error(for: "\(l.id)/\(name)")
    }
}

// MARK: - AE presets (.ffx)

extension EditorState {
    /// Applies the effects inside an After Effects preset to the selected layer. Returns the import report.
    @discardableResult
    func applyFFX(url: URL) -> ImportReport? {
        guard let i = selectedIndex else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = project.layers[i].size.staticValue
        guard let r = try? FFXImporter.load(url: url, layerSize: size) else { return nil }
        if !r.textAnimators.isEmpty, project.layers[i].text != nil {
            let start = max(project.layers[i].inPoint, currentTime)
            mutate("Apply Text Preset \(url.deletingPathExtension().lastPathComponent)") { p in
                p.layers[i].text?.animators += r.textAnimators.map { a in
                    var a = a
                    a.selector.start.keyframes = a.selector.start.keyframes.map { var k = $0; k.time += start; return k }
                    a.selector.end.keyframes = a.selector.end.keyframes.map { var k = $0; k.time += start; return k }
                    a.selector.offset.keyframes = a.selector.offset.keyframes.map { var k = $0; k.time += start; return k }
                    a.selector.amount.keyframes = a.selector.amount.keyframes.map { var k = $0; k.time += start; return k }
                    return a
                }
            }
        }
        if !r.effects.isEmpty {
            let start = project.layers[i].inPoint
            mutate("Apply Preset \(url.deletingPathExtension().lastPathComponent)") { p in
                // Shift preset keyframes so they start at the layer's in point.
                var fx = r.effects
                for k in fx.indices {
                    for (key, v) in fx[k].params {
                        if case .number(var a) = v, a.isAnimated {
                            for j in a.keyframes.indices { a.keyframes[j].time += start }
                            fx[k].params[key] = .number(a)
                        }
                    }
                }
                p.layers[i].effects += fx
            }
        }
        return r.report
    }
}


// MARK: - Draw Studio

extension EditorState {
    /// Engine for a new drawing (canvas = composition size) or the selected drawing layer.
    func makeDrawEngine(editing layer: Layer?, independentSource: Bool = false) -> DrawEngine? {
        // Work before scene transforms. A small projected layer must not become a tiny bitmap.
        if let layer, independentSource || layer.drawingID == nil,
           let info = Self.artworkSourceInfo(layer, project: project, frameTime: currentTime),
           let native = info.workingSize, layer.isActive(at: currentTime) {
            let source = Self.artworkSourceProject(project, layer: layer)
            let folder = store.mediaFolder(for: rootProject.id)
            let image: CGImage?
            if !layer.isGIFImage, case .image(let file, _, _) = layer.content, layer.cutout == nil,
               let raw = UIImage(contentsOfFile: folder.appendingPathComponent(file).path),
               raw.imageOrientation == .up, let cg = raw.cgImage, cg.width == native.0, cg.height == native.1 {
                image = cg
            } else if !layer.isGIFImage, case .image(let file, _, _) = layer.content, layer.cutout == nil,
                      let sourceFile = CGImageSourceCreateWithURL(folder.appendingPathComponent(file) as CFURL, nil),
                      let oriented = CGImageSourceCreateThumbnailAtIndex(sourceFile, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: max(native.0, native.1)
                      ] as CFDictionary) {
                image = oriented
            } else {
                image = Renderer.shared?.renderInspectorImage(project: source, time: currentTime, renderScale: 1,
                    mediaURL: { folder.appendingPathComponent($0) })?.cgImage
            }
            guard let image, let engine = DrawEngine(width: native.0, height: native.1),
                  let art = engine.activeLayer else { return nil }
            let bytes = CutoutBake.pixels(of: image, width: native.0, height: native.1)
            guard stride(from: 3, to: bytes.count, by: 4).contains(where: { bytes[$0] > 0 }) else { return nil }
            engine.placementSource = layer.id
            engine.sourceInfo = info
            art.name = layer.name + " · Source copy"
            engine.setBytes(bytes, of: art)
            if !independentSource {
                if case .video = layer.content { engine.referenceLayerID = art.id }
                if layer.isGIFImage { engine.referenceLayerID = art.id }
                engine.addLayer(name: "Paint")
            }
            return engine
        }
        if independentSource {
            guard let layer, layer.mediaFile != nil, let renderer = Renderer.shared,
                  layer.isActive(at: currentTime),
                  project.width > 0, project.height > 0, max(project.width, project.height) <= 8192,
                  project.width * project.height <= 12_000_000 else { return nil }
            let source = Self.artworkSourceProject(project, layer: layer)
            let folder = store.mediaFolder(for: rootProject.id)
            guard let image = renderer.renderInspectorImage(project: source, time: currentTime, renderScale: 1,
                mediaURL: { folder.appendingPathComponent($0) })?.cgImage else { return nil }
            let pixels = CutoutBake.pixels(of: image, width: project.width, height: project.height)
            guard stride(from: 3, to: pixels.count, by: 4).contains(where: { pixels[$0] > 0 }),
                  let engine = DrawEngine(width: project.width, height: project.height),
                  let art = engine.activeLayer else { return nil }
            art.name = layer.name + " · Source copy"
            engine.setBytes(pixels, of: art)
            return engine
        }
        if let id = layer?.drawingID {
            guard let e = DrawEngine.load(doc: id, folder: store.mediaFolder(for: rootProject.id),
                                          requireComplete: true) else {
                recoveryNotice = "This drawing is incomplete. Recover the draft from Art Studio Files or open a copy of the flattened source."
                return nil
            }
            return e
        }
        guard let e = DrawEngine(width: project.width, height: project.height) else { return nil }
        // Redraw on a photo / video frame: bring the layer in exactly where it sits in the scene.
        if let layer, layer.mediaFile != nil, let r = Renderer.shared {
            var solo = project
            solo.layers = Renderer.resolveParenting(project, time: currentTime).layers.filter { $0.id == layer.id }
            solo.background.a = 0
            let pid = rootProject.id, st = store
            if let img = r.renderImage(project: solo, time: currentTime, maxDimension: Double(max(project.width, project.height)),
                                       mediaURL: { st.mediaURL($0, projectID: pid) }) {
                e.importImage(img)
                if case .video = layer.content {
                    // Video frames are a tracing guide only: paint on the layer above.
                    e.referenceLayerID = e.layers.last?.id
                }
                if layer.isGIFImage { e.referenceLayerID = e.layers.last?.id }
                e.addLayer(name: "Paint")
            }
        }
        return e
    }

    nonisolated static func artworkSourceInfo(_ layer: Layer, project: Project? = nil, frameTime: Double? = nil) -> DrawSourceInfo? {
        switch layer.content {
        case .image(_, let w, let h):
            return DrawSourceInfo(width: w, height: h, frameTime: layer.isGIFImage ? frameTime : nil)
        case .video(_, let w, let h, _):
            return DrawSourceInfo(width: w, height: h, frameTime: frameTime)
        case .precomp(let id):
            guard let child = project?.precomps.first(where: { $0.id == id }) else { return nil }
            return DrawSourceInfo(width: child.width, height: child.height, frameTime: frameTime)
        default: return nil
        }
    }

    nonisolated static func artworkDimensions(_ layer: Layer) -> (Int, Int)? {
        artworkSourceInfo(layer)?.workingSize
    }

    nonisolated static func artworkSourceProject(_ project: Project, layer: Layer) -> Project {
        var solo = project
        solo.background = RGBA(0, 0, 0, 0)
        if let (w,h) = artworkSourceInfo(layer, project: project)?.workingSize {
            solo.width = w
            solo.height = h
            var raw = layer
            raw.transform = LayerTransform(position: Animated(solo.center))
            raw.size = Animated(Vec2(Double(w), Double(h)))
            raw.parentID = nil
            raw.groupID = nil
            raw.is3D = false
            raw.isVisible = true
            raw.isSolo = false
            raw.effects = []
            raw.masks = []
            raw.blendMode = .normal
            raw.trackMatte = .none
            raw.matteSourceID = nil
            solo.layers = [raw]
            return solo
        }
        // Keep the original hierarchy and other inputs needed for masks and placement.
        var path = Set([layer.id])
        var group = layer.groupID
        while let id = group, path.insert(id).inserted {
            group = project.layers.first(where: { $0.id == id })?.groupID
        }
        for i in solo.layers.indices {
            solo.layers[i].isSolo = path.contains(project.layers[i].id)
            if project.layers[i].camera?.affects2D == true { solo.layers[i].isVisible = false }
        }
        return solo
    }

    /// Every Art Studio layer becomes its own image layer, cropped tight and placed exactly where it was drawn
    /// (pivot at the part's center), ready to rotate / bend / wave — no exporting parts one by one.
    func finishDrawingParts(_ parts: [DrawEngine.PartPNG], canvas: CGSize? = nil, placement: Layer? = nil) throws {
        guard !parts.isEmpty else { throw DrawingOutputError.empty }
        let canvas = canvas ?? CGSize(width: project.width, height: project.height)
        let made = try parts.map { part in
            (part.name, try store.importMedia(data: part.png, ext: "png", into: rootProject.id), part.rect)
        }
        Renderer.shared?.clearImageCache()
        var firstID: UUID?
        mutate("Add \(made.count) Parts") { p in
            var insert: [Layer] = []
            for (title, file, r) in made {
                var l = p.makeLayer(name: title, content: .image(fileName: file, pixelWidth: Int(r.width), pixelHeight: Int(r.height)),
                                    size: Vec2(Double(r.width), Double(r.height)))
                l.fill = Animated(.white)
                // An older draft may have a different canvas after a project resize.
                // Keep every crop aligned with the centered full-size drawing.
                l.transform.position = Animated(Vec2(Double(r.midX) + (Double(p.width) - Double(canvas.width)) / 2,
                                                     Double(r.midY) + (Double(p.height) - Double(canvas.height)) / 2))
                l.tag = .teal
                insert.append(l)
                if firstID == nil { firstID = l.id }
            }
            if let source = placement {
                var parts = Project.new(name: source.name + " · Parts", width: Int(canvas.width), height: Int(canvas.height),
                                        fps: p.fps, duration: p.duration, background: RGBA(0,0,0,0))
                for i in insert.indices {
                    insert[i].transform.position = Animated(Vec2(Double(made[i].2.midX), Double(made[i].2.midY)))
                    insert[i].inPoint = 0
                    insert[i].outPoint = p.duration
                }
                parts.layers = insert
                var all = p.precomps
                all.append(parts)
                p.precomps = all
                var wrapper = p.makeLayer(name: parts.name, content: .precomp(id: parts.id), size: source.size.staticValue)
                Self.copyArtPlacement(source, to: &wrapper)
                firstID = wrapper.id
                p.layers.insert(wrapper, at: p.layers.firstIndex(where: { $0.id == source.id }) ?? 0)
            } else {
                p.layers.insert(contentsOf: insert, at: 0)
            }
        }
        if let firstID { selectedLayerID = firstID }
        redrawToken += 1
    }

    /// Saves the drawing and adds (or live-updates) its image layer so it sits exactly where it was drawn.
    /// Frame-by-frame drawing -> a pre-comp where each frame is an image held 1/fps (loops by extending it).
    func finishDrawingFrames(_ engine: DrawEngine, placement: Layer? = nil) throws {
        let pngs = engine.framePNGs()
        guard !pngs.isEmpty else { throw DrawingOutputError.empty }
        let fps = max(1, engine.fps)
        let files = try pngs.map { try store.importMedia(data: $0, ext: "png", into: rootProject.id) }
        Renderer.shared?.clearImageCache()
        let w = engine.width, h = engine.height
        let dur = Double(files.count) / fps
        var comp = Project.new(name: "Animation \(project.precomps.count + 1)", width: placement == nil ? project.width : w, height: placement == nil ? project.height : h,
                               fps: project.fps, duration: dur, background: RGBA(0, 0, 0, 0))
        for (k, f) in files.enumerated() {
            var l = comp.makeLayer(name: "Frame \(k + 1)", content: .image(fileName: f, pixelWidth: w, pixelHeight: h), size: Vec2(Double(w), Double(h)))
            l.fill = Animated(.white)
            l.inPoint = Double(k) / fps
            l.outPoint = Double(k + 1) / fps
            comp.layers.insert(l, at: 0)
        }
        let start = currentTime
        var newID = UUID()
        mutate("Add Animation") { p in
            var all = p.precomps; all.append(comp); p.precomps = all
            var pl = p.makeLayer(name: comp.name, content: .precomp(id: comp.id), size: Vec2(Double(p.width), Double(p.height)))
            if let placement { Self.copyArtPlacement(placement, to: &pl) }
            // An authored frame sequence gets its own playback clock.
            pl.inPoint = start
            pl.outPoint = start + dur
            if start + dur > p.duration { p.duration = start + dur }
            pl.sourceStart = 0
            pl.tag = p.nextContainerTag()
            newID = pl.id
            let index = placement.flatMap { original in p.layers.firstIndex { $0.id == original.id } }
            p.layers.insert(pl, at: index ?? 0)
        }
        selectedLayerID = newID
        redrawToken += 1
    }

    private static func copyArtPlacement(_ source: Layer, to layer: inout Layer) {
        layer.size = source.size
        layer.transform = source.transform
        layer.is3D = source.is3D
        layer.parentID = source.parentID
        layer.groupID = source.groupID
        layer.inPoint = source.inPoint
        layer.outPoint = source.outPoint
        layer.motionBlur = source.motionBlur
        layer.masks = source.masks
        layer.trackMatte = source.trackMatte
        layer.matteSourceID = source.matteSourceID
    }

    func finishDrawing(_ engine: DrawEngine, editing target: UUID?, output: DrawingOutput) throws {
        let canvas = CGSize(width: engine.width, height: engine.height)
        let linked = target.flatMap { id in project.layers.first { $0.id == id && $0.drawingID != nil } }
        // A time-specific paint pass must never flatten the original looping file.
        let isGIF = target.map { id in project.layers.contains { $0.id == id && $0.isGIFImage } } ?? false
        let existing = isGIF || (engine.reducedArtwork && linked == nil) ? nil : target
        let placement = linked ?? engine.placementSource.flatMap { id in project.layers.first { $0.id == id } }
        switch output {
        case .frames: try finishDrawingFrames(engine, placement: placement); return
        case .parts: try finishDrawingParts(engine.partPNGs(), canvas: canvas, placement: placement); return
        case .selected(let id):
            guard let part = engine.partPNG(for: id) else { throw DrawingOutputError.empty }
            try finishDrawingParts([part], canvas: canvas, placement: placement); return
        case .flattened: break
        }
        // Each edit gets a new document. Reusing the ID would change both
        // sides of a timeline undo and overwrite layers shared by duplicates.
        let docID = UUID()
        let folder = store.mediaFolder(for: rootProject.id)
        guard let png = engine.flattenedPNG() else { throw DrawingOutputError.empty }
        try engine.save(doc: docID, folder: folder)
        let file = "draw-\(docID.uuidString)-flat-\(UUID().uuidString.prefix(6)).png"
        try png.write(to: folder.appendingPathComponent(file), options: .atomic)
        Renderer.shared?.clearImageCache()
        let w = engine.width, h = engine.height
        if let id = existing, let i = project.layers.firstIndex(where: { $0.id == id }), project.layers[i].drawingID != nil {
            mutate("Edit Drawing") {
                $0.layers[i].content = .image(fileName: file, pixelWidth: w, pixelHeight: h)
                $0.layers[i].drawingID = docID
            }
        } else if let id = existing, let i = project.layers.firstIndex(where: { $0.id == id }),
                  case .image = project.layers[i].content, project.layers[i].cutout == nil {
            // A redrawn photo: becomes an editable drawing at canvas (= comp) placement.
            mutate("Redraw Image") { p in
                p.layers[i].content = .image(fileName: file, pixelWidth: w, pixelHeight: h)
                p.layers[i].drawingID = docID
                if placement != nil { return }
                p.layers[i].size = Animated(Vec2(Double(w), Double(h)))
                p.layers[i].transform = LayerTransform(position: Animated(p.center))
                p.layers[i].parentID = nil
            }
        } else {
            // A redrawn cutout already contains the rendered mask and effects.
            // Keep the source and its links intact and send a clean drawing above it.
            mutate("Add Drawing") { p in
                var l = p.makeLayer(name: "Drawing \(p.layers.count + 1)", content: .image(fileName: file, pixelWidth: w, pixelHeight: h),
                                    size: Vec2(Double(w), Double(h)))
                // Canvas == comp size, so 100% scale at the comp center lands exactly where it was drawn.
                if let placement { Self.copyArtPlacement(placement, to: &l) }
                l.drawingID = docID
                l.fill = Animated(.white)
                p.layers.insert(l, at: 0)
                selectedLayerID = l.id
            }
        }
        redrawToken += 1
    }
}


// MARK: - Beats & markers

extension EditorState {
    /// Detects beats in the selected audio/video layer and adds them as markers (comp time).
    func detectBeats(sensitivity: Double = 0.5, bpm: Double? = nil,
                     band: BeatDetector.Band = .full, attacks: Bool = false) {
        guard let layer = (selectedLayer?.hasAudio == true ? selectedLayer : nil) ?? project.layers.first(where: { $0.hasAudio }),
              let file = layer.mediaFile else { return }
        beatTask?.cancel()
        isDetectingBeats = true; beatStatus = "Analyzing audio..."
        let url = mediaURL(file), projectID = project.id
        let assistantMessage = AssistantEditOrigin.messageID
        beatTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var bounded = layer
                bounded.outPoint = min(layer.outPoint, layer.inPoint + 600)
                let source = try RetimedAudio.source(for: bounded, source: url, isCancelled: { Task.isCancelled })
                let samples = AudioAnalysis.samples(url: source.asset.url, sampleRate: 22050)
                let result = BeatDetector.analyze(samples: samples, sampleRate: 22050, sensitivity: sensitivity, bpm: bpm,
                                                  band: band, attacks: attacks)
                withExtendedLifetime(source) {}
                guard !Task.isCancelled else { return }
                let times = result.times.map { layer.inPoint + $0 }.filter { $0 >= max(0, layer.inPoint) && $0 < layer.outPoint }
                await MainActor.run {
                    guard !Task.isCancelled, let self else { return }
                    self.isDetectingBeats = false
                    guard self.project.id == projectID, self.project.layers.first(where: { $0.id == layer.id }) == layer else {
                        self.beatStatus = "The clip changed during analysis. Detect again to update its markers."
                        return
                    }
                    guard !times.isEmpty else {
                        self.beatStatus = "Nothing detected in this band. Existing markers are unchanged."
                        return
                    }
                    AssistantEditOrigin.$messageID.withValue(assistantMessage) {
                        self.mutate("Detect Beats") { p in
                            let oldAuto = Set((p.detectedBeatTimes ?? []).map { Int(($0 * 1000).rounded()) })
                            let manual = p.markers.filter { !oldAuto.contains(Int(($0 * 1000).rounded())) }
                            let manualSet = Set(manual.map { Int(($0 * 1000).rounded()) })
                            let automatic = Array(Set(times.map { ($0 * 1000).rounded() / 1000 })).filter { !manualSet.contains(Int(($0 * 1000).rounded())) }.sorted()
                            p.markers = manual + automatic
                            p.detectedBeatTimes = automatic.isEmpty ? nil : automatic
                        }
                    }
                    let tempo = result.bpm.map { "Suggested tempo: \(Int($0.rounded())) BPM. " } ?? ""
                    let limit = layer.outPoint - layer.inPoint > 600 ? " First 10 minutes analyzed." : ""
                    let kind = attacks ? "attacks" : "beats"
                    self.beatStatus = tempo + "\(times.count) \(kind) detected · \(band.rawValue)." + limit
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.isDetectingBeats = false; self?.beatStatus = error.localizedDescription }
            }
        }
    }

    func cancelBeatDetection() {
        beatTask?.cancel(); isDetectingBeats = false; beatStatus = "Detection cancelled."
    }

    /// Manual beat tap (works while playing).
    func tapMarker() { toggleBeatMarker() }

    func clearMarkers() { mutate("Clear Markers") { $0.markers = []; $0.detectedBeatTimes = nil } }

    /// Beat-sync script: a punch-in scale + shake hit on the selected layer at every marker.
    /// Scale punch on every beat inside the selected layer, added on top of its existing scale animation.
    func punchOnBeats(scaleAmount: Double = 12, decay: Double = 0.18) {
        guard let i = selectedIndex, !project.markers.isEmpty else { return }
        mutate("Punch on Beats") { p in
            let l = p.layers[i]
            p.layers[i].transform.scale = Self.punched(l.transform.scale, beats: p.markers, inPoint: l.inPoint, outPoint: l.outPoint,
                                                       amount: scaleAmount, decay: decay)
        }
    }

    /// Adds a punch (×(1+amount%) on the beat, back to the underlying value after `decay`) to an existing scale
    /// animation: every value comes from the original curve, so earlier scale keys keep their motion.
    nonisolated static func punched(_ original: Animated<Vec2>, beats: [Double], inPoint: Double, outPoint: Double,
                                    amount: Double, decay: Double) -> Animated<Vec2> {
        let beats = beats.filter { $0 >= inPoint && $0 < outPoint }.sorted()
        let factor = 1 + max(0, amount) / 100, decay = max(0.01, decay)
        var s = original
        for (k, m) in beats.enumerated() {
            let next = k + 1 < beats.count ? beats[k + 1] : .infinity
            let back = min(m + decay, next - 0.002)
            if m - 0.001 >= inPoint, original.keyframeIndex(at: m - 0.001) == nil {
                s.insertKeyframe(Keyframe(time: m - 0.001, value: original.value(at: m - 0.001), interpolation: .linear))
            }
            s.insertKeyframe(Keyframe(time: m, value: original.value(at: m) * factor, interpolation: .bezier,
                                      easeOut: EaseHandle(x: 0.1, y: 0.9), easeIn: .easyIn))
            if back > m + 0.001 {
                s.insertKeyframe(Keyframe(time: back, value: original.value(at: back), interpolation: .linear))
            }
        }
        return s
    }

    /// Adds a beat marker at the playhead, or removes the one already there. While playing it never pauses,
    /// so you can tap along with the music.
    func toggleBeatMarker() {
        let t = isPlaying ? currentTime : project.snapToFrame(currentTime)
        let tol = project.frameDuration * 1.5
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        mutate("Beat Marker") { p in
            if let i = p.markers.firstIndex(where: { abs($0 - t) < tol }) { p.markers.remove(at: i) } else { p.markers.append(t) }
        }
    }

    /// Individual opt-in also opens the master gate, without changing any other layer's switch.
    func setSelectedMotionBlur(_ enabled: Bool) {
        guard let id = selectedLayerID else { return }
        mutate("Layer Motion Blur") { p in
            guard let i = p.layers.firstIndex(where: { $0.id == id }) else { return }
            p.layers[i].motionBlur = enabled
            if enabled {
                p.motionBlurEnabled = true
                p.sharpLayerIDs?.removeAll { $0 == id }
            } else {
                var sharp = p.sharpLayerIDs ?? []
                if !sharp.contains(id) { sharp.append(id) }
                p.sharpLayerIDs = sharp
            }
        }
    }

    /// Nearest marker to `t` within `tolerance` seconds (timeline snapping).
    func snapToMarker(_ t: Double, tolerance: Double) -> Double {
        guard let m = project.markers.min(by: { abs($0 - t) < abs($1 - t) }), abs(m - t) <= tolerance else { return t }
        return m
    }
}
