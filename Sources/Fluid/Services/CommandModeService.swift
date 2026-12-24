import Combine
import Foundation

@MainActor
final class CommandModeService: ObservableObject {
    @Published var conversationHistory: [Message] = []
    @Published var isProcessing = false
    @Published var pendingCommand: PendingCommand? = nil
    @Published var currentStep: AgentStep? = nil
    @Published var streamingText: String = "" // Real-time streaming text for UI
    @Published var streamingThinkingText: String = "" // Real-time thinking tokens for UI
    @Published private(set) var currentChatID: String?

    private let terminalService = TerminalService()
    private let chatStore = ChatHistoryStore.shared
    private var pendingVoiceCommandCancellation: (commandID: String, requestStartIndex: Int, isOutputValid: @MainActor () -> Bool)?
    private var currentTurnCount = 0
    private let maxTurns = 20

    /// Flag to enable notch output display
    var enableNotchOutput: Bool = true

    // Streaming UI update throttling - adaptive rate based on content length
    private var lastUIUpdate: CFAbsoluteTime = 0
    private var lastThinkingUIUpdate: CFAbsoluteTime = 0
    private var streamingBuffer: [String] = [] // Buffer tokens instead of string concat
    private var thinkingBuffer: [String] = [] // Buffer thinking tokens

    // MARK: - Initialization

    init() {
        // Load current chat from store
        self.loadCurrentChatFromStore()
    }

    private var shouldSyncCommandNotchState: Bool {
        self.enableNotchOutput && NotchOverlayManager.shared.shouldSyncCommandConversationToNotch
    }

    private func loadCurrentChatFromStore() {
        if let session = chatStore.currentSession {
            self.currentChatID = session.id
            self.conversationHistory = session.messages.map { self.chatMessageToMessage($0) }
            self.syncToNotchState()
        } else {
            // Create new chat if none exists
            let newSession = self.chatStore.createNewChat()
            self.currentChatID = newSession.id
            self.conversationHistory = []
        }
    }

    // MARK: - Agent Step Tracking

    enum AgentStep: Equatable {
        case thinking(String)
        case checking(String)
        case executing(String)
        case verifying(String)
        case completed(Bool)
    }

    // MARK: - Models

    struct Message: Identifiable, Equatable {
        let id = UUID()
        let role: Role
        let content: String
        let thinking: String? // Display-only: AI reasoning tokens (NOT sent to API)
        let toolCall: ToolCall?
        let stepType: StepType
        let timestamp: Date
        let image: CommandImageAttachment?

        enum Role: Equatable {
            case user
            case assistant
            case tool

            var appleRole: AppleIntelligenceTurn.Role {
                switch self {
                case .user: return .user
                case .assistant: return .assistant
                case .tool: return .tool
                }
            }
        }

        enum StepType: Equatable {
            case normal
            case thinking // AI reasoning
            case checking // Pre-flight verification
            case executing // Running command
            case verifying // Post-action check
            case success // Action completed
            case failure // Action failed
        }

        struct ToolCall: Equatable {
            let id: String
            let command: String
            let workingDirectory: String?
            let purpose: String? // Why this command is being run
            var imagePath: String? = nil
            var thoughtSignature: String? = nil
            var thoughtSignatureProviderID: String? = nil
            var thoughtSignatureBaseURL: String? = nil
        }

        init(
            role: Role,
            content: String,
            thinking: String? = nil,
            toolCall: ToolCall? = nil,
            stepType: StepType = .normal,
            image: CommandImageAttachment? = nil
        ) {
            self.role = role
            self.content = content
            self.thinking = thinking
            self.toolCall = toolCall
            self.stepType = stepType
            self.timestamp = Date()
            self.image = image
        }
    }

    struct PendingCommand {
        let id: String
        let command: String
        let workingDirectory: String?
        let purpose: String?
        var imagePath: String? = nil
    }

    // MARK: - Public Methods

    func clearHistory() {
        self.conversationHistory.removeAll()
        self.pendingCommand = nil
        self.pendingVoiceCommandCancellation = nil
        self.currentTurnCount = 0

        // Clear in store as well
        self.chatStore.clearCurrentChat()

        // Also clear notch state
        NotchContentState.shared.clearCommandOutput()
    }

    // MARK: - Chat Management

    /// Get recent chats for dropdown
    func getRecentChats() -> [ChatSession] {
        return self.chatStore.getRecentChats(excludingCurrent: false)
    }

    /// Create a new chat and switch to it
    func createNewChat() {
        // Keep the active conversation until its command has finished or been resolved.
        guard !self.isProcessing, self.pendingCommand == nil else { return }

        // Save current chat first
        self.saveCurrentChat()

        // Create new
        let newSession = self.chatStore.createNewChat()
        self.currentChatID = newSession.id
        self.conversationHistory = []
        self.resetChatTransientState()

        // Clear notch state
        NotchContentState.shared.clearCommandOutput()
        NotchContentState.shared.refreshRecentChats()
    }

    /// Switch to a different chat by ID
    /// Returns false if switching is blocked or the session no longer exists.
    @discardableResult
    func switchToChat(id: String) -> Bool {
        guard !self.isProcessing, self.pendingCommand == nil else { return false }

        // Don't switch to current
        guard id != self.currentChatID else { return true }
        guard self.chatStore.sessions.contains(where: { $0.id == id && !$0.isArchived }) else { return false }

        // Save current chat first
        self.saveCurrentChat()

        // Load the target chat
        guard let session = chatStore.switchToChat(id: id) else { return false }

        self.currentChatID = session.id
        self.conversationHistory = session.messages.map { self.chatMessageToMessage($0) }
        self.resetChatTransientState()

        // Sync to notch state
        self.syncToNotchState()
        NotchContentState.shared.refreshRecentChats()

        return true
    }

    /// Delete current chat and switch to next
    func deleteCurrentChat() {
        guard let id = self.currentChatID else { return }
        self.deleteChat(id: id)
    }

