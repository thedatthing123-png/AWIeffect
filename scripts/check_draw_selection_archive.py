"""Exercise Art Studio's actual Swift run codec, including malformed imported data.
On Windows substitute [UInt8] for Foundation.Data, which requires the iOS SDK or MSVC headers.
"""
from pathlib import Path
import subprocess

path = Path(__file__).resolve().parents[1] / "App/Draw/DrawSelectionArchive.swift"
source = path.read_text(encoding="utf8").replace("import Foundation", "typealias Data = [UInt8]")
source += """
extension DrawSelectionArchive {
    init(damaged: [UInt8]) { self.packed = true; self.data = damaged }
}
var trials = 0, packedCount = 0, rawCount = 0
for n in [1, 2, 3, 4, 5, 7, 31, 80, 128, 253, 254, 255, 256, 257, 509, 510, 511, 512, 1024, 4096, 8192] {
    for repeatLength in [1, 2, 3, 4, 6, 9, 32, 63, 99, 127, 240, 254, 255, 256, 257, 500, 1000, 12000] {
        for delta in [0, 1, 10, 200] {
            var original = [UInt8]()
            for i in 0..<n { original.append(UInt8((i / repeatLength * delta) % 256)) }
            let saved = DrawSelectionArchive(original)
            precondition(saved.data.count <= original.count)
            precondition(saved.decode(width:n, height:1) == original)
            precondition(saved.decode(width:n+1, height:1) == nil)
            precondition(saved.decode(width:n-1, height:1) == nil)
            if saved.packed { packedCount += 1 } else { rawCount += 1 }
            trials += 1
        }
    }
}
for bytes: [UInt8] in [[0, 1], [1], [3, 255], [5, 255], [255, 2, 1, 2]] {
    let bad = DrawSelectionArchive(damaged: bytes)
    precondition(bad.decode(width:4,height:1) == nil)
    precondition(bad.decode(width:.max,height:.max) == nil)
}
print("Selection archive:", trials, "round-trips,", packedCount, "RLE,", rawCount, "raw, all damaged sizes rejected")
"""
engine = (path.parent / "DrawEngine.swift").read_text(encoding="utf8")
source += """
struct DrawingHistory {
    struct StubLayer { let id: Int }
    struct StubState { let cost: Int; var structure: [StubLayer]? = nil }
    let width = 4096, height = 4096
    static let maxUndo = 30, historyBudget = 96 * 1024 * 1024
    var canUndo = false, canRedo = false
    var layers: [StubLayer] = []
    var undoStack: [StubState] = [], redoStack: [StubState] = []
"""
source += engine[engine.index("    private func trimHistory("):engine.index("    func recordTransform(")].replace(
    "private func trimHistory", "mutating func trimHistory")
source += """
}
var h = DrawingHistory()
let a = DrawingHistory.StubLayer(id: 1), b = DrawingHistory.StubLayer(id: 2)
h.layers = [a]
h.undoStack = [.init(cost: 5, structure: [a,b]), .init(cost: 7, structure: [a,b])]
h.trimHistory()
precondition(h.undoStack.count == 2 && h.canUndo && !h.canRedo)
h.layers = []
h.trimHistory()
precondition(h.undoStack.count == 1 && h.undoStack[0].cost == 7)
h.redoStack = [.init(cost: 42, structure: [a,b])]
h.trimHistory(prioritizeRedo: true)
precondition(h.redoStack.count == 1 && !h.canUndo && h.canRedo)
h.undoStack = [.init(cost: 55, structure: [a,b])]
h.trimHistory()
precondition(h.undoStack.count == 1 && h.canUndo && !h.canRedo)
print("History texture accounting and undo/redo priority passed")
"""
subprocess.run(["swift", "-O", "-"], input=source, text=True, encoding="utf8", check=True)
