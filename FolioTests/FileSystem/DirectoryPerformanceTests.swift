import Darwin
import Foundation
import Testing
@testable import Folio

/// Run this suite alone for comparable numbers. No timing thresholds on shared hosts.
@MainActor
struct DirectoryPerformanceTests {
    private final class Samples {
        private var values: [String: [(wall: UInt64, cpu: UInt64)]] = [:]

        // CPU is the main thread's total across the interval, including unrelated work
        // while suspended. Wall time includes scheduling and background work.
        @MainActor
        func measure<T>(_ label: String, _ work: @MainActor () async throws -> T) async rethrows -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let result = try await work()
            let elapsedCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            values[label, default: []].append((elapsed, elapsedCPU))
            return result
        }

        func report() {
            func percentiles(_ durations: [UInt64]) -> String {
                let sorted = durations.sorted()
                return [50, 95].map { p in
                    let rank = (sorted.count * p + 99) / 100
                    return String(sorted[rank - 1] / 1_000)
                }.joined(separator: "/")
            }
            for (name, runs) in values.sorted(by: { $0.key < $1.key }) {
                print("PERF \(name) n=\(runs.count) p50/p95 us wall=\(percentiles(runs.map(\.wall))) mainCPU=\(percentiles(runs.map(\.cpu)))")
            }
        }
    }

    @Test func localDirectoryPages() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "p\(UUID().uuidString.prefix(10))")
        let directory = root.appending(path: "items")
        let data = root.appending(path: "data")
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do { try files.removeItem(at: root) }
            catch { Issue.record(error) }
        }
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        let size = DirectoryWindow.size
        let names = (0..<(size * 8)).map { String(format: "Item-%04d.txt", $0) }
        for name in names.reversed() {
            try Data().write(to: directory.appending(path: name))
        }
        let context = FolioContext(dataDirectory: data, initialDirectory: directory)
        let location = context.initialLocation
        let source = LocalDirectorySource(context: context)
        let query = DirectoryQuery(location: nil, ascending: true, text: "", locate: false)
        print("PERF files=\(names.count) block=\(size) order=ascending")
        let samples = Samples()
        let first = try await samples.measure("first-query") { try await source.list(query) }
        let window = try #require(first.window)
        try #require(window.total == names.count)
        try #require(first.items.map(\.name) == Array(names.prefix(size)))

        var request = query.request(at: location, offset: 0, limit: Int32(size))
        request.window.expectedVersion = window.version
        for _ in 0..<25 {
            let page = try await samples.measure("resume") { try await context.page(request) }
            let mapped = try await samples.measure("map") {
                try await LocalDirectorySource.directory(page)
            }
            try #require(mapped.items.map(\.id) == first.items.map(\.id))
            for start in [size * 6, size * 5] {
                let items = try await samples.measure("resume-block") {
                    try await source.block(at: start, window: window, directory: first)
                }
                try #require(items.map(\.name) == Array(names[start..<(start + size)]))
            }
        }
        request.window.expectedVersion = window.version ^ 1
        do {
            _ = try await source.page(for: request)
            Issue.record("Unexpectedly resumed an unknown result version")
        } catch let error as DirectoryFailure {
            #expect(error.code == .staleResult)
        }
        for _ in 0..<25 {
            let fresh = try await samples.measure("repeat-query") { try await source.list(query) }
            try #require(fresh.items.map(\.id) == first.items.map(\.id))
            try #require(fresh.window?.total == names.count)
        }
        samples.report()
    }
}
