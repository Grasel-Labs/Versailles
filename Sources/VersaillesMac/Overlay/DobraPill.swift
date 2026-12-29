import SwiftUI
import VersaillesCore
import VersaillesRuntime

@Observable @MainActor
final class PillSignals {
    // The capsule only switches between the still and moving mark at the edge of silence.
    private(set) var audible = false
    var level = 0.0 {
        didSet {
            if (level > 0) != audible { audible = level > 0 }
        }
    }
    var pointing = false
    var settled = false
    /// The buttons of a question take no press that began before this moment (`NSEvent.timestamp`).
    var clicksFrom: TimeInterval = 0
    var confirmationControlsInstalled = false
    /// How to answer the question on the screen, after a spoken yes that did not count.
    var confirmationHint: String?
    /// What answers the question by voice, from its start until a hint.
    var invitation: String?
    /// What is being said over the question, with the shortcut held. In the place of the hint.
    var answerWords: String?
    var topExtension: CGFloat = 0
}

enum PillControls {
    case none, stop, dismiss, retry
    case confirmation(String)

    var width: CGFloat {
        switch self {
        case .none: 0
        case .stop, .dismiss: 36
        case .retry: 170
        case .confirmation: 200
        }
    }
}

struct DobraSurface<S: Shape>: View {
    let shape: S
    let theme: PillTheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorScheme) private var colorScheme

    private var opaque: Bool { opaqueOverride ?? systemOpaque }

    var body: some View {
        ZStack {
            switch theme {
            case .dark:
                darkSurface
            case .light:
                lightSurface
            case .liquidGlass:
                liquidGlassSurface
            }
        }
    }

    @ViewBuilder private var darkSurface: some View {
        if opaque {
            shape.fill(Color(dobra: 0x060b1c))
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0x142449), Color(dobra: 0x060b1c), Color(dobra: 0x141335)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [Color(dobra: 0x639eff).opacity(0.28), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        } else {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0x142449).opacity(0.9),
                         Color(dobra: 0x060b1c).opacity(0.96),
                         Color(dobra: 0x141335).opacity(0.91)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [Color(dobra: 0x639eff).opacity(0.35), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        }
    }

    @ViewBuilder private var lightSurface: some View {
        if opaque {
            shape.fill(Color(dobra: 0xedf1f7))
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0xf4f7fb), Color(dobra: 0xebeff6), Color(dobra: 0xe3e9f3)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [.white.opacity(0.38), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        } else {
            if #available(macOS 26, *) {
                shape.fill(.thinMaterial)
            } else {
                shape.fill(.regularMaterial)
            }
            shape.fill(LinearGradient(
                colors: [Color(dobra: 0xf4f7fb).opacity(0.84),
                         Color(dobra: 0xebeff6).opacity(0.88),
                         Color(dobra: 0xe3e9f3).opacity(0.85)],
                startPoint: .top, endPoint: .bottom
            ))
            shape.fill(RadialGradient(
                colors: [.white.opacity(0.4), .clear],
                center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115
            ))
        }
    }

    @ViewBuilder private var liquidGlassSurface: some View {
        if opaque {
            shape.fill(colorScheme == .dark ? Color(dobra: 0x1b202b) : Color(dobra: 0xf0f2f7))
        } else {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.regularMaterial)
            }
            // The system's glass follows what is behind it: dark under a dark page with dark words over it, and the
            // reverse. This much of the words' opposite keeps them readable over anything, and the glass visible.
            shape.fill(DobraPalette.glassVeil(for: colorScheme))
            shape.fill(
                LinearGradient(
                    colors: [.white.opacity(0.13), .clear, .black.opacity(0.045)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
        }
    }
}

/// While a pill is narrower than its words, they fade out before its edge instead of being cut by it.
struct PillReach: View {
    let width: CGFloat
    let full: CGFloat

