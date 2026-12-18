import Foundation

/// Bitrates for the screen video. Screens are mostly still and then move all at once (a scroll, a
/// window): the encoder needs headroom ready for that moment, or text turns into blocks.
struct ScreenVideoTuning: Equatable {
    /// The encoder never goes below this, even when the estimate dips.
    let minBitrate: Int
    /// Where the bandwidth estimate starts, instead of WebRTC's ~300 kbps.
    let startBitrate: Int
    let maxBitrate: Int
    /// WebRTC lowers the rate by itself (never the resolution) when the network or the device can't keep up.
    let maxFramerate: Int

    init(_ media: PeerLink.Media) {
        switch media {
        case .phoneScreen:
            // 592×1280 (an iPhone scaled to 1280) at up to 60 fps, as smooth as the iPhone itself.
            minBitrate = 1_000_000
            startBitrate = 8_000_000
            maxBitrate = 16_000_000
            maxFramerate = 60
        case .macScreen:
            // The Mac's full display, possibly over 4G: a lower floor, the same high start.
            minBitrate = 600_000
            startBitrate = 3_000_000
            maxBitrate = 6_000_000
            maxFramerate = PeerLink.screenMaxFramerate
        }
    }
}
