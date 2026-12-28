import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

extension TurnRouterEngine {
    /// "Continua" said alone: the stopped video in front plays, or the sound the app paused, or a known player that is open. With
    /// none of them it is for whoever reads the screen: the play key goes to any player of the system, and with none it opens the
    /// music application. Nil then, and when the words may be of something else.
    func resumeDecision(
        _ transcript: Transcript, on snapshot: AccessibilitySnapshot?, context: RouterSessionContext, metrics initial: RoutingMetrics
    ) -> RouteDecision? {
        let grammar = FastPathEngine()
        guard grammar.saysResumeAlone(transcript), let snapshot,
              // Of a text just written, which the model goes on with.
              !context.earlier.contains(where: { $0.text != nil }) else { return nil }
        let hasAVideo = PlayerControls.player(in: snapshot) != nil
        // With no video, a button that plays or goes on may be what is meant: that is for the model.
        if !hasAVideo, grammar.seesAButtonThatGoesOn(on: snapshot)
            || !ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.play).isEmpty { return nil }
        let languages = answerLanguages ?? Locale.preferredLanguages
        func answer(_ text: String) -> RouteDecision {
            .planned(Self.stream(of: [.control(.answer(PlannerAnswer(text: text, readsScreen: false)))]), metrics: initial)
        }
        func local(_ actions: [Action], resumesAPlayer: Bool = false, resumesAPause: Set<Int32>? = nil) -> RouteDecision {
            .steps(actions.map { action in
                var step = ActionStep(id: UUID(), action: action, origin: .fastPath,
                                      provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
                step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: .media(.play), on: snapshot)
                step.resumesAPlayer = resumesAPlayer
                step.resumesAPause = resumesAPause
                return step
            }, metrics: initial, route: .local)
        }
        if context.videoPlayback == .playing { return answer(SpokenMessages.alreadyPlaying(preferredLanguages: languages)) }
        switch ScreenIntentResolver(on: plannerPromptBuilder.configuration.system)
            .resolve(.media(.play), on: snapshot, audioPlaying: context.audioPlaying) {
        case .alreadyDone:
            return answer(SpokenMessages.alreadyPlaying(preferredLanguages: languages))
        case let .actions(actions) where actions != [ScreenIntentResolver.mediaKey]:
            guard case let .performElementAction(id, _)? = actions.first else { return nil }
            switch context.videoPlayback {
            case .stopped(id): return local(actions)
            case .unproven: return answer(SpokenMessages.pauseUnknown(preferredLanguages: languages))
            default: return nil
            }
        default:
            // A video that shows no button to play it, or two that are stopped, is for the model.
            if hasAVideo { return nil }
            // What a player says of itself comes before what was paused.
            switch context.openPlayer {
            case .playing: return answer(SpokenMessages.alreadyPlaying(preferredLanguages: languages))
            // Told to play, not toggled: safe even where the sound cannot be heard of.
            case .stopped: return local([ScreenIntentResolver.mediaKey], resumesAPlayer: true)
            // The key toggles: only into known silence, for a player that is open or what the app itself paused.
            case .open where context.audioPlaying == false: return local([ScreenIntentResolver.mediaKey], resumesAPlayer: true)
            case nil where context.audioPlaying == false && context.pausedPrograms != nil:
                return local([ScreenIntentResolver.mediaKey], resumesAPause: context.pausedPrograms)
            case .open, nil: return nil
            }
        }
    }
}