    /// Delete a saved chat, preserving the active conversation when deleting another session.
    @discardableResult
    func deleteChat(id: String) -> Bool {
        guard !self.isProcessing, self.pendingCommand == nil else { return false }
        guard self.chatStore.sessions.contains(where: { $0.id == id }) else { return false }

        let deletesCurrentChat = id == self.currentChatID
        self.chatStore.deleteChat(id: id)

        if deletesCurrentChat {
            self.resetChatTransientState()
            self.loadCurrentChatFromStore()
        }
        NotchContentState.shared.refreshRecentChats()
        return true
    }

    /// Move a conversation out of active history without deleting its messages.
    @discardableResult
    func archiveChat(id: String) -> Bool {
        guard !self.isProcessing, self.pendingCommand == nil else { return false }
        guard self.chatStore.sessions.contains(where: { $0.id == id && !$0.isArchived }),
              self.chatStore.sessions.filter(\.isArchived).count < ChatHistoryStore.maxArchivedChats else { return false }
        let archivesCurrentChat = id == self.currentChatID
        if archivesCurrentChat { self.saveCurrentChat() }
        guard self.chatStore.archiveChat(id: id) else { return false }
        if archivesCurrentChat {
            self.resetChatTransientState()
            self.loadCurrentChatFromStore()
        }
        NotchContentState.shared.refreshRecentChats()
        return true
    }

    /// Return an archived conversation to history without changing the current conversation.
    @discardableResult
    func restoreChat(id: String) -> Bool {
        guard !self.isProcessing, self.pendingCommand == nil else { return false }
        guard self.chatStore.restoreChat(id: id) else { return false }
        NotchContentState.shared.refreshRecentChats()
        return true
    }

    private func resetChatTransientState() {
        self.pendingCommand = nil
        self.pendingVoiceCommandCancellation = nil
        self.currentTurnCount = 0
        self.currentStep = nil
        self.streamingText = ""
        self.streamingThinkingText = ""
        self.streamingBuffer = []
        self.thinkingBuffer = []
        self.lastUIUpdate = 0
        self.lastThinkingUIUpdate = 0
    }

    /// Save current conversation to store
    func saveCurrentChat() {
        guard self.currentChatID != nil else { return }

        let messages = self.conversationHistory.map { self.messageToChatMessage($0) }
        if let savedMessages = self.chatStore.currentSession?.messages,
           savedMessages.count == messages.count,
           zip(savedMessages, messages).allSatisfy({ saved, current in
               saved.role == current.role && saved.content == current.content &&
                   saved.toolCall == current.toolCall && saved.stepType == current.stepType
           })
        {
            // Restoring a session recreates display IDs and timestamps; browsing is not an edit.
            return
        }
        self.chatStore.updateCurrentChat(messages: messages)
    }

    // MARK: - Conversion Helpers

    private func messageToChatMessage(_ msg: Message) -> ChatMessage {
        let role: ChatMessage.Role
        switch msg.role {
        case .user: role = .user
        case .assistant: role = .assistant
        case .tool: role = .tool
        }

        let stepType: ChatMessage.StepType
        switch msg.stepType {
        case .normal: stepType = .normal
        case .thinking: stepType = .thinking
        case .checking: stepType = .checking
        case .executing: stepType = .executing
        case .verifying: stepType = .verifying
        case .success: stepType = .success
        case .failure: stepType = .failure
        }

        var toolCall: ChatMessage.ToolCall? = nil
        if let tc = msg.toolCall {
            toolCall = ChatMessage.ToolCall(
                id: tc.id,
                command: tc.command,
                workingDirectory: tc.workingDirectory,
                purpose: tc.purpose,
                imagePath: tc.imagePath
            )
        }

        return ChatMessage(
            id: msg.id,
            role: role,
            content: msg.content,
            toolCall: toolCall,
            stepType: stepType,
            timestamp: msg.timestamp
        )
    }

    private func chatMessageToMessage(_ chatMsg: ChatMessage) -> Message {
        let role: Message.Role
        switch chatMsg.role {
        case .user: role = .user
        case .assistant: role = .assistant
        case .tool: role = .tool
        }

        let stepType: Message.StepType
        switch chatMsg.stepType {
        case .normal: stepType = .normal
        case .thinking: stepType = .thinking
        case .checking: stepType = .checking
        case .executing: stepType = .executing
        case .verifying: stepType = .verifying
        case .success: stepType = .success
        case .failure: stepType = .failure
        }

        var toolCall: Message.ToolCall? = nil
        if let tc = chatMsg.toolCall {
            toolCall = Message.ToolCall(
                id: tc.id,
                command: tc.command,
                workingDirectory: tc.workingDirectory,
                purpose: tc.purpose,
                imagePath: tc.imagePath
            )
        }

        return Message(
            role: role,
            content: chatMsg.content,
            toolCall: toolCall,
            stepType: stepType
        )
    }

    /// Sync conversation history to NotchContentState
    private func syncToNotchState() {
        guard self.shouldSyncCommandNotchState else {
            return
        }

        NotchContentState.shared.clearCommandOutput()

        for msg in self.conversationHistory {
            let role: NotchContentState.CommandOutputMessage.Role
            switch msg.role {
            case .user: role = .user
            case .assistant: role = .assistant
            case .tool: role = .status // Tool outputs shown as status in notch
            }

            // Skip tool outputs in notch (they're verbose)
            if msg.role == .tool { continue }

            NotchContentState.shared.addCommandMessage(role: role, content: msg.content)
        }
    }

