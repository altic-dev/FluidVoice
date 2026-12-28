import Darwin
import Foundation
import NIOCore
import NIOPosix

/// Feeds `fluidvoice meet live` over a Unix socket only this user can open. Independent of the local
/// API, so the command works with that server off. Live text stays in memory and is never written to disk.
@MainActor
final class MeetingLiveSocketServer {
    static let shared = MeetingLiveSocketServer()

    private var task: Task<Void, Never>?

    func start() {
        guard self.task == nil else { return }
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? FluidServeMeetings.releaseBundleIdentifier
        let path = FluidServeLive.socketURL(bundleIdentifier: bundleIdentifier).path
        // Checked for the whole stream, so turning sharing off also stops a stream already running.
        let stream = MeetingLiveEventStream(
            provider: MeetingCoordinatorLiveTranscriptProvider(),
            isAllowed: { FluidServeMeetings.isAccessEnabled(bundleIdentifier: bundleIdentifier) == true }
        )
        self.task = Task {
            do {
                try await Self.run(path: path, stream: stream)
            } catch is CancellationError {
            } catch {
                DebugLogger.shared.error("Live transcript socket failed: \(error)", source: "MeetingLiveSocketServer")
            }
        }
    }

    /// The socket file stays behind: a newer instance may already own that path, and the command
    /// treats a socket nobody answers as "not running".
    func stop() {
        self.task?.cancel()
        self.task = nil
    }

    nonisolated static func run(
        path: String,
        stream: MeetingLiveEventStream,
        onListening: @Sendable () -> Void = {}
    ) async throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(self.bindPrivateSocket(at: path)) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }
        try await server.executeThenClose { clients in
            onListening()
            try await withThrowingDiscardingTaskGroup { group in
                for try await client in clients {
                    // One client going away must not stop the others.
                    group.addTask { try? await self.serve(client, stream: stream) }
                }
            }
        }
    }

    /// Does not listen yet, so nobody can connect until the file is private.
    nonisolated static func bindPrivateSocket(at path: String) throws -> Int32 {
        let files = FileManager.default
        let existing = try? files.attributesOfItem(atPath: path)
        if existing?[.type] as? FileAttributeType == .typeSocket {
            try files.removeItem(atPath: path)
        }
        let descriptor = try FluidServeLive.openSocket(at: path, Darwin.bind).get()
        do {
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch {
            close(descriptor)
            throw error
        }
        return descriptor
    }

    private nonisolated static func serve(
        _ client: NIOAsyncChannel<ByteBuffer, ByteBuffer>,
        stream: MeetingLiveEventStream
    ) async throws {
        try await client.executeThenClose { inbound, outbound in
            try await withThrowingTaskGroup(of: Void.self) { group in
                // Clients send nothing; this ends when the client disconnects.
                group.addTask { for try await _ in inbound {} }
                group.addTask {
                    let outcome = try await stream.run { events in
                        guard !events.isEmpty else { return }
                        var buffer = ByteBuffer()
                        for event in events {
                            try buffer.writeBytes(LocalAPI.encoder.encode(event))
                            buffer.writeString("\n")
                        }
                        try await outbound.write(buffer)
                    }
                    let refusal: FluidServeLive.Refusal? = switch outcome {
                    case .ended: nil
                    case .noMeeting: .noMeeting
                    case .notAllowed: .notShared
                    }
                    if let refusal { try await outbound.write(ByteBuffer(string: refusal.line + "\n")) }
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        }
    }
}
