//
//  CustomDictionaryView.swift
//  fluid
//
//  Custom dictionary for correcting commonly misheard words.
//  Created: 2025-12-21
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class DictionaryReloadTracker {
    var needsReload = true
}

struct CustomDictionaryView: View {
    var formattingOnly = false
    @State private var isAddingWord = false
    @State private var newWordFocusRequest = 0
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var modelInstallations = SpeechModelInstallationSnapshot.shared
    @State private var pronunciationRevisionNotice: String?
    @State private var pronunciationRevisionNoticeRefresh: UInt64 = 0

    /// A row picked in the sidebar search. Opening it is the reveal; the binding is
    /// cleared so the same row can be picked again later.
    @Binding var revealTarget: AppSearchHit.Target?

    /// A reference, so marking the page stale doesn't redraw it while it's hidden.
    @State private var reloadTracker = DictionaryReloadTracker()
    @State private var entries: [SettingsStore.CustomDictionaryEntry] = SettingsStore.shared.customDictionaryEntries
    @State private var boostTerms: [ParakeetVocabularyStore.VocabularyConfig.Term] = []
    @State private var editingEntry: SettingsStore.CustomDictionaryEntry?

    @State private var boostStatusMessage = "Add custom words for better Parakeet recognition."
    @State private var boostHasError = false
    @State private var vocabBoostingEnabled: Bool = SettingsStore.shared.vocabularyBoostingEnabled
    @State private var isCustomWordsPresented = false
    @State private var isBoostWordEditorPresented = false
    @State private var editingBoostTermIndex: Int?
    @State private var boostTermText = ""
    @State private var boostTermStrength: BoostStrengthPreset = .balanced

    @State private var wizardStep: DictionaryWordWizardStep = .spelling
    @State private var wizardSavedWord = ""
    @State private var trainingReplacement = ""
    @State private var trainingSaveID: UUID?
    @State private var trainingVariants: [String] = []
    @State private var manualTrainingSpellings = Set<String>()
    @AppStorage("DictionarySharedFeatureMatcherEnabled") private var pronunciationEnabled = DictionaryMatcherExperiment.defaultEnabled
    @State private var pronunciationMatchingEnabled = SettingsStore.shared.pronunciationMatchingEnabled
    @State private var trainingPronunciationEnrollments: [PronunciationEnrollmentCapture] = []
    @State private var trainingSampleCount = 0
    @State private var lastTrainingOutput = ""
    @State private var trainingAttempts: [String] = []
    @State private var lastTrainingOutputIsCovered = false
    @State private var consecutiveCoveredCaptures = 0
    @State private var trainingStatusMessage = "Type the correct text."
    @State private var trainingHasError = false
    @State private var isTrainingActive = false
    @State private var isTrainingStarting = false
    @State private var isTrainingRecording = false
    @State private var trainingStopRequestedDuringStart = false
    @State private var isTrainingProcessing = false
    @State private var isAutomaticTrainingEnabled = false
    @StateObject private var trainingRestart = DictionaryTrainingRestart()
    @State private var replacementConfirmation: ReplacementConfirmation?
    @State private var manualSourceWord = ""
    @State private var manualReturnStep: DictionaryWordWizardStep = .spelling
    @State private var manualDraft = DictionaryManualDraft()
    @State private var manualEntryFocusRequest = 0
    @FocusState private var manualReplacementFocused: Bool
    @State private var isPunctuationDictionaryPresented = false
    @State private var punctuationAutoConvertEnabled = SettingsStore.shared.autoConvertPunctuationEnabled
    @State private var punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
    @State private var punctuationRules = SettingsStore.shared.punctuationDictionaryRules
    @State private var formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
    @State private var editingFormattingAction: SettingsStore.SpokenFormattingAction?
    @State private var formattingActionAliasesText = ""
    @State private var isFormattingResetAlertPresented = false
    @State private var isPunctuationInfoExpanded = false
    @State private var isPunctuationRuleEditorPresented = false
    @State private var editingPunctuationRuleID: UUID?
    @State private var punctuationAliasesText = ""
    @State private var punctuationSymbolText = ""
    private var normalizedTrainingReplacement: String {
        self.trainingReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activePronunciationMatching: Bool {
        self.pronunciationEnabled && SettingsStore.shared.selectedSpeechModel.supportsPronunciationMatching
    }

    private var trainingProgress: DictionaryTrainingProgress {
        DictionaryTrainingProgress(
            spellingCount: self.trainingSampleCount,
            pronunciationCount: self.trainingPronunciationEnrollments.count,
            pronunciationEnabled: self.activePronunciationMatching
        )
    }

    private var trainingFinalOutputIsReady: Bool {
        self.trainingProgress.spellingReady
    }

    private var trainingAlreadyCorrectWithoutReplacement: Bool {
        !self.trainingProgress.pronunciationReady && self.trainingProgress.spellingAlreadyCorrect(
            variants: self.trainingVariants,
            lastOutput: self.lastTrainingOutput,
            target: self.normalizedTrainingReplacement
        )
    }

    private var canRecordTrainingSample: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            !self.isTrainingProcessing &&
            !self.asr.isRunning &&
            self.trainingSampleCount < CustomDictionaryTrainingMerge.maxSamples
    }

