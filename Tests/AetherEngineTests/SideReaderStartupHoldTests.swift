import Foundation
import Testing
@testable import AetherEngine

/// A subtitle side reader is a second full copy of the stream on Matroska (#240). Opened while the
/// session is still starting, it reads 32 MB ranges alongside the video path before the first frame
/// plays, which on Wi-Fi delays playback for cues the main pump already harvests.
/// So a side reader opens only once the transport has rolled.
struct SideReaderStartupHoldTests {

    @Test("a starting session holds side-reader opens until the transport rolls")
    func startupHoldsOpens() {
        let gate = SideReaderLinkGate()
        let link = SideReaderLinkArbiter(gate: gate)
        gate.setStartupHold(true)
        #expect(link.shouldDeferOpen())
        gate.setStartupHold(false)
        #expect(link.shouldDeferOpen() == false)
    }

    @Test("only a session that means to play and has not rolled holds")
    func holdRule() {
        #expect(AetherEngine.sideReadersWaitForFirstRoll(state: .loading, hasTransportRolled: false))
        #expect(AetherEngine.sideReadersWaitForFirstRoll(state: .playing, hasTransportRolled: false))
        #expect(!AetherEngine.sideReadersWaitForFirstRoll(state: .playing, hasTransportRolled: true))
        // A session loaded paused never rolls on its own, so it must not hold its readers.
        #expect(!AetherEngine.sideReadersWaitForFirstRoll(state: .paused, hasTransportRolled: false))
        #expect(!AetherEngine.sideReadersWaitForFirstRoll(state: .idle, hasTransportRolled: false))
    }

    @Test("the engine raises the hold for a new session and drops it on the first roll")
    @MainActor
    func engineWiring() throws {
        let engine = try AetherEngine()
        engine.state = .loading
        #expect(engine.sideReaderLinkGate.holdsOpens)
        engine.hasTransportRolled = true
        #expect(!engine.sideReaderLinkGate.holdsOpens)
    }
}
