import SwiftUI
import MetalKit
import PhotosUI

enum DrawTool: String, CaseIterable, Identifiable {
    case brush, eraser, smudge, blur, quickSelect, selectBrush, lasso, rectSelect, ellipseSelect, wand, fill, shape, pen, move, eyedropper
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .brush: return "paintbrush.pointed.fill"
        case .eraser: return "eraser.fill"
        case .smudge: return "hand.point.up.left.fill"
        case .blur: return "drop.circle"
        case .shape: return "square.on.circle"
        case .pen: return "point.topleft.down.to.point.bottomright.curvepath"
        case .selectBrush: return "sparkles"
        case .quickSelect: return "hand.draw"
        case .lasso: return "lasso"
        case .rectSelect: return "rectangle.dashed"
        case .ellipseSelect: return "circle.dashed"
        case .wand: return "wand.and.stars"
        case .fill: return "drop.fill"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .eyedropper: return "eyedropper"
        }
    }
    var title: String {
        switch self {
        case .selectBrush: return "AI Brush"
        case .quickSelect: return "Quick"
        case .move: return "Transform"
        case .pen: return "Vector"
        case .rectSelect: return "Rect"
        case .ellipseSelect: return "Ellipse"
        case .eyedropper: return "Picker"
        default: return rawValue.capitalized
        }
    }
    /// Strokes that use the size and opacity sliders.
    var usesBrush: Bool { [.brush, .eraser, .smudge, .blur, .selectBrush, .shape, .pen].contains(self) }
    static let selectionTools: [DrawTool] = [.wand, .lasso, .quickSelect, .selectBrush, .rectSelect, .ellipseSelect]
    var isSelection: Bool { [.quickSelect, .selectBrush, .lasso, .rectSelect, .ellipseSelect, .wand].contains(self) }
}

/// What the AI Brush does when the stroke ends.
enum SelectBrushSnap: String, CaseIterable, Identifiable {
    case edges, subject, none
    var id: String { rawValue }
    /// Whole Subject assists additions only. Removing stays local.
    func resolved(subtract: Bool) -> Self { subtract && self == .subject ? .none : self }
    var choice: String {
        switch self {
        case .edges: return "Snap to Edges for a part"
        case .subject: return "Whole Subject (Add only)"
        case .none: return "Exact Stroke for fine details"
        }
    }
    var title: String {
        switch self {
        case .edges: return "Snap to Edges"
        case .subject: return "Whole Subject"
        case .none: return "Exact Stroke"
        }
    }
}

enum DrawShapeKind: String, CaseIterable, Identifiable {
    case line, rectangle, ellipse
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        }
    }
}

/// Shared tool state between the SwiftUI chrome and the UIKit canvas.
final class DrawSession: ObservableObject {
    let engine: DrawEngine
    @Published var selectionLayer = false
    @Published var holdToPickColor = (UserDefaults.standard.object(forKey: "art.holdToPick") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(holdToPickColor, forKey: "art.holdToPick") }
    }
    @Published var pencilOnly = UserDefaults.standard.bool(forKey: "art.pencilOnly") {
        didSet { UserDefaults.standard.set(pencilOnly, forKey: "art.pencilOnly") }
    }
    @Published var historyTaps = (UserDefaults.standard.object(forKey: "art.historyTaps") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(historyTaps, forKey: "art.historyTaps") }
    }
    @Published var pickLayerOnly = false
    private(set) var beforePicker: DrawTool = .brush
    private(set) var toolEpoch: UInt64 = 0
    @Published var tool: DrawTool = .brush {
        didSet {
            toolEpoch &+= 1
            if tool == .eyedropper && oldValue != .eyedropper { beforePicker = oldValue }
            if oldValue == .move, tool != .move { engine.commitFloating() }
            if tool.isSelection { lastSelectionTool = tool }
            engine.strokeMode = tool == .smudge ? .smudge : (tool == .blur ? .blur : .paint)
            if tool == .smudge || tool == .blur { engine.brush = smudger }
            else if tool == .eraser { engine.brush = eraser }
            else { engine.brush = brush }
        }
    }
    var lastSelectionTool: DrawTool = .wand
    @Published var brushName = "Round"
    /// Smudge and blur share their own soft tip; opacity is their strength.
    @Published var smudger = Brush(kind: .pen, size: 40, opacity: 0.7, hardness: 0.3, stabilizer: 0.2) { didSet { if tool == .smudge || tool == .blur { engine.brush = smudger } } }
    @Published var shapeKind = DrawShapeKind.line
    @Published var shapeFilled = false
    /// Fit the canvas to the screen on the next frame.
    var fitRequested = false
    var actualPixelsRequested = false
    var viewingPercent = 100
    @Published var uniformScale = true
    @Published var brush = Brush() { didSet { if tool == .eraser || tool == .smudge || tool == .blur { return }; engine.brush = brush } }
    /// The eraser keeps its own size / opacity / shape (like ibis Paint).
    @Published var eraser = Brush(kind: .pen, size: 30, opacity: 1, hardness: 0.8, stabilizer: 0.2) { didSet { if tool == .eraser { engine.brush = eraser } } }
    /// Size / opacity sliders edit whichever brush the current tool uses.
    var activeBrush: Brush {
        get { tool == .eraser ? eraser : (tool == .smudge || tool == .blur ? smudger : brush) }
        set {
            if newValue.size != activeBrush.size { sizeChangedAt = CACurrentMediaTime() }
            if tool == .eraser { eraser = newValue } else if tool == .smudge || tool == .blur { smudger = newValue } else { brush = newValue }
        }
    }
    /// When the size slider last moved (the size circle shows in the middle for a moment).
    var sizeChangedAt: CFTimeInterval = 0
    @Published var fillTolerance = 0.12
    @Published var gapClose = 2
    @Published var lassoPoints: [SIMD2<Double>] = []
    /// Select Brush: remove from the selection instead of adding; snap brushed areas to the AI-detected subject.
    @Published var selectSubtract = false
    @Published var selectSnap = SelectBrushSnap.edges
    @Published var partBox = false
    @Published var penPath = PenPath()
    /// Lasso: freehand drag, or polygon (tap points, tap the first point to close).
    @Published var polygonLasso = false
    @Published var lassoFills = false
    /// Fill tool: fill, or erase the tapped area (Eraser Bucket).
    @Published var fillErase = false
    /// Wand: only connected pixels, or every matching color.
    @Published var wandContiguous = true
    /// Canvas background while drawing (never saved): 0 transparent checker, 1 color.
    @Published var bgMode = 0
    @Published var bgColor: RGBA = .white
    /// Selection display: 0 dim outside, 1 red quick mask, 2 marching ants only.
    @Published var selectionView = 0
    var lastBrushKind: BrushKind = .pen

    init(engine: DrawEngine) {
        self.engine = engine
        engine.brush = brush
    }
}

// MARK: - Canvas (UIKit for pressure + multi-touch)

final class DrawCanvasView: MTKView, MTKViewDelegate {
    var session: DrawSession!
    /// Canvas -> view transform.
    private var zoom: CGFloat = 1
    private var offset: CGPoint = .zero
    private var rotation: CGFloat = 0
    private var fitted = false
    private let handles = CAShapeLayer()
    private let penLine = CAShapeLayer()
    private let penOverlay = CAShapeLayer()
    private var shapeStart: SIMD2<Double>?
    private var shapeEnd: SIMD2<Double>?
    private let outline = CAShapeLayer()
    /// Brush / eraser size ring that follows the finger or Pencil.
    private let cursor = CAShapeLayer()
    private var cursorPoint: CGPoint?
    private var outlineView: [CGPoint] = []
    /// Transform handles.
    private enum TransformDrag { case move, scale, rotate }
    private var transformDrag: TransformDrag?
    private var transformStart: (translate: SIMD2<Double>, scale: SIMD2<Double>, rotation: Double, canvas: SIMD2<Double>)?
    /// Hold still on the canvas to pick a color (ibis Paint).
    private var holdPick: DispatchWorkItem?
    private func cancelHoldPick() { holdPick?.cancel(); holdPick = nil }

    init(session: DrawSession) {
        self.session = session
        super.init(frame: .zero, device: session.engine.device)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        clearColor = MTLClearColor(red: 0.13, green: 0.12, blue: 0.15, alpha: 1)
        delegate = self
        isMultipleTouchEnabled = true
        preferredFramesPerSecond = 120
        NotificationCenter.default.addObserver(self, selector: #selector(resignActive(_:)),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        addSubview(loupe)
        outline.fillColor = UIColor.clear.cgColor
        outline.strokeColor = UIColor.white.cgColor
        outline.lineWidth = 1.5
        outline.lineDashPattern = [6, 4]
        layer.addSublayer(outline)
        handles.fillColor = UIColor.white.withAlphaComponent(0.9).cgColor
        handles.strokeColor = UIColor(Theme.accentGlow).cgColor
        handles.fillRule = .nonZero
        handles.lineWidth = 1.5
        layer.addSublayer(handles)
        penLine.fillColor = UIColor.clear.cgColor
        penLine.strokeColor = UIColor(Theme.accentGlow).cgColor
        penLine.lineWidth = 1.5
        penOverlay.fillColor = UIColor.white.cgColor
        penOverlay.strokeColor = UIColor(Theme.accent).cgColor
        penOverlay.lineWidth = 1.5
        layer.addSublayer(penLine); layer.addSublayer(penOverlay)
        cursor.fillColor = UIColor.clear.cgColor
        cursor.strokeColor = UIColor.white.cgColor
        cursor.lineWidth = 1.2
        cursor.shadowColor = UIColor.black.cgColor
        cursor.shadowOpacity = 0.8
        cursor.shadowRadius = 1
        cursor.shadowOffset = .zero
        layer.addSublayer(cursor)
        // Apple Pencil hover (iPad): show the ring before touching down.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:)))
        addGestureRecognizer(hover)
    }
    required init(coder: NSCoder) { fatalError() }

    private var canvasSize: CGSize { CGSize(width: session.engine.width, height: session.engine.height) }

    private var userNavigated = false
    private var fittedBounds: CGSize = .zero

    private func fitIfNeeded() {
        if !userNavigated, fittedBounds != bounds.size { fitted = false }
        guard !fitted, bounds.width > 0 else { return }
        fittedBounds = bounds.size
        let s = min(bounds.width / canvasSize.width, bounds.height / canvasSize.height) * 0.94
        zoom = s
        offset = CGPoint(x: (bounds.width - canvasSize.width * s) / 2, y: (bounds.height - canvasSize.height * s) / 2)
        fitted = true
    }

    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        cursorPoint = (g.state == .began || g.state == .changed) ? g.location(in: self) : nil
    }

