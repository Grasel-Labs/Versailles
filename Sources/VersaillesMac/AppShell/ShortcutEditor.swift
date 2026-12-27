import SwiftUI
import VersaillesCore
import VersaillesRuntime

struct ShortcutEditor: View {
    @Bindable var model: ShellModel
    let scene: SetupPresentation
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var recorder: ShortcutRecorder
    @FocusState private var focused: Bool

    init(model: ShellModel, scene: SetupPresentation) {
        self.model = model
        self.scene = scene
        _recorder = State(initialValue: ShortcutRecorder(
            suspend: { model.suspendShortcut() },
            resume: { try model.resumeShortcut() },
            apply: { value in
                model.shortcutDraft = value
                do { try await model.applyShortcut() } catch {
                    model.shortcutDraft = model.state.globalShortcut
                    throw error
                }
            }))
    }

    private var applying: Bool {
        if case .applying = recorder.phase { return true }
        return false
    }

    var body: some View {
        let live = recorder.isRecording
        let current = model.state.globalShortcut
        let keys = current.components(separatedBy: "+")
        let preview = scene.keycaps
        ShortcutKeyRow(keys: live ? recorder.liveKeys : keys, live: live, minHeight: 128, reduced: reduced,
                       preview: preview)
            .onChange(of: live ? [] : keys, initial: true) { _, keys in preview.show(keys) }
            .onDisappear { preview.reset() }
            .onReceive(DistributedNotificationCenter.default().publisher(for: SessionPresence.screenLocked)) { _ in
                preview.reset()
            }
            .onChange(of: model.shortcutPressed) { _, pressed in
                // Carbon consumes a registered ordinary key before it reaches the window.
                guard scene.key, scene.visible, !live, let last = keys.last,
                      let code = (try? GlobalShortcut.Combination(current))?.code,
                      ShortcutRules.keys[UInt16(code)] != nil else { return }
                preview.set(keyLegend(last), down: pressed)
            }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(ShortcutStrings.howToUse).font(.headline)
                Spacer(minLength: 4)
                if model.shortcutRegistered {
                    Label(current.components(separatedBy: "+").map(keyLegend).joined(separator: " "),
                          systemImage: live ? "pause.circle" : "checkmark.circle.fill")
                        .labelStyle(DobraLabel())
                        .font(.callout.weight(.medium)).fixedSize()
                        .accessibilityLabel((live ? appText("Atalho anterior ", "Previous shortcut ") : appText("Atalho ativo ", "Current shortcut ")) + ShortcutRules.spoken(current))
                }
            }
            Button(action: toggleRecording) {
                HStack(spacing: 9) {
                    DobraIcon(systemName: live ? "record.circle" : "keyboard").font(.system(size: 17))
                    Text(buttonTitle)
                    Spacer(minLength: 4)
                    if recorder.phase == .recording {
                        Text("Esc").font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.7)))
                    }
                }
            }
            .buttonStyle(RecorderButtonStyle(recording: live, focused: focused))
            .disabled(!model.ready || model.busy || applying)
            .focusable(interactions: [.edit, .activate]).focused($focused).focusEffectDisabled()
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                toggleRecording()
                return .handled
            }
            .accessibilityLabel(live ? ShortcutStrings.recordingLabel : ShortcutStrings.idleLabel(current: current))
            .accessibilityValue(live ? ShortcutRules.spoken(ShortcutRules.spelling(
                recorder.heldModifiers, recorder.pressedKey)) : "")
            .accessibilityHint(live ? ShortcutStrings.recordingHint : ShortcutStrings.idleHint)
            .onDisappear { recorder.cancel() }
            if let warning = recorder.editorWarning {
                SetupWarning(message: warning)
            }
            if !live, let notice = recorder.notice {
                SetupWarning(message: notice)
            }
            Text(recorder.phase == .recording
                 ? appText("Pressione Esc ou clique de novo para manter o atalho anterior.", "Press Esc or click again to keep the previous shortcut.")
                 : appText("Combine Option, Command ou Control com uma tecla, ou segure duas modificadoras e solte, como Fn + Control. F1 a F20 servem sozinhas. A mudança é imediata.", "Combine Option, Command, or Control with a key, or hold two modifier keys and release, such as Fn + Control. F1 to F20 work on their own. The change takes effect right away."))
                .font(.callout).foregroundStyle(.primary.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }.dobraSurface()
            .onChange(of: current, initial: true) { _, value in recorder.refreshNotice(for: value) }
            // The person may come back from System Settings having changed what Fn does.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                recorder.refreshNotice(for: current)
            }
    }

    private var buttonTitle: String {
        switch recorder.phase {
        case .idle: ShortcutStrings.idleTitle
        case .recording: ShortcutStrings.recordingTitle
        case .captured, .applying: appText("Aplicando atalho…", "Applying shortcut…")
        }
    }

    private func toggleRecording() {
        guard model.ready, !model.busy, !applying else { return }
        if recorder.isRecording { recorder.cancel() } else { recorder.start() }
    }
}

private struct RecorderButtonStyle: ButtonStyle {
    let recording: Bool
    let focused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        let accent = Color(dobra: scheme == .dark ? 0xa9edff : 0x15468c)
        let border = Color.primary.opacity(contrast == .increased ? 0.65 : 0.18)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(recording ? Color.white : .primary)
            .padding(.horizontal, 13).frame(minHeight: 44)
            .background {
                if recording {
                    shape.fill(Color(dobra: 0x2559b1))
                } else {
                    shape.fill(Color(nsColor: .controlBackgroundColor).gradient)
                    shape.fill(accent.opacity(hovered && enabled ? 0.12 : 0.025))
                }
            }
            .overlay(shape.strokeBorder(focused || recording ? accent : border, lineWidth: focused ? 2 : 1))
            .contentShape(shape)
            .opacity(enabled || recording ? (configuration.isPressed ? 0.8 : 1) : 0.55)
            .onHover { hovered = $0 }
    }
}

