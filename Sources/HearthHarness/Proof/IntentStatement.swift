import HearthEngine

/// What a scene is meant to show, as a statement a frame report can be held to (D22 rule 4, E-PROOF-4).
///
/// A scene carries a list of these (`HarnessScene.intent`). A statement is evaluated against a `FrameReport` and
/// nothing else: it holds, it fails (and the failure quotes the statement, `text`), or it could not be evaluated
/// because it needs the observed half of a report that has none. Not evaluated is not held.
public enum IntentStatement: Sendable, Equatable {
    /// The first drawable is drawn after the second (its `mapId` is the greater), and where the frame was
    /// observed it hides at least one pixel of it. Ids are the report's: `sprite:2`, `quad:0`.
    case inFront(String, of: String)
    /// At least one pixel of the id map names the drawable. Needs the observed half.
    case visible(String)
    /// Every pixel of the rectangle is within `tolerance` of the colour on every channel, in framebuffer bytes.
    /// Reads the region the report measured there (`observed.regions`); needs the observed half.
    case regionColor(x: Int, y: Int, width: Int, height: Int, RGBA8, tolerance: Int)
    /// The scene costs at most this many draw calls, the final stage not counted (`intended.sceneDraws`).
    case draws(atMost: Int)

    public enum Verdict: Sendable, Equatable {
        case holds
        /// The statement is false. The text starts with the statement and says what the report shows.
        case fails(String)
        /// The report cannot say. The text starts with the statement and says what is missing.
        case unevaluated(String)
    }

    /// The statement as a sentence: what a failure quotes.
    public var text: String {
        switch self {
        case .inFront(let front, let back): "\(front) is in front of \(back)"
        case .visible(let id): "\(id) is visible"
        case .regionColor(let x, let y, let width, let height, let color, let tolerance):
            "region \(x),\(y) \(width)x\(height) is \(Self.spelled(color)) within \(tolerance)"
        case .draws(let limit): "at most \(limit) scene draws"
        }
    }

    /// Whether the report bears the statement out.
    public func evaluate(_ report: FrameReport) -> Verdict {
        func fails(_ why: String) -> Verdict { .fails("\(text): \(why)") }
        func unevaluated(_ why: String) -> Verdict { .unevaluated("\(text): \(why)") }
        switch self {
        case .draws(let limit):
            let draws = report.intended.sceneDraws
            return draws <= limit ? .holds : fails("the scene costs \(draws)")
        case .inFront(let front, let back):
            guard let above = report.entry(id: front) else { return fails("the report holds no drawable '\(front)'") }
            guard let below = report.entry(id: back) else { return fails("the report holds no drawable '\(back)'") }
            guard above.mapId > below.mapId else { return fails("\(front) is drawn before \(back)") }
            guard report.observed != nil else { return .holds }
            let hidden = report.observation(id: back)?.hiddenBy.contains { $0.id == front } ?? false
            return hidden ? .holds : fails("\(front) hides no pixel of \(back)")
        case .visible(let id):
            guard report.entry(id: id) != nil else { return fails("the report holds no drawable '\(id)'") }
            guard let seen = report.observation(id: id) else { return unevaluated("the report has no observed half") }
            return seen.visiblePixels >= 1 ? .holds : fails("no pixel of the id map names \(id)")
        case .regionColor(let x, let y, let width, let height, let color, let tolerance):
            guard let observed = report.observed else { return unevaluated("the report has no observed half") }
            let found = observed.regions.first { $0.x == x && $0.y == y && $0.width == width && $0.height == height }
            guard let region = found else { return unevaluated("the report measured no such region") }
            let wanted = [color.r, color.g, color.b, color.a]
            let least = [region.min.r, region.min.g, region.min.b, region.min.a]
            let most = [region.max.r, region.max.g, region.max.b, region.max.a]
            for channel in 0..<4 {
                let far = max(abs(Int(least[channel]) - Int(wanted[channel])), abs(Int(most[channel]) - Int(wanted[channel])))
                if far > tolerance {
                    return fails("its colours run from \(Self.spelled(region.min)) to \(Self.spelled(region.max))")
                }
            }
            return .holds
        }
    }

    /// A colour as `#RRGGBBAA`.
    static func spelled(_ color: RGBA8) -> String {
        let digits = Array("0123456789ABCDEF")
        return "#" + [color.r, color.g, color.b, color.a].map { "\(digits[Int($0 >> 4)])\(digits[Int($0 & 15)])" }.joined()
    }
}

extension FrameReport {
    /// Each statement with its verdict, in the order given.
    public func verdicts(of statements: [IntentStatement]) -> [(statement: IntentStatement, verdict: IntentStatement.Verdict)] {
        statements.map { ($0, $0.evaluate(self)) }
    }
}