    /// The ring: brush size on screen, at the touch (or in the middle while the size slider moves).
    private func updateCursor() {
        let usesSize = session.tool.usesBrush && session.tool != .shape && session.tool != .pen
        let recent = CACurrentMediaTime() - session.sizeChangedAt < 0.9
        guard contact?.phase != .sampling, usesSize, let p = cursorPoint ?? (recent ? CGPoint(x: bounds.midX, y: bounds.midY) : nil) else { cursor.path = nil; return }
        let r = max(2, CGFloat(session.activeBrush.size / 2) * zoom)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if contact?.phase == .pending && contactTool == .brush && !contactSelection {
            cursor.fillColor = UIColor(Color(session.brush.color)).withAlphaComponent(session.brush.opacity).cgColor
        } else { cursor.fillColor = UIColor.clear.cgColor }
        cursor.path = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).cgPath
        cursor.strokeColor = (session.tool == .eraser ? UIColor.systemPink : UIColor.white).cgColor
        CATransaction.commit()
    }

    /// Live outline while making a lasso / rectangle / ellipse selection (view coordinates).
    private func showOutline(_ pts: [CGPoint], closed: Bool) {
        let path = UIBezierPath()
        guard let f = pts.first else { outline.path = nil; return }
        path.move(to: f)
        for p in pts.dropFirst() { path.addLine(to: p) }
        if closed { path.close() }
        outline.path = path.cgPath
    }

    private var viewport: DrawViewport { DrawViewport(size: canvasSize, zoom: zoom, rotation: rotation, offset: offset) }

    private func toCanvas(_ p: CGPoint) -> SIMD2<Double> { viewport.canvas(p) }

    private func updateShapeOutline() {
        guard let a = shapeStart, let b = shapeEnd else { return }
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        let path = session.tool == .ellipseSelect ? UIBezierPath(ovalIn: rect) : UIBezierPath(rect: rect)
        path.apply(viewport.transform)
        outline.path = path.cgPath
    }

    private func finishLasso() {
        if session.lassoFills { session.engine.fillLasso(session.lassoPoints, color: session.brush.color, opacity: session.brush.opacity) }
        else { session.engine.selectLasso(session.lassoPoints) }
        session.lassoPoints = []; outlineView = []; outline.path = nil
    }

    // MARK: Touches (single finger / Pencil = draw)

    private weak var drawingTouch: UITouch?

    private func pressure(_ t: UITouch) -> Double {
        t.type == .pencil && t.maximumPossibleForce > 0 ? Double(t.force / t.maximumPossibleForce) : 1
    }

    private struct Sample {
        let point: CGPoint
        let pressure: Double
        let time: TimeInterval
    }

    private var contact: DrawContact?
    private var firstSample: Sample?
    private var provisional: [Sample] = []
    private var contactTool = DrawTool.brush
    private var contactLayer: UUID?
    private var contactEpoch: UInt64 = 0
    private var contactRevision = 0
    private var contactSelection = false
    private var startPath: PenPath?
    private var fingers = DrawFingerSequence<ObjectIdentifier>()
    private var contacts: [ObjectIdentifier: UITouch] = [:]
    private var navigating = false
    private var navigation: DrawNavigation?
    private var fingerPan: (CGPoint, CGPoint)?
    private var freezeFingers = false
    private var sampleTicket = DrawSampleTicket()
    private var reading = false
    private var pendingRead: (CGPoint, Bool)?
    private let loupe = DrawPixelLoupe()

    private var validContact: Bool {
        contactTool == session.tool && contactEpoch == session.toolEpoch &&
        (contact?.phase == .drawing || contactRevision == session.engine.revision) &&
        contactLayer == session.engine.activeLayer?.id &&
        contactSelection == session.selectionLayer
    }

    private func sample(_ t: UITouch) -> Sample {
        Sample(point: t.location(in: self), pressure: pressure(t), time: t.timestamp)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type != .pencil {
            let id = ObjectIdentifier(t)
            contacts[id] = t
            fingers.add(id, at: t.location(in: self), time: t.timestamp)
        }
        if drawingTouch?.type == .pencil {
            freezeFingers = true
            fingers.disallowHistory()
            return
        }
        if let pencil = touches.first(where: { $0.type == .pencil }) {
            interruptContact()
            freezeFingers = true
            fingers.disallowHistory()
            navigation = nil
            startContact(pencil)
            return
        }
        guard !freezeFingers else { return }
        if contacts.count > 1 || navigating || (session.pencilOnly && session.tool != .eyedropper) {
            if contact?.phase == .drawing || contact?.phase == .sampling || session.tool == .eyedropper {
                fingers.disallowHistory()
            }
            interruptContact()
            navigating = true
            beginNavigation()
        } else if let t = touches.first {
            startContact(t)
        }
    }

    private func startContact(_ t: UITouch) {
        // Keep pinch and rotate available for inspection, never paint into
        // a live filter preview that Cancel would silently overwrite.
        guard !session.engine.isFiltering else { return }
        resetPicker()
        fitIfNeeded()
        drawingTouch = t
        contactTool = session.tool
        contactEpoch = session.toolEpoch
        contactRevision = session.engine.revision
        contactLayer = session.engine.activeLayer?.id
        contactSelection = session.selectionLayer
        let first = sample(t)
        firstSample = first
        contact = DrawContact(at: first.point, picker: contactTool == .eyedropper,
                              hold: session.holdToPickColor && t.type == .direct && contactTool == .brush && !contactSelection,
                              pencil: t.type == .pencil)
        if contact?.phase == .sampling {
            queuePick(at: first.point, final: false)
            return
        }
        cursorPoint = first.point
        if contact?.phase == .drawing {
            beginTool(first)
        } else if contact?.canHold == true {
            let work = DispatchWorkItem { [weak self, weak t] in
                guard let self, let t, self.drawingTouch === t, self.validContact,
                      self.contact?.hold() == true else { return }
                self.cursorPoint = nil
                self.provisional.removeAll(keepingCapacity: true)
                self.fingers.disallowHistory()
                self.queuePick(at: t.location(in: self), final: false)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            holdPick = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for t in touches where t.type != .pencil {
            for c in event?.coalescedTouches(for: t) ?? [t] {
                fingers.update(ObjectIdentifier(t), at: c.location(in: self))
            }
        }
        if navigating && !freezeFingers { updateNavigation(); return }
        guard let t = touches.first(where: { $0 === drawingTouch }), let first = firstSample else { return }
        guard validContact else { interruptContact(); return }
        if contactTool == .fill || contactTool == .wand { return }
        if contact?.phase == .sampling {
            queuePick(at: t.location(in: self), final: false)
            return
        }
        cursorPoint = t.location(in: self)
        for c in event?.coalescedTouches(for: t) ?? [t] {
            let point = sample(c)
            if contact?.phase == .pending {
                if contact?.move(to: point.point) == true {
                    cancelHoldPick()
                    fingers.disallowHistory()
                    beginTool(first)
                    for previous in provisional { moveTool(previous) }
                    provisional.removeAll(keepingCapacity: true)
                } else {
                    if provisional.count < 128 { provisional.append(point) }
                    continue
                }
            }
            if contact?.phase == .drawing { moveTool(point) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let t = touches.first(where: { $0 === drawingTouch }), let first = firstSample {
            cancelHoldPick()
            if validContact {
                if contact?.phase == .sampling {
                    queuePick(at: t.location(in: self), final: true)
                } else {
                    if contact?.phase == .pending { beginTool(first) }
                    endTool(sample(t))
                }
                clearContact()
            } else { interruptContact() }
        }
        removeContacts(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if touches.contains(where: { $0 === drawingTouch }) { interruptContact() }
        removeContacts(touches, cancelled: true)
    }

    private func removeContacts(_ touches: Set<UITouch>, cancelled: Bool) {
        if cancelled { fingers.disallowHistory() }
        for t in touches where t.type != .pencil {
            let id = ObjectIdentifier(t)
            contacts.removeValue(forKey: id)
            let action = fingers.lift(id, at: t.location(in: self), time: t.timestamp)
            if session.historyTaps && !freezeFingers && navigating {
                switch action {
                case .undo: session.engine.undo()
                case .redo: session.engine.redo()
                case nil: break
                }
            }
        }
        if contacts.isEmpty, drawingTouch?.type != .pencil {
            navigating = false
            freezeFingers = false
            navigation = nil
            fingerPan = nil
        } else if navigating && !freezeFingers {
            beginNavigation()
        }
    }

    private func clearContact() {
        cancelHoldPick()
        drawingTouch = nil
        cursorPoint = nil
        contact = nil
        firstSample = nil
        startPath = nil
        provisional.removeAll(keepingCapacity: true)
    }

    private func interruptContact() {
        resetPicker()
        if contact?.phase == .drawing {
            let engine = session.engine
            switch contactTool {
            case .brush, .eraser:
                if contactSelection { engine.cancelSelectStroke() }
                else { engine.interruptStroke() }
            case .smudge, .blur: engine.interruptStroke()
            case .selectBrush: engine.cancelSelectStroke()
            case .quickSelect: engine.cancelQuickSelect()
            case .pen:
                if let startPath, validContact { session.penPath = startPath }
                penDrag = nil
            case .lasso: if !session.polygonLasso { session.lassoPoints = [] }
            default: break
            }
        }
        clearContact()
        transformDrag = nil; transformStart = nil
        outlineView = []; outline.path = nil
        shapeStart = nil; shapeEnd = nil
    }

    @objc private func resignActive(_ note: Notification) { cancelCanvasInput() }

    private func cancelCanvasInput() {
        interruptContact()
        contacts.removeAll()
        fingers = DrawFingerSequence()
        navigation = nil
        fingerPan = nil
        navigating = false
        freezeFingers = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelCanvasInput() }
    }

    private func beginTool(_ input: Sample) {
        let p = toCanvas(input.point)
        let e = session.engine
        switch contactTool {
        case .smudge, .blur:
            e.erasing = false
            e.beginStroke(at: p, pressure: 1, timestamp: input.time)
        case .shape:
            shapeStart = p; shapeEnd = p
        case .brush, .eraser:
            if contactSelection {
                e.beginSelectStroke(at: p, radius: session.activeBrush.size / 2, subtract: session.tool == .eraser)
                return
            }
            e.erasing = session.tool == .eraser
            e.brush = session.tool == .eraser ? session.eraser : session.brush
            e.beginStroke(at: p, pressure: input.pressure, timestamp: input.time)
        case .rectSelect, .ellipseSelect:
            shapeStart = p; shapeEnd = p
        case .selectBrush: e.beginSelectStroke(at: p, radius: session.brush.size / 2, subtract: session.selectSubtract)
        case .quickSelect: e.beginQuickSelect(at: p, subtract: session.selectSubtract, reach: 60 / Double(zoom) + 40, radius: session.brush.size / 2)
        case .pen: startPath = session.penPath; penBegan(at: input.point)
        case .lasso:
            if session.polygonLasso {
                // Polygon lasso: points are added on lift; nothing to start here.
                break
            }
            session.lassoPoints = [p]
            outlineView = [input.point]
        case .wand: e.selectWand(at: p, tolerance: session.fillTolerance, contiguous: session.wandContiguous, gapClose: session.gapClose)
        case .fill:
            if session.fillErase { e.eraseFill(at: p, tolerance: session.fillTolerance, gapClose: session.gapClose) }
            else { e.fill(at: p, tolerance: session.fillTolerance, gapClose: session.gapClose) }
        case .eyedropper: break
        case .move:
            guard e.beginFloating(), let f = e.floating else { return }
            let v = input.point
            let corners = f.corners.map(viewport.view)
            let top = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
            let center = viewport.view(f.pivot + f.translate)
            let away = hypot(top.x - center.x, top.y - center.y)
            let knob = away > 0 ? CGPoint(x: top.x + (top.x - center.x) / away * 34, y: top.y + (top.y - center.y) / away * 34) : top
            if hypot(v.x - knob.x, v.y - knob.y) < 30 { transformDrag = .rotate }
            else if corners.contains(where: { hypot(v.x - $0.x, v.y - $0.y) < 30 }) { transformDrag = .scale }
            else { transformDrag = .move }
            transformStart = (f.translate, f.scale, f.rotation, p)
        }
    }

    private func moveTool(_ input: Sample) {
        let moved = input.point
        let p = toCanvas(moved)
        switch contactTool {
        case .smudge, .blur:
            session.engine.continueStroke(to: p, pressure: 1, timestamp: input.time)
        case .shape:
            shapeEnd = p
            showShapePreview()
        case .move:
            updateTransform(to: p)
        case .pen:
            penMoved(to: moved)
        case .brush, .eraser:
            if contactSelection { session.engine.continueSelectStroke(to: p) }
            else { session.engine.continueStroke(to: p, pressure: input.pressure, timestamp: input.time) }
        case .lasso where !session.polygonLasso:
            session.lassoPoints.append(p)
            outlineView.append(moved)
            showOutline(outlineView, closed: false)
        case .quickSelect:
            session.engine.continueQuickSelect(to: p)
        case .rectSelect, .ellipseSelect:
            shapeEnd = p
            updateShapeOutline()
        case .selectBrush:
            session.engine.continueSelectStroke(to: p)
        default: break
        }
    }

    private func endTool(_ input: Sample) {
        switch contactTool {
        case .smudge, .blur: session.engine.endStroke(at: toCanvas(input.point), pressure: 1, timestamp: input.time)
        case .shape:
            if let a = shapeStart {
                session.engine.brush = session.brush
                session.engine.erasing = false
                session.engine.drawShape(shapePoints(a, toCanvas(input.point)), filled: session.shapeFilled)
            }
            shapeStart = nil; shapeEnd = nil; outline.path = nil
        case .brush, .eraser:
            if contactSelection { session.engine.endSelectStroke(snapToSubject: false) }
            else { session.engine.endStroke(at: toCanvas(input.point), pressure: input.pressure, timestamp: input.time) }
        case .selectBrush:
            let snap = session.selectSnap.resolved(subtract: session.selectSubtract)
            session.engine.endSelectStroke(snapToSubject: snap == .subject, snapToEdges: snap == .edges)
        case .lasso where session.polygonLasso:
            let v = input.point
            // Tap near the first point (or with 2+ points, a quick second tap there) closes the shape.
            if let first = session.lassoPoints.first.map(viewport.view), session.lassoPoints.count >= 3, hypot(v.x - first.x, v.y - first.y) < 24 {
                finishLasso()
            } else {
                session.lassoPoints.append(toCanvas(v)); outlineView.append(v)
                showOutline(outlineView, closed: false)
            }
        case .lasso:
            finishLasso()
        case .quickSelect: session.engine.endQuickSelect()
        case .rectSelect, .ellipseSelect:
            if let a = shapeStart {
                let end = toCanvas(input.point)
                if session.tool == .rectSelect && session.partBox { session.engine.selectPart(a, end) }
                else { session.engine.selectShape(a, end, ellipse: session.tool == .ellipseSelect) }
            }
            shapeStart = nil; shapeEnd = nil
            outline.path = nil
        case .move: transformDrag = nil; transformStart = nil
        case .pen: penDrag = nil
        default: break
        }
    }

    // MARK: Vector path (tap for a corner, tap and pull for a curve, drag a point or handle to reshape)

    private enum PenDrag { case point(Int), handle(Int), newHandle(Int) }
    private var penDrag: PenDrag?

    private func penBegan(at v: CGPoint) {
        var path = session.penPath
        // Handles first: they sit on top of the points.
        for (i, a) in path.anchors.enumerated() where a.handle != .zero {
            let h = viewport.view(a.point + a.handle)
            if hypot(v.x - h.x, v.y - h.y) < 22 { penDrag = .handle(i); return }
        }
        for (i, a) in path.anchors.enumerated() {
            let q = viewport.view(a.point)
            if hypot(v.x - q.x, v.y - q.y) < 22 {
                if i == 0, path.anchors.count > 2, !path.closed { path.closed = true; session.penPath = path; return }
                penDrag = .point(i); return
            }
        }
        guard !path.closed else { return }
        path.anchors.append(PenAnchor(point: toCanvas(v)))
        session.penPath = path
        penDrag = .newHandle(path.anchors.count - 1)
    }

    private func penMoved(to v: CGPoint) {
        guard let drag = penDrag else { return }
        let p = toCanvas(v)
        var path = session.penPath
        switch drag {
        case .point(let i) where path.anchors.indices.contains(i): path.anchors[i].point = p
        case .handle(let i) where path.anchors.indices.contains(i): path.anchors[i].handle = p - path.anchors[i].point
        case .newHandle(let i) where path.anchors.indices.contains(i):
            let pull = p - path.anchors[i].point
            // A small wobble while tapping stays a sharp corner.
            path.anchors[i].handle = simd_length(pull) * Double(zoom) < 10 ? .zero : pull
        default: return
        }
        session.penPath = path
    }

    private func updatePenOverlay() {
        guard session.tool == .pen, !session.penPath.isEmpty else { if session.tool == .pen { penOverlay.path = nil; penLine.path = nil }; return }
        let line = UIBezierPath(), dots = UIBezierPath()
        let points = session.penPath.flattened(step: 6).map(viewport.view)
        if let f = points.first { line.move(to: f); points.dropFirst().forEach { line.addLine(to: $0) } }
        for a in session.penPath.anchors {
            let q = viewport.view(a.point)
            dots.append(UIBezierPath(rect: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)))
            if a.handle != .zero {
                let h1 = viewport.view(a.point + a.handle), h2 = viewport.view(a.point - a.handle)
                line.move(to: h2); line.addLine(to: h1)
                dots.append(UIBezierPath(ovalIn: CGRect(x: h1.x - 6, y: h1.y - 6, width: 12, height: 12)))
            }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        penLine.path = line.cgPath; penOverlay.path = dots.cgPath
        CATransaction.commit()
    }

    private func updateTransform(to p: SIMD2<Double>) {
        guard let f = session.engine.floating, let start = transformStart, let drag = transformDrag else { return }
        let pivot = f.pivot + start.translate
        switch drag {
        case .move: f.translate = start.translate + (p - start.canvas)
        case .scale:
            let from = simd_length(start.canvas - pivot), to = simd_length(p - pivot)
            if session.uniformScale {
                if from > 1 { f.scale = start.scale * max(0.02, to / from) }
            } else {
                let c = cos(start.rotation), s = sin(start.rotation)
                func local(_ point: SIMD2<Double>) -> SIMD2<Double> {
                    let v = point - pivot
                    return SIMD2(v.x * c + v.y * s, -v.x * s + v.y * c)
                }
                let initial = local(start.canvas), current = local(p)
                for axis in 0..<2 where abs(initial[axis]) > 0.5 {
                    f.scale[axis] = start.scale[axis] * max(0.02, current[axis] / initial[axis])
                }
            }
            for axis in 0..<2 {
                let sign = f.scale[axis] < 0 ? -1.0 : 1.0
                f.scale[axis] = sign * min(64, max(0.01, abs(f.scale[axis])))
            }
        case .rotate:
            let a = p - pivot, b = start.canvas - pivot
            f.rotation = start.rotation + atan2(a.y, a.x) - atan2(b.y, b.x)
        }
        session.engine.updateFloating()
    }

    private func updateTransformBox() {
        guard session.tool == .move, let f = session.engine.floating else { handles.path = nil; return }
        let c = f.corners.map(viewport.view)
        let top = CGPoint(x: (c[0].x + c[1].x) / 2, y: (c[0].y + c[1].y) / 2)
        let center = viewport.view(f.pivot + f.translate)
        let away = max(1, hypot(top.x - center.x, top.y - center.y))
        let knob = CGPoint(x: top.x + (top.x - center.x) / away * 34, y: top.y + (top.y - center.y) / away * 34)
        let path = UIBezierPath()
        path.move(to: c[0]); c.dropFirst().forEach { path.addLine(to: $0) }; path.close()
        path.move(to: top); path.addLine(to: knob)
        for q in c { path.append(UIBezierPath(rect: CGRect(x: q.x - 6, y: q.y - 6, width: 12, height: 12))) }
        path.append(UIBezierPath(ovalIn: CGRect(x: knob.x - 7, y: knob.y - 7, width: 14, height: 14)))
        path.append(UIBezierPath(ovalIn: CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        handles.path = path.cgPath
        CATransaction.commit()
    }

    private func shapePoints(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> [SIMD2<Double>] {
        switch session.shapeKind {
        case .line: return [a, b]
        case .rectangle: return [a, SIMD2(b.x, a.y), b, SIMD2(a.x, b.y), a]
        case .ellipse:
            let c = (a + b) / 2, r = (b - a) / 2
            return (0...96).map { i in
                let t = Double(i) / 96 * 2 * .pi
                return c + SIMD2(cos(t) * r.x, sin(t) * r.y)
            }
        }
    }

    private func showShapePreview() {
        guard let a = shapeStart, let b = shapeEnd else { return }
        showOutline(shapePoints(a, b).map(viewport.view), closed: false)
    }

    private func resetPicker() {
        sampleTicket.invalidate()
        pendingRead = nil
        loupe.isHidden = true
    }

    private func queuePick(at location: CGPoint, final: Bool) {
        pendingRead = (location, final)
        runPick()
    }

    private func runPick() {
        guard !reading, let (location, final) = pendingRead else { return }
        pendingRead = nil
        reading = true
        let ticket = sampleTicket.generation
        let layer = session.engine.activeLayer?.id
        let revision = session.engine.revision
        let tool = session.tool
        let old = session.brush.color
        let toolEpoch = session.toolEpoch
        let layerOnly = session.pickLayerOnly
        DrawPixelCrop.read(engine: session.engine, layerOnly: layerOnly, point: toCanvas(location)) { [weak self] crop in
            guard let self else { return }
            self.reading = false
            defer { self.runPick() }
            guard self.sampleTicket.accepts(ticket), self.session.tool == tool, self.session.toolEpoch == toolEpoch,
                  self.session.engine.activeLayer?.id == layer, self.session.engine.revision == revision,
                  self.session.brush.color == old, self.session.pickLayerOnly == layerOnly else {
                if self.sampleTicket.accepts(ticket) { self.resetPicker() }
                return
            }
            self.loupe.display(crop, oldColor: old, at: location, in: self.bounds)
            if final {
                if let color = crop?.color {
                    self.session.brush.color = color
                    self.loupe.isHidden = true
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                        guard let self, self.sampleTicket.accepts(ticket) else { return }
                        self.loupe.isHidden = true
                    }
                }
                if tool == .eyedropper { self.session.tool = self.session.beforePicker }
            }
        }
    }

    // MARK: Navigation gestures

    private func beginNavigation() {
        navigation = nil
        fingerPan = nil
        let points = fingers.ids.compactMap { contacts[$0]?.location(in: self) }
        if points.count >= 2 {
            navigation = DrawNavigation(start: viewport, a: points[0], b: points[1])
        } else if let point = points.first, session.pencilOnly {
            fingerPan = (point, offset)
        }
    }

    private func updateNavigation() {
        let points = fingers.ids.compactMap { contacts[$0]?.location(in: self) }
        if let navigation, points.count >= 2 {
            let state = navigation.view(a: points[0], b: points[1])
            zoom = state.zoom
            rotation = state.rotation
            offset = state.offset
            userNavigated = true
        } else if let (from, base) = fingerPan, let point = points.first {
            offset = CGPoint(x: base.x + point.x - from.x, y: base.y + point.y - from.y)
            userNavigated = true
        }
    }

    // MARK: Rendering

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        if session.fitRequested { fitted = false; userNavigated = false; rotation = 0; session.fitRequested = false }
        fitIfNeeded()
        if session.actualPixelsRequested {
            let mid = CGPoint(x: bounds.midX, y: bounds.midY)
            let anchor = toCanvas(mid)
            zoom = 1 / max(1, contentScaleFactor)
            let mapped = viewport.view(anchor)
            offset.x += mid.x - mapped.x
            offset.y += mid.y - mapped.y
            session.actualPixelsRequested = false
            userNavigated = true
        }
        session.viewingPercent = Int((zoom * contentScaleFactor * 100).rounded())
        if drawingTouch != nil && !validContact { interruptContact() }
        updateCursor()
        updateTransformBox()
        updatePenOverlay()
        if session.tool != .pen, penLine.path != nil { penLine.path = nil; penOverlay.path = nil }
        if session.tool == .rectSelect || session.tool == .ellipseSelect { updateShapeOutline() }
        if session.tool == .lasso, !session.lassoPoints.isEmpty {
            showOutline(session.lassoPoints.map(viewport.view), closed: false)
        }
        let e = session.engine
        guard let cb = e.queue.makeCommandBuffer(), let rpd = currentRenderPassDescriptor, let drawable = currentDrawable else { return }
        e.encodeComposite(cb)
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rpd) else { return }
        // Canvas quad in NDC (rotation applied by rotating the viewport-sized quad corners on the CPU).
        let w = bounds.width, h = bounds.height
        func ndc(_ p: CGPoint) -> SIMD2<Float> { SIMD2(Float(p.x / w * 2 - 1), Float(1 - p.y / h * 2)) }
        let corners = [SIMD2(0.0, Double(canvasSize.height)), SIMD2(Double(canvasSize.width), Double(canvasSize.height)),
                       SIMD2(0.0, 0.0), SIMD2(Double(canvasSize.width), 0.0)].map { ndc(viewport.view($0)) }
        var opts = SIMD4<Float>(e.hasSelection ? 1 : 0, Float(session.bgMode), Float(session.selectionView),
                                Float(CACurrentMediaTime().truncatingRemainder(dividingBy: 1000)))
        var bg = session.bgColor.simd
        enc.setRenderPipelineState(e.displayPSO)
        corners.withUnsafeBufferPointer { enc.setVertexBytes($0.baseAddress!, length: MemoryLayout<SIMD2<Float>>.stride * 4, index: 0) }
        enc.setFragmentTexture(e.canvas, index: 0)
        enc.setFragmentTexture(e.selection, index: 1)
        enc.setFragmentBytes(&opts, length: 16, index: 0)
        enc.setFragmentBytes(&bg, length: 16, index: 1)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

struct DrawCanvas: UIViewRepresentable {
    let session: DrawSession
    func makeUIView(context: Context) -> DrawCanvasView { DrawCanvasView(session: session) }
    func updateUIView(_ v: DrawCanvasView, context: Context) {}
}

// MARK: - Studio chrome

struct DrawStudioView: View {
    @StateObject var session: DrawSession
    @ObservedObject var engine: DrawEngine
    let onDone: (DrawingOutput) -> Void
    let onCancel: () -> Void
    let onFiles: () -> Void
    let onCheckpoint: () -> Void
    let onToolsReady: (DrawSession) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var exportedLayer: SharedFile?
    @State private var outputError: String?
    @State private var canvasInfo: String?
    @State private var reviewSourceSize = false
    @State private var showDimensions = false
    @State private var objectWidth = ""
    @State private var objectHeight = ""
    @State private var objectAngle = ""
    @State private var showLayers = false
    @State private var showBrushes = false
    @State private var photo: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var filtering = false
    @State private var filter = DrawFilter()
    @State private var filterControl = 0
    @State private var showRefine = false
    @State private var showRepairHelp = false
    @State private var showTransformValues = false
    @State private var transformX = ""
    @State private var transformY = ""
    @State private var transformScale = ""
    @State private var playTimer: Timer?

    init(engine: DrawEngine, onDone: @escaping (DrawingOutput) -> Void, onCancel: @escaping () -> Void,
         onFiles: @escaping () -> Void, onCheckpoint: @escaping () -> Void, onToolsReady: @escaping (DrawSession) -> Void) {
        _session = StateObject(wrappedValue: DrawSession(engine: engine))
        self.engine = engine
        self.onDone = onDone
        self.onCancel = onCancel
        self.onFiles = onFiles
        self.onCheckpoint = onCheckpoint
        self.onToolsReady = onToolsReady
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar.disabled(filtering)
            ZStack(alignment: .leading) {
                DrawCanvas(session: session)
                if session.tool.usesBrush { sideSliders.padding(.leading, 8) }
                if session.selectionLayer { selectionLayerBadge }
                if showLayers {
                    HStack {
                        Spacer()
                        LayersPanel(session: session, engine: engine,
                                    sendLayer: { send(.selected($0)) }, exportLayer: exportSelected)
                            .frame(width: 270).padding(8)
                    }
                    .transition(.move(edge: .trailing))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.stroke).allowsHitTesting(false))
            .padding(.horizontal, 8)
            if engine.animating { animationBar.disabled(filtering) }
            contextPanel
            dock.disabled(filtering)
        }
        .background(Theme.shell.ignoresSafeArea())
        .onAppear {
            onToolsReady(session)
            reviewSourceSize = engine.reducedArtwork
        }
        .alert("Use a smaller working copy?", isPresented: $reviewSourceSize) {
            Button("Edit Copy") {}
            Button("Close", role: .cancel) { onCancel() }
        } message: {
            Text(resolutionSummary + "\nSending this working copy keeps the original source intact.")
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: showLayers)
        .awiSheet(isPresented: $showBrushes) { BrushPicker(session: session).presentationDetents([.medium, .large]) }
        .awiSheet(isPresented: $showRefine) { SelectionRefineSheet(session: session).presentationDetents([.medium, .large]) }
        .onDisappear { playTimer?.invalidate(); engine.cancelSubjectSelection() }
        .task(id: engine.revision) {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            onCheckpoint()
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { onCheckpoint() } }
        .onChange(of: engine.fps) { _, _ in onCheckpoint() }
        .sheet(item: $exportedLayer) { file in ActivitySheet(items: [file.url]) }
        .alert("Drawing Output", isPresented: Binding(get: { outputError != nil }, set: { if !$0 { outputError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(outputError ?? "") }
        .alert("Art Studio", isPresented: Binding(get: { canvasInfo != nil }, set: { if !$0 { canvasInfo = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(canvasInfo ?? "") }
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) {
                    await MainActor.run { engine.importImage(img, recordHistory: true) }
                }
                photo = nil
            }
        }
    }

    private var selectionLayerBadge: some View {
        VStack {
            Button { session.selectionLayer = false } label: {
                Label("Painting the selection. Tap to leave", systemImage: "square.dashed.inset.filled")
                    .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(Theme.accent)).foregroundStyle(.white)
            }
            .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func send(_ output: DrawingOutput) { engine.commitFloating(); onDone(output) }

    private func exportSelected(_ id: UUID) {
        engine.commitFloating()
        do {
            guard let part = engine.partPNG(for: id) else { throw DrawingOutputError.empty }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = part.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
            let url = folder.appendingPathComponent((name.isEmpty ? "Artwork" : name) + ".png")
            try part.png.write(to: url, options: .atomic)
            exportedLayer = SharedFile(url: url)
        } catch { outputError = error.localizedDescription }
    }

    private var topBar: some View {
        HStack(spacing: 2) {
            iconButton("xmark") { engine.commitFloating(); onCancel() }.accessibilityLabel("Close Art Studio")
            iconButton("arrow.uturn.backward", enabled: engine.canUndo || engine.isFloating) { engine.undo() }.accessibilityLabel("Undo")
            iconButton("arrow.uturn.forward", enabled: engine.canRedo && !engine.isFloating) { engine.redo() }.accessibilityLabel("Redo")
            Spacer(minLength: 2)
            iconButton("folder", onFiles).accessibilityLabel("Art Studio Files")
            Spacer(minLength: 2)
            iconButton("square.3.layers.3d", active: showLayers) { engine.commitFloating(); showLayers.toggle() }.accessibilityLabel("Layers")
            moreMenu
            Menu {
                if engine.animating {
                    Button { send(.frames) } label: {
                        Label("Send Animation (\(engine.frameLayers.count) frames)", systemImage: "film")
                    }
                }
                if let layer = engine.activeLayer, layer.visible, layer.id != engine.referenceLayerID {
                    Button { send(.selected(layer.id)) } label: {
                        Label("Send Selected Layer: \(layer.name)", systemImage: "square.and.arrow.right")
                    }
                    Button { exportSelected(layer.id) } label: {
                        Label("Export Selected Layer as PNG", systemImage: "square.and.arrow.up")
                    }
                }
                Button { send(.flattened) } label: { Label("Send as One Layer", systemImage: "square") }
                Button { send(.parts) } label: {
                    Label("Send Parts as Separate Layers", systemImage: "square.3.layers.3d.down.right")
                }
            } label: {
                Label("Send", systemImage: "arrow.down.to.line")
                    .font(.system(size: 13, weight: .bold)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.white)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 6).frame(height: 44)
    }

    private var resolutionSummary: String {
        var result = "Canvas  \(engine.width) × \(engine.height) px"
        if let source = engine.sourceInfo {
            result = "Source  \(source.width) × \(source.height) px\n" + result
            if let time = source.frameTime { result += String(format: "\nSource at %.3f s", time) }
        }
        return result
    }

    private var moreMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Import Photo", systemImage: "photo.badge.plus") }
            Button { session.fitRequested = true } label: { Label("Fit Canvas to Screen", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
            Button { session.actualPixelsRequested = true } label: { Label("Actual Pixels · 100%", systemImage: "1.magnifyingglass") }
            Button {
                canvasInfo = resolutionSummary + "\nViewing at \(session.viewingPercent)%"
            } label: { Label("Canvas Info", systemImage: "info.circle") }
            Toggle("Hold Brush to Pick Color", isOn: $session.holdToPickColor)
            Toggle("Two-Finger Undo / Three-Finger Redo", isOn: $session.historyTaps)
            if UIDevice.current.userInterfaceIdiom == .pad || session.pencilOnly {
                Toggle("Pencil Only · Fingers Navigate", isOn: $session.pencilOnly)
            }
            Toggle(isOn: Binding(get: { engine.animating }, set: { engine.commitFloating(); engine.animating = $0; engine.touch() })) { Label("Frame Animation", systemImage: "film.stack") }
            Menu {
                Picker("Symmetry", selection: Binding(get: { engine.symmetry }, set: { engine.symmetry = $0; engine.touch() })) {
                    ForEach(DrawSymmetry.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Straight Line Ruler", isOn: Binding(get: { engine.ruler == .line }, set: { engine.ruler = $0 ? .line : .none; engine.touch() }))
            } label: { Label("Rulers & Symmetry", systemImage: "ruler") }
            Menu {
                Button { startFilter() } label: { Label("Adjust Color / Blur", systemImage: "slider.horizontal.3") }
                Button { engine.extractLines() } label: { Label("Extract Line Art", systemImage: "scribble") }
                Button { engine.flipActive(horizontal: true) } label: { Label("Flip Horizontal", systemImage: "arrow.left.and.right") }
                Button { engine.flipActive(horizontal: false) } label: { Label("Flip Vertical", systemImage: "arrow.up.and.down") }
                Button(role: .destructive) { engine.clearActiveLayer() } label: { Label("Clear Layer", systemImage: "trash") }
            } label: { Label("Layer Filters", systemImage: "wand.and.rays") }
            Menu {
                Button("Transparent") { session.bgMode = 0 }
                Button("White") { session.bgMode = 1; session.bgColor = .white }
                Button("Black") { session.bgMode = 1; session.bgColor = .black }
                Button("Gray") { session.bgMode = 1; session.bgColor = RGBA(0.5, 0.5, 0.5) }
                Text("Only shown while drawing. Drawings stay transparent.")
            } label: { Label("Canvas Background", systemImage: "checkerboard.rectangle") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: 17, weight: .semibold)).frame(width: 38, height: 36).foregroundStyle(Theme.text)
        }
        .accessibilityLabel("More")
    }

    private var sideSliders: some View {
        VStack(spacing: 18) {
            VerticalSlider(value: Binding(get: { session.activeBrush.size }, set: { session.activeBrush.size = $0 }), range: 1...400, label: "\(Int(session.activeBrush.size))")
            VerticalSlider(value: Binding(get: { session.activeBrush.opacity * 100 }, set: { session.activeBrush.opacity = $0 / 100 }), range: 1...100, label: "\(Int(session.activeBrush.opacity * 100))%")
        }
        .padding(.vertical, 8).padding(.horizontal, 4).glass(radius: 14)
    }

    /// One place for whatever the current tool needs, directly above the dock.
    @ViewBuilder private var contextPanel: some View {
        VStack(spacing: 6) {
            if filtering { filterPanel } else {
            if session.tool.isSelection { selectionToolRow }
            toolOptions
            if engine.hasSelection || engine.isSelectingSubject || session.tool.isSelection { selectionBar }
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 11))
        .padding(.horizontal, 8)
        .padding(.top, 5)
    }

    private func startFilter() {
        engine.commitFloating()
        engine.beginFilter()
        guard engine.isFiltering else {
            outputError = "Finish the current brush or selection before adjusting a layer."
            return
        }
        showLayers = false
        filter = DrawFilter(); filterControl = 0; filtering = true
    }

    /// One slider at a time, so the canvas stays in view while you adjust.
    private var filterPanel: some View {
        let controls: [(String, WritableKeyPath<DrawFilter, Double>, ClosedRange<Double>)] = [
            ("Bright", \.brightness, -0.5...0.5), ("Contrast", \.contrast, 0.5...1.8), ("Satur.", \.saturation, 0...2),
            ("Hue", \.hue, -3.14...3.14), ("Blur", \.blur, 0...40), ("Sharpen", \.sharpen, 0...2)]
        let current = controls[filterControl]
        return VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(controls.indices, id: \.self) { i in
                        Button { filterControl = i } label: {
                            Text(controls[i].0).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(Capsule().fill(filterControl == i ? Theme.accent : Theme.raised))
                                .foregroundStyle(filterControl == i ? Color.white : Theme.text)
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            Slider(value: Binding(get: { filter[keyPath: current.1] }, set: { filter[keyPath: current.1] = $0; engine.updateFilter(filter) }), in: current.2)
                .tint(Theme.accent).padding(.horizontal, 12)
            HStack {
                chip("Cancel", "xmark") { engine.cancelFilter(); filtering = false }
                Spacer()
                chip("Reset", "arrow.counterclockwise") { filter = DrawFilter(); engine.updateFilter(filter) }
                chip("Apply", "checkmark") { engine.commitFilter(filter); filtering = false }
            }
            .padding(.horizontal, 10)
        }
    }

    private var selectionToolRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(DrawTool.selectionTools) { t in
                    Button { session.tool = t } label: {
                        Label(t.title, systemImage: t.symbol).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Capsule().fill(session.tool == t ? Theme.accent : Theme.raised))
                            .foregroundStyle(session.tool == t ? Color.white : Theme.text)
                    }
                    .accessibilityLabel(t.title)
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func labeledPicker<T: Hashable>(_ selection: Binding<T>, _ options: [(String, T)]) -> some View {
        Picker("", selection: selection) { ForEach(options, id: \.1) { Text($0.0).tag($0.1) } }.pickerStyle(.segmented)
    }

    /// Per-tool options.
    @ViewBuilder private var toolOptions: some View {
        switch session.tool {
        case .brush:
            HStack(spacing: 8) {
                Button { showBrushes = true } label: {
                    Label(session.brushName, systemImage: session.brush.kind.symbol).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(Theme.raised)).foregroundStyle(Theme.text)
                }
                .accessibilityLabel("Choose Brush")
                iconButton("eyedropper") { session.tool = .eyedropper }
                    .accessibilityLabel("Pick Artwork Color")
                optionSlider("Stabilizer", value: Binding(get: { session.brush.stabilizer * 10 }, set: { session.brush.stabilizer = $0 / 10 }), range: 0...10)
            }
            .padding(.horizontal, 10)
        case .eraser:
            HStack(spacing: 8) {
                Menu {
                    ForEach(BrushKind.allCases.filter { $0 != .eraser }) { k in Button { session.eraser.kind = k } label: { Label(k.title, systemImage: k.symbol) } }
                } label: {
                    Label(session.eraser.kind.title, systemImage: session.eraser.kind.symbol).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).padding(.vertical, 7).background(Capsule().fill(Theme.raised)).foregroundStyle(Theme.text)
                }
                optionSlider("Soft", value: Binding(get: { 1 - session.eraser.hardness }, set: { session.eraser.hardness = 1 - $0 }), range: 0...1)
            }
            .padding(.horizontal, 10)
        case .smudge, .blur:
            optionSlider("Soft", value: Binding(get: { 1 - session.smudger.hardness }, set: { session.smudger.hardness = 1 - $0 }), range: 0...1).padding(.horizontal, 10)
        case .shape:
            HStack(spacing: 8) {
                Picker("", selection: $session.shapeKind) {
                    ForEach(DrawShapeKind.allCases) { Image(systemName: $0.symbol).tag($0) }
                }.pickerStyle(.segmented)
                labeledPicker($session.shapeFilled, [("Line", false), ("Filled", true)]).frame(width: 130)
            }
            .padding(.horizontal, 10)
        case .quickSelect:
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    labeledPicker($session.selectSubtract, [("Add", false), ("Remove", true)]).frame(width: 140)
                    optionSlider("Edge", value: Binding(get: { engine.quickTolerance }, set: { engine.quickTolerance = $0 }), range: 0.02...0.5)
                    sourcePicker
                }
            }
            .padding(.horizontal, 10)
        case .selectBrush:
            HStack(spacing: 8) {
                labeledPicker($session.selectSubtract, [("Add", false), ("Remove", true)]).frame(width: 140)
                let snap = session.selectSnap.resolved(subtract: session.selectSubtract)
                Menu {
                    Picker("When you lift", selection: Binding(get: { snap }, set: { session.selectSnap = $0 })) {
                        ForEach(SelectBrushSnap.allCases) { choice in
                            Text(choice.choice).tag(choice).disabled(session.selectSubtract && choice == .subject)
                        }
                    }
                } label: { menuChip(snap.title) }
                .accessibilityHint(snap.choice)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
        case .pen:
            penBar
        case .wand:
            VStack(spacing: 6) {
                optionSlider("Tolerance", value: $session.fillTolerance, range: 0...0.6)
                HStack(spacing: 6) {
                    selectionModePicker
                    sourcePicker
                    Toggle("Connected", isOn: $session.wandContiguous).toggleStyle(.button).tint(Theme.accent).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 10)
        case .fill:
            VStack(spacing: 6) {
                labeledPicker($session.fillErase, [("Fill", false), ("Erase Area", true)])
                optionSlider("Tolerance", value: $session.fillTolerance, range: 0...0.6)
                HStack(spacing: 8) {
                    Stepper("Gaps \(session.gapClose)", value: $session.gapClose, in: 0...10).font(.system(size: 12, weight: .semibold))
                    sourcePicker
                }
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 10)
        case .lasso:
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    labeledPicker($session.lassoFills, [("Select", false), ("Draw", true)])
                    labeledPicker($session.polygonLasso, [("Freehand", false), ("Points", true)])
                }
                if !session.lassoFills { HStack { selectionModePicker; Spacer(minLength: 0) } }
            }
            .padding(.horizontal, 10)
        case .rectSelect, .ellipseSelect:
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    selectionModePicker
                    if session.tool == .rectSelect {
                        Toggle("Find Part", isOn: $session.partBox)
                            .toggleStyle(.button).tint(Theme.accent).font(.caption.weight(.semibold))
                            .onChange(of: session.partBox) { _, _ in engine.cancelSubjectSelection() }
                        sourcePicker
                    }
                    Spacer(minLength: 0)
                }
                if session.tool == .rectSelect && session.partBox {
                    Text("Center the box on the part. Only the selection inside can change in Add or Subtract.")
                        .font(.caption).foregroundStyle(Theme.textDim)
                }
            }.padding(.horizontal, 10)
        case .move:
            transformBar.onAppear { _ = engine.beginFloating() }
        case .eyedropper:
            HStack {
                Text("Drag to sample").font(.caption).foregroundStyle(Theme.textDim)
                labeledPicker($session.pickLayerOnly, [("Visible", false), ("Layer", true)])
                    .frame(width: 144)
                Spacer(minLength: 0)
                iconButton("xmark") { session.tool = session.beforePicker }
                    .accessibilityLabel("Cancel Picker")
            }
            .padding(.horizontal, 10)
        }
    }

    private func menuChip(_ title: String) -> some View {
        HStack(spacing: 3) { Text(title); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)) }
            .font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 7).background(Capsule().fill(Theme.raised)).foregroundStyle(Theme.text)
    }

    private var sourcePicker: some View {
        Menu {
            Picker("Look at", selection: Binding(get: { engine.sampleSource }, set: { engine.sampleSource = $0; engine.touch() })) {
                ForEach(SampleSource.allCases) { Text($0.title).tag($0) }
            }
        } label: { menuChip(engine.sampleSource.title) }
    }

    private var penBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if session.penPath.isEmpty {
                    Text("Tap for a corner. Tap and pull for a curve. Tap the first point to close.").font(.system(size: 12)).foregroundStyle(Theme.textDim)
                } else {
                    chip("Draw Line", "scribble") { finishPen { engine.applyPath($0, filled: false) } }
                        .disabled(session.penPath.anchors.count < 2)
                    chip("Fill", "drop.fill") { finishPen { engine.applyPath($0, filled: true) } }
                        .disabled(session.penPath.anchors.count < 3)
                    chip("Select", "lasso") { finishPen { engine.selectPath($0) } }
                        .disabled(session.penPath.anchors.count < 3)
                    if session.penPath.anchors.count >= 3 {
                        chip(session.penPath.closed ? "Open Path" : "Close Path", "point.topleft.down.curvedto.point.bottomright.up") {
                            session.penPath.closed.toggle()
                        }
                    }
                    chip("Back", "arrow.uturn.backward") {
                        if session.penPath.closed { session.penPath.closed = false } else { _ = session.penPath.anchors.popLast() }
                    }
                    chip("Clear", "xmark") { session.penPath = PenPath() }
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func finishPen(_ apply: (PenPath) -> Void) {
        engine.brush = session.brush
        engine.erasing = false
        apply(session.penPath)
        session.penPath = PenPath()
    }

    private var transformBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
            if engine.isFloating {
                chip("Done", "checkmark") { engine.commitFloating() }
                chip("Values", "slider.horizontal.3") {
                    guard let f = engine.floating else { return }
                    transformX = String(format: "%.2f", f.translate.x)
                    transformY = String(format: "%.2f", f.translate.y)
                    transformScale = String(format: "%.2f", abs(f.scale.x) * 100)
                    showTransformValues = true
                }
                .alert("Move and scale", isPresented: $showTransformValues) {
                    TextField("X offset (px)", text: $transformX).keyboardType(.numbersAndPunctuation)
                    TextField("Y offset (px)", text: $transformY).keyboardType(.numbersAndPunctuation)
                    TextField("Scale (%)", text: $transformScale).keyboardType(.numbersAndPunctuation)
                    Button("Apply") {
                        guard let f = engine.floating, let x = Double(transformX), let y = Double(transformY),
                              let scale = Double(transformScale), (1...6400).contains(scale),
                              abs(x) <= 32768, abs(y) <= 32768 else {
                            outputError = "Enter offsets within 32768 pixels and a scale from 1 to 6400 percent."
                            return
                        }
                        f.translate = SIMD2(x,y)
                        f.scale = SIMD2(f.scale.x < 0 ? -1 : 1, f.scale.y < 0 ? -1 : 1) * (scale / 100)
                        engine.updateFloating()
                    }
                    Button("Cancel",role: .cancel) {}
                } message: { Text("X and Y offsets in pixels, then scale in percent.") }
                chip(session.uniformScale ? "Uniform" : "Free", session.uniformScale ? "link" : "link.badge.plus") {
                    session.uniformScale.toggle()
                }
                chip("Size", "ruler") {
                    guard let f = engine.floating else { return }
                    objectWidth = String(format: "%.3f", Double(f.box.width) * abs(f.scale.x))
                    objectHeight = String(format: "%.3f", Double(f.box.height) * abs(f.scale.y))
                    objectAngle = String(format: "%.3f", f.rotation * 180 / .pi)
                    showDimensions = true
                }
                .alert("Object dimensions", isPresented: $showDimensions) {
                    TextField("Width (px)", text: $objectWidth).keyboardType(.numbersAndPunctuation)
                    TextField("Height (px)", text: $objectHeight).keyboardType(.numbersAndPunctuation)
                    TextField("Angle (°)", text: $objectAngle).keyboardType(.numbersAndPunctuation)
                    Button("Apply") {
                        guard let f = engine.floating, let w = Double(objectWidth), let h = Double(objectHeight),
                              let degrees = Double(objectAngle), f.setSize(width: w, height: h, degrees: degrees) else {
                            outputError = "Use positive dimensions between 1% and 6400% of the original and a valid angle."
                            return
                        }
                        engine.updateFloating()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Width and height of the art before rotation, then angle in degrees.") }
                chip("Fit", "arrow.up.left.and.arrow.down.right") {
                    guard let f = engine.floating else { return }
                    let scale = min(Double(engine.width)/Double(f.box.width), Double(engine.height)/Double(f.box.height))
                    f.scale = SIMD2(scale,scale)
                    f.rotation = 0
                    f.translate = SIMD2(Double(engine.width)/2,Double(engine.height)/2) - f.pivot
                    engine.updateFloating()
                }
                chip("Reset", "arrow.counterclockwise") {
                    guard let f = engine.floating else { return }
                    f.scale = SIMD2(1,1)
                    f.translate = .zero
                    f.rotation = 0
                    engine.updateFloating()
                }
                chip("Flip H", "arrow.left.and.right") { engine.flipFloating(horizontal: true) }
                chip("Flip V", "arrow.up.and.down") { engine.flipFloating(horizontal: false) }
                Spacer(minLength: 0)
                chip("Cancel", "xmark") { engine.cancelFloating() }
            } else {
                Text(engine.hasSelection ? "Drag to move the selection. Corners scale, the top knob rotates." : "Drag to move this layer. Corners scale, the top knob rotates.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textDim)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        }
    }

    private var selectionModePicker: some View {
        Menu {
            Picker("Mode", selection: Binding(get: { engine.selectionMode }, set: { engine.selectionMode = $0; engine.touch() })) {
                ForEach(SelectionMode.allCases) { Text($0.title).tag($0) }
            }
        } label: { menuChip(engine.selectionMode.title) }
    }

    private func optionSlider(_ t: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 6) {
            Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textDim)
            Slider(value: value, in: range).tint(Theme.accent)
            if t == "Stabilizer" { Text("\(Int(value.wrappedValue.rounded()))").font(.caption.monospacedDigit()).foregroundStyle(Theme.textDim).frame(width: 22) }
        }
    }

    /// Frame-by-frame animation controls (each layer is a frame).
    private var animationBar: some View {
        let frames = engine.frameLayers
        let cur = engine.activeLayer.flatMap { a in frames.firstIndex { $0.id == a.id } } ?? 0
        return HStack(spacing: 8) {
            iconButton("backward.frame.fill") { engine.stepFrame(-1) }
            Text("\(cur + 1) / \(max(1, frames.count))").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Theme.text)
            iconButton("forward.frame.fill") { engine.stepFrame(1) }
            iconButton(playTimer == nil ? "play.fill" : "pause.fill") { togglePlay() }
            Menu {
                Button { engine.addFrame(copyCurrent: false) } label: { Label("New Empty Frame", systemImage: "plus.square") }
                Button { engine.addFrame(copyCurrent: true) } label: { Label("Duplicate Frame", systemImage: "plus.square.on.square") }
                Button(role: .destructive) { engine.deleteActiveLayer() } label: { Label("Delete Frame", systemImage: "trash") }
            } label: {
                Image(systemName: "plus.rectangle.on.rectangle").font(.system(size: 16, weight: .semibold)).frame(width: 36, height: 36).foregroundStyle(Theme.text)
            }
            Toggle("Onion", isOn: Binding(get: { engine.onionSkin }, set: { engine.onionSkin = $0; engine.touch() })).toggleStyle(.button).tint(Theme.accent)
                .font(.system(size: 12, weight: .semibold))
            Stepper("\(Int(engine.fps)) fps", value: Binding(get: { engine.fps }, set: { engine.fps = $0; if playTimer != nil { togglePlay(); togglePlay() } }), in: 1...30)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
        }
        .padding(.horizontal, 8).padding(.vertical, 2)
    }

    private func togglePlay() {
        if let t = playTimer { t.invalidate(); playTimer = nil; engine.playFrame = nil; engine.touch(); return }
        var k = 0
        engine.playFrame = 0
        playTimer = Timer.scheduledTimer(withTimeInterval: 1 / max(1, engine.fps), repeats: true) { _ in
            k += 1
            engine.playFrame = k
            engine.touch()
        }
    }

    private var selectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
            if let message = engine.selectionMessage { Text(message).font(.caption).foregroundStyle(Theme.textDim) }
            chip("Refine Edge", "slider.horizontal.below.square.and.square.filled") { showRefine = true }
            chip("Remove Background", "person.crop.rectangle.badge.xmark") { engine.deleteOutsideSelection() }
            chip("AI Subject", "person.crop.rectangle") {
                engine.selectSubjectAsync()
            }
            chip("AI Ink Edges", "scribble.variable") {
                engine.selectSubjectAsync(refineEdges: true)
            }
            chip("Select Layer", "square.dashed") { engine.selectOpaque() }
            if engine.hasSelection && !engine.isSelectingSubject {
                chip("Separate Pieces", "square.stack.3d.up") { engine.separateSelectedPieces() }
                    .accessibilityHint("Move disconnected parts to aligned layers. Unselected pixels stay on this layer.")
                chip("Repair Ink", "bandage") { engine.repairInkSelection() }
                    .accessibilityHint("Join broken outlines on a new layer")
                chip("Repair Texture", "square.grid.3x3.fill") { engine.repairTextureSelection() }
                    .accessibilityHint("Fill a small selection from nearby patterns on a new layer")
                chip("Smooth Repair", "drop.halffull") { engine.repairSmoothSelection() }
                    .accessibilityHint("Blend surrounding colors across a small gap on a new layer")
                chip("Edge Repair", "square.split.diagonal.2x2") { engine.repairEdgeSelection() }
                    .accessibilityHint("Continue a color boundary across a gap up to 24 pixels wide and high on a new layer")
                chip("Repair Help", "questionmark.circle") { showRepairHelp = true }
                    .alert("Choose a repair", isPresented: $showRepairHelp) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Use Ink for broken outlines and Texture for repeating patterns. Smooth blends gentle shading up to 128 × 128 px. Edge follows one clear color boundary up to 24 × 24 px and blends softly when the direction is unclear. Both need opaque paint around the selection. Each repair adds an editable layer above the original.")
                    }
            }
            chip("Copy to New Layer", "square.on.square") { engine.liftSelectionToLayer() }
                .disabled(!engine.hasSelection || engine.isSelectingSubject)
                .accessibilityHint("Keep the original pixels and create an aligned part.")
            chip("Cut", "scissors") { engine.cutSelection() }
                .disabled(!engine.hasSelection || engine.isSelectingSubject)
            chip("Copy", "doc.on.doc") { engine.copySelection() }
            chip("Paste", "doc.on.clipboard") { engine.paste() }
            chip("Delete", "trash") { engine.deleteSelection() }
                .disabled(!engine.hasSelection || engine.isSelectingSubject)
            chip("Invert", "circle.lefthalf.filled") { engine.invertSelection() }
            if engine.isSelectingSubject {
                ProgressView().tint(Theme.accentGlow)
                chip("Cancel", "xmark") { engine.cancelSubjectSelection() }
            }
            chip("Clear", "xmark") { engine.clearSelection(recordUndo: true) }
        }
        .padding(.horizontal, 8)
        }
        .padding(.vertical, 6)
    }

    private func dockButton(_ title: String, _ symbol: String, active: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(active ? Theme.accentGlow : Theme.text)
            .background(RoundedRectangle(cornerRadius: 11).fill(active ? Theme.accent.opacity(0.22) : .clear))
        }
        .accessibilityLabel(title)
    }

    private var dock: some View {
        HStack(spacing: 2) {
            dockButton("Brush", session.brush.kind.symbol, active: session.tool == .brush) {
                if session.tool == .brush { showBrushes = true } else { session.tool = .brush }
            }
            dockButton("Eraser", DrawTool.eraser.symbol, active: session.tool == .eraser) { session.tool = .eraser }
            dockButton("Fill", DrawTool.fill.symbol, active: session.tool == .fill) { session.tool = .fill }
            dockButton("Select", "lasso", active: session.tool.isSelection) { session.tool = session.lastSelectionTool }
            dockButton("Transform", DrawTool.move.symbol, active: session.tool == .move) { session.tool = .move }
            Menu {
                ForEach([DrawTool.smudge, .blur, .shape, .pen, .eyedropper]) { t in
                    Button { session.tool = t } label: { Label(t.title, systemImage: t.symbol) }
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: [.smudge, .blur, .shape, .pen, .eyedropper].contains(session.tool) ? session.tool.symbol : "square.grid.2x2").font(.system(size: 18, weight: .semibold)).frame(height: 22)
                    Text([.smudge, .blur, .shape, .pen, .eyedropper].contains(session.tool) ? session.tool.title : "More").font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle([.smudge, .blur, .shape, .pen, .eyedropper].contains(session.tool) ? Theme.accentGlow : Theme.text)
            }
            .accessibilityLabel("More Tools")
            AWIColorWell("", selection: Binding(get: { Color(session.brush.color) }, set: { session.brush.color = $0.rgba }),
                         supportsOpacity: false, sampleArtwork: { session.tool = .eyedropper })
                .labelsHidden().frame(width: 44)
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .glass(radius: 12)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func iconButton(_ s: String, enabled: Bool = true, active: Bool = false, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Image(systemName: s).font(.system(size: 15, weight: .semibold)).frame(width: 39, height: 44)
                .contentShape(Rectangle())
                .foregroundStyle(active ? Theme.accentGlow : (enabled ? Theme.text : Theme.textDim.opacity(0.4)))
        }
        .disabled(!enabled)
    }

    private func chip(_ t: String, _ s: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Label(t, systemImage: s).font(.system(size: 11, weight: .semibold)).labelStyle(.titleAndIcon)
                .padding(.horizontal, 8).padding(.vertical, 6).background(Capsule().fill(Theme.raised)).foregroundStyle(Theme.text)
        }
    }
}

struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let label: String
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { g in
                let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .bottom) {
                    Capsule().fill(Theme.surface)
                    Capsule().fill(Theme.accent).frame(height: g.size.height * CGFloat(f))
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let t = 1 - min(max(v.location.y / g.size.height, 0), 1)
                    value = range.lowerBound + Double(t) * (range.upperBound - range.lowerBound)
                })
            }
            .frame(width: 22, height: 130)
            Text(label).font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Theme.textDim)
        }
    }
}

struct LayersPanel: View {
    @ObservedObject var session: DrawSession
    @ObservedObject var engine: DrawEngine
    let sendLayer: (UUID) -> Void
    let exportLayer: (UUID) -> Void
    @State private var showRename = false
    @State private var renaming = ""
    @State private var picking = false
    @State private var picked: Set<UUID> = []
    @State private var dragged: UUID?
    @State private var dragOffset: CGFloat = 0
    @GestureState private var reordering = false
    private let rowHeight: CGFloat = 54

    var body: some View {
        VStack(spacing: 8) {
            header
            Button { session.selectionLayer = true; session.tool = .brush } label: {
                HStack {
                    Image(systemName: "square.dashed.inset.filled")
                    Text("Selection Layer").font(.system(size: 12, weight: .semibold))
                    Spacer(); Image(systemName: "lock.fill").font(.system(size: 10))
                }
                .padding(.horizontal, 10).frame(height: 38)
                .foregroundStyle(Theme.text)
                .background(RoundedRectangle(cornerRadius: 9).fill(session.selectionLayer ? Theme.accent.opacity(0.3) : Theme.surface))
            }
            .accessibilityIdentifier("drawing-selection-layer")
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(engine.layers.enumerated().reversed()), id: \.element.id) { i, l in row(i, l) }
                }
            }
            .scrollDisabled(dragged != nil)
            if picking { pickActions } else if let l = engine.activeLayer { settings(l) }
        }
        .padding(10).glass(radius: 14)
        .onChange(of: reordering) { _, active in
            if !active { dragged = nil; dragOffset = 0 }
        }
        .alert("Rename Layer", isPresented: $showRename) {
            TextField("Name", text: $renaming)
            Button("OK") { engine.renameActive(renaming) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Layers").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.text)
            Spacer()
            Button { picking.toggle(); picked = [] } label: { Text(picking ? "Done" : "Select").font(.system(size: 13, weight: .semibold)) }
            Button { engine.addLayer(recordHistory: true) } label: { Image(systemName: "plus") }.accessibilityLabel("Add Layer")
            Button { engine.duplicateActiveLayer() } label: { Image(systemName: "plus.square.on.square") }.accessibilityLabel("Duplicate Layer")
        }
        .foregroundStyle(Theme.accentGlow)
    }

    private func row(_ i: Int, _ l: DrawLayer) -> some View {
        let active = i == engine.activeIndex && !session.selectionLayer
        return HStack(spacing: 8) {
            if picking {
                Image(systemName: picked.contains(l.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.accentGlow).frame(width: 24)
            } else {
                Button { l.visible.toggle(); engine.touch() } label: {
                    Image(systemName: l.visible ? "eye" : "eye.slash").frame(width: 24, height: 40)
                }
                .accessibilityLabel(l.visible ? "Hide \(l.name)" : "Show \(l.name)")
            }
            LayerThumb(engine: engine, layer: l)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Text("\(Int(l.opacity * 100))%")
                    if l.blend != .normal { Text(l.blend.title) }
                    if l.clipping { Image(systemName: "arrow.turn.left.down") }
                    if l.alphaLock { Image(systemName: "lock.fill") }
                }
                .font(.system(size: 10)).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 0)
            if !picking {
                Image(systemName: "line.3.horizontal").foregroundStyle(Theme.textDim).frame(width: 32, height: 44).contentShape(Rectangle())
                    .accessibilityLabel("Reorder \(l.name)")
                    .gesture(DragGesture(minimumDistance: 5)
                        .updating($reordering) { _, active, _ in active = true }
                        .onChanged { g in
                            dragged = l.id
                            dragOffset = g.translation.height
                        }.onEnded { g in
                            let to = min(max(i - Int((g.translation.height / rowHeight).rounded()), 0), engine.layers.count - 1)
                            dragged = nil
                            dragOffset = 0
                            engine.moveLayer(from: i, to: to)
                        })
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.leading, 6).frame(height: rowHeight - 4)
        .background(RoundedRectangle(cornerRadius: 9).fill(active ? Theme.accent.opacity(0.3) : Theme.surface))
        .offset(y: dragged == l.id ? dragOffset : 0)
        .zIndex(dragged == l.id ? 1 : 0)
        .contentShape(Rectangle())
        .onTapGesture {
            if picking {
                if picked.contains(l.id) { picked.remove(l.id) } else { picked.insert(l.id) }
            } else {
                engine.commitFloating()
                session.selectionLayer = false
                if engine.activeIndex != i { engine.activeIndex = i }
            }
        }
        .contextMenu {
            if l.visible, l.id != engine.referenceLayerID {
                Button { sendLayer(l.id) } label: { Label("Send This Layer to Timeline", systemImage: "square.and.arrow.right") }
                Button { exportLayer(l.id) } label: { Label("Export This Layer as PNG", systemImage: "square.and.arrow.up") }
            }
            Button("Rename") { renaming = l.name; engine.activeIndex = i; showRename = true }
            Button("Duplicate") { engine.activeIndex = i; engine.duplicateActiveLayer() }
            Button("Merge Down") { engine.activeIndex = i; engine.mergeDown() }
                .disabled(i == 0 || l.id == engine.referenceLayerID ||
                          (i > 0 && engine.layers.indices.contains(i - 1) && engine.layers[i - 1].id == engine.referenceLayerID))
            Button("Clear") { engine.activeIndex = i; engine.clearActiveLayer() }
            Button("Delete", role: .destructive) { engine.activeIndex = i; engine.deleteActiveLayer() }
        }
    }

    private var pickActions: some View {
        HStack {
            Button("Merge") { engine.mergeLayers(picked); picked = []; picking = false }
                .disabled(picked.count < 2 || engine.referenceLayerID.map { picked.contains($0) } == true)
            Spacer()
            Button("Hide") { for l in engine.layers where picked.contains(l.id) { l.visible = false }; engine.touch() }.disabled(picked.isEmpty)
            Spacer()
            Button("Delete", role: .destructive) { engine.deleteLayers(picked); picked = []; picking = false }.disabled(picked.isEmpty)
        }
        .font(.system(size: 13, weight: .semibold))
    }

    private func settings(_ l: DrawLayer) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text("Opacity").font(.caption)
                ValueScrubber(value: l.opacity * 100, range: 0...100, step: 1, unit: "%",
                              onChange: { l.opacity = $0 / 100; engine.touch() })
                    .accessibilityLabel("Drawing layer opacity")
            }
            HStack(spacing: 8) {
                Menu {
                    Picker("Blend", selection: Binding(get: { l.blend }, set: { l.blend = $0; engine.touch() })) {
                        ForEach(BlendMode.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Text(l.blend.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 6).background(Capsule().fill(Theme.raised))
                }
                Toggle("Clip", isOn: Binding(get: { l.clipping }, set: { l.clipping = $0; engine.touch() })).toggleStyle(.button)
                Toggle("Lock", isOn: Binding(get: { l.alphaLock }, set: { l.alphaLock = $0; engine.touch() })).toggleStyle(.button)
            }
            .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
    }
}