struct ShortcutKeyRow: View {
    let keys: [String]
    /// Being recorded: every key shown is down.
    var live = false
    var minHeight: CGFloat = 156
    var pressed = false
    var optionDown = false
    let reduced: Bool
    var preview: ShortcutKeyPreview?

    var body: some View {
        let parts = keys.map(keyLegend)
        let compact = parts.count >= 4 || (parts.count == 3 && parts.last == ShortcutRules.space)
        HStack(spacing: compact ? 8 : 14) {
            if parts.isEmpty {
                DobraIcon(systemName: "keyboard").font(.system(size: 36, weight: .light))
                    .frame(width: 118, height: 84)
                    .overlay(RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5, 5])))
                    .foregroundStyle(Color.setupSecondary)
            }
            ForEach(parts, id: \.self) { part in
                ShortcutKeycap(legend: part, compact: compact, reduced: reduced,
                               down: live || pressed || (part == "⌥" && optionDown) || preview?.down.contains(part) == true)
                    .overlay {
                        if let preview, !live {
                            KeycapHitArea { preview.set(part, source: .pointer, down: $0) }
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight)
        .accessibilityHidden(true)
    }
}

func keyLegend(_ value: String) -> String {
    switch value.lowercased() {
    case "option", "opt", "alt": "⌥"
    case "command", "cmd": "⌘"
    case "control", "ctrl": "⌃"
    case "shift": "⇧"
    case "fn", "function": "Fn"
    case "space", "espaço": ShortcutRules.space
    case "up": "↑"
    case "down": "↓"
    case "left": "←"
    case "right": "→"
    case "return": "↩"
    case "delete": "⌫"
    case "forward-delete": "⌦"
    case "tab": "⇥"
    case "page-up": "⇞"
    case "page-down": "⇟"
    default: value.uppercased()
    }
}

private struct ShortcutKeycap: View {
    let legend: String
    let compact: Bool
    let reduced: Bool
    let down: Bool
    @State private var landed = false

    var body: some View {
        let space = legend == ShortcutRules.space
        ShortcutKeyFace(legend: legend, compact: compact, reduced: reduced, progress: down ? 1 : 0)
            .animation(reduced ? nil : down ? .timingCurve(ShortcutKeyFace.press, duration: ShortcutKeyPresses.pressDuration)
                       : .spring(ShortcutKeyFace.release), value: down)
            .offset(y: landed || reduced ? 0 : -64)
            .opacity(landed || reduced ? 1 : 0)
            .animation(reduced ? nil : .spring(response: down ? 0.22 : 0.48, dampingFraction: 0.74)
                .delay(space && !down ? 0.1 : 0), value: landed)
            .onAppear { landed = true }
    }
}

struct ShortcutKeyFace: View, Animatable {
    static let press = UnitCurve.bezier(startControlPoint: .init(x: 0.23, y: 1), endControlPoint: .init(x: 0.32, y: 1))
    static let release = Spring(response: 0.25, dampingRatio: 0.72)
    let legend: String
    let compact: Bool
    let reduced: Bool
    var progress: Double
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let face = RoundedRectangle(cornerRadius: compact ? 14 : 20)
        let space = legend == ShortcutRules.space
        let width: CGFloat = space ? (compact ? 100 : 210) : (compact ? 51 : 88)
        let tint = min(1, max(0, progress))
        let depth = reduced ? 0 : progress
        let travel = 10.0
        let top = Color(dobra: 0x2559b1, mixedInto: dark ? 0x373f50 : 0xfafcff, tint)
        let base = Color(dobra: 0x142449, mixedInto: dark ? 0x1a1f2a : 0xa9b5c8, tint)
        Text(legend)
            .font(.system(size: legend.count == 1 ? (compact ? 27 : 34) : (compact ? 16 : 20), weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.65)
            .foregroundStyle(dark || tint > 0.55 ? Color.white : Color(dobra: 0x142037))
            .frame(width: width, height: compact ? 68 : 92)
            .background {
                face.fill(base).offset(y: travel * (1 - depth))
                    .shadow(color: .black.opacity(0.22 - 0.10 * depth), radius: 5 - 3 * depth, y: 4 - 3 * depth)
                face.fill(top.gradient)
                    .overlay(face.strokeBorder(contrast == .increased ? Color.primary : Color.white.opacity(0.38)))
                    .shadow(color: Color(dobra: dark ? 0x65f3ff : 0x2559b1).opacity(reduced ? 0 : tint * 0.26), radius: 7)
            }
            .offset(y: travel * depth)
            .rotationEffect(.degrees(compact ? -3 : -5))
    }
}

/// A fixed target independent of the moving face, with no action or first responder.
private struct KeycapHitArea: NSViewRepresentable {
    let changed: (Bool) -> Void

    final class Surface: NSView {
        var changed: ((Bool) -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { changed?(true) }
        override func mouseDragged(with event: NSEvent) {
            if !bounds.contains(convert(event.locationInWindow, from: nil)) { changed?(false) }
        }
        override func mouseUp(with event: NSEvent) { changed?(false) }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.changed = changed }
}

extension ShortcutRecorder {
    // A rejected chord belongs to the active attempt. Registration and save errors outlive it.
    var editorWarning: String? {
        guard let warning, !isRecording else { return warning }
        let transient: [ShortcutRules.Refusal] = [.reserved, .needsModifier, .fnNeedsModifiers, .unsupportedKey,
                                                     .takenElsewhere]
        return transient.contains { $0.message == warning } ? nil : warning
    }
}
