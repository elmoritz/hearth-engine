import Foundation
import HearthHarness

/// The headless harness of D22 as a command: the arguments in, one JSON object on standard output, an exit code
/// out. Everything it does is `HarnessTool.run`.
@main
enum HarnessCommand {
    /// The tool's answer to a process's command line: its own name first, then the tool's arguments.
    static func run(_ commandLine: [String], gpu: HarnessGPU.Availability = HarnessGPU.current) async -> HarnessResult {
        await HarnessTool.run(Array(commandLine.dropFirst()), gpu: gpu)
    }

    // cov:allow - the process's entry: it exits, so no test returns from it
    static func main() async {
        let result = await run(CommandLine.arguments)  // cov:allow - the process's entry
        FileHandle.standardOutput.write(result.output)  // cov:allow - the process's entry
        exit(result.exitCode)  // cov:allow - the process's entry
    }
}