/// Tiny live preview of a layer (refreshes with the engine revision).
struct LayerThumb: View {
    @ObservedObject var engine: DrawEngine
    let layer: DrawLayer
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color.gray.opacity(0.45))
            if let image { Image(uiImage: image).resizable().scaledToFit() }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: engine.revision) {
            if image != nil {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let next = await engine.thumbnail(of: layer)
            if !Task.isCancelled, let next { image = next }
        }
    }
}

/// Select and Mask: shape the selection edge, pick how it's shown, send it somewhere.
struct SelectionRefineSheet: View {
    @ObservedObject var session: DrawSession
    @Environment(\.dismiss) private var dismiss
    @State private var feather = 0.0
    @State private var shift = 0.0
    @State private var smooth = 0.0
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TSSegmented(options: [(0, "Dim outside"), (1, "Red overlay"), (2, "Outline only")],
                                selection: session.selectionView, label: "Selection preview") { session.selectionView = $0 }
                    edgeControls
                    output
                }
                .padding(14)
            }
            .background(Theme.shell)
            .foregroundStyle(Theme.text)
            .navigationTitle("Refine Edge")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var edgeControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            adjustment("Smooth", $smooth, 0...6)
            adjustment("Feather", $feather, 0...12)
            adjustment("Shift Edge", $shift, -12...12)
            Text("Positive Shift Edge expands the selection. Negative values trim it.")
                .font(.caption).foregroundStyle(Theme.textDim)
            Button("Apply to Selection") {
                session.engine.refineSelection(feather: Int(feather), shift: Int(shift), smooth: Int(smooth))
                feather = 0; shift = 0; smooth = 0
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(10).glass()
    }

    private func adjustment(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 80, alignment: .leading)
            ValueScrubber(value: value.wrappedValue, range: range, step: 1, unit: " px",
                          onChange: { value.wrappedValue = $0 })
                .accessibilityLabel(title)
        }
        .frame(minHeight: 44)
    }

    private var output: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Output").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textDim)
            Button("Copy Cutout to New Layer") { session.engine.liftSelectionToLayer(); dismiss() }
                .frame(minHeight: 44).disabled(!session.engine.hasSelection || session.engine.isSelectingSubject)
            Button("Remove Background on This Layer") { session.engine.deleteOutsideSelection(); dismiss() }.frame(minHeight: 44)
            Button("Invert Selection") { session.engine.invertSelection() }.frame(minHeight: 44)
            Button("Delete Selected", role: .destructive) { session.engine.deleteSelection(); dismiss() }.frame(minHeight: 44)
                .disabled(!session.engine.hasSelection || session.engine.isSelectingSubject)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).glass()
    }
}
