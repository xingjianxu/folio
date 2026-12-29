extension PaneLayout {
    var direction: PaneDirection {
        PaneDirection(source: activePane.browser, target: targetPane?.browser)
    }

    var lockedTargetProblem: String? {
        guard let lockedTargetID else { return nil }
        if lockedTargetID == activePane.id { return "锁定的目标栏已成为源，请重新选择目标。" }
        guard targetPane != nil else { return "锁定的目标栏已关闭，请重新选择目标。" }
        return direction.targetProblem
    }
}

struct PaneDirection {
    let sourcePath: String
    let targetPath: String?
    let isTargetReadOnly: Bool
    let targetProblem: String?
    let canPreviewCopy: Bool

    init(source: BrowserState, target: BrowserState?) {
        let origin = source.currentLocation
        let destination = target?.currentLocation
        sourcePath = origin.map { BreadcrumbPath(location: $0).text } ?? "位置不可用"
        targetPath = target.map { browser in
            browser.currentLocation.map { BreadcrumbPath(location: $0).text } ?? "位置不可用"
        }

        // The cover folder models a readable, read-only destination in the sample workspace.
        isTargetReadOnly = destination == SampleDirectorySource.cover
            || target?.directory?.resource?.capabilities.write == false
        if target?.archive != nil {
            targetProblem = "目标栏正在浏览压缩包，请选择本机文件夹。"
        } else if let target, destination == nil || target.requestID != nil || target.failedLocation != nil
            || target.errorMessage != nil {
            targetProblem = "目标文件夹不可用，请重新选择。"
        } else if let from = source.directory?.resource, let to = target?.directory?.resource {
            targetProblem = TransferSelection.destinationProblem(from: from, to: to)
        } else if isTargetReadOnly {
            targetProblem = "目标文件夹只读，请重新选择。"
        } else if let destination, destination == origin {
            targetProblem = "请选择与源不同的目标文件夹。"
        } else {
            targetProblem = nil
        }
        canPreviewCopy = origin != nil && destination != nil && targetProblem == nil && source.failedLocation == nil
    }
}