    var body: some View {
        let missing = min(1, max(0, (full - width) / 24))
        HStack(spacing: 0) {
            Color.black.frame(width: max(0, width - 44))
            LinearGradient(colors: [.black, .black.opacity(1 - missing)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 34)
            Color.black.opacity(1 - missing)
        }
    }
}

/// The compositor can cache a shadow with a known outline independently of the glass and face.
struct PillShadow<S: Shape>: NSViewRepresentable {
    let shape: S
    let palette: DobraPalette
    var radius: CGFloat = 16
    var offset: CGFloat = 12
    var nearOffset: CGFloat = 4

    func makeNSView(context: Context) -> ShadowView {
        let view = ShadowView()
        view.wantsLayer = true
        view.clipsToBounds = false
        view.layer?.addSublayer(view.far)
        view.layer?.addSublayer(view.near)
        return view
    }

    func updateNSView(_ view: ShadowView, context: Context) {
        view.shape = shape
        view.setShadow(view.far, color: palette.primaryShadowColor, radius: radius, offset: offset)
        view.setShadow(view.near, color: palette.secondaryShadowColor, radius: 4, offset: nearOffset)
    }

    final class ShadowView: NSView {
        let far = CALayer()
        let near = CALayer()
        var shape: S?

        func setShadow(_ layer: CALayer, color: Color, radius: CGFloat, offset: CGFloat) {
            layer.shadowColor = NSColor(color).cgColor
            layer.shadowOpacity = 1
            layer.shadowRadius = radius
            layer.shadowOffset = CGSize(width: 0, height: -offset)
        }

        override func layout() {
            super.layout()
            guard far.frame != bounds else { return }
            let path = shape?.path(in: bounds).cgPath
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [far, near] {
                layer.frame = bounds
                layer.shadowPath = path
            }
            CATransaction.commit()
        }
    }
}

struct DobraPill: View {
    let state: AgentState
    let detail: String?
    /// In the place of the state's own, for a notice of the app.
    var title: String? = nil
    let controls: PillControls
    let motion: DobraMotion
    let signals: PillSignals

    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    private var theme: PillTheme {
        themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
    }

