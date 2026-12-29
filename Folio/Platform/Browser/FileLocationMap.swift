#if os(macOS)
import MapKit
import SwiftUI
import UniformTypeIdentifiers

extension FileCoordinate {
    @MainActor
    static func photo(_ item: BrowserItem, context: FolioContext) async -> Self? {
        guard item.kind == .file, let resource = item.resource, resource.capabilities.read,
              UTType(filenameExtension: (item.name as NSString).pathExtension)?.conforms(to: .image) == true
        else { return nil }
        return try? await context.withLocalRead(for: resource.id) { read in
            try await header(read)
        }
    }

    // Read only a bounded prefix. Never open the path or decode the full image.
    @concurrent
    private static func header(_ read: LocalRead) async throws -> Self? {
        let bytes = try await read.read(offset: 0, count: Int(min(read.size, 256 * 1024)))
        return gps(in: bytes)
    }
}

struct FileLocationMap: NSViewRepresentable {
    let pins: [BrowserMap.Pin]
    let selected: Set<BrowserItem.ID>
    let choose: (Set<BrowserItem.ID>) -> Void
    let failed: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.showsZoomControls = true
        map.delegate = context.coordinator
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if coordinator.displayed != pins {
            coordinator.displayed = pins
            map.removeAnnotations(map.annotations)
            let annotations = pins.map(Marker.init)
            map.addAnnotations(annotations)
            if annotations.count == 1, let first = annotations.first {
                map.setRegion(MKCoordinateRegion(center: first.coordinate,
                                                 latitudinalMeters: 2000, longitudinalMeters: 2000), animated: false)
            } else {
                map.showAnnotations(annotations, animated: false)
            }
        } else {
            for view in coordinator.markers.allObjects { coordinator.style(view) }
        }
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
    }

    final class Marker: MKPointAnnotation {
        let ids: [BrowserItem.ID]
        init(_ pin: BrowserMap.Pin) {
            ids = pin.ids
            super.init()
            coordinate = CLLocationCoordinate2D(latitude: pin.coordinate.latitude, longitude: pin.coordinate.longitude)
            title = pin.coordinate.label
        }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: FileLocationMap
        var displayed: [BrowserMap.Pin] = []
        // Visible cluster views are not part of map.annotations.
        let markers = NSHashTable<MKMarkerAnnotationView>.weakObjects()
        init(_ parent: FileLocationMap) { self.parent = parent }

        private func members(_ annotation: MKAnnotation?) -> [BrowserItem.ID] {
            if let cluster = annotation as? MKClusterAnnotation {
                return cluster.memberAnnotations.compactMap { $0 as? Marker }.flatMap(\.ids)
            }
            return (annotation as? Marker)?.ids ?? []
        }

        func style(_ view: MKMarkerAnnotationView) {
            let ids = members(view.annotation)
            view.markerTintColor = parent.selected.isDisjoint(with: ids) ? .systemRed : .controlAccentColor
            view.glyphText = ids.count > 1 ? String(ids.count) : nil
            view.titleVisibility = .hidden
            view.setAccessibilityLabel("位置，\(ids.count) 项")
            view.setAccessibilityIdentifier("mapPin.\(ids.count)")
        }

        func mapView(_ map: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is Marker || annotation is MKClusterAnnotation else { return nil }
            let key = annotation is Marker ? "file" : "group"
            let view = map.dequeueReusableAnnotationView(withIdentifier: key) as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: key)
            view.annotation = annotation
            view.clusteringIdentifier = annotation is Marker ? "files" : nil
            markers.add(view)
            style(view)
            return view
        }

        func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
            let ids = Set(members(view.annotation))
            guard !ids.isEmpty else { return }
            map.deselectAnnotation(view.annotation, animated: false)
            parent.choose(ids)
        }

        func mapViewDidFailLoadingMap(_ map: MKMapView, withError error: Error) {
            guard (error as? URLError)?.code != .cancelled else { return }
            parent.failed()
        }
    }
}
#endif
