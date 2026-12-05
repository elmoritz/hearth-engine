import Foundation
import HearthEngine

/// The published JSON Schema of the frame report (`frame-report-3.schema.json`, a resource of this target and
/// the one copy; `docs/schema/frame-report.md` describes it; `frame-report-1.schema.json` and `-2` beside it are
/// the versions before), and a validator for the part of JSON Schema it uses (E-RPT-1).
///
/// The validator implements `type`, `enum`, `const`, `required`, `properties`, `additionalProperties: false`,
/// `items`, `minItems`, `maxItems`, `minProperties`, `maxProperties`, `minimum`, `maximum`, `anyOf` and `$ref`
/// into `#/$defs`. A schema that uses any other keyword is an error, not a pass: what is not checked is not
/// accepted.
public enum ReportSchema {
    /// The definitions a document can be held to: the report itself, its summary, a command's output.
    public enum Definition: String, Sendable, CaseIterable {
        case report
        case summary
        case toolOutput
    }

    /// Keywords that say nothing about an instance.
    static let annotations: Set<String> = ["$schema", "$id", "title", "description", "$defs"]

    /// The keywords the validator implements, in the order it applies them: by their UTF-8 bytes.
    static let keywords = [
        "$ref", "additionalProperties", "anyOf", "const", "enum", "items", "maxItems", "maxProperties", "maximum", "minItems",
        "minProperties", "minimum", "properties", "required", "type",
    ]

    /// Every keyword a schema may hold.
    static let known = Set(keywords).union(annotations)

