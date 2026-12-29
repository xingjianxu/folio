import Foundation
import MapKit
import Testing
@testable import Folio

@MainActor
struct BrowserMapTests {
    private let items = ["a", "b", "c", "d"].map { BrowserItem(id: $0, name: "Same.jpg", kind: .file) }

    @Test func coordinatesRequireBothAxesAndAllowZero() {
        #expect(FileCoordinate(0, 0) != nil)
        #expect(FileCoordinate(-90, 180) != nil)
        #expect(FileCoordinate(90, -180) != nil)
        #expect(FileCoordinate(.nan, 0) == nil)
        #expect(FileCoordinate(91, 0) == nil)
        #expect(FileCoordinate(0, -181) == nil)
        #expect(FileCoordinate(0, .infinity) == nil)
        #expect(FileCoordinate.gps(in: Data("bad input".utf8)) == nil)
    }

    @Test func projectUsesCompletePairsAndDoesNotWriteOrMixScopes() {
        let project = AttributeScope.collectionMember(collectionID: "book")
        let repository = InMemoryAttributeRepository()
        let session = AttributeSession(repository: repository)
        repository.define(.init(id: "1", fieldKey: "latitude", label: "Y", valueType: .number, readOnly: true))
        repository.define(.init(id: "2", fieldKey: "longitude", label: "X", valueType: .number))
        repository.define(.init(id: "3", scope: project, fieldKey: "y", label: "纬度", valueType: .number))
        repository.define(.init(id: "4", scope: project, fieldKey: "x", label: "经度", valueType: .number))
        for id in ["a", "b", "c"] {
            repository.seed(itemKey: id, fieldKey: "latitude", value: .number(40))
            repository.seed(itemKey: id, scope: project, fieldKey: "x", value: .number(39))
        }
        for id in ["a", "b"] {
            repository.seed(itemKey: id, fieldKey: "longitude", value: .number(-72.5))
        }
        repository.seed(itemKey: "a", scope: project, fieldKey: "y", value: .number(10))
        repository.seed(itemKey: "b", scope: project, fieldKey: "y", value: .number(-91))
        let before = session.fieldStateMap(itemKeys: items.map(\.id), scope: project)
        let places = BrowserMap.attributes(items: items, session: session, project: project)
        #expect(places["a"] == FileCoordinate(10, 39))
        #expect(places["b"] == FileCoordinate(40, -72.5))
        #expect(places["c"] == nil)
        #expect(places["d"] == nil)
        let global = BrowserMap.attributes(items: items, session: session, project: nil)
        #expect(global["a"] == FileCoordinate(40, -72.5))
        #expect(before == session.fieldStateMap(itemKeys: items.map(\.id), scope: project))
    }

    @Test func groupsKeepResourceIDsAndMapKitShowsFileCountIncludingOverlappingPins() throws {
        let bay = try #require(FileCoordinate(35.68, 139.76))
        let park = try #require(FileCoordinate(-34, -58.375))
        let model = BrowserMap(items: items, attributes: ["b": bay], photos: ["a": bay, "b": park, "c": park, "old": park])
        #expect(model.pins == [.init(coordinate: bay, ids: ["a", "b"]), .init(coordinate: park, ids: ["c"])])
        #expect(model.located.map(\.id) == ["a", "b", "c"])
        #expect(model.coordinates["old"] == nil)
        let markers = model.pins.map(FileLocationMap.Marker.init)
        #expect(markers[0].coordinate.latitude == bay.latitude)
        #expect(markers[1].coordinate.longitude == park.longitude)
        let adapter = FileLocationMap(pins: model.pins, selected: ["b"], choose: { _ in }, failed: {})
        let coordinator = adapter.makeCoordinator()
        let pin = MKMarkerAnnotationView(annotation: markers[0], reuseIdentifier: nil)
        coordinator.style(pin)
        #expect(pin.glyphText == "2")
        #expect(pin.markerTintColor == .controlAccentColor)
        pin.annotation = MKClusterAnnotation(memberAnnotations: markers)
        coordinator.style(pin)
        #expect(pin.glyphText == "3")
    }

    @Test(arguments: BrowserSelectionMode.allCases)
    func namedMapPreservesVisibleSelectionAndOnlyPersistsItsKind(mode: BrowserSelectionMode) throws {
        let browser = BrowserState(items: items)
        browser.selectionMode = mode
        browser.select(["b"], focus: "b")
        let views = try #require(BrowserViews(browser: browser, store: SavedViewStore(defaults: nil)))
        try views.saveAs("列表")
        let list = try #require(views.active)
        browser.viewKind = .map
        try views.saveAs("照片")
        let map = try #require(views.active)
        try views.select(list.id)
        #expect(browser.presentedKind == .list)
        try views.select(map.id)
        #expect(browser.presentedKind == .map)
        #expect(browser.selectedIDs == ["b"])
        #expect(map.canvas == nil)
    }
}
