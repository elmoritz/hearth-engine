import Foundation
import HearthEngine

extension Receipt {
    /// The receipt as its file: canonical JSON in the scene file's spelling, so one receipt is one sequence of
    /// bytes. `complete` is written from `isComplete`: a receipt with any skip is marked incomplete (E-PROOF-2).
    public func encoded() -> Data {
        func ids(_ outcome: Outcome) -> SceneJSON {
            .array(outcomes.filter { $0.value == outcome }.keys.sorted().map { .string($0) })
        }
        let json = SceneJSON.object([
            "format": .string(Self.format),
            "version": .int(Self.version),
            "commit": commit.map { .string($0) } ?? .null,
            "gpu": gpu.map { .string($0) } ?? .null,
            "complete": .bool(isComplete),
            "ids": .object(["passed": ids(.passed), "skipped": ids(.skipped), "failed": ids(.failed)]),
            "tests": .object(["passed": .int(tests.passed), "skipped": .int(tests.skipped), "failed": .int(tests.failed)]),
            "references": .array(references.map { reference in
                .object(["file": .string(reference.file), "sha256": .string(reference.sha256), "approved": .bool(reference.approved)])
            }),
        ])
        return Data(json.written())
    }

    /// Reads a receipt. The format, then the version, then the body: unknown, missing and duplicate keys, wrong
    /// types, a count below zero and an id listed under two outcomes are `invalidReceipt` with the path. So is a
    /// `complete` that is not what the content says: the mark is derived, and a file edited to say `true` over
    /// a skip is not a receipt.
    public init(data: Data) throws(HarnessError) {
        do throws(EngineError) {
            let root = SceneValue(json: try SceneJSON.parse([UInt8](data)), path: "")
            let members = try root.members(exactly: ["format", "version", "commit", "gpu", "complete", "ids", "tests", "references"])
            let format = try members.value("format")
            guard try format.string() == Self.format else { throw format.failure("expected \"\(Self.format)\"") }
            let version = try members.value("version")
            guard try version.int() == Self.version else { throw version.failure("expected \(Self.version)") }
            func optional(_ key: String) throws(EngineError) -> String? {
                let value = try members.value(key)
                return value.isNull ? nil : try value.string()
            }
            var outcomes = [String: Outcome]()
            let ids = try members.value("ids").members(exactly: ["passed", "skipped", "failed"])
            for outcome in Outcome.allCases {
                for id in try ids.value(outcome.name).elements() {
                    let name = try id.string()
                    guard outcomes.updateValue(outcome, forKey: name) == nil else { throw id.failure("\(name) is listed twice") }
                }
            }
            let tests = try members.value("tests").members(exactly: ["passed", "skipped", "failed"])
            func count(_ key: String) throws(EngineError) -> Int {
                let value = try tests.value(key)
                let count = try value.int()
                guard count >= 0 else { throw value.failure("\(count) is below zero") }
                return count
            }
            var references = [Reference]()
            for element in try members.value("references").elements() {
                let reference = try element.members(exactly: ["file", "sha256", "approved"])
                references.append(Reference(
                    file: try reference.value("file").string(), sha256: try reference.value("sha256").string(),
                    approved: try reference.value("approved").bool()))
            }
            self.init(
                gpu: try optional("gpu"), commit: try optional("commit"), outcomes: outcomes,
                tests: Counts(passed: try count("passed"), skipped: try count("skipped"), failed: try count("failed")),
                references: references)
            let complete = try members.value("complete")
            guard try complete.bool() == isComplete else {
                throw complete.failure("the receipt says \(!isComplete) and its content says \(isComplete)")
            }
        } catch .invalidSceneFile(let path, let reason) {
            throw .invalidReceipt(path: path, reason: reason)
        } catch {
            throw .engine(error)  // cov:allow - the JSON reader throws nothing but invalidSceneFile
        }
    }

    /// The receipt of a test run from its results: a JSON object `{"tests": {"<test name>": "passed" | "skipped"
    /// | "failed"}}`, as the gate writes it from the test runner's report. Anything else is `invalidReceipt`.
    public init(results: Data, gpu: String?, commit: String?) throws(HarnessError) {
        self.init(gpu: gpu, commit: commit)
        do throws(EngineError) {
            let root = SceneValue(json: try SceneJSON.parse([UInt8](results)), path: "")
            let tests = try root.members(exactly: ["tests"]).value("tests").members()
            for name in tests.members.keys.sorted() {
                let value = try tests.value(name)
                guard let outcome = Outcome(name: try value.string()) else {
                    throw value.failure("expected passed, skipped or failed")
                }
                record(test: name, outcome)
            }
        } catch .invalidSceneFile(let path, let reason) {
            throw .invalidReceipt(path: "results: \(path)", reason: reason)
        } catch {
            throw .engine(error)  // cov:allow - the JSON reader throws nothing but invalidSceneFile
        }
    }
}
