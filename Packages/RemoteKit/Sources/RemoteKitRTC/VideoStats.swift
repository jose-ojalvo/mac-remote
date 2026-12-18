import Foundation
import WebRTC

/// What WebRTC reports about the screen video: to measure quality and delay, and for diagnostics.
public struct VideoStats: Equatable, Sendable {
    public struct Outbound: Equatable, Sendable {
        public var framesEncoded = 0
        /// Sum of the quantizer over the frames: divided by them, the higher, the blockier
        /// (H.264: < 25 sharp, > 35 visibly blocky).
        public var qpSum: Double = 0
        public var bytesSent = 0
        public var width = 0
        public var height = 0
        public var framesPerSecond: Double = 0
        public var averageEncodeMs: Double = 0
        public var qualityLimitation = ""
        public var encoder = ""
        public var keyFrames = 0
        public var hugeFrames = 0
        public var targetBitrate: Double = 0
        /// Average time packets wait in the pacer before leaving.
        public var averagePacerMs: Double = 0
    }

    public struct Inbound: Equatable, Sendable {
        public var framesDecoded = 0
        public var framesDropped = 0
        public var framesPerSecond: Double = 0
        public var width = 0
        public var height = 0
        /// Average time a frame waits in the jitter buffer.
        public var averageJitterBufferMs: Double = 0
        public var averageDecodeMs: Double = 0
        public var packetsLost = 0
        public var nacks = 0
        public var keyframeRequests = 0
        public var freezes = 0
    }

    public var outbound: Outbound?
    public var inbound: Inbound?

    init(report: RTCStatisticsReport) {
        for stat in report.statistics.values where (stat.values["kind"] as? String) == "video" {
            let values = stat.values
            func number(_ key: String) -> Double { (values[key] as? NSNumber)?.doubleValue ?? 0 }
            switch stat.type {
            case "outbound-rtp":
                var out = Outbound()
                out.framesEncoded = Int(number("framesEncoded"))
                out.qpSum = number("qpSum")
                out.bytesSent = Int(number("bytesSent"))
                out.width = Int(number("frameWidth"))
                out.height = Int(number("frameHeight"))
                out.framesPerSecond = number("framesPerSecond")
                out.averageEncodeMs = out.framesEncoded > 0 ? number("totalEncodeTime") * 1000 / Double(out.framesEncoded) : 0
                out.qualityLimitation = values["qualityLimitationReason"] as? String ?? ""
                out.encoder = values["encoderImplementation"] as? String ?? ""
                out.keyFrames = Int(number("keyFramesEncoded"))
                out.hugeFrames = Int(number("hugeFramesSent"))
                out.targetBitrate = number("targetBitrate")
                let packets = number("packetsSent")
                out.averagePacerMs = packets > 0 ? number("totalPacketSendDelay") * 1000 / packets : 0
                outbound = out
            case "inbound-rtp":
                var inbound = Inbound()
                inbound.framesDecoded = Int(number("framesDecoded"))
                inbound.framesDropped = Int(number("framesDropped"))
                inbound.framesPerSecond = number("framesPerSecond")
                inbound.width = Int(number("frameWidth"))
                inbound.height = Int(number("frameHeight"))
                let emitted = number("jitterBufferEmittedCount")
                inbound.averageJitterBufferMs = emitted > 0 ? number("jitterBufferDelay") * 1000 / emitted : 0
                inbound.averageDecodeMs = inbound.framesDecoded > 0 ? number("totalDecodeTime") * 1000 / Double(inbound.framesDecoded) : 0
                inbound.packetsLost = Int(number("packetsLost"))
                inbound.nacks = Int(number("nackCount"))
                inbound.keyframeRequests = Int(number("pliCount") + number("firCount"))
                inbound.freezes = Int(number("freezeCount"))
                self.inbound = inbound
            default:
                break
            }
        }
    }
}

public extension PeerLink {
    /// The connection's current video statistics (nil once closed).
    func videoStats() async -> VideoStats? {
        guard let connection = peerConnection else { return nil }
        return await withCheckedContinuation { continuation in
            connection.statistics { report in continuation.resume(returning: VideoStats(report: report)) }
        }
    }
}
