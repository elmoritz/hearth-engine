#if HEARTH_DEBUG_REPORT
/// The frame a `FrameLoop` last presented with `debugRecording` on, as its frame report needs it (HE-89, E-RPT-13):
/// the time it was built for, the description it was planned from, the target it was drawn into and the draw list of
/// the plan that drew it. HearthHarness turns it into a report (`FrameReport(presented:name:view:)`); its fields are
/// the package's. Debug builds only (`HEARTH_DEBUG_REPORT`, E-DBG-4).
public struct DebugFrame: Sendable, Hashable {
    /// The engine time the frame was built for: `presented.time`.
    package let time: EngineTime
    /// The description the host returned for it, as the plan read it.
    package let frame: FrameDescription
    /// The drawable's size and format.
    package let target: RenderTarget
    /// The plan's own recording read beside the description (`DrawList(plan:frame:)`).
    package let drawList: DrawList

    /// The frame the submitter kept, at the engine time the loop built it for.
    init(time: EngineTime, recorded: RecordedFrame) {
        self.time = time
        frame = recorded.frame
        target = recorded.target
        drawList = recorded.drawList
    }
}

/// What the submitter kept of the frame it last submitted while recording: a `DebugFrame` without its time, which
/// is the loop's.
struct RecordedFrame: Sendable, Hashable {
    let frame: FrameDescription
    let target: RenderTarget
    let drawList: DrawList
}

/// Where an armed capture is delivered: once, on the main actor (E-DBG-5).
typealias FrameCaptureHandler = @MainActor (Result<PixelImage, EngineError>) -> Void
#endif
