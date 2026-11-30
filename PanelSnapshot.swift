import Foundation

public enum PanelChange: Equatable {
    case scrubStep, park, returnHome, batchSettled, batchRefreshed, phase
    case commit, delayLanded, paused, resumed, ended, clockTick, opened
    case checkingStarted, checkingProgress, feedback

    public static func classify(previous: RulerModel.PanelSnapshot?, next: RulerModel.PanelSnapshot) -> Self {
        guard let previous else { return .opened }
        if next.state == .noRoute && previous.state != .noRoute { return .ended }
        if next.state == .checking {
            return previous.state == .checking ? .checkingProgress : .checkingStarted
        }
        if next.state == .paused || next.state == .stale {
            if previous.state != next.state || previous.headerRight != next.headerRight { return .paused }
            return .clockTick
        }
        if previous.state == .checking { return .batchSettled }
        if previous.state == .paused || previous.state == .stale { return .resumed }
        if next.state == .watching && previous.state != .watching { return .commit }
        if next.committedDeparture != previous.committedDeparture && next.state == .watching { return .delayLanded }
        if next.state == .suggested && previous.state == .watching { return .batchRefreshed }
        if let feedback = next.feedbackLabel, feedback != previous.feedbackLabel { return .feedback }
        if next.state == .watching && next.phase != previous.phase { return .phase }
        if next.model?.batch.checkedAt != previous.model?.batch.checkedAt || next.model?.samples != previous.model?.samples {
            return .batchRefreshed
        }
        if next.headerRight != previous.headerRight && next.feedbackLabel != previous.feedbackLabel { return .feedback }
        return .clockTick
    }
}

extension RulerModel {
    /// Static presentation input; the controller supplies the actual commitment and freshness state.
    public struct PanelSnapshot {
        public let state: State
        public let limits: WatchLimits
        public let now: Date
        public let calendar: Calendar
        public let model: RulerModel?
        public let routeTitle: String
        public let committedDeparture: Date?
        public let expectedCount: Int
        public let receivedCount: Int
        public let isChecking: Bool
        public let checkingKeepsEvidence: Bool
        public let checkingSamples: [DepartureEstimate]
        public let newestBarProgress: Double
        public let readyForToday: Bool
        public let acceptableDepartures: Set<Date>?
        public let offerSession: UUID?
        public let primaryAvailable: Bool?
        public let delayAvailable: Bool?
        public let recheckAvailable: Bool
        public let preparationAlreadyUnderway: Bool
        public let pauseLabel: String?
        public let alertsOff: Bool
        public let alertStatus: String?
        /// A watch was just stopped; the capsule offers Undo for a few seconds.
        public let undoStopAvailable: Bool
        public let primaryIsRecheck: Bool
        public private(set) var feedbackLabel: String?
        public let endAnnouncement: String?
        public static let headerLeftBounds = 12.0...174.0
        public static let headerRightBounds = 186.0...348.0

