import Foundation
import Testing
@testable import VersaillesCore

/// On Linux a program without a desktop file is known by the path of its file.
@Suite("Programs of Linux known by their path")
struct LinuxProgramPathsTests {
    @Test("A terminal is one wherever its file is", arguments: [
        "/usr/bin/xterm", "/home/ana/bin/st", "/usr/bin/foot", "/opt/kitty/bin/kitty", "/tmp/.mount_a1/usr/bin/wezterm-gui", "/usr/bin/Alacritty",
    ])
    func terminals(path: String) {
        #expect(KnownApplications.isTerminal(path, on: .linux))
        #expect(KnownApplications.runsCommands(path, on: .linux))
        #expect(!KnownApplications.isTerminal(path, on: .mac))
    }

    @Test("The names of programs of Linux say nothing on the others", arguments: ["st", "stterm", "terminology", "wezterm-gui"])
    func onlyHere(name: String) {
        #expect(KnownApplications.isTerminal(name, on: .linux) && !KnownApplications.isTerminal(name, on: .mac) && !KnownApplications.isTerminal(name + ".exe", on: .windows))
    }

    @Test("What is only alike is not", arguments: ["/usr/bin/xterm-notes", "/opt/st/notes", "/home/ana/xterm/reader", "xterm/notes", "/"])
    func others(path: String) { #expect(!KnownApplications.isTerminal(path, on: .linux)) }

    @Test("A browser taken out of its archive, and a site installed as an application", arguments: [
        "/home/ana/firefox/firefox-bin", "/usr/bin/epiphany", "/home/ana/firefox/firefox", "/opt/google/chrome/chrome", "/opt/brave/brave", "/opt/zen/zen",
        "chrome-abcdefghijklmnopabcdefghijklmnop-Default", "msedge-abcdefghijklmnopabcdefghijklmnop-Profile_1", "chrome-mail.example.com__-Default",
    ])
    func browsers(identifier: String) {
        #expect(KnownApplications.isBrowser(identifier, on: .linux))
        #expect(!KnownApplications.isBrowser(identifier, on: .mac))
    }

    @Test("A program with the name of a browser in its own is not one", arguments: ["/usr/bin/firefox-notes", "chrome-remote", "/opt/chrome/reader", "chromecast"])
    func notBrowsers(identifier: String) { #expect(!KnownApplications.isBrowser(identifier, on: .linux)) }

    @Test("The tools that change the system, and what installs programs")
    func tools() {
        for path in ["/usr/bin/gnome-control-center", "/usr/sbin/gparted", "/usr/sbin/gpartedbin", "/usr/bin/software-properties-gtk", "/usr/bin/gnome-disks", "gpartedbin"] {
            #expect(KnownApplications.isSystemTool(path, on: .linux), "\(path)")
            #expect(!KnownApplications.isSystemTool(path, on: .mac), "\(path)")
        }
        #expect(KnownApplications.isInstaller("/usr/bin/synaptic", on: .linux) && KnownApplications.isInstaller("org.gnome.software", on: .linux))
        #expect(KnownApplications.isInstaller("/usr/bin/gnome-software", on: .linux) && !KnownApplications.isInstaller("gnome-software", on: .mac))
        #expect(!KnownApplications.isInstaller("/usr/bin/synaptic", on: .mac))
        #expect(!KnownApplications.isSystemTool("/usr/bin/gnome-calculator", on: .linux))
    }
}