    private var palette: DobraPalette {
        DobraPalette(theme: theme, colorScheme: colorScheme,
                     opaque: opaqueOverride ?? systemOpaque,
                     increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        // Pausing keeps the glass and text mounted when the spring comes to rest.
        TimelineView(.animation(paused: signals.settled)) { _ in
            pill(at: CACurrentMediaTime())
        }
    }

    var needsTimeline: Bool {
        !signals.settled || (state == .listening && !motion.reduced && signals.audible)
    }

    private func pill(at now: TimeInterval) -> some View {
        let frame = motion.frame(at: now)
        let palette = palette
        // The capsule's own radius, kept while a taller pill (an answer) shrinks into it.
        let shape = RoundedRectangle(cornerRadius: 28, style: .circular)
        return ZStack(alignment: .top) {
            if let t = frame.dropTime {
                GlassDrop(time: t, theme: theme).padding(.top, signals.topExtension)
                    .opacity((1 - frame.opacity) * DobraMotion.ease(t / 0.09))
            }
            ZStack {
                DobraSurface(shape: shape, theme: theme)
                face(time: now - motion.start, palette: palette)
                    .frame(width: motion.contentWidth)
                    .mask(alignment: .leading) { PillReach(width: frame.width, full: motion.contentWidth) }
                    .opacity(frame.contentOpacity)
                    // Held by the left edge: while the pill is narrower, the mark is whole and the words fade out at
                    // the right, instead of both ends being cut.
                    .frame(width: frame.width, alignment: .leading)
            }
            .frame(width: frame.width, height: motion.height(at: now))
            .clipShape(shape)
            .overlay(shape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
            .background { PillShadow(shape: shape, palette: palette).allowsHitTesting(false) }
            .opacity(frame.opacity)
            .offset(y: frame.verticalOffset)
            .padding(.top, 36 + signals.topExtension)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func face(time: Double, palette: DobraPalette) -> some View {
        HStack(spacing: 0) {
            mark(time: time, palette: palette)
                .frame(width: state == .listening ? 77 : 32, height: 32)
                .accessibilityHidden(true)
                .padding(.trailing, state == .awaitingConfirmation ? 8 : 12)
            if case .confirmation(let summary) = controls {
                // Keep the confirmation prompt visible while accidental-click protection delays
                // the interactive scrolling panel, then hand off to DobraButtons without overlap.
                if !signals.confirmationControlsInstalled {
                    InvitingQuestion(summary: summary, invitation: signals.invitation, palette: palette) {
                        let height: CGFloat = signals.invitation == nil ? 36 : 20
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: summary)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
                                .clipped()
                            if let invitation = signals.invitation { AnswerLine(text: invitation, palette: palette) }
                        }
                    }
                    .padding(.trailing, 10)
                } else {
                    Spacer(minLength: 0)
                }
            } else if state == .error || NotchOverlay.isQuestion(state, detail), let detail {
                Text(verbatim: detail)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title ?? state.dobraTitle).font(.system(size: 15, weight: .semibold))
                    if let detail {
                        Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(palette.detailText)
                    }
                }
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, state == .awaitingConfirmation ? 18 : 14)
        // An error's text may reach the end of its line: it keeps a distance from the button.
        .padding(.trailing, controls.width + (state == .error && controls.width > 0 ? 18 : 10))
    }

    @ViewBuilder private func mark(time: Double, palette: DobraPalette) -> some View {
        switch state {
        case .listening where signals.settled && needsTimeline:
            ListeningMark(signals: signals, start: motion.start, palette: palette)
                .id(palette.usesDarkInks)
        case .thinking where !motion.reduced:
            MovingMark(content: DobraThinkingRing(), spinning: true, glow: palette)
                .id(palette.usesDarkInks)
        case .acting where !motion.reduced:
            MovingMark(content: DobraRibbon(showTip: !signals.pointing), spinning: false, glow: palette)
                .id([signals.pointing, palette.usesDarkInks])
        default:
            // Clip the artwork before casting its shadow. The animated images already include the glow.
            artwork(time: time, palette: palette)
                .frame(width: state == .listening ? 77 : 32, height: 32)
                .clipped()
                .shadow(color: palette.markShadowColor, radius: palette.markShadowRadius)
        }
    }

    @ViewBuilder private func artwork(time: Double, palette: DobraPalette) -> some View {
        switch state {
        case .idle, .acting:
            DobraRibbon()
        case .listening:
            listening(time: time, palette: palette)
        case .thinking:
            DobraThinkingRing()
        case .awaitingConfirmation:
            symbol("checkmark.shield", color: palette.confirmationIcon)
        case .interrupted:
            symbol("pause.fill", color: palette.interruptedIcon)
        case .error:
            symbol("exclamationmark.circle", color: palette.errorIcon)
        }
    }

    private func listening(time: Double, palette: DobraPalette) -> some View {
        let pulse = motion.reduced ? 0 : signals.level * (0.5 + 0.5 * sin(time * 16))
        return HStack(spacing: 6) {
            DobraRibbon().scaleEffect(x: 1 - 0.09 * pulse, y: 1 + 0.14 * pulse, anchor: .bottom)
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { i in
                    Capsule().fill(palette.meterGradient)
                        .frame(width: 3, height: VoiceMeter.height(bar: i, level: signals.level,
                                                                  time: time, reduced: motion.reduced))
                }
            }
            .opacity(motion.reduced ? 0.25 + 0.75 * signals.level : 1)
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.system(size: 24, weight: .medium))
            .foregroundStyle(color).frame(width: 32, height: 32)
    }
}

/// The mark of "Pensando", still.
struct DobraThinkingRing: View {
    var body: some View {
        Circle()
            .stroke(AngularGradient(colors: [.action, Color(dobra: 0x228bff), .clear,
                    Color(dobra: 0xb7b6ff), Color(dobra: 0x6760ff), .clear, .action], center: .center),
                    lineWidth: 5)
            .frame(width: 23, height: 23)
            .rotationEffect(.degrees(30))
            .frame(width: 32, height: 32)
    }
}

/// A hidden panel can keep its hosting view. Stop the clock even when SwiftUI keeps the mark.
class MarkView: NSView {
    private let presence = SessionPresence()
    var animate: ((Bool) -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        stop()
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(refresh),
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        presence.start { [weak self] _ in self?.refresh() }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); refresh() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