        public init(state: State, limits: WatchLimits, now: Date, calendar: Calendar = .current,
                    model: RulerModel? = nil, routeTitle: String = "", committedDeparture: Date? = nil,
                    expectedCount: Int = 0, receivedCount: Int = 0, newestBarProgress: Double = 1,
                    isChecking: Bool = false, checkingKeepsEvidence: Bool = false,
                    checkingSamples: [DepartureEstimate] = [],
                    readyForToday: Bool = false, acceptableDepartures: Set<Date>? = nil, offerSession: UUID? = nil,
                    primaryAvailable: Bool? = nil, delayAvailable: Bool? = nil,
                    recheckAvailable: Bool = true, preparationAlreadyUnderway: Bool = false,
                    primaryIsRecheck: Bool = false, pauseLabel: String? = nil, feedbackLabel: String? = nil,
                    endAnnouncement: String? = nil, alertsOff: Bool = false, alertStatus: String? = nil,
                    undoStopAvailable: Bool = false) {
            self.undoStopAvailable = undoStopAvailable
            self.feedbackLabel = feedbackLabel
            self.endAnnouncement = endAnnouncement
            self.alertsOff = alertsOff
            self.alertStatus = alertStatus
            self.readyForToday = readyForToday; self.acceptableDepartures = acceptableDepartures
            self.offerSession = offerSession
            self.primaryAvailable = primaryAvailable; self.delayAvailable = delayAvailable
            self.recheckAvailable = recheckAvailable; self.preparationAlreadyUnderway = preparationAlreadyUnderway
            self.pauseLabel = pauseLabel; self.primaryIsRecheck = primaryIsRecheck
            self.state = state; self.limits = limits; self.now = now; self.calendar = calendar
            self.model = model; self.routeTitle = routeTitle; self.committedDeparture = committedDeparture
            self.expectedCount = max(0, expectedCount)
            self.receivedCount = max(0, min(receivedCount, max(checkingSamples.count, model?.samples.count ?? 0)))
            self.isChecking = isChecking || state == .checking
            self.checkingKeepsEvidence = checkingKeepsEvidence
            self.checkingSamples = checkingSamples
            self.newestBarProgress = min(1, max(0, newestBarProgress))
        }

        public func replacingFeedbackLabel(_ label: String?) -> Self {
            var copy = self
            copy.feedbackLabel = label
            return copy
        }

