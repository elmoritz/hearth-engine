import HearthEngine
import HearthHarness
import Metal
import QuartzCore
import SwiftUI
import UIKit

// The device runner's shell (HE-133, B-HOST-1): a window with one Metal layer, the pinned peak-wave trace from the
// bundle, and `DeviceRun` from HearthHarness, which decides every number. The shell hosts: it forwards layout and
// scene phase, injects the stopwatch and writes the report. It is built by the gate's `ios` step and tested by
// nothing else; whatever can be wrong in a way a test would catch belongs in HearthHarness.

@main
struct DeviceRunnerApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = RunnerModel()

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .topLeading) {
                MetalSurface(model: model)
                    .ignoresSafeArea()
                Text(model.status)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(Color.black.opacity(0.6))
                    .padding()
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

    @Published var status = "starting"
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
            status = "measuring \(Int(run.configuration.displaySeconds)) s: do not touch the screen"
        } catch let fault as DeviceRunFault {
            status = fault.message
        } catch let fault as MoverTraceFault {
            status = fault.message
        } catch {
            status = "\(error)"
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

    /// The run reached its duration: the report goes to the console, to Documents and to the screen.
    private func finished() {
        guard let run else { return }
        UIApplication.shared.isIdleTimerDisabled = false
        let report = run.report(name: Self.scene, device: DeviceIdentity.current(gpu: gpu))
        let data = report.encoded()
        var lines = report.lines
        print(String(decoding: data, as: UTF8.self))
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
