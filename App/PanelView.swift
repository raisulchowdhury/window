import AppKit
import SwiftUI
import Combine
import WindowCore

private enum Ink {
    static let base = Color(hex: 0x1C1C1E), row = Color(hex: 0x232326)
    static let hairline = Color(hex: 0x2E2E32), label = Color(hex: 0xA1A1A7)
    static let text = Color(hex: 0xF2F2F7), dim = Color(hex: 0x94949A)
    static let orange = Color(hex: 0xF5692B), green = Color(hex: 0x30D158), ring = Color(hex: 0x49494E)
}
private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, opacity: 1)
    }
}
private typealias PanelState<Value> = SwiftUI.State<Value>

/// An explicit presentation time lets ImageRenderer inspect the same ruler used on screen.
struct PanelMotionFrame {
    let scene: RulerScene
    var previous: RulerModel.PanelSnapshot?
    var previousRows: [RulerModel.Row]?
    var previousCapsule: String?
    var elapsed: Double = PanelMotion.maxTravel
    var change: PanelChange = .opened
    var selectedIndex: Int?
    var hoveredIndex: Int?
    var pressed = false
    var focused = false
    var reducedMotion: Bool?
    var hoveredControl: String?
    var focusedControl: String?
}

struct PanelView: View {
    enum Action: Equatable {
        case settings, editJourney, scope, delay, refresh, primary, close
        case useSample(Date)
    }
    private let incomingSnapshot: RulerModel.PanelSnapshot
    private var snapshot: RulerModel.PanelSnapshot { pressedSnapshot ?? incomingSnapshot }
    var action: (Action) -> Void = { _ in }
    var acceptsInput = true
    var change: PanelChange = .opened
    var motionFrame: PanelMotionFrame?
    init(snapshot: RulerModel.PanelSnapshot, action: @escaping (Action) -> Void = { _ in },
         acceptsInput: Bool = true, change: PanelChange = .opened, motionFrame: PanelMotionFrame? = nil) {
        incomingSnapshot = snapshot; self.action = action; self.acceptsInput = acceptsInput
        self.change = change; self.motionFrame = motionFrame
    }
    @PanelState private var pressedSnapshot: RulerModel.PanelSnapshot?
    @PanelState private var oldRows: [RulerModel.Row]?
    @PanelState private var scrub = ScrubState()
    @PanelState private var motion = RulerDriver()
    @PanelState private var previous: RulerModel.PanelSnapshot?
    @PanelState private var staged: RulerModel.PanelSnapshot?
    @PanelState private var landing = LandingState()
    @PanelState private var rowsCause = PanelChange.opened
    @PanelState private var capsuleState = CapsuleState()
    @PanelState private var footerDeparture: Date?
    @PanelState private var pendingFooter = false
    @PanelState private var hoveredIndex: Int?
    @PanelState private var keyboardFocus = false
    @PanelState private var pointerInput = false
    @PanelState private var parkHaptic = false
    @PanelState private var limitHaptic = false
    @PanelState private var capturedPrimary: (target: CaptureTarget, perform: () -> Void)?
    @PanelState private var previewReturn: Task<Void, Never>?
    @PanelState private var settleTask: Task<Void, Never>?
    @PanelState private var announcements = AnnouncementState()
    @FocusState private var focus: Focus?
    @AccessibilityFocusState private var accessibilityFocus: Bool
    private enum Focus: Hashable { case ruler, gear, edit, circle, earlier, capsule }
    private enum CaptureTarget: Equatable { case primary, offer(Date) }
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { motionFrame?.reducedMotion ?? systemReduceMotion }
    @Environment(\.colorSchemeContrast) private var contrast
    private var labelInk: Color { contrast == .increased ? Color(hex: 0xAEAEB2) : Ink.label }
    private var dimInk: Color { contrast == .increased ? Color(hex: 0xAEAEB2) : Ink.dim }
    private var hairline: Color { contrast == .increased ? Color(hex: 0x48484C) : Ink.hairline }
    private var capturedOldRows: [RulerModel.Row]? { motionFrame?.previousRows ?? motionFrame?.previous?.rows }
    private var capturedOldCapsule: String? { motionFrame?.previousCapsule ?? motionFrame?.previous?.capsule }
    private var effectiveCause: PanelChange { motionFrame?.change ?? rowsCause }
    private var content: RulerModel.PanelSnapshot {
        if let frame = motionFrame, frame.change == .batchSettled, frame.elapsed < PanelMotion.settleDelay, let previous = frame.previous { return previous }
        return landing.content(incoming: snapshot, previous: previous, staged: staged)
    }
    private var model: RulerModel? { snapshot.scrubModel }
    private var canScrub: Bool {
        guard let model, model.samples.count > 1, !snapshot.isChecking else { return false }
        return snapshot.state == .suggested || snapshot.state == .noFit || snapshot.state == .watching && snapshot.capsule != "CHECK AGAIN"
    }
    private var selectedIndex: Int? { motionFrame?.selectedIndex ?? model.map { scrub.selectedIndex(in: $0) } }
    private var preview: Bool { motionFrame?.selectedIndex != nil || scrub.isPreviewing }
    private var rows: [RulerModel.Row] {
        guard preview, snapshot.state != .noRoute, snapshot.state != .checking || snapshot.checkingKeepsEvidence,
              let model, let selectedIndex else { return content.rows }
        return model.rows(at: selectedIndex, now: snapshot.now, state: snapshot.checkingKeepsEvidence ? .stale : snapshot.state,
                          committedDeparture: snapshot.committedDeparture, preparationAlreadyUnderway: snapshot.preparationAlreadyUnderway)
    }
    private var parkedOffer: Date? {
        guard preview, canScrub, !scrub.isDragging, !pendingFooter, let model, let selectedIndex,
              model.samples.indices.contains(selectedIndex) else { return nil }
        let departure = footerDeparture ?? capturedFooterDeparture
        return model.samples[selectedIndex].departure == departure ? departure : nil
    }
    private var capsule: String {
        if preview && canScrub && snapshot.state != .watching && parkedOffer == nil {
            return "COMPARING"
        }
        guard canScrub, snapshot.state != .watching, let departure = parkedOffer,
              let model, let index = model.samples.firstIndex(where: { $0.departure == departure }) else { return content.capsule }
        let row = model.rows(at: index, now: snapshot.now, state: snapshot.state)
        return snapshot.state == .noFit ? "REVIEW \(row[0].value) · \(row[3].status)" : "WATCH \(row[0].value)"
    }
    private var capturedFooterDeparture: Date? {
        guard let frame = motionFrame, let index = frame.selectedIndex, let model,
              model.samples.indices.contains(index) else { return nil }
        let duration = reduceMotion ? PanelMotion.reducedTravel : PanelMotion.glide
        return frame.elapsed >= duration ? model.samples[index].departure : nil
    }
    private var capsuleDisabled: Bool {
        if !canScrub || snapshot.state == .watching { return content.capsuleDisabled }
        if let departure = parkedOffer, let model, let sample = model.samples.first(where: { $0.departure == departure }) {
            return !snapshot.canUseSample(sample)
        }
        return preview || content.capsuleDisabled
    }
    private var headerText: String {
        if content.state == .checking, snapshot.state != .checking {
            return "CHECKING \(content.expectedCount)/\(content.expectedCount)"
        }
        // Hovering or scrubbing reads as an offset from the suggestion, as in the approved design.
        if let index = motionFrame?.hoveredIndex ?? hoveredIndex, canScrub, !scrub.isDragging, let model,
           let offset = model.offset(forSampleAt: index) { return model.headerText(offset: offset, parked: true) }
        guard preview, canScrub, let model, let selectedIndex,
              let offset = model.offset(forSampleAt: selectedIndex) else { return content.panelHeaderRight }
        return model.headerText(offset: offset, parked: true)
    }
    private var revision: Revision { Revision(snapshot) }
    private struct Revision: Equatable {
        let now: Date, state: RulerModel.State, limits: WatchLimits, route: String
        let samples: [DepartureEstimate], progress: [DepartureEstimate], count: Int
        let checked: Date?, commitment: Date?, header: String, capsule: String, disabled: Bool
        let acceptable: Set<Date>?, circleDisabled: Bool
        init(_ s: RulerModel.PanelSnapshot) {
            now = s.now; state = s.state; limits = s.limits; route = s.routeTitle
            samples = s.model?.samples ?? []; progress = s.checkingSamples; count = s.receivedCount
            checked = s.model?.batch.checkedAt; commitment = s.committedDeparture
            header = s.headerRight; capsule = s.capsule; disabled = s.capsuleDisabled
            acceptable = s.acceptableDepartures; circleDisabled = s.circleDisabled
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            readingView
            footer
        }
        .frame(width: 360, height: PanelLayout.height)
        .background(Ink.base)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .circular))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .circular).strokeBorder(.white.opacity(0.09), lineWidth: 1).allowsHitTesting(false) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Window panel")
        .onAppear {
            motion.scene = RulerScene(snapshot: snapshot); previous = snapshot
            capsuleState.update(capsule, at: ProcessInfo.processInfo.systemUptime, opened: true)
            if acceptsInput { focus = .ruler; accessibilityFocus = true }
        }
        .onChange(of: revision) { _, _ in receiveSnapshot() }
        .onChange(of: capsule) { _, label in capsuleState.update(label, at: ProcessInfo.processInfo.systemUptime) }
        .onDisappear { previewReturn?.cancel(); settleTask?.cancel() }
        .onKeyPress(.tab) { keyboardFocus = true; return .ignored }
        .onKeyPress(.space) { keyboardFocus = true; return .ignored }
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in keyboardFocus = false })
        .onExitCommand { escape() }
        .onKeyPress(.return) {
            if focus == .gear || focus == .edit || focus == .circle || focus == .earlier { return .ignored }
            guard CapsuleState.returnMayActivate(capsule), !capsuleDisabled else { return .handled }
            activatePrimary(); return .handled
        }
    }

    private func receiveSnapshot() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let old = previous else { previous = snapshot; motion.scene = RulerScene(snapshot: snapshot); return }
        let cause = PanelChange.classify(previous: old, next: snapshot)
        announcements.receive(cause)
        let holdingLanding = landing.receive(cause)
        if !holdingLanding {
            rowsCause = cause
            if scrub.isPreviewing, let oldModel = old.scrubModel {
                oldRows = oldModel.rows(at: scrub.selectedIndex(in: oldModel), now: old.now, state: old.state,
                                    committedDeparture: old.committedDeparture, preparationAlreadyUnderway: old.preparationAlreadyUnderway)
            } else { oldRows = old.rows }
        }
        var nextScene = motion.scene ?? RulerScene(snapshot: old)
        nextScene.advance(to: now)
        if old.limits != snapshot.limits || old.routeTitle != snapshot.routeTitle {
            scrub = ScrubState(); footerDeparture = nil; hoveredIndex = nil
            nextScene = RulerScene(snapshot: snapshot)
        } else if scrub.isPreviewing || scrub.isDragging, let oldModel = old.scrubModel, let newModel = model {
            let departed = scrub.rebase(from: oldModel, to: newModel)
            if departed {
                nextScene.ruler.retarget(newModel.samples[scrub.selectedIndex(in: newModel)].departure.timeIntervalSinceReferenceDate / 60,
                                         at: now, response: PanelMotion.glide, reduced: reduceMotion)
            }
            if footerDeparture != nil { footerDeparture = newModel.samples[scrub.selectedIndex(in: newModel)].departure }
        }
        if cause == .commit {
            scrub = ScrubState(); footerDeparture = nil
        }
        if snapshot.state == .paused || snapshot.state == .stale || snapshot.state == .checking {
            if snapshot.committedDeparture != nil {
                scrub = ScrubState(); previewReturn?.cancel(); pendingFooter = false; parkHaptic = false
            } else { scrub.clearParkKeepingPosition() }
            footerDeparture = nil; hoveredIndex = nil
        }
        if snapshot.state == .noRoute {
            scrub = ScrubState(); footerDeparture = nil; previewReturn?.cancel()
        }
        nextScene.receive(snapshot, change: cause, at: now, previewing: scrub.isPreviewing || scrub.isDragging, reduced: reduceMotion)
        motion.scene = nextScene
        if cause == .batchSettled && scrub.isPreviewing {
            pendingFooter = true
            if !nextScene.ruler.isMoving { landFooter() }
        }
        if cause == .batchSettled && !holdingLanding {
            settleTask?.cancel()
            staged = old
            settleTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(PanelMotion.settleDelay))
                guard !Task.isCancelled else { return }
                landing.finish()
                staged = nil
                announce(cause, previous: old)
            }
        } else if holdingLanding {
            // A clock tick cannot cancel the pending landing or its announcement.
        } else { settleTask?.cancel(); staged = nil; announce(cause, previous: old) }
        previous = snapshot
    }

    private func announce(_ cause: PanelChange, previous old: RulerModel.PanelSnapshot) {
        guard acceptsInput else { return }
        let r = snapshot.rows
        guard r.count == 4 else { return }
        let text: String
        // With no wrap-up time set the row reads "—"; say nothing about it.
        let wrapUp = snapshot.limits.packing > 0 ? " Wrap up at \(r[1].value)." : ""
        switch cause {
        case .batchSettled, .resumed:
            if snapshot.state == .noFit {
                text = "No checked departure fits your limits. Review leaving at \(r[0].value) and arriving around \(r[3].value)."
            } else if old.checkingKeepsEvidence { text = "Checked again. Leave at \(r[0].value)." }
            else { text = "Suggested: leave \(r[0].value). \(r[2].value.replacingOccurrences(of: " min", with: " minutes")) driving, arrive around \(r[3].value)." }
        case .commit: text = "Watching. Leave at \(r[0].value).\(wrapUp)"
        case .delayLanded: text = "Departure moved to \(r[0].value).\(wrapUp)"
        case .phase:
            text = r[0].status == "LEAVE NOW" ? "Leave now." : r[0].status == "PASSED" ? "Departure time passed. Check again for a new time." : "Wrap up now. Leave at \(r[0].value)."
        case .paused: text = snapshot.headerRight.replacingOccurrences(of: " · ", with: ". ") + ". Times are unconfirmed."
        case .ended: text = snapshot.endAnnouncement ?? "Stopped watching."
        case .batchRefreshed where snapshot.state == .suggested && old.state == .watching:
            text = "Traffic changed. Suggested: leave \(r[0].value)."
        case .feedback where snapshot.feedbackLabel == "+5M DOESN'T FIT":
            text = "That departure does not fit. Your previous plan is unchanged."
        default: return
        }
        guard announcements.accepts(text) else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func escape() {
        if scrub.escapeReturnsHome(canScrub: canScrub) { send(.home) } else { action(.close) }
    }
    private func activatePrimary() {
        guard !scrub.isDragging, !pendingFooter, !capsuleDisabled, capsuleState.accepts(at: ProcessInfo.processInfo.systemUptime) else { return }
        if performCaptured(.primary) { return }
        if let departure = parkedOffer, snapshot.state != .watching { action(.useSample(departure)) }
        else { action(.primary) }
    }
    private func capturePrimary() {
        if let departure = parkedOffer, canScrub, snapshot.state != .watching { capture(.useSample(departure), target: .primary) }
        else { capture(.primary, target: .primary) }
    }
    private func capture(_ buttonAction: Action, target: CaptureTarget) {
        pressedSnapshot = snapshot
        capturedPrimary = (target, { [action] in action(buttonAction) })
    }
    private func performCaptured(_ target: CaptureTarget) -> Bool {
        guard let capturedPrimary, capturedPrimary.target == target else { return false }
        self.capturedPrimary = nil
        capturedPrimary.perform()
        return true
    }
    private func releaseCapturedAction() {
        Task { @MainActor in
            await Task.yield()
            pressedSnapshot = nil; capturedPrimary = nil
        }
    }
    private func send(_ event: ScrubState.Event) {
        if case .escape = event { escape(); return }
        if case .use = event {
            if CapsuleState.returnMayActivate(capsule) { activatePrimary() }; return
        }
        guard canScrub, let model else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var nextScene = motion.scene ?? RulerScene(snapshot: snapshot)
        nextScene.advance(to: now)
        oldRows = rows
        let before = scrub.selectedIndex(in: model)
        var input = event
        if case let .press(x, y, _) = event {
            previewReturn?.cancel(); pointerInput = true; parkHaptic = false; limitHaptic = false; hoveredIndex = nil
            let offset = (model.suggestion.departure.timeIntervalSinceReferenceDate / 60 - nextScene.ruler.position) * model.pointsPerMinute
            nextScene.ruler.jump(to: nextScene.ruler.position)
            input = .press(x: x, y: y, presentedOffset: offset)
        }
        if snapshot.state == .watching {
            switch event { case .release, .releaseProjected: input = .home; default: break }
        }
        if case let .releaseProjected(velocity) = event {
            nextScene.ruler.setVelocity(-velocity / model.pointsPerMinute)
        }
        let effect = scrub.send(input, model: model)
        let target = model.suggestion.departure.timeIntervalSinceReferenceDate / 60 - scrub.offset / model.pointsPerMinute
        switch effect {
        case .direct:
            rowsCause = .scrubStep; nextScene.ruler.jump(to: target)
            if pointerInput && before != scrub.selectedIndex(in: model) { haptic(.alignment) }
            let offsets = model.samples.indices.compactMap { model.offset(forSampleAt: $0) }
            if !limitHaptic, scrub.offset < offsets.min()! || scrub.offset > offsets.max()! {
                limitHaptic = true; if pointerInput { haptic(.levelChange) }
            }
        case .park:
            rowsCause = .park; pendingFooter = true
            nextScene.ruler.retarget(target, at: now, response: PanelMotion.glide, reduced: reduceMotion)
            parkHaptic = pointerInput
        case .home:
            rowsCause = .returnHome; pendingFooter = true; parkHaptic = false; previewReturn?.cancel()
            nextScene.ruler.retarget(target, at: now, response: PanelMotion.home, damping: 1, reduced: reduceMotion)
        default: break
        }
        motion.scene = nextScene
        if !nextScene.ruler.isMoving { landFooter() }
        if snapshot.state == .watching, effect == .park {
            previewReturn?.cancel()
            previewReturn = Task { @MainActor in
                try? await Task.sleep(for: .seconds(PanelMotion.previewHold))
                if !Task.isCancelled { send(.home) }
            }
        }
    }
    private func landFooter() {
        guard pendingFooter else { return }; pendingFooter = false
        if parkHaptic { haptic(.alignment); parkHaptic = false }
        if scrub.isPreviewing, snapshot.state != .watching, let model {
            footerDeparture = model.samples[scrub.selectedIndex(in: model)].departure
        } else { footerDeparture = nil }
    }
    private func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    private func mono(_ text: String, lit: Bool = false, intrinsic: Bool = true, truncation: Text.TruncationMode = .tail,
                      from old: String? = nil, duration: Double = PanelMotion.word, delay: Double = 0, animate: Bool = false, numeric: Bool = false, color: Color? = nil) -> some View {
        sampledText(text, from: old, duration: duration, delay: delay, height: 12, numeric: numeric, animate: animate).font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(0.4)
            .foregroundStyle(color ?? (lit ? Ink.text : labelInk)).lineLimit(1).truncationMode(truncation)
            .fixedSize(horizontal: intrinsic, vertical: false)
    }
    @ViewBuilder private func sampledText(_ text: String, from old: String?, duration: Double,
                                          delay: Double = 0, height: Double = 20, numeric: Bool = false,
                                          animate: Bool = true) -> some View {
        let travel = numeric && !reduceMotion && old?.contains(where: \.isNumber) != false && text.contains(where: \.isNumber)
        if let frame = motionFrame, let old, old != text {
            let p = PanelMotion.easeOut((frame.elapsed - delay) / duration)
            let opacity = PanelMotion.textOpacities(at: frame.elapsed - delay)
            let direction = numericValue(text) < numericValue(old) ? -1.0 : 1.0
            ZStack(alignment: .trailing) {
                Text(old).opacity(travel ? 1 - p : opacity.old).offset(y: travel ? -direction * p * height : 0)
                Text(text).opacity(travel ? p : opacity.new).offset(y: travel ? direction * (1 - p) * height : 0)
            }.frame(height: height).clipped()
        } else {
            AnimatedText(text: text, numeric: numeric && !reduceMotion, animate: animate)
        }
    }
    private func captureProgress(_ duration: Double, delay: Double = 0) -> Double {
        guard let frame = motionFrame else { return 1 }
        return PanelMotion.easeOut((frame.elapsed - delay) / duration)
    }
    private var captureDelay: Double { effectiveCause == .batchSettled ? PanelMotion.settleDelay : 0 }

    @ViewBuilder private var header: some View {
        if acceptsInput { interactiveHeader }
        else {
            headerContents.frame(height: 85).background(Ink.base)
                .overlay { if motionFrame?.focused == true { RoundedRectangle(cornerRadius: 16).stroke(Ink.orange, lineWidth: 2).padding(2) } }
        }
    }
    @ViewBuilder private var interactiveHeader: some View {
        let header = headerContents
            .frame(height: 85).background(Ink.base)
            .overlay { if acceptsInput { rulerInput } }
            .focusable().focusEffectDisabled().focused($focus, equals: .ruler)
            .onKeyPress(.leftArrow, phases: [.down, .repeat]) { key in keyboardStep(key, right: false) }
            .onKeyPress(.rightArrow, phases: [.down, .repeat]) { key in keyboardStep(key, right: true) }
            .overlay { if focus == .ruler && keyboardFocus || motionFrame?.focused == true { RoundedRectangle(cornerRadius: 16).stroke(Ink.orange, lineWidth: 2).padding(2).allowsHitTesting(false) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(content.routeTitle.isEmpty ? "Departure ruler" : "Departure ruler, \(content.routeTitle)")
            .accessibilityValue(rulerAccessibilityValue)
            .accessibilityHint(canScrub ? "Use the arrow keys to compare checked departures." : "")
            .accessibilityFocused($accessibilityFocus)
        if canScrub {
            header.accessibilityAdjustableAction { direction in
                pointerInput = false
                if direction == .increment { send(.step(1)) }; if direction == .decrement { send(.step(-1)) }
            }
        } else {
            header
        }
    }
    private func keyboardStep(_ key: KeyPress, right: Bool) -> KeyPress.Result {
        guard canScrub else { return .ignored }
        pointerInput = false; keyboardFocus = true
        send(key.modifiers.contains(.option) ? .edge(right) : .step(right ? 1 : -1))
        return .handled
    }
    private var rulerAccessibilityValue: String {
        if snapshot.state == .checking { return "Checking Apple Maps, \(snapshot.receivedCount) of \(snapshot.expectedCount) times checked." }
        if !canScrub { return snapshot.headerRight }
        return model.map { scrub.accessibilityValue(in: $0, now: snapshot.now, committed: snapshot.state == .watching) } ?? snapshot.headerRight
    }
    private var rulerInput: some View {
        RulerInput(send: send, pointer: { pointerInput = $0; keyboardFocus = !$0 }, hover: hoverBar)
            .accessibilityHidden(true)
    }
    private func hoverBar(_ x: Double?, _ y: Double?) {
        var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
        withTransaction(transaction) {
            guard canScrub, !scrub.isDragging, let model, let x, let y else { hoveredIndex = nil; return }
            let center = motion.scene?.ruler.position ?? RulerScene.center(snapshot).timeIntervalSinceReferenceDate / 60
            let offset = (model.suggestion.departure.timeIntervalSinceReferenceDate / 60 - center) * model.pointsPerMinute
            let bars: [RulerModel.SampleBar] = model.bars(offset: offset)
            hoveredIndex = bars.first { bar in
                let nearX = abs(bar.x - x) <= 6.0
                let nearY = y >= RulerBase.y - 8 - bar.height && y <= 85.0
                return nearX && nearY
            }?.index
        }
    }
    private var longRoute: [String] {
        let route = content.headerLeft
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
        let width = (route as NSString).size(withAttributes: [.font: font, .kern: 0.4]).width
        return width > 162 ? route.components(separatedBy: " → ") : []
    }
    private var headerContents: some View {
        ZStack(alignment: .top) {
            if let frame = motionFrame { rulerDrawing(frame.scene) }
            else { animatedRuler }
            driveLabel
            headerLabels
        }
        .help(canScrub ? "\(content.routeTitle)\nDrag to compare departures. Taller bars mean longer drives." : content.routeTitle)
    }
    /// Names the chosen bar's drive time so the ruler reads as drive times, not decoration.
    @ViewBuilder private var driveLabel: some View {
        if !preview, !scrub.isDragging, hoveredIndex == nil, showCursor, !content.isChecking || content.checkingKeepsEvidence, !content.bars.allSatisfy(\.dim),
           let bar = content.bars.min(by: { abs($0.x - 180) < abs($1.x - 180) }), abs(bar.x - 180) < 1,
           let model = content.scrubModel, model.samples.indices.contains(bar.index) {
            Text("\(model.samples[bar.index].displayDrivingMinutes) MIN")
                .font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(0.3)
                .foregroundStyle(bar.dim ? dimInk : Ink.text).fixedSize()
                .position(x: RulerBase.y - bar.height - 8 < 34 ? 206 : 180, y: max(RulerBase.y - bar.height - 8, RulerBase.y - bar.height + 6 - (RulerBase.y - bar.height - 8 < 34 ? 0 : 14)))
                .accessibilityHidden(true).allowsHitTesting(false)
        }
    }
    private var animatedRuler: some View {
        AnimatedRuler(snapshot: snapshot, motion: motion, contrast: contrast,
                           preview: preview, cause: effectiveCause, showCursor: showCursor, landed: landFooter)
    }
    private var headerLabels: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if longRoute.count == 2 {
                    mono(longRoute[0], intrinsic: false, truncation: .middle).frame(width: 162, height: 12, alignment: .leading)
                    mono("→ " + longRoute[1], intrinsic: false, truncation: .middle).frame(width: 162, height: 12, alignment: .leading)
                } else {
                    mono(content.headerLeft, intrinsic: false).frame(width: 162, height: 12, alignment: .leading)
                }
            }.clipped()
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                mono(headerText, lit: motionFrame?.hoveredIndex == nil && hoveredIndex == nil && (preview || content.headerLit), intrinsic: false,
                     from: effectiveCause == .scrubStep || effectiveCause == .park ? nil : motionFrame?.previous?.panelHeaderRight,
                     duration: PanelMotion.roll, delay: captureDelay, animate: headerAnimation != nil,
                     numeric: content.state == .checking,
                     color: headerNews && content.panelHeaderTone == .orange ? Ink.orange : headerNews && content.panelHeaderTone == .green ? Ink.text : nil)
                if headerNews && content.panelHeaderTone == .green {
                    Circle().fill(Ink.green).frame(width: 7, height: 7)
                } else if headerNews && content.panelHeaderTone == .orange && content.state == .watching && content.alertsOff {
                    Circle().strokeBorder(Ink.orange, lineWidth: 1.5).frame(width: 8, height: 8)
                }
            }
            .frame(width: 162, alignment: .trailing).clipped()
        }.frame(height: longRoute.count == 2 ? 24 : 12, alignment: .top).padding(.horizontal, 12).offset(y: 12)
    }
    /// The header shows the state's news, not a scrub offset or hover readout.
    private var headerNews: Bool { headerText == content.panelHeaderRight && content.feedbackLabel == nil }
    private var headerAnimation: Animation? {
        if effectiveCause == .scrubStep || effectiveCause == .park || hoveredIndex != nil || effectiveCause == .clockTick || effectiveCause == .opened { return nil }
        return content.state == .checking ? PanelMotion.rollAnimation(reduced: reduceMotion) : PanelMotion.uiAnimation
    }
    private func rulerDrawing(_ scene: RulerScene) -> some View {
        let returning = effectiveCause == .returnHome && scene.ruler.isMoving
        let committing = effectiveCause == .commit && scene.band.isMoving
        let showBand = snapshot.state != .noRoute && !(snapshot.state == .checking && !snapshot.checkingKeepsEvidence)
            && (snapshot.state != .watching || preview || returning || committing)
        return RulerDrawing(snapshot: snapshot, scene: scene, contrast: contrast,
                                 showBand: showBand, showCursor: showCursor).accessibilityHidden(true)
    }
    private var showCursor: Bool {
        snapshot.state != .noRoute && (!snapshot.isChecking || snapshot.checkingKeepsEvidence)
    }

    // MARK: Reading (direction A)
    private var reading: PanelReading {
        content.reading(previewIndex: preview && canScrub ? selectedIndex : nil)
    }
    private func ink(_ tone: PanelReading.Tone) -> Color {
        switch tone { case .plain: labelInk; case .lit: Ink.text; case .orange: Ink.orange; case .green: Ink.green }
    }
    /// Two departures, the chosen one lit: time, drive, arrival, and what it changes.
    private func compareRows(_ rows: [PanelReading.CompareRow]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rows, id: \.time) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.time).font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(0.4)
                        .foregroundStyle(row.lit ? Ink.text : labelInk).frame(width: 38, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(row.drive)
                        if !row.chip.isEmpty {
                            Text(row.chip).font(.system(size: 11, weight: row.chipTone == .green ? .semibold : .medium, design: .monospaced))
                                .tracking(0.3).foregroundStyle(row.chipTone == .green ? Ink.green : labelInk)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.arrive)
                }
                .font(.system(size: 15, weight: .regular)).tracking(-0.1).monospacedDigit()
                .foregroundStyle(row.lit ? Ink.text : dimInk).lineLimit(1).frame(height: 20)
            }
        }.frame(width: 336, alignment: .leading)
    }
    private var readingView: some View {
        let r = reading
        let animate = !preview && effectiveCause != .opened && effectiveCause != .clockTick
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 6) {
                mono(r.caption)
                Spacer(minLength: 0)
                mono(r.status, color: ink(r.statusTone))
                if r.statusDot { Circle().fill(r.statusTone == .green ? Ink.green : Ink.orange).frame(width: 7, height: 7) }
            }.frame(height: 12).offset(y: 15)
            sampledText(r.hero, from: nil, duration: PanelMotion.roll, delay: captureDelay, height: 56,
                        numeric: true, animate: animate)
                .font(.system(size: r.hero.contains("–") && r.hero.count > 6 ? 36 : 52, weight: .light)).monospacedDigit().tracking(r.hero.count > 6 ? -0.8 : -1.4)
                .foregroundStyle(r.heroDim ? dimInk : Ink.text)
                .frame(height: 56, alignment: .leading).offset(y: 37)
                .animation(preview ? nil : PanelMotion.dimAnimation, value: r.heroDim)
            if r.compare.isEmpty {
                (Text(r.lead).foregroundStyle(Color(hex: 0xF2F2F7).opacity(0.55))
                 + Text(r.value).foregroundStyle(r.valueTone == .orange ? Ink.orange : r.heroDim ? dimInk : Ink.text)
                 + Text(r.tail).foregroundStyle(Color(hex: 0xF2F2F7).opacity(0.55)))
                    .font(.system(size: 15, weight: .regular)).tracking(-0.1).monospacedDigit()
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 336, alignment: .leading).offset(y: 101)
            } else {
                compareRows(r.compare).offset(y: 100)
            }
            HStack(spacing: 6) {
                mono(r.subLeft)
                Spacer(minLength: 0)
                mono(r.subRight, color: ink(r.subRightTone))
            }.frame(height: 12).offset(y: PanelLayout.readingHeight - 27)
        }
        .padding(.horizontal, 12)
        .frame(width: 360, height: PanelLayout.readingHeight, alignment: .topLeading)
        .background(Ink.base)
        .overlay(alignment: .top) { hairline.frame(height: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(r.spoken)
    }

    private func panelRow(_ row: RulerModel.Row, index: Int) -> some View {
        let animateWords = !preview && [.phase, .paused, .commit, .batchSettled, .batchRefreshed, .ended, .resumed].contains(effectiveCause)
        return ZStack(alignment: .top) {
            HStack(spacing: 10) {
                mono(row.label)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    mono(row.status, lit: row.go || (row.glyph == .orange && row.status == "WRAP UP NOW") || row.glyph == .red,
                         from: animateWords ? capturedOldRows?[index].status : nil,
                         duration: PanelMotion.word, delay: captureDelay, animate: animateWords)
                    rowGlyph(row, index: index, animate: animateWords)
                }
            }.frame(height: 12).offset(y: 15)
            HStack(spacing: 10) {
                Text(row.name).font(.system(size: 15, weight: .regular)).foregroundStyle(row.nameDim ? dimInk : Ink.text)
                Spacer(minLength: 0)
                sampledText(row.value, from: capturedOldRows?[index].value ?? oldRows?[index].value,
                            duration: effectiveCause == .ended ? PanelMotion.ui : capturedOldRows?[index].value.contains("––") == true ? PanelMotion.placeholderFade : PanelMotion.roll,
                            delay: captureDelay, numeric: effectiveCause != .ended,
                            animate: effectiveCause != .opened && effectiveCause != .clockTick)
                    .font(.system(size: 15, weight: .medium)).monospacedDigit()
                    .foregroundStyle(row.valDim || row.dim ? dimInk : Ink.text)
                    .animation(preview ? nil : PanelMotion.dimAnimation, value: row.valDim || row.dim)
            }.tracking(-0.1).frame(height: 20).offset(y: 31)
        }
        .padding(.horizontal, 12).frame(height: 64, alignment: .top)
        .background {
            ZStack {
                row.anchor ? Ink.base : Ink.row
                Ink.green.opacity(capturedTint(row, index: index)).animation(preview ? nil : PanelMotion.washAnimation(incoming: row.go), value: row.go)
                if row.glyph == .orange && row.status == "WRAP UP NOW" { Ink.orange.opacity(0.07) }
            }
        }
        .overlay(alignment: .top) { hairline.frame(height: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .combine)
    }
    private func capturedTint(_ row: RulerModel.Row, index: Int) -> Double {
        guard let old = capturedOldRows?[index], old.go != row.go else { return row.go ? 0.09 : 0 }
        let p = captureProgress(row.go ? PanelMotion.washIn : PanelMotion.washOut)
        let eased = motionFrame.map { PanelMotion.easeInOut($0.elapsed / (row.go ? PanelMotion.washIn : PanelMotion.washOut)) } ?? p
        return 0.09 * (row.go ? eased : 1 - eased)
    }
    @ViewBuilder private func rowGlyph(_ row: RulerModel.Row, index: Int, animate: Bool) -> some View {
        if animate, motionFrame != nil, let old = capturedOldRows?[index].glyph, old != row.glyph {
            let p = captureProgress(reduceMotion ? PanelMotion.reducedFade : PanelMotion.pop, delay: captureDelay)
            ZStack {
                StatusGlyph(glyph: old).opacity(1 - captureProgress(PanelMotion.reducedFade, delay: captureDelay))
                StatusGlyph(glyph: row.glyph).opacity(p)
                    .scaleEffect(!reduceMotion && (row.glyph == .green || row.glyph == .orange) ? 0.6 + 0.4 * p : 1)
            }
        } else {
            AnimatedGlyph(glyph: row.glyph, animate: animate, reduced: reduceMotion,
                               pops: effectiveCause == .phase,
                               fade: effectiveCause == .batchSettled && oldRows?[index].value.contains("––") == true
                                    ? (reduceMotion ? PanelMotion.reducedFade : PanelMotion.placeholderFade) : PanelMotion.word)
        }
    }
    private func numericValue(_ text: String) -> Int { Int(text.filter(\.isNumber)) ?? 0 }

    private func time(_ date: Date) -> String {
        RulerModel.time(date, calendar: snapshot.calendar)
    }

    private var editButton: some View {
        Button { action(.editJourney) } label: {
            Image(systemName: "pencil").font(.system(size: 16, weight: .regular)).foregroundStyle(Color(hex: 0xD1D1D6))
                .frame(width: 36, height: 36).contentShape(Circle())
        }
        .buttonStyle(PanelButtonStyle())
        .accessibilityLabel("Edit journey")
        .focusEffectDisabled().focused($focus, equals: .edit)
        .overlay {
            if focus == .edit && keyboardFocus {
                Capsule().stroke(Ink.orange, lineWidth: 2).padding(-3).allowsHitTesting(false)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            circle("gearshape", label: "Journey and settings", hint: "Opens a menu", disabled: false, action: .settings, focus: .gear)
            if content.readyForToday || content.state != .noRoute { editButton }
            Spacer(minLength: 0)
            if let earlier = earlierOffer {
                earlierButton(earlier)
            } else if let symbol = circleSymbol, !((symbol == "plus" && content.circleDisabled) || (symbol == "scope" && !preview)) {
                circle(symbol, label: symbol == "scope" ? "Back to suggestion" : symbol == "plus" ? "Five more minutes" : "Check again",
                       disabled: symbol == "scope" ? !preview : content.circleDisabled,
                       action: symbol == "scope" ? .scope : symbol == "plus" ? .delay : .refresh, focus: .circle)
                    .transition(.opacity.animation(PanelMotion.uiAnimation))
            }
            Button(action: activatePrimary) {
                HStack(spacing: 8) {
                    if !capsuleDisabled && !content.capsuleGreen { Circle().fill(Ink.orange).frame(width: 6, height: 6) }
                    sampledText(content.panelCapsule(for: capsule), from: capturedOldCapsule.map(content.panelCapsule(for:)), duration: PanelMotion.ui, delay: captureDelay)
                        .font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(0.55)
                        .foregroundStyle(capsuleDisabled ? dimInk : Ink.text)
                }
                .frame(width: capsuleWidth, height: 36).contentShape(Capsule())
            }
            .buttonStyle(PanelButtonStyle(prominent: true, green: content.capsuleGreen, pressed: motionFrame?.pressed == true, greenFraction: capturedGreenFraction, hovered: motionFrame?.hoveredControl == "capsule", onPress: capturePrimary, onRelease: releaseCapturedAction))
            .animation(reduceMotion ? nil : PanelMotion.morphAnimation, value: capsule)
            .disabled(capsuleDisabled).focusEffectDisabled().focused($focus, equals: .capsule)
            .overlay { if focus == .capsule && keyboardFocus || motionFrame?.focusedControl == "capsule" { Capsule().stroke(Ink.orange, lineWidth: 2).padding(-3).allowsHitTesting(false) } }
        }
        .animation(reduceMotion ? nil : PanelMotion.morphAnimation, value: capsule)
        .animation(reduceMotion ? nil : PanelMotion.uiAnimation, value: circleSymbol)
        .padding(.horizontal, 12).frame(height: 60).background(Ink.base)
        .overlay(alignment: .top) { hairline.frame(height: 1).allowsHitTesting(false) }
    }
    /// The earliest departure that fits, offered beside the suggestion. One press parks the
    /// ruler on it so every row shows that tradeoff; the capsule then watches that time.
    private var earlierOffer: (index: Int, label: String)? {
        guard snapshot.state == .suggested, canScrub, !preview, footerDeparture == nil,
              motionFrame?.selectedIndex == nil, let model, let date = content.earlierDeparture,
              let index = model.samples.firstIndex(where: { $0.departure == date }) else { return nil }
        return (index, time(date))
    }
    private func earlierButton(_ offer: (index: Int, label: String)) -> some View {
        Button { pointerInput = false; send(.park(offer.index)) } label: {
            Text("EARLIER \(offer.label)").font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(0.55)
                .foregroundStyle(Color(hex: 0xD1D1D6)).padding(.horizontal, 12)
                .frame(height: 36).contentShape(Capsule())
        }
        .buttonStyle(PanelButtonStyle(hovered: motionFrame?.hoveredControl == "earlier"))
        .help("Compare leaving earlier, at \(offer.label)")
        .accessibilityLabel("Compare leaving earlier, at \(offer.label)")
        .focusEffectDisabled().focused($focus, equals: .earlier)
        .overlay {
            if focus == .earlier && keyboardFocus || motionFrame?.focusedControl == "earlier" {
                Capsule().stroke(Ink.orange, lineWidth: 2).padding(-3).allowsHitTesting(false)
            }
        }
        .transition(.opacity.animation(PanelMotion.uiAnimation))
    }
    private var capturedGreenFraction: Double? {
        guard let frame = motionFrame, let old = frame.previous else { return nil }
        guard old.capsuleGreen != content.capsuleGreen else { return content.capsuleGreen ? 1 : 0 }
        let p = PanelMotion.easeInOut(frame.elapsed / (content.capsuleGreen ? PanelMotion.washIn : PanelMotion.washOut))
        return content.capsuleGreen ? p : 1 - p
    }
    private var capsuleWidth: CGFloat {
        let width = measuredCapsule(capsule)
        guard !reduceMotion, let old = capturedOldCapsule else { return width }
        return measuredCapsule(old) + (width - measuredCapsule(old)) * captureProgress(PanelMotion.morph, delay: captureDelay)
    }
    private func measuredCapsule(_ key: String) -> CGFloat {
        let text = content.panelCapsule(for: key)
        let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        return ceil((text as NSString).size(withAttributes: [.font: font, .kern: 0.55]).width) + 32 + 14
    }
    private var circleSymbol: String? {
        if !canScrub || snapshot.state == .watching { return content.circleSymbol }
        return preview || footerDeparture != nil ? "scope" : content.circleSymbol
    }
    private func circle(_ symbol: String, label: String, hint: String? = nil, disabled: Bool, action buttonAction: Action, focus target: Focus) -> some View {
        Button { if buttonAction == .scope { send(.home) } else { action(buttonAction) } } label: {
            if symbol == "plus" {
                Text("5 MIN LATER").font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: 0xD1D1D6)).padding(.horizontal, 10)
                    .frame(height: 36).contentShape(Capsule())
            } else {
                circleIcon(symbol, focus: target).font(.system(size: 17, weight: .regular)).foregroundStyle(Color(hex: 0xD1D1D6))
                .contentTransition(.opacity).animation(PanelMotion.uiAnimation, value: symbol)
                    .frame(width: 36, height: 36).contentShape(Circle())
            }
        }
        .buttonStyle(PanelButtonStyle(hovered: motionFrame?.hoveredControl == (target == .gear ? "gear" : "circle"))).opacity(capturedCircleOpacity(disabled, focus: target))
        .animation(PanelMotion.uiAnimation, value: disabled).disabled(disabled).help(label).accessibilityLabel(label).accessibilityHint(hint ?? "")
        .focusEffectDisabled().focused($focus, equals: target)
        .overlay { if focus == target && keyboardFocus || motionFrame?.focusedControl == (target == .gear ? "gear" : "circle") { Capsule().stroke(Ink.orange, lineWidth: 2).padding(-3).allowsHitTesting(false) } }
    }
    private func capturedCircleOpacity(_ disabled: Bool, focus: Focus) -> Double {
        if focus == .gear { return 1 }
        let target = disabled ? 0.35 : 1.0
        guard let frame = motionFrame, let old = frame.previous else { return target }
        let start = old.circleSymbol == nil ? 0 : old.circleDisabled ? 0.35 : 1.0
        return start + (target - start) * captureProgress(PanelMotion.ui, delay: captureDelay)
    }
    @ViewBuilder private func circleIcon(_ symbol: String, focus: Focus) -> some View {
        if focus == .gear { Image(systemName: symbol) }
        else if let old = motionFrame?.previous?.circleSymbol, old != symbol {
            let p = captureProgress(PanelMotion.ui, delay: captureDelay)
            ZStack { Image(systemName: old).opacity(1 - p); Image(systemName: symbol).opacity(p) }
        } else { Image(systemName: symbol) }
    }

}

