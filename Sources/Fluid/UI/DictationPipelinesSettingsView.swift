import SwiftUI

/// Settings UI for ordered per-app & per-website dictation post-processing pipelines
/// (deterministic word/regex replacements and local script hooks).
struct DictationPipelinesSettingsSection: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme
    @State private var isAddingPipeline = false
    @State private var draftName = ""
    @State private var draftTargetKind: DictationPipelineTargetKind = .app
    @State private var draftTargetIdentifier = ""
    @State private var draftStepKind: StepEditorKind = .word
    @State private var draftFind = ""
    @State private var draftReplace = ""
    @State private var draftScriptCommand = ""

    private enum StepEditorKind: String, CaseIterable, Identifiable {
        case word = "Word Replace"
        case regex = "Regex Replace"
        case script = "Script Hook"
        var id: String {
            self.rawValue
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            FluidSettingsRow(
                title: "Custom App & Website Pipelines",
                description: "Run ordered word/regex replacements or local scripts (JSON context on stdin, transformed text on stdout) per app bundle ID or website host."
            ) {
                Button(self.isAddingPipeline ? "Cancel" : "Add Pipeline") {
                    self.isAddingPipeline.toggle()
                }
                .fluidAction()
            }

            if self.isAddingPipeline {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Pipeline name (e.g. Slack Formatting)", text: self.$draftName)
                        .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        Picker("Scope", selection: self.$draftTargetKind) {
                            ForEach(DictationPipelineTargetKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .frame(width: 180)

                        if self.draftTargetKind != .global {
                            TextField(
                                self.draftTargetKind == .app ? "Bundle ID (e.g. com.tinyspeck.slackmacgap)" : "Website host (e.g. app.slack.com)",
                                text: self.$draftTargetIdentifier
                            )
                            .textFieldStyle(.roundedBorder)
                        }
                    }

                    Picker("First step", selection: self.$draftStepKind) {
                        ForEach(StepEditorKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch self.draftStepKind {
                    case .word:
                        HStack(spacing: 8) {
                            TextField("Find phrase", text: self.$draftFind).textFieldStyle(.roundedBorder)
                            TextField("Replace with", text: self.$draftReplace).textFieldStyle(.roundedBorder)
                        }
                    case .regex:
                        HStack(spacing: 8) {
                            TextField("Regex pattern", text: self.$draftFind).textFieldStyle(.roundedBorder)
                            TextField("Replacement template ($1, $2...)", text: self.$draftReplace).textFieldStyle(.roundedBorder)
                        }
                    case .script:
                        TextField("Command (e.g. node ~/scripts/format.mjs or /usr/local/bin/fmt)", text: self.$draftScriptCommand)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        Spacer()
                        Button("Save Pipeline") {
                            self.saveDraftPipeline()
                        }
                        .fluidAction(.primary)
                        .disabled(!self.canSaveDraft)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(self.theme.look.sheet))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(self.theme.look.edge.opacity(0.5), lineWidth: 1))
            }

            if !self.settings.dictationPipelines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(self.settings.dictationPipelines) { pipeline in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pipeline.name)
                                    .fluidText(.rowTitle)
                                Text("\(pipeline.targetKind.displayName)\(pipeline.targetIdentifier.isEmpty ? "" : ": \(pipeline.targetIdentifier)") · \(pipeline.steps.count) step\(pipeline.steps.count == 1 ? "" : "s")")
                                    .fluidText(.label)
                                    .foregroundStyle(self.theme.look.secondaryText)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { pipeline.enabled },
                                set: { enabled in self.setPipelineEnabled(pipeline.id, enabled: enabled) }
                            ))
                            .fluidSettingsSwitch()
                            Button(role: .destructive) {
                                self.deletePipeline(pipeline.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(self.theme.look.secondaryText)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    private var canSaveDraft: Bool {
        guard !self.draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if self.draftTargetKind != .global,
           self.draftTargetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return false
        }
        switch self.draftStepKind {
        case .word, .regex:
            return !self.draftFind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .script:
            return !self.draftScriptCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func saveDraftPipeline() {
        let stepKind: DictationPipelineStepKind
        switch self.draftStepKind {
        case .word:
            stepKind = .wordReplacement(find: self.draftFind, replace: self.draftReplace)
        case .regex:
            stepKind = .regexReplacement(pattern: self.draftFind, replace: self.draftReplace)
        case .script:
            stepKind = .scriptHook(command: self.draftScriptCommand.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let pipeline = DictationPipeline(
            name: self.draftName.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true,
            targetKind: self.draftTargetKind,
            targetIdentifier: self.draftTargetKind == .global
                ? ""
                : self.draftTargetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines),
            steps: [
                DictationPipelineStep(name: self.draftStepKind.rawValue, enabled: true, kind: stepKind),
            ]
        )
        var current = self.settings.dictationPipelines
        current.append(pipeline)
        self.settings.dictationPipelines = current
        self.draftName = ""
        self.draftTargetIdentifier = ""
        self.draftFind = ""
        self.draftReplace = ""
        self.draftScriptCommand = ""
        self.isAddingPipeline = false
    }

    private func setPipelineEnabled(_ id: UUID, enabled: Bool) {
        var current = self.settings.dictationPipelines
        if let idx = current.firstIndex(where: { $0.id == id }) {
            current[idx].enabled = enabled
            self.settings.dictationPipelines = current
        }
    }

    private func deletePipeline(_ id: UUID) {
        var current = self.settings.dictationPipelines
        current.removeAll { $0.id == id }
        self.settings.dictationPipelines = current
    }
}
