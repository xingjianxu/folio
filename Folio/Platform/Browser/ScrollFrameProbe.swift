#if os(macOS) && DEBUG
import AppKit
import QuartzCore

/// Main-run-loop callback timing. This does not observe GPU presentation.
struct ScrollFrameStatistics: Encodable {
    let samples: Int
    let duration: Double
    let hz: Double
    let periodMS: Double
    let p50MS: Double
    let p95MS: Double
    let maxMS: Double
    let longIntervals: Int

    init?(timestamps: [Double], period: Double) {
        guard period.isFinite, period > 0, timestamps.count >= 21 else { return nil }
        let intervals = zip(timestamps.dropFirst(), timestamps).map(-).sorted()
        guard intervals.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let seconds = intervals.reduce(0, +)
        guard seconds.isFinite, (Double(intervals.count) / seconds).isFinite else { return nil }
        samples = intervals.count
        duration = seconds
        hz = Double(samples) / seconds
        periodMS = period * 1000
        p50MS = intervals[(samples * 50 + 99) / 100 - 1] * 1000
        p95MS = intervals[(samples * 95 + 99) / 100 - 1] * 1000
        maxMS = intervals[samples - 1] * 1000
        longIntervals = intervals.count { $0 > 1.5 * period }
    }
}

/// Drive the real clip view at a fixed wall-clock pace, even when callbacks are late.
/// The UI runner signals readiness after sizing the window. No AX queries during sampling.
@MainActor
final class ScrollFrameProbe: NSObject {
    // One isolated benchmark window. Weak registration also stops counting if
    // the runner is interrupted or the display link times out.
    static weak var active: ScrollFrameProbe?
    final class Work: Encodable {
        var rows = 0
        var layouts = 0
        var probes = 0
        var reads = 0
        var installs = 0
        var readMS = 0.0
        var installMS = 0.0
        var reuses = 0
        private(set) var duplicates = 0
        private(set) var misses = 0
        private(set) var unfinished = 0
        private(set) var waitMS = 0.0
        private(set) var maxWaitMS = 0.0
        var thumbnails = 0
        var cancellations = 0
        var hits = 0
        var inFlight = 0
        var peakInFlight = 0
        var mounted = Set<String>()
        var expected = 0
        var ready = 0
        var peakRSS: UInt64 = 0
        var rowHeight = 0.0
        var settledHeight = 0.0

        private var waiting: [Int: Double] = [:]
        private var reading: [Int: Int] = [:]

        enum CodingKeys: CodingKey {
            case rows, layouts, probes, reads, installs, readMS, installMS
            case reuses, duplicates, misses, unfinished, waitMS, maxWaitMS
            case thumbnails, cancellations, hits, peakInFlight, expected, ready, peakRSS, rowHeight, settledHeight
        }

        // This trial has a single, fixed listing. Count overlapping reads
        // of the same block, not normal rereads after eviction or short reads.
        func beganReading(_ start: Int) {
            reads += 1
            if reading[start] != nil { duplicates += 1 }
            reading[start, default: 0] += 1
        }

        func endedReading(_ start: Int) {
            if reading[start] == 1 { reading[start] = nil }
            else { reading[start]? -= 1 }
        }

        // Time each continuously visible miss once, through installation.
        // Leaving the viewport or ending the trial censors the sample.
        func viewport(missing: [Int], now: Double) {
            for start in waiting.keys where !missing.contains(start) {
                waiting[start] = nil
                unfinished += 1
            }
            for start in missing where waiting[start] == nil {
                misses += 1
                waiting[start] = now
            }
        }

        func filled(_ start: Int, now: Double) {
            guard let began = waiting.removeValue(forKey: start) else { return }
            let ms = (now - began) * 1000
            waitMS += ms
            maxWaitMS = max(maxWaitMS, ms)
        }
    }
    var work = Work()
    private var cpuStart: UInt64 = 0
    private var warmup: Double?

    private struct Trial: Encodable {
        let cached: Bool
        let mainMS: Double
        let work: Work
        let timing: ScrollFrameStatistics
        let peakRow: Int
        let finalRow: Int
        let moved: Int
    }

    private weak var table: NSTableView?
    private let output: URL
    private var trials: [Trial] = []
    private var ticks: [Double] = []
    private var peakRow = 0
    private var lastRow = 0
    private var moved = 0
    private let mixed = ProcessInfo.processInfo.arguments.contains("-FolioTestMixedScroll")

    private init(table: NSTableView, output: URL) {
        self.table = table
        self.output = output
    }

    static func fixtureDirectory(arguments: [String], environment: [String: String]) -> URL? {
        guard arguments.contains("-FolioTestScrollFrames"),
              let path = environment["FOLIO_TEST_DATA_DIR"], path.hasPrefix("/") else { return nil }
        return URL(filePath: path)
    }