    @objc private func refresh() {
        animate?(presence.isPresent && window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        presence.stop()
        animate?(false)
    }
}

// Leave room for twice the largest glow radius around the original artwork.
private let glowInset: CGFloat = 12

private extension View {
    func glowing(_ palette: DobraPalette?) -> some View {
        compositingGroup()
            .shadow(color: palette?.markShadowColor ?? .clear, radius: palette?.markShadowRadius ?? 0)
            .padding(palette == nil ? 0 : glowInset)
    }
}

/// One clock samples all seven bars and the ribbon. A volume change need not rebuild animations.
struct ListeningMark: NSViewRepresentable {
    let signals: PillSignals
    let start: TimeInterval
    let palette: DobraPalette

    final class Meter: MarkView {
        let ribbon = CALayer()
        let bars = (0..<7).map { _ in CAGradientLayer() }
        var signals: PillSignals?
        var start: TimeInterval = 0
        private(set) var link: CADisplayLink?

        func run(_ active: Bool) {
            guard active != (link != nil) else { return }
            guard active else {
                link?.invalidate()
                link = nil
                return
            }
            let clock = displayLink(target: self, selector: #selector(tick))
            clock.preferredFrameRateRange = DobraMotion.frameRate
            clock.add(to: .main, forMode: .common)
            link = clock
        }

        @objc private func tick() {
            guard let signals else { return }
            draw(level: signals.level, at: CACurrentMediaTime() - start)
        }

        func draw(level: Double, at time: Double) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let pulse = level * (0.5 + 0.5 * sin(time * 16))
            ribbon.transform = CATransform3DMakeScale(1 - 0.09 * pulse, 1 + 0.14 * pulse, 1)
            for (index, bar) in bars.enumerated() {
                let height = VoiceMeter.height(bar: index, level: level, time: time, reduced: false)
                bar.bounds.size = CGSize(width: 3, height: height)
            }
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Meter { makeMeter() }

    func makeMeter() -> Meter {
        let meter = Meter(frame: CGRect(x: 0, y: 0, width: 77, height: 32))
        meter.wantsLayer = true
        meter.clipsToBounds = false
        let renderer = ImageRenderer(content: DobraRibbon().glowing(palette))
        renderer.scale = 2
        let ribbon = CGRect(x: 0, y: 0, width: 32, height: 32).insetBy(dx: -glowInset, dy: -glowInset)
        meter.ribbon.anchorPoint = CGPoint(x: 0.5, y: glowInset / ribbon.height)
        meter.ribbon.frame = ribbon
        meter.ribbon.contentsScale = renderer.scale
        meter.ribbon.contents = renderer.cgImage
        meter.layer?.addSublayer(meter.ribbon)
        // One soft strip behind the moving bars, independent of their changing heights.
        let light = ImageRenderer(content: HStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { _ in Capsule().frame(width: 3, height: 12) }
        }.foregroundStyle(palette.markShadowColor).blur(radius: palette.markShadowRadius).padding(glowInset))
        light.scale = renderer.scale
        let halo = CALayer()
        halo.frame = CGRect(x: 38, y: 10, width: 39, height: 12).insetBy(dx: -glowInset, dy: -glowInset)
        halo.contentsScale = light.scale
        halo.contents = light.cgImage
        meter.layer?.addSublayer(halo)
        let colors = palette.meterColors.map { NSColor($0).cgColor }
        for (index, bar) in meter.bars.enumerated() {
            bar.colors = colors
            bar.startPoint = CGPoint(x: 0.5, y: 1)
            bar.endPoint = CGPoint(x: 0.5, y: 0)
            bar.position = CGPoint(x: 39.5 + 6 * Double(index), y: 16)
            bar.cornerRadius = 1.5
            meter.layer?.addSublayer(bar)
        }
        meter.draw(level: signals.level, at: CACurrentMediaTime() - start)
        meter.animate = { [weak meter] in meter?.run($0) }
        return meter
    }

