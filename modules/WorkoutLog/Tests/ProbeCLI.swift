import Darwin
import Foundation

private struct ErrorReply: Encodable {
    struct Detail: Encodable {
        let code: String
        let message: String
    }
    let ok = false
    let error: Detail
}

private struct RevisionsReply: Encodable {
    let revisions: [WorkoutRevision]
}

private struct CheckReply: Encodable {
    let ok = true
}

private enum PausePoint: String {
    case beforeCommit = "before-commit"
    case afterCommit = "after-commit"

    func waitForTermination() -> Never {
        FileHandle.standardError.write(Data("pulse-fault-ready \(rawValue)\n".utf8))
        while true { _ = Darwin.pause() }
    }
}

@main
struct ProbeCLI {
    static func main() {
        do {
            try run(arguments: Array(CommandLine.arguments.dropFirst()))
        } catch let error as WorkoutError {
            fail(error)
        } catch is DecodingError {
            fail(WorkoutError("invalid-input", "Provide a valid workout command."))
        } catch {
            fail(WorkoutError("probe-error", "The storage probe could not finish."))
        }
    }

    private static func run(arguments: [String]) throws {
        guard arguments.count >= 2 else { throw usage }
        let file = URL(fileURLWithPath: arguments[0])
        let options = Array(arguments.dropFirst(2))
        switch arguments[1] {
        case "apply":
            let pausePoint: PausePoint?
            if options.isEmpty {
                pausePoint = nil
            } else if options.count == 2, options[0] == "--pause",
                let supplied = PausePoint(rawValue: options[1])
            {
                pausePoint = supplied
            } else {
                throw usage
            }
            guard let input = try FileHandle.standardInput.readToEnd(), !input.isEmpty else {
                throw WorkoutError(
                    "invalid-input", "Provide a workout command as JSON on standard input.")
            }
            let command = try JSONDecoder().decode(WorkoutCommand.self, from: input)
            let store = try WorkoutStore(file: file)
            let receipt = try store.apply(command) {
                if pausePoint == .beforeCommit { PausePoint.beforeCommit.waitForTermination() }
            }
            if pausePoint == .afterCommit { PausePoint.afterCommit.waitForTermination() }
            try write(receipt)
        case "history" where options.isEmpty:
            let store = try WorkoutStore(file: file)
            try write(store.log())
        case "revisions" where options.count == 1:
            let store = try WorkoutStore(file: file)
            try write(RevisionsReply(revisions: store.revisions(sessionId: options[0])))
        case "check" where options.isEmpty:
            let store = try WorkoutStore(file: file)
            try store.verifyIntegrity()
            try write(CheckReply())
        default:
            throw usage
        }
    }

    private static var usage: WorkoutError {
        WorkoutError("usage", "Use pulse-log DATABASE apply|history|revisions SESSION_ID|check.")
    }

    private static func write<T: Encodable>(_ response: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let output = try encoder.encode(response)
        FileHandle.standardOutput.write(output + Data([0x0A]))
    }

    private static func fail(_ error: WorkoutError) -> Never {
        try? write(ErrorReply(error: .init(code: error.code, message: error.message)))
        exit(1)
    }
}