    private var canRetryTrainingAfterMaximum: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            !self.trainingFinalOutputIsReady &&
            !self.trainingAlreadyCorrectWithoutReplacement &&
            !self.isTrainingRecording &&
            !self.isTrainingProcessing &&
            !self.asr.isRunning &&
            self.trainingSampleCount >= CustomDictionaryTrainingMerge.maxSamples
    }

    private var canAddTrainedReplacement: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            (!self.trainingVariants.isEmpty || self.trainingProgress.pronunciationReady) &&
            !self.isTrainingRecording &&
            !self.isTrainingProcessing &&
            self.trainingFinalOutputIsReady
    }

    private var manualTriggers: [String] {
        CustomDictionaryManualEntry.normalizedDraftTriggers(self.manualDraft.triggers, caseSensitive: self.manualDraft.caseSensitive)
    }

    private var manualDuplicateTriggers: [String] {
        self.allExistingTriggers().duplicates(self.manualTriggers, caseSensitive: self.manualDraft.caseSensitive)
    }

    private var sanitizedManualReplacement: String {
        CustomDictionaryManualEntry.sanitizedReplacement(self.manualDraft.replacement)
    }

    private var canAddManualReplacement: Bool {
        !self.manualTriggers.isEmpty &&
            !self.sanitizedManualReplacement.isEmpty &&
            self.manualDuplicateTriggers.isEmpty
    }

    private var isManualEntryBlocked: Bool {
        self.isTrainingStarting || self.isTrainingRecording || self.isTrainingProcessing || self.isAutomaticTrainingEnabled
    }

    private var punctuationEditorTitle: String {
        self.editingPunctuationRuleID == nil ? "Add Rule" : "Edit Rule"
    }

    private var normalizedPunctuationAliases: [String] {
        SettingsStore.PunctuationDictionaryRule.normalizedAliases(
            self.punctuationAliasesText.components(separatedBy: .newlines)
        )
    }

    private var normalizedPunctuationSymbol: String? {
        SettingsStore.PunctuationDictionaryRule.normalizedSymbol(self.punctuationSymbolText)
    }

    private var canSavePunctuationRule: Bool {
        !self.normalizedPunctuationAliases.isEmpty && self.normalizedPunctuationSymbol != nil
    }

    private var punctuationPreviewPrefix: String {
        SettingsStore.normalizedPunctuationDictionaryPrefix(self.punctuationPrefix) ?? SettingsStore.defaultPunctuationDictionaryPrefix
    }

    private var boostEditorTitle: String {
        self.editingBoostTermIndex == nil ? "Add Word" : "Edit Word"
    }

    private var normalizedBoostTermText: String {
        self.boostTermText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isBoostTermDuplicate: Bool {
        self.existingBoostTerms(excludingIndex: self.editingBoostTermIndex)
            .contains(self.normalizedBoostTermText.lowercased())
    }

    private var canSaveBoostTerm: Bool {
        !self.normalizedBoostTermText.isEmpty && !self.isBoostTermDuplicate
    }

    private enum DictionaryHeaderControlLayout {
        static let controlsWidth: CGFloat = 194
        static let toggleColumnWidth: CGFloat = 54
        static let actionButtonWidth: CGFloat = 128
        static let actionButtonLabelWidth: CGFloat = 104
        static let controlHeight: CGFloat = 36
    }

    var body: some View {
        Group {
            if self.formattingOnly {
                self.punctuationDictionarySection
            } else {
                ZStack {
                    if self.isAddingWord {
                        self.addWordPage
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    } else {
                        self.dictionaryHome
                            .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(self.pageAnimation, value: self.isAddingWord)
            }
        }
        .dismissTextFocusOnBackgroundTap()
        .task(id: self.revealTarget) {
            self.revealSearchTarget()
        }
        .task(id: self.pronunciationRevisionNoticeRequest) {
            self.pronunciationRevisionNotice = nil
            guard !self.formattingOnly,
                  let descriptor = self.modelInstallations.installedDescriptor(for: self.settings.selectedSpeechModel),
                  descriptor.variant == .mini || descriptor.variant == .pico
            else { return }
            let entryIDs = Set(self.settings.customDictionaryEntries.map(\.id))
            let profiles = await PronunciationDictionaryStore.shared.allProfiles()
            guard !Task.isCancelled,
                  descriptor.pronunciationModelKey == self.modelInstallations.installedDescriptor(for: self.settings.selectedSpeechModel)?.pronunciationModelKey
            else { return }
            self.pronunciationRevisionNotice = DictionaryPronunciationRevisionPolicy.notice(profiles: profiles, descriptor: descriptor, entryIDs: entryIDs)
        }
        .overlay {
            if let confirmation = self.replacementConfirmation {
                ReplacementConfirmationToast(confirmation: confirmation)
                    .padding(self.theme.metrics.spacing.xl)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .fluidPopup(item: self.$editingEntry, size: .fitted, dismissesOnOutsideClick: false) { entry in
            EditDictionaryEntrySheet(
                entry: entry,
                existingTriggers: self.allExistingTriggers(excluding: entry.id),
                isCaptureBusy: self.asr.isRunning || self.isTrainingStarting || self.isTrainingRecording || self.isTrainingProcessing || self.isAutomaticTrainingEnabled
            ) { updatedEntry in
                if let index = self.entries.firstIndex(where: { $0.id == updatedEntry.id }) {
                    let previousReplacement = self.entries[index].replacement
                    self.entries[index] = updatedEntry
                    self.saveEntries()
                    Task {
                        if PronunciationProfileEditPolicy.shouldDiscardProfile(
                            previousReplacement: previousReplacement,
                            updatedReplacement: updatedEntry.replacement
                        ) {
                            try? await PronunciationDictionaryStore.shared.delete(dictionaryEntryID: updatedEntry.id)
                        } else {
                            try? await PronunciationDictionaryStore.shared.updateLabel(
                                dictionaryEntryID: updatedEntry.id,
                                label: updatedEntry.replacement
                            )
                        }
                    }
                }
            }
            .environmentObject(self.appServices)
        }
        .onReceive(SettingsStore.shared.objectWillChange) { _ in self.reloadTracker.needsReload = true }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.reloadTracker.needsReload = true
        }
        .onAppear {
            guard self.reloadTracker.needsReload else { return }
            self.reloadTracker.needsReload = false
            if !self.formattingOnly {
                self.entries = SettingsStore.shared.customDictionaryEntries
                self.loadBoostTerms()
                self.pronunciationMatchingEnabled = SettingsStore.shared.pronunciationMatchingEnabled
            }
            self.punctuationAutoConvertEnabled = SettingsStore.shared.autoConvertPunctuationEnabled
            self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
        }
        .onReceive(NotificationCenter.default.publisher(for: .parakeetVocabularyDidChange)) { _ in
            self.reloadTracker.needsReload = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .dictionaryReplacementsDidChange)) { _ in
            self.reloadTracker.needsReload = true
            guard !self.formattingOnly else { return }
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.pronunciationRevisionNoticeRefresh &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsBackupDidRestore)) { _ in
            guard !self.formattingOnly else { return }
            self.pronunciationRevisionNoticeRefresh &+= 1
        }
        .onReceive(self.asr.$isDictionaryTrainingCaptureActive.removeDuplicates().dropFirst()) { active in
            guard !self.formattingOnly, !active else { return }
            self.handleTrainingCaptureEndedElsewhere()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            guard self.trainingRestart.isWaiting else { return }
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
        }
        .onChange(of: self.pronunciationEnabled) { _, enabled in
            guard !enabled else { return }
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
            self.trainingPronunciationEnrollments = []
            if self.trainingSaveID != nil {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
                self.trainingHasError = true
                self.trainingStatusMessage = "Pronunciation learning was turned off. Try saving your spelling corrections again."
            }
        }
        .onDisappear {
            guard !self.formattingOnly else { return }
            self.trainingRestart.cancel()
            if self.trainingSaveID != nil {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
            }
            self.isAutomaticTrainingEnabled = false
            DictionaryTrainingEndpointMonitor.shared.stop()
            guard self.isTrainingRecording else { return }
            Task { @MainActor in
                await self.stopTrainingSample()
            }
        }
    }

    // MARK: - Page Header

    private var pageAnimation: Animation? {
        self.reduceMotion ? nil : .timingCurve(0.22, 0.8, 0.25, 1, duration: 0.34)
    }

    private var isTrainingBusy: Bool {
        self.isTrainingStarting || self.isTrainingRecording || self.isTrainingProcessing || self.trainingSaveID != nil
    }

    private var dictionaryHome: some View {
        DictionaryHomeList(
            entries: self.entries,
            notice: self.pronunciationRevisionNotice,
            actions: DictionaryHomeActions(
                addWord: self.openAddWord,
                edit: { self.editingEntry = $0 },
                delete: self.deleteEntry,
                importDictionary: self.importDictionary,
                exportDictionary: self.exportDictionary,
                openCustomWords: self.presentCustomWords
            ),
            isCustomWordsPresented: self.$isCustomWordsPresented
        ) {
            self.customWordsPopover(showsBoostingSwitch: true)
                .padding(self.theme.metrics.spacing.md)
        }
    }

    private var addWordPage: some View {
        FluidScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                Button(action: self.closeAddWord) {
                    Label("Dictionary", systemImage: "chevron.left")
                }
                .fluidAction()
                .disabled(self.isTrainingBusy)
                .help(self.isTrainingBusy ? "Pause learning before leaving" : "Back to your words")
                self.trainReplacementSection
            }
            .fluidPageContent()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fluidCanvas()
    }

    /// Resetting on open, not close, keeps the outgoing page unchanged while it slides away.
    private func openAddWord() {
        self.manualDraft = .init()
        self.manualSourceWord = ""
        self.startNewDictionaryWord()
        self.isAddingWord = true
    }

    private func closeAddWord() {
        guard !self.isTrainingBusy else { return }
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false
        self.isAddingWord = false
    }

    private func settingsIconTile(systemName: String) -> some View {
        FluidGlyphTile(systemImage: systemName, size: 34)
    }

    private var trainReplacementSection: some View {
        ThemedCard(style: .standard, hoverEffect: false) {
            if self.wizardStep == .manual {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                    Button { self.wizardStep = self.manualReturnStep } label: {
                        Label("Back", systemImage: "chevron.left")
                    }.fluidAction()
                    Text("Add a correction")
                        .fluidText(.groupTitle)
                        .foregroundStyle(self.theme.look.text)
                    Text("When FluidVoice types the wrong version, we’ll change it to your word.")
                        .fluidText(.body)
                        .foregroundStyle(self.theme.look.secondaryText)
                    self.manualReplacementComposer
                }
            } else {
                DictionaryWordWizard(
                    word: self.$trainingReplacement,
                    step: self.wizardStep,
                    count: self.trainingSampleCount,
                    heard: self.lastTrainingOutput,
                    variants: self.trainingVariants,
                    busy: self.isTrainingRecording || self.isTrainingProcessing || self.isTrainingStarting || self.trainingRestart.isWaiting,
                    recording: self.isTrainingRecording,
                    processing: self.isTrainingProcessing || self.isTrainingStarting,
                    starting: self.isTrainingStarting,
                    error: self.trainingHasError ? self.trainingStatusMessage : nil,
                    voiceSupported: self.activePronunciationMatching,
                    alreadyCorrect: self.trainingAlreadyCorrectWithoutReplacement,
                    savedWord: self.wizardSavedWord,
                    onContinue: {
                        let captures = self.trainingSampleCount
                        self.wizardStep = captures >= 3 ? .review : .recording
                    },
                    onRecord: {
                        self.wizardStep = .recording
                        Task { await self.startAutomaticTrainingIfIdle() }
                    },
                    onSave: {
                        Task { await self.addTrainedReplacement() }
                    },
                    onBack: { self.wizardStep = .spelling },
                    onNewWord: self.startNewDictionaryWord,
                    onManual: {
                        self.manualReturnStep = self.wizardStep
                        if self.manualSourceWord != self.normalizedTrainingReplacement || self.manualDraft.replacement.isEmpty {
                            self.manualSourceWord = self.normalizedTrainingReplacement
                            self.manualDraft = .init(triggers: self.trainingVariants.joined(separator: ", "), replacement: self.normalizedTrainingReplacement)
                        }
                        self.wizardStep = .manual
                    },
                    onPracticeMore: {
                        self.trainingReplacement = self.wizardSavedWord
                        self.wizardStep = .recording
                    },
                    onRedo: {
                        guard !self.isTrainingRecording, !self.isTrainingProcessing, !self.isTrainingStarting else { return }
                        self.resetTraining(keepingWord: true)
                        self.wizardStep = .recording
                    },
                    wordFocusRequest: self.newWordFocusRequest,
                    automaticCaptureActive: self.isAutomaticTrainingEnabled,
                    waiting: self.trainingRestart.isWaiting,
                    canSave: self.canAddTrainedReplacement || self.trainingAlreadyCorrectWithoutReplacement,
                    onPauseRecording: { Task { await self.pauseAutomaticTraining() } },
                    onAddSpelling: self.addManualTrainingSpelling,
                    onRemoveSpelling: self.removeTrainingVariant,
                    audioLevels: self.asr.audioLevelPublisher,
                    pronunciationNotice: self.trainingProgress.pronunciationNotice,
                    pronunciationIncomplete: self.activePronunciationMatching && !self.trainingProgress.pronunciationReady,
                    attempts: self.trainingAttempts
                )
                .onChange(of: self.trainingReplacement) { oldValue, newValue in
                    self.handleTrainingReplacementChange(oldValue: oldValue, newValue: newValue)
                }
                .task { await DictionaryTrainingEndpointMonitor.shared.prepare() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var manualReplacementComposer: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                    self.manualTriggerField
                    self.manualReplacementField
                }

                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    self.manualTriggerField
                    self.manualReplacementField
                }
            }

            DictionaryCaseMatchingToggle(isOn: self.$manualDraft.caseSensitive)

            if !self.manualDuplicateTriggers.isEmpty {
                FluidWarningLabel("Already used: \(self.manualDuplicateTriggers.joined(separator: ", "))")
            }

            if !self.manualTriggers.isEmpty || !self.manualDraft.replacement.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(self.manualTriggers, id: \.self) { trigger in
                        FluidChip(text: trigger)
                    }

                    Image(systemName: "arrow.right")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.tertiaryText)

                    Text(CustomDictionaryManualEntry.replacementDisplayText(self.sanitizedManualReplacement))
                        .fluidText(.label).fontWeight(.semibold)
                        .foregroundStyle(self.theme.look.text)
                }
            }

            Spacer(minLength: 0)

            Button {
                self.addManualReplacementIfValid()
            } label: {
                Label("Save correction", systemImage: "checkmark")
            }
            .fluidAction(.primary)
            .disabled(!self.canAddManualReplacement)
        }
    }

    private var manualTriggerField: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text("Replace")
                .fluidText(.label).fontWeight(.semibold)

            TextField("fluid voice, fluid boys", text: self.$manualDraft.triggers)
                .dictionaryInputChrome()
                .accessibilityLabel("Text to replace")
                .onSubmit { self.addManualReplacementIfValid() }

            Text("Separate different versions with commas. Enter only commas to replace comma punctuation.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }

    private var manualReplacementField: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text("With")
                .fluidText(.label).fontWeight(.semibold)
            TextField("FluidVoice", text: self.$manualDraft.replacement)
                .dictionaryInputChrome()
                .focused(self.$manualReplacementFocused)
                .accessibilityLabel("Correct spelling")
                .onSubmit { self.addManualReplacementIfValid() }
                .task(id: self.manualEntryFocusRequest) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    self.manualReplacementFocused = true
                }
            Text("The spelling you want in your transcription.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }

    private var pronunciationRevisionNoticeRequest: String {
        "\(self.settings.selectedSpeechModel.rawValue):\(self.modelInstallations.installedArchiveHashes[self.settings.selectedSpeechModel.id] ?? ""): \(self.pronunciationRevisionNoticeRefresh)"
    }

    // MARK: - Your Dictionary

    private var punctuationDictionarySection: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
            self.settingsIconTile(systemName: "textformat")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Spoken Formatting")
                        .fluidText(.groupTitle)
                    Text("\(SettingsStore.SpokenFormattingAction.allCases.count) actions · \(self.punctuationRules.count) punctuation")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.tertiaryText)
                }
                Text("Use a start word to safely insert formatting actions, punctuation, and symbols.")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            self.punctuationDictionaryControls
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var punctuationDictionaryControls: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
            Button {
                self.presentPunctuationDictionary()
            } label: {
                Label("Modify", systemImage: "slider.horizontal.3")
                    .frame(width: Self.DictionaryHeaderControlLayout.actionButtonLabelWidth)
            }
            .frame(width: Self.DictionaryHeaderControlLayout.actionButtonWidth)
            .fluidAction()
            .help("Modify spoken formatting")
            .fluidPopover(isPresented: self.$isPunctuationDictionaryPresented, arrowEdge: .top) {
                self.punctuationDictionaryPopover
            }

            self.punctuationDictionaryToggle
        }
        .frame(width: Self.DictionaryHeaderControlLayout.controlsWidth, height: Self.DictionaryHeaderControlLayout.controlHeight, alignment: .leading)
    }

    private var punctuationDictionaryToggle: some View {
        Toggle("Spoken Formatting", isOn: self.$punctuationAutoConvertEnabled)
            .labelsHidden()
            .fluidSwitch()
            .onChange(of: self.punctuationAutoConvertEnabled) { _, newValue in
                SettingsStore.shared.autoConvertPunctuationEnabled = newValue
            }
            .frame(width: Self.DictionaryHeaderControlLayout.toggleColumnWidth, alignment: .trailing)
            .help("Turn Spoken Formatting on or off.")
    }

    // MARK: - Custom Words

    private func customWordsPopover(showsBoostingSwitch: Bool) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom Words")
                        .fluidText(.groupTitle)

                    Text("Best for rare names and terms that sound different from everyday words.")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                }

                Spacer()

                FluidCloseButton { self.closeCustomWords() }
            }

            if showsBoostingSwitch {
                HStack {
                    Text("Boosting")
                        .fluidText(.body).fontWeight(.semibold)
                        .foregroundStyle(self.theme.look.text)
                    Spacer()
                    Toggle("Boosting", isOn: self.$vocabBoostingEnabled)
                        .labelsHidden()
                        .fluidSwitch()
                        .onChange(of: self.vocabBoostingEnabled) { _, enabled in
                            SettingsStore.shared.vocabularyBoostingEnabled = enabled
                        }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Use cautiously")
                    .fluidText(.label).fontWeight(.semibold)
                    .foregroundStyle(self.theme.look.text)
                Text("FluidVoice may sometimes use these words when you meant something similar.")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if self.isBoostWordEditorPresented {
                self.boostWordEditor
            } else {
                HStack {
                    Button {
                        self.startAddingBoostTerm()
                    } label: {
                        Label("Add Word", systemImage: "plus")
                    }
                    .fluidAction(.primary)

                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Words")
                        .fluidText(.label).fontWeight(.semibold)
                    Text("These words get extra recognition help while Boosting is enabled.")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                }

                if self.boostTerms.isEmpty {
                    self.dictionaryEmptyState(
                        title: "No custom words yet",
                        detail: "Add a name or term that needs a little extra recognition help."
                    )
                } else {
                    FluidScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: self.theme.metrics.spacing.sm) {
                            ForEach(Array(self.boostTerms.enumerated()), id: \.offset) { index, term in
                                BoostTermRow(
                                    term: term,
                                    onEdit: {
                                        self.editBoostTerm(at: index)
                                    },
                                    onDelete: {
                                        self.deleteBoostTerm(at: index)
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 235)
                }
            }

            if self.boostHasError {
                FluidWarningLabel(self.boostStatusMessage)
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 640, alignment: .leading)
        .onDisappear {
            self.dismissBoostTermEditor()
        }
    }

    private var boostWordEditor: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.boostEditorTitle)
                .fluidText(.label).fontWeight(.semibold)

            VStack(alignment: .leading, spacing: 6) {
                Text("Word or Phrase")
                    .fluidText(.label).fontWeight(.semibold)
                TextField("FluidVoice", text: self.$boostTermText)
                    .fluidText(.body)
                    .dictionaryInputChrome()
                    .onSubmit { self.saveBoostTermIfValid() }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Word Priority")
                    .fluidText(.label).fontWeight(.semibold)
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    ForEach(BoostStrengthPreset.allCases) { preset in
                        let isSelected = self.boostTermStrength == preset
                        Button(preset.rawValue) { self.boostTermStrength = preset }
                            .buttonStyle(FluidTabButtonStyle(isSelected: isSelected))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Word Priority")
                Text(self.boostTermStrength.hint)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }

            if self.isBoostTermDuplicate {
                FluidWarningLabel("This word already exists.")
            }

            HStack {
                Spacer()

                Button("Clear") {
                    self.clearBoostTermFields()
                }
                .fluidAction()

                Spacer()

                Button("Cancel") {
                    self.dismissBoostTermEditor()
                }
                .fluidAction()

                Button("Save Word") {
                    self.saveBoostTermIfValid()
                }
                .fluidAction(.primary)
                .disabled(!self.canSaveBoostTerm)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationDictionaryPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Spoken Formatting")
                            .fluidText(.groupTitle)

                        Button {
                            withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                self.isPunctuationInfoExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .fluidAction(size: .icon)
                        .help("About spoken formatting")
                        .accessibilityLabel("About spoken formatting")
                    }

                    Text("Use one start word for formatting actions, punctuation, and symbols.")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                }

                Spacer()

                FluidCloseButton { self.closePunctuationDictionary() }
            }
            .padding(.horizontal, self.theme.metrics.spacing.lg)
            .padding(.top, self.theme.metrics.spacing.lg)
            .padding(.bottom, self.theme.metrics.spacing.md)

            FluidScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                    self.spokenFormattingStatusRow

                    if self.isPunctuationInfoExpanded {
                        self.punctuationDictionaryInfoPanel
                    }

                    HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Start Word")
                                .fluidText(.label).fontWeight(.semibold)
                            Text("Say this first so normal words do not change.")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                            TextField("literal", text: self.$punctuationPrefix)
                                .dictionaryInputChrome()
                                .onSubmit { self.savePunctuationDictionaryPrefix() }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Try Saying")
                                .fluidText(.label).fontWeight(.semibold)
                            Text("Examples of what FluidVoice will type.")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                            self.punctuationTrySayingPreview
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }

                    self.formattingActionsSection
                    self.punctuationRulesSection

                    HStack {
                        Spacer()
                        Button("Reset All Defaults") {
                            self.isFormattingResetAlertPresented = true
                        }
                        .fluidAction(.destructive)
                    }
                }
                .padding(.horizontal, self.theme.metrics.spacing.lg)
                .padding(.bottom, self.theme.metrics.spacing.lg)
            }
            .frame(maxHeight: 650)
        }
        .frame(width: 680, alignment: .leading)
        .onDisappear {
            self.savePunctuationDictionaryPrefix()
        }
        .alert(
            "Reset Spoken Formatting?",
            isPresented: self.$isFormattingResetAlertPresented
        ) {
            Button("Reset All Defaults", role: .destructive) {
                self.resetPunctuationDictionary()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces the start word, formatting action phrases and enabled states, and every punctuation rule with their defaults.")
        }
    }

    private var spokenFormattingStatusRow: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            Image(systemName: self.punctuationAutoConvertEnabled ? "checkmark.circle.fill" : "pause.circle.fill")
                .foregroundStyle(
                    self.punctuationAutoConvertEnabled
                        ? self.theme.look.text
                        : self.theme.look.secondaryText
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(self.punctuationAutoConvertEnabled ? "Spoken Formatting is On" : "Spoken Formatting is Off")
                    .fluidText(.body).fontWeight(.semibold)
                Text(
                    self.punctuationAutoConvertEnabled
                        ? "Formatting actions and punctuation will run after the start word."
                        : "Your rules stay saved, but they will not change dictated text."
                )
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
            }

            Spacer()

            Toggle("Spoken Formatting", isOn: self.$punctuationAutoConvertEnabled)
                .labelsHidden()
                .fluidSwitch()
                .accessibilityLabel("Spoken Formatting")
                .onChange(of: self.punctuationAutoConvertEnabled) { _, newValue in
                    SettingsStore.shared.autoConvertPunctuationEnabled = newValue
                }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var formattingActionsSection: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Formatting Actions")
                    .fluidText(.body).fontWeight(.semibold)
                Text("Fixed invisible actions with spoken phrases you can personalize.")
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }

            VStack(spacing: self.theme.metrics.spacing.sm) {
                ForEach(SettingsStore.SpokenFormattingAction.allCases) { action in
                    self.formattingActionRow(action)
                }
            }

            if let action = self.editingFormattingAction {
                self.formattingActionEditor(action)
            }
        }
    }

    private var punctuationRulesSection: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Punctuation")
                        .fluidText(.body).fontWeight(.semibold)
                    Text("Spoken names that type punctuation or symbols after the start word.")
                        .fluidText(.label)
                        .foregroundStyle(self.theme.look.secondaryText)
                }

                Spacer()

                if !self.isPunctuationRuleEditorPresented {
                    Button {
                        self.startAddingPunctuationRule()
                    } label: {
                        Label("Add Rule", systemImage: "plus")
                    }
                    .fluidAction(.primary)
                }
            }

            if self.isPunctuationRuleEditorPresented {
                self.punctuationRuleEditor
            }

            if self.punctuationRules.isEmpty {
                self.dictionaryEmptyState(
                    title: "No punctuation rules",
                    detail: "Add what you say and what FluidVoice should type."
                )
            } else {
                LazyVStack(spacing: self.theme.metrics.spacing.sm) {
                    ForEach(self.punctuationRules) { rule in
                        PunctuationDictionaryRuleRow(
                            rule: rule,
                            onEdit: { self.editPunctuationRule(rule) },
                            onDelete: { self.deletePunctuationRule(rule) }
                        )
                    }
                }
            }
        }
    }

    private func formattingActionRow(_ action: SettingsStore.SpokenFormattingAction) -> some View {
        let rule = self.formattingActionRule(for: action)
        return HStack(spacing: self.theme.metrics.spacing.md) {
            Text(action.displaySymbol)
                .font(.fluidSystem(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(self.theme.look.text)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                        .fill(self.theme.look.sheet)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .fluidText(.body).fontWeight(.semibold)
                Text(rule.aliases.isEmpty ? "No spoken phrases set" : rule.aliases.joined(separator: ", "))
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: self.theme.metrics.spacing.md)

            Button("Edit") {
                self.startEditingFormattingAction(action)
            }
            .fluidAction()

            Toggle(action.title, isOn: self.formattingActionEnabledBinding(for: action))
                .labelsHidden()
                .fluidSwitch()
                .disabled(rule.aliases.isEmpty)
                .help(rule.aliases.isEmpty ? "Add a spoken phrase before enabling this action." : "Enable \(action.title)")
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func formattingActionEditor(_ action: SettingsStore.SpokenFormattingAction) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text("Edit \(action.title) Phrases")
                .fluidText(.label).fontWeight(.semibold)
            Text("Enter one phrase per line. Clearing every phrase disables this action.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)

            TextEditor(text: self.$formattingActionAliasesText)
                .fluidSmallScrollbars()
                .fluidText(.body)
                .frame(minHeight: 68, maxHeight: 92)
                .scrollContentBackground(.hidden)
                .dictionaryInputChrome(minHeight: 68)
                .accessibilityLabel("Spoken phrases for \(action.title)")

            HStack {
                Spacer()
                Button("Cancel") {
                    self.dismissFormattingActionEditor()
                }
                .fluidAction()

                Button("Save Phrases") {
                    self.saveFormattingActionAliases(action)
                }
                .fluidAction(.primary)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge, lineWidth: 1)
                )
        )
    }

    private var punctuationDictionaryInfoPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Say the start word first, then a formatting action or punctuation name.")
            Text("When you say \"\(self.punctuationPreviewPrefix) next line\", it starts a new line.")
            Text("When you say \"\(self.punctuationPreviewPrefix) comma\", it types \",\".")
            Text("Add one spoken phrase per line. Formatting actions always keep their fixed output.")
        }
        .fluidText(.label)
        .foregroundStyle(self.theme.look.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(self.theme.metrics.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationTrySayingPreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            self.punctuationExampleText(
                spoken: "\(self.punctuationPreviewPrefix) comma",
                typed: ","
            )
            self.punctuationExampleText(
                spoken: "\(self.punctuationPreviewPrefix) next line",
                typed: "New Line"
            )
        }
        .fluidText(.label)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func punctuationExampleText(spoken: String, typed: String) -> Text {
        Text("When you say ")
            .foregroundStyle(self.theme.look.secondaryText) +
            Text("\"\(spoken)\"")
            .foregroundStyle(self.theme.look.text) +
            Text(", it types ")
            .foregroundStyle(self.theme.look.secondaryText) +
            Text("\"\(typed)\"")
            .foregroundStyle(self.theme.look.text)
    }

    private var punctuationRuleEditor: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.punctuationEditorTitle)
                .fluidText(.label).fontWeight(.semibold)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                    self.punctuationAliasesEditor
                    self.punctuationSymbolEditor
                }

                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    self.punctuationAliasesEditor
                    self.punctuationSymbolEditor
                }
            }

            HStack {
                Spacer()

                Button("Clear") {
                    self.clearPunctuationRuleFields()
                }
                .fluidAction()

                Spacer()

                Button("Cancel") {
                    self.dismissPunctuationRuleEditor()
                }
                .fluidAction()

                Button("Save Rule") {
                    self.savePunctuationRuleIfValid()
                }
                .fluidAction(.primary)
                .disabled(!self.canSavePunctuationRule)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationAliasesEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What You Say")
                .fluidText(.label).fontWeight(.semibold)
            Text("One way per line, like comma or full stop.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
            TextEditor(text: self.$punctuationAliasesText)
                .fluidSmallScrollbars()
                .fluidText(.body)
                .frame(minHeight: 64, maxHeight: 86)
                .scrollContentBackground(.hidden)
                .dictionaryInputChrome(minHeight: 64)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var punctuationSymbolEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What It Types")
                .fluidText(.label).fontWeight(.semibold)
            TextField(",", text: self.$punctuationSymbolText)
                .fluidText(.body).fontWeight(.semibold)
                .dictionaryInputChrome()
                .frame(width: 92)
            Text("One punctuation symbol, like , or ?.")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.secondaryText)
        }
    }

    private func dictionaryEmptyState(
        title: String,
        detail: String,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Image(systemName: "plus.circle")
                .font(.fluidSystem(.title3))
                .foregroundStyle(self.theme.look.tertiaryText)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fluidText(.body).fontWeight(.semibold)
                Text(detail)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
            }

            if let action {
                Spacer()

                Button("Add", action: action)
                    .fluidAction()
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.25), lineWidth: 1)
                )
        )
    }

    // MARK: - Actions

    private func saveEntries() {
        SettingsStore.shared.customDictionaryEntries = self.entries
    }

    private func addReplacementEntry(_ entry: SettingsStore.CustomDictionaryEntry) {
        self.entries.insert(entry, at: 0)
        self.saveEntries()
        self.showReplacementConfirmation(
            title: "Replacement added",
            detail: "It is at the top of the list."
        )
    }

    private func addManualReplacementIfValid() {
        guard self.canAddManualReplacement else { return }
        let entry = SettingsStore.CustomDictionaryEntry(
            triggers: self.manualTriggers,
            replacement: self.sanitizedManualReplacement,
            caseSensitive: self.manualDraft.caseSensitive
        )
        self.addReplacementEntry(entry)
        self.wizardSavedWord = entry.replacement
        self.wizardStep = .saved
        self.manualDraft = .init()
    }

    /// Opens the editor for the row the sidebar search matched, so the screen lands on
    /// that word or rule instead of the top of the dictionary.
    private func revealSearchTarget() {
        switch self.revealTarget {
        case let .dictionaryEntry(id):
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.editingEntry = self.entries.first { $0.id == id }
        case let .vocabulary(text):
            self.presentCustomWords()
            if let index = self.boostTerms.firstIndex(where: { $0.text == text }) {
                self.editBoostTerm(at: index)
            }
        case let .punctuation(id):
            self.presentPunctuationDictionary()
            if let rule = self.punctuationRules.first(where: { $0.id == id }) {
                self.editPunctuationRule(rule)
            }
        default:
            return
        }
        self.revealTarget = nil
    }

    private func presentPunctuationDictionary() {
        self.punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
        self.punctuationRules = SettingsStore.shared.punctuationDictionaryRules
        self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
        self.isPunctuationInfoExpanded = false
        self.dismissFormattingActionEditor()
        self.dismissPunctuationRuleEditor()
        self.isPunctuationDictionaryPresented = true
    }

    private func closePunctuationDictionary() {
        self.savePunctuationDictionaryPrefix()
        self.isPunctuationInfoExpanded = false
        self.isPunctuationDictionaryPresented = false
    }

    private func savePunctuationDictionaryPrefix() {
        SettingsStore.shared.punctuationDictionaryPrefix = self.punctuationPrefix
        self.punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
    }

    private func savePunctuationRules() {
        SettingsStore.shared.punctuationDictionaryRules = self.punctuationRules
        self.punctuationRules = SettingsStore.shared.punctuationDictionaryRules
    }

    private func formattingActionRule(
        for action: SettingsStore.SpokenFormattingAction
    ) -> SettingsStore.SpokenFormattingActionRule {
        self.formattingActionRules.first { $0.action == action }
            ?? SettingsStore.SpokenFormattingActionRule(action: action, aliases: [], isEnabled: false)
    }

    private func formattingActionEnabledBinding(
        for action: SettingsStore.SpokenFormattingAction
    ) -> Binding<Bool> {
        Binding(
            get: { self.formattingActionRule(for: action).isEnabled },
            set: { isEnabled in
                guard let index = self.formattingActionRules.firstIndex(where: { $0.action == action }) else { return }
                self.formattingActionRules[index].isEnabled = isEnabled
                self.saveFormattingActionRules()
            }
        )
    }

    private func startEditingFormattingAction(_ action: SettingsStore.SpokenFormattingAction) {
        self.editingFormattingAction = action
        self.formattingActionAliasesText = self.formattingActionRule(for: action).aliases.joined(separator: "\n")
    }

    private func dismissFormattingActionEditor() {
        self.editingFormattingAction = nil
        self.formattingActionAliasesText = ""
    }

    private func saveFormattingActionAliases(_ action: SettingsStore.SpokenFormattingAction) {
        let aliases = SettingsStore.PunctuationDictionaryRule.normalizedAliases(
            self.formattingActionAliasesText.components(separatedBy: .newlines)
        )
        guard let index = self.formattingActionRules.firstIndex(where: { $0.action == action }) else { return }
        self.formattingActionRules[index] = SettingsStore.SpokenFormattingActionRule(
            action: action,
            aliases: aliases,
            isEnabled: aliases.isEmpty ? false : self.formattingActionRules[index].isEnabled
        )
        self.saveFormattingActionRules()
        self.dismissFormattingActionEditor()
    }

    private func saveFormattingActionRules() {
        SettingsStore.shared.spokenFormattingActionRules = self.formattingActionRules
        self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
    }

    private func startAddingPunctuationRule() {
        self.editingPunctuationRuleID = nil
        self.clearPunctuationRuleFields()
        self.isPunctuationRuleEditorPresented = true
    }

    private func savePunctuationRuleIfValid() {
        guard self.canSavePunctuationRule, let symbol = self.normalizedPunctuationSymbol else { return }
        self.savePunctuationDictionaryPrefix()
        let rule = SettingsStore.PunctuationDictionaryRule(
            id: self.editingPunctuationRuleID ?? UUID(),
            aliases: self.normalizedPunctuationAliases,
            symbol: symbol
        )

        if let editingID = self.editingPunctuationRuleID,
           let index = self.punctuationRules.firstIndex(where: { $0.id == editingID })
        {
            self.punctuationRules[index] = rule
        } else {
            self.punctuationRules.insert(rule, at: 0)
        }

        self.savePunctuationRules()
        self.dismissPunctuationRuleEditor()
    }

    private func editPunctuationRule(_ rule: SettingsStore.PunctuationDictionaryRule) {
        self.editingPunctuationRuleID = rule.id
        self.punctuationAliasesText = rule.aliases.joined(separator: "\n")
        self.punctuationSymbolText = rule.symbol
        self.isPunctuationRuleEditorPresented = true
    }

    private func deletePunctuationRule(_ rule: SettingsStore.PunctuationDictionaryRule) {
        self.punctuationRules.removeAll { $0.id == rule.id }
        if self.editingPunctuationRuleID == rule.id {
            self.dismissPunctuationRuleEditor()
        }
        self.savePunctuationRules()
    }

    private func resetPunctuationDictionary() {
        self.punctuationPrefix = SettingsStore.defaultPunctuationDictionaryPrefix
        self.punctuationRules = SettingsStore.defaultPunctuationDictionaryRules
        self.formattingActionRules = SettingsStore.defaultSpokenFormattingActionRules
        self.dismissFormattingActionEditor()
        self.dismissPunctuationRuleEditor()
        self.savePunctuationDictionaryPrefix()
        self.savePunctuationRules()
        self.saveFormattingActionRules()
    }

    private func clearPunctuationRuleFields() {
        self.punctuationAliasesText = ""
        self.punctuationSymbolText = ""
    }

    private func dismissPunctuationRuleEditor() {
        self.editingPunctuationRuleID = nil
        self.clearPunctuationRuleFields()
        self.isPunctuationRuleEditorPresented = false
    }

    private func presentCustomWords() {
        self.loadBoostTerms()
        self.dismissBoostTermEditor()
        self.isCustomWordsPresented = true
    }

    private func closeCustomWords() {
        self.dismissBoostTermEditor()
        self.isCustomWordsPresented = false
    }

    private func startAddingBoostTerm() {
        self.editingBoostTermIndex = nil
        self.clearBoostTermFields()
        self.isBoostWordEditorPresented = true
    }

    private func editBoostTerm(at index: Int) {
        guard self.boostTerms.indices.contains(index) else { return }
        let term = self.boostTerms[index]
        self.editingBoostTermIndex = index
        self.boostTermText = term.text
        self.boostTermStrength = BoostStrengthPreset.nearest(for: term.weight ?? BoostStrengthPreset.balanced.weight)
        self.isBoostWordEditorPresented = true
    }

    private func saveBoostTermIfValid() {
        guard self.canSaveBoostTerm else { return }
        let updatedTerm = ParakeetVocabularyStore.VocabularyConfig.Term(
            text: self.normalizedBoostTermText,
            weight: self.boostTermStrength.weight,
            aliases: []
        )

        if let index = self.editingBoostTermIndex,
           self.boostTerms.indices.contains(index)
        {
            self.boostTerms[index] = ParakeetVocabularyStore.VocabularyConfig.Term(
                text: updatedTerm.text,
                weight: updatedTerm.weight,
                aliases: self.boostTerms[index].aliases
            )
        } else {
            self.boostTerms.append(updatedTerm)
        }

        self.saveBoostTerms()
        self.dismissBoostTermEditor()
    }

    private func clearBoostTermFields() {
        self.boostTermText = ""
        self.boostTermStrength = .balanced
    }

    private func dismissBoostTermEditor() {
        self.editingBoostTermIndex = nil
        self.clearBoostTermFields()
        self.isBoostWordEditorPresented = false
    }

    private func pauseAutomaticTraining() async {
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false
        if self.isTrainingRecording {
            await self.stopTrainingSample()
        }
    }

    private func startAutomaticTrainingIfIdle() async {
        guard !self.isAutomaticTrainingEnabled, !self.isTrainingStarting,
              !self.isTrainingRecording, !self.isTrainingProcessing, !self.trainingRestart.isWaiting
        else { return }
        if self.canRetryTrainingAfterMaximum {
            self.resetTrainingVerificationAttempts()
        }
        guard self.canRecordTrainingSample else { return }
        self.isAutomaticTrainingEnabled = true
        await self.startTrainingSample()
    }

    private func startTrainingSample() async {
        guard self.isAutomaticTrainingEnabled, self.canRecordTrainingSample else {
            self.isAutomaticTrainingEnabled = false
            return
        }
        self.isTrainingActive = true
        self.trainingHasError = false
        self.trainingStatusMessage = ""
        self.trainingStopRequestedDuringStart = false
        self.isTrainingStarting = true
        self.isTrainingRecording = true

        await self.asr.start(forDictionaryTraining: true, requiresPronunciation: false)
        self.isTrainingStarting = false
        if !self.asr.isRunning {
            self.isTrainingRecording = false
            self.trainingStopRequestedDuringStart = false
            self.isAutomaticTrainingEnabled = false
            self.trainingHasError = true
            self.trainingStatusMessage = "Couldn't start recording. Check microphone access and try again."
            return
        }

        if self.trainingStopRequestedDuringStart {
            await self.finishTrainingSampleStop()
            return
        }
        DictionaryTrainingEndpointMonitor.shared.start(asr: self.asr) {
            self.handleAutomaticTrainingSpeechEnd()
        }
    }

    private func stopTrainingSample() async {
        DictionaryTrainingEndpointMonitor.shared.stop()
        guard self.isTrainingRecording else { return }
        guard !self.trainingStopRequestedDuringStart else { return }

        guard !self.isTrainingStarting, self.asr.isRunning else {
            self.trainingStopRequestedDuringStart = true
            self.trainingHasError = false
            self.trainingStatusMessage = "Stopping..."
            return
        }

        await self.finishTrainingSampleStop()
    }

    /// Our own stop clears `isTrainingRecording` before the recorder stops, so reaching here with it
    /// still set means something else ended the capture, such as Escape. Leave the screen idle.
    private func handleTrainingCaptureEndedElsewhere() {
        guard self.isTrainingRecording, !self.isTrainingStarting, !self.isTrainingProcessing else { return }
        DictionaryTrainingEndpointMonitor.shared.stop()
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false
        self.isTrainingRecording = false
        self.trainingStopRequestedDuringStart = false
        self.trainingHasError = true
        self.trainingStatusMessage = "Recording stopped. Press Record to continue."
        DebugLogger.shared.info("DICTIONARY_TRAINING capture ended outside the editor; returning to idle", source: "CustomDictionary")
    }

    private func handleAutomaticTrainingSpeechEnd() {
        guard self.isAutomaticTrainingEnabled, self.isTrainingRecording else { return }
        Task { await self.stopTrainingSample() }
    }

    private func finishTrainingSampleStop() async {
        guard self.isTrainingRecording else { return }
        DictionaryTrainingEndpointMonitor.shared.stop()
        self.isTrainingRecording = false
        self.isTrainingStarting = false
        self.trainingStopRequestedDuringStart = false
        self.isTrainingProcessing = true
        self.trainingHasError = false
        self.trainingStatusMessage = ""

        let pronunciationGeneration = DictionaryMatcherExperiment.generation
        let transcript = await self.asr.stop(forDictionaryTraining: true, captureDictionaryPronunciation: self.activePronunciationMatching)
        self.isTrainingProcessing = false
        guard !CustomDictionaryTrainingMerge.isOversizedResponse(transcript, intendedReplacement: self.normalizedTrainingReplacement) else {
            self.isAutomaticTrainingEnabled = false
            self.trainingHasError = true
            self.trainingStatusMessage = "That was longer than expected. Say only “\(self.normalizedTrainingReplacement)”, then pause. This try wasn’t saved."
            return
        }
        if self.activePronunciationMatching,
           DictionaryMatcherExperiment.generation == pronunciationGeneration,
           CustomDictionaryTrainingMerge.normalizedTrigger(transcript) != nil,
           let enrollment = self.asr.lastDictionaryTrainingResult?.pronunciationEnrollment
        {
            self.trainingPronunciationEnrollments.append(enrollment)
        }
        self.addTrainingVariant(from: transcript)
        if self.trainingHasError {
            self.isAutomaticTrainingEnabled = false
            return
        }
        if self.trainingFinalOutputIsReady || self.trainingAlreadyCorrectWithoutReplacement {
            self.isAutomaticTrainingEnabled = false
            self.wizardStep = .review
        }
        self.continueAutomaticTrainingIfNeeded()
    }

    private var canContinueAutomaticTraining: Bool {
        NSApp.isActive && self.isAutomaticTrainingEnabled && !self.trainingFinalOutputIsReady &&
            !self.trainingAlreadyCorrectWithoutReplacement &&
            self.trainingSampleCount < CustomDictionaryTrainingMerge.maxSamples
    }

    private func continueAutomaticTrainingIfNeeded() {
        guard self.canContinueAutomaticTraining else {
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
            return
        }
        self.trainingRestart.schedule(canContinue: {
            guard self.canContinueAutomaticTraining else {
                self.isAutomaticTrainingEnabled = false
                return false
            }
            return true
        }) {
            await self.startTrainingSample()
        }
    }

    private func resetTrainingVerificationAttempts() {
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingStatusMessage = ""
        self.trainingHasError = false
    }

    private func addTrainingVariant(from transcript: String) {
        guard let detected = CustomDictionaryTrainingMerge.normalizedTrigger(transcript) else {
            self.lastTrainingOutput = ""
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            self.trainingHasError = true
            self.trainingStatusMessage = "Nothing heard. Try again."
            return
        }

        self.lastTrainingOutput = detected
        self.trainingSampleCount = min(self.trainingSampleCount + 1, CustomDictionaryTrainingMerge.maxSamples)
        self.trainingAttempts = Array((self.trainingAttempts + [detected]).suffix(CustomDictionaryTrainingMerge.maxSamples))

        if detected.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame {
            self.lastTrainingOutputIsCovered = true
            self.consecutiveCoveredCaptures += 1
            self.trainingHasError = false
            if self.consecutiveCoveredCaptures >= CustomDictionaryTrainingMerge.readyCoveredCount {
                self.trainingStatusMessage = self.trainingVariants.isEmpty
                    ? "Looks good already. No replacement needed."
                    : "Looks ready. Add this replacement when you're ready."
            } else {
                self.trainingStatusMessage = "Covered. Try a couple more."
            }
            return
        }

        let wasAlreadyCaptured = self.trainingVariants.contains { $0.caseInsensitiveCompare(detected) == .orderedSame }
        let wasAlreadySaved = self.savedDictionaryCovers(detected)

        if wasAlreadyCaptured || wasAlreadySaved {
            self.lastTrainingOutputIsCovered = true
            self.consecutiveCoveredCaptures += 1
            self.trainingHasError = false
            if self.consecutiveCoveredCaptures >= CustomDictionaryTrainingMerge.readyCoveredCount {
                self.trainingStatusMessage = "Looks ready. Add this replacement when you're ready."
            } else if wasAlreadySaved {
                self.trainingStatusMessage = "Covered by your dictionary."
            } else {
                self.trainingStatusMessage = "Already captured. Try a couple more."
            }
            return
        }

        guard self.trainingVariants.count < CustomDictionaryTrainingMerge.maxSamples else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            self.trainingHasError = false
            self.trainingStatusMessage = "Max samples reached. Add it or clear one."
            return
        }

        self.trainingVariants.append(detected)
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingHasError = false
        if self.trainingSampleCount >= CustomDictionaryTrainingMerge.maxSamples || self.trainingVariants.count >= CustomDictionaryTrainingMerge.maxSamples {
            self.trainingStatusMessage = "Max samples reached. Add it or clear one."
        } else {
            self.trainingStatusMessage = "New pronunciation captured. Add replacement to cover it."
        }
    }

    private func addTrainedReplacement() async {
        guard !Task.isCancelled, !self.isTrainingRecording, !self.isTrainingProcessing,
              self.canAddTrainedReplacement || self.trainingAlreadyCorrectWithoutReplacement else { return }
        if self.trainingAlreadyCorrectWithoutReplacement {
            self.trainingHasError = true
            self.trainingStatusMessage = "FluidVoice already recognises this word. Nothing new was saved."
            return
        }
        self.isTrainingProcessing = true
        let saveID = UUID()
        self.trainingSaveID = saveID
        defer {
            if self.trainingSaveID == saveID {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
            }
        }
        let replacementText = self.normalizedTrainingReplacement
        let enrollments = self.trainingPronunciationEnrollments
        let savePronunciation = self.trainingProgress.pronunciationReady
        let pronunciationGeneration = DictionaryMatcherExperiment.generation
        let filtered = await VoiceTrainingAliasFilter.filter(self.trainingVariants, manuallyConfirmed: self.manualTrainingSpellings)
        guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
        DebugLogger.shared.info(
            "VOICE_TRAINING_ALIAS_FILTER accepted=\(filtered.accepted.count) rejected=\(filtered.rejected.count)",
            source: "CustomDictionary"
        )
        guard savePronunciation || !filtered.accepted.isEmpty else {
            self.trainingHasError = true
            self.trainingStatusMessage = filtered.rejectionMessage
            return
        }

        let originalEntries = SettingsStore.shared.customDictionaryEntries
        let updatedEntries = CustomDictionaryTrainingMerge.mergedEntries(
            current: originalEntries,
            replacement: replacementText,
            triggers: filtered.accepted,
            savePronunciation: savePronunciation
        )
        guard savePronunciation || updatedEntries != originalEntries else {
            self.trainingHasError = true
            self.trainingStatusMessage = "These spellings are already covered. Nothing new was saved."
            return
        }
        let entry = updatedEntries.first {
            $0.caseSensitive == false && $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        var savedPronunciation = false
        if savePronunciation, let entry, let modelKey = enrollments.first?.modelKey {
            do {
                try await PronunciationDictionaryStore.shared.upsert(
                    dictionaryEntryID: entry.id,
                    label: replacementText,
                    modelKey: modelKey,
                    enrollments: enrollments,
                    automaticMatchingEnabled: true,
                    canPersist: {
                        DictionaryMatcherExperiment.sharedFeaturesEnabled &&
                            DictionaryMatcherExperiment.generation == pronunciationGeneration &&
                            SettingsStore.shared.customDictionaryEntries == originalEntries
                    }
                )
                savedPronunciation = true
            } catch {
                guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
                self.trainingHasError = true
                self.trainingStatusMessage = SettingsStore.shared.customDictionaryEntries == originalEntries
                    ? "Couldn't save the voice profile. Try again."
                    : "Your dictionary changed while saving. Try again."
                DebugLogger.shared.error(
                    "Failed to save pronunciation profile: \(error.localizedDescription)",
                    source: "PronunciationMatching"
                )
                return
            }
        }
        guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
        // Profile persistence suspends this view. Never publish a snapshot over a newer
        // manual edit, import, or deletion; keep the recordings available for a retry.
        guard SettingsStore.shared.customDictionaryEntries == originalEntries else {
            self.trainingHasError = true
            self.trainingStatusMessage = "Your dictionary changed while saving. Try again."
            return
        }
        self.entries = updatedEntries
        self.saveEntries()
        if savedPronunciation, pronunciationGeneration == DictionaryMatcherExperiment.generation {
            self.asr.prepareSavedPronunciations()
        }
        self.wizardSavedWord = replacementText
        self.resetTraining()
        self.wizardStep = .saved
    }

    private func removeTrainingVariant(_ variant: String) {
        guard !self.isManualEntryBlocked else { return }
        self.trainingVariants.removeAll { $0 == variant }
        self.manualTrainingSpellings.remove(variant)
        self.refreshLastTrainingCoverage()
    }

    private func addManualTrainingSpelling(_ spelling: String) -> String? {
        guard !self.isManualEntryBlocked else { return "Pause learning before editing spellings." }
        guard self.trainingVariants.count < CustomDictionaryTrainingMerge.maxSamples else { return "Remove a spelling before adding another." }
        guard let normalized = CustomDictionaryTrainingMerge.normalizedTrigger(spelling) else { return "Enter the spelling FluidVoice gets wrong." }
        guard normalized.count <= 160 else { return "Use 160 characters or fewer." }
        guard normalized.caseInsensitiveCompare(self.normalizedTrainingReplacement) != .orderedSame else { return "That is already the correct spelling." }
        guard !self.trainingVariants.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else { return "That spelling is already in this list." }
        guard self.allExistingTriggers().duplicates([normalized], caseSensitive: false).isEmpty else { return "That spelling already belongs to a saved word." }
        self.trainingVariants.append(normalized)
        self.manualTrainingSpellings.insert(normalized)
        self.refreshLastTrainingCoverage()
        return nil
    }

    private func refreshLastTrainingCoverage() {
        guard !self.lastTrainingOutput.isEmpty else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            return
        }

        let matchesReplacement = self.lastTrainingOutput.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame
        let isStillCaptured = self.trainingVariants.contains {
            $0.caseInsensitiveCompare(self.lastTrainingOutput) == .orderedSame
        }

        if matchesReplacement || isStillCaptured || self.savedDictionaryCovers(self.lastTrainingOutput) {
            self.lastTrainingOutputIsCovered = true
        } else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
        }
    }

    private func startNewDictionaryWord() {
        self.resetTraining()
        self.wizardStep = .spelling
        self.newWordFocusRequest &+= 1
    }

    private func resetTraining(statusMessage: String = "Type the correct text.", keepingWord: Bool = false) {
        self.trainingRestart.cancel()
        self.trainingSaveID = nil
        self.isAutomaticTrainingEnabled = false
        DictionaryTrainingEndpointMonitor.shared.stop()
        if !keepingWord { self.trainingReplacement = "" }
        self.trainingVariants = []
        self.manualTrainingSpellings = []
        self.trainingPronunciationEnrollments = []
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingStatusMessage = statusMessage
        self.trainingHasError = false
        self.isTrainingActive = false
        self.isTrainingStarting = false
        self.isTrainingRecording = false
        self.trainingStopRequestedDuringStart = false
        self.isTrainingProcessing = false
    }

    private func handleTrainingReplacementChange(oldValue: String, newValue: String) {
        let oldKey = CustomDictionaryTrainingMerge.normalizedReplacement(oldValue).lowercased()
        let newKey = CustomDictionaryTrainingMerge.normalizedReplacement(newValue).lowercased()
        guard oldKey != newKey else { return }
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false

        if self.trainingSaveID != nil {
            self.trainingSaveID = nil
            self.isTrainingProcessing = false
        }

        self.trainingVariants = self.existingTrainingVariants(for: newValue)
        self.manualTrainingSpellings = []
        self.trainingPronunciationEnrollments = []
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.isTrainingActive = false
        if newKey.isEmpty {
            self.trainingStatusMessage = "Type the correct text."
        } else if self.trainingVariants.isEmpty {
            self.trainingStatusMessage = ""
        } else {
            self.trainingStatusMessage = "Loaded \(self.trainingVariants.count) saved \(self.trainingVariants.count == 1 ? "capture" : "captures")."
        }
        self.trainingHasError = false
    }

    private func existingTrainingVariants(for replacement: String) -> [String] {
        let replacementText = CustomDictionaryTrainingMerge.normalizedReplacement(replacement)
        guard !replacementText.isEmpty else { return [] }

        let triggers = self.entries
            .filter { $0.caseSensitive == false && $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame }
            .flatMap(\.triggers)

        return CustomDictionaryTrainingMerge.normalizedTriggers(
            from: triggers,
            intendedReplacement: replacementText
        )
    }

    private func savedDictionaryCovers(_ trigger: String) -> Bool {
        guard let triggerKey = CustomDictionaryTrainingMerge.normalizedTrigger(trigger),
              !self.normalizedTrainingReplacement.isEmpty
        else {
            return false
        }

        return self.entries.contains { entry in
            entry.replacement.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame &&
                entry.triggers.contains { savedTrigger in
                    guard let savedKey = CustomDictionaryTrainingMerge.normalizedTrigger(savedTrigger) else { return false }
                    return savedKey == triggerKey
                }
        }
    }

    private func showReplacementConfirmation(title: String, detail: String) {
        let confirmation = ReplacementConfirmation(title: title, detail: detail)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

        withAnimation(self.reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.78)) {
            self.replacementConfirmation = confirmation
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_650_000_000)
            guard self.replacementConfirmation?.id == confirmation.id else { return }
            withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.16)) {
                self.replacementConfirmation = nil
            }
        }
    }

    private func loadBoostTerms() {
        do {
            self.boostTerms = try ParakeetVocabularyStore.shared.loadUserBoostTerms()
            self.boostStatusMessage = "Loaded \(self.boostTerms.count) custom words."
            self.boostHasError = false
        } catch {
            self.boostTerms = []
            self.boostStatusMessage = "Couldn't load custom words: \(error.localizedDescription)"
            self.boostHasError = true
        }
    }

    private func saveBoostTerms() {
        do {
            try ParakeetVocabularyStore.shared.saveUserBoostTerms(self.boostTerms)
            self.boostStatusMessage = "Saved \(self.boostTerms.count) custom words."
            self.boostHasError = false
        } catch {
            self.boostStatusMessage = "Couldn't save custom words: \(error.localizedDescription)"
            self.boostHasError = true
        }
    }

    private func exportDictionary() {
        do {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = DictionaryTransferService.shared.suggestedFilename()

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let document = try DictionaryTransferService.shared.makeExportDocument()
            let data = try DictionaryTransferService.shared.encode(document)
            try data.write(to: url, options: .atomic)

            self.presentInfoAlert(
                title: "Dictionary Exported",
                message: "Saved \(document.replacements.count) replacement rules and \(document.customWords.count) custom words."
            )
        } catch {
            self.presentErrorAlert(title: "Dictionary Export Failed", message: error.localizedDescription)
        }
    }

    private func importDictionary() {
        do {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let data = try Data(contentsOf: url)
            let document = try DictionaryTransferService.shared.decode(data)
            guard let mode = self.confirmDictionaryImport(document) else { return }

            let summary = try DictionaryTransferService.shared.restore(document, mode: mode)
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.loadBoostTerms()

            self.presentInfoAlert(
                title: "Dictionary Imported",
                message: "Now using \(summary.replacementCount) replacement rules and \(summary.customWordCount) custom words."
            )
        } catch {
            self.presentErrorAlert(title: "Dictionary Import Failed", message: error.localizedDescription)
        }
    }

    private func confirmDictionaryImport(_ document: DictionaryTransferDocument) -> DictionaryTransferImportMode? {
        let confirm = NSAlert()
        confirm.messageText = "Import this dictionary?"
        confirm.informativeText = """
        Found \(document.replacements.count) replacement rules and \(document.customWords.count) custom words.

        Merge adds them to your current dictionary. Replace clears the current dictionary first.
        """
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: "Merge")
        confirm.addButton(withTitle: "Replace")
        confirm.addButton(withTitle: "Cancel")

        switch confirm.runModal() {
        case .alertFirstButtonReturn:
            return .merge
        case .alertSecondButtonReturn:
            return .replace
        default:
            return nil
        }
    }

    private func presentInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func presentErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.runModal()
    }

    private func deleteBoostTerm(at index: Int) {
        guard self.boostTerms.indices.contains(index) else { return }
        self.boostTerms.remove(at: index)
        if self.editingBoostTermIndex == index {
            self.dismissBoostTermEditor()
        } else if let editingIndex = self.editingBoostTermIndex, index < editingIndex {
            self.editingBoostTermIndex = editingIndex - 1
        }
        self.saveBoostTerms()
    }

    private func deleteEntry(_ entry: SettingsStore.CustomDictionaryEntry) {
        self.entries.removeAll { $0.id == entry.id }
        self.saveEntries()
        Task {
            try? await PronunciationDictionaryStore.shared.delete(dictionaryEntryID: entry.id)
        }
    }

    private func allExistingTriggers(excluding entryId: UUID? = nil) -> DictionaryTriggerIndex {
        DictionaryTriggerIndex(entries: self.entries, excluding: entryId)
    }

    private func existingBoostTerms(excludingIndex: Int? = nil) -> Set<String> {
        var terms: Set<String> = []
        for (index, term) in self.boostTerms.enumerated() where index != excludingIndex {
            terms.insert(term.text.lowercased())
        }
        return terms
    }
}

