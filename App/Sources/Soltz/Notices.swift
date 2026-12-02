// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import UserNotifications

/// The system's notifications for the agents in the panes: one that stopped working and waits, or whose program
/// called for the user (the bell, or a notification of its own: OSC 9, OSC 777), while the user is not at that pane.
/// A click on one shows its pane. A pane has one at a time: the next takes its place.
extension Workspace {
    /// What a notification says: whose it is, on which host if not this Mac, and what happened.
    typealias Notice = (title: String, host: String, body: String)

    /// In the app people run, once: from now on notices go to the system. It asks to be allowed the first time
    /// there is one to show, not at launch.
    func startNotices() {
        let center = UNUserNotificationCenter.current()
        let taps = NoticeTaps { [weak self] id in
            NSApp.activate()
            self?.noticed.remove(id)
            self?.reveal(id)
        }
        center.delegate = taps
        noticeTaps = taps
        notify = { id, notice in
            // The badge is the Dock icon's count (`noticed`): the system shows it only to an app allowed one.
            center.requestAuthorization(options: [.alert, .sound, .badge]) { allowed, error in
                guard allowed else {
                    // An error is the system's own refusal, with nothing asked of the user: it gives no notifications
                    // to a build without an Apple-issued signature, as ours is. The Dock icon calls them then. None
                    // is the user's "Don't Allow", and is left at that.
                    if error != nil { DispatchQueue.main.async { NSApp.requestUserAttention(.informationalRequest) } }
                    return
                }
                let content = UNMutableNotificationContent()
                (content.title, content.subtitle, content.body, content.sound) = (notice.title, notice.host, notice.body, .default)
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            }
        }
    }

    /// Tells the user what the agent in `session` has for them, unless they are at its pane.
    func notice(_ session: TerminalSession, _ body: String) {
        guard let notify, sessions[session.id] === session, !(NSApp?.isActive == true && session.terminal.isFocused) else { return }
        let key = key(ofSession: session.id)
        notify(session.id, (label(of: session), key == Self.thisMac ? "" : name(of: key), body))
        tell(of: session, body)
    }

    /// The user came to `session`'s pane, or to the app (nil: every pane with the keys): no longer counted on the
    /// Dock icon.
    func settleNotices(at session: TerminalSession? = nil) {
        guard !noticed.isEmpty, NSApp?.isActive == true else { return }
        noticed = noticed.filter { sessions[$0] !== session && sessions[$0]?.terminal.isFocused != true }
    }

    /// What a session's agent does that the user is told of (`register`).
    func watchAgent(of session: TerminalSession) {
        session.onSeen = { [weak self, weak session] in self?.settleNotices(at: session) }
        session.onMoved = { [weak self, weak session] in session.map { self?.refreshProject(of: $0, cooldown: .zero) } }
        session.onStopped = { [weak self, weak session] in
            // What it changed is counted as it stops: the pane's and its project's change count.
            session.map { self?.agentStopped(in: $0) }
            Task {
                // A spinner that stops between two steps of the work is not its end.
                try? await Task.sleep(for: self?.noticeSettle ?? .zero)
                if let session, session.agent != .working, !session.called { self?.notice(session, "Finished, and waiting for you.") }
            }
        }
        session.onCall = { [weak self, weak session] said in
            // A shell's own bell is no agent's: the title's mark says there is one, else the process in front.
            guard let session, session.agent != nil || session.front?.agent != nil else { return }
            // What it says is the program's, or a host's: shown as plain text, and no more than a line or two of it.
            let said = said.map { String($0.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            self?.notice(session, said.isEmpty ? "Asks for you." : said)
        }
    }
}

/// Answers the system about the app's notifications: one is shown though the app is in front (the user is at
/// another pane), and a click on one shows the pane it is of.
private final class NoticeTaps: NSObject, UNUserNotificationCenterDelegate {
    private let show: @MainActor (String) -> Void

    init(show: @escaping @MainActor (String) -> Void) { self.show = show }

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        await show(id)
    }
}