        private var selectedIndex: Int? {
            guard let model else { return nil }
            if let committedDeparture, state == .watching || state == .paused || state == .stale || checkingKeepsEvidence {
                return model.samples.firstIndex { $0.departure == committedDeparture } ?? model.suggestionIndex
            }
            return model.suggestionIndex
        }
        /// A watched commitment is the idle ruler's origin, including after choosing another sample.
        public var scrubModel: RulerModel? {
            guard let model, let selectedIndex else { return nil }
            guard selectedIndex != model.suggestionIndex else { return model }
            return RulerModel(batch: model.batch, limits: model.limits,
                suggestedDeparture: model.samples[selectedIndex].departure, calendar: calendar,
                comparisonBaseline: model.comparisonBaseline, originalArrivalLimits: model.originalArrivalLimits)
        }
        public func bars(reduceMotion: Bool) -> [SampleBar] {
            guard reduceMotion, state == .checking else { return bars }
            return PanelSnapshot(state: state, limits: limits, now: now, calendar: calendar, model: model,
                routeTitle: routeTitle, committedDeparture: committedDeparture, expectedCount: expectedCount,
                receivedCount: receivedCount, newestBarProgress: 1, isChecking: isChecking,
                checkingKeepsEvidence: checkingKeepsEvidence, checkingSamples: checkingSamples).bars
        }
        public var rows: [Row] {
            if state == .noRoute || state == .checking && !checkingKeepsEvidence {
                var rows = placeholderRows(state: state, limits: limits, calendar: calendar)
                if state == .noRoute && readyForToday {
                    rows[0].label = placeholderRows(state: .checking, limits: limits, calendar: calendar)[0].label
                } else if state == .noRoute {
                    rows[1] = Row(label: "WRAP-UP TIME", status: "", glyph: .none, name: "Wrap up", value: "—", valDim: true)
                    rows[3].label = "ARRIVE BY"
                } else {
                    rows[0].status = ""
                    rows[0].glyph = .none
                }
                return rows
            }
            guard let model, let selectedIndex else {
                var rows = placeholderRows(state: .noRoute, limits: limits, calendar: calendar)
                rows[0].label = "NO CHECKED DEPARTURE"
                rows[0].status = "UNCONFIRMED"; rows[0].glyph = .pause
                return rows
            }
            var rows = model.rows(at: selectedIndex, now: now, state: checkingKeepsEvidence ? .stale : state,
                                  committedDeparture: committedDeparture, preparationAlreadyUnderway: preparationAlreadyUnderway,
                                  alertsOff: alertsOff)
            if state == .watching && isChecking && feedbackLabel?.hasPrefix("CHECKING ") == true {
                rows[0].status = "CHECKING"; rows[0].glyph = .dots
            }
            return rows
        }
        fileprivate var phase: DepartureCuePhase? {
            guard state == .watching, let committedDeparture else { return nil }
            return DepartureCuePhase.resolve(now: now, departure: committedDeparture, packing: limits.packing, preparationAlreadyUnderway: preparationAlreadyUnderway)
        }
        public var headerLeft: String { state == .noRoute && !readyForToday ? "NO ROUTE YET" : routeTitle.uppercased() }
        public var headerRight: String {
            if state == .noRoute && undoStopAvailable { return "WATCH STOPPED" }
            if let feedbackLabel { return feedbackLabel }
            switch state {
            case .noRoute: return readyForToday ? "READY FOR TODAY" : "SETUP"
            case .checking: return "CHECKING \(receivedCount)/\(expectedCount)"
            case .suggested: return "SUGGESTED · NOT WATCHING"
            case .watching:
                return phase == .missed ? "CHECK PLAN" : alertsOff ? "WATCHING · ALERTS OFF" : "WATCHING"
            case .paused: return pauseLabel ?? "PAUSED"
            case .stale: return "CHECK EXPIRED"
            case .noFit: return "NO DEPARTURE FITS"
            }
        }
        /// The Drive row's minutes: the same sample the rows show. Nil before any check.
        private var driveMinutes: Int? {
            guard let model, let selectedIndex, model.samples.indices.contains(selectedIndex) else { return nil }
            return model.samples[selectedIndex].displayDrivingMinutes
        }
        public var headerLit: Bool { feedbackLabel != nil || state == .watching && phase != .missed }
        public var menuTitle: String {
            switch state {
            case .noRoute: return ""
            case .checking: return " Checking"
            case .suggested, .noFit: return " Check plan"
            case .paused, .stale: return " Paused"
            case .watching:
                switch phase {
                case .waiting:
                    // The leave time alone next to the icon. macOS hides a crowded menu bar's
                    // item whole when it is too wide, so the drive minutes stay in the panel's
                    // Drive row and the spoken label below.
                    guard let leave = rows.first?.value, !leave.isEmpty else { return "" }
                    return " \(leave)"
                case .wrappingUp: return " Wrap up"
                case .leaveNow: return " Leave now"
                case .missed: return " Check plan"
                case nil: return ""
                }
            }
        }
        /// What VoiceOver says for the menu bar title: "leave at 17:30, 31 minute drive", never
        /// "· 31m", which reads as metres. Empty when there is no title.
        public var menuSpokenTitle: String {
            guard state == .watching, phase == .waiting else { return menuTitle.trimmingCharacters(in: .whitespaces).lowercased() }
            let leave = "leave at \(rows.first?.value ?? "")"
            return driveMinutes.map { "\(leave), \($0) minute drive" } ?? leave
        }
        /// The primary action is "I'm leaving". Callers act on this, never on the display string.
        public var capsuleLeaves: Bool { !primaryIsRecheck && state == .watching && phase != .missed }
        public var capsule: String {
            if primaryIsRecheck { return "CHECK AGAIN" }
            switch state {
            case .noRoute:
                if undoStopAvailable { return "UNDO" }
                if readyForToday && feedbackLabel == "EDIT JOURNEY TIMES" { return "EDIT TIMES" }
                return readyForToday ? "CHECK TIMES" : "SET ROUTE"
            case .checking: return "CHECKING"
            case .suggested: return "WATCH \(rows.first?.value ?? "")"
            case .watching: return capsuleLeaves ? "I’M LEAVING" : "CHECK AGAIN"
            case .paused, .stale: return "CHECK AGAIN"
            case .noFit:
                guard model != nil else { return "CHECK AGAIN" }
                return "REVIEW \(rows.first?.value ?? "") · \(rows.last?.status ?? "")"
            }
        }
        public func canUseSample(_ sample: DepartureEstimate, previewedIn frozen: PanelSnapshot? = nil) -> Bool {
            guard state == .suggested || state == .noFit else { return false }
            guard !isChecking, model?.samples.contains(sample) == true else { return false }
            if let frozen {
                guard frozen.canUseSample(sample), frozen.limits == limits,
                      frozen.offerSession == offerSession,
                      frozen.model?.batch.routeID == model?.batch.routeID,
                      frozen.model?.batch.checkedAt == model?.batch.checkedAt else { return false }
            }
            return acceptableDepartures?.contains(sample.departure) ?? limits.fits(sample)
        }
        public var earlierDeparture: Date? {
            guard state == .suggested, let model else { return nil }
            return model.samples.filter { $0.departure < model.suggestion.departure && canUseSample($0) }
                .map(\.departure).min()
        }
        public var comparedDepartures: (earlier: DepartureEstimate, later: DepartureEstimate)? {
            guard let model, let date = earlierDeparture,
                  let earlier = model.samples.first(where: { $0.departure == date }),
                  canUseSample(model.suggestion) else { return nil }
            return (earlier, model.suggestion)
        }
        /// The panel and widget lead with the policy's suggestion: meaningfully less driving
        /// inside the person's own limits. The earlier option stays one press away in the panel.
        public var preferredDeparture: DepartureEstimate? { model?.suggestion }
        public var capsuleDisabled: Bool { primaryAvailable.map { !$0 } ?? (state == .checking) }
        public var capsuleGreen: Bool { rows.first?.go == true }
        public var circleSymbol: String? {
            switch state {
            case .suggested: return "scope"
            case .watching: return phase == .missed ? nil : "plus"
            default: return nil
            }
        }
        public var circleDisabled: Bool {
            if state == .suggested { return true }
            if circleSymbol == "arrow.clockwise" { return !recheckAvailable }
            if circleSymbol == "plus", let delayAvailable { return !delayAvailable }
            guard circleSymbol == "plus", let committedDeparture else { return false }
            return phase == .leaveNow || committedDeparture.addingTimeInterval(300) > limits.latest
        }
        public var ticks: [Tick] {
            if state == .noRoute {
                return RulerModel.ticks(center: now, limits: limits, calendar: calendar, allDim: true)
            }
            if state == .checking && !checkingKeepsEvidence {
                let midpoint = limits.earliest.addingTimeInterval(limits.latest.timeIntervalSince(limits.earliest) / 2)
                return RulerModel.ticks(center: midpoint, limits: limits, calendar: calendar)
            }
            guard let model, let selectedIndex else { return [] }
            return RulerModel.ticks(center: model.samples[selectedIndex].departure, limits: limits, calendar: calendar)
        }
        public var bars: [SampleBar] {
            guard state != .noRoute, let model, let selectedIndex else { return [] }
            let midpoint = limits.earliest.addingTimeInterval(limits.latest.timeIntervalSince(limits.earliest) / 2)
            let center = state == .checking && !checkingKeepsEvidence ? midpoint : model.samples[selectedIndex].departure
            let offset = 180 - model.x(for: center)
            let bars = model.bars(offset: offset, state: checkingKeepsEvidence ? .stale : state, now: now, committedDeparture: committedDeparture)
            guard state == .checking else { return bars }
            let markers = checkingSamples.isEmpty ? Array(model.samples.prefix(receivedCount)) : checkingSamples
            let arrived = Set(markers.map(\.departure))
            let oldBars = checkingKeepsEvidence ? bars.filter { !arrived.contains(model.samples[$0.index].departure) } : []
            return oldBars + markers.enumerated().map { index, sample in
                let growing = index == receivedCount - 1
                return SampleBar(index: model.samples.firstIndex(of: sample) ?? model.samples.count + index,
                                 x: model.x(for: sample.departure, offset: offset),
                                 height: 20 * (growing ? newestBarProgress : 1), opacity: 0.6)
            }
        }
    }
}

