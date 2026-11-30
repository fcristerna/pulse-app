import Foundation

public enum TrainingKind: String, Codable, CaseIterable, Sendable { case strength, hybrid, walk }
public enum StrengthSequence: String, Codable, CaseIterable, Sendable {
    case push, pull, legs
    public var next: Self {
        switch self {
        case .push: .pull;
        case .pull: .legs;
        case .legs: .push
        }
    }
}
public enum PlannerAgendaState: String, Codable, Sendable { case fresh, stale }
public enum TrainingPlannerMethod: String, Codable, CaseIterable, Sendable {
    case keep, greedy, bounded = "candidate", adaptive
}
public enum PlannerStatus: String, Codable, Sendable {
    case full, partial, infeasible
    case needsRefresh = "needs_refresh", needsClarification = "needs_clarification", searchLimited =
        "search_limited"
}
public struct PlannerAvailabilityWindow: Codable, Equatable, Sendable {
    public let id: String
    public let day: String
    public let start: String
    public let end: String
    public let kinds: [TrainingKind]
    public init(id: String, day: String, start: String, end: String, kinds: [TrainingKind]) {
        self.id = id; self.day = day; self.start = start; self.end = end; self.kinds = kinds
    }
}
public struct PlannerCommitment: Codable, Equatable, Sendable {
    public let id: String
    public let start: String
    public let end: String
    /// Both present for already-known accepted instants; neither for source local clock input.
    public let startUTC: String?
    public let endUTC: String?
    public init(
        id: String, start: String, end: String, startUTC: String? = nil, endUTC: String? = nil
    ) {
        self.id = id; self.start = start; self.end = end; self.startUTC = startUTC;
        self.endUTC = endUTC
    }
    enum CodingKeys: String, CodingKey {
        case id, start, end; case startUTC = "start_utc", endUTC = "end_utc"
    }
}
public struct PlannerRequest: Codable, Equatable, Sendable {
    public let id: String
    public let kind: TrainingKind
    public let minutes: Int
    public let requiredStart: String?
    public let requiredWindowID: String?
    public init(
        id: String, kind: TrainingKind, minutes: Int, requiredStart: String? = nil,
        requiredWindowID: String? = nil
    ) {
        self.id = id; self.kind = kind; self.minutes = minutes
        self.requiredStart = requiredStart; self.requiredWindowID = requiredWindowID
    }
    enum CodingKeys: String, CodingKey {
        case id, kind, minutes
        case requiredStart = "required_start", requiredWindowID = "required_window_id"
    }
}
public struct TrainingPlannerInput: Codable, Equatable, Sendable {
    public let timeZone: String
    public let asOf: String
    public let weekStart: String
    public let agendaState: PlannerAgendaState
    public let windows: [PlannerAvailabilityWindow]
    public let fixed: [PlannerCommitment]
    public let requests: [PlannerRequest]
    public let prior: [String: String]
    public let strengthNext: StrengthSequence
    public let latestStrengthStart: String
    public init(
        timeZone: String, asOf: String, weekStart: String, agendaState: PlannerAgendaState = .fresh,
        windows: [PlannerAvailabilityWindow], fixed: [PlannerCommitment] = [],
        requests: [PlannerRequest],
        prior: [String: String] = [:], strengthNext: StrengthSequence = .push,
        latestStrengthStart: String = "16:00"
    ) {
        self.timeZone = timeZone; self.asOf = asOf; self.weekStart = weekStart;
        self.agendaState = agendaState
        self.windows = windows; self.fixed = fixed; self.requests = requests; self.prior = prior
        self.strengthNext = strengthNext; self.latestStrengthStart = latestStrengthStart
    }
    enum CodingKeys: String, CodingKey {
        case windows, fixed, requests, prior
        case timeZone = "time_zone", asOf = "as_of", weekStart = "week_start", agendaState =
            "agenda_state"
        case strengthNext = "strength_next", latestStrengthStart = "latest_strength_start"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            timeZone: try c.decode(String.self, forKey: .timeZone),
            asOf: try c.decode(String.self, forKey: .asOf),
            weekStart: try c.decode(String.self, forKey: .weekStart),
            agendaState: try c.decodeIfPresent(PlannerAgendaState.self, forKey: .agendaState)
                ?? .fresh,
            windows: try c.decodeIfPresent([PlannerAvailabilityWindow].self, forKey: .windows)
                ?? [],
            fixed: try c.decodeIfPresent([PlannerCommitment].self, forKey: .fixed) ?? [],
            requests: try c.decodeIfPresent([PlannerRequest].self, forKey: .requests) ?? [],
            prior: try c.decodeIfPresent([String: String].self, forKey: .prior) ?? [:],
            strengthNext: try c.decodeIfPresent(StrengthSequence.self, forKey: .strengthNext)
                ?? .push,
            latestStrengthStart: try c.decodeIfPresent(String.self, forKey: .latestStrengthStart)
                ?? "16:00")
    }
}
public struct PlannerPlacement: Codable, Equatable, Sendable {
    public let requestID: String
    public let kind: TrainingKind
    public let localStart: String
    public let localEnd: String
    public let startUTC: String
    public let endUTC: String
    public let windowID: String
    public let strengthLabel: StrengthSequence?
}
public struct TrainingPlannerResult: Codable, Equatable, Sendable {
    public let status: PlannerStatus
    public let assignments: [String: String]
    public let placements: [PlannerPlacement]
    public let strengthLabels: [String: StrengthSequence]
    public let retainedFixed: [String]
    public let explanations: [String: [String]]
    public let exploredNodes: Int
    public let searchLimited: Bool
    public let method: TrainingPlannerMethod
    public let strategy: TrainingPlannerMethod
    public let searched: Bool
    public let adoptedSearch: Bool
    public let editCount: Int
    public let priorRetained: Int
    public let lateStarts: Int
    public let penalizedLateStarts: Int
    public let generatedOptions: Int
    enum CodingKeys: String, CodingKey {
        case status, assignments, placements, explanations, method, strategy, searched
        case strengthLabels = "strength_labels", retainedFixed = "retained_fixed"
        case exploredNodes = "explored_nodes", searchLimited = "search_limited", adoptedSearch =
            "adopted_search"
        case editCount = "edit_count", priorRetained = "prior_retained", lateStarts = "late_starts"
        case penalizedLateStarts = "penalized_late_starts", generatedOptions = "generated_options"
    }
}
public struct TrainingPlannerError: Error, Sendable {
    public let code: String
    public let message: String
    public init(_ code: String, _ message: String) { self.code = code; self.message = message }
}

