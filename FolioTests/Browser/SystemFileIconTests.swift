#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Folio

final class SystemFileIconTests: XCTestCase {
    private func directory(_ url: URL) -> FolioResource {
        FolioResource.with {
            $0.id.source.sourceID = "local"
            $0.id.source.instanceID = "test"
            $0.id.objectID = url.path
            $0.address.local.kind = .directory
            $0.address.local.path = Data(url.path.utf8)
            $0.displayName = url.lastPathComponent
            $0.capabilities.read = true
            $0.capabilities.list = true
        }
    }

    @MainActor
    func testDirectoriesUseOriginalWorkspaceArtworkForTheirExactPaths() throws {
        let icons = SystemFileIcons.shared
        let files = FileManager.default
        let downloads = try XCTUnwrap(files.urls(for: .downloadsDirectory, in: .userDomainMask).first)
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ordinary = root.appendingPathComponent(downloads.lastPathComponent)
        try files.createDirectory(at: ordinary, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        var representations: [Data] = []
        for url in [ordinary, downloads] {
            let resource = directory(url)
            let item = LocalDirectorySource.item(.with { $0.resource = resource })
            let icon = icons.icon(forDirectory: resource)
            XCTAssertTrue(icon === icons.icon(forDirectory: resource))
            XCTAssertFalse(icon.isTemplate)
            let expected = Image(nsImage: icon).renderingMode(.original)
            XCTAssertEqual(Image(item: item), expected)
            XCTAssertEqual(Image(localResource: resource), expected)
            XCTAssertEqual(Image(item: item, style: RowStyle(folder: .filled)), Image(systemName: "folder.fill"))
            let workspace = Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).renderingMode(.original)
            let reference = try renderedIcon(workspace)
            XCTAssertEqual(try renderedIcon(Image(item: item)), reference)
            XCTAssertEqual(try renderedIcon(Image(directoryAt: item.destination)), reference)
            representations.append(reference)
        }
        XCTAssertNotEqual(representations[0], representations[1])
    }