/// Ticks and bars stand on this line; time labels sit in the 14 pt below it.
enum RulerBase { static let y: Double = 71 }

private final class RulerDriver: ObservableObject {
    @Published var scene: RulerScene?
}

private struct AnimatedRuler: View {
    let snapshot: RulerModel.PanelSnapshot
    @ObservedObject var motion: RulerDriver
    let contrast: ColorSchemeContrast
    let preview: Bool
    let cause: PanelChange
    let showCursor: Bool
    let landed: () -> Void
    var body: some View {
        let scene = motion.scene ?? RulerScene(snapshot: snapshot)
        let returning = cause == .returnHome && scene.ruler.isMoving
        let committing = cause == .commit && scene.band.isMoving
        let showBand = snapshot.state != .noRoute && !(snapshot.state == .checking && !snapshot.checkingKeepsEvidence)
            && (snapshot.state != .watching || preview || returning || committing)
        TimelineView(.animation(paused: !scene.isMoving)) { timeline in
            RulerDrawing(snapshot: snapshot, scene: scene, contrast: contrast, showBand: showBand, showCursor: showCursor)
                .accessibilityHidden(true)
                .onChange(of: timeline.date) { _, _ in
                    let wasMoving = motion.scene?.ruler.isMoving == true
                    motion.scene?.advance(to: ProcessInfo.processInfo.systemUptime)
                    if wasMoving && motion.scene?.ruler.isMoving != true { landed() }
                }
        }
    }
}

