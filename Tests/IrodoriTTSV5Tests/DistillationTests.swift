import XCTest
@testable import IrodoriTTSV5

final class DistillationTests: XCTestCase {
    func testStepSchedules() {
        typealias Generator = IrodoriV5Distillation.Generator
        XCTAssertEqual(Generator.mf.schedule, [1, 0.75, 0.5, 0.25, 0])
        XCTAssertEqual(Generator.pdd2.schedule, [1, 0.70710677, 0])
        XCTAssertEqual(Generator.pdd4.schedule, [1, 0.9238795, 0.70710677, 0.38268343, 0])
    }

    #if arch(arm64)
    @available(macOS 15, iOS 18, *)
    func testDecoderCoverage() {
        for frames in 13...256 {
            let windows = TrialDecoder.waveWindows(frames: frames)
            var start = 0
            for w in windows {
                XCTAssertEqual(start, w.left + w.skip)
                XCTAssertGreaterThan(w.count, 0)
                XCTAssertLessThanOrEqual(w.left + w.width, frames)
                XCTAssertTrue(w.left == 0 || w.skip >= 9)
                start += w.count
                XCTAssertTrue(start == frames || w.width - w.skip - w.count >= 9)
            }
            XCTAssertEqual(start, frames)
        }
    }
    @available(macOS 15, iOS 18, *)
    func testFlexibleDecoderCoverage() {
        XCTAssertTrue(TrialDecoder.flexibleWindows(frames: 12).isEmpty)
        for frames in 13...256 {
            let windows = TrialDecoder.flexibleWindows(frames: frames)
            if frames <= 80 { XCTAssertEqual(windows.count, 1) }
            var next = 0
            for w in windows {
                XCTAssertEqual(w.left + w.skip, next)
                XCTAssertTrue((13...80).contains(w.width))
                XCTAssertTrue(w.left >= 0 && w.left + w.width <= frames)
                XCTAssertEqual(w.skip, next == 0 ? 0 : 9)
                XCTAssertGreaterThan(w.count, 0)
                next += w.count
                XCTAssertEqual(w.width - w.skip - w.count, next == frames ? 0 : 9)
            }
            XCTAssertEqual(next, frames)
        }
    }
    @available(macOS 15, iOS 18, *)
    func testWindowPlannerCoversEverySampleAndAvoidsDuplicateWork() {
        let sizes = [32, 48, 56, 64, 80, 120]
        for frames in 13...256 {
            let windows = TrialDecoder.flexibleWindows(frames: frames, widths: sizes)
            var next = 0
            for window in windows {
                XCTAssertEqual(window.left + window.skip, next)
                XCTAssertGreaterThan(window.count, 0)
                XCTAssertTrue((13...120).contains(window.width))
                XCTAssertLessThanOrEqual(window.left + window.width, frames)
                XCTAssertEqual(window.skip, next == 0 ? 0 : 9)
                next += window.count
                XCTAssertEqual(window.width - window.count - window.skip, next == frames ? 0 : 9)
            }
            XCTAssertEqual(next, frames)
            // Compare against all possible total capacities per number of calls.
            // In the gap between 80 and 120, two small calls can cost less.
            var capacities: Set<Int> = [0]
            var minimum = Int.max
            for calls in 1...4 {
                capacities = Set(capacities.flatMap { sum in sizes.map { sum + $0 } })
                let required = frames + 18 * (calls - 1)
                if let width = capacities.filter({ $0 >= required }).min() {
                    minimum = min(minimum, width + 8 * calls)
                }
            }
            let cost = windows.reduce(0) { sum, window in
                sum + (sizes.first(where: { $0 >= window.width }) ?? 1000) + 8
            }
            XCTAssertEqual(cost, minimum, "Frame count: \(frames)")
        }
    }
    #endif
}
