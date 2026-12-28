import Foundation

// `fluidvoice` ships inside FluidVoice.app/Contents/Helpers. It answers one question and exits:
// no server, no model, no audio. `meet live` stays connected to the app until the meeting ends. The switch that allows it lives in the app's own preferences.

/// Where this program really is, asked of the loader. Not `argv[0]`, which is just "fluidvoice" when
/// it is found through PATH, and not `Bundle.main`, which an environment variable can redirect:
/// either would let the caller choose which app's switch is read.
func realExecutableURL() -> URL {
    var size = UInt32(0)
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return URL(fileURLWithPath: "/") }
    return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
}

let executable = realExecutableURL()

/// The bundle identifier of the app this copy shipped in, so Debug and release builds each read their own switch.
func enclosingAppBundleIdentifier() -> String {
    let infoPlist = executable.deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Info.plist", isDirectory: false)
    if let info = NSDictionary(contentsOf: infoPlist), let identifier = info["CFBundleIdentifier"] as? String {
        return identifier
    }
    return FluidServeMeetings.releaseBundleIdentifier
}

let bundleIdentifier = enclosingAppBundleIdentifier()
func printLine(_ line: String, to stream: FileHandle) {
    stream.write(Data((line + "\n").utf8))
}

let result = FluidServeCommand.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    root: FluidServeMeetings.defaultRoot(),
    accessEnabled: FluidServeMeetings.isAccessEnabled(bundleIdentifier: bundleIdentifier),
    toolPath: executable.path,
    liveSocketPath: FluidServeLive.socketURL(bundleIdentifier: bundleIdentifier).path,
    write: { FileHandle.standardOutput.write(Data($0.utf8)) },
    note: { printLine($0, to: .standardError) }
)
if !result.output.isEmpty {
    printLine(result.output, to: result.exitCode == 0 ? .standardOutput : .standardError)
}

exit(result.exitCode)
