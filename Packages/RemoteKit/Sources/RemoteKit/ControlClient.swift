import Foundation

/// Lado iPhone del protocolo de control: manda peticiones y espera su respuesta.
@MainActor
public final class ControlClient {
    public var onEvent: ((ControlEvent) -> Void)?

    private let transport: (Data) throws -> Void
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<ControlResponse, Error>] = [:]

    public init(send: @escaping (Data) throws -> Void) {
        self.transport = send
    }

    public func request(_ request: ControlRequest, timeout: Duration = .seconds(15)) async throws -> ControlResponse {
        let id = nextID
        nextID += 1
        let data = try ControlFrame.request(id: id, request).encoded()

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finish(id, with: .failure(RemoteError.timeout))
        }
        defer { timeoutTask.cancel() }

        let response = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try transport(data)
            } catch {
                finish(id, with: .failure(error))
            }
        }
        if case .failure(let message) = response { throw RemoteError.remote(message) }
        return response
    }

    /// Ratón y teclado: se mandan sin esperar respuesta.
    public func send(_ input: InputEvent) throws {
        try transport(ControlFrame.input(input).encoded())
    }

    public func receive(_ data: Data) {
        guard let frame = try? ControlFrame(data: data) else { return }
        switch frame {
        case .response(let id, let response): finish(id, with: .success(response))
        case .event(let event): onEvent?(event)
        case .request, .input: break
        }
    }

    /// Falla todas las peticiones en curso (al perder la conexión).
    public func cancelAll() {
        for id in pending.keys { finish(id, with: .failure(RemoteError.notConnected)) }
    }

    private func finish(_ id: Int, with result: Result<ControlResponse, Error>) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(with: result)
    }
}
