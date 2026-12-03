/// What a run proved, by catalogue id. The rule of E-PROOF-2 lives here: skipped is not passed.
///
/// A receipt names the commit that was run, the GPU it ran on, every id with its outcome, how many tests passed,
/// were skipped and failed, and the stored reference images with their hashes. It holds no date and no host: the
/// commit is handed in. `encoded()` is the file (`hearth.receipt`, `docs/schema/receipt.md`).
public struct Receipt: Sendable, Equatable {
    public static let format = "hearth.receipt"
    public static let version = 1

    public enum Outcome: Int, Sendable, Comparable, CaseIterable {
        case passed = 0
        case skipped = 1
        case failed = 2

        public static func < (lhs: Outcome, rhs: Outcome) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        /// The outcome as a results file and a receipt spell it.
        public var name: String {
            switch self {
            case .passed: "passed"
            case .skipped: "skipped"
            case .failed: "failed"
            }
        }

        public init?(name: String) {
            guard let found = Self.allCases.first(where: { $0.name == name }) else { return nil }
            self = found
        }
    }

    /// How many tests of the run ended each way, with or without a catalogue id.
    public struct Counts: Sendable, Equatable {
        public var passed = 0
        public var skipped = 0
        public var failed = 0

        public init(passed: Int = 0, skipped: Int = 0, failed: Int = 0) {
            self.passed = passed
            self.skipped = skipped
            self.failed = failed
        }
    }

    /// A stored reference image the run could compare against: its path, the SHA-256 of its bytes and whether
    /// an approval record carries that hash (E-PROOF-1).
    public struct Reference: Sendable, Equatable {
        public var file: String
        public var sha256: String
        public var approved: Bool

        public init(file: String, sha256: String, approved: Bool) {
            self.file = file
            self.sha256 = sha256
            self.approved = approved
        }
    }

    /// The GPU the run used, or `nil` when it had none.
    public let gpu: String?
    /// The commit that was run, as whoever started the run names it; `nil` when nobody did.
    public var commit: String?
    public private(set) var outcomes: [String: Outcome] = [:]
    public private(set) var tests = Counts()
    public var references: [Reference] = []

    public init(gpu: String?, commit: String? = nil) {
        self.gpu = gpu
        self.commit = commit
    }

    /// A receipt of these parts, as a file holds them.
    init(gpu: String?, commit: String?, outcomes: [String: Outcome], tests: Counts, references: [Reference]) {
        self.gpu = gpu
        self.commit = commit
        self.outcomes = outcomes
        self.tests = tests
        self.references = references
    }

    /// The receipt of a GPU suite that could not run: every id skipped, no GPU.
    public static func skippingGPUSuite(ids: [String]) -> Receipt {
        var receipt = Receipt(gpu: nil)
        for id in ids {
            receipt.record(id, .skipped)
        }
        return receipt
    }

    /// Records one outcome of an id. An id with several tests keeps its worst outcome.
    public mutating func record(_ id: String, _ outcome: Outcome) {
        outcomes[id] = max(outcomes[id] ?? .passed, outcome)
    }

    /// Records one test by its name: it is counted, and every catalogue id in the name gets its outcome.
    public mutating func record(test name: String, _ outcome: Outcome) {
        switch outcome {
        case .passed: tests.passed += 1
        case .skipped: tests.skipped += 1
        case .failed: tests.failed += 1
        }
        for id in Self.ids(inTestName: name) {
            record(id, outcome)
        }
    }

    /// The catalogue ids a test's function name carries, as `scripts/catalogue.py` takes them: a letter of
    /// `EDBKCU`, a section in letters and a number, joined by `-` or `_`, in either case
    /// (`E-HAR-1 a red quad`, `e_har_5_gpuSkipped`). Sorted, each once.
    public static func ids(inTestName name: String) -> [String] {
        let text = Array(name.uppercased().map { $0 == "_" ? "-" : $0 })
        func isWord(_ index: Int) -> Bool {
            text.indices.contains(index) && (text[index].isLetter || text[index].isNumber)
        }
        var found = [(letter: String, section: String, number: Int)]()
        var index = 0
        while index < text.count {
            defer { index += 1 }
            guard "EDBKCU".contains(text[index]), !isWord(index - 1), index + 1 < text.count, text[index + 1] == "-" else { continue }
            var end = index + 2
            while end < text.count, text[end].isASCII, text[end].isLetter {
                end += 1
            }
            let section = String(text[(index + 2)..<end])
            guard !section.isEmpty, end < text.count, text[end] == "-" else { continue }
            var last = end + 1
            while last < text.count, text[last].isASCII, text[last].isNumber {
                last += 1
            }
            guard let number = Int(String(text[(end + 1)..<last])), !isWord(last) else { continue }
            if !found.contains(where: { $0.letter == String(text[index]) && $0.section == section && $0.number == number }) {
                found.append((String(text[index]), section, number))
            }
        }
        return found.sorted { ($0.letter, $0.section, $0.number) < ($1.letter, $1.section, $1.number) }
            .map { "\($0.letter)-\($0.section)-\($0.number)" }
    }

    public var passedIDs: [String] { ids(.passed) }
    public var skippedIDs: [String] { ids(.skipped) }
    public var failedIDs: [String] { ids(.failed) }

    /// Complete only when it ran on a GPU, recorded at least one id, and nothing was skipped or failed: no id
    /// and no test, with an id or without.
    public var isComplete: Bool {
        gpu != nil && !outcomes.isEmpty && outcomes.values.allSatisfy { $0 == .passed } && tests.skipped == 0 && tests.failed == 0
    }

    /// Why the done-check rejects this receipt for a ticket that must pass `required`; nil when it accepts it.
    /// Each reason names the ids it is about, so a rejection quotes what was skipped.
    public func rejection(requiring required: [String] = []) -> String? {
        var reasons = [String]()
        if gpu == nil {
            reasons.append("it ran on no GPU")
        }
        if outcomes.isEmpty {
            reasons.append("it ran no catalogue id")
        }
        if !skippedIDs.isEmpty || tests.skipped > 0 {
            reasons.append("\(tests.skipped) test(s) skipped, which is not passed\(Self.list(skippedIDs))")
        }
        if !failedIDs.isEmpty || tests.failed > 0 {
            reasons.append("\(tests.failed) test(s) failed\(Self.list(failedIDs))")
        }
        let owed = required.filter { outcomes[$0] != .passed }
        if !owed.isEmpty {
            reasons.append("required and not passed: \(owed.joined(separator: ", "))")
        }
        return reasons.isEmpty ? nil : reasons.joined(separator: "; ")
    }

    private static func list(_ ids: [String]) -> String {
        ids.isEmpty ? "" : ": " + ids.joined(separator: ", ")
    }

    private func ids(_ outcome: Outcome) -> [String] {
        outcomes.filter { $0.value == outcome }.keys.sorted()
    }
}
