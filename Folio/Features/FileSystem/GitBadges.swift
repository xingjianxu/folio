import Clibgit2
import Foundation

extension LocalDirectorySource: GitBadgeClient {
    func gitBadges(_ locations: [FolioLocation]) async throws -> [SidebarGitBadge?] {
        let source = context.source
        let task = Task.detached(priority: .utility) { try WorktreeStatus.read(locations, source: source) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

private enum WorktreeStatus {
    static func read(_ locations: [FolioLocation], source: FolioSourceKey) throws -> [SidebarGitBadge?] {
        var badges = [SidebarGitBadge?](repeating: nil, count: locations.count)
        var groups = [URL: [Int: URL]]()
        for (index, location) in locations.enumerated() where location.source == source {
            try Task.checkCancellation()
            guard let url = try? LocalFiles.url(location.address), let root = project(for: url) else { continue }
            groups[root, default: [:]][index] = url
        }
        guard !groups.isEmpty, git_libgit2_init() >= 0 else { return badges }
        defer { git_libgit2_shutdown() }
        for (root, paths) in groups {
            try Task.checkCancellation()
            guard let changes = changes(at: root, recursive: paths.values.contains { $0.path != root.path }) else { continue }
            for (index, url) in paths {
                if url.path == root.path { badges[index] = changes.isEmpty ? .clean : .dirty }
                else if changes.contains(where: { $0.hasPrefix(String(url.path.dropFirst(root.path.count + 1)) + "/") }) {
                    badges[index] = .dirty
                }
            }
        }
        return badges
    }

    fileprivate static func project(for directory: URL) -> URL? {
        guard !directory.pathComponents.contains(".git"),
              let metadata = try? LocalFiles.metadata(directory), metadata.st_mode & S_IFMT == S_IFDIR,
              NetworkVolumes.known(directory) == nil,
              (try? directory.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) == true,
              access(directory.path, R_OK | X_OK) == 0 else { return nil }
        var url = directory
        while (try? LocalFiles.metadata(url).st_dev) == metadata.st_dev {
            var info = stat()
            if lstat(url.appending(path: ".git").path, &info) == 0 {
                return [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) ? url : nil
            }
            guard errno == ENOENT, url.path != "/" else { break }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private static func changes(at root: URL, recursive: Bool) -> [String]? {
        var repository: OpaquePointer?
        guard git_repository_open(&repository, root.path) == 0 else { return nil }
        defer { git_repository_free(repository) }
        guard let worktree = git_repository_workdir(repository),
              URL(fileURLWithPath: String(cString: worktree)).resolvingSymlinksInPath().path
                == root.resolvingSymlinksInPath().path else { return nil }

        var options = git_status_options()
        guard git_status_options_init(&options, UInt32(GIT_STATUS_OPTIONS_VERSION)) == 0 else { return nil }
        // Status reads must leave the user's index alone, including its stat cache.
        options.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED.rawValue | GIT_STATUS_OPT_EXCLUDE_SUBMODULES.rawValue
        if recursive { options.flags |= GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS.rawValue }
        var list: OpaquePointer?
        guard git_status_list_new(&list, repository, &options) == 0 else { return nil }
        defer { git_status_list_free(list) }
        var paths: [String] = []
        for index in 0..<git_status_list_entrycount(list) {
            guard !Task.isCancelled, let entry = git_status_byindex(list, index)?.pointee else { return nil }
            for delta in [entry.head_to_index, entry.index_to_workdir] {
                guard let delta else { continue }
                if let path = delta.pointee.new_file.path { paths.append(String(cString: path)) }
                if let path = delta.pointee.old_file.path { paths.append(String(cString: path)) }
            }
        }
        return paths
    }
}

/// Owned by one directory enumeration. libgit2 resolves parent and nested rules
/// relative to the worktree; the caller handles standalone .gitignore files.
nonisolated final class WorktreeIgnore {
    private let repository: OpaquePointer
    private let prefix: String
    private let localExceptions: Set<String>

    init?(_ directory: URL) {
        guard let root = WorktreeStatus.project(for: directory), git_libgit2_init() >= 0 else { return nil }
        var handle: OpaquePointer?
        guard git_repository_open(&handle, root.path) == 0, let repository = handle,
              let worktree = git_repository_workdir(repository),
              URL(fileURLWithPath: String(cString: worktree)).resolvingSymlinksInPath().path
                == root.resolvingSymlinksInPath().path else {
            git_repository_free(handle)
            git_libgit2_shutdown()
            return nil
        }
        self.repository = repository
        self.prefix = directory.path == root.path ? "" : String(directory.path.dropFirst(root.path.count + 1)) + "/"
        let ignore = directory.appending(path: ".gitignore")
        // libgit2 optimizes away a literal "!name" if the matching positive
        // rule was in a parent .gitignore. Keep those nearest-file exceptions.
        var exceptions = Set<String>()
        if directory.path != root.path, let info = try? LocalFiles.metadata(ignore),
           info.st_mode & S_IFMT == S_IFREG, info.st_size < 1_048_576,
           let rules = try? String(contentsOf: ignore, encoding: .utf8) {
            for line in rules.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let negative = line.hasPrefix("!")
                var pattern = String(line.dropFirst(negative ? 1 : 0))
                if pattern.hasPrefix("/") { pattern.removeFirst() }
                if negative, !pattern.contains(where: { "*?[/".contains($0) }) {
                    exceptions.insert(pattern)
                } else if !negative {
                    exceptions = exceptions.filter { fnmatch(pattern, $0, 0) != 0 }
                }
            }
        }
        self.localExceptions = exceptions
    }

    deinit {
        git_repository_free(repository)
        git_libgit2_shutdown()
    }

    func contains(_ name: String) -> Bool {
        if localExceptions.contains(name) { return false }
        var ignored: Int32 = 0
        return git_ignore_path_is_ignored(&ignored, repository, prefix + name) == 0 && ignored != 0
    }
}