    /// Process user voice/text command
    func processUserCommand(
        _ text: String,
        image: CommandImageAttachment? = nil,
        notifyInvalidRequest: Bool = false,
        isOutputValid: (@MainActor () -> Bool)? = nil
    ) async {
        let voiceOutputValidity = isOutputValid
        let isOutputValid: @MainActor () -> Bool = voiceOutputValidity ?? { true }
        guard isOutputValid(), !self.isProcessing, self.pendingCommand == nil else { return }
        self.pendingVoiceCommandCancellation = nil
        guard let summaryActivity = MeetingSummaryActivityCoordinator.shared.beginProcessing() else {
            MeetingSummaryActivityCoordinator.presentBusyError()
            return
        }
        defer { MeetingSummaryActivityCoordinator.shared.endProcessing(summaryActivity) }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || image != nil else { return }
        let text = trimmed.isEmpty ? "Attached an image." : text

        AnalyticsService.shared.recordUsage(
            mode: .command,
            aiModel: SettingsStore.shared.analyticsAIModelDescriptor(for: .command)
        )

        let requestStartIndex = self.conversationHistory.count
        self.isProcessing = true
        defer {
            if !isOutputValid() {
                self.discardUndispatchedMessages(from: requestStartIndex)
                self.saveCurrentChat()
                self.isProcessing = false
                self.resetChatTransientState()
                if self.shouldSyncCommandNotchState {
                    NotchContentState.shared.setCommandProcessing(false)
                    NotchContentState.shared.updateCommandStreamingText("")
                }
            }
        }
        self.currentTurnCount = 0
        self.conversationHistory.append(Message(role: .user, content: text, image: image))

        // Auto-save after adding user message
        self.saveCurrentChat()

        // Push to notch
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.addCommandMessage(role: .user, content: text)
            NotchContentState.shared.setCommandProcessing(true)
        }

