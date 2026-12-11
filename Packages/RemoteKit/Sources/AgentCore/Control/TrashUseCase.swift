import Foundation
import RemoteKit

/// The Mac's trashes, one per volume.
public struct TrashUseCase: Sendable {
    private let store: TrashStoring

    public init(store: TrashStoring) {
        self.store = store
    }

    func list() async -> [Trash] {
        let store = store
        return await ToolsUseCase.detached { Self.trashes(in: store) }
    }

    func empty(volume path: String) async throws -> TrashEmptied {
        let store = store
        return try await ToolsUseCase.detached { try Self.empty(volume: path, in: store) }
    }

    /// The trash folders that can be read, with their size.
    static func trashes(in store: TrashStoring) -> [Trash] {
        store.volumes().compactMap { volume in
            store.trashSize(of: volume).map { Trash(volume: volume.url.path, title: volume.title, bytes: $0) }
        }
    }

    /// Only accepts volumes that the Mac itself sees as mounted: the path coming from the iPhone
    /// isn't used for anything else.
    static func empty(volume path: String, in store: TrashStoring) throws -> TrashEmptied {
        guard let volume = store.volumes().first(where: { $0.url.path == path }), store.hasTrash(on: volume) else {
            throw AgentError(L("Ese disco ya no está conectado al Mac."))
        }
        guard let before = store.trashSize(of: volume) else {
            // swiftlint:disable:next line_length
            throw AgentError(L("macOS no deja a Mac Remote abrir la papelera de \(volume.title). Dale Acceso total al disco en Ajustes del Sistema → Privacidad y seguridad."))
        }
        let failures = store.emptyTrash(of: volume)
        let after = store.trashSize(of: volume) ?? 0
        return TrashEmptied(freed: before > after ? before - after : 0, remainingItems: failures)
    }
}
