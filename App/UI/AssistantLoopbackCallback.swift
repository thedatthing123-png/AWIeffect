import Foundation
import Network

/// One browser authorization attempt. The HTTP listener never binds to a LAN address.
@MainActor
final class AssistantLoopbackCallback {
    static let path = "/auth/callback"
    private let listener: NWListener
    private let state: String
    private var pending: CheckedContinuation<URL, Error>?
    private var deadline: Task<Void, Never>?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(state: String) throws {
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func wait(open: @escaping @MainActor (URL) throws -> Void) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.pending != nil else { return }
                        switch state {
                        case .ready:
                            guard let port = self.listener.port?.rawValue, port > 0,
                                  let redirect = URL(string: "http://127.0.0.1:\(port)\(Self.path)") else {
                                self.finish(.failure(AssistantFailure.message("Could not start the local sign-in callback.")))
                                return
                            }
                            do { try open(redirect) }
                            catch { self.finish(.failure(error)) }
                        case .failed(let error):
                            self.finish(.failure(error))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.pending != nil, self.connections.count < 8 else {
                            connection.cancel()
                            return
                        }
                        let id = ObjectIdentifier(connection)
                        self.connections[id] = connection
                        connection.start(queue: .main)
                        self.receive(connection, buffered: Data())
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(5))
                            self?.close(id)
                        }
                    }
                }
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.finish(.failure(AssistantFailure.message("ChatGPT sign-in timed out. Please try again.")))
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let pending else { return }
        self.pending = nil
        deadline?.cancel()
        listener.cancel()
        connections.values.forEach { $0.cancel() }
        connections.removeAll()
        pending.resume(with: result)
    }

    private func close(_ id: ObjectIdentifier) {
        connections.removeValue(forKey: id)?.cancel()
    }

    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                let id = ObjectIdentifier(connection)
                guard self.connections[id] != nil else { return }
                let request = buffered + (data ?? Data())
                guard error == nil, request.count <= 16_384 else { self.close(id); return }
                if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.reply(to: connection, request: request)
                } else if complete {
                    self.close(id)
                } else {
                    self.receive(connection, buffered: request)
                }
            }
        }
    }

    private func reply(to connection: NWConnection, request: Data) {
        let fields = String(decoding: request, as: UTF8.self)
            .components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        let callback: URL?
        if fields.count == 3, fields[0] == "GET",
           fields[1].hasPrefix(Self.path + "?"), let port = listener.port?.rawValue,
           let candidate = URL(string: "http://127.0.0.1:\(port)\(fields[1])"),
           let query = URLComponents(url: candidate, resolvingAgainstBaseURL: false)?.queryItems,
           query.filter({ $0.name == "state" }).map(\.value) == [state],
           query.contains(where: { ($0.name == "code" || $0.name == "error") && !($0.value ?? "").isEmpty }) {
            callback = candidate
        } else {
            callback = nil
        }
        let status = callback == nil ? "400 Bad Request" : "200 OK"
        let body = callback == nil ? "Invalid sign-in callback." : "Return to AWIeffect to finish signing in."
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in
                self?.close(ObjectIdentifier(connection))
                if let callback { self?.finish(.success(callback)) }
            }
        })
    }
}