    func updateNSView(_ meter: Meter, context: Context) { update(meter) }

    func update(_ meter: Meter) {
        meter.signals = signals
        meter.start = start
    }

    static func dismantleNSView(_ meter: Meter, coordinator: ()) { meter.stop() }
}

/// Animate a single cached mark without re-rendering the glass or text.
struct MovingMark<Content: View>: NSViewRepresentable {
    let content: Content
    let spinning: Bool
    var side: CGFloat = 32
    var period: TimeInterval = 1.45
    var glow: DobraPalette?

    func makeNSView(context: Context) -> MarkView { makeMark() }

    func makeMark() -> MarkView {
        let view = MarkView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        view.wantsLayer = true
        let mark = CALayer()
        view.clipsToBounds = false
        let inset: CGFloat = glow == nil ? 0 : -glowInset
        mark.frame = view.bounds.insetBy(dx: inset, dy: inset)
        let renderer = ImageRenderer(content: content.glowing(glow))
        renderer.scale = 2
        mark.contentsScale = renderer.scale
        mark.contents = renderer.cgImage
        view.layer?.addSublayer(mark)
        let animation = CAKeyframeAnimation(keyPath: spinning ? "transform.rotation.z" : "transform.translation.y")
        animation.duration = spinning ? period : 2 * .pi / 5
        animation.values = (0...90).map { step -> Double in
            let phase = 2 * Double.pi * Double(step) / 90
            return spinning ? -phase : 1.5 * sin(phase)
        }
        animation.repeatCount = .infinity
        animation.preferredFrameRateRange = DobraMotion.frameRate
        view.animate = { active in
            if !active {
                mark.removeAnimation(forKey: "motion")
            } else if mark.animation(forKey: "motion") == nil {
                // The ring in an answer continues at the same angle.
                if spinning { animation.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: animation.duration) }
                mark.add(animation, forKey: "motion")
            }
        }
        return view
    }

    func updateNSView(_ view: MarkView, context: Context) {}

    static func dismantleNSView(_ view: MarkView, coordinator: ()) { view.stop() }
}

struct DobraButtons: View {
    let controls: PillControls
    let signals: PillSignals?
    let respond: (Bool) -> Void
    @State private var visible: Bool
    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    init(controls: PillControls, signals: PillSignals? = nil, initiallyVisible: Bool = false, respond: @escaping (Bool) -> Void) {
        self.controls = controls
        self.signals = signals
        self.respond = respond
        _visible = State(initialValue: initiallyVisible)
    }