private struct PlannerClarification: Error {}
private struct PlannerSlot: Sendable {
    let start: Date
    let end: Date
    let local: String
    let late: Bool
    let windowID: String
}
private struct PlannerProblem {
    let input: TrainingPlannerInput
    let labels: [String: StrengthSequence]
    let previousStrength: [String: String]
    let options: [[PlannerSlot]]
    let zone: TimeZone
}
private struct PlannerCivil {
    let date: String
    let minute: Int
    let naive: Date
    var text: String { date + "T" + String(format: "%02d:%02d", minute / 60, minute % 60) }
}

/// Pure scheduling only. No completed workout, accepted plan or external calendar is mutated.
public enum TrainingPlanner {
    public static let contractVersion = 1
    public static let defaultNodeLimit = 50_000
    public static let maximumRequests = 1_200
    public static let maximumWindows = 128
    public static let maximumCommitments = 2_048
    public static let maximumOptionVisits = 2_000_000

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!
        c.locale = Locale(identifier: "en_US_POSIX"); return c
    }()
    private static let localPattern = try! NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}$"#)
    private static let instantPattern = try! NSRegularExpression(
        pattern:
            #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?(Z|[+-][0-9]{2}:[0-9]{2})$"#
    )

    public static func utcTimestamp(_ date: Date) -> String {
        let represented = date.timeIntervalSinceReferenceDate
        guard represented.isFinite else { return "" }
        var whole = floor(represented)
        var nanoseconds = Int(((represented - whole) * 1_000_000_000).rounded())
        if nanoseconds == 1_000_000_000 { whole += 1; nanoseconds = 0 }
        let formatter = ISO8601DateFormatter(); formatter.timeZone = TimeZone(secondsFromGMT: 0)!
        formatter.formatOptions = [.withInternetDateTime]
        let base = formatter.string(from: Date(timeIntervalSinceReferenceDate: whole))
        guard nanoseconds != 0 else { return base }
        let fraction = String(
            String(format: "%09d", nanoseconds).reversed().drop(while: { $0 == "0" }).reversed())
        return String(base.dropLast()) + "." + fraction + "Z"
    }
    public static func resolveLocal(_ text: String, timeZone: String) throws -> Date {
        guard let zone = TimeZone(identifier: timeZone) else {
            throw TrainingPlannerError("invalid-input", "Unknown planning timezone.")
        }
        do { return try resolve(civil(text), zone: zone) } catch {
            throw TrainingPlannerError(
                "clarify-time", "Choose an unambiguous existing local date and time.")
        }
    }
    public static func localTimestamp(_ date: Date, timeZone: String) throws -> String {
        guard let zone = TimeZone(identifier: timeZone) else {
            throw TrainingPlannerError("invalid-input", "Unknown planning timezone.")
        }
        return localText(date, zone: zone)
    }

    public static func solve(
        _ input: TrainingPlannerInput, method: TrainingPlannerMethod = .adaptive,
        nodeLimit: Int = defaultNodeLimit
    ) throws -> TrainingPlannerResult {
        guard nodeLimit > 0 else {
            throw TrainingPlannerError("invalid-input", "The search-node budget must be positive.")
        }
        try validateShape(input)
        var labels: [String: StrengthSequence] = [:], predecessors: [String: String] = [:]
        var next = input.strengthNext, previous: String?
        for request in input.requests where request.kind == .strength {
            labels[request.id] = next; next = next.next
            if let previous { predecessors[request.id] = previous }; previous = request.id
        }
        if input.agendaState == .stale {
            return blocked(
                input, labels: labels, method: method, status: .needsRefresh, reason: "agenda_stale"
            )
        }
        let problem: PlannerProblem
        do {
            problem = try normalize(input, labels: labels, predecessors: predecessors)
        } catch is PlannerClarification {
            return blocked(
                input, labels: labels, method: method, status: .needsClarification,
                reason: "clarify_time")
        }
        let initial = greedy(problem, keepOnly: method == .keep)
        var chosen = initial, nodes = 0, limited = false, searched = false, adopted = false
        var strategy: TrainingPlannerMethod = method == .keep ? .keep : .greedy
        if method == .bounded || method == .adaptive && initial.count < input.requests.count {
            searched = true
            let candidate = search(problem, nodeLimit: nodeLimit)
            nodes = candidate.nodes; limited = candidate.limited
            if method == .bounded || candidate.plan.count > initial.count {
                chosen = candidate.plan; strategy = .bounded;
                adopted = candidate.plan.count > initial.count
            }
        }
        var explanations: [String: [String]] = [:], assignments: [String: String] = [:]
        var placements: [PlannerPlacement] = []
        var retained = 0, late = 0, penalized = 0
        for (index, request) in input.requests.enumerated() {
            if let slot = chosen[index] {
                assignments[request.id] = slot.local
                let kept = input.prior[request.id] == slot.local
                var reasons = [kept ? "prior_kept" : "new_placement"]
                if request.requiredStart != nil { reasons.append("explicit_start") }
                if slot.late { reasons.append("late_preference_override") }
                explanations[request.id] = reasons
                retained += kept ? 1 : 0; late += slot.late ? 1 : 0
                penalized += slot.late && request.requiredStart == nil ? 1 : 0
                placements.append(
                    PlannerPlacement(
                        requestID: request.id, kind: request.kind, localStart: slot.local,
                        localEnd: localText(slot.end, zone: problem.zone),
                        startUTC: utcTimestamp(slot.start),
                        endUTC: utcTimestamp(slot.end), windowID: slot.windowID,
                        strengthLabel: labels[request.id]))
            } else if let previousID = predecessors[request.id], assignments[previousID] == nil {
                explanations[request.id] = ["sequence_prerequisite"]
            } else {
                explanations[request.id] = [
                    problem.options[index].isEmpty ? "no_slot" : "schedule_conflict"
                ]
            }
            if limited { explanations[request.id, default: []].append("search_limit") }
        }
        let edits = Set(input.prior.keys).union(assignments.keys).filter {
            input.prior[$0] != assignments[$0]
        }.count
        let status: PlannerStatus =
            limited
            ? .searchLimited
            : chosen.count == input.requests.count ? .full : chosen.isEmpty ? .infeasible : .partial
        return TrainingPlannerResult(
            status: status, assignments: assignments, placements: placements,
            strengthLabels: labels,
            retainedFixed: input.fixed.map(\.id), explanations: explanations, exploredNodes: nodes,
            searchLimited: limited,
            method: method, strategy: strategy, searched: searched, adoptedSearch: adopted,
            editCount: edits,
            priorRetained: retained, lateStarts: late, penalizedLateStarts: penalized,
            generatedOptions: problem.options.reduce(0) { $0 + $1.count })
    }

    private static func validateShape(_ input: TrainingPlannerInput) throws {
        guard input.requests.count <= maximumRequests, input.windows.count <= maximumWindows,
            input.fixed.count <= maximumCommitments
        else {
            throw TrainingPlannerError(
                "workload-limit", "The planning snapshot exceeds the supported synthetic bounds.")
        }
        func validID(_ text: String) -> Bool {
            !text.isEmpty && text.utf8.count <= 256
                && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard Set(input.requests.map(\.id)).count == input.requests.count,
            Set(input.windows.map(\.id)).count == input.windows.count,
            Set(input.fixed.map(\.id)).count == input.fixed.count,
            input.requests.allSatisfy({ validID($0.id) && $0.minutes > 0 && $0.minutes <= 10_080 }),
            input.windows.allSatisfy({ validID($0.id) && !$0.kinds.isEmpty }),
            input.fixed.allSatisfy({ validID($0.id) }),
            Set(input.prior.keys).isSubset(of: Set(input.requests.map(\.id)))
        else {
            throw TrainingPlannerError(
                "invalid-input", "Planning identities, durations or prior references are invalid.")
        }
    }
    private static func blocked(
        _ input: TrainingPlannerInput, labels: [String: StrengthSequence],
        method: TrainingPlannerMethod, status: PlannerStatus, reason: String
    ) -> TrainingPlannerResult {
        TrainingPlannerResult(
            status: status, assignments: [:], placements: [], strengthLabels: labels,
            retainedFixed: input.fixed.map(\.id),
            explanations: Dictionary(
                uniqueKeysWithValues: input.requests.map { ($0.id, [reason]) }),
            exploredNodes: 0, searchLimited: false, method: method, strategy: .greedy,
            searched: false, adoptedSearch: false,
            editCount: 0, priorRetained: 0, lateStarts: 0, penalizedLateStarts: 0,
            generatedOptions: 0)
    }
    private static func normalize(
        _ input: TrainingPlannerInput, labels: [String: StrengthSequence],
        predecessors: [String: String]
    ) throws -> PlannerProblem {
        guard let zone = TimeZone(identifier: input.timeZone) else {
            throw TrainingPlannerError("invalid-input", "Unknown planning timezone.")
        }
        let asOf = try absolute(input.asOf)
        let today = String(localText(asOf, zone: zone).prefix(10))
        let horizon = try civil(input.weekStart + "T00:00")
        let horizonEnd = dayText(horizon.naive.addingTimeInterval(7 * 86_400))
        let latest = try clock(input.latestStrengthStart)
        var cache: [String: Date] = [:], unresolved = Set<String>()
        func resolved(_ value: PlannerCivil) throws -> Date {
            if let found = cache[value.text] { return found }
            if unresolved.contains(value.text) { throw PlannerClarification() }
            do {
                let found = try resolve(value, zone: zone); cache[value.text] = found; return found
            } catch { unresolved.insert(value.text); throw PlannerClarification() }
        }
        var fixed: [(Date, Date)] = []
        for event in input.fixed {
            let start: Date, end: Date
            switch (event.startUTC, event.endUTC) {
            case (.some(let a), .some(let b)): start = try absolute(a); end = try absolute(b)
            case (.none, .none):
                start = try resolved(civil(event.start)); end = try resolved(civil(event.end))
            default:
                throw TrainingPlannerError(
                    "invalid-input",
                    "An accepted commitment needs both explicit instants or neither.")
            }
            guard end > start else {
                throw TrainingPlannerError(
                    "invalid-input", "Fixed commitments must have positive duration.")
            }
            fixed.append((start, end))
        }
        for text in input.prior.values { _ = try resolved(civil(text)) }
        struct Window {
            let id: String; let first: Date; let endWall: Date; let start: Date; let end: Date;
            let kinds: Set<TrainingKind>
        }
        var windows: [Window] = []
        for entry in input.windows {
            let day: String
            switch entry.day {
            case "today": day = today
            case "tomorrow":
                day = dayText(try civil(today + "T00:00").naive.addingTimeInterval(86_400))
            default: _ = try civil(entry.day + "T00:00"); day = entry.day
            }
            let low = try civil(day + "T" + entry.start), high = try civil(day + "T" + entry.end)
            guard high.naive > low.naive else {
                throw TrainingPlannerError(
                    "invalid-input", "An availability window must end later on the same day.")
            }
            let start = try resolved(low), end = try resolved(high)
            if day < input.weekStart || day >= horizonEnd { continue }
            let rounded =
                low.minute % 15 == 0
                ? low.naive : low.naive.addingTimeInterval(Double(15 - low.minute % 15) * 60)
            windows.append(
                Window(
                    id: entry.id, first: rounded, endWall: high.naive, start: start, end: end,
                    kinds: Set(entry.kinds)))
        }
        var visits = 0, all: [[PlannerSlot]] = []
        for request in input.requests {
            let required = try request.requiredStart.map { try resolved(civil($0)) }
            var options: [Date: PlannerSlot] = [:]
            for window in windows
            where window.kinds.contains(request.kind)
                && (request.requiredWindowID == nil || request.requiredWindowID == window.id)
            {
                var cursor = window.first
                while cursor < window.endWall {
                    visits += 1
                    guard visits <= maximumOptionVisits else {
                        throw TrainingPlannerError(
                            "workload-limit",
                            "Option generation reached the explicit synthetic work limit.")
                    }
                    let local = try civil(localText(cursor, zone: TimeZone(secondsFromGMT: 0)!))
                    cursor = cursor.addingTimeInterval(15 * 60)
                    guard let start = try? resolved(local) else { continue }
                    let end = start.addingTimeInterval(Double(request.minutes) * 60)
                    guard start >= asOf, start >= window.start, end <= window.end,
                        required == nil || required == start,
                        !fixed.contains(where: { overlaps(start, end, $0.0, $0.1) })
                    else { continue }
                    let slot = PlannerSlot(
                        start: start, end: end, local: local.text,
                        late: request.kind == .strength && local.minute > latest,
                        windowID: window.id)
                    if options[start] == nil || slot.windowID < options[start]!.windowID {
                        options[start] = slot
                    }
                }
            }
            let sorted = options.values.sorted { left, right in
                let lp = left.local == input.prior[request.id],
                    rp = right.local == input.prior[request.id]
                if lp != rp { return lp }
                let ll = left.late && request.requiredStart == nil,
                    rl = right.late && request.requiredStart == nil
                if ll != rl { return !ll }; return left.start < right.start
            }
            all.append(sorted)
        }
        return PlannerProblem(
            input: input, labels: labels, previousStrength: predecessors, options: all, zone: zone)
    }
    private static func fits(
        _ problem: PlannerProblem, _ index: Int, _ slot: PlannerSlot, _ plan: [Int: PlannerSlot]
    ) -> Bool {
        if let predecessor = problem.previousStrength[problem.input.requests[index].id] {
            guard
                let previousIndex = problem.input.requests.firstIndex(where: {
                    $0.id == predecessor
                }),
                let previous = plan[previousIndex], previous.end <= slot.start
            else { return false }
        }
        return !plan.values.contains { overlaps(slot.start, slot.end, $0.start, $0.end) }
    }
    private static func greedy(_ problem: PlannerProblem, keepOnly: Bool = false) -> [Int:
        PlannerSlot]
    {
        var plan: [Int: PlannerSlot] = [:]
        for (index, request) in problem.input.requests.enumerated() {
            for slot in problem.options[index] {
                if keepOnly && slot.local != problem.input.prior[request.id] { continue }
                if fits(problem, index, slot, plan) { plan[index] = slot; break }
            }
        }
        return plan
    }
    private static func better(
        _ problem: PlannerProblem, _ plan: [Int: PlannerSlot], than other: [Int: PlannerSlot]
    ) -> Bool {
        if plan.count != other.count { return plan.count > other.count }
        var retained = 0, oldRetained = 0, late = 0, oldLate = 0
        for (index, request) in problem.input.requests.enumerated() {
            if let slot = plan[index] {
                retained += slot.local == problem.input.prior[request.id] ? 1 : 0;
                late += slot.late && request.requiredStart == nil ? 1 : 0
            }
            if let slot = other[index] {
                oldRetained += slot.local == problem.input.prior[request.id] ? 1 : 0;
                oldLate += slot.late && request.requiredStart == nil ? 1 : 0
            }
        }
        if retained != oldRetained { return retained > oldRetained }
        if late != oldLate { return late < oldLate }
        for index in problem.input.requests.indices {
            switch (plan[index], other[index]) {
            case (.some(let a), .some(let b)): if a.start != b.start { return a.start < b.start }
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none): continue
            }
        }
        return false
    }
    private static func search(_ problem: PlannerProblem, nodeLimit: Int) -> (
        plan: [Int: PlannerSlot], nodes: Int, limited: Bool
    ) {
        struct Frame { let index: Int; var next = 0 }
        var best = greedy(problem), plan: [Int: PlannerSlot] = [:], nodes = 0, limited = false
        func enter(_ index: Int) -> Frame? {
            if plan.count + problem.input.requests.count - index < best.count { return nil }
            if nodes >= nodeLimit { limited = true; return nil }
            nodes += 1
            if index == problem.input.requests.count {
                if better(problem, plan, than: best) { best = plan }; return nil
            }
            return Frame(index: index)
        }
        var stack: [Frame] = []
        if let root = enter(0) { stack.append(root) }
        while !stack.isEmpty && !limited {
            let last = stack.count - 1, index = stack[last].index
            plan.removeValue(forKey: index)
            var found = false
            while stack[last].next < problem.options[index].count {
                let next = stack[last].next; stack[last].next += 1
                let slot = problem.options[index][next]
                if fits(problem, index, slot, plan) { plan[index] = slot; found = true; break }
            }
            if !found {
                if stack[last].next == problem.options[index].count {
                    stack[last].next += 1
                } else {
                    stack.removeLast(); continue
                }
            }
            if let child = enter(index + 1) { stack.append(child) }
        }
        return (best, nodes, limited)
    }
    private static func overlaps(_ start: Date, _ end: Date, _ otherStart: Date, _ otherEnd: Date)
        -> Bool
    {
        start < otherEnd && otherStart < end
    }
    private static func clock(_ text: String) throws -> Int {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard text.utf8.count == 5, parts.count == 2,
            parts.allSatisfy({
                $0.utf8.count == 2 && $0.utf8.allSatisfy({ (48...57).contains($0) })
            }),
            let h = Int(parts[0]), let m = Int(parts[1]), h < 24, m < 60
        else { throw PlannerClarification() }
        return h * 60 + m
    }
    private static func civil(_ text: String) throws -> PlannerCivil {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard text.utf8.count == 16, localPattern.firstMatch(in: text, range: range)?.range == range
        else { throw PlannerClarification() }
        let chars = Array(text), year = Int(String(chars[0..<4]))!,
            month = Int(String(chars[5..<7]))!, day = Int(String(chars[8..<10]))!
        let minute = try clock(String(chars[11..<16]))
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            throw PlannerClarification()
        }
        var parts = DateComponents(); parts.year = year; parts.month = month; parts.day = day;
        parts.hour = minute / 60; parts.minute = minute % 60
        guard let date = utc.date(from: parts), dayText(date) == String(text.prefix(10)) else {
            throw PlannerClarification()
        }
        return PlannerCivil(date: String(text.prefix(10)), minute: minute, naive: date)
    }
    private static func resolve(_ wall: PlannerCivil, zone: TimeZone) throws -> Date {
        // Round-trip candidate UTC offsets around this civil date. This detects gaps and folds,
        // including non-hour changes, without letting Calendar silently repair a user time.
        let offsets = Set(
            [-172_800, -86_400, -43_200, 0, 43_200, 86_400, 172_800].map {
                zone.secondsFromGMT(for: wall.naive.addingTimeInterval(Double($0)))
            })
        let possibilities = Set(
            offsets.compactMap { offset -> Date? in
                let date = wall.naive.addingTimeInterval(-Double(offset))
                return localText(date, zone: zone) == wall.text ? date : nil
            })
        guard possibilities.count == 1, let result = possibilities.first else {
            throw PlannerClarification()
        }
        return result
    }
    private static func absolute(_ text: String) throws -> Date {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard text.utf8.count <= 96,
            instantPattern.firstMatch(in: text, range: range)?.range == range
        else { throw PlannerClarification() }
        _ = try civil(String(text.prefix(16)))  // ISO8601DateFormatter can repair an invalid calendar day.
        var normalized = text
        if normalized.count >= 17 {
            let afterMinutes = normalized.index(normalized.startIndex, offsetBy: 16)
            if normalized[afterMinutes] != ":" {
                normalized.insert(contentsOf: ":00", at: afterMinutes)
            }
        }
        let characters = Array(normalized)
        guard let second = Int(String(characters[17..<19])), second < 60 else {
            throw PlannerClarification()
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let dot = normalized.firstIndex(of: ".") {
            let fractionStart = normalized.index(after: dot)
            let suffixStart = normalized[fractionStart...].firstIndex(where: {
                $0 == "Z" || $0 == "+" || $0 == "-"
            })!
            let fractionText = normalized[fractionStart..<suffixStart]
            let wholeText = String(normalized[..<dot]) + normalized[suffixStart...]
            guard let whole = formatter.date(from: wholeText),
                let fraction = Double("0." + fractionText)
            else { throw PlannerClarification() }
            let instant = whole.addingTimeInterval(fraction)
            // A nonzero represented fraction just after a grid boundary must not round into the past.
            if fractionText.contains(where: { $0 != "0" }), instant <= whole {
                return Date(
                    timeIntervalSinceReferenceDate: whole.timeIntervalSinceReferenceDate.nextUp)
            }
            return instant
        }
        guard let instant = formatter.date(from: normalized) else { throw PlannerClarification() };
        return instant
    }
    private static func dayText(_ date: Date) -> String {
        String(localText(date, zone: TimeZone(secondsFromGMT: 0)!).prefix(10))
    }
    private static func localText(_ date: Date, zone: TimeZone) -> String {
        var calendar = utc; calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
    }
}
