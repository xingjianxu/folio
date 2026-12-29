import Foundation

struct SampleDirectorySource: BrowserDirectorySource {
    struct Place: Identifiable, Sendable {
        let location: BrowserLocation
        let name: String
        let parent: BrowserLocation?

        var id: BrowserLocation { location }
    }

    enum ReadError: Error {
        case unknownLocation
        case unreadable
    }

    static let root = BrowserLocation(id: "root")
    static let projects = BrowserLocation(id: "projects")
    static let album = BrowserLocation(id: "album")
    static let cover = BrowserLocation(id: "cover")
    static let pages = BrowserLocation(id: "pages")
    static let empty = BrowserLocation(id: "empty")
    static let unreadable = BrowserLocation(id: "unreadable")

    static let places = [
        Place(location: root, name: "示例文件", parent: nil),
        Place(location: projects, name: "设计项目", parent: nil),
        Place(location: album, name: "画册", parent: projects),
        Place(location: cover, name: "封面", parent: album),
        Place(location: pages, name: "内页", parent: album),
        Place(location: empty, name: "空目录", parent: nil),
        Place(location: unreadable, name: "读取失败示例", parent: nil)
    ]

    static let rootItems = [
        BrowserItem(id: "notes", name: "Notes.md", kind: .file,
                    byteCount: 2_400, modifiedAt: Date(timeIntervalSince1970: 1_798_018_200)),
        BrowserItem(id: "photo-10", name: "Photo 10.jpg", kind: .file,
                    byteCount: 3_820_000, modifiedAt: Date(timeIntervalSince1970: 1_798_085_000)),
        BrowserItem(id: "photo-2", name: "Photo 2.jpg", kind: .file,
                    byteCount: 1_260_000, modifiedAt: Date(timeIntervalSince1970: 1_798_084_000)),
        BrowserItem(id: "report", name: "Report.pdf", kind: .file,
                    byteCount: 84_600, modifiedAt: Date(timeIntervalSince1970: 1_798_120_000))
    ]

    private let filesByLocation: [BrowserLocation: [BrowserItem]]

    init(rootItems: [BrowserItem] = SampleDirectorySource.rootItems) {
        filesByLocation = [
            Self.root: rootItems,
            Self.projects: [BrowserItem(id: "project-notes", name: "Notes.md", kind: .file,
                    byteCount: 1_280, modifiedAt: Date(timeIntervalSince1970: 1_798_054_000))],
            Self.album: [
                BrowserItem(id: "travel-photo", name: "旅行照片.jpg", kind: .file,
                            byteCount: 3_080_000, modifiedAt: Date(timeIntervalSince1970: 1_798_132_000)),
                BrowserItem(id: "album-project", name: "Project.pdf", kind: .file,
                            byteCount: 96_000, modifiedAt: Date(timeIntervalSince1970: 1_798_147_000))
            ],
            Self.cover: [BrowserItem(id: "cover-draft", name: "封面草稿.pdf", kind: .file,
                    byteCount: 3_150_000, modifiedAt: Date(timeIntervalSince1970: 1_798_130_000))],
            Self.pages: [BrowserItem(id: "pages-draft", name: "内页草稿.pdf", kind: .file,
                    byteCount: 21_990_000, modifiedAt: Date(timeIntervalSince1970: 1_798_150_000))],
            Self.empty: []
        ]
    }

    func directory(at location: BrowserLocation) throws -> BrowserDirectory {
        guard let place = Self.places.first(where: { $0.location == location }) else {
            throw ReadError.unknownLocation
        }
        guard let files = filesByLocation[location] else {
            throw ReadError.unreadable
        }

        let folders = Self.places.filter { $0.parent == location }.map {
            BrowserItem(id: "folder-\($0.location.id)", name: $0.name, kind: .directory)
        }
        return BrowserDirectory(location: location, name: place.name, items: files + folders)
    }
}
