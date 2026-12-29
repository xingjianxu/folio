#if os(macOS) && DEBUG
import Testing
@testable import Folio

struct ScrollFrameStatisticsTests {
    @Test @MainActor func mixedTrialsSlowDownHoldAndReverseAtTheSameRow() {
        #expect(ScrollFrameProbe.mixedRow(elapsed: 0) == 0)
        #expect(ScrollFrameProbe.mixedRow(elapsed: 1.9) == 762)
        #expect(ScrollFrameProbe.mixedRow(elapsed: 2.1) == 766)
        for instant in [2.2, 2.7, 3.19] {
            #expect(ScrollFrameProbe.mixedRow(elapsed: instant) == 768)
        }
        #expect(abs(ScrollFrameProbe.mixedRow(elapsed: 4.1) - 384) < 0.001)
        #expect(ScrollFrameProbe.mixedRow(elapsed: 5.01) == 0)
    }

    @Test @MainActor func distinguishesOverlappingReadsAndContinuousVisibleWaits() {
        let work = ScrollFrameProbe.Work()
        work.beganReading(128)
        work.beganReading(128)
        work.endedReading(128)
        work.endedReading(128)
        work.beganReading(128)
        work.endedReading(128)
        #expect(work.reads == 3)
        #expect(work.duplicates == 1)

        work.viewport(missing: [128, 256], now: 1)
        work.viewport(missing: [128], now: 1.01)
        work.filled(256, now: 1.02)
        work.filled(128, now: 1.03)
        work.viewport(missing: [256], now: 1.05)
        work.filled(256, now: 1.06)
        work.viewport(missing: [384], now: 1.1)
        work.viewport(missing: [], now: 1.2)
        #expect(work.misses == 4)
        #expect(work.unfinished == 2)
        #expect(abs(work.waitMS - 40) < 0.001)
        #expect(abs(work.maxWaitMS - 30) < 0.001)
    }

    @Test @MainActor func requiresBothLaunchSwitchAndTestInstance() {
        let arguments = ["-FolioTestScrollFrames"]
        let environment = ["FOLIO_TEST_DATA_DIR": "/tmp/fixture"]
        #expect(ScrollFrameProbe.fixtureDirectory(arguments: [], environment: environment) == nil)
        #expect(ScrollFrameProbe.fixtureDirectory(arguments: arguments, environment: [:]) == nil)
        #expect(ScrollFrameProbe.fixtureDirectory(arguments: arguments, environment: environment)?.path == "/tmp/fixture")
    }

    @Test @MainActor func cachedAndPagedTrialsMoveAtTheSameSpeedAndReturnToZero() {
        for cached in [false, true] {
            let positions = (0...80).map { ScrollFrameProbe.targetRow(elapsed: Double($0) / 16, cached: cached) }
            #expect(positions.max() == (cached ? 96 : 768))
            #expect(positions.last == 0)
            #expect(zip(positions, positions.dropFirst()).allSatisfy { abs(abs($1 - $0) - 19.2) < 0.001 })
            #expect(ScrollFrameProbe.targetRow(elapsed: 5.01, cached: cached) == 0)
        }
    }

    @Test func nearestRanksAndActualRate() throws {
        var ticks = (0...18).map { Double($0) * 0.01 }
        ticks.append(contentsOf: [0.20, 0.25])
        let stats = try #require(ScrollFrameStatistics(timestamps: ticks, period: 0.01))
        #expect(stats.samples == 20)
        #expect(abs(stats.hz - 80) < 0.001)
        #expect(abs(stats.duration - 0.25) < 0.001)
        #expect(abs(stats.p50MS - 10) < 0.001)
        #expect(abs(stats.p95MS - 20) < 0.001)
        #expect(abs(stats.maxMS - 50) < 0.001)
        #expect(stats.longIntervals == 2)
    }

    @Test func longIntervalsExcludeTheBoundary() throws {
        let ticks = (0..<20).map { 2.0 * Double($0) } + [41]
        let stats = try #require(ScrollFrameStatistics(timestamps: ticks, period: 2))
        #expect(stats.longIntervals == 0)
    }

    @Test func rejectsInvalidOrInsufficientSamples() {
        let ticks = (0..<20).map(Double.init)
        #expect(ScrollFrameStatistics(timestamps: ticks, period: 1) == nil)
        for bad in [19.0, 18, .infinity, .nan] {
            #expect(ScrollFrameStatistics(timestamps: ticks + [bad], period: 1) == nil)
        }
        for bad in [0.0, -1, .infinity, .nan] {
            #expect(ScrollFrameStatistics(timestamps: ticks + [20], period: bad) == nil)
        }
    }
}
#endif
