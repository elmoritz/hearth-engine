import Foundation
import HearthHarness

// The headless harness of D22 as a command: the arguments in, one JSON object and an exit code out. Everything
// it does is `HarnessTool.run`, which the tests call in process.
let result = await HarnessTool.run(Array(CommandLine.arguments.dropFirst()))  // cov:allow - the entry point; run is tested in process
FileHandle.standardOutput.write(result.output)  // cov:allow - the entry point
exit(result.exitCode)  // cov:allow - the entry point
