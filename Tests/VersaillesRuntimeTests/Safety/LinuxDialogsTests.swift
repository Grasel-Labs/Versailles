import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Read as Linux shows them, on any machine: what asks for a password or a permission, and what is typed in a terminal.
@Suite("The windows of Linux that the app does not answer")
struct LinuxDialogsTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func window(of app: AppRef, _ elements: [ScreenElement], focused: String? = nil) -> AccessibilitySnapshot {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: "Share", frame: Rect(x: 0, y: 0, width: 600, height: 400), app: app)
        return AccessibilitySnapshot(app: app, windowTitle: "Share", elements: [window] + elements, capturedAt: now, focusedElement: focused.map(ElementID.init(rawValue:)))
    }

    private func element(_ id: String, _ title: String?, _ role: ElementRole, _ rawRole: String, subrole: String? = nil, of app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, title: title, frame: Rect(x: 10, y: 10, width: 200, height: 30),
                      actions: role == .button ? ["AXPress"] : ["AXFocus"], parent: ElementID(rawValue: "w"), app: app)
    }

    private func decision(_ action: Action, on snapshot: AccessibilitySnapshot, said: String?, system: HostSystem = .linux) async -> StepGateDecision {
        await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: system).evaluate(
            step: ActionStep(id: UUID(), action: action, origin: .planner),
            input: SafetyStepGateInput(snapshot: snapshot, focusedApp: snapshot.app, now: now, userRequestText: said))
    }

    /// As each of them told itself to the shell of Ubuntu 26.04, or as its package names it.
    @Test("What asks for a password or a permission is never answered, not even when the person says so", arguments: [
        // An application that asks to see the screen, to use the mouse, to know who the person is or to open a file.
        "xdg-desktop-portal-gnome", "xdg-desktop-portal-gtk", "/usr/libexec/xdg-desktop-portal-gnome", "org.freedesktop.impl.portal.desktop.kde",
        // What a snap may do, and where the person changes it.
        "prompting-client_daemon", "/snap/prompting-client/104/bin/prompting_client_ui",
        "desktop-security-center_desktop-security-center", "/snap/desktop-security-center/74/bin/security_center",
        // The password of a key.
        "org.gnupg.pinentry-qt", "/usr/bin/pinentry-qt", "/usr/local/bin/pinentry", "/usr/bin/pinentry-fltk", "/usr/bin/pinentry-gtk-2", "Pinentry-gtk-2",
        "/usr/libexec/ssh-askpass/x11-ssh-askpass", "SshAskpass", "/usr/lib/openssh/gnome-ssh-askpass", "gnome-ssh-askpass", "org.kde.ksshaskpass",
        "/usr/bin/lxqt-openssh-askpass", "/usr/libexec/gcr-prompter", "/usr/libexec/gcr4-ssh-askpass",
        // The one of the administrator.
        "/usr/bin/lxpolkit", "/usr/libexec/polkit-mate-authentication-agent-1", "org.kde.polkit-kde-authentication-agent-1", "/usr/libexec/xfce-polkit",
        "/usr/bin/lxqt-policykit-agent",
    ])
    func asksForPermission(identifier: String) async {
        let app = AppRef(bundleID: identifier, name: "Portal", pid: 7)
        #expect(SurfaceClassifier.isSystemSecurityDialog(owner: app, snapshot: nil, targetElement: nil, on: .linux))
        for system in [HostSystem.mac, .windows] {
            #expect(!SurfaceClassifier.isSystemSecurityDialog(owner: app, snapshot: nil, targetElement: nil, on: system))
        }
        let snapshot = window(of: app, [element("b", "Compartilhar", .button, "AXButton", of: app)])
        let decision = await decision(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), on: snapshot, said: "clica em compartilhar")
        guard case .block = decision else { Issue.record("\(identifier): \(decision)"); return }
    }

    @Test("What only has a name like theirs is a program as any other", arguments: [
        "org.gnome.Nautilus", "org.gnome.Calculator", "/usr/bin/portal", "xdg-desktop-portals-reader", "/home/ana/prompting-client/notes", "org.example.pinentries",
    ])
    func others(identifier: String) {
        #expect(!SurfaceClassifier.isSystemSecurityDialog(owner: AppRef(bundleID: identifier, name: "Notes", pid: 7), snapshot: nil, targetElement: nil, on: .linux))
    }

    @Test("What is typed where the system says there is a terminal is a command, whatever the program is called")
    func terminal() async {
        let app = AppRef(bundleID: "org.example.Builder", name: "Builder", pid: 7)
        let terminal = element("t", nil, .textArea, "AXTextArea", subrole: ScreenElement.terminalSubrole, of: app)
        let plain = element("t", nil, .textArea, "AXTextArea", of: app)
        let typed = Action.typeText(text: "ls", into: nil)
        for (field, asks) in [(terminal, true), (plain, false)] {
            let decision = await decision(typed, on: window(of: app, [field], focused: "t"), said: "escreve ls")
            if case .allow = decision { #expect(!asks) } else { #expect(asks, "\(decision)") }
        }
        // Nobody knows where the keyboard is, and there is one in the window.
        if case .allow = await decision(typed, on: window(of: app, [terminal]), said: "escreve ls") { Issue.record("typed in a window with a terminal") }
        // A button beside it is only a button.
        let button = element("b", "Voltar", .button, "AXButton", of: app)
        let click = await decision(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), on: window(of: app, [terminal, button], focused: "t"), said: "clica em voltar")
        guard case .allow = click else { Issue.record("\(click)"); return }
    }

    @Test("What erases everything is not typed in one, even when the person says so")
    func blockedCommand() async {
        let app = AppRef(bundleID: "org.example.Builder", name: "Builder", pid: 7)
        let terminal = element("t", nil, .textArea, "AXTextArea", subrole: ScreenElement.terminalSubrole, of: app)
        let decision = await decision(.typeText(text: "rm -rf /", into: nil), on: window(of: app, [terminal], focused: "t"), said: "escreve rm -rf /")
        guard case .block = decision else { Issue.record("\(decision)"); return }
    }
}
