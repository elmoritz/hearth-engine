import HearthEngine

/// Every way the frame report and the harness tool refuse a request. Each has a stable `code`, the tool's
/// `error.code`, and decides the tool's exit code: 1 when what was asked failed, 2 for a usage error or input
/// that cannot be read, 3 when a GPU is needed and there is none (E-RPT-9).
public enum HarnessError: Error, Sendable, Equatable {
    /// Bytes that are not a frame report of their version, or a report that cannot be written: `path` names the
    /// value (`intended.drawables[3].mapId`) or the byte where the text stops being JSON.
    case invalidReport(path: String, reason: String)
    /// A report of a version this build does not read (`FrameReport.supportedVersions`).
    case unsupportedReportVersion(Int)
    /// An id map or an image whose size is not the report's target.
    case sizeMismatch(width: Int, height: Int, expectedWidth: Int, expectedHeight: Int)
    /// An id map holds an id the report has no drawable for.
    case unknownMapID(Int)
    /// A pixel, or every pixel of a region, lies outside the target. The text says which.
    case outsideTarget(String)
    /// A report holds no drawable of this id.
    case unknownID(String)
    /// The command line is not one the tool takes. The text says why.
    case usage(String)
    /// The command needs a Metal device and this process has none.
    case noGPU
    /// A file that could not be read. The text is its name and the system's reason.
    case readFailed(String)
    /// A file or directory that could not be written.
    case writeFailed(String)
    /// A texture name of a scene file that would leave the textures directory.
    case unsafeTextureName(String)
    /// A difference over its tier's tolerance. The text holds the measured values.
    case differenceOverTolerance(String)
    /// `verify` found checks that failed. Their names, in the order checked.
    case verificationFailed([String])
    /// What the engine refused: a scene file, a frame, a texture.
    case engine(EngineError)
    /// What a comparison or the reference store refused.
    case golden(GoldenError)
    /// A file that is not a PNG the harness wrote: its name and why the reader refused it.
    case png(String, PNGFault)
    /// Bytes that are not a receipt, or not the results of a test run: `path` names the value.
    case invalidReceipt(path: String, reason: String)
    /// The done-check rejects a receipt (E-PROOF-2). The text says why and quotes the ids it is about.
    case receiptIncomplete(String)
    /// A stored reference that no approval record carries the hash of, where approval was required (E-PROOF-1).
    /// The text names each file and why.
    case referenceNotApproved(String)
    /// The conversion of an art export into the oracle tier was refused (E-CORPUS-3): the export is not the one
    /// the tier is pinned to, or the tier's listing asks for something the export does not vouch for.
    case oracle(OracleFault)

    public var code: String {
        switch self {
        case .invalidReport: "invalidReport"
        case .unsupportedReportVersion: "unsupportedReportVersion"
        case .sizeMismatch: "sizeMismatch"
        case .unknownMapID: "unknownMapID"
        case .outsideTarget: "outsideTarget"
        case .unknownID: "unknownID"
        case .usage: "usage"
        case .noGPU: "noGPU"
        case .readFailed: "readFailed"
        case .writeFailed: "writeFailed"
        case .unsafeTextureName: "unsafeTextureName"
        case .differenceOverTolerance: "differenceOverTolerance"
        case .verificationFailed: "verificationFailed"
        case .engine: "engine"
        case .golden: "golden"
        case .png: "png"
        case .invalidReceipt: "invalidReceipt"
        case .receiptIncomplete: "receiptIncomplete"
        case .referenceNotApproved: "referenceNotApproved"
        case .oracle: "oracle"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .noGPU:
            3
        case .usage, .readFailed, .writeFailed, .unsafeTextureName, .invalidReport, .unsupportedReportVersion, .png,
            .invalidReceipt, .oracle:
            2
        case .engine(.invalidSceneFile), .engine(.unsupportedSceneVersion):
            2
        case .golden(.evidenceName), .golden(.referenceReadFailed), .golden(.unreadableReference):
            2
        case .sizeMismatch, .unknownMapID, .outsideTarget, .unknownID, .differenceOverTolerance, .verificationFailed,
            .engine, .golden, .receiptIncomplete, .referenceNotApproved:
            1
        }
    }

    public var message: String {
        switch self {
        case .invalidReport(let path, let reason): "invalid frame report at \(path): \(reason)"
        case .unsupportedReportVersion(let version): "unsupported frame report version \(version)"
        case .sizeMismatch(let width, let height, let expectedWidth, let expectedHeight):
            "\(width)x\(height) where the target is \(expectedWidth)x\(expectedHeight)"
        case .unknownMapID(let id): "the id map holds id \(id), which the report has no drawable for"
        case .outsideTarget(let what): "\(what) is outside the target"
        case .unknownID(let id): "the report holds no drawable '\(id)'"
        case .usage(let why): "usage: \(why)"
        case .noGPU: "this command needs a Metal device and there is none"
        case .readFailed(let what): "cannot read \(what)"
        case .writeFailed(let what): "cannot write \(what)"
        case .unsafeTextureName(let name): "texture name '\(name)' leaves the textures directory"
        case .differenceOverTolerance(let values): "the difference is over the tolerance: \(values)"
        case .verificationFailed(let checks): "failed checks: \(checks.joined(separator: ", "))"
        case .engine(let error): "\(error)"
        case .golden(let error): "\(error)"
        case .png(let file, let fault): "\(file) is not a PNG the harness wrote: \(fault)"
        case .invalidReceipt(let path, let reason): "invalid receipt at \(path): \(reason)"
        case .receiptIncomplete(let why): "the receipt is rejected: \(why)"
        case .referenceNotApproved(let which): "not approved: \(which)"
        case .oracle(let fault): "the oracle tier is not vendored: \(fault.message)"
        }
    }

    /// Runs `body`, rethrowing what the engine refuses as `.engine`, and a refusal of the shared JSON reader as
    /// `.invalidReport` with its path.
    static func reading<T>(_ body: () throws(EngineError) -> T) throws(HarnessError) -> T {
        do {
            return try body()
        } catch .invalidSceneFile(let path, let reason) {
            throw .invalidReport(path: path, reason: reason)
        } catch {
            throw .engine(error)  // cov:allow - the JSON reader and the spellings throw nothing but invalidSceneFile
        }
    }

    /// Runs `body`, rethrowing what the engine refuses as `.engine`.
    static func engine<T>(_ body: () throws(EngineError) -> T) throws(HarnessError) -> T {
        do {
            return try body()
        } catch {
            throw .engine(error)
        }
    }
}