/// Keep one text layer and transition mode through unrelated parent updates.
struct AnimatedText: View {
    let text: String
    let numeric: Bool
    let animate: Bool
    @PanelState private var displayed: String
    @PanelState private var opacity = 1.0
    @PanelState private var rolling = false
    @PanelState private var countsDown = false
    init(text: String, numeric: Bool, animate: Bool) {
        self.text = text; self.numeric = numeric; self.animate = animate
        _displayed = PanelState(initialValue: text)
    }
    var body: some View {
        Text(displayed).contentTransition(rolling ? .numericText(countsDown: countsDown) : .identity).opacity(opacity)
            .task(id: text) {
                guard displayed != text else {
                    var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
                    withTransaction(transaction) { opacity = 1 }
                    return
                }
                guard animate else {
                    var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
                    withTransaction(transaction) { displayed = text; opacity = 1; rolling = false }
                    return
                }
                rolling = numeric && displayed.contains(where: \.isNumber) && text.contains(where: \.isNumber)
                if rolling {
                    countsDown = (Int(text.filter(\.isNumber)) ?? 0) < (Int(displayed.filter(\.isNumber)) ?? 0)
                    withAnimation(PanelMotion.rollAnimation(reduced: false)) { displayed = text; opacity = 1 }
                } else {
                    withAnimation(.easeOut(duration: PanelMotion.textOut)) { opacity = 0 }
                    do { try await Task.sleep(for: .seconds(PanelMotion.textOut)) } catch { return }
                    var transaction = Transaction(animation: nil); transaction.disablesAnimations = true
                    withTransaction(transaction) { displayed = text }
                    withAnimation(.easeOut(duration: PanelMotion.textIn)) { opacity = 1 }
                }
            }
            .accessibilityLabel(text)
    }
}