    /// The bytes of the schema file of `version`: the version this build writes, or an earlier one it still
    /// reads. Throws `unsupportedReportVersion` for any other.
    public static func data(version: Int = FrameReport.version) throws(HarnessError) -> Data {
        guard FrameReport.supportedVersions.contains(version) else { throw .unsupportedReportVersion(version) }
        let name = "frame-report-\(version).schema"
        guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
            throw .readFailed("\(name).json: not in the bundle")  // cov:allow - the resource ships with the target
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw .readFailed("\(url.lastPathComponent): \(error.localizedDescription)")  // cov:allow - a bundled resource reads
        }
    }

    /// Holds `document` (JSON bytes) to the published schema: the report, or one of its other definitions.
    /// Throws `invalidReport` with the path of the first value that does not conform.
    public static func validate(_ document: Data, as definition: Definition = .report) throws(HarnessError) {
        let schema = try parse(try data())
        try validate(document, as: definition, schema: schema)
    }

    static func validate(_ document: Data, as definition: Definition, schema: SceneJSON) throws(HarnessError) {
        let instance = try parse(document)
        var rule = schema
        if definition != .report {
            rule = .object(["$ref": .string("#/$defs/\(definition.rawValue)")])
        }
        try validate(instance, rule, root: schema, path: "")
    }

    static func parse(_ bytes: Data) throws(HarnessError) -> SceneJSON {
        try HarnessError.reading { () throws(EngineError) in try SceneJSON.parse([UInt8](bytes)) }
    }

    private static func failure(_ path: String, _ reason: String) -> HarnessError {
        .invalidReport(path: path.isEmpty ? "file" : path, reason: reason)
    }

    /// The JSON Schema type names `instance` has: an integer is also a number.
    static func types(of instance: SceneJSON) -> Set<String> {
        switch instance {
        case .object: ["object"]
        case .array: ["array"]
        case .string: ["string"]
        case .bool: ["boolean"]
        case .null: ["null"]
        case .number(let text): text.contains(where: { ".eE".contains($0) }) ? ["number"] : ["number", "integer"]
        }
    }

    /// Whether two JSON values are equal as JSON Schema compares them: numbers by value.
    static func equal(_ a: SceneJSON, _ b: SceneJSON) -> Bool {
        if case .number(let x) = a, case .number(let y) = b {
            return Double(x) == Double(y)
        }
        return a == b
    }

    static func validate(_ instance: SceneJSON, _ schema: SceneJSON, root: SceneJSON, path: String) throws(HarnessError) {
        guard case .object(let rules) = schema else { throw failure(path, "the schema here is not an object") }
        // A keyword the validator does not know is refused before anything is checked.
        if let foreign = rules.keys.filter({ !known.contains($0) }).min(by: SceneJSON.keyPrecedes) {
            throw failure(path, "the schema uses \"\(foreign)\" in a form the validator does not implement")
        }
        // In one order, the keywords' byte order, so the first refusal of a document is always the same one.
        for keyword in keywords {
            guard let rule = rules[keyword] else { continue }
            switch (keyword, rule) {
            case ("$ref", .string(let reference)):
                let prefix = "#/$defs/"
                guard reference.hasPrefix(prefix), case .object(let top) = root, case .object(let definitions)? = top["$defs"],
                    let target = definitions[String(reference.dropFirst(prefix.count))]
                else { throw failure(path, "the schema refers to \(reference), which it does not define") }
                try validate(instance, target, root: root, path: path)
            case ("type", .string(let name)):
                guard types(of: instance).contains(name) else { throw failure(path, "expected \(name)") }
            case ("type", .array(let names)):
                let allowed = names.compactMap { name -> String? in
                    if case .string(let text) = name { text } else { nil }
                }
                guard !types(of: instance).isDisjoint(with: allowed) else {
                    throw failure(path, "expected one of \(allowed.joined(separator: ", "))")
                }
            case ("enum", .array(let values)):
                guard values.contains(where: { equal($0, instance) }) else { throw failure(path, "not one of the values allowed") }
            case ("const", _):
                guard equal(rule, instance) else { throw failure(path, "not the value required") }
            case ("required", .array(let keys)):
                guard case .object(let members) = instance else { continue }
                for case .string(let key) in keys where members[key] == nil {
                    throw failure(path.isEmpty ? key : "\(path).\(key)", "missing")
                }
            case ("properties", .object(let properties)):
                guard case .object(let members) = instance else { continue }
                for key in members.keys.sorted(by: SceneJSON.keyPrecedes) {
                    if let member = members[key], let property = properties[key] {
                        try validate(member, property, root: root, path: path.isEmpty ? key : "\(path).\(key)")
                    }
                }
            case ("additionalProperties", .bool(false)):
                guard case .object(let members) = instance else { continue }
                var known = Set<String>()
                if case .object(let properties)? = rules["properties"] {
                    known = Set(properties.keys)
                }
                if let extra = members.keys.filter({ !known.contains($0) }).min(by: SceneJSON.keyPrecedes) {
                    throw failure(path.isEmpty ? extra : "\(path).\(extra)", "unknown key")
                }
            case ("items", _):
                guard case .array(let elements) = instance else { continue }
                for (index, element) in elements.enumerated() {
                    try validate(element, rule, root: root, path: "\(path)[\(index)]")
                }
            case ("minItems", .number(let text)), ("maxItems", .number(let text)):
                guard case .array(let elements) = instance, let limit = Int(text) else { continue }
                guard keyword == "minItems" ? elements.count >= limit : elements.count <= limit else {
                    throw failure(path, "\(elements.count) elements where \(keyword) is \(limit)")
                }
            case ("minProperties", .number(let text)), ("maxProperties", .number(let text)):
                guard case .object(let members) = instance, let limit = Int(text) else { continue }
                guard keyword == "minProperties" ? members.count >= limit : members.count <= limit else {
                    throw failure(path, "\(members.count) members where \(keyword) is \(limit)")
                }
            case ("minimum", .number(let text)), ("maximum", .number(let text)):
                guard case .number(let value) = instance, let number = Double(value), let limit = Double(text) else { continue }
                guard keyword == "minimum" ? number >= limit : number <= limit else {
                    throw failure(path, "\(value) where \(keyword) is \(text)")
                }
            case ("anyOf", .array(let choices)):
                var matched = false
                // The refusal of a choice that failed below this value says more than "none matched".
                var deeper: HarnessError?
                for choice in choices where !matched {
                    do throws(HarnessError) {
                        try validate(instance, choice, root: root, path: path)
                        matched = true
                    } catch {
                        // A schema that cannot be read is an error of its own, not a choice that did not match.
                        guard case .invalidReport(let place, let reason) = error, !reason.hasPrefix("the schema") else { throw error }
                        if deeper == nil, place != (path.isEmpty ? "file" : path) {
                            deeper = error
                        }
                    }
                }
                guard matched else { throw deeper ?? failure(path, "matches none of the forms allowed") }
            default:
                throw failure(path, "the schema uses \"\(keyword)\" in a form the validator does not implement")
            }
        }
    }
}
