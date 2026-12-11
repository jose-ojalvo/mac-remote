import Foundation

/// Waiting, injected so notices and polling don't slow tests down.
public typealias Sleep = @Sendable (Duration) async -> Void

public enum Clock {
    /// Real time; returns early (without throwing) if the task is cancelled.
    public static let live: Sleep = { duration in try? await Task.sleep(for: duration) }
}