private struct RulerDrawing: View {
    let snapshot: RulerModel.PanelSnapshot
    let scene: RulerScene
    let contrast: ColorSchemeContrast
    let showBand: Bool
    let showCursor: Bool
    private var pointsPerMinute: Double {
        let minutes = snapshot.limits.latest.timeIntervalSince(snapshot.limits.earliest) / 60
        return 6 / Double([1, 2, 5].first { minutes / Double($0) * 6 <= 300 } ?? 5)
    }
    var body: some View {
        let anchor = snapshot.limits.earliest.addingTimeInterval(snapshot.limits.latest.timeIntervalSince(snapshot.limits.earliest) / 2)
        let shift = (anchor.timeIntervalSinceReferenceDate / 60 - scene.ruler.position) * pointsPerMinute
        let edge = 180 + (scene.band.position - scene.ruler.position) * pointsPerMinute
        let span = min(180, edge), width = showBand ? abs(edge - 180) : 0
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Ink.orange.opacity(0.34)).frame(width: width, height: RulerBase.y - 40).offset(x: span, y: 40)
            ticks(anchor: anchor, orange: false).offset(x: shift - 200)
            ticks(anchor: anchor, orange: true).offset(x: shift - 200)
                .mask(alignment: .topLeading) { Rectangle().frame(width: width, height: 85).offset(x: span) }
            ForEach(scene.retiringBars) { bar in sampleBar(bar) }
            ForEach(scene.bars) { bar in sampleBar(bar) }
            if let nowX, showCursor {
                Rectangle().fill(Ink.text.opacity(0.55)).frame(width: 1, height: 29).offset(x: nowX - 0.5, y: RulerBase.y - 29)
            }
            if showCursor { Rectangle().fill(Ink.orange).frame(width: 2, height: 31).offset(x: 179) }
        }.frame(width: 360, height: 85, alignment: .topLeading).clipped()
        // Labels and ticks fade out at the edges instead of being cut mid-word.
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.045), .init(color: .black, location: 0.13),
                                     .init(color: .black, location: 0.87), .init(color: .clear, location: 0.955), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }
    private func sampleBar(_ bar: BarMotion) -> some View {
        Rectangle().fill(Ink.text.opacity(bar.opacity)).frame(width: 2, height: max(0, bar.height))
            .offset(x: 179 + (bar.departure.timeIntervalSinceReferenceDate / 60 - scene.ruler.position) * pointsPerMinute, y: RulerBase.y - max(0, bar.height))
    }
    /// Now, as a thin white tick, while it falls on the visible ruler.
    private var nowX: Double? {
        guard snapshot.state != .noRoute, snapshot.state != .stale, snapshot.state != .paused else { return nil }
        let x = 180 + (snapshot.now.timeIntervalSinceReferenceDate / 60 - scene.ruler.position) * pointsPerMinute
        return x > 14 && x < 346 && abs(x - 180) > 3 ? x : nil
    }
    private func ticks(anchor: Date, orange: Bool) -> some View {
        TickStrip(anchor: anchor, limits: snapshot.limits, calendar: snapshot.calendar,
                       allDim: snapshot.state == .noRoute, orange: orange, contrast: contrast, limitDates: [snapshot.limits.earliest, snapshot.limits.latest],
                       now: snapshot.state == .noRoute || snapshot.state == .stale || snapshot.state == .paused ? nil : snapshot.now).equatable()
    }
}

