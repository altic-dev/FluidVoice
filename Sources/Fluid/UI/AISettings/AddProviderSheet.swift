import SwiftUI

struct AddProviderSheet<Logo: View>: View {
    @Environment(\.theme) private var theme
    @ObservedObject var viewModel: AIEnhancementSettingsViewModel
    /// Set when this is a subpage of a pop-up rather than a pop-up of its own.
    var backTitle: String?
    let close: () -> Void
    @ViewBuilder let logo: (String, String) -> Logo
    @State private var draft = ProviderSetupDraft()
    @State private var isEditing = false
    @State private var saveFailed = false
    @State private var modelFetchTask: Task<Void, Never>?
    @State private var modelFetchID: UUID?
    @State private var modelFetchError: String?
    @State private var showingManualModel = false
    @FocusState private var focusedField: String?

    private var providers: [AIEnhancementSettingsViewModel.ProviderItemData] {
        let added = Set(self.viewModel.cachedAddedProviderItems.map(\.id))
        return self.viewModel.cachedProviderItems.filter {
            $0.isBuiltIn && $0.id != PrivateAIProviderFeature.shared.providerID && !added.contains($0.id)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack {
                if self.isEditing {
                    FluidSubpageHeader(title: self.draft.name, backTitle: "all providers") {
                        self.cancelModelFetch()
                        self.isEditing = false
                        self.saveFailed = false
                        self.showingManualModel = false
                    }
                } else if let backTitle {
                    FluidSubpageHeader(title: "Add Provider", backTitle: backTitle, back: self.close)
                } else {
                    Text("Add Provider")
                        .fluidText(.detailTitle)
                        .foregroundStyle(self.theme.look.text)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer()
                if self.backTitle == nil {
                    Button("Cancel", action: self.close)
                        .keyboardShortcut(self.isEditing ? nil : .cancelAction)
                        .fluidAction()
                }
            }

            if self.isEditing {
                self.form
            } else {
                self.providerCatalog
            }
        }
        .padding(self.theme.metrics.spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: self.draft.connectionIdentity) { _, _ in
            self.cancelModelFetch()
            self.modelFetchError = nil
        }
        .onDisappear { self.cancelModelFetch() }
    }

    private var providerCatalog: some View {
        let spacing = self.theme.metrics.spacing.md
        return FluidScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: spacing) {
                ForEach(self.providers) { provider in
                    self.providerChoice(
                        provider.name,
                        detail: ["ollama", "lmstudio"].contains(provider.id) ? "Local connection" : "API key",
                        makeDraft: {
                            ProviderSetupDraft(
                                providerID: provider.id,
                                name: provider.name,
                                baseURL: ModelRepository.shared.defaultBaseURL(for: provider.id)
                            )
                        }
                    ) {
                        self.logo(provider.id, provider.name)
                    }
                }
                self.providerChoice(
                    "Custom Provider",
                    detail: "Your service or server",
                    makeDraft: { ProviderSetupDraft(name: "Custom Provider") }
                ) {
                    FluidGlyphTile(systemImage: "server.rack", size: 38)
                }
            }
        }
    }

    private func providerChoice<Icon: View>(
        _ name: String,
        detail: String,
        makeDraft: @escaping () -> ProviderSetupDraft,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            self.draft = makeDraft()
            self.isEditing = true
        } label: {
            HStack(spacing: self.theme.metrics.spacing.md) {
                icon().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                    Text(name).fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
                    Text(detail).fluidText(.label).foregroundStyle(self.theme.look.secondaryText)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .foregroundStyle(self.theme.look.tertiaryText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fluidCardButton()
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            FluidScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    FluidSettingsGroup(title: "Connection details") {
                        if self.draft.providerID.isEmpty {
                            self.field("Name") { TextField("Custom Provider", text: self.$draft.name) }
                            self.field("Server URL") { TextField("https://your-server.com/v1", text: self.$draft.baseURL) }
                        }
                        self.field(self.draft.requiresAPIKey ? "API key" : "API key · Optional") {
                            SecureField("Enter API key", text: self.$draft.apiKey)
                        }
                        if let website = ModelRepository.shared.providerWebsiteURL(for: self.draft.providerID),
                           let url = URL(string: website.url)
                        {
                            FluidSettingsBlock {
                                Link(destination: url) { Label(website.label, systemImage: "arrow.up.right") }
                                    .fluidAction()
                            }
                        }
                    }
                    self.modelSection
                }
            }
            if self.saveFailed {
                Label("Couldn’t save this provider. Check Keychain access and try again.", systemImage: "exclamationmark.triangle")
                    .fluidText(.label).foregroundStyle(self.theme.look.text)
            }
            Spacer()
            HStack {
                Spacer()
                Button("Add Provider") {
                    if self.viewModel.addProvider(self.draft) { self.close() } else { self.saveFailed = true }
                }
                .keyboardShortcut(.defaultAction)
                .fluidAction(.primary)
                .disabled(self.modelFetchID != nil || !self.draft.isValid || self.viewModel.isTestingConnection || self.viewModel.isFetchingModels)
            }
        }
    }

    private var modelSection: some View {
        FluidSettingsGroup(title: "Model") {
            FluidSettingsBlock {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                    HStack(spacing: self.theme.metrics.spacing.sm) {
                        SearchableModelPicker(
                            models: self.draft.fetchedModels,
                            selectedModel: Binding(
                                get: { self.draft.model },
                                set: { self.draft.selectFetchedModel($0) }
                            ),
                            selectionEnabled: !self.draft.fetchedModels.isEmpty,
                            controlWidth: 430,
                            controlHeight: AISettingsLayout.providerRowControlHeight
                        )
                        Button(action: self.fetchModels) {
                            Group {
                                if self.modelFetchID != nil {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                        }
                        .fluidAction(size: .icon, quiet: true)
                        .disabled(!self.draft.isValid || self.modelFetchID != nil)
                        .help("Load models from this provider")
                        .accessibilityLabel("Load models")
                        Button { self.showingManualModel.toggle() } label: {
                            Image(systemName: "plus")
                        }
                        .fluidAction(size: .icon, quiet: true)
                        .help("Enter a model ID manually")
                        .accessibilityLabel("Enter model ID manually")
                    }
                    if self.draft.requiresAPIKey && self.draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Enter your API key to load models.")
                            .fluidText(.label).foregroundStyle(self.theme.look.secondaryText)
                    }
                    if let error = self.modelFetchError {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .fluidText(.label).foregroundStyle(self.theme.look.text)
                            .textSelection(.enabled)
                    }
                }
            }
            if self.showingManualModel {
                self.field("Model ID") { TextField("Enter a model ID", text: self.$draft.model) }
            }
        }
    }

    private func cancelModelFetch() {
        self.modelFetchTask?.cancel()
        self.modelFetchTask = nil
        self.modelFetchID = nil
    }

    private func fetchModels() {
        guard self.draft.isValid, self.modelFetchID == nil else { return }
        let snapshot = self.draft
        let requestID = UUID()
        self.modelFetchID = requestID
        self.modelFetchError = nil
        self.modelFetchTask = Task { @MainActor in
            defer {
                if self.modelFetchID == requestID {
                    self.modelFetchID = nil
                    self.modelFetchTask = nil
                }
            }
            do {
                let models = try await ModelRepository.shared.fetchModels(
                    for: snapshot.providerID,
                    baseURL: snapshot.trimmedBaseURL,
                    apiKey: snapshot.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                )
                guard !Task.isCancelled, self.modelFetchID == requestID,
                      self.draft.connectionIdentity == snapshot.connectionIdentity else { return }
                self.draft.applyFetchedModels(models, for: snapshot.connectionIdentity)
                if models.isEmpty { self.modelFetchError = "No models returned. Load a model on your server and retry, or enter its ID with +." }
            } catch {
                guard !Task.isCancelled, self.modelFetchID == requestID,
                      self.draft.connectionIdentity == snapshot.connectionIdentity else { return }
                self.modelFetchError = error.localizedDescription
            }
        }
    }

    private func field<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        let field = control()
        return FluidSettingsBlock {
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                Text(title).fluidText(.rowTitle).foregroundStyle(self.theme.look.text)
                field
                    .textFieldStyle(.plain)
                    .focused(self.$focusedField, equals: title)
                    .fluidFieldChrome(isFocused: self.focusedField == title)
                    .accessibilityLabel(title)
            }
        }
    }
}
