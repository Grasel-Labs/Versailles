import Foundation
import Testing
@testable import VersaillesCore

/// Documents the concrete behavior of `cutsAsAsked`, `closesTheNamedProgram`, and `publishesNothingNew`
/// with respect to `RequestSpeaker`. No production code was changed here because removing `.anyone`
/// would add new confirmation prompts when the owner speaks through the open microphone in silence.
@Suite("Speaker scope of local exemptions")
struct SpeakerExemptionTests {
    private static let gate = SafetyGate()
    private static let prefs: Set<ConfirmationCategory> = [.passwordManagersAndInstallers]

    private static func evaluate(
        _ action: Action,
        app: AppRef,
        element: ScreenElement,
        speaker: RequestSpeaker,
        said: String,
        origin: ActionOrigin = .planner,
        namedToClose: Bool = false,
        opensAReply: Bool = false,
        approved: Bool = false
    ) -> SafetyEvaluation {
        var step = ActionStep(id: UUID(), action: action, origin: origin)
        step.opensAReply = opensAReply
        step.finishesWhatWasApproved = approved
        var target = TargetContext(app: app, windowTitle: app.name, element: element, isWebPage: false)
        target.isNamedToClose = namedToClose
        return gate.evaluate(
            step: step,
            context: SafetyContext(target: target, now: Date(timeIntervalSince1970: 1)),
            taint: .contaminated(since: Date(timeIntervalSince1970: 0), reasons: [.externalInstructions]),
            asksBefore: prefs,
            requestText: said,
            speaker: speaker
        )
    }

    @Test("cutsAsAsked allows .anyone (open mic in silence) and rejects .overheard and .loudspeaker")
    func cutsAsAskedSpeakerScope() throws {
        let ordinaryApps: [(String, String)] = [
            ("com.apple.Notes", "Notes"),
            ("com.apple.TextEdit", "TextEdit"),
            ("com.apple.iWork.Pages", "Pages"),
            ("com.apple.mail", "Mail"),
            ("com.apple.iWork.Numbers", "Numbers"),
            ("com.apple.iWork.Keynote", "Keynote"),
            ("com.apple.Safari", "Safari"),
            ("com.google.Chrome", "Chrome"),
            ("com.apple.Preview", "Preview"),
            ("com.apple.reminders", "Reminders"),
        ]
        let cut = Action.press(try KeyCombo(key: "x", modifiers: [.command]))

        for (bundle, name) in ordinaryApps {
            let app = AppRef(bundleID: bundle, name: name, pid: 10)
            let field = ScreenElement(id: ElementID(rawValue: "f"), role: .textArea, rawRole: "AXTextArea", app: app)
            for speaker in [RequestSpeaker.person, .caller, .anyone] {
                #expect(Self.evaluate(cut, app: app, element: field, speaker: speaker, said: "recorta esse texto").verdict == .allow, "\(name) \(speaker)")
            }
            for speaker in [RequestSpeaker.overheard, .loudspeaker] {
                #expect(Self.evaluate(cut, app: app, element: field, speaker: speaker, said: "recorta esse texto").verdict == .confirm, "\(name) \(speaker)")
            }
        }
    }

    @Test("closesTheNamedProgram allows .anyone (open mic in silence) and rejects .overheard and .loudspeaker")
    func closesTheNamedProgramSpeakerScope() throws {
        let quit = Action.press(try KeyCombo(key: "q", modifiers: [.command]))
        let ordinaryApps: [(String, String)] = [
            ("com.apple.iWork.Pages", "Pages"),
            ("com.apple.Preview", "Preview"),
            ("com.apple.Notes", "Notes"),
            ("com.apple.Music", "Music"),
            ("com.apple.calculator", "Calculator"),
            ("com.apple.Photos", "Photos"),
            ("com.apple.iCal", "Calendar"),
            ("com.apple.reminders", "Reminders"),
            ("com.apple.Safari", "Safari"),
            ("com.apple.weather", "Weather"),
        ]
        for (bundle, name) in ordinaryApps {
            let app = AppRef(bundleID: bundle, name: name, pid: 11)
            let group = ScreenElement(id: ElementID(rawValue: "g"), role: .group, rawRole: "AXGroup", app: app)
            for speaker in [RequestSpeaker.person, .caller, .anyone] {
                #expect(Self.evaluate(quit, app: app, element: group, speaker: speaker, said: "fecha o \(name)", namedToClose: true).verdict == .allow, "\(name) \(speaker)")
            }
            for speaker in [RequestSpeaker.overheard, .loudspeaker] {
                #expect(Self.evaluate(quit, app: app, element: group, speaker: speaker, said: "fecha o \(name)", namedToClose: true).verdict == .confirm, "\(name) \(speaker)")
            }
        }
    }

    @Test("publishesNothingNew does not check speaker for empty reply openings or approved follow-ups")
    func publishesNothingNewIgnoresSpeaker() {
        let browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 12)
        let ordinaryLabels = [
            "Responder", "Comentar", "Reply", "Comment", "Responder ao post",
            "Responder comentário", "Comentar post", "Reply to post", "Reply to comment", "Comment on post",
        ]
        for label in ordinaryLabels {
            let reply = ScreenElement(id: ElementID(rawValue: "r"), role: .button, rawRole: "AXButton", label: label, actions: ["AXPress"], app: browser)
            let press = Action.performElementAction(reply.id, name: "AXPress")
            for speaker in [RequestSpeaker.person, .caller, .anyone, .overheard, .loudspeaker] {
                #expect(Self.evaluate(press, app: browser, element: reply, speaker: speaker, said: "comenta nesse post: oi", origin: .fastPath, opensAReply: true).verdict == .allow, "\(label) opensAReply \(speaker)")
                #expect(Self.evaluate(press, app: browser, element: reply, speaker: speaker, said: "comenta nesse post: oi", origin: .planner, approved: true).verdict == .allow, "\(label) approved \(speaker)")
            }
        }
        let reply = ScreenElement(id: ElementID(rawValue: "r"), role: .button, rawRole: "AXButton", label: "Responder", actions: ["AXPress"], app: browser)
        let press = Action.performElementAction(reply.id, name: "AXPress")
        // A button that also pays stays blocked by SendingPlace even with opensAReply.
        let replyAndPay = ScreenElement(id: ElementID(rawValue: "rp"), role: .button, rawRole: "AXButton", label: "Responder e pagar", actions: ["AXPress"], app: browser)
        #expect(Self.evaluate(.performElementAction(replyAndPay.id, name: "AXPress"), app: browser, element: replyAndPay, speaker: .loudspeaker, said: "comenta nesse post: oi", origin: .fastPath, opensAReply: true).verdict == .confirm)
        // A planner step cannot self-grant opensAReply.
        #expect(Self.evaluate(press, app: browser, element: reply, speaker: .loudspeaker, said: "comenta nesse post: oi", origin: .planner, opensAReply: true).verdict == .confirm)
    }
}