    private static let fixture = fixtureDirectory(arguments: ProcessInfo.processInfo.arguments,
                                                   environment: ProcessInfo.processInfo.environment)

    static func startIfRequested(_ table: NSTableView) {
        guard let root = fixture else { return }
        Task { @MainActor [weak table] in
            let start = root.appending(path: "frames.start")
            for _ in 0..<200 {
                try? await Task.sleep(for: .milliseconds(100))
                guard let table, table.window != nil else { return }
                guard table.numberOfRows == 1537, FileManager.default.fileExists(atPath: start.path) else { continue }
                guard (try? FileManager.default.removeItem(at: start)) != nil else { return }
                let probe = ScrollFrameProbe(table: table, output: root.appending(path: "frames.json"))
                let link = table.displayLink(target: probe, selector: #selector(tick(_:)))
                link.add(to: .main, forMode: .common)
                // A detached view can stop delivering callbacks.
                DispatchQueue.main.asyncAfter(deadline: .now() + 35) { [weak link] in
                    link?.invalidate()
                }
                return
            }
        }
    }

    // Keep the original two 768-row round trips. The third trial covers
    // the same distance in eight round trips within the first 128-row block.
    static func targetRow(elapsed: Double, cached: Bool) -> Double {
        let distance = cached ? 96.0 : 768.0
        let phase = (min(elapsed, 5) * 768 / (2.5 * distance)).truncatingRemainder(dividingBy: 2)
        return distance * (1 - abs(1 - phase))
    }

    // Approach row 768 at 20 rows/s, hold for a second, then reverse.
    // The first 64 rows are text so both trials start outside the image range.
    static func mixedRow(elapsed: Double) -> Double {
        if elapsed < 1.9 { return 762 * elapsed / 1.9 }
        if elapsed < 2.2 { return 762 + (elapsed - 1.9) * 20 }
        if elapsed < 3.2 { return 768 }
        return max(0, (5 - elapsed) * 768 / 1.8)
    }

    private func sample(_ table: NSTableView, elapsed: Double) {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        if status == KERN_SUCCESS { work.peakRSS = max(work.peakRSS, info.resident_size) }
        if elapsed == 0 { work.rowHeight = table.rect(ofRow: 768).height }
        guard elapsed >= 3.2, work.expected == 0 else { return }
        work.settledHeight = table.rect(ofRow: 768).height
        let range = table.rows(in: table.visibleRect)
        for row in range.location..<NSMaxRange(range) where row.isMultiple(of: 2) {
            work.expected += 1
            if work.mounted.contains("Item \(row).png") { work.ready += 1 }
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard let table, table.window != nil, table.numberOfRows == 1537 else {
            link.invalidate()
            return
        }
        let cached = trials.count == 2
        // Refill forward lookahead after the last reversal. Discard this
        // unmeasured round trip and allow pending requests to settle.
        if cached, let warmup, now - warmup < 1.5 {
            let offset = Self.targetRow(elapsed: min(0.625, now - warmup), cached: true)
            table.scroll(NSPoint(x: table.visibleRect.minX, y: table.rect(ofRow: 96).minY * offset / 96))
            return
        }
        if ticks.isEmpty {
            work = Work()
            Self.active = self
            cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        }
        let elapsed = now - (ticks.first ?? now)
        ticks.append(now)
        if mixed { sample(table, elapsed: elapsed) }
        let target = mixed ? Self.mixedRow(elapsed: elapsed) : Self.targetRow(elapsed: elapsed, cached: cached)
        let y = table.rect(ofRow: 768).minY * target / 768
        table.scroll(NSPoint(x: table.visibleRect.minX, y: y))
        let row = table.rows(in: table.visibleRect).location
        if row != lastRow { moved += 1 }
        lastRow = row
        peakRow = max(peakRow, row)
        guard elapsed >= 5 else { return }
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart
        Self.active = nil
        work.viewport(missing: [], now: now)
        guard let timing = ScrollFrameStatistics(timestamps: ticks, period: link.duration) else {
            link.invalidate()
            return
        }
        trials.append(Trial(cached: cached, mainMS: Double(cpu) / 1e6, work: work,
                            timing: timing, peakRow: peakRow, finalRow: row, moved: moved))
        ticks.removeAll(keepingCapacity: true)
        peakRow = 0
        moved = 0
        if trials.count == 2 { warmup = now }
        if cached || (mixed && trials.count == 2) {
            link.invalidate()
            try? JSONEncoder().encode(trials).write(to: output, options: .atomic)
        }
    }
}
#endif
