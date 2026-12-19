import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// SwiftUI's immediate single-tap and hold recognizers must not fail this
/// observer when the first tap selects a clip. It also cannot prevent theirs.
private final class ContainerTapRecognizer: UITapGestureRecognizer {
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}

/// A window-level recognizer survives the panel reflow caused by selecting a
/// clip. It observes simultaneous taps without delaying the row's first tap.
final class TimelineContainerTapMonitor: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    private var resolve: (CGPoint) -> UUID? = { _ in nil }
    private var observe: (CGPoint, TimeInterval, UUID?) -> Void = { _, _, _ in }
    private weak var observedWindow: UIWindow?
    private var observer: UITapGestureRecognizer?
    private var candidate: (point: CGPoint, time: TimeInterval, id: UUID?)?
    private var lastContainerTap: (point: CGPoint, time: TimeInterval)?

    func attach(resolve: @escaping (CGPoint) -> UUID?, observe: @escaping (CGPoint, TimeInterval, UUID?) -> Void) {
        self.resolve=resolve; self.observe=observe
        guard let window=UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) else { return }
        guard observedWindow !== window || observer == nil else { return }
        removeRecognizer()
        let tap=ContainerTapRecognizer(target:self,action:#selector(recordTap))
        // Pair *completed* single taps by their original touch-down times.
        // The row and even the touched view can change after the first tap.
        tap.numberOfTapsRequired=1
        tap.cancelsTouchesInView=false; tap.delaysTouchesBegan=false; tap.delaysTouchesEnded=false
        tap.delegate=self
        observedWindow=window; observer=tap; window.addGestureRecognizer(tap)
        trace("attached window \(window.bounds)")
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: observedWindow)
        if AssistantPanelHitArea.frame.contains(point) {
            candidate = nil
            lastContainerTap = nil
            return false
        }
        let id = resolve(point)
        let previous = lastContainerTap
        lastContainerTap = nil
        let follows = previous.map {
            touch.timestamp >= $0.time && touch.timestamp - $0.time <= 0.60 &&
            hypot(point.x - $0.point.x, point.y - $0.point.y) <= 22
        } ?? false
        guard id != nil || follows else { candidate = nil; return false }
        candidate = (point, touch.timestamp, id)
        return true
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    @objc private func recordTap() {
        guard observer?.state == .ended, let hit = candidate else { return }
        candidate = nil
        if hit.id != nil { lastContainerTap = (hit.point, hit.time) }
        trace("completed tap \(hit.point) at \(hit.time), container=\(String(describing:hit.id))")
        // Finish after synchronous SwiftUI selection of the tapped row. A drag
        // or long press never reaches this callback.
        DispatchQueue.main.async { [weak self] in
            self?.observe(hit.point, hit.time, hit.id)
        }
    }
    private func removeRecognizer() {
        if let observer { observedWindow?.removeGestureRecognizer(observer) }
        observer=nil; observedWindow=nil; candidate=nil; lastContainerTap=nil
    }
    func detach() {
        trace("detached")
        removeRecognizer()
        resolve={ _ in nil }; observe={ _, _, _ in }
    }
    func recordFrames(_ frames: [UUID: CGRect]) { trace("row frames \(frames)") }
    private func trace(_ message: String) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-uiTesting-containerInteractions") else { return }
        let directory=URL(fileURLWithPath:"/tmp/awi-ui",isDirectory:true)
        try? FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let file=directory.appendingPathComponent("container-touch-trace.txt")
        let data=Data(("\(ProcessInfo.processInfo.systemUptime) \(message)\n").utf8)
        if !FileManager.default.fileExists(atPath:file.path) { try? data.write(to:file) }
        else if let handle=try? FileHandle(forWritingTo:file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf:data)
        }
        #endif
    }
}

struct TimelineContainerFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