    @MainActor
    private func renderedIcon(_ icon: Image) throws -> Data {
        let renderer = ImageRenderer(content: icon.fileIconSize(32).foregroundStyle(.secondary))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).tiffRepresentation)
    }

    @MainActor
    func testDirectoryFallbackDoesNotResolveUntrustedPathsOrDisplayNames() throws {
        let icons = SystemFileIcons.shared
        let generic = icons.icon(forDirectory: nil)
        let expected = Image(nsImage: generic).renderingMode(.original)
        XCTAssertEqual(try renderedIcon(expected),
                       try renderedIcon(Image(nsImage: NSWorkspace.shared.icon(for: .folder)).renderingMode(.original)))
        XCTAssertEqual(Image(item: BrowserItem(id: "sample", name: "Downloads", kind: .directory)), expected)
        XCTAssertEqual(Image(directoryAt: nil), expected)
        var resource = directory(URL(fileURLWithPath: "/Applications"))
        resource.capabilities.read = false
        XCTAssertEqual(Image(localResource: resource), expected)
        resource.capabilities.read = true
        resource.id.source.sourceID = "remote"
        XCTAssertEqual(Image(localResource: resource), expected)
        XCTAssertEqual(Image(directoryAt: resource.transferLocation), expected)
        resource.id.source.sourceID = "local"
        for bytes in [Data("Downloads".utf8), Data([0x2F, 0xFF]), Data([0x2F, 0])] {
            resource.address.local.path = bytes
            XCTAssertEqual(Image(localResource: resource), expected)
            XCTAssertEqual(Image(directoryAt: resource.transferLocation), expected)
        }
    }

    @MainActor
    func testApplicationRowsAndSearchHitsUseEachBundlesWorkspaceIcon() throws {
        let icons = SystemFileIcons.shared
        var representations: [Data] = []
        for name in ["Calculator.app", "Notes.app"] {
            let path = "/System/Applications/" + name
            var resource = FolioResource.with {
                $0.id.source.sourceID = "local"
                $0.id.source.instanceID = "test"
                $0.id.objectID = name
                $0.address.local.kind = .directory
                $0.address.local.path = Data(path.utf8)
                $0.displayName = name
                $0.capabilities.read = true
                $0.capabilities.list = true
            }
            let item = LocalDirectorySource.item(.with { $0.resource = resource })
            let icon = icons.icon(forApplication: resource)
            XCTAssertTrue(icon === icons.icon(forApplication: resource))
            let data = try XCTUnwrap(icon.tiffRepresentation)
            XCTAssertEqual(data, NSWorkspace.shared.icon(forFile: path).tiffRepresentation)
            representations.append(data)
            let expected = Image(nsImage: icon).renderingMode(.original)
            XCTAssertEqual(Image(item: item, style: RowStyle(folder: .filled)), expected)
            XCTAssertEqual(Image(localResource: resource), expected)

            resource.capabilities.read = false
            XCTAssertEqual(icons.icon(forApplication: resource).tiffRepresentation,
                           NSWorkspace.shared.icon(for: .applicationBundle).tiffRepresentation)
        }
        XCTAssertNotEqual(representations[0], representations[1])
    }

    @MainActor
    func testScrollingReusesOnlyAuthorizedMatchingArtwork() throws {
        let icons = SystemFileIcons()
        let item = BrowserItem(id: "a", name: "Project.TXT", kind: .file)
        XCTAssertNil(icons.cachedIcon(for: item))
        let text = icons.icon(forFileNamed: "other.txt")
        XCTAssertTrue(icons.cachedIcon(for: item) === text)
        XCTAssertNil(icons.cachedIcon(for: BrowserItem(id: "a", name: "Project.pdf", kind: .file)))

        let url = FileManager.default.temporaryDirectory
        var folder = LocalDirectorySource.item(.with { $0.resource = directory(url) })
        let generic = icons.icon(forDirectory: nil)
        XCTAssertTrue(icons.icon(forDirectory: folder.resource, cachedOnly: true) === generic)
        XCTAssertNil(icons.cachedIcon(for: folder))
        let artwork = icons.icon(forDirectory: folder.resource)
        XCTAssertTrue(icons.cachedIcon(for: folder) === artwork)
        XCTAssertTrue(icons.icon(forDirectory: folder.resource, cachedOnly: true) === artwork)
        folder.resource?.capabilities.read = false
        XCTAssertNil(icons.cachedIcon(for: folder))
        folder.resource?.capabilities.read = true
        folder.resource?.modifiedUnixMillis = 123
        XCTAssertNil(icons.cachedIcon(for: folder))
        XCTAssertTrue(icons.icon(forDirectory: folder.resource, cachedOnly: true) === generic)
    }

    @MainActor
    func testCommonTypesUseWorkspaceIcons() throws {
        let icons = SystemFileIcons()
        for (suffix, type) in ["pdf": UTType.pdf, "png": .png, "jpg": .jpeg, "txt": .plainText,
                               "swift": .swiftSource, "zip": .zip, "mp3": .mp3, "mp4": .mpeg4Movie] {
            XCTAssertEqual(SystemFileIcons.contentType(forExtension: suffix), type)
            let icon = icons.icon(forFileNamed: "项目.草稿." + suffix.uppercased())
            XCTAssertTrue(icon === icons.icon(forFileNamed: "other." + suffix))
            XCTAssertEqual(try XCTUnwrap(icon.tiffRepresentation),
                           NSWorkspace.shared.icon(for: type).tiffRepresentation, suffix)
        }
    }

    @MainActor
    func testUnknownAndExtensionlessNamesFallBackToGenericDocument() throws {
        let icons = SystemFileIcons()
        let generic = try XCTUnwrap(NSWorkspace.shared.icon(for: .data).tiffRepresentation)
        for name in ["README", ".gitignore", "file.", "file.unknownFolioTestSuffix"] {
            XCTAssertEqual(icons.icon(forFileNamed: name).tiffRepresentation, generic, name)
        }
    }

    @MainActor
    func testRenamedFileAndSearchResultFollowCurrentName() {
        for name in ["Draft.txt", "Draft.PDF"] {
            let item = BrowserItem(id: "same-id", name: name, kind: .file)
            let resource = FolioResource.with {
                $0.displayName = name
                $0.address.local.kind = .file
            }
            let expected = Image(nsImage: SystemFileIcons.shared.icon(forFileNamed: name)).renderingMode(.original)
            XCTAssertEqual(Image(item: item, style: RowStyle(folder: .filled)), expected)
            XCTAssertEqual(Image(localResource: resource), expected)
        }
    }

    @MainActor
    func testCompactFileIconsFitTwentyPointRows() throws {
        let compact = FolioTheme(SettingsProfile()).listRows
        XCTAssertEqual(compact.fileIconSize, 15.6, accuracy: 0.001)
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Calculator.app")
        let downloads = try XCTUnwrap(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first)
        let rows = VStack(spacing: 0) {
            FolioDensityLabel(title: Text("Calculator"), fileIcon: Image(nsImage: icon).renderingMode(.original))
            FolioDensityLabel(title: Text("报告.pdf"), fileIcon: Image(fileNamed: "报告.pdf"))
            FolioDensityLabel(title: Text("Projects"), fileIcon: Image(directoryAt: nil))
            FolioDensityLabel(title: Text("Downloads"), fileIcon: Image(localResource: directory(downloads)))
        }
        .environment(\.folioRowMetrics, compact)
        .frame(width: 180)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: rows)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.height, 4 * 20)
        let attachment = XCTAttachment(image: image)
        attachment.name = "Compact file icons"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testFileRowsAndFolderOverrides() throws {
        let folder = BrowserItem(id: "folder", name: "Folder.pdf", kind: .directory)
        let style = RowStyle(folder: .filled)
        XCTAssertEqual(Image(item: folder, style: style), Image(systemName: "folder.fill"))
        let names = ["Report.pdf", "Photo.JPG", "Archive.zip", "Main.swift", "Notes.txt",
                     "Sheet.xlsx", "Movie.mp4", "Song.mp3", "README"]
        let rows = VStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
                let item = BrowserItem(id: name, name: name, kind: .file)
                FolioDensityLabel(title: Text(name), fileIcon: Image(item: item, style: style))
            }
        }.frame(width: 180).background(.background)
        let renderer = ImageRenderer(content: rows)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        XCTAssertEqual(image.size.height, CGFloat(names.count) * EnvironmentValues().folioRowMetrics.rowHeight)
        let attachment = XCTAttachment(image: image)
        attachment.name = "File icons"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
