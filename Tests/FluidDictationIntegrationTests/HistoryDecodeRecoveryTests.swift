@testable import FluidVoice_Debug
import Foundation
import XCTest

@MainActor
final class HistoryDecodeRecoveryTests: XCTestCase {
    private static let chatKey = "CommandModeChatSessions"
    private static let fileKey = "FileTranscriptionHistoryEntries"

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "HistoryDecodeRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    func testFileTranscriptionHistoryDecodeRecovery() throws {
        let files = (0..<2).map {
            FileTranscriptionEntry(fileName: "meeting\($0).wav", duration: 60, processingTime: 5, confidence: 0.9, text: "Transcript \($0)")
        }
        var unreadableFile = try self.jsonObject(files[0])
        unreadableFile["id"] = UUID().uuidString
        unreadableFile["confidence"] = NSNull()

        let (fileDefaults, fileSuite) = try self.makeDefaults()
        defer { fileDefaults.removePersistentDomain(forName: fileSuite) }
        fileDefaults.set(try self.jsonArray(files, inserting: unreadableFile), forKey: Self.fileKey)
        let fileStore = FileTranscriptionHistoryStore(defaults: fileDefaults)
        XCTAssertEqual(fileStore.entries, files)
        fileStore.addEntry(TranscriptionResult(
            id: UUID(),
            text: "New transcript",
            confidence: 0.8,
            duration: 10,
            processingTime: 1,
            fileName: "new.wav",
            timestamp: Date(),
            speakerSegments: [],
            speakerLabelingNotice: nil,
            speakerLabelingGaps: []
        ))
        let reloadedFiles = FileTranscriptionHistoryStore(defaults: fileDefaults).entries
        XCTAssertEqual(reloadedFiles.count, 3)
        XCTAssertEqual(Array(reloadedFiles.dropFirst()), files)

        let overflowSource = try self.jsonString(
            FileTranscriptionEntry(fileName: "overflow.wav", duration: 60, processingTime: 5, confidence: 0.9, text: "Overflow")
        )
        let overflowing = overflowSource.replacingOccurrences(of: #""duration":60"#, with: #""duration":1e400"#)
        XCTAssertNotEqual(overflowing, overflowSource)
        XCTAssertNotNil(try? JSONDecoder().decode(FileTranscriptionEntry.self, from: Data(overflowSource.utf8)))

        let (literalDefaults, literalSuite) = try self.makeDefaults()
        defer { literalDefaults.removePersistentDomain(forName: literalSuite) }
        literalDefaults.set(Data(#"""
        [\#(try self.jsonString(files[0])),"junk",null,\#(overflowing),\#(try self.jsonString(files[1], extra: #""futureField":1e400"#))]
        """#.utf8), forKey: Self.fileKey)
        XCTAssertEqual(FileTranscriptionHistoryStore(defaults: literalDefaults).entries, files)

        let (garbageDefaults, garbageSuite) = try self.makeDefaults()
        defer { garbageDefaults.removePersistentDomain(forName: garbageSuite) }
        garbageDefaults.set(Data("not json".utf8), forKey: Self.fileKey)
        XCTAssertTrue(FileTranscriptionHistoryStore(defaults: garbageDefaults).entries.isEmpty)

        let (cleanDefaults, cleanSuite) = try self.makeDefaults()
        defer { cleanDefaults.removePersistentDomain(forName: cleanSuite) }
        let cleanBytes = try JSONEncoder().encode(files)
        cleanDefaults.set(cleanBytes, forKey: Self.fileKey)
        XCTAssertEqual(FileTranscriptionHistoryStore(defaults: cleanDefaults).entries, files)
        XCTAssertEqual(cleanDefaults.data(forKey: Self.fileKey), cleanBytes)
    }

    func testChatHistoryDecodeRecoveryAndScreenshotCleanup() throws {
        let chats = (0..<2).map {
            ChatSession(title: "Chat \($0)", messages: [ChatMessage(role: .user, content: "Hello \($0)")])
        }
        var unreadableChat = try self.jsonObject(chats[0])
        let unreadableChatID = UUID().uuidString
        unreadableChat["id"] = unreadableChatID
        var messages = try XCTUnwrap(unreadableChat["messages"] as? [[String: Any]])
        messages[0]["stepType"] = "stepFromANewerVersion"
        unreadableChat["messages"] = messages

        let (chatDefaults, chatSuite) = try self.makeDefaults()
        defer { chatDefaults.removePersistentDomain(forName: chatSuite) }
        chatDefaults.set(try self.jsonArray(chats, inserting: unreadableChat), forKey: Self.chatKey)
        chatDefaults.set(unreadableChatID, forKey: "CommandModeCurrentChatID")
        let chatStore = ChatHistoryStore(defaults: chatDefaults)
        XCTAssertEqual(chatStore.sessions.map(\.id), chats.map(\.id))
        XCTAssertTrue(chats.contains { $0.id == chatStore.currentChatID })
        let savedChats = try JSONDecoder().decode([ChatSession].self, from: chatDefaults.data(forKey: Self.chatKey) ?? Data())
        XCTAssertEqual(savedChats.map(\.id), chats.map(\.id))

        let (cleanDefaults, cleanSuite) = try self.makeDefaults()
        defer { cleanDefaults.removePersistentDomain(forName: cleanSuite) }
        let cleanBytes = try JSONEncoder().encode(chats)
        cleanDefaults.set(cleanBytes, forKey: Self.chatKey)
        cleanDefaults.set(chats[1].id, forKey: "CommandModeCurrentChatID")
        let cleanStore = ChatHistoryStore(defaults: cleanDefaults)
        XCTAssertEqual(cleanStore.sessions, chats)
        XCTAssertEqual(cleanStore.currentChatID, chats[1].id)
        XCTAssertEqual(cleanDefaults.data(forKey: Self.chatKey), cleanBytes)

        let screenshots = chats.map { chat in
            let path = CommandScreenshots.screenPath(forChat: chat.id)
            FileManager.default.createFile(atPath: path, contents: Data([1]))
            return path
        }
        defer {
            for path in screenshots {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        cleanStore.deleteChat(id: chats[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: screenshots[0]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: screenshots[1]))
        cleanStore.clearCurrentChat()
        XCTAssertFalse(FileManager.default.fileExists(atPath: screenshots[1]))
    }

    private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func jsonString(_ value: some Encodable, extra: String? = nil) throws -> String {
        let text = try XCTUnwrap(String(bytes: JSONEncoder().encode(value), encoding: .utf8))
        guard let extra else { return text }
        return String(text.dropLast()) + "," + extra + "}"
    }

    private func jsonArray(_ values: [some Encodable], inserting unreadable: [String: Any]) throws -> Data {
        var array = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(values)) as? [Any])
        array.insert(unreadable, at: 1)
        return try JSONSerialization.data(withJSONObject: array)
    }
}
