import SwiftUI

@main
struct MailGentApp: App {
    @State private var session: CompanionSession?

    init() {
        // The app is the host for Swift unit tests. Those tests construct their own fixtures.
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil {
            _session = State(initialValue: nil)
            return
        }
        #endif
        _session = State(initialValue: CompanionSession())
        MailGentLog.trace("MailGent launched pid=\(ProcessInfo.processInfo.processIdentifier)")
    }

    var body: some Scene {
        MenuBarExtra {
            if let session {
                MenuBarStatus(session: session)
                    .onAppear {
                        #if DEBUG
                        AskSandboxLaunch.openIfRequested()
                        #endif
                    }
            }
        } label: {
            if let session {
                MenuBarIconLabel(agents: session.agents, source: session.source)
            } else {
                Image(systemName: "envelope")
            }
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About MailGent") {
                    DetachedWindowHost.shared.showAbout()
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    if let session { DetachedWindowHost.shared.showSettings(session: session) }
                }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(session == nil)
            }
        }
    }
}

#if DEBUG
@MainActor
private enum AskSandboxLaunch {
    private static var opened = false

    static func openIfRequested() {
        guard !opened, ProcessInfo.processInfo.environment["MAILGENT_SHOW_ASK_SANDBOX"] == "1" else { return }
        opened = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            DetachedWindowHost.shared.showAskLayoutSandbox()
        }
    }
}
#endif
