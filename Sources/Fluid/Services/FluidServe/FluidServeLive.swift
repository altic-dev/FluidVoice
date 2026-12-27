import Darwin
import Foundation

/// The `fluidvoice meet live` side of the app's live transcript socket. The app sends one JSON
/// object per line, in the format of `MeetingLiveEvent`.
nonisolated enum FluidServeLive {
    /// Sent instead of events when there is nothing to stream or no permission to.
    enum Refusal: String {
        case noMeeting
        case notShared

        var line: String {
            "{\"code\":\"\(self.rawValue)\",\"type\":\"refused\"}"
        }
    }

    /// Named after the app, so Debug and release builds do not answer for each other.
    static func socketURL(bundleIdentifier: String) -> URL {
        FluidServeMeetings.defaultRoot().deletingLastPathComponent()
            .appendingPathComponent("live-\(bundleIdentifier).sock", isDirectory: false)
    }

    /// Blocks until the meeting ends, passing text to `write` as it arrives.
    static func stream(
        socketPath: String,
        json: Bool,
        write: (String) -> Void,
        note: (String) -> Void
    ) -> FluidServeCommand.Result {
        let descriptor: Int32
        switch self.openSocket(at: socketPath, Darwin.connect) {
        case let .success(value): descriptor = value
        case let .failure(error): return .failure(self.explanation(for: error.code))
        }
        defer { close(descriptor) }

        var printer = FluidServeLivePrinter()
        func output(_ text: String) {
            if !text.isEmpty { write(text) }
        }
        defer { output(printer.finish(now: self.uptime())) }

        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            if poll(&ready, 1, 200) == 0 {
                output(printer.advance(now: self.uptime()))
                continue
            }
            let count = read(descriptor, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                return .failure("FluidVoice closed the live transcript before the meeting ended.")
            }
            pending.append(contentsOf: chunk[..<count])
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let line = Data(pending[..<newline])
                pending = Data(pending[(newline + 1)...])
                guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let type = event["type"] as? String
                else { return .failure("FluidVoice sent something this command does not understand. Update FluidVoice.") }

                if type == "refused" { return self.refusal(event["code"] as? String) }
                if json {
                    output((String(bytes: line, encoding: .utf8) ?? "") + "\n")
                } else if type == "status", let state = event["state"] as? String, let reason = event["reason"] as? String {
                    output(printer.closeLine())
                    note("Live captions \(state): \(reason)")
                } else {
                    output(self.text(for: event, type: type, printer: &printer))
                }
                if type == "ended" { return FluidServeCommand.Result(output: "", exitCode: 0) }
            }
        }
    }

    private static func text(for event: [String: Any], type: String, printer: inout FluidServeLivePrinter) -> String {
        guard let id = event["id"] as? String else { return "" }
        if type == "discarded" { return printer.discard(id: id, now: self.uptime()) }
        guard type == "partial" || type == "utterance",
              let text = event["text"] as? String,
              let start = event["start"] as? Double
        else { return "" }
        return printer.update(
            id: id,
            speaker: (event["speaker"] as? String)?.capitalized ?? "Unknown speaker",
            start: start,
            text: text,
            isFinal: type == "utterance",
            now: self.uptime()
        )
    }

    private static func refusal(_ code: String?) -> FluidServeCommand.Result {
        switch code.flatMap(Refusal.init(rawValue:)) {
        case .noMeeting: .failure("No meeting is being recorded.")
        case .notShared: .failure(FluidServeMeetings.ReadError.accessOff.localizedDescription, code: 2)
        case nil: .failure("FluidVoice refused to share the live transcript.")
        }
    }

    private static func uptime() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// `attach` is `connect` for the command and `bind` for the app.
    static func openSocket(
        at path: String,
        _ attach: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Result<Int32, POSIXError> {
        func failure(_ code: Int32) -> Result<Int32, POSIXError> {
            .failure(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO))
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return failure(ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            bytes.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return failure(errno) }
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                attach(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status == 0 else {
            let code = errno
            close(descriptor)
            return failure(code)
        }
        return .success(descriptor)
    }

    private static func explanation(for code: POSIXErrorCode) -> String {
        switch code {
        case .ENOENT, .ECONNREFUSED:
            "FluidVoice is not running, or this version does not share live transcripts. Open FluidVoice and start a meeting."
        case .EPERM, .EACCES:
            "Could not connect to FluidVoice. If a sandbox is running this command, allow it to connect to the app."
        default:
            "Could not connect to FluidVoice: \(String(cString: strerror(code.rawValue)))."
        }
    }
}
