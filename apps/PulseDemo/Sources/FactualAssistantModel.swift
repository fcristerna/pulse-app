import Combine
import Foundation

enum AssistantPresentation {
    case answer(AssistantSourceRead)
    case draft(AssistantDraftProposal)
    case clarification(AssistantClarification)
    case unsupported
    case invalidRequest
}

@MainActor
final class FactualAssistantModel: ObservableObject {
    @Published var input = ""
    @Published private(set) var question: String?
    @Published private(set) var response: AssistantPresentation?
    @Published private(set) var isLoading = false
    let referenceDay: String
    let timeZone: String
    private let port: AssistantReadPort
    private var generation = 0

    init(port: AssistantReadPort) {
        self.port = port; referenceDay = port.referenceDay; timeZone = port.timeZone
    }
    func submit(_ example: String? = nil) async {
        guard !isLoading else { return }
        if let example { input = example }
        generation += 1
        let current = generation
        question = input; response = nil; isLoading = true
        defer { if generation == current { isLoading = false } }
        do {
            switch try FactualAssistant.interpret(
                text: input, referenceDay: referenceDay, timeZone: timeZone)
            {
            case .retrieve(let query):
                let saved = await port.read(query)
                guard generation == current, !Task.isCancelled else { return }
                guard saved.query.source == query.source, saved.query.startDay == query.startDay,
                    saved.query.endDay == query.endDay, saved.query.timeZone == query.timeZone
                else {
                    response = .answer(
                        .unavailable(
                            query,
                            "The source returned a different date or source scope. Reload and try again."
                        ))
                    return
                }
                response = .answer(saved)
            case .draft(let proposal): response = .draft(proposal)
            case .clarify(let reason): response = .clarification(reason)
            case .unsupported: response = .unsupported
            }
        } catch { if generation == current { response = .invalidRequest } }
    }
    func clear() {
        generation += 1; input = ""; question = nil; response = nil; isLoading = false
    }
    static func clarification(_ reason: AssistantClarification) -> String {
        switch reason {
        case .requestBound: "Use a short question of at most 512 UTF-8 bytes."
        case .ambiguousNumericDate, .explicitDateRequired, .explicitDateOrBoundedRangeRequired:
            "Use a full date such as 2035-02-21, or today, yesterday, this week, last week or last 7 days. Ask for at most 31 dates."
        case .multipleSources, .ambiguousSource:
            "Choose one source: recorded workouts, morning energy or weight."
        case .ambiguousLanguage:
            "Use one of the shown English or Spanish command forms so the source is clear."
        case .ambiguousNumber: "Write an unambiguous decimal value. For example: 72.5 kg."
        case .singleDayRequired: "A proposed entry needs one specific date."
        case .futureDraft, .futureRange:
            "Choose a date through the displayed sample reference morning."
        case .weightUnitRequired, .weightUnitNotSupported:
            "Specify kg for a weight proposal. No unit conversion is guessed."
        case .invalidWeightValue: "Use a positive decimal weight with an explicit kg unit."
        case .energyRatingRequired: "Use one reported energy rating from 1 to 5."
        case .draftDetailsRequired:
            "For a proposal, try “record weight 72.5 kg today” or “log energy 3 today”."
        }
    }
}