private extension CustomDictionaryView {
    var asr: ASRService {
        self.appServices.asr
    }

    func trainingInstruction(number: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.accent)
                .frame(width: 16, alignment: .center)

            Text(text)
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
        }
    }
}

/// Dictionary text fields on the shared field chrome: quiet grey, a neutral edge on focus.
private struct DictionaryInputChrome: ViewModifier {
    let minHeight: CGFloat

    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused(self.$isFocused)
            .dictionaryDictationInput(focused: self.isFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: self.minHeight)
            .fluidFieldChrome(isFocused: self.isFocused, padding: 0)
    }
}

private extension View {
    func dictionaryInputChrome(minHeight: CGFloat = 34) -> some View {
        self.modifier(DictionaryInputChrome(minHeight: minHeight))
    }

    func dismissTextFocusOnBackgroundTap() -> some View {
        self.background(DictionaryFocusDismissMonitor())
    }
}

private struct DictionaryFocusDismissMonitor: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        FocusDismissView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class FocusDismissView: NSView {
        private var eventMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            self.removeEventMonitor()
            guard self.window != nil else { return }

            self.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let contentView = self.window?.contentView
                let location = contentView?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                let hitView = contentView?.hitTest(location)
                if !self.isTextInput(hitView) {
                    self.window?.makeFirstResponder(nil)
                }
                return event
            }
        }

        deinit {
            self.removeEventMonitor()
        }

        private func isTextInput(_ view: NSView?) -> Bool {
            var candidate = view
            while let current = candidate {
                if current is NSTextField || current is NSTextView {
                    return true
                }
                candidate = current.superview
            }
            return false
        }

        private func removeEventMonitor() {
            guard let eventMonitor else { return }
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}

