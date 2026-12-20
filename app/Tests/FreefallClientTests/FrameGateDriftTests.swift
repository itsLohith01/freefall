import Testing
@testable import FreefallClient
@testable import FreefallCore

struct FrameGateDriftTests {
    @Test func reportsGradualChangesAgainstTheLastChangedFrame() {
        var gate = FrameGate(threshold: 6)
        var grid = [UInt8](repeating: 80, count: FrameGate.cols * FrameGate.rows)
        let changedCell = 10 * FrameGate.cols + 9
        #expect(gate.feed(grid, width: 1280, height: 800) == [0, 0, 1280, 800])

        grid[changedCell] = 84
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
        grid[changedCell] = 88
        #expect(gate.feed(grid, width: 1280, height: 800) == [45, 50, 5, 5])
        #expect(gate.feed(grid, width: 1280, height: 800) == nil)
    }

    @Test func activeFPSClampsToTwoThroughFiveWithDefaultFour() {
        var opts = CaptureOptions()
        #expect(opts.effectiveFPS == 4)
        opts.activeFPS = 1
        #expect(opts.activeFPS == 2 && opts.effectiveFPS == 2)
        opts.activeFPS = 10
        #expect(opts.activeFPS == 5 && opts.effectiveFPS == 5)
    }

    @Test func unchangedGridEmitsControlHeartbeatWithoutJPEG() throws {
        var frames: [CapturedFrame] = []
        var heartbeats: [FrameHeartbeat] = []
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { frames.append($0) }
        c.onUnchanged = { heartbeats.append($0) }
        c.display = SecureFieldMaskTests.area
        c.fullDisplay = SecureFieldMaskTests.area
        c.secureFields = { _ in .mask([]) }
        let pb = try SecureFieldMaskTests.white()

        c.process(pb, status: .complete, displayTime: nil, captured: c.clock.now())
        #expect(frames.count == 1 && heartbeats.isEmpty && c.framesSent == 1 && c.unchangedSent == 0)

        // Force heartbeat due on an unchanged frame: emits control message, NO JPEG.
        c.lastSent = -10
        c.process(pb, status: .complete, displayTime: nil, captured: c.clock.now())
        #expect(frames.count == 1)
        #expect(heartbeats.count == 1)
        #expect(heartbeats[0].meta.changed_rect == [])
        #expect(c.framesSent == 1 && c.unchangedSent == 1)
    }
}
