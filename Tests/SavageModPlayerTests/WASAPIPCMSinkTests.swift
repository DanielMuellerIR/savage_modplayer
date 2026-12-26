#if os(Windows)
import Dispatch
import Foundation
import XCTest
@testable import SavageModPlayerCore

final class WASAPIPCMSinkTests: XCTestCase {
    func testStopBeforeStartRemainsNotStarted() throws {
        let sink = WASAPIPCMSink()
        XCTAssertEqual(sink.waitUntilFinished(), .notStarted)
        try sink.pause()
        try sink.resume()
        sink.stop()
        sink.stop()

        XCTAssertFalse(sink.isRunning)
        XCTAssertEqual(sink.waitUntilFinished(), .notStarted)
        XCTAssertThrowsError(try sink.start { _, _ in 0 }) { error in
            guard case PCMSinkError.invalidState = error else {
                return XCTFail("Erwartet wurde invalidState, erhalten: \(error)")
            }
        }
    }

    func testInvalidFormatFailsBeforeOpeningAudioDevice() {
        for format in [
            PCMFormat(sampleRate: .infinity),
            PCMFormat(sampleRate: 44_100.5),
            PCMFormat(channels: 3)
        ] {
            let sink = WASAPIPCMSink(format: format)
            XCTAssertThrowsError(try sink.start { _, _ in 0 }) { error in
                guard case PCMSinkError.unsupportedFormat(let rejected) = error else {
                    return XCTFail("Erwartet wurde unsupportedFormat, erhalten: \(error)")
                }
                XCTAssertEqual(rejected, format)
            }
            guard case .failed = sink.waitUntilFinished() else {
                return XCTFail("Der Startfehler muss für Wartende abrufbar bleiben.")
            }
        }
    }

    func testEmptyAndPartialSourceFinishAt44100WithStereo() throws {
        try requireDefaultAudioDevice()
        for wantedFrames in [0, 257] {
            let sink = WASAPIPCMSink(format: PCMFormat(sampleRate: 44_100, channels: 2))
            defer { sink.stop() }
            let supplied = LockFreeAtomicUInt64(0)
            let invalidBuffer = LockFreeAtomicUInt64(0)
            try sink.start { destination, frames in
                if destination.count != frames * 2 { invalidBuffer.storeRelaxed(1) }
                let previous = Int(supplied.loadRelaxed())
                let count = min(wantedFrames - previous, frames)
                destination.baseAddress?.update(repeating: 0, count: count * 2)
                supplied.storeRelease(UInt64(previous + count))
                return count
            }

            let waiter = DispatchGroup()
            waiter.enter()
            DispatchQueue.global().async {
                _ = sink.waitUntilFinished()
                waiter.leave()
            }
            guard waiter.wait(timeout: .now() + 5) == .success else {
                return XCTFail("Der Sink meldet das Quellenende nicht.")
            }
            XCTAssertEqual(sink.waitUntilFinished(), .sourceFinished)
            XCTAssertEqual(supplied.loadAcquire(), UInt64(wantedFrames))
            XCTAssertEqual(invalidBuffer.loadAcquire(), 0)
            XCTAssertFalse(sink.isRunning)
        }
    }

    func testPauseResumeAndConcurrentStopOfMonoStream() throws {
        try requireDefaultAudioDevice()
        let sink = WASAPIPCMSink(format: WASAPIPCMSink.hardwareFormat(channels: 1))
        defer { sink.stop() }
        let supplied = LockFreeAtomicUInt64(0)
        try sink.start { destination, frames in
            destination.baseAddress?.update(repeating: 0, count: frames)
            supplied.storeRelease(supplied.loadRelaxed() + UInt64(frames))
            return frames
        }
        XCTAssertTrue(sink.isRunning)
        try sink.pause()
        XCTAssertFalse(sink.isRunning)
        // Ein bereits laufender Renderblock darf vor dem Anhalten noch enden.
        Thread.sleep(forTimeInterval: 0.1)
        let beforePause = supplied.loadAcquire()
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertEqual(supplied.loadAcquire(), beforePause)

        try sink.resume()
        XCTAssertTrue(sink.isRunning)
        let deadline = DispatchTime.now() + .seconds(2)
        while supplied.loadAcquire() == beforePause, DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertGreaterThan(supplied.loadAcquire(), beforePause)
        try sink.pause()

        DispatchQueue.concurrentPerform(iterations: 4) { _ in sink.stop() }
        XCTAssertEqual(sink.waitUntilFinished(), .stopped)
        XCTAssertFalse(sink.isRunning)
    }

    private func requireDefaultAudioDevice() throws {
        if WASAPIPCMSink.defaultMixRate() == 0 {
            throw XCTSkip("Kein erreichbares Windows-Standardgerät für die Audiowiedergabe.")
        }
    }
}
#endif