/// Starting or seeding a new draft resets every matching choice together with its text.
nonisolated struct DictionaryManualDraft: Equatable {
    var triggers = ""
    var replacement = ""
    var caseSensitive = false
}

/// An immutable matching snapshot: callers must choose a matching mode rather than compare encoded keys.
nonisolated struct DictionaryTriggerIndex {
    private var insensitive: Set<String> = []
    private var sensitive: [String: Set<String>] = [:]

    init(entries: [SettingsStore.CustomDictionaryEntry], excluding entryID: UUID? = nil) {
        for entry in entries where entry.id != entryID {
            for trigger in entry.triggers {
                let folded = SettingsStore.CustomDictionaryEntry.triggerKey(trigger, caseSensitive: false)
                if entry.caseSensitive {
                    self.sensitive[folded, default: []].insert(trigger)
                } else {
                    self.insensitive.insert(folded)
                }
            }
        }
    }

    func duplicates(_ triggers: [String], caseSensitive: Bool) -> [String] {
        triggers.filter { trigger in
            let folded = SettingsStore.CustomDictionaryEntry.triggerKey(trigger, caseSensitive: false)
            if self.insensitive.contains(folded) { return true }
            guard let variants = self.sensitive[folded] else { return false }
            return !caseSensitive || variants.contains(trigger)
        }
    }
}