private struct TickStrip: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.anchor == rhs.anchor && lhs.limitDates == rhs.limitDates && lhs.calendar == rhs.calendar
            && lhs.allDim == rhs.allDim && lhs.orange == rhs.orange && lhs.contrast == rhs.contrast
            && lhs.nowMinute == rhs.nowMinute
    }
    let anchor: Date
    let limits: WatchLimits
    let calendar: Calendar
    let allDim: Bool
    let orange: Bool
    let contrast: ColorSchemeContrast
    let limitDates: [Date]
    var now: Date? = nil
    var nowMinute: Int? { now.map { Int($0.timeIntervalSinceReferenceDate / 60) } }
    var body: some View {
        Canvas { context, _ in
            let ticks = RulerModel.ticks(center: anchor, limits: limits, calendar: calendar, allDim: allDim, overscan: 200)
            let mono = Font.system(size: 9, weight: .medium, design: .monospaced)
            // Now sits where its tick would; the time labels step aside for its word.
            let nowX = now.flatMap { now -> Double? in
                guard let a = ticks.first, let b = ticks.dropFirst().first, b.date != a.date else { return nil }
                let perMinute = (b.x - a.x) / (b.date.timeIntervalSince(a.date) / 60)
                return a.x + now.timeIntervalSince(a.date) / 60 * perMinute
            }
            for tick in ticks {
                let ink = orange ? Ink.orange : contrast == .increased ? Color(hex: tick.isMajor ? 0xA1A1A7 : 0x85858B) : Color(hex: tick.isMajor ? 0x828288 : 0x68686E)
                let opacity = orange ? (tick.isMajor ? 1.0 : 0.7) : tick.dim ? 0.35 : 1
                let height = tick.isMajor ? 14.0 : 8.0
                context.fill(Path(CGRect(x: tick.x + 199.5, y: RulerBase.y - height, width: 1, height: height)), with: .color(ink.opacity(opacity)))
                if tick.isMajor, !orange, !allDim, nowX.map({ abs($0 - tick.x) >= 30 }) ?? true {
                    context.draw(Text(RulerModel.time(tick.date, calendar: calendar)).font(mono).tracking(0.3)
                                    .foregroundColor(Color(hex: 0x8E8E93).opacity(tick.dim ? 0.5 : 1)),
                                 at: CGPoint(x: tick.x + 200, y: RulerBase.y + 8), anchor: .center)
                }
            }
            if let nowX, !orange {
                context.draw(Text("NOW").font(mono).tracking(0.3).foregroundColor(Ink.text),
                             at: CGPoint(x: nowX + 200, y: RulerBase.y + 8), anchor: .center)
            }
        }.frame(width: 760, height: 85)
    }
}

