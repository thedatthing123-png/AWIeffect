import SwiftUI

/// Opens Draw Studio from anywhere in the editor (new drawing or re-editing a drawing layer).
final class DrawLauncher: ObservableObject {
    struct Request: Equatable { let id = UUID(); let layerID: UUID?; let sourceOnly: Bool }
    struct Session: Identifiable { let id = UUID(); let engine: DrawEngine; let layerID: UUID?; var sourceName: String? = nil }
    @Published var request: Request?
    @Published var session: Session?
    func open(_ layerID: UUID?, sourceOnly: Bool = false) { request = Request(layerID: layerID, sourceOnly: sourceOnly) }
}
