import AetherLibavutil
import Foundation
import Testing
@testable import AetherEngine

/// `LoadOptions.resumeSnapBackSeconds`: a resume may start at the keyframe that opens its segment, so
/// AVPlayer shows that keyframe instead of decoding up to the exact second first.
@Suite("VOD resume snap", .serialized, .timeLimit(.minutes(1)))
struct VODResumeSnapTests {

    private static let milliseconds = AVRational(num: 1, den: 1000)

    @Test("on at 15 s by default, nil turns it off, and a value that is no number keeps the default")
    func defaults() {
        #expect(LoadOptions().resumeSnapBackSeconds == 15)
        #expect(LoadOptions(resumeSnapBackSeconds: nil).resumeSnapBackSeconds == nil)
        var options = LoadOptions()
        options.resumeSnapBackSeconds = .nan
        #expect(options == LoadOptions())
        #expect(LoadOptions(resumeSnapBackSeconds: .infinity) == LoadOptions())
        #expect(LoadOptions(resumeSnapBackSeconds: 8).resumeSnapBackSeconds == 8)
    }

    @Test("a resume starts at its segment's keyframe only within the limit", arguments: [
        (133.0, 120.245, 15.0, 120.245),
        (133.0, 120.245, 10.0, 133.0),
        (133.0, 133.0, 15.0, 133.0),
        (0.0, 0.0, 15.0, 0.0),
        (133.0, 120.245, -3.0, 133.0),
    ] as [(Double, Double, Double, Double)])
    func snap(start: Double, segmentStart: Double, limit: Double, expected: Double) {
        #expect(HLSVideoEngine.resumeSnapStart(
            start, segmentStart: segmentStart, maxBackSeconds: limit, boundariesAreKeyframes: true) == expected)
    }

    @Test("no limit, or a plan not cut on keyframes, keeps the exact start")
    func exactWhenNotAsked() {
        #expect(HLSVideoEngine.resumeSnapStart(
            133, segmentStart: 120.245, maxBackSeconds: nil, boundariesAreKeyframes: true) == 133)
        #expect(HLSVideoEngine.resumeSnapStart(
            133, segmentStart: 132, maxBackSeconds: 15, boundariesAreKeyframes: false) == 133)
    }

    @Test("the plan names the keyframe a resume lands behind", arguments: [
        (2.0, 133.0, 132.0),
        (15.0, 133.0, 120.0),
        (4.0, 1800.5, 1800.0),
    ] as [(Double, Double, Double)])
    func planKeyframe(gop: Double, start: Double, keyframe: Double) {
        let keyframes = stride(from: 0.0, to: 3600, by: gop).map { Int64(($0 * 1000).rounded()) }
        let cut = VODSegmentCut(requestedSeconds: nil)
        let plan = HLSVideoEngine.finalizedPlan(
            HLSVideoEngine.buildKeyframeSegmentPlan(
                keyframes: keyframes, videoTimeBase: Self.milliseconds, sourceDurationSeconds: 3600,
                targetSeconds: cut.targetSeconds),
            minDurationSeconds: cut.shortSegmentFloorSeconds, keyframeAdvance: 0, keyframes: keyframes).plan
        let index = HLSVideoEngine.segmentIndex(in: plan, forPlaylistTime: start)
        #expect(abs(plan[index].startSeconds - keyframe) < 0.001)
        #expect(HLSVideoEngine.resumeSnapStart(
            start, segmentStart: plan[index].startSeconds, maxBackSeconds: 15,
            boundariesAreKeyframes: true) == plan[index].startSeconds)
    }

    @Test("the option does not split parked sessions")
    func parking() {
        #expect(LoadOptions(resumeSnapBackSeconds: nil).normalizedForSessionParking
            == LoadOptions().normalizedForSessionParking)
    }
}
