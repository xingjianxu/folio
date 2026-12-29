import ImageIO
import UniformTypeIdentifiers
import XCTest

final class ScrollFrameUITests: XCTestCase {
    private struct Trial: Decodable {
        struct Timing: Decodable {
            let samples: Int
            let duration, hz, periodMS, p50MS, p95MS, maxMS: Double
            let longIntervals: Int
        }
        struct Work: Decodable {
            let rows, layouts, probes, reads, installs: Int
            let readMS, installMS, waitMS, maxWaitMS: Double
            let reuses, duplicates, misses, unfinished: Int
            let thumbnails, cancellations, hits, peakInFlight, expected, ready, peakRSS: Int
            let rowHeight, settledHeight: Double
        }
        let cached: Bool
        let mainMS: Double
        let work: Work
        let timing: Timing
        let peakRow, finalRow, moved: Int
    }

    @MainActor
    func testRoundTrips() throws {
        try measureScroll(png: nil)
    }

    @MainActor
    func testMixedColdAndWarmRoundTrips() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
        let png = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        try measureScroll(png: png as Data)
    }

    // Use the same 1,537 visible rows, two five-second scrolls and memory
    // sampler for a plain list, one expanded folder and a recursive expansion.
    @MainActor
    func testExpandedOutlineRoundTrips() throws {
        continueAfterFailure = false
        for depth in 0...2 {
            let fixture = try LiveBrowserFixture()
            defer { fixture.cleanUp() }
            var folder = fixture.directory
            if depth > 0 {
                folder = folder.appending(path: depth == 1 ? "Branch" : "Branch/Child")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for index in 0..<(1537 - depth) {
                try Data().write(to: folder.appending(path: "Item \(index).txt"))
            }
            try fixture.start()
            let app = fixture.launch(arguments: ["-FolioTestWindowSizes", "-FolioTestScrollFrames",
                                                "-FolioTestMixedScroll"])
            defer { app.terminate() }
            let window = app.windows.firstMatch
            resizeWindow(window, toWidth: 720)
            let rows = window.outlineRows.staticTexts
            let first = rows["Item 0.txt"].firstMatch
            var expandMS = 0
            if depth > 0 {
                let parent = rows["Branch"].firstMatch
                XCTAssertTrue(parent.waitForExistence(timeout: 8))
                parent.click()
                let started = ProcessInfo.processInfo.systemUptime
                app.typeKey(.rightArrow, modifierFlags: depth == 1 ? [] : .option)
                XCTAssertTrue(first.waitForExistence(timeout: 8))
                expandMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            } else {
                XCTAssertTrue(first.waitForExistence(timeout: 8))
            }
            let output = fixture.data.appending(path: "frames.json")
            try Data().write(to: fixture.data.appending(path: "frames.start"), options: .atomic)
            expectation(for: NSPredicate { _, _ in FileManager.default.fileExists(atPath: output.path) },
                        evaluatedWith: output)
            waitForExpectations(timeout: 35)
            let trials = try JSONDecoder().decode([Trial].self, from: Data(contentsOf: output))
            XCTAssertEqual(trials.count, 2)
            for (index, trial) in trials.enumerated() {
                let timing = trial.timing
                let summary = String(
                    format: "FolioFrames depth=%d run=%d expandMS=%d intervals=%d p95MS=%.2f maxMS=%.2f peakRSS=%llu",
                    depth, index + 1, expandMS, timing.samples, timing.p95MS, timing.maxMS, trial.work.peakRSS
                )
                XCTContext.runActivity(named: summary) { _ in
                    XCTAssertGreaterThanOrEqual(timing.samples, 20)
                    XCTAssertGreaterThanOrEqual(timing.duration, 5)
                    XCTAssertGreaterThan(trial.work.peakRSS, 0)
                    XCTAssertTrue((700...800).contains(trial.peakRow))
                    XCTAssertEqual(trial.finalRow, 0)
                }
            }
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            XCTAssertTrue(window.frame.contains(first.frame))
        }
    }

    @MainActor
    private func measureScroll(png: Data?) throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        addTeardownBlock { @MainActor in fixture.cleanUp() }
        for index in 0...1536 {
            if let png, index >= 64, index.isMultiple(of: 2) {
                try png.write(to: fixture.directory.appending(path: "Item \(index).png"))
            } else {
                try Data().write(to: fixture.directory.appending(path: "Item \(index).txt"))
            }
        }
        try fixture.start()
        var arguments = ["-FolioTestWindowSizes", "-FolioTestScrollFrames"]
        if png != nil { arguments.append("-FolioTestMixedScroll") }
        let app = fixture.launch(arguments: arguments)
        addTeardownBlock { @MainActor in app.terminate() }
        let window = app.windows.firstMatch
        let first = window.outlineRows.staticTexts["Item 0.txt"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        resizeWindow(window, toWidth: 720)
        let size = window.frame.size
        let output = fixture.data.appending(path: "frames.json")
        try Data().write(to: fixture.data.appending(path: "frames.start"), options: .atomic)
        for _ in 0..<400 {
            if FileManager.default.fileExists(atPath: output.path) { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path), "未收到有效的显示回调样本")
        let trials = try JSONDecoder().decode([Trial].self, from: Data(contentsOf: output))
        XCTAssertEqual(trials.count, png == nil ? 3 : 2)
        for (index, trial) in trials.enumerated() {
            let t = trial.timing
            let w = trial.work
            let summary = String(
                format: "FolioFrames run=%d window=%.0fx%.0f peak=%d end=%d moved=%d intervals=%d s=%.3f Hz=%.2f periodMS=%.3f p50MS=%.3f p95MS=%.3f maxMS=%.3f long=%d cached=%d mainMS=%.2f rows=%d layouts=%d probes=%d reads=%d installs=%d readMS=%.3f installMS=%.3f reuses=%d duplicates=%d misses=%d unfinished=%d waitMS=%.3f maxWaitMS=%.3f",
                index + 1, size.width, size.height, trial.peakRow, trial.finalRow, trial.moved,
                t.samples, t.duration, t.hz, t.periodMS, t.p50MS, t.p95MS, t.maxMS, t.longIntervals,
                trial.cached ? 1 : 0, trial.mainMS, w.rows, w.layouts, w.probes,
                w.reads, w.installs, w.readMS, w.installMS, w.reuses, w.duplicates, w.misses,
                w.unfinished, w.waitMS, w.maxWaitMS
            )
            let images = " thumbnails=\(w.thumbnails) cancelled=\(w.cancellations) hits=\(w.hits) concurrent=\(w.peakInFlight)"
                + " ready=\(w.ready)/\(w.expected) height=\(w.rowHeight)/\(w.settledHeight) peakRSS=\(w.peakRSS)"
            XCTContext.runActivity(named: summary + images) { _ in
                XCTAssertGreaterThanOrEqual(t.samples, 20)
                XCTAssertGreaterThanOrEqual(t.duration, 5)
                XCTAssertGreaterThan(t.hz, 0)
                XCTAssertGreaterThan(t.periodMS, 0)
                XCTAssertGreaterThanOrEqual(trial.moved, 20)
                XCTAssertEqual(trial.cached, index == 2)
                XCTAssertGreaterThan(trial.mainMS, 0)
                XCTAssertGreaterThan(w.rows, 0)
                XCTAssertEqual(w.duplicates, 0)
                XCTAssertLessThanOrEqual(w.unfinished, w.misses)
                XCTAssertGreaterThanOrEqual(w.waitMS, w.maxWaitMS)
                if png != nil {
                    XCTAssertGreaterThan(w.thumbnails, 0)
                    // A single pass crosses 352 images before the landing.
                    XCTAssertLessThan(w.thumbnails, 352)
                    XCTAssertLessThanOrEqual(w.peakInFlight, 2)
                    XCTAssertGreaterThan(w.peakRSS, 0)
                    XCTAssertGreaterThan(w.expected, 0)
                    XCTAssertEqual(w.ready, w.expected)
                    XCTAssertGreaterThan(w.rowHeight, 0)
                    XCTAssertEqual(w.rowHeight, w.settledHeight)
                    if index == 1 { XCTAssertGreaterThan(w.hits, 0) }
                } else {
                    XCTAssertEqual(w.thumbnails, 0)
                }
                if trial.cached {
                    XCTAssertEqual(w.misses, 0)
                    XCTAssertTrue((70...110).contains(trial.peakRow))
                    XCTAssertEqual(w.reads, 0)
                    XCTAssertEqual(w.installs, 0)
                } else {
                    XCTAssertTrue((700...800).contains(trial.peakRow))
                    XCTAssertGreaterThan(w.installs, 0)
                }
                XCTAssertEqual(trial.finalRow, 0)
            }
        }
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(window.frame.contains(first.frame))
    }
}