enum CustomDictionaryManualEntry {
    static func normalizedTrigger(_ text: String) -> String? {
        let trigger = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trigger.isEmpty ? nil : trigger
    }

    static func normalizedTriggers(_ values: [String], caseSensitive: Bool = false) -> [String] {
        var seen: Set<String> = []
        var triggers: [String] = []
        triggers.reserveCapacity(values.count)

        for value in values {
            guard let trigger = self.normalizedTrigger(value) else { continue }
            let key = SettingsStore.CustomDictionaryEntry.triggerKey(trigger, caseSensitive: caseSensitive)
            guard seen.insert(key).inserted else { continue }
            triggers.append(trigger)
        }

        return triggers
    }

    static func normalizedDraftTriggers(_ text: String, caseSensitive: Bool = false) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.allSatisfy({ $0 == "," || $0.isWhitespace }) {
            return self.normalizedTriggers([trimmed], caseSensitive: caseSensitive)
        }

        return self.normalizedTriggers(trimmed.split(separator: ",").map(String.init), caseSensitive: caseSensitive)
    }

    /// A replacement that is entirely whitespace (e.g. a pasted newline or space)
    /// is a deliberate payload — keep it verbatim instead of trimming it to empty.
    static func sanitizedReplacement(_ text: String) -> String {
        SettingsStore.CustomDictionaryEntry.sanitizedReplacement(text)
    }

    /// Whitespace-only replacements render as invisible/blank text, so show
    /// them as symbols (⏎ ␣ ⇥) in previews and entry rows.
    static func replacementDisplayText(_ replacement: String) -> String {
        guard !replacement.isEmpty, replacement.allSatisfy(\.isWhitespace) else { return replacement }
        return replacement.map { character -> String in
            if character.isNewline {
                return "⏎"
            }
            if character == "\t" {
                return "⇥"
            }
            return "␣"
        }.joined()
    }
}

