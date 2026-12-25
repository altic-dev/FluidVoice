//
//  AISettingsView.swift
//  fluid
//
//  Extracted from ContentView.swift to reduce monolithic architecture.
//  Created: 2025-12-14
//

import SwiftUI

// MARK: - Connection Status Enum

enum AIConnectionStatus {
    case unknown, testing, success, failed
}

enum PromptEditorMode: Identifiable, Equatable {
    case defaultPrompt(mode: SettingsStore.PromptMode)
    case newPrompt(prefillMode: SettingsStore.PromptMode)
    case edit(promptID: String)
    case privateAI

    var id: String {
        switch self {
        case let .defaultPrompt(mode): return "default:\(mode.rawValue)"
        case let .newPrompt(prefillMode): return "new:\(prefillMode.rawValue)"
        case let .edit(promptID): return "edit:\(promptID)"
        case .privateAI: return "privateAI"
        }
    }

    var isDefault: Bool {
        if case .defaultPrompt = self { return true }
        return false
    }

    var isPrivateAI: Bool {
        if case .privateAI = self { return true }
        return false
    }

    var editingPromptID: String? {
        if case let .edit(promptID) = self { return promptID }
        return nil
    }

    var isNewPrompt: Bool {
        if case .newPrompt = self { return true }
        return false
    }

    var mode: SettingsStore.PromptMode? {
        switch self {
        case let .defaultPrompt(mode): return mode
        case let .newPrompt(prefillMode): return prefillMode
        case .edit: return nil
        case .privateAI: return .dictate
        }
    }
}

enum ModelSortOption: String, CaseIterable, Identifiable {
    case provider = "Provider"
    case accuracy = "Accuracy"
    case speed = "Speed"

    var id: String {
        self.rawValue
    }
}

enum SpeechProviderFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case bodhan = "Bodhan AI"
    case nvidia = "NVIDIA"
    case apple = "Apple"
    case cohere = "Cohere"
    case openai = "OpenAI"
    case qwen = "Qwen"

    var id: String {
        self.rawValue
    }

    var displayName: String {
        self == .nvidia ? "FluidVoice / NVIDIA" : self.rawValue
    }
}

enum AISettingsLayout {
    static let labelWidth: CGFloat = 110
    static let pickerWidth: CGFloat = 220
    static let controlHeight: CGFloat = 34
    static let providerRowControlHeight: CGFloat = 34
    static let actionMinWidth: CGFloat = 120
    static let compactActionMinWidth: CGFloat = 96
    static let wideActionMinWidth: CGFloat = 140
    static let primaryActionMinWidth: CGFloat = 150
    static let promptEditorControlColumnWidth: CGFloat = 340
    static let stylesSectionSpacing: CGFloat = 28
    static let editModeControlWidth: CGFloat = 260
    static let rowLeadingIndent: CGFloat = labelWidth + 12
}