private struct PanelButtonStyle: ButtonStyle {
    var prominent = false
    var green = false
    var pressed = false
    var greenFraction: Double?
    var hovered = false
    var light = false
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    @Environment(\.isEnabled) private var enabled
    @PanelState private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18)
        let normalRing = enabled && !green ? Color(hex: hover || hovered ? 0x85858B : 0x717178) : Ink.ring
        let fillOpacity = enabled ? (light ? (configuration.isPressed ? 0.78 : 1) :
            (configuration.isPressed || pressed ? 0.14 : prominent ? 0.055 : 0)) : 0
        let ring = normalRing.mix(with: Ink.green, by: greenFraction ?? (green ? 1 : 0))
        return configuration.label
            .background { shape.fill((green ? Ink.green : .white).opacity(fillOpacity))
                    .animation(configuration.isPressed ? nil : PanelMotion.hoverAnimation(incoming: false), value: configuration.isPressed) }
            .overlay { shape.strokeBorder(ring, lineWidth: 1)
                    .animation(PanelMotion.hoverAnimation(incoming: hover), value: hover)
                    .animation(PanelMotion.washAnimation(incoming: green), value: green) }
            .onHover { hover = enabled && $0 }
            .onChange(of: configuration.isPressed) { _, down in if down { onPress() } else { onRelease() } }
    }
}

