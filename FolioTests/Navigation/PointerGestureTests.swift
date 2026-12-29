import AppKit
import Testing
@testable import Folio

@MainActor
struct PointerGestureTests {
    @Test func recognizeOnlyOnReleaseAndInvokeExactlyOneKeyboardCommand() {
        let browser = PaneLayout().left.browser
        browser.navigate(to: SampleDirectorySource.album)
        let context = CommandContext(browser: browser)
        let scope = PointerMappings.Scope(active: true, item: browser.item(at: 0))
        var mappings = PointerMappings()
        mappings[scope, .right] = .selectAll
        mappings[scope, .rightUp] = .reverseSort
        var stroke = PointerStroke(start: .zero)
        for x in stride(from: 1, through: 100, by: 2) {
            stroke.extend(to: CGPoint(x: x, y: 2))
        }
        #expect(stroke.trigger == .right)
        #expect(browser.selectedIDs.isEmpty)
        #expect(browser.isAscending)
        let end = CGPoint(x: 100, y: 100)
        stroke.extend(to: end)
        #expect(stroke.trigger == .rightUp)
        for _ in 0...1 {
            if let trigger = stroke.finish(at: end) {
                mappings.action(for: trigger, in: scope).command?.perform(in: context)
            }
        }
        #expect(browser.selectedIDs.isEmpty)
        #expect(!browser.isAscending)
    }

    @Test func ignoreJitterDiagonalOrTooManyTurns() {
        var click = PointerStroke(start: .zero)
        #expect(click.finish(at: .init(x: 5, y: 4)) == nil)
        var diagonal = PointerStroke(start: .zero)
        #expect(diagonal.finish(at: .init(x: 80, y: 72)) == nil)
        var extra = PointerStroke(start: .zero)
        extra.extend(to: .init(x: 0, y: -25))
        extra.extend(to: .init(x: -30, y: -25))
        #expect(extra.trigger == .downLeft)
        #expect(extra.finish(at: .init(x: -30, y: 0)) == nil)
    }

    @Test func pinchCommitsOneDensityStepPerGesture() {
        var input = PointerScroll()
        #expect(input.pinch(by: 0.03, phase: .began) == nil)
        #expect(input.pinch(by: 0.10, phase: .changed) == 1)
        #expect(input.pinch(by: 0.20, phase: .changed) == nil)
        #expect(input.pinch(by: 0, phase: .ended) == nil)
        #expect(input.pinch(by: -0.15, phase: .began) == -1)
        #expect(input.pinch(by: 0, phase: .began) == nil)
        #expect(input.pinch(by: -0.30, phase: .cancelled) == nil)
    }

    @Test func imagePreviewSnapsTurnsAndClampsLiveAndCommittedZoom() {
        var transform = ImagePreviewTransform()
        transform.rotate(degrees: 21)
        #expect(transform.turns == 0)
        transform.rotate(degrees: -61)
        #expect(transform.turns == 3)
        transform.rotate(degrees: 90)
        #expect(transform.turns == 0)
        #expect(transform.scale(by: 1.5) == 1.5)
        #expect(transform.zoom == 1)
        transform.magnify(by: 1.5)
        transform.magnify(by: 2)
        #expect(transform.zoom == 3)
        transform.magnify(by: 10)
        #expect(transform.zoom == 16)
        transform.magnify(by: 0.001)
        #expect(transform.zoom == 0.25)
        transform.fit()
        #expect(transform.zoom == 1)
    }
}
