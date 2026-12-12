import AppKit

let args = CommandLine.arguments
let verbose = args.contains("--debug") || args.contains("--verbose")
let noSynth = args.contains("--no-synth")

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate(verboseConsole: verbose, startWithSynth: !noSynth)
    app.delegate = delegate
    app.run()
}
