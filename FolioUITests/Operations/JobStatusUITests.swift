import XCTest

@MainActor
final class JobStatusUITests: XCTestCase {
    func testCopyPlaceholderAppearsInDestinationAndBecomesARealFile() throws {
        let contents = Data(repeating: 42, count: 1_600_000)
        try withWaitingCopy(contents: contents) { app, fixture, state in
            let window = app.windows.firstMatch
            window.showJobHistory()
            changeLimit(in: app, prefix: "256")
            XCTAssertFalse(window.outlineRows.descendants(matching: .any)["copyPlaceholder.Draft.txt"].exists)
            app.buttons["keepBoth.0"].click()
            let placeholder = window.outlineRows.descendants(matching: .any)["copyPlaceholder.Draft 2.txt"].firstMatch
            XCTAssertTrue(placeholder.waitForExistence(timeout: 5), window.debugDescription)
            let progress = window.outlineRows.descendants(matching: .any)["copyStatus.Draft 2.txt"].firstMatch
            XCTAssertTrue(progress.wait(for: \.label, toEqual: "正在复制", timeout: 5), window.debugDescription)
            XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].firstMatch.exists)
            XCTAssertTrue(waitForState("已完成", in: state, timeout: 15))
            XCTAssertTrue(placeholder.waitForNonExistence(timeout: 5))
            XCTAssertTrue(window.outlineRows.staticTexts["Draft 2.txt"].waitForExistence(timeout: 5))
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive/Draft 2.txt")), contents)
        }
    }

    func testManualQueueAndLimitedTransfer() throws {
        let bytes = Data(repeating: 42, count: 1_600_000)
        try withWaitingCopy(contents: bytes) { app, fixture, state in
            let id = String(state.identifier.dropFirst("jobState.".count))
            app.windows.firstMatch.showJobHistory()
            let manual = app.buttons["queueManual"]
            XCTAssertTrue(manual.waitForExistence(timeout: 5))
            manual.click()
            XCTAssertTrue(manual.wait(for: \.label, toEqual: "启动队列", timeout: 5), app.debugDescription)
            app.buttons["keepBoth.0"].click()
            let phase = app.staticTexts["queuePhase." + id]
            XCTAssertTrue(phase.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(waitForState("等待启动", in: phase))
            let output = fixture.directory.appending(path: "Archive/Draft 2.txt")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            let job = app.descendants(matching: .any)["queueJob." + id]
            job.click()
            app.menuItems["高优先级"].click()
            XCTAssertTrue(job.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            job.click()
            app.menuItems["任务限速"].firstMatch.hover()
            let cap = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH '256'")).firstMatch
            XCTAssertTrue(cap.waitForExistence(timeout: 5), app.debugDescription)
            cap.click()
            XCTAssertTrue(manual.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            capturePanel(app, "手动等待及高优先级", task: "T146")
            manual.click()
            XCTAssertTrue(app.staticTexts["queueRate." + id].waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(waitForState("进行中", in: state))
            XCTAssertTrue(app.descendants(matching: .any)["queueCurve." + id].waitForExistence(timeout: 4))
            capturePanel(app, "任务限速及剩余时间", task: "T146")
            XCTAssertTrue(waitForState("已完成", in: state), app.debugDescription)
            XCTAssertEqual(try Data(contentsOf: output), bytes)
        }
    }

    func testNarrowStatusBarAndEmptyQueue() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        try Data("draft".utf8).write(to: fixture.directory.appending(path: "Draft.txt"))
        try fixture.start()
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-FolioTestWindowSizes"]
        app.launchEnvironment["FOLIO_TEST_DATA_DIR"] = fixture.data.path
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let indicator = window.buttons["jobStatus"]
        XCTAssertTrue(window.outlineRows.staticTexts["Draft.txt"].waitForExistence(timeout: 7))
        resizeWindow(window, toWidth: 520)
        defer { resizeWindow(window, toWidth: 720) }
        let summary = window.staticTexts["browserSummary"]
        XCTAssertTrue(indicator.waitForExistence(timeout: 5))
        XCTAssertLessThan(summary.frame.maxX, indicator.frame.minX)
        XCTAssertLessThan(indicator.frame.width, 28)
        indicator.click()
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        XCTAssertFalse(app.popovers.firstMatch.exists)
        window.outlineRows.staticTexts["Draft.txt"].click()
        XCTAssertTrue(window.buttons["collapseJobs"].isHittable)
        XCTAssertTrue(app.staticTexts["暂无后台任务"].waitForExistence(timeout: 5), app.debugDescription)
        capturePanel(app, "窄窗空队列")
        indicator.click()
        XCTAssertTrue(window.jobDock.waitForNonExistence(timeout: 5), "未收起任务面板")
    }

    func testRelaunchTracksTheSameConflictAndKeepsBothFiles() throws {
        try withWaitingCopy { app, fixture, state in
            let identifier = state.identifier
            capturePanel(app, "复制同名文件等待决定")
            app.terminate()
            app.launch()
            let window = app.windows.firstMatch
            let status = window.buttons["jobStatus"]
            XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7), app.debugDescription)
            status.click()
            window.showJobHistory()
            let restored = app.staticTexts[identifier]
            XCTAssertTrue(restored.waitForExistence(timeout: 7), app.debugDescription)
            XCTAssertEqual(restored.value as? String, "等待决定")
            XCTAssertTrue(app.buttons["skipConflict.0"].exists)
            capturePanel(app, "应用重开后保留同一任务")
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("已完成", in: restored))
            XCTAssertFalse(app.buttons["skipConflict.0"].exists)
            let copy = fixture.directory.appending(path: "Archive/Draft 2.txt")
            XCTAssertEqual(try Data(contentsOf: copy), Data("new".utf8))
            XCTAssertTrue(app.windows.firstMatch.jobDock.staticTexts["Draft 2.txt"].waitForExistence(timeout: 5))
            capturePanel(app, "保留双方后完成")
        }
    }

    func testAcceptedCopyFinishesWhileWindowIsClosed() throws {
        let contents = Data(repeating: 0xA5, count: 32 * 1024 * 1024)
        try withWaitingCopy(contents: contents, arguments: ["--test-menu-bar"]) { app, fixture, state in
            let identifier = state.identifier
            let folder = fixture.directory.appending(path: "Archive")
            let output = folder.appending(path: "Draft 2.txt")
            let files = FileManager.default
            changeLimit(in: app, prefix: "5 MB")
            app.buttons["keepBoth.0"].click()
            closeBrowser(app)
            XCTAssertFalse(files.fileExists(atPath: output.path))

            let published = NSPredicate { _, _ in files.fileExists(atPath: output.path) }
            expectation(for: published, evaluatedWith: nil)
            waitForExpectations(timeout: 20)
            XCTAssertNotEqual(app.state, .notRunning)
            XCTAssertEqual(try Data(contentsOf: output), contents)
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Draft.txt")), contents)

            app.statusItems.firstMatch.click()
            app.buttons["打开 Folio"].click()
            let status = app.windows.firstMatch.buttons["jobStatus"]
            XCTAssertTrue(status.waitForExistence(timeout: 7))
            status.click()
            app.windows.firstMatch.showJobHistory()
            let restored = app.staticTexts[identifier]
            XCTAssertTrue(waitForState("已完成", in: restored), app.debugDescription)
            XCTAssertTrue(app.windows.firstMatch.jobDock.staticTexts["Draft 2.txt"].exists)
            capturePanel(app, "重开后查到关窗期间完成的同一复制任务", task: "T075")
        }
    }

    func testSkipKeepsExistingFile() throws {
        try withWaitingCopy { app, fixture, state in
            let window = app.windows.firstMatch
            let clear = window.jobDock.buttons["clearJobHistory"]
            XCTAssertFalse(clear.isEnabled)
            app.buttons["skipConflict.0"].click()
            XCTAssertTrue(window.jobDock.staticTexts["暂无进行中或出错的任务"].waitForExistence(timeout: 5))
            XCTAssertFalse(state.exists)
            window.showJobHistory()
            XCTAssertTrue(waitForState("已跳过", in: state))
            XCTAssertFalse(app.buttons["keepBoth.0"].exists)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "Archive/Draft 2.txt").path))
            capturePanel(app, "跳过冲突")
            clear.click()
            XCTAssertTrue(window.jobDock.staticTexts["暂无后台任务"].waitForExistence(timeout: 5))
            XCTAssertFalse(clear.isEnabled)
            window.buttons["collapseJobs"].click()
            window.buttons["jobStatus"].click()
            XCTAssertEqual(window.jobDock.checkBoxes["jobsHideCompleted"].value as? Int, 0)
            XCTAssertFalse(state.exists)
        }
    }

    func testRemovesAnEndedJobFromTheDockWithoutConfirmation() throws {
        try withWaitingCopy { app, fixture, state in
            let window = app.windows.firstMatch
            let id = String(state.identifier.dropFirst("jobState.".count))
            let remove = window.jobDock.buttons["removeJobHistory." + id]
            XCTAssertFalse(remove.exists)
            window.showJobHistory()
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("已完成", in: state))
            XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 5))
            remove.click()
            XCTAssertTrue(state.waitForNonExistence(timeout: 5), window.jobDock.debugDescription)
            XCTAssertTrue(window.jobDock.staticTexts["暂无后台任务"].exists)
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: fixture.directory.appending(path: "Archive/Draft 2.txt").path
            ))
        }
    }

    func testReplacedSourceShowsItemError() throws {
        try withWaitingCopy { app, fixture, state in
            app.windows.firstMatch.showJobHistory()
            let source = fixture.directory.appending(path: "Draft.txt")
            try Data("changed".utf8).write(to: source, options: .atomic)
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("失败", in: state))
            let detail = app.staticTexts["jobItemError.0"]
            XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(try XCTUnwrap(detail.value as? String).isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "Archive/Draft 2.txt").path))
            capturePanel(app, "来源已变化显示分项失败")
        }
    }

    func testPauseAndResumeKeepBothCopy() throws {
        let bytes = Data(repeating: 0xAB, count: 18_000_000)
        try withWaitingCopy(contents: bytes) { app, fixture, state in
            let folder = fixture.directory.appending(path: "Archive")
            let output = folder.appending(path: "Draft 2.txt")
            let id = String(state.identifier.dropFirst("jobState.".count))
            let pause = app.buttons["jobPause." + id]
            let resume = app.buttons["jobResume." + id]
            // Keep the same limit across pause and resume so the copy is still active when hidden.
            let window = app.windows.firstMatch
            changeLimit(in: app, prefix: "1 MB")
            let limit = window.staticTexts.matching(NSPredicate(format: "value BEGINSWITH '全局限速 1 MB'")).firstMatch
            XCTAssertTrue(limit.waitForExistence(timeout: 5), window.jobDock.debugDescription)
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(pause.wait(for: \.isEnabled, toEqual: true, timeout: 5), app.debugDescription)
            XCTAssertTrue(waitForState("进行中", in: state), "未开始复制")
            XCTAssertLessThan(app.buttons["jobStatus"].frame.width, 28)
            let originalFrame = pause.frame
            XCTAssertTrue(app.descendants(matching: .any)["queueCurve." + id].waitForExistence(timeout: 5), "未显示速率曲线 " + app.windows.firstMatch.jobDock.debugDescription)
            XCTAssertEqual(pause.frame, originalFrame)
            pause.click()
            XCTAssertTrue(waitForState("已暂停", in: state), app.debugDescription)
            XCTAssertTrue(resume.wait(for: \.isEnabled, toEqual: true, timeout: 5), "继续按钮不可用")
            XCTAssertLessThan(app.buttons["jobStatus"].frame.width, 28)
            capturePanel(app, "暂停保留双方的复制", task: "T106")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            let terminal = window.buttons["toggleTerminal"]
            XCTAssertTrue(terminal.isEnabled && terminal.isHittable, window.debugDescription)
            terminal.click()
            XCTAssertTrue(window.buttons["terminalTab-1"].waitForExistence(timeout: 5), window.debugDescription)
            resizeWindow(window, toWidth: 520)
            defer { resizeWindow(window, toWidth: 720) }
            XCTAssertLessThan(window.jobDock.frame.width, 300)
            XCTAssertTrue(window.jobDock.checkBoxes["jobsHideCompleted"].isHittable)
            XCTAssertTrue(window.jobDock.buttons["clearJobHistory"].exists)
            XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 5), window.jobDock.debugDescription)
            XCTAssertTrue(window.buttons["jobCancel." + id].isHittable, window.jobDock.debugDescription)
            resume.click()
            let status = window.buttons["jobStatus"]
            XCTAssertTrue(status.wait(for: \.label, toEqual: "进行中 1", timeout: 5), status.label)
            window.buttons["collapseJobs"].click()
            XCTAssertTrue(window.jobDock.waitForNonExistence(timeout: 5), "未收起任务面板")
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertTrue(status.wait(for: \.label, toEqual: "后台任务", timeout: 25), status.label)
            XCTAssertFalse(window.jobDock.exists)
            status.click()
            window.showJobHistory()
            XCTAssertTrue(waitForState("已完成", in: state), "重开后任务没有完成")
            XCTAssertEqual(try Data(contentsOf: output), bytes)
            capturePanel(app, "继续完成原任务", task: "T106")
        }
    }

    func testCancelWaitingCopyLeavesTheOriginal() throws {
        try withWaitingCopy { app, fixture, state in
            let id = String(state.identifier.dropFirst("jobState.".count))
            XCTAssertFalse(app.buttons["jobPause." + id].exists)
            app.windows.firstMatch.showJobHistory()
            app.buttons["jobCancel." + id].click()
            XCTAssertTrue(waitForState("已取消", in: state))
            XCTAssertFalse(app.buttons["keepBoth.0"].exists)
            XCTAssertFalse(app.buttons["jobRetryFailed." + id].exists)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.appending(path: "Archive/Draft 2.txt").path))
            capturePanel(app, "取消等待决定的复制", task: "T106")
        }
    }

    func testRetryAfterRecoveringTheOriginalSource() throws {
        try withWaitingCopy { app, fixture, state in
            let originalID = state.identifier
            let id = String(originalID.dropFirst("jobState.".count))
            let window = app.windows.firstMatch
            let filter = window.jobDock.checkBoxes["jobsHideCompleted"]
            XCTAssertEqual(filter.label, "隐藏完成任务")
            XCTAssertEqual(filter.value as? Int, 1)
            let original = app.staticTexts[originalID]
            let source = fixture.directory.appending(path: "Draft.txt")
            let held = fixture.directory.appending(path: "Held.txt")
            try FileManager.default.moveItem(at: source, to: held)
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("失败", in: original))
            let retry = app.buttons["jobRetryFailed." + id]
            XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            capturePanel(app, "找不到来源时提供失败项重试", task: "T106")
            try FileManager.default.moveItem(at: held, to: source)
            retry.click()
            let keep = app.buttons["keepBoth.0"]
            XCTAssertTrue(keep.waitForExistence(timeout: 7), app.debugDescription)
            let retried = window.jobDock.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH 'jobState.' AND identifier != %@", originalID
            )).firstMatch
            XCTAssertTrue(retried.waitForExistence(timeout: 5))
            let retryState = window.jobDock.staticTexts[retried.identifier]
            keep.click()
            XCTAssertTrue(retryState.waitForNonExistence(timeout: 7))
            XCTAssertEqual(original.value as? String, "失败")
            XCTAssertFalse(retry.exists)
            window.showJobHistory()
            XCTAssertTrue(waitForState("已完成", in: retryState))
            XCTAssertTrue(window.jobDock.staticTexts["Draft 2.txt"].waitForExistence(timeout: 7))
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive/Draft 2.txt")), Data("new".utf8))
            capturePanel(app, "重试成功并保留原始失败记录", task: "T106")
        }
    }

    func testSwitchSpaceKeepsWaitingCopyAndResolvesSameJob() throws {
        try withWaitingCopy { app, fixture, state in
            let id = state.identifier
            app.windows.firstMatch.buttons["collapseJobs"].click()
            XCTAssertTrue(state.waitForNonExistence(timeout: 5))
            createSpace("Studio", in: app)
            let window = app.windows.firstMatch
            XCTAssertEqual(window.outlineRows.staticTexts.matching(identifier: "Draft.txt").count, 1)
            let status = window.buttons["jobStatus"]
            XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
            captureWindow(window, named: "T111 新空间仍有一项等待决定")
            status.click()
            window.showJobHistory()
            let sameJob = app.staticTexts[id]
            XCTAssertTrue(sameJob.waitForExistence(timeout: 5))
            app.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("已完成", in: sameJob))
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive/Draft 2.txt")),
                           Data("new".utf8))
            capturePanel(app, "切换空间后完成原复制任务", task: "T111")
        }
    }

    func testReviewPartOfSetAndReopenRemaining() throws {
        try withWaitingCopy(additional: ["Fig.txt", "Ink.txt"]) { app, fixture, state in
            app.windows.firstMatch.showJobHistory()
            let review = app.buttons["reviewConflicts"]
            XCTAssertEqual(review.label, "处理冲突（3）")
            review.click()
            let confirm = app.buttons["confirmConflict"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertFalse(confirm.isEnabled)
            app.buttons["nextConflict"].click()
            let choice = app.popUpButtons["conflictChoice"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            capturePanel(app, "并列源与目标，未选择覆盖", task: "T149")
            choice.click()
            app.menuItems["跳过"].click()
            app.popUpButtons["conflictScope"].click()
            app.menuItems["仅此项并保存规则"].click()
            confirm.click()
            XCTAssertTrue(app.staticTexts["已保存的建议 · 跳过"].waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertFalse(confirm.isEnabled)
            capturePanel(app, "采纳单项后仅提示保存的规则", task: "T149")
            app.buttons["backToJobs"].click()
            XCTAssertEqual(review.label, "处理冲突（2）")
            app.windows.firstMatch.buttons["collapseJobs"].click()
            XCTAssertTrue(review.waitForNonExistence(timeout: 5))
            app.windows.firstMatch.buttons["jobStatus"].click()
            XCTAssertTrue(review.waitForExistence(timeout: 5))
            review.click()
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.click()
            app.menuItems["保留双方，自动改名"].click()
            app.popUpButtons["conflictScope"].click()
            app.menuItems["应用到剩余同类冲突"].click()
            capturePanel(app, "重开队列处理剩余两项", task: "T149")
            confirm.click()
            app.buttons["backToJobs"].click()
            XCTAssertTrue(waitForState("部分完成", in: state), app.debugDescription)
            let folder = fixture.directory.appending(path: "Archive")
            for name in ["Draft 2.txt", "Ink 2.txt"] {
                XCTAssertEqual(try Data(contentsOf: folder.appending(path: name)), Data("new".utf8))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "Fig 2.txt").path))
        }
    }

    func testReviewRefreshesChangedTargetBeforeRename() throws {
        try withWaitingCopy { app, fixture, state in
            app.windows.firstMatch.showJobHistory()
            app.buttons["reviewConflicts"].click()
            let choice = app.popUpButtons["conflictChoice"]
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            choice.click()
            app.menuItems["替换已有文件"].click()
            capturePanel(app, "明确选中替换后提示风险", task: "T149")
            let file = fixture.directory.appending(path: "Archive/Draft.txt")
            try Data("old".utf8).write(to: file, options: .atomic)
            let confirm = app.buttons["confirmConflict"]
            confirm.click()
            // The scheduler pins the replacement as a new conflict.
            XCTAssertTrue(waitForState("请选择处理方式", in: choice), app.debugDescription)
            XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
            capturePanel(app, "目标身份变化，需重新选择处理方式", task: "T149")
            XCTAssertFalse(confirm.isEnabled)
            choice.click()
            app.menuItems["手动改名"].click()
            XCTAssertFalse(confirm.isEnabled)
            let name = app.textFields["conflictName"]
            name.click()
            name.typeText("Proof.txt")
            confirm.click()
            app.buttons["backToJobs"].click()
            XCTAssertTrue(waitForState("已完成", in: state), app.debugDescription)
            XCTAssertEqual(try Data(contentsOf: file.deletingLastPathComponent().appending(path: "Proof.txt")), Data("new".utf8))
        }
    }

    func testReopenedConflictReviewPreservesRemainingItem() throws {
        try withWaitingCopy(additional: ["Fig.txt"]) { app, fixture, state in
            let original = state.identifier
            let review = app.buttons["reviewConflicts"]
            review.click()
            app.popUpButtons["conflictChoice"].click()
            app.menuItems["跳过"].click()
            app.buttons["confirmConflict"].click()
            app.buttons["backToJobs"].click()
            XCTAssertTrue(review.wait(for: \.label, toEqual: "处理冲突（1）", timeout: 5))
            app.terminate()
            app.launch()
            let status = app.windows.firstMatch.buttons["jobStatus"]
            XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7))
            status.click()
            app.windows.firstMatch.showJobHistory()
            XCTAssertTrue(app.staticTexts[original].waitForExistence(timeout: 6))
            XCTAssertEqual(review.label, "处理冲突（1）")
            capturePanel(app, "重启后只余一个冲突", task: "T152")
            review.click()
            app.popUpButtons["conflictChoice"].click()
            app.menuItems["跳过"].click()
            app.buttons["confirmConflict"].click()
            app.buttons["backToJobs"].click()
            XCTAssertTrue(waitForState("已跳过", in: app.staticTexts[original]))
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive/Fig.txt")), Data("old".utf8))
        }
    }

    func testRecoveryResumesOnlyTheReviewedCopyAfterVolumeReturns() throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let files = FileManager.default
        let output = fixture.directory.appending(path: "Output")
        let offline = fixture.root.appending(path: "Offline")
        try files.createDirectory(at: output, withIntermediateDirectories: false)
        let bytes = Data(repeating: 0x51, count: 4_000_000)
        try bytes.write(to: fixture.directory.appending(path: "Draft.txt"))
        // The default list sorts by last access. Keep the short item after
        // the long transfer so it still needs a decision after recovery.
        let tail = fixture.directory.appending(path: "Tail.txt")
        try Data("later".utf8).write(to: tail)
        let earlier = timeval(tv_sec: 1_700_000_000, tv_usec: 0)
        XCTAssertEqual(utimes(tail.path, [earlier, earlier]), 0)
        try fixture.start()
        let app = fixture.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Output"]
        XCTAssertTrue(folder.waitForExistence(timeout: 7))
        let status = window.buttons["jobStatus"]
        status.click()
        let settings = app.descendants(matching: .any)["queueSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        app.menuItems["全局限速"].firstMatch.hover()
        app.menuItems.matching(NSPredicate(format: "title BEGINSWITH '256'")).firstMatch.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH '全局限速 256'")).firstMatch.waitForExistence(timeout: 5))
        app.windows.firstMatch.buttons["collapseJobs"].click()
        folder.doubleClick()
        XCTAssertTrue(window.staticTexts["此文件夹为空"].waitForExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        window.outlineRows.staticTexts["Draft.txt"].click()
        XCUIElement.perform(withKeyModifiers: .command) { window.outlineRows.staticTexts["Tail.txt"].click() }
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["复制到目标…"].click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        confirm.click()
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        let pause = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jobPause.'")).firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        let id = String(pause.identifier.dropFirst("jobPause.".count))
        XCTAssertTrue(app.staticTexts["queueRate." + id].waitForExistence(timeout: 7))
        pause.click()
        let state = app.staticTexts["jobState." + id]
        XCTAssertTrue(waitForState("已暂停", in: state))
        app.terminate()
        try files.moveItem(at: output, to: offline)
        app.launch()
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        status.click()
        let review = app.buttons["reviewRecovery"]
        XCTAssertTrue(review.waitForExistence(timeout: 14), app.debugDescription)
        review.click()
        let condition = app.staticTexts["recoveryState"]
        XCTAssertTrue(waitForState("等待重连", in: condition), app.debugDescription)
        capturePanel(app, "目标卷离线", task: "T152")
        try files.moveItem(at: offline, to: output)
        app.buttons["refreshRecovery"].click()
        XCTAssertTrue(waitForState("可继续", in: condition), app.debugDescription)
        capturePanel(app, "只继续已核对的文件", task: "T152")
        let target = output.appending(path: "Draft.txt")
        try Data("winner".utf8).write(to: target)
        app.buttons["resumeRecovery"].click()
        XCTAssertTrue(app.staticTexts["任务或文件已变化，请重新核对。"].waitForExistence(timeout: 7))
        XCTAssertEqual(try Data(contentsOf: target), Data("winner".utf8))
        app.buttons["refreshRecovery"].click()
        XCTAssertTrue(waitForState("待重新确认", in: condition))
        XCTAssertFalse(app.buttons["resumeRecovery"].exists)
        try files.removeItem(at: target)
        app.buttons["refreshRecovery"].click()
        XCTAssertTrue(waitForState("可继续", in: condition))
        app.buttons["resumeRecovery"].click()
        // The shared 256 KB/s limit is persisted across launches.
        XCTAssertTrue(waitForState("已中断", in: state, timeout: 25), "仍需核对第二项 " + window.jobDock.debugDescription)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        XCTAssertFalse(files.fileExists(atPath: output.appending(path: "Tail.txt").path))
        window.showJobHistory()
        review.click()
        XCTAssertTrue(waitForState("待重新确认", in: condition))
        XCTAssertFalse(app.buttons["nextRecovery"].isEnabled)
        capturePanel(app, "未开始的相邻项目仍待核对", task: "T152")
        app.buttons["skipRecovery"].click()
        XCTAssertTrue(waitForState("部分完成", in: state), app.debugDescription)
    }

    func testMenuBarShowsTransferProgressAfterClosingWindow() throws {
        let bytes = Data(repeating: 42, count: 5_000_000)
        try withWaitingCopy(contents: bytes, arguments: ["--test-menu-bar"]) { app, _, state in
            let id = String(state.identifier.dropFirst("jobState.".count))
            let manual = app.buttons["queueManual"]
            manual.click()
            XCTAssertTrue(manual.wait(for: \.label, toEqual: "启动队列", timeout: 5))
            app.buttons["keepBoth.0"].click()
            let job = app.descendants(matching: .any)["queueJob." + id]
            XCTAssertTrue(job.waitForExistence(timeout: 6))
            job.click()
            app.menuItems["任务限速"].firstMatch.hover()
            app.menuItems.matching(NSPredicate(format: "title BEGINSWITH '256'")).firstMatch.click()
            XCTAssertTrue(manual.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            manual.click()
            XCTAssertTrue(app.staticTexts["queueRate." + id].waitForExistence(timeout: 5))
            closeBrowser(app)
            app.statusItems.firstMatch.click()
            let rate = app.staticTexts["menu.rate." + id]
            XCTAssertTrue(rate.waitForExistence(timeout: 5), app.debugDescription)
            let condition = NSPredicate(format: "value CONTAINS '/s' AND value CONTAINS ' / '")
            let found = XCTNSPredicateExpectation(predicate: condition, object: rate)
            XCTAssertEqual(XCTWaiter.wait(for: [found], timeout: 6), .completed, app.debugDescription)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "T256 关闭主窗口后的实际复制进度与速率"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testMenuBarClearsMessagesInPlaceAndKeepsConflict() throws {
        try withWaitingCopy(arguments: ["--test-menu-bar"]) { app, _, state in
            let original = state.identifier
            app.windows.firstMatch.buttons["collapseJobs"].click()
            let badge = app.buttons["inboxButton"].firstMatch
            XCTAssertTrue(badge.wait(for: \.label, toEqual: "消息中心，1 条未读", timeout: 7))
            let item = app.statusItems.firstMatch
            item.click()
            let inbox = app.buttons["menu.inbox"]
            let clear = app.buttons["menu.inbox.clear"]
            let message = app.buttons["menu.message.1"]
            XCTAssertTrue(message.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(clear.isEnabled)
            XCTAssertGreaterThanOrEqual(clear.frame.minX, inbox.frame.maxX)
            let shelf = app.buttons["menu.shelf"]
            let before = shelf.frame.midY
            clear.click()
            XCTAssertTrue(message.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(inbox.exists && clear.exists)
            XCTAssertEqual(shelf.frame.midY, before, accuracy: 1)
            XCTAssertFalse(clear.isEnabled)
            XCTAssertFalse(app.windows["消息中心"].exists)
            XCTAssertTrue(item.wait(for: \.label, toEqual: "Folio，0 条未读", timeout: 5))
            XCTAssertTrue(badge.wait(for: \.label, toEqual: "消息中心，0 条未读", timeout: 5))
            inbox.click()
            let window = app.windows["消息中心"]
            XCTAssertTrue(window.staticTexts["暂无消息"].waitForExistence(timeout: 5), app.debugDescription)
            window.buttons[XCUIIdentifierCloseWindow].click()
            app.buttons["jobStatus"].firstMatch.click()
            XCTAssertTrue(app.staticTexts[original].waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["keepBoth.0"].exists)
        }
    }

    func testMenuBarOpensUnreadConflict() throws {
        try withWaitingCopy(arguments: ["--test-menu-bar"]) { app, _, state in
            let original = state.identifier
            app.windows.firstMatch.buttons["collapseJobs"].click()
            let item = app.statusItems.firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 8))
            item.click()
            let message = app.buttons["menu.message.1"]
            XCTAssertTrue(message.waitForExistence(timeout: 8), app.debugDescription)
            capturePanel(app, "菜单栏读取冲突任务与未读角标", task: "T256")
            message.click()
            let window = app.windows["消息中心"]
            XCTAssertTrue(window.staticTexts[original].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(window.buttons["keepBoth.0"].waitForExistence(timeout: 6))
            XCTAssertEqual(app.windows.containing(.button, identifier: "toggleSplitPane").count, 1)
            XCTAssertTrue(app.buttons["inboxButton"].firstMatch.wait(for: \.label, toEqual: "消息中心，0 条未读", timeout: 6))
            capturePanel(app, "消息导航到原冲突", task: "T256")
            window.buttons[XCUIIdentifierCloseWindow].click()
            closeBrowser(app)
            item.click()
            XCTAssertTrue(message.waitForExistence(timeout: 6))
            message.click()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
            app.activate()
            XCTAssertTrue(window.staticTexts[original].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(app.windows.containing(.button, identifier: "toggleSplitPane").count, 1)
            capturePanel(app, "关闭所有窗口后仍定位原冲突", task: "T256")
        }
    }

    func testBackgroundNotificationReturnsToOriginalCopyFailure() throws {
        let bytes = Data(repeating: 42, count: 8_000_000)
        try withWaitingCopy(contents: bytes, arguments: ["-FolioTestNotification"]) { app, fixture, state in
            let job = state.identifier
            changeLimit(in: app, prefix: "1 MB")
            app.buttons["keepBoth.0"].click()
            app.windows.firstMatch.buttons["collapseJobs"].click()
            XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            try Data("changed".utf8).write(to: fixture.directory.appending(path: "Draft.txt"), options: .atomic)
            let banner = app.buttons["inboxNotification"]
            XCTAssertTrue(banner.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertEqual(app.state, .runningBackground)
            banner.click()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            let window = app.windows["消息中心"]
            XCTAssertTrue(window.staticTexts[job].waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(window.staticTexts["jobItemError.0"].waitForExistence(timeout: 7))
            capturePanel(app, "打开原复制任务查看失败信息", task: "T156")
        }
    }

    private func closeBrowser(_ app: XCUIApplication) {
        let window = app.windows.containing(.button, identifier: "toggleSplitPane").firstMatch
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(app.state, .notRunning)
    }

    private func changeLimit(in app: XCUIApplication, prefix: String) {
        let settings = app.descendants(matching: .any)["queueSettings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "设置限速 \(prefix) 时没有队列菜单")
        settings.click()
        app.menuItems["全局限速"].firstMatch.hover()
        let choice = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", prefix)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "没有限速选项 \(prefix)")
        choice.click()
    }

    func testInboxReadFilterAndClearLeaveConflictActionable() throws {
        try withWaitingCopy { app, fixture, state in
            let job = state.identifier
            app.windows.firstMatch.buttons["collapseJobs"].click()
            let button = app.buttons["inboxButton"].firstMatch
            XCTAssertTrue(button.wait(for: \.label, toEqual: "消息中心，1 条未读", timeout: 7), app.debugDescription)
            button.click()
            let window = app.windows["消息中心"]
            let first = window.buttons["message.1"]
            XCTAssertTrue(first.waitForExistence(timeout: 6), app.debugDescription)
            window.buttons["read.1"].click()
            XCTAssertTrue(button.wait(for: \.label, toEqual: "消息中心，0 条未读", timeout: 5))
            window.checkBoxes["onlyUnread"].click()
            XCTAssertTrue(first.waitForNonExistence(timeout: 5))
            window.checkBoxes["onlyUnread"].click()
            XCTAssertTrue(first.waitForExistence(timeout: 6))
            window.buttons["read.1"].click()
            XCTAssertTrue(button.wait(for: \.label, toEqual: "消息中心，1 条未读", timeout: 5))
            first.click()
            XCTAssertTrue(window.staticTexts[job].waitForExistence(timeout: 6), app.debugDescription)
            XCTAssertTrue(window.buttons["keepBoth.0"].waitForExistence(timeout: 6))
            capturePanel(app, "跳转冲突任务", task: "T156")
            window.buttons["keepBoth.0"].click()
            XCTAssertTrue(waitForState("已完成", in: window.staticTexts[job]))
            window.buttons["消息列表"].click()
            let second = window.buttons["message.2"]
            XCTAssertTrue(second.waitForExistence(timeout: 7), app.debugDescription)
            capturePanel(app, "冲突已读与完成未读", task: "T156")
            window.radioButtons["完成"].click()
            XCTAssertTrue(first.waitForNonExistence(timeout: 5))
            window.buttons["clear.2"].click()
            XCTAssertTrue(second.waitForNonExistence(timeout: 5))
            XCTAssertTrue(button.wait(for: \.label, toEqual: "消息中心，0 条未读", timeout: 5))
            window.radioButtons["全部"].click()
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            first.click()
            XCTAssertTrue(waitForState("已完成", in: window.staticTexts[job]))
            XCTAssertFalse(window.buttons["keepBoth.0"].exists)
            XCTAssertEqual(try Data(contentsOf: fixture.directory.appending(path: "Archive/Draft 2.txt")), Data("new".utf8))
            capturePanel(app, "历史冲突跳转当前结果", task: "T156")
        }
    }

    private func withWaitingCopy(
        contents: Data = Data("new".utf8),
        additional: [String] = [],
        arguments: [String] = [],
        _ check: (XCUIApplication, LiveBrowserFixture, XCUIElement) throws -> Void
    ) throws {
        continueAfterFailure = false
        let fixture = try LiveBrowserFixture()
        defer { fixture.cleanUp() }
        let archive = fixture.directory.appending(path: "Archive")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: false)
        for name in additional {
            try contents.write(to: fixture.directory.appending(path: name))
            try Data("old".utf8).write(to: archive.appending(path: name))
        }
        try contents.write(to: fixture.directory.appending(path: "Draft.txt"))
        try Data("old".utf8).write(to: archive.appending(path: "Draft.txt"))
        try fixture.start()
        let app = fixture.launch(arguments: arguments + ["-FolioTestWindowSizes"])
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let folder = window.outlineRows.staticTexts["Archive"]
        XCTAssertTrue(folder.waitForExistence(timeout: 7))
        if window.frame.width < 720 { resizeWindow(window, toWidth: 720) }
        folder.doubleClick()
        XCTAssertTrue(folder.waitForNonExistence(timeout: 5))
        window.buttons["toggleSplitPane"].click()
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        let drafts = window.outlineRows.staticTexts.matching(identifier: "Draft.txt").allElementsBoundByIndex
        XCTAssertEqual(drafts.count, 2)
        let right = try XCTUnwrap(drafts.max(by: { $0.frame.minX < $1.frame.minX }))
        right.click()
        for name in additional {
            let rows = window.outlineRows.staticTexts.matching(identifier: name).allElementsBoundByIndex
            let next = try XCTUnwrap(rows.max(by: { $0.frame.minX < $1.frame.minX }))
            XCUIElement.perform(withKeyModifiers: .command) { next.click() }
        }
        window.descendants(matching: .any)["paneDirection"].click()
        window.menuItems["复制到目标…"].click()
        let confirm = app.buttons["confirmTransfer"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(confirm.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        if !additional.isEmpty {
            app.popUpButtons["conflictTiming"].click()
            app.menuItems["操作前扫描，统一决定"].click()
        }
        confirm.click()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        let status = window.buttons["jobStatus"]
        XCTAssertTrue(status.wait(for: \.label, toEqual: "等待决定 1", timeout: 7), app.debugDescription)
        XCTAssertTrue(window.jobDock.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[additional.isEmpty ? "keepBoth.0" : "reviewConflicts"].waitForExistence(timeout: 7), app.debugDescription)
        let state = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'jobState.'")).firstMatch
        XCTAssertLessThan(status.frame.width, 28)
        XCTAssertEqual(state.value as? String, "等待决定")
        if additional.isEmpty { XCTAssertTrue(app.buttons["skipConflict.0"].isEnabled) }
        try check(app, fixture, state)
        XCTAssertEqual(try Data(contentsOf: archive.appending(path: "Draft.txt")), Data("old".utf8))
    }

    private func waitForState(_ expected: String, in state: XCUIElement, timeout: TimeInterval = 7) -> Bool {
        let condition = NSPredicate(format: "value == %@", expected)
        let match = XCTNSPredicateExpectation(predicate: condition, object: state)
        return XCTWaiter.wait(for: [match], timeout: timeout) == .completed
    }

    private func capturePanel(_ app: XCUIApplication, _ name: String, task: String = "T073") {
        let frame = app.windows.firstMatch.frame
        let panel = app.sheets.firstMatch.exists ? app.sheets.firstMatch : app.windows.firstMatch.jobDock
        let shot = XCTAttachment(screenshot: panel.exists ? panel.screenshot() : XCUIScreen.main.screenshot())
        shot.name = "\(task) \(name)（\(Int(frame.width)) × \(Int(frame.height)) pt）"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
