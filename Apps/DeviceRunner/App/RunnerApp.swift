import HearthEngine
import HearthHarness
import Metal
import QuartzCore
import SwiftUI
import UIKit
import os

// The device runner's shell (HE-133, B-HOST-1): a window with one Metal layer, the pinned peak-wave trace from the
// bundle, and `DeviceRun` from HearthHarness, which decides every number. The shell hosts: it forwards layout and
// scene phase, injects the stopwatch and writes the report. It is built by the gate's `ios` step and tested by
// nothing else; whatever can be wrong in a way a test would catch belongs in HearthHarness. The report goes to the
// device log between its console markers, the status's identifier tells the UI test the run has ended
// (HE-158, E-BENCH-5), and its accessibility value then carries the report for the UI test's carrier test
// (HE-176, E-BENCH-8).

@main
struct DeviceRunnerApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = RunnerModel()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .topLeading) {
                MetalSurface(model: model)
                    .ignoresSafeArea()
                if model.overlay {
                    Text(model.status)
                        .accessibilityIdentifier(model.identifier)
                        .accessibilityValue(model.carrier)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.6))
                        .padding()
                }
            }
            .background(Color.black)
            .onChange(of: phase) { _, phase in
                model.lifecycle(phase)
            }
        }
    }
}

@MainActor
final class RunnerModel: ObservableObject {
    /// The name of the bundled trace and of the scene in the report.
    static let scene = "peak-wave"
    /// The status's identifier when the run cannot start: the UI test stops waiting and fails with the status.
    static let faultIdentifier = "HEARTH-DEVICE-RUN-FAULT"

    @Published var status = "starting"
    /// The status's accessibility identifier: `status` while the run starts and measures, then the end marker or
    /// the fault, which is what the UI test waits for.
    @Published var identifier = "status"
    /// The status's accessibility value: empty until the run ends, then the report's carrier line, which the UI
    /// test's carrier test hands back as its failure (HE-176, E-BENCH-8).
    @Published var carrier = ""
    /// Whether the status is on screen. It leaves the view tree when the run has started, so nothing is composited
    /// over the Metal layer for the warm-up and the measured window (HE-164, D-WAVE-1; pitfall 1.2: chrome over a
    /// Metal view is D-PACE-2's measure, not D-PACE-1's), and comes back when the run ends, before the end marker.
    @Published var overlay = true
    private let log = Logger(subsystem: "dev.hearth.DeviceRunner", category: "report")
    private var run: DeviceRun?
    private var started = false
    private var gpu = ""
    /// The last layout the view reported, kept for a run that starts after it.
    private var laidOut: (size: CGSize, scale: CGFloat)?

    /// Starts the run on the view's layer, once.
    func start(on layer: CAMetalLayer) {
        guard !started else { return }
        started = true
        Task {
            await begin(on: layer)
        }
    }

    private func begin(on layer: CAMetalLayer) async {
        guard let url = Bundle.main.url(forResource: Self.scene, withExtension: "json") else {
            status = "the trace is not in the bundle"
            identifier = Self.faultIdentifier
            return
        }
        let device = MTLCreateSystemDefaultDevice()
        gpu = device?.name ?? ""
        do {
            let trace = try MoverTrace(data: try Data(contentsOf: url))
            status = "warming up and timing the sort"
            // The one clock read of the runner: the host's stopwatch, handed to the run. It measures CPU and sort
            // time and never reaches a frame; the engine and the harness read no clock (invariant 1).
            let run = try await DeviceRun.start(
                layer: layer, device: device, trace: trace, stopwatch: { DispatchTime.now().uptimeNanoseconds })
            run.onFinished = { [weak self] in
                self?.finished()
            }
            self.run = run
            if let laidOut {
                run.layoutChanged(size: laidOut.size, scale: laidOut.scale)
            }
            UIApplication.shared.isIdleTimerDisabled = true
            // Hidden as the warm-up begins, so taking it away is drawn in the warm-up and not in a measured frame.
            overlay = false
        } catch let fault as DeviceRunFault {
            status = fault.message
            identifier = Self.faultIdentifier
        } catch let fault as MoverTraceFault {
            status = fault.message
            identifier = Self.faultIdentifier
        } catch {
            status = "\(error)"
            identifier = Self.faultIdentifier
        }
    }

    func layout(size: CGSize, scale: CGFloat) {
        laidOut = (size, scale)
        run?.layoutChanged(size: size, scale: scale)
    }

    func lifecycle(_ phase: ScenePhase) {
        switch phase {
        case .active: run?.loop?.lifecycle = .active
        case .inactive: run?.loop?.lifecycle = .inactive
        case .background: run?.loop?.lifecycle = .background
        @unknown default: break
        }
    }

    /// The run reached its duration: the report goes to the device log between its markers, one message per line,
    /// to Documents and to the screen, its carrier line to the status's accessibility value, the status back on
    /// screen, and then the status names the end marker.
    private func finished() {
        guard let run else { return }
        UIApplication.shared.isIdleTimerDisabled = false
        let report = run.report(name: Self.scene, device: DeviceIdentity.current(gpu: gpu))
        let data = report.encoded()
        var lines = report.lines
        for line in report.consoleLines {
            log.notice("\(line, privacy: .public)")
        }
        if let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let file = folder.appendingPathComponent("device-run.json")
            do {
                try data.write(to: file, options: .atomic)
                lines.append("written: Documents/device-run.json")
            } catch {
                lines.append("not written: \(error.localizedDescription)")
            }
        }
        status = lines.joined(separator: "\n")
        carrier = report.carrierMessage
        overlay = true
        identifier = DeviceRunReport.consoleEnd
    }
}

struct MetalSurface: UIViewRepresentable {
    let model: RunnerModel

    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        view.model = model
        return view
    }

    func updateUIView(_ view: MetalView, context: Context) {}
}

/// A view whose layer is the `CAMetalLayer` the frame loop draws into.
final class MetalView: UIView {
    weak var model: RunnerModel?

    override class var layerClass: AnyClass { CAMetalLayer.self }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let model, let layer = layer as? CAMetalLayer, window != nil else { return }
        let scale = traitCollection.displayScale
        contentScaleFactor = scale
        model.start(on: layer)
        model.layout(size: bounds.size, scale: scale)
    }
}