// MARK: - Panel reading: one answer (leave time), one sentence, two facts

/// What the panel says under the ruler: one large leave time, one line on what it gets
/// you, and two quiet facts. Built from the same sample the rows describe, so scrubbing
/// the ruler moves the reading with it. Copy is plain words a commuter would say.
public struct PanelReading: Equatable {
    public enum Tone: Equatable { case plain, lit, orange, green }
    public var caption: String
    public var status: String
    public var statusTone: Tone = .plain
    public var statusDot = false
    public var hero: String
    public var heroDim = false
    public var lead: String
    public var value: String = ""
    public var valueTone: Tone = .lit
    public var tail: String = ""
    public var subLeft: String
    public var subRight: String
    public var subRightTone: Tone = .plain
    /// Two departures side by side (the chosen one lit), so the trade reads at a glance.
    /// Empty when the plain sentence says it better.
    public var compare: [CompareRow] = []
    public struct CompareRow: Equatable {
        public var time: String, drive: String, arrive: String, chip: String
        public var chipTone: Tone = .plain
        public var lit = false
        public var spokenChip: String = ""
    }
    public var spoken: String {
        guard !compare.isEmpty else { return [caption, hero, lead + value + tail].filter { !$0.isEmpty }.joined(separator: ". ") }
        let rows = compare.map { row in
            ["Leaving at \(row.time)", row.drive, row.arrive, row.spokenChip].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return ([caption, hero] + rows).filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

extension RulerModel.PanelSnapshot {
    private func clock(_ date: Date) -> String { RulerModel.time(date, calendar: calendar) }
    private func minutes(_ seconds: TimeInterval) -> Int { Int((seconds / 60).rounded()) }

    /// The reading for the committed or suggested sample, or a scrubbed preview `index`.
    public func reading(previewIndex: Int? = nil) -> PanelReading {
        let window = "\(clock(limits.earliest))–\(clock(limits.latest))"
        let byLine = "BY \(clock(limits.homeBy))"
        if state == .noRoute && undoStopAvailable {
            return PanelReading(caption: "LEAVE BETWEEN", status: "", hero: window, heroDim: true,
                                lead: "Reminders stopped for today. Undo to bring them back.", subLeft: "", subRight: "")
        }
        if state == .noRoute {
            if readyForToday {
                let passed = feedbackLabel == "EDIT JOURNEY TIMES"
                return PanelReading(caption: "LEAVE BETWEEN", status: "", hero: window, heroDim: passed,
                                    lead: passed ? "These times have passed today. Edit them to check again." : "Check drive times to see when to leave.", subLeft: wrapFact, subRight: "ARRIVE \(byLine)")
            }
            return PanelReading(caption: "", status: "", hero: "—", heroDim: true,
                                lead: "Set your route to begin.", subLeft: "", subRight: "")
        }
        if state == .checking && !checkingKeepsEvidence || model == nil {
            return PanelReading(caption: "LEAVE", status: "", hero: "––:––", heroDim: true,
                                lead: isChecking ? "Asking Apple Maps about \(window)." : "No drive times yet.",
                                subLeft: wrapFact, subRight: "ARRIVE \(byLine)")
        }
        guard let model = scrubModel ?? model else { return PanelReading(caption: "", status: "", hero: "", lead: "", subLeft: "", subRight: "") }
        let index = previewIndex ?? model.suggestionIndex
        guard model.samples.indices.contains(index) else { return PanelReading(caption: "", status: "", hero: "", lead: "", subLeft: "", subRight: "") }
        let sample = model.samples[index]
        let arrivalLimits = model.originalArrivalLimits ?? limits
        let spare = arrivalLimits.homeBy.timeIntervalSince(sample.arrival)
        let home = clock(sample.displayArrival)
        let baseline = model.comparisonBaseline ?? model.samples.filter(limits.fits).min { $0.departure < $1.departure }
            ?? model.samples.min { $0.departure < $1.departure }!
        let saved = minutes(baseline.driving - sample.driving)
        let effect = saved >= 8 ? ". \(saved) min less in the car." : saved <= -8 ? ". \(-saved) min more in the car." : "."
        let drive = "\(sample.displayDrivingMinutes) MIN DRIVE"
        let wrap = sample.departure.addingTimeInterval(-limits.packing)
        let spareText = spare >= 0 ? "\(minutes(spare)) MIN SPARE · \(byLine)" : "\(Int(ceil(-spare / 60))) MIN LATE · \(byLine)"
        let wait = sample.departure.timeIntervalSince(now)
        let inText = "IN \(Int(ceil(wait / 60))) MIN"
        let previewing = previewIndex != nil && previewIndex != model.suggestionIndex
        var r = PanelReading(caption: "LEAVE", status: wait > 0 ? inText : wait > -60 ? "NOW" : "PASSED",
                             hero: clock(sample.departure), lead: "Arrive ", value: home, tail: effect,
                             subLeft: limits.packing > 0 ? "WRAP UP \(clock(wrap))" : drive,
                             subRight: spareText, subRightTone: spare >= 0 ? .plain : .orange)
        if wait <= -60 { r.heroDim = true }
        if spare < 0 { r.valueTone = .orange; r.tail = ", \(Int(ceil(-spare / 60))) min late." }
        if previewing && !limits.fits(sample) { r.heroDim = true }

        // Rows only where the person is still choosing or waiting, and the time fits.
        var compares = state == .suggested || state == .watching && previewing
        switch state {
        case .noFit where !previewing:
            r.caption = "LEAVE · EARLIEST"; r.status = ""
            r.subLeft = drive; r.subRight = "NOTHING EARLIER"; r.subRightTone = .plain
        case .paused, .stale:
            r.heroDim = true; r.status = ""; r.valueTone = .plain
            r.tail = ", as of \(clock(model.batch.checkedAt))."
        case .checking where checkingKeepsEvidence:
            r.heroDim = true; r.status = "CHECKING"; r.valueTone = .plain
            r.tail = ", as of \(clock(model.batch.checkedAt))."
        case .watching where !previewing && sample.departure == committedDeparture:
            switch DepartureCuePhase.resolve(now: now, departure: sample.departure, packing: limits.packing,
                                             preparationAlreadyUnderway: preparationAlreadyUnderway) {
            case .waiting: compares = true
            case .wrappingUp:
                r.status = "WRAP UP NOW"; r.statusTone = .orange; r.statusDot = true
                r.lead = wait > 0 ? "\(inText.capitalized.replacingOccurrences(of: "Min", with: "min")). Arrive " : "Arrive "
                r.tail = spare >= 0 ? "." : r.tail
                r.subLeft = drive
            case .leaveNow:
                r.status = "NOW"; r.statusTone = .orange; r.statusDot = true; r.hero = "Now"
                r.tail = spare >= 0 ? "." : r.tail
                r.subLeft = drive
            case .missed:
                r.status = ""; r.heroDim = true; r.valueTone = .plain
                r.lead = "Check again for a new time."; r.value = ""; r.tail = ""
                r.subLeft = "CHECKED \(clock(model.batch.checkedAt))"; r.subRight = ""
            }
        default:
            break
        }
        if state == .suggested, !previewing, wait <= 0, wait > -60 {
            r.hero = "Now"; r.statusTone = .orange; r.statusDot = true
            r.subLeft = limits.packing > 0 ? "NO TIME TO WRAP UP" : drive
            compares = false
        }
        if compares, spare >= 0, limits.fits(sample) {
            r.compare = compareRows(sample: sample, baseline: baseline, model: model)
        }
        return r
    }

    /// The chosen departure next to the one it is weighed against: the earliest that fits,
    /// or, when the chosen one is that earliest, the shortest other drive that fits.
    private func compareRows(sample: DepartureEstimate, baseline: DepartureEstimate, model: RulerModel) -> [PanelReading.CompareRow] {
        func row(_ s: DepartureEstimate, lit: Bool) -> PanelReading.CompareRow {
            PanelReading.CompareRow(time: clock(s.departure), drive: "\(s.displayDrivingMinutes) min drive",
                                    arrive: "arrive \(clock(s.displayArrival))", chip: "", lit: lit)
        }
        // Only departures far enough apart to be a real choice (5 min or more).
        let apart = { (s: DepartureEstimate) in abs(s.departure.timeIntervalSince(sample.departure)) >= 300 }
        let other: DepartureEstimate
        if sample.departure != baseline.departure, apart(baseline) {
            other = baseline
        } else {
            let rest = model.samples.filter { apart($0) && limits.fits($0) && $0.departure >= baseline.departure }
            guard let best = rest.min(by: { $0.driving == $1.driving ? $0.departure < $1.departure : $0.driving < $1.driving }) else { return [] }
            other = best
        }
        var chosen = row(sample, lit: true), compared = row(other, lit: false)
        // One rule: the chosen row carries its drive against the other's; green when shorter.
        let diff = sample.displayDrivingMinutes - other.displayDrivingMinutes
        compared.chip = ""
        if diff < 0 {
            chosen.chip = "\u{2212}\(-diff) MIN"; chosen.chipTone = .green
            chosen.spokenChip = "\(-diff) min less in the car than at \(clock(other.departure))"
        } else if diff > 0 {
            chosen.chip = "+\(diff) MIN"
            chosen.spokenChip = "\(diff) min more in the car than at \(clock(other.departure))"
        } else {
            chosen.chip = "SAME"; chosen.spokenChip = "the same drive as at \(clock(other.departure))"
        }
        return other.departure < sample.departure ? [compared, chosen] : [chosen, compared]
    }

    private var wrapFact: String { limits.packing > 0 ? "\(Int(ceil(limits.packing / 60))) MIN TO WRAP UP" : "" }

    /// The header's right caption in plain words. News only.
    public var panelHeaderRight: String {
        if state == .noRoute && undoStopAvailable { return "STOPPED" }
        if let feedbackLabel {
            switch feedbackLabel {
            case "+5M DOESN'T FIT": return "5 MIN LATER DOESN'T FIT"
            case "EDIT JOURNEY TIMES": return "PASSED TODAY"
            default: return feedbackLabel
            }
        }
        switch state {
        case .noRoute: return readyForToday ? "READY FOR TODAY" : "SETUP"
        case .checking: return "CHECKING \(receivedCount)/\(expectedCount)"
        case .suggested: return model.map { "CHECKED \(clock($0.batch.checkedAt))" } ?? ""
        case .watching:
            if alertsOff { return "ALERTS OFF" }
            return phase == .missed ? "TIME PASSED" : "REMINDING YOU"
        case .paused: return pauseLabel.map { $0.replacingOccurrences(of: "PAUSED · ", with: "") } ?? "PAUSED"
        case .stale: return model.map { "CHECKED \(clock($0.batch.checkedAt))" } ?? "CHECK AGAIN"
        case .noFit: return "LATE FOR \(clock(limits.homeBy))"
        }
    }
    public enum HeaderTone: Equatable { case plain, lit, orange, green }
    public var panelHeaderTone: HeaderTone {
        if feedbackLabel != nil { return .lit }
        switch state {
        case .watching: return alertsOff || phase == .missed ? .orange : .green
        case .noFit: return .orange
        default: return .plain
        }
    }

    /// The capsule's words. Logic keys off `capsule`; this is display only.
    public func panelCapsule(for capsule: String) -> String {
        if capsule.hasPrefix("WATCH ") { return "REMIND ME" }
        if capsule.hasPrefix("REVIEW ") { return model.map { "REVIEW \(clock($0.suggestion.displayArrival)) ARRIVAL" } ?? "REVIEW" }
        switch capsule {
        case "CHECK TIMES": return "CHECK DRIVE TIMES"
        case "COMPARING": return "COMPARING"
        default: return capsule
        }
    }
}

/// The panel's fixed frame: ruler header, the reading, the footer.
public enum PanelLayout {
    public static let header: Double = 85, readingHeight: Double = 192, footer: Double = 60
    public static let height: Double = header + readingHeight + footer
}
