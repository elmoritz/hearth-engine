#if HEARTH_DEBUG_REPORT
import HearthEngine

extension FrameReport {
    /// Debug builds only (HE-89, E-RPT-13): the report of the frame a running host's `FrameLoop` presented with
    /// `debugRecording` on, from its `debugFrame`. The intended half is the one `hearth-harness report` gives for
    /// the same frame and target, byte for byte; `scene.source` is `live`, `scene.time` the frame's engine time and
    /// `scene.sha256` the hash of the frame as a scene file of the view `view`. There is no observed half: a frame on
    /// screen has no id map. A host serialises it with `encoded()`, asks it with `entries(atX:y:)` and the other
    /// queries, and picks through `presented.picking`, which is the same frame's.
    ///
    /// Throws `HarnessError.engine` with what the scene file refuses: a frame it cannot hold, or an empty `view`.
    public init(presented: DebugFrame, name: String, view: String) throws(HarnessError) {
        let scene = try FrameReport.scene(
            name: name, view: view, source: .live, time: presented.time.seconds, target: presented.target,
            frame: presented.frame)
        self.init(scene: scene, intended: IntendedReport(presented.drawList, target: presented.target))
    }
}
#endif