private struct AnimatedGlyph: View {
    let glyph: RulerModel.Glyph
    let animate: Bool
    let reduced: Bool
    let pops: Bool
    let fade: Double
    private var animation: Animation {
        pops && (glyph == .green || glyph == .orange) ? PanelMotion.popAnimation(reduced: reduced) : .easeInOut(duration: fade)
    }
    @ViewBuilder var body: some View {
        if !animate { StatusGlyph(glyph: glyph) }
        else { ZStack {
            StatusGlyph(glyph: glyph)
                .id(String(describing: glyph))
                .transition(.asymmetric(
                    insertion: (!reduced && pops && (glyph == .green || glyph == .orange) ? AnyTransition.scale(scale: 0.6).combined(with: .opacity) : .opacity)
                        .animation(animation),
                    removal: .opacity.animation(.easeOut(duration: PanelMotion.reducedFade))))
        }.animation(animation, value: glyph) }
    }
}

private struct StatusGlyph: View {
    let glyph: RulerModel.Glyph
    private var size: CGSize {
        switch glyph {
        case .none: return .zero
        case .orange, .green, .red: return CGSize(width: 7, height: 7)
        case .ringO: return CGSize(width: 8, height: 8)
        case .hour: return CGSize(width: 9, height: 11)
        case .check, .checkDim, .warn: return CGSize(width: 10, height: 9)
        case .down: return CGSize(width: 9, height: 10)
        case .pause: return CGSize(width: 8, height: 9)
        case .dots: return CGSize(width: 13, height: 3)
        default: return CGSize(width: 9, height: 9)
        }
    }
    var body: some View {
        Canvas { context, _ in
            var path = Path()
            var color = Ink.label
            var width = 1.3
            func line(_ points: [CGPoint]) {
                guard let first = points.first else { return }
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            switch glyph {
            case .none: break
            case .orange, .green, .red:
                color = glyph == .orange ? Ink.orange : glyph == .green ? Ink.green : Color(hex: 0xFF453A)
                context.fill(Path(ellipseIn: CGRect(origin: .zero, size: size)), with: .color(color))
            case .ringO:
                color = Ink.orange
                path.addEllipse(in: CGRect(x: 0.8, y: 0.8, width: 6.4, height: 6.4))
            case .hour:
                width = 1.2
                line([CGPoint(x: 1, y: 0.8), CGPoint(x: 8, y: 0.8)])
                line([CGPoint(x: 1, y: 10.2), CGPoint(x: 8, y: 10.2)])
                path.move(to: CGPoint(x: 2, y: 0.8))
                path.addCurve(to: CGPoint(x: 7, y: 5.5), control1: CGPoint(x: 2, y: 3.8), control2: CGPoint(x: 7, y: 4))
                path.addCurve(to: CGPoint(x: 2, y: 10.2), control1: CGPoint(x: 7, y: 7), control2: CGPoint(x: 2, y: 7.2))
                path.move(to: CGPoint(x: 7, y: 0.8))
                path.addCurve(to: CGPoint(x: 2, y: 5.5), control1: CGPoint(x: 7, y: 3.8), control2: CGPoint(x: 2, y: 4))
                path.addCurve(to: CGPoint(x: 7, y: 10.2), control1: CGPoint(x: 2, y: 7), control2: CGPoint(x: 7, y: 7.2))
            case .check, .checkDim:
                width = 1.4
                if glyph == .checkDim { color = Color(hex: 0x5A5A60) }
                line([CGPoint(x: 1, y: 4.8), CGPoint(x: 3.8, y: 7.6), CGPoint(x: 9, y: 1.4)])
            case .cross:
                line([CGPoint(x: 1.2, y: 1.2), CGPoint(x: 7.8, y: 7.8)])
                line([CGPoint(x: 7.8, y: 1.2), CGPoint(x: 1.2, y: 7.8)])
            case .down:
                width = 1.4; color = Ink.green
                line([CGPoint(x: 4.5, y: 1), CGPoint(x: 4.5, y: 9)])
                line([CGPoint(x: 1.3, y: 5.8), CGPoint(x: 4.5, y: 9), CGPoint(x: 7.7, y: 5.8)])
            case .flat:
                width = 1.4
                line([CGPoint(x: 1, y: 4.5), CGPoint(x: 8, y: 4.5)])
            case .warn:
                width = 1.2; color = Color(hex: 0xFFD60A)
                line([CGPoint(x: 5, y: 0.9), CGPoint(x: 9.3, y: 8.3), CGPoint(x: 0.7, y: 8.3), CGPoint(x: 5, y: 0.9)])
                line([CGPoint(x: 5, y: 3.6), CGPoint(x: 5, y: 5.6)])
            case .pause:
                width = 1.6
                line([CGPoint(x: 2, y: 1), CGPoint(x: 2, y: 8)])
                line([CGPoint(x: 6, y: 1), CGPoint(x: 6, y: 8)])
            case .dots:
                for (index, opacity) in [1.0, 0.6, 0.3].enumerated() {
                    context.fill(Path(ellipseIn: CGRect(x: Double(index) * 5 + 0.2, y: 0.2, width: 2.6, height: 2.6)),
                                 with: .color(color.opacity(opacity)))
                }
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}
