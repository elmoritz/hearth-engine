import Foundation

/// The command line of the harness tool, parsed: a command and its flags. Every refusal is `HarnessError.usage`.
struct ToolArguments: Sendable, Equatable {
    enum Command: String, Sendable, CaseIterable {
        case render
        case report
        case pick
        case probe
        case diff
        case verify
        case vendor

        /// The flags that say which scene: a file's view, or a catalogue scene at a time.
        static let sceneFlags: Set<String> = ["scene", "view", "catalogue", "time", "textures"]

        /// The flags that take a value.
        var valued: Set<String> {
            switch self {
            case .render: Command.sceneFlags.union(["out", "stem"])
            case .report:
                Command.sceneFlags.union(["from", "out", "stem", "probe", "region", "reference", "id", "at", "in"])
            case .pick: Command.sceneFlags.union(["from", "at"])
            case .probe: Command.sceneFlags.union(["image", "at", "region"])
            case .diff: ["actual", "reference", "tier", "mean", "p99"]
            case .verify: ["from", "results", "receipt", "commit", "references", "ids"]
            case .vendor: ["export", "tier", "views"]
            }
        }

        /// The flags that are switches.
        var switches: Set<String> {
            switch self {
            case .report: ["summary", "approved"]
            case .verify: ["intended-only"]
            case .diff: ["approved"]
            case .render, .pick, .probe, .vendor: []
            }
        }
    }

    let command: Command
    private(set) var values: [String: String] = [:]
    private(set) var switches: Set<String> = []

    /// Parses `arguments`: the command, then `--flag value` pairs and switches, each at most once.
    init(_ arguments: [String]) throws(HarnessError) {
        let names = Command.allCases.map(\.rawValue).joined(separator: ", ")
        guard let first = arguments.first else { throw .usage("no command; one of \(names)") }
        guard let command = Command(rawValue: first) else { throw .usage("unknown command '\(first)'; one of \(names)") }
        self.command = command
        var index = 1
        while index < arguments.count {
            let token = arguments[index]
            guard token.hasPrefix("--") else { throw .usage("'\(token)' is not a flag") }
            let name = String(token.dropFirst(2))
            guard values[name] == nil, !switches.contains(name) else { throw .usage("--\(name) is given twice") }
            if command.switches.contains(name) {
                switches.insert(name)
                index += 1
            } else if command.valued.contains(name) {
                guard index + 1 < arguments.count else { throw .usage("--\(name) needs a value") }
                values[name] = arguments[index + 1]
                index += 2
            } else {
                throw .usage("\(command.rawValue) takes no --\(name)")
            }
        }
    }

    subscript(name: String) -> String? { values[name] }

    func has(_ name: String) -> Bool { switches.contains(name) }

    /// The flags of `names` that are given, in the order of `names`.
    func given(_ names: [String]) -> [String] { names.filter { values[$0] != nil } }

    /// Refuses every flag and switch that is given and not in `allowed`: `what` says what the allowed ones are of.
    func only(_ allowed: Set<String>, of what: String) throws(HarnessError) {
        if let foreign = (Array(values.keys) + Array(switches)).filter({ !allowed.contains($0) }).min() {
            throw .usage("--\(foreign) does not go with \(what)")
        }
    }

    func required(_ name: String) throws(HarnessError) -> String {
        guard let value = values[name] else { throw .usage("\(command.rawValue) needs --\(name)") }
        return value
    }

    /// `count` finite numbers separated by commas, or nil when the flag is absent.
    func numbers(_ name: String, count: Int) throws(HarnessError) -> [Double]? {
        guard let text = values[name] else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        let numbers = parts.compactMap { $0 }.filter(\.isFinite)
        guard parts.count == count, numbers.count == count else {
            throw .usage("--\(name) takes \(count) finite numbers separated by commas, not '\(text)'")
        }
        return numbers
    }

    /// `count` integers separated by commas, or nil when the flag is absent.
    func integers(_ name: String, count: Int) throws(HarnessError) -> [Int]? {
        guard let text = values[name] else { return nil }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        let integers = parts.compactMap { $0 }
        guard parts.count == count, integers.count == count else {
            throw .usage("--\(name) takes \(count) integers separated by commas, not '\(text)'")
        }
        return integers
    }
}