nonisolated enum DictionaryPronunciationRevisionPolicy {
    /// Pure UI snapshot: no file access, settings writes or background re-encoding.
    static func notice(
        profiles: [PronunciationDictionaryProfile],
        descriptor: ParakeetSpeechModelCatalog.Descriptor,
        entryIDs: Set<UUID>
    ) -> String? {
        guard descriptor.variant == .mini || descriptor.variant == .pico else { return nil }
        let current = Set(profiles.filter {
            ParakeetSpeechModelCatalog.sharesPronunciationFamily($0.modelKey, with: descriptor.pronunciationModelKey) && $0.isEligibleForMatching
        }.map(\.dictionaryEntryID))
        let outdated = profiles.filter {
            entryIDs.contains($0.dictionaryEntryID) && !current.contains($0.dictionaryEntryID)
                && ($0.modelKey == descriptor.modelID || $0.modelKey.hasPrefix(descriptor.modelID + ":sha256:"))
                && $0.modelKey != descriptor.pronunciationModelKey
        }
        let labels = Array(Set(outdated.map(\.label))).sorted()
        guard !labels.isEmpty else { return nil }
        let words = labels.prefix(3).joined(separator: ", ")
        let additional = labels.count > 3 ? " and \(labels.count - 3) more" : ""
        return "Pronunciation recordings for \(words)\(additional) need retraining for the updated \(descriptor.displayName). Your custom words and text corrections remain saved."
    }
}

