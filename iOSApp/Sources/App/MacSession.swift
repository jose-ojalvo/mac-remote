import Foundation
import PhoneCore
import RemoteKit
import RemoteKitRTC
import UIKit

/// Composition root of one connection: the adapter and the features that live as long as it does
/// (dashboard, audio, clipboard history), plus factories for the ones that live as long as their view.
@MainActor
final class MacSession: SessionFeatures {
    let mac: PairedMac
    let connection: MacConnection
    let dashboard: Store<DashboardState, DashboardIntent>
    /// Owned here, not by a view: sound and microphone keep going wherever the user goes, and
    /// the Mac's screen floats (Picture in Picture) while they do.
    let audio: Store<AudioState, AudioIntent>
    /// Owned here so it keeps recording while the screen view comes and goes.
    let clipboard: Store<ClipboardState, ClipboardIntent>

    init(mac: PairedMac, identity: DeviceIdentity) {
        self.mac = mac
        let connection = MacConnection(mac: mac, identity: identity)
        self.connection = connection
        dashboard = Store(DashboardState(mac: mac), reduce: DashboardFeature(mac: connection).reduce)
        audio = Store(
            AudioState(),
            reduce: AudioFeature(
                mac: connection, audio: connection, screen: connection, pictureInPicture: connection.pictureInPicture
            ).reduce
        )
        let history = ClipboardHistoryFile()
        clipboard = Store(
            ClipboardState(history: ClipboardHistory(history.load())),
            reduce: ClipboardFeature(mac: connection, screen: connection, storage: history, phone: SystemClipboard()).reduce
        )
        dashboard.send(.start)
        audio.send(.start)
        clipboard.send(.start)
    }

    func makeScreen() -> Store<ScreenState, ScreenIntent> {
        Store(
            ScreenState(phase: connection.phase, linkGeneration: connection.linkGeneration),
            reduce: ScreenFeature(mac: connection, screen: connection).reduce
        )
    }

    func makeTools(_ kind: ToolSheet) -> Store<ToolsState, ToolsIntent> {
        Store(ToolsState(kind: kind), reduce: ToolsFeature(mac: connection).reduce)
    }

    func makePermissions() -> Store<PermissionsState, PermissionsIntent> {
        Store(PermissionsState(), reduce: PermissionsFeature(mac: connection, screen: connection).reduce)
    }

    func makeScreenVideo() -> RemoteScreenView? {
        connection.makeScreenView()
    }

    var pictureInPictureSource: UIView { connection.pictureInPicture.sourceView }

    /// The connection is over (another Mac, forgotten): stop it and its features.
    func end() {
        connection.stop()
        dashboard.cancelAll()
        audio.cancelAll()
        clipboard.cancelAll()
    }
}
