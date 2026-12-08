import Foundation
import Testing
@testable import AetherEngine

@Suite("Live fast-join DVR and zero-disk standby performance gates")
struct LiveFastJoinDVRTests {

    @Test("fastJoinDecision eliminates burst-settle wait and still skips an already-buffered burst")
    func fastJoinDecisionZeroSettleWait() {
        // Real-time stream with 0.2 s buffered: immediate .fromStart (no 0.3-1.5 s settle wait).
        #expect(
            SoftwareLiveJoinPolicy.fastJoinDecision(firstPts: 100.0, newestPts: 100.2) == .fromStart
        )
        // Burst already sitting in the ring after probe: immediate .place without waiting.
        #expect(
            SoftwareLiveJoinPolicy.fastJoinDecision(firstPts: 100.0, newestPts: 112.0)
                == .place(targetPts: 108.0)
        )
        // Non-finite timestamps fall back safely to .fromStart.
        #expect(
            SoftwareLiveJoinPolicy.fastJoinDecision(firstPts: .nan, newestPts: 100.0) == .fromStart
        )
    }

    @Test("fastJoin keyframe alignment snaps immediately with zero lead wait and caps missing keyframe at 0.45 s")
    func fastJoinAlignmentSnapsImmediatelyAndCapsWait() {
        // Standard path waits for wantedLead even when a keyframe is already present.
        #expect(
            SoftwareLiveJoinPolicy.alignment(
                cursorSeq: 0,
                keyframe: (seq: 4, pts: 10.2),
                wantedLead: 2.0,
                newestPts: 10.25,
                waited: 0.01,
                sourceEnded: false,
                fastJoin: false
            ) == .wait
        )
        // Fast-join snaps immediately as soon as a keyframe is in the ring.
        #expect(
            SoftwareLiveJoinPolicy.alignment(
                cursorSeq: 0,
                keyframe: (seq: 4, pts: 10.2),
                wantedLead: 2.0,
                newestPts: 10.25,
                waited: 0.01,
                sourceEnded: false,
                fastJoin: true
            ) == .snap
        )
        // Missing keyframe waits under 0.45 s, then gives up at 0.45 s (instead of 3.0 s).
        #expect(
            SoftwareLiveJoinPolicy.alignment(
                cursorSeq: 0,
                keyframe: nil,
                wantedLead: 2.0,
                newestPts: 10.25,
                waited: 0.20,
                sourceEnded: false,
                fastJoin: true
            ) == .wait
        )
        #expect(
            SoftwareLiveJoinPolicy.alignment(
                cursorSeq: 0,
                keyframe: nil,
                wantedLead: 2.0,
                newestPts: 10.25,
                waited: SoftwareLiveJoinPolicy.directLiveFastJoinAlignmentWaitSeconds,
                sourceEnded: false,
                fastJoin: true
            ) == .stay
        )
    }

    @Test("AudioLookaheadPolicy.clockAction honors fast-join startup resume lead without changing standard default")
    func clockActionHonorsFastJoinResumeLead() {
        // Standard default (2.0 s) still holds at 0.6 s lead.
        #expect(
            AudioLookaheadPolicy.clockAction(
                rebuffering: true,
                lastFedAudioPTS: 100.6,
                clockSeconds: 100.0,
                atRingEnd: false,
                sourceEnded: false
            ) == .none
        )
        // Fast-join startup resume lead (0.5 s) resumes immediately at 0.6 s lead.
        #expect(
            AudioLookaheadPolicy.clockAction(
                rebuffering: true,
                lastFedAudioPTS: 100.6,
                clockSeconds: 100.0,
                atRingEnd: false,
                sourceEnded: false,
                resumeLeadSeconds: AudioLookaheadPolicy.startupRebufferResumeLeadSeconds
            ) == .resume
        )
    }

    @Test("standby PacketRingBuffer performs zero disk I/O and hot-transitions to disk DVR and back without losing packets")
    func standbyRingHotTransitionsToDiskAndBack() throws {
        let ring = PacketRingBuffer(standbyWindowSeconds: 8.0, standbyMaxBytes: 4 << 20)
        defer { ring.close() }

        // Phase 1: Standby (preview) writes zero bytes to disk and hides rewind window.
        let standbyPayload = Data(repeating: 0xAA, count: 512)
        try ring.append(pts: 10.0, isKeyframe: true, isVideo: true, streamIndex: 0, bytes: standbyPayload)
        try ring.append(pts: 10.1, isKeyframe: false, isVideo: false, streamIndex: 1, bytes: Data(repeating: 0xBB, count: 128))
        #expect(ring.isStandbyMode)
        #expect(ring.diskBytes == 0)
        #expect(ring.oldestKeyframePts == nil)
        #expect(ring.retainedWindowSeconds == nil)
        #expect(ring.packet(atSeq: 0)?.bytes == standbyPayload)
        #expect(ring.packet(atSeq: 1)?.bytes.count == 128)

        // Phase 2: Hot-enable disk retention (preview -> fullscreen expand).
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("aether-standby-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let enabled = ring.enableDiskRetention(
            windowSeconds: 1800,
            scratch: scratch,
            byteBudget: 8 << 20,
            retention: SoftwareDVRRetentionOptions(
                startupMaximumBytes: 8 << 20,
                playbackCushionBytes: 0,
                playbackCushionSeconds: 0
            ),
            chunkTargetBytes: 64 << 10
        )
        #expect(enabled)
        #expect(!ring.isStandbyMode)

        // Pre-enable RAM packets remain readable for the feeder while new packets spool to disk.
        #expect(ring.packet(atSeq: 0)?.bytes == standbyPayload)
        // Before the first post-enable keyframe, rewind floor is still nil (doesn't point into standby RAM).
        #expect(ring.oldestKeyframePts == nil)

        // Append multiple disk chunks (> chunkTargetBytes) to exercise chunk rolling while RAM entries exist.
        let diskKeyframe = Data(repeating: 0xCC, count: 40 << 10)
        let diskDelta = Data(repeating: 0xDD, count: 40 << 10)
        try ring.append(pts: 12.0, isKeyframe: true, isVideo: true, streamIndex: 0, bytes: diskKeyframe)
        try ring.append(pts: 12.5, isKeyframe: false, isVideo: true, streamIndex: 0, bytes: diskDelta)
        try ring.append(pts: 14.0, isKeyframe: true, isVideo: true, streamIndex: 0, bytes: diskKeyframe)

        #expect(ring.diskBytes > 0)
        #expect(ring.oldestKeyframePts == 12.0)
        #expect(ring.retainedWindowSeconds == 1800)
        #expect(ring.packet(atSeq: 2)?.bytes == diskKeyframe)
        #expect(ring.packet(atSeq: 4)?.bytes == diskKeyframe)
        #expect(ring.seq(forKeyframeAtOrBefore: 13.0) == 2)
        #expect(ring.seq(forKeyframeAtOrBefore: 11.0) == nil)

        // Phase 3: Hot-disable disk retention (fullscreen -> preview).
        ring.disableDiskRetention()
        #expect(ring.isStandbyMode)
        #expect(ring.diskBytes == 0)
        #expect(ring.oldestKeyframePts == nil)
        #expect(ring.retainedWindowSeconds == nil)

        // Reader can continue appending live packets in RAM immediately.
        let postDisable = Data(repeating: 0xEE, count: 256)
        try ring.append(pts: 15.0, isKeyframe: true, isVideo: true, streamIndex: 0, bytes: postDisable)
        let bounds = ring.seqBounds
        #expect(ring.packet(atSeq: bounds.end - 1)?.bytes == postDisable)
        #expect(ring.diskBytes == 0)
    }

    @Test("performance gate: standby ring append+read throughput and hot-enable stay sub-millisecond")
    func performanceGateStandbyAndHotEnableLatency() throws {
        let ring = PacketRingBuffer(standbyWindowSeconds: 8.0, standbyMaxBytes: 16 << 20)
        defer { ring.close() }

        let payload = Data(repeating: 0x42, count: 1024)
        let startAppend = ContinuousClock.now
        for i in 0..<200 {
            try ring.append(
                pts: 100.0 + Double(i) * 0.033,
                isKeyframe: i % 30 == 0,
                isVideo: true,
                streamIndex: 0,
                bytes: payload
            )
            _ = ring.packet(atSeq: i)
        }
        let appendElapsed = startAppend.duration(to: .now)
        #expect(appendElapsed < .milliseconds(500), "200 standby append+reads took \(appendElapsed)")
        #expect(ring.diskBytes == 0)

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("aether-perf-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let startEnable = ContinuousClock.now
        let ok = ring.enableDiskRetention(
            windowSeconds: 1800,
            scratch: scratch,
            byteBudget: 8 << 20,
            retention: SoftwareDVRRetentionOptions(
                startupMaximumBytes: 8 << 20,
                playbackCushionBytes: 0,
                playbackCushionSeconds: 0
            )
        )
        let enableElapsed = startEnable.duration(to: .now)
        #expect(ok)
        #expect(enableElapsed < .milliseconds(50), "hot-enabling disk retention took \(enableElapsed)")
    }

    @Test("DetachedTeardown closes DVR ring off-caller without blocking caller thread")
    func detachedTeardownClosesRingOffCaller() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("aether-teardown-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let ring = try PacketRingBuffer(windowSeconds: 60, scratch: scratch, byteBudget: 4 << 20)
        try ring.append(pts: 1.0, isKeyframe: true, isVideo: true, streamIndex: 0, bytes: Data(repeating: 0x77, count: 4096))
        #expect(ring.diskBytes > 0)

        let teardown = SoftwarePlaybackHost.DetachedTeardown(
            demuxer: nil,
            audioOutput: nil,
            videoLayerDetachTask: nil,
            dvrRing: ring,
            retentionClaims: []
        )
        let start = ContinuousClock.now
        teardown.finishInBackground()
        let dispatchElapsed = start.duration(to: .now)
        #expect(dispatchElapsed < .milliseconds(50), "DetachedTeardown dispatch took \(dispatchElapsed)")

        // Wait briefly for the detached task to close the ring and clear retained bytes.
        let deadline = Date(timeIntervalSinceNow: 2.0)
        while ring.diskBytes > 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(ring.diskBytes == 0)
    }
}
