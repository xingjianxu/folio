import AppKit
import os

/// Presents `NSAlert` without blocking the main run loop or Swift Concurrency cooperative threads.
/// Attaches as a sheet when a host window is available; otherwise uses a non-modal alert window.
@MainActor
enum AsyncAlertPresenter {
    #if DEBUG
    static var testHandler: (@MainActor (NSAlert) async throws -> NSApplication.ModalResponse)?
    #endif

    private static var activeDrivers: [ObjectIdentifier: WindowlessDriver] = [:]

    private static func hostWindow() -> NSWindow? {
        let candidate = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeKey
        }
        guard var window = candidate else { return nil }
        while let sheet = window.attachedSheet {
            window = sheet
        }
        return window
    }

    private final class SheetDriver: @unchecked Sendable {
        let host: NSWindow
        let alert: NSAlert
        var continuation: CheckedContinuation<NSApplication.ModalResponse, Error>?
        var finished = false

        init(host: NSWindow, alert: NSAlert, continuation: CheckedContinuation<NSApplication.ModalResponse, Error>) {
            self.host = host
            self.alert = alert
            self.continuation = continuation
        }

        @MainActor func finish(_ result: Result<NSApplication.ModalResponse, Error>, endSheet: Bool) {
            guard !finished else { return }
            finished = true
            let cont = continuation
            continuation = nil
            cont?.resume(with: result)
            if endSheet {
                host.endSheet(alert.window, returnCode: .cancel)
            }
        }
    }

    @MainActor
    private final class WindowlessDriver: NSObject, NSWindowDelegate {
        let alert: NSAlert
        var continuation: CheckedContinuation<NSApplication.ModalResponse, Error>?
        var finished = false

        init(alert: NSAlert, continuation: CheckedContinuation<NSApplication.ModalResponse, Error>) {
            self.alert = alert
            self.continuation = continuation
            super.init()
            alert.layout()
            let window = alert.window
            window.delegate = self
            for button in alert.buttons {
                button.target = self
                button.action = #selector(buttonPressed(_:))
            }
        }

        func show() {
            alert.window.center()
            alert.window.makeKeyAndOrderFront(nil)
            if let initial = alert.window.initialFirstResponder {
                alert.window.makeFirstResponder(initial)
            }
            NSApp.activate(ignoringOtherApps: true)
        }

        @objc private func buttonPressed(_ sender: NSButton) {
            let response = NSApplication.ModalResponse(rawValue: sender.tag)
            finish(.success(response), orderOut: true)
        }

        func windowWillClose(_ notification: Notification) {
            finish(.failure(CancellationError()), orderOut: false)
        }

        func finish(_ result: Result<NSApplication.ModalResponse, Error>, orderOut: Bool) {
            guard !finished else { return }
            finished = true
            let key = ObjectIdentifier(self)
            AsyncAlertPresenter.activeDrivers[key] = nil
            alert.window.delegate = nil
            let cont = continuation
            continuation = nil
            cont?.resume(with: result)
            if orderOut {
                alert.window.orderOut(nil)
            }
        }
    }

    static func present(_ alert: NSAlert) async throws -> NSApplication.ModalResponse {
        try Task.checkCancellation()
        #if DEBUG
        if let testHandler {
            return try await testHandler(alert)
        }
        #endif
        if let host = hostWindow() {
            let cancelBox = OSAllocatedUnfairLock<(driver: SheetDriver?, cancelled: Bool)>(initialState: (nil, false))
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let driver = SheetDriver(host: host, alert: alert, continuation: continuation)
                    let shouldCancel = cancelBox.withLock { state -> Bool in
                        state.driver = driver
                        return state.cancelled
                    }
                    if shouldCancel {
                        driver.finish(.failure(CancellationError()), endSheet: false)
                    } else {
                        alert.beginSheetModal(for: host) { response in
                            Task { @MainActor in
                                driver.finish(.success(response), endSheet: false)
                            }
                        }
                    }
                }
            } onCancel: {
                let driver = cancelBox.withLock { state -> SheetDriver? in
                    state.cancelled = true
                    return state.driver
                }
                Task { @MainActor in
                    driver?.finish(.failure(CancellationError()), endSheet: true)
                }
            }
        }

        let cancelBox = OSAllocatedUnfairLock<(driver: WindowlessDriver?, cancelled: Bool)>(initialState: (nil, false))
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let driver = WindowlessDriver(alert: alert, continuation: continuation)
                let shouldCancel = cancelBox.withLock { state -> Bool in
                    state.driver = driver
                    return state.cancelled
                }
                if shouldCancel {
                    driver.finish(.failure(CancellationError()), orderOut: false)
                } else {
                    activeDrivers[ObjectIdentifier(driver)] = driver
                    driver.show()
                }
            }
        } onCancel: {
            let driver = cancelBox.withLock { state -> WindowlessDriver? in
                state.cancelled = true
                return state.driver
            }
            Task { @MainActor in
                driver?.finish(.failure(CancellationError()), orderOut: true)
            }
        }
    }
}
