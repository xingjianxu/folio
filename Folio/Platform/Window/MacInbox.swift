#if os(macOS)
import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class MacInbox: NSObject, UNUserNotificationCenterDelegate {
    static let shared = MacInbox()
    private var pendingMessage: (instance: String, id: Int64, job: String)?
    private(set) lazy var inbox = JobInbox(
        source: LocalDirectorySource(context: .shared),
        badge: { [weak self] in self?.badge($0) },
        notify: { [weak self] in self?.notify($0) }
    )
    private lazy var window: NSWindow = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: MessageCenterView(inbox: inbox)))
        window.title = "消息中心"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 510, height: 480))
        window.center()
        return window
    }()

    func start() {
        guard !FolioConfiguration.usesSamples else { return }
        if !FolioConfiguration.isTesting {
            UNUserNotificationCenter.current().delegate = self
        }
        Task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func badge(_ count: UInt64) {
        let text = count > 0 ? String(count) : nil
        NSApp.dockTile.badgeLabel = text
    }

    func showList() {
        pendingMessage = nil
        inbox.selection = nil
        present()
    }

    func showMessage(instance: String, id: Int64, job: String) {
        inbox.selection = nil
        pendingMessage = (instance, id, job)
        present()
    }

    private func refresh() async {
        await inbox.refresh()
        // Keep the notification pending until the inbox has loaded.
        guard inbox.isReady, let pending = pendingMessage else { return }
        pendingMessage = nil
        if inbox.selection == nil, window.isVisible {
            await inbox.openMessage(instance: pending.instance, id: pending.id, job: pending.job)
        }
    }

    private func present() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        Task { await refresh() }
    }

    static func request(_ message: FolioJobMessage) throws -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = "打开 Folio 查看任务详情。"
        content.userInfo = ["link": try JSONEncoder().encode(MessageLink(message))]
        let identifier = "job.\(message.job.instanceID).\(message.job.jobID)"
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func notify(_ messages: [FolioJobMessage]) {
        guard !NSApp.isActive else { return }
        #if DEBUG
        if FolioConfiguration.isTesting {
            if ProcessInfo.processInfo.arguments.contains("-FolioTestNotification"),
               let message = messages.first, let request = try? Self.request(message) {
                simulateDelivery(request)
            }
            return
        }
        #endif
        Task {
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard await Self.permitted(status, request: {
                try await center.requestAuthorization(options: [.alert])
            }) else { return }
            for message in messages where !NSApp.isActive {
                try? await center.add(Self.request(message))
            }
        }
    }

    static func permitted(_ status: UNAuthorizationStatus, request: () async throws -> Bool) async -> Bool {
        switch status {
        case .authorized, .provisional: true
        case .notDetermined: (try? await request()) == true
        default: false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let data = response.notification.request.content.userInfo["link"] as? Data else { return }
        await open(data)
    }

    private func open(_ data: Data) {
        guard let link = try? JSONDecoder().decode(MessageLink.self, from: data), link.id > 0 else { return }
        pendingMessage = nil
        inbox.selection = link
        present()
    }

    #if DEBUG
    // XCUITest substitutes only the delivery surface, never changing authorization.
    private var banner: NSPanel?

    private func simulateDelivery(_ request: UNNotificationRequest) {
        guard let data = request.content.userInfo["link"] as? Data else { return }
        let panel = NSPanel(contentRect: NSRect(x: 60, y: 80, width: 280, height: 60),
                            styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
        panel.title = "隔离测试通知"
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: Button(request.content.title) { [weak self] in
            self?.banner?.orderOut(nil)
            self?.open(data)
        }.accessibilityIdentifier("inboxNotification").padding())
        banner = panel
        panel.orderFrontRegardless()
    }
    #endif
}
#endif
