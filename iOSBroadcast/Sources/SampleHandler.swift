import CoreMedia
import Foundation
import RemoteKit
import RemoteKitRTC
import ReplayKit

/// The iPhone's screen broadcast (ReplayKit): sends what's on screen to the paired Mac, which
/// shows it in a window. Only video: iOS doesn't let anything control the iPhone from outside.
final class SampleHandler: RPBroadcastSampleHandler {
    private var caster: ScreenCaster?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        guard let group = CasterKeychain.accessGroup, let credentials = CasterKeychain.load(accessGroup: group),
              let identity = try? credentials.identity() else {
            finish(L("Abre Mac Remote y conéctate a tu Mac antes de mostrar la pantalla."))
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let caster = ScreenCaster(server: credentials.server, macKey: credentials.macKey, identity: identity)
                caster.onState = { [weak self] state in
                    switch state {
                    case .refused: self?.finish(L("Tu Mac no acepta esta emisión. Abre Mac Remote conectado al Mac y vuelve a intentarlo."))
                    case .stoppedByMac: self?.finish(L("Se dejó de mostrar desde el Mac."))
                    default: break
                    }
                }
                self.caster = caster
                caster.start()
            }
        }
    }

    override func broadcastFinished() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.caster?.stop()
                self.caster = nil
            }
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, let caster, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let orientation = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
        caster.push(pixelBuffer, timestampNs: Int64(CMTimeGetSeconds(time) * 1_000_000_000), rotation: Self.rotation(orientation))
    }

    /// ReplayKit's orientation (CGImagePropertyOrientation) as the turn the Mac has to give the image.
    static func rotation(_ orientation: NSNumber?) -> Int {
        switch orientation.flatMap({ CGImagePropertyOrientation(rawValue: $0.uint32Value) }) {
        case .left?: 90
        case .down?: 180
        case .right?: 270
        default: 0
        }
    }

    private func finish(_ reason: String) {
        finishBroadcastWithError(NSError(domain: "MacRemoteBroadcast", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]))
    }
}