enum PronunciationProfileEditPolicy {
    static func shouldDiscardProfile(previousReplacement: String, updatedReplacement: String) -> Bool {
        previousReplacement.caseInsensitiveCompare(updatedReplacement) != .orderedSame
    }
}

/// Spelling examples are useful even when voice enrollment is missing or incomplete.
struct DictionaryTrainingProgress {
    let spellingCount: Int
    let pronunciationCount: Int
    let pronunciationEnabled: Bool

    var spellingReady: Bool {
        self.spellingCount >= CustomDictionaryTrainingMerge.readyCoveredCount
    }

    var pronunciationReady: Bool {
        self.pronunciationEnabled && self.pronunciationCount >= CustomDictionaryTrainingMerge.readyCoveredCount
    }

    func spellingAlreadyCorrect(variants: [String], lastOutput: String, target: String) -> Bool {
        self.spellingReady && variants.isEmpty && !lastOutput.isEmpty
            && lastOutput.caseInsensitiveCompare(target) == .orderedSame
    }

    var pronunciationNotice: String? {
        guard self.pronunciationEnabled else { return nil }
        let count = min(self.pronunciationCount, CustomDictionaryTrainingMerge.readyCoveredCount)
        if self.spellingReady, !self.pronunciationReady {
            if self.spellingCount >= CustomDictionaryTrainingMerge.maxSamples {
                return "Spelling examples are ready. Pronunciation needs more voice examples. Save spelling corrections only, or redo recordings to try voice learning again."
            }
            return "Spelling examples are ready. Pronunciation has \(count) of 3 voice examples. Record more to finish voice learning, or save spelling corrections only."
        }
        return "Pronunciation: \(count) of 3 voice examples"
    }
}

enum CustomDictionaryTrainingMerge {
    static let recommendedSamples = 5
    static let maxSamples = 20
    static let readyCoveredCount = 3

    private static let edgePunctuation = CharacterSet(charactersIn: ".,!?;:\"'“”‘’")

    /// Conservative length guard, not a sentence classifier. ASR may split a single name into several words.
    static func isOversizedResponse(_ transcript: String, intendedReplacement: String) -> Bool {
        let targetCount = intendedReplacement.split(whereSeparator: { $0.isWhitespace }).count
        let heardCount = transcript.split(whereSeparator: { $0.isWhitespace }).count
        return heardCount > max(5, targetCount + 3)
    }

    static func normalizedReplacement(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedTrigger(_ value: String) -> String? {
        let edgeCharacters = CharacterSet.whitespacesAndNewlines.union(self.edgePunctuation)
        let trimmed = value.trimmingCharacters(in: edgeCharacters).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedTriggers(from values: [String], intendedReplacement: String) -> [String] {
        let replacement = self.normalizedReplacement(intendedReplacement)
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(values.count)

        for value in values {
            let visibleTrigger = value.trimmingCharacters(
                in: CharacterSet.whitespacesAndNewlines.union(self.edgePunctuation)
            )
            guard visibleTrigger != replacement,
                  let trigger = self.normalizedTrigger(value),
                  !seen.contains(trigger)
            else {
                continue
            }
            seen.insert(trigger)
            result.append(trigger)
            if result.count >= self.maxSamples {
                break
            }
        }

        return result
    }

    static func mergedEntries(
        current entries: [SettingsStore.CustomDictionaryEntry],
        replacement: String,
        triggers: [String],
        savePronunciation: Bool = false
    ) -> [SettingsStore.CustomDictionaryEntry] {
        let replacementText = self.normalizedReplacement(replacement)
        var incomingTriggers = self.normalizedTriggers(from: triggers, intendedReplacement: replacementText)
        guard !replacementText.isEmpty else { return entries }
        // Automatic training must not broaden a manually case-sensitive spelling.
        incomingTriggers.removeAll { trigger in
            entries.contains { entry in
                entry.caseSensitive && entry.triggers.contains { $0.caseInsensitiveCompare(trigger) == .orderedSame }
            }
        }
        // Retraining pronunciation must not change existing text correction rules.
        if incomingTriggers.isEmpty, savePronunciation,
           entries.contains(where: { $0.caseSensitive == false && $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame })
        {
            return entries
        }
        // A spelling-only rule anchors the pronunciation profile without inventing a misheard alias.
        if incomingTriggers.isEmpty, savePronunciation {
            guard !entries.contains(where: { entry in
                entry.caseSensitive && (
                    entry.replacement.caseInsensitiveCompare(replacementText) == .orderedSame ||
                        entry.triggers.contains { $0.caseInsensitiveCompare(replacementText) == .orderedSame }
                )
            }) else { return entries }
            incomingTriggers = [replacementText.lowercased()]
        }
        guard !incomingTriggers.isEmpty else { return entries }

        let matchingIndex = entries.firstIndex {
            $0.caseSensitive == false && $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        let replacementID = matchingIndex.map { entries[$0].id }
        let matchingEntries = entries.filter {
            $0.caseSensitive == false && $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        let existingTriggers = matchingEntries.flatMap(\.triggers)
        var combinedTriggers = self.normalizedTriggers(
            from: existingTriggers + incomingTriggers,
            intendedReplacement: replacementText
        )
        if combinedTriggers.isEmpty, savePronunciation {
            combinedTriggers = [replacementText.lowercased()]
        }
        let triggerKeys = Set(combinedTriggers)

        let mergedEntry = replacementID.map {
            SettingsStore.CustomDictionaryEntry(
                id: $0,
                triggers: combinedTriggers,
                replacement: replacementText
            )
        } ?? SettingsStore.CustomDictionaryEntry(
            triggers: combinedTriggers,
            replacement: replacementText
        )

        var didInsertMergedEntry = false
        var updatedEntries: [SettingsStore.CustomDictionaryEntry] = []
        updatedEntries.reserveCapacity(entries.count + (matchingIndex == nil ? 1 : 0))

        for entry in entries {
            if !entry.caseSensitive, entry.replacement.caseInsensitiveCompare(replacementText) == .orderedSame {
                if !didInsertMergedEntry {
                    updatedEntries.append(mergedEntry)
                    didInsertMergedEntry = true
                }
                continue
            }

            let remainingTriggers = entry.triggers.filter { trigger in
                guard let key = self.normalizedTrigger(trigger) else { return false }
                return entry.caseSensitive || !triggerKeys.contains(key)
            }
            guard !remainingTriggers.isEmpty else { continue }
            updatedEntries.append(
                SettingsStore.CustomDictionaryEntry(
                    id: entry.id,
                    triggers: remainingTriggers,
                    replacement: entry.replacement,
                    caseSensitive: entry.caseSensitive
                )
            )
        }

        if !didInsertMergedEntry {
            updatedEntries.insert(mergedEntry, at: 0)
        }

        return updatedEntries
    }
}

private struct ReplacementConfirmation: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let detail: String
}

private struct ReplacementConfirmationToast: View {
    let confirmation: ReplacementConfirmation

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: self.theme.metrics.spacing.sm) {
            ZStack {
                Circle()
                    .fill(self.theme.look.quietFill)
                    .frame(width: 58, height: 58)

                Circle()
                    .stroke(self.theme.look.edge, lineWidth: 1)
                    .frame(width: 58, height: 58)

                Image(systemName: "checkmark")
                    .font(.fluidSystem(size: 25, weight: .bold))
                    .foregroundStyle(self.theme.look.text)
            }

            VStack(spacing: 3) {
                Text(self.confirmation.title)
                    .fluidText(.groupTitle)
                    .foregroundStyle(self.theme.look.text)
                Text(self.confirmation.detail)
                    .fluidText(.label)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(minWidth: 220)
        .padding(.horizontal, self.theme.metrics.spacing.xl)
        .padding(.vertical, self.theme.metrics.spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.lg, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.lg, style: .continuous)
                        .stroke(self.theme.look.edge, lineWidth: 1)
                )
                .shadow(
                    color: Color.black.opacity(0.16),
                    radius: 18,
                    x: 0,
                    y: 8
                )
        )
        .accessibilityElement(children: .combine)
    }
}

private enum BoostStrengthPreset: String, CaseIterable, Identifiable {
    case mild = "Mild"
    case balanced = "Balanced"
    case strong = "Strong"