    private var palette: DobraPalette {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        return DobraPalette(theme: theme, colorScheme: colorScheme,
                            opaque: opaqueOverride ?? systemOpaque,
                            increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        let palette = palette
        HStack(spacing: 10) {
            switch controls {
            case .none:
                EmptyView()
            case .stop:
                Button { respond(false) } label: {
                    RoundedRectangle(cornerRadius: 3).frame(width: 12, height: 12).frame(width: 36)
                }
                .accessibilityLabel(PillButtons.stop)
                .opacity(visible ? 1 : 0)
            case .dismiss:
                Button { respond(false) } label: {
                    Image(systemName: "xmark").frame(width: 36)
                }
                .accessibilityLabel(PillButtons.close)
                .opacity(visible ? 1 : 0)
            case .retry:
                Group {
                    Button(PillButtons.retry) { respond(true) }
                        .buttonStyle(PillButton(width: 124, palette: palette))
                    Button { respond(false) } label: {
                        Image(systemName: "xmark").frame(width: 36)
                    }
                    .buttonStyle(PillButton(width: 36, palette: palette))
                    .accessibilityLabel(PillButtons.close)
                }
                .opacity(visible ? 1 : 0)
            case .confirmation(let summary):
                let heard = signals?.answerWords
                let said = heard ?? signals?.confirmationHint, hint = said ?? signals?.invitation
                InvitingQuestion(summary: summary, invitation: said == nil ? signals?.invitation : nil, palette: palette) {
                    VStack(alignment: .leading, spacing: 1) {
                        ScrollView {
                            Text(verbatim: summary)
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: hint == nil ? 36 : 20, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        if let hint { AnswerLine(text: hint, truncation: heard == nil ? .middle : .head, palette: palette) }
                    }
                }
                Group {
                    Text(PillButtons.cancel)
                        .modifier(PillLabel(width: 90, palette: palette))
                        .overlay { ConfirmationClick(notBefore: { signals?.clicksFrom ?? 0 }) { respond(false) } }
                    Text(PillButtons.confirm)
                        .modifier(PillLabel(width: 100, primary: true, palette: palette))
                        .overlay { ConfirmationClick(notBefore: { signals?.clicksFrom ?? 0 }) { respond(true) } }
                }
                .opacity(visible ? 1 : 0)
            }
        }
        .foregroundStyle(palette.primaryText)
        .buttonStyle(PillButton(width: controls.width, palette: palette))
        .onAppear { withAnimation(.easeOut(duration: 0.16)) { visible = true } }
    }
}

/// The one line under a question. One longer than the widest pill loses its middle: it ends with the word to say.
private struct AnswerLine: View {
    let text: String
    var truncation = Text.TruncationMode.middle
    let palette: DobraPalette

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(palette.detailText)
            .lineLimit(1)
            .truncationMode(truncation)
            .minimumScaleFactor(0.8)
    }
}

/// The question with the invitation under it, when it fits in one line; as `plain` draws them otherwise.
private struct InvitingQuestion<Plain: View>: View {
    let summary: String
    let invitation: String?
    let palette: DobraPalette
    @ViewBuilder let plain: Plain

    var body: some View {
        // A line break would be cut to its first line.
        if let invitation, !summary.contains(where: \.isNewline) {
            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: summary)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .frame(minHeight: 20)
                    Text(verbatim: invitation)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.detailText)
                }
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36, alignment: .leading)
                plain
            }
        } else {
            plain
        }
    }
}

private struct PillButton: ButtonStyle {
    let width: CGFloat
    let palette: DobraPalette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PillLabel(width: width, palette: palette))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct PillLabel: ViewModifier {
    let width: CGFloat
    var primary = false
    let palette: DobraPalette
    @State private var hover = false

    func body(content: Content) -> some View {
        let fill = primary ? palette.primaryButtonFill(hovered: hover) : palette.secondaryButtonFill(hovered: hover)
        let border = primary ? palette.primaryButtonBorder : palette.secondaryButtonBorder
        content
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(primary ? palette.primaryButtonForeground : palette.secondaryButtonForeground)
            .frame(width: width, height: 36)
            .background(fill, in: Capsule())
            .overlay {
                Capsule().strokeBorder(border, lineWidth: palette.buttonBorderWidth)
                    .clipShape(Capsule())
            }
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

/// Read once: the pill redraws many times a second.
private enum PillButtons {
    static let stop = appText("Parar", "Stop")
    static let close = appText("Fechar", "Close")
    static let retry = appText("Tentar de novo", "Try Again")
    static let cancel = appText("Cancelar", "Cancel")
    static let confirm = appText("Confirmar", "Confirm")
}