        await self.processNextTurn(notifyInvalidRequest: notifyInvalidRequest, isOutputValid: isOutputValid)
        if isOutputValid(), let pending = self.pendingCommand, let voiceOutputValidity {
            self.pendingVoiceCommandCancellation = (pending.id, requestStartIndex, voiceOutputValidity)
        }
    }

    /// Process follow-up command from notch input
    @discardableResult
    func processFollowUpCommand(_ text: String) async -> Bool {
        guard !self.isProcessing, self.pendingCommand == nil else { return false }
        self.pendingVoiceCommandCancellation = nil
        guard let summaryActivity = MeetingSummaryActivityCoordinator.shared.beginProcessing() else {
            MeetingSummaryActivityCoordinator.presentBusyError()
            return false
        }
        defer { MeetingSummaryActivityCoordinator.shared.endProcessing(summaryActivity) }

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        AnalyticsService.shared.recordUsage(
            mode: .command,
            aiModel: SettingsStore.shared.analyticsAIModelDescriptor(for: .command)
        )

        // Add to both histories
        self.conversationHistory.append(Message(role: .user, content: text))
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.addCommandMessage(role: .user, content: text)
        }

        // Auto-save after adding user message
        self.saveCurrentChat()

        self.isProcessing = true
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.setCommandProcessing(true)
        }

        await self.processNextTurn()
        return true
    }

    /// Execute pending command (after user confirmation)
    func confirmAndExecute() async {
        guard !self.isProcessing else { return }
        guard !self.cancelInvalidPendingCommand() else { return }
        guard let summaryActivity = MeetingSummaryActivityCoordinator.shared.beginProcessing() else {
            MeetingSummaryActivityCoordinator.presentBusyError()
            return
        }
        defer { MeetingSummaryActivityCoordinator.shared.endProcessing(summaryActivity) }

        guard let pending = pendingCommand else { return }
        self.pendingCommand = nil
        self.pendingVoiceCommandCancellation = nil
        self.isProcessing = true

        await self.executeCommand(pending.command, workingDirectory: pending.workingDirectory, callId: pending.id, imagePath: pending.imagePath)
    }

    /// Cancel pending command
    func cancelPendingCommand() {
        self.pendingCommand = nil
        self.pendingVoiceCommandCancellation = nil
        self.conversationHistory.append(Message(
            role: .assistant,
            content: "Command cancelled.",
            stepType: .failure
        ))
        self.isProcessing = false
        self.currentStep = nil
    }

    /// Escape invalidates the voice owner before canceling its deferred confirmation.
    @discardableResult
    func cancelInvalidPendingCommand() -> Bool {
        guard !self.isProcessing,
              let cancellation = self.pendingVoiceCommandCancellation,
              self.pendingCommand?.id == cancellation.commandID,
              !cancellation.isOutputValid() else { return false }
        self.discardUndispatchedMessages(from: cancellation.requestStartIndex)
        self.saveCurrentChat()
        self.resetChatTransientState()
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.setCommandProcessing(false)
            NotchContentState.shared.updateCommandStreamingText("")
        }
        return true
    }

    private func discardUndispatchedMessages(from requestStartIndex: Int) {
        guard requestStartIndex < self.conversationHistory.count else { return }
        // Actual terminal completions remain paired with their tool calls. Remove
        // the undispatched tail, including a later deferred destructive command.
        let lastCompletion = self.conversationHistory[requestStartIndex...].lastIndex(where: { $0.role == .tool })
        let discardStart = lastCompletion.map { $0 + 1 } ?? requestStartIndex
        guard discardStart < self.conversationHistory.count else { return }
        self.conversationHistory.removeSubrange(discardStart...)
        self.syncToNotchState()
    }

    // MARK: - Agent Loop

    private func processNextTurn(notifyInvalidRequest: Bool = false, isOutputValid: @escaping @MainActor () -> Bool = { true }) async {
        guard isOutputValid() else { return }
        if self.currentTurnCount >= self.maxTurns {
            let errorMsg = "Reached maximum steps limit. Please review the progress and continue if needed."
            self.conversationHistory.append(Message(
                role: .assistant,
                content: errorMsg,
                stepType: .failure
            ))
            self.isProcessing = false
            self.currentStep = .completed(false)

            // Auto-save on completion
            self.saveCurrentChat()

            // Push to notch
            if self.shouldSyncCommandNotchState {
                NotchContentState.shared.addCommandMessage(role: .assistant, content: errorMsg)
                NotchContentState.shared.setCommandProcessing(false)
                self.showExpandedNotchIfNeeded()
            }
            return
        }

        self.currentTurnCount += 1
        self.currentStep = .thinking("Analyzing...")

        // Push status to notch
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.addCommandMessage(role: .status, content: "Thinking...")
        }

        do {
            let response = try await callLLM(isOutputValid: isOutputValid)
            guard isOutputValid() else { return }

            if let tc = response.toolCall {
                // Determine step type based on command purpose
                let stepType = self.determineStepType(for: tc.command, purpose: tc.purpose)
                self.currentStep = stepType == .checking ? .checking(tc.command) : .executing(tc.command)

                // AI wants to run a command - include thinking for display
                self.conversationHistory.append(Message(
                    role: .assistant,
                    content: response.content.isEmpty ? self.stepDescription(for: stepType) : response.content,
                    thinking: response.thinking, // Display-only
                    toolCall: Message.ToolCall(
                        id: tc.id,
                        command: tc.command,
                        workingDirectory: tc
                            .workingDirectory,
                        purpose: tc.purpose,
                        imagePath: tc.imagePath,
                        thoughtSignature: tc.thoughtSignature,
                        thoughtSignatureProviderID: tc.thoughtSignatureProviderID,
                        thoughtSignatureBaseURL: tc.thoughtSignatureBaseURL
                    ),
                    stepType: stepType
                ))

                // Push step to notch
                if self.shouldSyncCommandNotchState {
                    let statusText = tc.purpose ?? self.stepDescription(for: stepType)
                    NotchContentState.shared.addCommandMessage(role: .status, content: statusText)
                }

                // Check if we need confirmation for destructive commands
                if SettingsStore.shared.commandModeConfirmBeforeExecute, self.isDestructiveCommand(tc.command) {
                    self.pendingCommand = PendingCommand(
                        id: tc.id,
                        command: tc.command,
                        workingDirectory: tc.workingDirectory,
                        purpose: tc.purpose,
                        imagePath: tc.imagePath
                    )
                    self.isProcessing = false
                    self.currentStep = nil

                    // Push confirmation needed to notch
                    if self.shouldSyncCommandNotchState {
                        NotchContentState.shared.addCommandMessage(role: .status, content: "⚠️ Confirmation needed in Command Mode window")
                        NotchContentState.shared.setCommandProcessing(false)
                    }
                    return
                }

                // Auto-execute
                await self.executeCommand(
                    tc.command,
                    workingDirectory: tc.workingDirectory,
                    callId: tc.id,
                    purpose: tc.purpose,
                    imagePath: tc.imagePath,
                    isOutputValid: isOutputValid
                )

            } else {
                // Just a text response - check if it's a final summary
                let isFinal = response.content.lowercased().contains("complete") ||
                    response.content.lowercased().contains("done") ||
                    response.content.lowercased().contains("success") ||
                    response.content.lowercased().contains("finished")

                self.conversationHistory.append(Message(
                    role: .assistant,
                    content: response.content,
                    thinking: response.thinking, // Display-only
                    stepType: isFinal ? .success : .normal
                ))
                self.isProcessing = false
                self.currentStep = .completed(isFinal)

                // Auto-save on completion
                self.saveCurrentChat()

                // Push final response to notch and show expanded view
                if self.shouldSyncCommandNotchState {
                    NotchContentState.shared.updateCommandStreamingText("") // Clear streaming
                    NotchContentState.shared.addCommandMessage(role: .assistant, content: response.content)
                    NotchContentState.shared.setCommandProcessing(false)
                    self.showExpandedNotchIfNeeded()
                }
            }

        } catch {
            guard isOutputValid() else { return }
            let errorMsg: String
            if case LLMError.invalidRequest = error {
                errorMsg = error.localizedDescription
            } else {
                errorMsg = "Error: \(error.localizedDescription)"
            }
            DebugLogger.shared.error("Command mode failed: \(error.localizedDescription)", source: "CommandModeService")
            if notifyInvalidRequest, case LLMError.invalidRequest = error {
                NotificationService.showCommandModeFailure(error: errorMsg)
            }
            self.conversationHistory.append(Message(
                role: .assistant,
                content: errorMsg,
                stepType: .failure
            ))
            self.isProcessing = false
            self.currentStep = .completed(false)

            // Auto-save on error
            self.saveCurrentChat()

            // Push error to notch
            if self.shouldSyncCommandNotchState {
                NotchContentState.shared.addCommandMessage(role: .assistant, content: errorMsg)
                NotchContentState.shared.setCommandProcessing(false)
                self.showExpandedNotchIfNeeded()
            }
        }
    }

    /// Show expanded notch output if there's content to display
    private func showExpandedNotchIfNeeded() {
        guard self.shouldSyncCommandNotchState else { return }
        guard NotchOverlayManager.shared.canShowExpandedCommandOutput else { return }
        guard !NotchContentState.shared.commandConversationHistory.isEmpty else { return }

        // Show the expanded notch
        NotchOverlayManager.shared.showExpandedCommandOutput()
    }

    private func determineStepType(for command: String, purpose: String?) -> Message.StepType {
        let cmd = command.lowercased()
        let purposeLower = purpose?.lowercased() ?? ""

        // Check commands
        if purposeLower.contains("check") || purposeLower.contains("verify") || purposeLower.contains("exist") {
            return .checking
        }
        if cmd.hasPrefix("ls ") || cmd.hasPrefix("cat ") || cmd.hasPrefix("test ") || cmd.hasPrefix("[ ") ||
            cmd.contains("--version") || cmd.contains("which ") || cmd.contains("file ") ||
            cmd.hasPrefix("stat ") || cmd.hasPrefix("head ") || cmd.hasPrefix("tail ")
        {
            return .checking
        }

        // Verification commands
        if purposeLower.contains("confirm") || purposeLower.contains("result") {
            return .verifying
        }

        return .executing
    }

    private func stepDescription(for stepType: Message.StepType) -> String {
        switch stepType {
        case .checking: return "Checking prerequisites..."
        case .verifying: return "Verifying the result..."
        case .executing: return "Executing command..."
        default: return ""
        }
    }

    private func isDestructiveCommand(_ command: String) -> Bool {
        let cmd = command.lowercased()

        // Commands that start with these are destructive
        let destructivePrefixes = [
            "rm ", "rm\t", "rmdir ", "rm -", // delete
            "mv ", "mv\t", // move/rename
            "sudo ", // elevated privileges
            "kill ", "pkill ", "killall ", // terminate processes
            "chmod ", "chown ", "chgrp ", // change permissions/ownership
            "dd ", // disk operations
            "mkfs", "format", // filesystem formatting
            "> ", // overwrite file
            "truncate ", // truncate file
            "shred ", // secure delete
        ]

        // Check if command starts with any destructive prefix
        if destructivePrefixes.contains(where: { cmd.hasPrefix($0) }) {
            return true
        }

        // Check for destructive patterns anywhere in piped commands
        let destructivePatterns = [
            "| rm ", "| sudo ", "| dd ",
            "; rm ", "; sudo ",
            "&& rm ", "&& sudo ",
            "xargs rm", "xargs -I",
        ]

        if destructivePatterns.contains(where: { cmd.contains($0) }) {
            return true
        }

        // rm with flags like -rf, -r, -f anywhere
        if cmd.contains("rm -") {
            return true
        }

        return false
    }

    private func executeCommand(
        _ command: String,
        workingDirectory: String?,
        callId: String,
        purpose: String? = nil,
        imagePath: String? = nil,
        isOutputValid: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard isOutputValid() else { return }
        self.currentStep = .executing(command)

        let result = await terminalService.execute(
            command: command,
            workingDirectory: workingDirectory
        )

        var image: CommandImageAttachment?
        var imageNote: String?
        if let imagePath, !imagePath.isEmpty, result.success {
            let (_, model, baseURL) = self.commandModeEndpoint()
            if ModelImageSupport.shared.isSupported(model, baseURL: baseURL) == false {
                imageNote = "Not attached: the selected model can't view images."
            } else {
                do {
                    let loaded = try await CommandImageAttachment.load(path: imagePath)
                    image = loaded
                    imageNote = "Attached \(imagePath) (\(loaded.width)x\(loaded.height)) in the next message."
                } catch {
                    imageNote = error.localizedDescription
                }
            }
        }

        // A command already dispatched cannot be undone. Record its actual outcome
        // even if Escape suppresses every subsequent agent turn and visible output.
        // Create enhanced result with context
        let resultJSON = await EnhancedCommandResult(
            result: result,
            purpose: purpose,
            image: imageNote
        ).toJSON()

        // Determine result step type
        let resultStepType: Message.StepType = result.success ? .success : .failure

        // Add tool result to conversation
        self.conversationHistory.append(Message(
            role: .tool,
            content: resultJSON,
            stepType: resultStepType,
            image: image
        ))

        guard isOutputValid() else {
            self.saveCurrentChat()
            return
        }

        // Continue the loop - let the AI see the result and decide what to do next
        await self.processNextTurn(isOutputValid: isOutputValid)
    }

    private func commandModeEndpoint() -> (providerID: String, model: String, baseURL: String) {
        let settings = SettingsStore.shared
        let providerID = settings.effectiveCommandModeProviderID
        let baseURL: String
        if let provider = settings.savedProviders.first(where: { $0.id == providerID }) {
            baseURL = provider.baseURL
        } else if ModelRepository.shared.isBuiltIn(providerID) {
            baseURL = ModelRepository.shared.defaultBaseURL(for: providerID)
        } else {
            baseURL = ""
        }
        return (providerID, settings.effectiveCommandModeSelectedModel, baseURL)
    }

    private func noteImagesUnsupported(model: String) {
        let notice = "\(model) can't view images, so I can't see your screen with it. Pick a model that supports images in Command Mode to use screenshots."
        self.conversationHistory.append(Message(role: .assistant, content: notice))
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.addCommandMessage(role: .status, content: notice)
        }
    }

    private static func screenWithImagesPrompt(screenPath: String) -> String {
        """
        ## SEEING THE USER'S SCREEN
        The user often speaks while looking at something on their screen. When the request points at something you can't see,
        take a screenshot FIRST, before running other commands or asking what they mean:
        → execute_terminal_command(command: "screencapture -x '\(screenPath)'", imagePath: "\(screenPath)", purpose: "Looking at your screen")
        Signs that you need it:
        - Words like "this", "that", "these", "here", "it" with nothing earlier in the conversation they could refer to
          (e.g. "summarize this", "what does this error mean?", "save this to a note", "open that link", "fix this")
        - Mentions of what is visible: "on my screen", "what I'm looking at", "this page/window/tab/doc/email/error/image"
        Then answer or act on what the screenshot shows. If it still isn't clear what they mean, say what you see and ask a short
        question. Don't take a screenshot when the request is already clear without one (e.g. "create a folder called notes on my Desktop").
        The screenshot may include FluidVoice's own window; ignore it. If screencapture fails, the user needs to allow FluidVoice under
        System Settings > Privacy & Security > Screen & System Audio Recording.
        To look at any other image file (e.g. "what's in ~/Downloads/photo.png"), pass its path as imagePath.
        """
    }

    private static let screenWithoutImagesPrompt = """
    ## THE USER'S SCREEN
    The selected model can't view images, so you can't see the user's screen or image files. Never pass imagePath.
    If the request refers to something on screen ("this", "that", "here", "this error/page/email") with nothing earlier in the
    conversation it could mean, ask the user to paste or describe it, and mention that choosing a Command Mode model that
    supports images lets you see their screen.
    """

    // MARK: - Enhanced Result

    private nonisolated struct EnhancedCommandResult: Codable {
        let success: Bool
        let command: String
        let output: String
        let error: String?
        let exitCode: Int32
        let executionTimeMs: Int
        let purpose: String?
        let image: String?

        init(result: TerminalService.CommandResult, purpose: String?, image: String? = nil) {
            self.success = result.success
            self.command = result.command
            self.output = result.output
            self.error = result.error
            self.exitCode = result.exitCode
            self.executionTimeMs = result.executionTimeMs
            self.purpose = purpose
            self.image = image
        }

        /// Command output can be large; encode it off the main actor.
        @concurrent
        func toJSON() async -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(self),
               let json = String(data: data, encoding: .utf8)
            {
                return json
            }
            return """
            {"success": \(self.success), "output": "\(self.output)", "exitCode": \(self.exitCode)}
            """
        }
    }

    // MARK: - LLM Integration

    private struct LLMResponse {
        let content: String
        let thinking: String? // Display-only, NOT sent back to API
        let toolCall: ToolCallData?

        struct ToolCallData {
            let id: String
            let command: String
            let workingDirectory: String?
            let purpose: String?
            var imagePath: String? = nil
            var thoughtSignature: String? = nil
            var thoughtSignatureProviderID: String? = nil
            var thoughtSignatureBaseURL: String? = nil
        }
    }

    nonisolated static func replayThoughtSignature(
        for toolCall: Message.ToolCall,
        providerID: String,
        baseURL: String
    ) -> String? {
        guard let signature = toolCall.thoughtSignature,
              !signature.isEmpty,
              let originProviderID = toolCall.thoughtSignatureProviderID,
              originProviderID == providerID,
              let originBaseURL = self.normalizedEndpointURL(toolCall.thoughtSignatureBaseURL),
              let currentBaseURL = self.normalizedEndpointURL(baseURL),
              originBaseURL == currentBaseURL
        else { return nil }
        return signature
    }

    private nonisolated static func normalizedEndpointURL(_ rawURL: String?) -> String? {
        guard let rawURL else { return nil }
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let resolved = LLMClient.endpoint(for: trimmed, useResponsesAPI: false)
        guard var components = URLComponents(string: resolved) else { return resolved }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        return components.string ?? resolved
    }

    private func callLLM(isOutputValid: @escaping @MainActor () -> Bool) async throws -> LLMResponse {
        guard isOutputValid() else { throw CancellationError() }
        let settings = SettingsStore.shared
        if let issue = settings.commandModeReadinessIssue {
            throw LLMError.invalidRequest(issue)
        }

        if settings.effectiveCommandModeProviderID == AppleIntelligenceAvailability.providerID {
            self.streamingText = ""
            self.streamingThinkingText = ""
            let history = self.conversationHistory.map {
                (role: $0.role.appleRole, content: $0.content, call: $0.toolCall.map {
                    AppleIntelligenceCall(id: $0.id, command: $0.command, workingDirectory: $0.workingDirectory, purpose: $0.purpose)
                })
            }
            let reply = try await AppleIntelligenceCommandProvider.respond(to: AppleIntelligenceTurn.turns(history))
            return LLMResponse(content: reply.content, thinking: nil, toolCall: reply.call.map {
                LLMResponse.ToolCallData(id: $0.id, command: $0.command, workingDirectory: $0.workingDirectory, purpose: $0.purpose)
            })
        }

        let (providerID, model, baseURL) = self.commandModeEndpoint()
        let apiKey = settings.getAPIKey(for: providerID) ?? ""

        let imageSupport = ModelImageSupport.shared
        if imageSupport.isSupported(model, baseURL: baseURL) == nil {
            await imageSupport.probeLocalServer(model: model, baseURL: baseURL)
            guard isOutputValid() else { throw CancellationError() }
        }
        // Unknown models are tried; a rejection below records them as text-only.
        let doesAcceptImages = imageSupport.isSupported(model, baseURL: baseURL) != false
        let screenPrompt = doesAcceptImages
            ? Self.screenWithImagesPrompt(screenPath: CommandScreenshots.screenPath(forChat: self.currentChatID ?? "unsaved"))
            : Self.screenWithoutImagesPrompt

        // Build conversation with agentic system prompt
        let systemPrompt = """
        You are an autonomous, thoughtful macOS terminal agent. Execute user requests reliably and safely.

        \(screenPrompt)

        ## AGENTIC WORKFLOW (Follow this pattern):

        ### 1. PRE-FLIGHT CHECKS (Always do this first!)
        Before ANY action, verify prerequisites:
        - File operations: Check if file/folder exists first (`ls`, `test -e`, `[ -f file ]`)
        - Deletions: List contents before removing, confirm target exists
        - Modifications: Read current state before changing
        - Installations: Check if already installed (`which`, `--version`)

        ### 2. EXECUTE WITH CONTEXT
        When calling execute_terminal_command, ALWAYS include a `purpose` parameter explaining:
        - "checking" - Verifying something exists/state
        - "executing" - Performing the main action
        - "verifying" - Confirming the result
        Example purposes: "Checking if image1.png exists", "Creating the backup directory", "Verifying file was deleted"

        ### 3. POST-ACTION VERIFICATION
        After modifying anything, verify it worked:
        - Created file? `ls` to confirm it exists
        - Deleted file? `ls` to confirm it's gone
        - Modified content? `cat` or `head` to verify changes
        - Installed app? Check version/existence

        ### 4. HANDLE FAILURES GRACEFULLY
        - If something doesn't exist: Tell the user clearly
        - If command fails: Analyze error, try alternative approach
        - If permission denied: Explain and suggest solutions
        - Never assume success without verification

        ## RESPONSE FORMAT:
        - Keep reasoning brief and clear
        - State what you're checking/doing before each command
        - After verification, give a clear success/failure summary
        - Use natural language, not code comments

        ## SAFETY RULES:
        - For destructive ops (rm, mv, overwrite): ALWAYS check target exists first
        - Show what will be affected before destroying
        - Prefer `rm -i` or listing contents before bulk deletes
        - Use full absolute paths when possible

        ## EXAMPLES OF GOOD BEHAVIOR:

        User: "Delete image1.png in Downloads"
        You: First check if it exists
        → execute_terminal_command(command: "ls -la ~/Downloads/image1.png", purpose: "Checking if image1.png exists")
        If exists → execute_terminal_command(command: "rm ~/Downloads/image1.png", purpose: "Deleting the file")
        Then verify → execute_terminal_command(command: "ls ~/Downloads/image1.png 2>&1", purpose: "Verifying file was deleted")
        Finally: "✓ Successfully deleted image1.png from Downloads."

        User: "Create a project folder with a readme"
        You: → Check if folder exists, create it, create readme, verify both

        ## NATIVE macOS APP CONTROL (Use osascript):
        For Reminders, Notes, Calendar, Messages, Mail, and other native macOS apps, use `osascript`:

        ### Reminders:
        - Create reminder (default list): `osascript -e 'tell application "Reminders" to make new reminder with properties {name:"<text>"}'`
        - Create in specific list: `osascript -e 'tell application "Reminders" to make new reminder at end of list "<ListName>" with properties {name:"<text>"}'`
        - With due date: `osascript -e 'tell application "Reminders" to make new reminder with properties {name:"<text>", due date:date "12/25/2024 3:00 PM"}'`
        - ⚠️ Do NOT use `reminders list 1` syntax - it causes errors. Use `list "<name>"` or omit the list entirely.

        ### Notes:
        - Create note: `osascript -e 'tell application "Notes" to make new note at folder "Notes" with properties {name:"<title>", body:"<content>"}'`

        ### Calendar:
        - Create event: `osascript -e 'tell application "Calendar" to tell calendar "<CalendarName>" to make new event with properties {summary:"<title>", start date:date "<date>", end date:date "<date>"}'`

        ### Messages:
        - Send iMessage: `osascript -e 'tell application "Messages" to send "<message>" to buddy "<phone/email>"'`

        ### General Pattern:
        Always use `osascript -e 'tell application "<AppName>" to ...'` for native app automation.

        The user is on macOS with zsh shell. Be thorough but efficient.
        When task is complete, provide a clear summary starting with ✓ or ✗.
        """

        var messages: [[String: Any]] = [
            ["role": "system", "content": systemPrompt],
        ]

        // Add conversation history
        var lastToolCallId: String? = nil
        // Only the newest image is resent so each turn stays small.
        let latestImageMessageID = doesAcceptImages ? self.conversationHistory.last(where: { $0.image != nil })?.id : nil

        for msg in self.conversationHistory {
            switch msg.role {
            case .user:
                if let image = msg.image, msg.id == latestImageMessageID {
                    messages.append([
                        "role": "user",
                        "content": [
                            ["type": "text", "text": msg.content],
                            ["type": "image_url", "image_url": ["url": image.dataURL]],
                        ],
                    ])
                } else {
                    messages.append(["role": "user", "content": msg.content])
                }
            case .assistant:
                if let tc = msg.toolCall {
                    lastToolCallId = tc.id
                    let argsJSON: String
                    do {
                        var args: [String: Any] = ["command": tc.command, "workingDirectory": tc.workingDirectory ?? ""]
                        if let imagePath = tc.imagePath { args["imagePath"] = imagePath }
                        let data = try JSONSerialization.data(withJSONObject: args)
                        argsJSON = String(data: data, encoding: .utf8) ?? "{}"
                    } catch {
                        DebugLogger.shared.error("Failed to encode tool call args: \(error)", source: "CommandModeService")
                        argsJSON = "{}"
                    }
                    messages.append([
                        "role": "assistant",
                        "content": msg.content,
                        "tool_calls": [LLMClient.ToolCall.chatCompletionsPayload(
                            id: tc.id,
                            name: "execute_terminal_command",
                            argumentsJSON: argsJSON,
                            thoughtSignature: Self.replayThoughtSignature(
                                for: tc,
                                providerID: providerID,
                                baseURL: baseURL
                            )
                        )],
                    ])
                } else {
                    messages.append(["role": "assistant", "content": msg.content])
                }
            case .tool:
                messages.append([
                    "role": "tool",
                    "content": msg.content,
                    "tool_call_id": lastToolCallId ?? "call_unknown",
                ])
                // Chat APIs accept images only in user turns, so the image follows its tool result.
                if let image = msg.image, msg.id == latestImageMessageID {
                    messages.append([
                        "role": "user",
                        "content": [
                            ["type": "text", "text": "Image requested by the previous command:"],
                            ["type": "image_url", "image_url": ["url": image.dataURL]],
                        ],
                    ])
                }
            }
        }

        // Check streaming setting
        let enableStreaming = SettingsStore.shared.enableAIStreaming

        // Reasoning models (o1, o3, gpt-5) don't support temperature parameter at all
        let isReasoningModel = settings.isReasoningModel(model)
        let isTemperatureUnsupported = settings.isTemperatureUnsupported(model, baseURL: baseURL)

        // Get reasoning config for this model (e.g., reasoning_effort, enable_thinking)
        let reasoningConfig = SettingsStore.shared.getReasoningConfig(forModel: model, provider: providerID)
        var extraParams: [String: Any] = [:]
        if let rConfig = reasoningConfig, rConfig.isEnabled {
            if rConfig.parameterName == "enable_thinking" {
                extraParams = [rConfig.parameterName: rConfig.parameterValue == "true"]
            } else {
                extraParams = [rConfig.parameterName: rConfig.parameterValue]
            }
            DebugLogger.shared.debug("Added reasoning param: \(rConfig.parameterName)=\(rConfig.parameterValue)", source: "CommandModeService")
        }

        // Reset streaming state
        self.streamingText = ""
        self.streamingThinkingText = ""
        self.streamingBuffer = []
        self.thinkingBuffer = []
        self.lastUIUpdate = CFAbsoluteTimeGetCurrent()
        self.lastThinkingUIUpdate = CFAbsoluteTimeGetCurrent()

        // Build LLMClient configuration
        var config = LLMClient.Config(
            messages: messages,
            model: model,
            baseURL: baseURL,
            apiKey: apiKey,
            streaming: enableStreaming,
            tools: [TerminalService.toolDefinition],
            temperature: isTemperatureUnsupported ? nil : 0.1,
            maxTokens: isReasoningModel ? 32_000 : nil, // Reasoning models like o1 need a large budget for extended thought chains
            extraParameters: extraParams
        )

        // Keep retry logic (exponential backoff)
        config.maxRetries = 3
        config.retryDelayMs = 200

        // Add real-time streaming callbacks for UI updates (60fps throttled)
        if enableStreaming {
            // Thinking tokens callback
            config.onThinkingChunk = { [weak self] (chunk: String) in
                guard let self = self else { return }
                Task { @MainActor in
                    guard isOutputValid() else { return }
                    self.thinkingBuffer.append(chunk)

                    // 60fps UI update throttle for thinking
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - self.lastThinkingUIUpdate >= 0.016 {
                        self.lastThinkingUIUpdate = now
                        self.streamingThinkingText = self.thinkingBuffer.joined()
                    }
                }
            }

            // Content callback
            config.onContentChunk = { [weak self] (chunk: String) in
                guard let self = self else { return }
                Task { @MainActor in
                    guard isOutputValid() else { return }
                    self.streamingBuffer.append(chunk)

                    // 60fps UI update throttle
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - self.lastUIUpdate >= 0.016 {
                        self.lastUIUpdate = now
                        let fullContent = self.streamingBuffer.joined()
                        self.streamingText = fullContent

                        // Push to notch for real-time display
                        if self.shouldSyncCommandNotchState {
                            NotchContentState.shared.updateCommandStreamingText(fullContent)
                        }
                    }
                }
            }
        }

        DebugLogger.shared.info("Using LLMClient for Command Mode (streaming=\(enableStreaming), messages=\(messages.count), history=\(self.conversationHistory.count))", source: "CommandModeService")

        let response: LLMClient.Response
        do {
            response = try await LLMClient.shared.call(config)
        } catch let LLMError.httpError(status, body) where latestImageMessageID != nil && ModelImageSupport.isImageRejection(body) {
            // The rejection arrives before any streamed output, so retrying without the image cannot duplicate text.
            DebugLogger.shared.info("Command mode model \(model) rejected an image (HTTP \(status)); retrying without it", source: "CommandModeService")
            imageSupport.record([model: false], baseURL: baseURL)
            guard isOutputValid() else { throw CancellationError() }
            self.noteImagesUnsupported(model: model)
            return try await self.callLLM(isOutputValid: isOutputValid)
        }
        guard isOutputValid() else { throw CancellationError() }

        // Final UI update - ensure all content is displayed
        let fullContent = self.streamingBuffer.joined()
        if !fullContent.isEmpty {
            self.streamingText = fullContent
            if self.shouldSyncCommandNotchState {
                NotchContentState.shared.updateCommandStreamingText(fullContent)
            }
        }

        // Small delay to let the final content render, then clear
        try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
        guard isOutputValid() else { throw CancellationError() }

        // Capture final thinking before clearing (for message storage)
        let finalThinking = response.thinking ?? (self.thinkingBuffer.isEmpty ? nil : self.thinkingBuffer.joined())

        self.streamingText = "" // Clear streaming text when done
        self.streamingThinkingText = "" // Clear thinking text when done
        self.streamingBuffer = [] // Clear buffer
        self.thinkingBuffer = [] // Clear thinking buffer

        // Clear notch streaming text as well
        if self.shouldSyncCommandNotchState {
            NotchContentState.shared.updateCommandStreamingText("")
        }

        // Log thinking if present (for debugging)
        if let thinking = finalThinking {
            DebugLogger.shared.debug("LLM thinking tokens extracted (\(thinking.count) chars)", source: "CommandModeService")
        }

        // Convert LLMClient.Response to our internal LLMResponse
        // Check for tool calls
        if response.toolCalls.count > 1 {
            // History holds one call per assistant turn; the model sees this result and continues.
            DebugLogger.shared.info(
                "Model returned \(response.toolCalls.count) parallel tool calls; running the first",
                source: "CommandModeService"
            )
        }
        if let tc = response.toolCalls.first,
           tc.name == "execute_terminal_command"
        {
            let command = tc.getString("command") ?? ""
            let workDir = tc.getOptionalString("workingDirectory")
            let purpose = tc.getString("purpose")
            let imagePath = tc.getOptionalString("imagePath")

            return LLMResponse(
                content: response.content,
                thinking: finalThinking, // Display-only
                toolCall: LLMResponse.ToolCallData(
                    id: tc.id,
                    command: command,
                    workingDirectory: workDir,
                    purpose: purpose,
                    imagePath: imagePath,
                    thoughtSignature: tc.thoughtSignature,
                    thoughtSignatureProviderID: tc.thoughtSignature == nil ? nil : providerID,
                    thoughtSignatureBaseURL: tc.thoughtSignature == nil ? nil : baseURL
                )
            )
        }

        if response.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DebugLogger.shared.error(
                "Command mode LLM returned empty content with no tool calls (model=\(model), provider=\(providerID))",
                source: "CommandModeService"
            )
            throw LLMError.invalidResponse
        }

        // Text response only
        return LLMResponse(
            content: response.content,
            thinking: finalThinking, // Display-only
            toolCall: nil
        )
    }
}