    var id: String {
        self.rawValue
    }

    var weight: Float {
        switch self {
        case .mild: return 5.0
        case .balanced: return 10.0
        case .strong: return 13.0
        }
    }

    var hint: String {
        switch self {
        case .mild: return "Very light nudge with minimal impact."
        case .balanced: return "Best default for most names and product terms."
        case .strong: return "Use when this word should win more often in noisy audio."
        }
    }

    static func nearest(for weight: Float) -> Self {
        if weight < 8.5 { return .mild }
        if weight > 11.5 { return .strong }
        return .balanced
    }
}

// MARK: - Boost Term Row

struct BoostTermRow: View {
    let term: ParakeetVocabularyStore.VocabularyConfig.Term
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Text(self.term.text)
                .fluidText(.body).fontWeight(.semibold)

            Spacer()

            if let weight = self.term.weight {
                let strength = BoostStrengthPreset.nearest(for: weight)
                FluidChip(text: strength.rawValue)
            }

            HStack(spacing: 2) {
                Button {
                    self.onEdit()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .fluidAction(size: .icon, quiet: true)
                .help("Configure \(self.term.text)")

                Button(role: .destructive) {
                    self.onDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .fluidAction(size: .icon, quiet: true)
                .help("Delete \(self.term.text)")
            }
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.look.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.look.edge, lineWidth: 1)
                )
        )
    }
}

// MARK: - Dictionary Entry Row

private struct PunctuationDictionaryRuleRow: View {
    let rule: SettingsStore.PunctuationDictionaryRule
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.sm) {
            Text(self.rule.aliases.joined(separator: ", "))
                .fluidText(.label).fontWeight(.semibold)
                .foregroundStyle(self.theme.look.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .fluidText(.label)
                .foregroundStyle(self.theme.look.tertiaryText)

            Text(self.rule.symbol)
                .fluidText(.body).fontWeight(.semibold)
                .foregroundStyle(self.theme.look.text)
                .frame(width: 60, alignment: .leading)
                .lineLimit(1)

            HStack(spacing: 2) {
                Button {
                    self.onEdit()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .fluidAction(size: .icon)
                .help("Edit punctuation rule")

                Button(role: .destructive) {
                    self.onDelete()
                } label: {
                    Image(systemName: "trash")
                }
                .fluidAction(.destructive, size: .icon)
                .help("Delete punctuation rule")
            }
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(self.theme.look.sheet)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(self.theme.look.edge.opacity(0.28), lineWidth: 1)
                )
        )
    }
}

// MARK: - Add Entry Sheet

private struct DictionaryReplacementPreview: View {
    @Environment(\.theme) private var theme

    let triggers: [String]
    let replacement: String
    let duplicateTriggers: [String]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow(alignment: .firstTextBaseline) {
                Text("Misheard")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear
                    .gridCellUnsizedAxes([.horizontal, .vertical])
                    .accessibilityHidden(true)
                Text("Corrected")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fluidText(.label)
            .foregroundStyle(self.theme.look.secondaryText)

            GridRow(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(self.triggers, id: \.self) { trigger in
                        Text(trigger)
                            .fluidText(.body)
                            .foregroundStyle(
                                self.duplicateTriggers.contains(trigger)
                                    ? self.theme.palette.warning : self.theme.look.text
                            )
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "arrow.right")
                    .fluidText(.body)
                    .foregroundStyle(self.theme.look.secondaryText)
                    .accessibilityHidden(true)

                Text(CustomDictionaryManualEntry.replacementDisplayText(
                    CustomDictionaryManualEntry.sanitizedReplacement(self.replacement)
                ))
                .fluidText(.rowTitle)
                .foregroundStyle(self.theme.look.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(self.theme.look.text.opacity(0.035))
        )
    }
}

// MARK: - Edit Entry Sheet

struct EditDictionaryEntrySheet: View {
    @Environment(\.fluidPopupClose) private var dismiss
    @Environment(\.theme) private var theme

    let existingTriggers: DictionaryTriggerIndex
    let isCaptureBusy: Bool
    let onSave: (SettingsStore.CustomDictionaryEntry) -> Void

    /// The last saved version. "Save and test" updates it while the pop-up stays open.
    @State private var savedEntry: SettingsStore.CustomDictionaryEntry
    @State private var triggersText: String
    @State private var replacement: String
    @State private var caseSensitive: Bool
    @State private var isTestingWord = false
    @State private var isTestBusy = false

    init(
        entry: SettingsStore.CustomDictionaryEntry,
        existingTriggers: DictionaryTriggerIndex,
        isCaptureBusy: Bool,
        onSave: @escaping (SettingsStore.CustomDictionaryEntry) -> Void
    ) {
        self.existingTriggers = existingTriggers
        self.isCaptureBusy = isCaptureBusy
        self.onSave = onSave
        self._savedEntry = State(initialValue: entry)
        self._triggersText = State(initialValue: entry.triggers.joined(separator: "\n"))
        self._replacement = State(initialValue: entry.replacement)
        self._caseSensitive = State(initialValue: entry.caseSensitive)
    }

    private var duplicateTriggers: [String] {
        self.existingTriggers.duplicates(self.parseTriggers(), caseSensitive: self.caseSensitive)
    }

    private var canSave: Bool {
        !self.parseTriggers().isEmpty &&
            !CustomDictionaryManualEntry.sanitizedReplacement(self.replacement).isEmpty &&
            self.duplicateTriggers.isEmpty
    }

    private var hasUnsavedChanges: Bool {
        self.parseTriggers() != self.savedEntry.triggers ||
            CustomDictionaryManualEntry.sanitizedReplacement(self.replacement) != self.savedEntry.replacement ||
            self.caseSensitive != self.savedEntry.caseSensitive
    }

    private var testButtonTitle: String {
        if self.hasUnsavedChanges { return "Save and test" }
        return self.isTestingWord ? "Hide test" : "Test word"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                Text("Edit word")
                    .fluidText(.sheetTitle)
                    .foregroundStyle(self.theme.look.text)
                Spacer()
                FluidCloseButton { self.dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            FluidHairline()

            ScrollViewReader { scroll in
                FluidScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // Triggers input
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Misheard as")
                                .fluidText(.rowTitle)
                                .foregroundStyle(self.theme.look.text)
                            Text("Add one version per line. Commas can be saved too.")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                            TextEditor(text: self.$triggersText)
                                .fluidSmallScrollbars()
                                .fluidText(.body)
                                .frame(minHeight: 54, maxHeight: 76)
                                .scrollContentBackground(.hidden)
                                .dictionaryInputChrome(minHeight: 54)

                            // Duplicate warning
                            if !self.duplicateTriggers.isEmpty {
                                FluidWarningLabel("Already used by another word: \(self.duplicateTriggers.joined(separator: ", "))")
                            }
                        }
                        .disabled(self.isTestBusy)

                        DictionaryCaseMatchingToggle(isOn: self.$caseSensitive)
                            .disabled(self.isTestBusy)

                        // Replacement input
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Correct spelling")
                                .fluidText(.rowTitle)
                                .foregroundStyle(self.theme.look.text)
                            Text("This is what will appear in the final transcription.")
                                .fluidText(.label)
                                .foregroundStyle(self.theme.look.secondaryText)
                            TextField("FluidVoice", text: self.$replacement)
                                .dictionaryInputChrome()
                                .onSubmit { self.saveIfValid() }
                        }
                        .disabled(self.isTestBusy)

                        if !self.parseTriggers().isEmpty && !self.replacement.isEmpty {
                            DictionaryReplacementPreview(
                                triggers: self.parseTriggers(),
                                replacement: self.replacement,
                                duplicateTriggers: self.duplicateTriggers
                            )
                        }

                        if self.isTestingWord {
                            FluidHairline()
                            DictionaryWordPlayground(
                                word: self.savedEntry.replacement,
                                onPracticeMore: nil,
                                busy: self.$isTestBusy
                            )
                            // Any saved change starts a fresh test, not only a new spelling.
                            .id(self.savedEntry)
                            .id("dictionary-word-test")
                            if self.hasUnsavedChanges {
                                Text("This tests the saved version. Choose Save and test to try your changes.")
                                    .fluidText(.label)
                                    .foregroundStyle(self.theme.look.secondaryText)
                            }
                        }
                    }
                    .padding(2)
                }
                .task(id: self.isTestingWord) {
                    guard self.isTestingWord else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    scroll.scrollTo("dictionary-word-test", anchor: .bottom)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity)

            FluidHairline()
            // Save button
            HStack {
                Button(self.testButtonTitle) {
                    if self.hasUnsavedChanges {
                        self.save()
                        self.isTestingWord = true
                    } else {
                        self.isTestingWord.toggle()
                    }
                }
                .fluidAction()
                .disabled((self.hasUnsavedChanges && !self.canSave) || self.isCaptureBusy || self.isTestBusy)
                .help("Try this word with your dictation shortcut.")
                Spacer()
                Button("Save Changes") { self.saveIfValid() }
                    .fluidAction(.primary)
                    .disabled(!self.canSave || self.isTestBusy)
                    .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(20)
        .frame(width: 480)
        .frame(minHeight: 0, idealHeight: self.isTestingWord ? 680 : 500, maxHeight: .infinity)
        .dismissTextFocusOnBackgroundTap()
        .fluidPopupDismissDisabled(self.isTestBusy)
    }

    private func parseTriggers() -> [String] {
        CustomDictionaryManualEntry.normalizedTriggers(
            self.triggersText.components(separatedBy: .newlines), caseSensitive: self.caseSensitive
        )
    }

    private func saveIfValid() {
        guard self.canSave, !self.isTestBusy else { return }
        self.save()
        self.dismiss()
    }

    private func save() {
        let updatedEntry = SettingsStore.CustomDictionaryEntry(
            id: self.savedEntry.id,
            triggers: self.parseTriggers(),
            replacement: CustomDictionaryManualEntry.sanitizedReplacement(self.replacement),
            caseSensitive: self.caseSensitive
        )
        self.savedEntry = updatedEntry
        self.onSave(updatedEntry)
    }
}

private struct DictionaryCaseMatchingToggle: View {
    @Environment(\.theme) private var theme
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text("Match case")
                .fluidText(.body)
                .fontWeight(.semibold)
                .foregroundStyle(self.theme.look.text)
            Spacer()
            Toggle("Match case", isOn: self.$isOn)
                .labelsHidden()
                .fluidSwitch()
                .help("Only replace text with the same capitalization as the trigger. For example, AM will not match am.")
        }
    }
}
