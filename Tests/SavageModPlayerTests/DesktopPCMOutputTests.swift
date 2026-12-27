#if os(Linux) || os(Windows)
import Foundation
import XCTest
@testable import SavageModPlayerCore

private final class ControlledDesktopSink: PCMSink, @unchecked Sendable {
    let format = PCMFormat()
    var isRunning: Bool { true }
    private let condition = NSCondition()
    private var reason: PCMSinkFinishReason?
    var render: PCMRenderBlock?
    func start(render: @escaping PCMRenderBlock) throws { self.render = render }
    func pause() throws {}
    func resume() throws {}
    func stop() { finish(.stopped) }
    func finish(_ value: PCMSinkFinishReason) {
        condition.lock(); defer { condition.unlock() }
        if reason == nil { reason = value }
        condition.broadcast()
    }
    func waitUntilFinished() -> PCMSinkFinishReason {
        condition.lock(); defer { condition.unlock() }
        while reason == nil { condition.wait() }
        return reason!
    }
}

final class DesktopPCMOutputTests: XCTestCase {
    @MainActor func testPreviewFinishesAfterShortFinalBlock() async throws {
        let sink = ControlledDesktopSink()
        let output = DesktopPCMOutput(makeSink: { _ in sink })
        defer { output.stop() }
        var drained = false
        output.onFinished = { drained = true }
        try output.start(block: { _, _, _ in }, sleepTimer: SleepTimerSignal(),
                         volume: 1, ledFilter: false, initiallyPaused: false, frameLimit: 10)
        let render = try XCTUnwrap(sink.render)
        var samples = [Float](repeating: 0, count: 16)
        samples.withUnsafeMutableBufferPointer { buffer in
            for expected in [8, 2, 0] { XCTAssertEqual(render(buffer, 8), expected) }
        }
        sink.finish(.sourceFinished)
        for _ in 0..<100 where !drained { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(drained)
    }

    @MainActor func testUnexpectedSinkFailureIsDeliveredAndStoppedGenerationIsIgnored() async throws {
        for stopped in [false, true] {
            let sink = ControlledDesktopSink()
            let output = DesktopPCMOutput(makeSink: { _ in sink })
            var errors: [String] = []
            output.onFailure = { errors.append($0) }
            try output.start(block: { _, _, _ in }, sleepTimer: SleepTimerSignal(),
                             volume: 1, ledFilter: false, initiallyPaused: false)
            if stopped { output.stop() }
            sink.finish(.failed("synthetic device loss"))
            for _ in 0..<100 where errors.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertEqual(errors, stopped ? [] : ["synthetic device loss"])
            output.stop()
        }
    }
}
#endif
