import Foundation

/// Typed API for low-volume analytics.
final class AnalyticsService {
    static let shared = AnalyticsService()

    private let core = AnalyticsCore()
    private let daily = AnalyticsCore(identity: .daily, session: URLSession(configuration: .ephemeral))

    private init() {}

    func bootstrap() {
        self.bootstrap(.daily)
        self.bootstrap(.detailed)
    }

    private func bootstrap(_ report: AnalyticsReport) {
        let core = report == .daily ? self.daily : self.core
        let context = report.store.installID.map { Self.context(installID: $0) }
        Task.detached(priority: .background) {
            await core.bootstrap(context: context)
        }
    }

    func setEnabled(_ enabled: Bool, for report: AnalyticsReport) {
        report.store.setEnabled(enabled)
        self.bootstrap(report)
    }

    func recordAppActivity() {
        guard let id = AnalyticsIdentityStore.daily.installID else { return }
        let context = Self.context(installID: id)
        Task.detached(priority: .background) { [daily] in
            await daily.recordActivity(context: context)
        }
    }

    /// Counts accepted usage and attempted AI requests.
    func recordUsage(
        mode: AnalyticsUsageMode,
        transcriptionModel: AnalyticsModelDescriptor? = nil,
        aiModel: AnalyticsModelDescriptor? = nil
    ) {
        self.recordAppActivity()
        self.submit { core, context in
            await core.recordUsage(
                mode: mode,
                transcriptionModel: transcriptionModel,
                aiModel: aiModel,
                context: context
            )
        }
    }

    func recordModelUsage(
        role: AnalyticsModelRole,
        mode: AnalyticsUsageMode,
        descriptor: AnalyticsModelDescriptor
    ) {
        self.recordAppActivity()
        self.submit { core, context in
            await core.recordModelUsage(role: role, mode: mode, descriptor: descriptor, context: context)
        }
    }

    func recordReview(_ event: AnalyticsReviewEvent) {
        self.submit { core, context in
            await core.recordReview(event, context: context)
        }
    }

    /// Beta builds aggregate Fluid Intelligence throughput locally and emit one summary per day.
    func recordBetaDictationPerformance(
        fluidModel: AnalyticsFluidIntelligenceModel?,
        tokensPerSecond: Double?
    ) {
        self.submit { core, context in
            await core.recordBetaDictationPerformance(
                fluidModel: fluidModel,
                tokensPerSecond: tokensPerSecond,
                context: context
            )
        }
    }

    func recordInsertionLatency(
        path: AnalyticsInsertionPath,
        outcome: AnalyticsInsertionOutcome,
        requestMilliseconds: Int,
        readyMilliseconds: Int?,
        toggleStopMilliseconds: Int?
    ) {
        self.submit { core, context in
            await core.recordInsertionLatency(
                path: path,
                outcome: outcome,
                requestMilliseconds: requestMilliseconds,
                readyMilliseconds: readyMilliseconds,
                toggleStopMilliseconds: toggleStopMilliseconds,
                context: context
            )
        }
    }

    func recordOnboardingStarted(origin: AnalyticsOnboardingOrigin) {
        self.recordAppActivity()
        self.submit { core, context in
            await core.recordOnboardingStarted(origin: origin, context: context)
        }
    }

    func recordOnboardingStepViewed(_ step: AnalyticsOnboardingStep, origin: AnalyticsOnboardingOrigin) {
        self.submit { core, context in
            await core.recordOnboardingStepViewed(step, origin: origin, context: context)
        }
    }

    func recordOnboardingStepCompleted(
        _ step: AnalyticsOnboardingStep,
        outcome: AnalyticsOnboardingOutcome,
        origin: AnalyticsOnboardingOrigin,
        completesFlow: Bool = false
    ) {
        self.submit { core, context in
            await core.recordOnboardingStepCompleted(
                step,
                outcome: outcome,
                origin: origin,
                completesFlow: completesFlow,
                context: context
            )
        }
    }

    func recordOnboardingTryoutAttemptStarted(startMethod: AnalyticsOnboardingTryoutStartMethod) {
        let origin = SettingsStore.shared.analyticsOnboardingOrigin
        self.submit { core, context in
            await core.recordOnboardingTryoutAttemptStarted(
                startMethod: startMethod,
                origin: origin,
                context: context
            )
        }
    }

    func recordOnboardingTryoutAttemptResult(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage? = nil
    ) {
        let origin = SettingsStore.shared.analyticsOnboardingOrigin
        self.submit { core, context in
            await core.recordOnboardingTryoutAttemptResult(
                outcome: outcome,
                failureStage: failureStage,
                origin: origin,
                context: context
            )
        }
    }

    func finishOnboardingTryout(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage? = nil
    ) {
        let origin = SettingsStore.shared.analyticsOnboardingOrigin
        self.submit { core, context in
            await core.finishOnboardingTryout(
                outcome: outcome,
                failureStage: failureStage,
                origin: origin,
                context: context
            )
        }
    }

    /// Skips the tryout and completes its step together, because separate events can be saved in either order.
    func skipOnboardingTryout(origin: AnalyticsOnboardingOrigin, completesFlow: Bool) {
        self.submit { core, context in
            await core.skipOnboardingTryout(origin: origin, completesFlow: completesFlow, context: context)
        }
    }

    func recordModelDownloadStarted(
        id: UUID,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource
    ) {
        self.recordAppActivity()
        self.submit { core, context in
            await core.recordModelDownloadStarted(
                id: id.uuidString.lowercased(),
                descriptor: descriptor,
                source: source,
                context: context
            )
        }
    }

    func recordModelDownloadFinished(
        id: UUID,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource,
        outcome: AnalyticsModelDownloadOutcome,
        duration: TimeInterval?
    ) {
        self.submit { core, context in
            await core.recordModelDownloadFinished(
                id: id.uuidString.lowercased(),
                descriptor: descriptor,
                source: source,
                outcome: outcome,
                duration: duration,
                context: context
            )
        }
    }

    private func submit(
        _ operation: @escaping @Sendable (AnalyticsCore, AnalyticsContext) async -> Void
    ) {
        guard let id = AnalyticsIdentityStore.shared.installID else { return }
        let context = Self.context(installID: id)
        Task.detached(priority: .background) { [core] in
            await operation(core, context)
        }
    }

    private static func context(installID: String) -> AnalyticsContext {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        return AnalyticsContext(
            config: AnalyticsConfig.fromBundle(),
            distinctID: installID,
            appVersion: version,
            collectsBetaPerformance: AnalyticsBuildPolicy
                .automaticallyCollectsDictationPerformance(appVersion: version)
        )
    }
}

nonisolated struct AnalyticsContext {
    let config: AnalyticsConfig
    let distinctID: String
    let appVersion: String
    let collectsBetaPerformance: Bool
}

actor AnalyticsCore {
    private var context: AnalyticsContext?
    private let identity: AnalyticsIdentityStore
    private let storageURL: URL?
    private let session: URLSession
    private var database: AnalyticsDatabase?
    private var flushTask: Task<Void, Never>?
    private var activeUploadTask: Task<Int, Error>?
    private var isFlushing = false

    private let batchSize = 50

    init(identity: AnalyticsIdentityStore = .shared, storageURL: URL? = nil, session: URLSession = .shared) {
        self.session = session
        self.identity = identity
        self.storageURL = storageURL
    }

    func bootstrap(context: AnalyticsContext?) async {
        guard self.apply(context), let context else { return }
        do {
            let database = try self.database(for: context)
            if self.identity.report == .detailed {
                try database.finalizeDays(before: Date())
                try database.recoverInterruptedModelDownloads(at: Date())
                self.startFlushLoopIfNeeded()
            }
            await self.flushIfNeeded()
        } catch {
            self.stopFlushLoop()
        }
    }

    /// No second polling timer. Retry pending days on launch or the next activity.
    func recordActivity(context: AnalyticsContext) async {
        guard self.identity.report == .daily, self.apply(context) else { return }
        do {
            let database = try self.database(for: context)
            try database.recordActivity(at: Date())
            await self.flushIfNeeded()
        } catch {
            return
        }
    }

    func recordUsage(
        mode: AnalyticsUsageMode,
        transcriptionModel: AnalyticsModelDescriptor?,
        aiModel: AnalyticsModelDescriptor?,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordUsage(
                mode: mode,
                transcriptionModel: transcriptionModel,
                aiModel: aiModel,
                at: date
            )
        }
    }

    func recordModelUsage(
        role: AnalyticsModelRole,
        mode: AnalyticsUsageMode,
        descriptor: AnalyticsModelDescriptor,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordModelUsage(role: role, mode: mode, descriptor: descriptor, at: date)
        }
    }

    func recordReview(_ event: AnalyticsReviewEvent, context: AnalyticsContext) async {
        await self.write(context: context) { database, date in
            try database.recordReview(event, at: date)
        }
    }

    func recordBetaDictationPerformance(
        fluidModel: AnalyticsFluidIntelligenceModel?,
        tokensPerSecond: Double?,
        context: AnalyticsContext
    ) async {
        guard context.collectsBetaPerformance else { return }
        await self.write(context: context) { database, date in
            try database.recordDictationPerformance(
                fluidModel: fluidModel,
                tokensPerSecond: tokensPerSecond,
                measuredAppVersion: context.appVersion,
                at: date
            )
        }
    }

    func recordInsertionLatency(
        path: AnalyticsInsertionPath,
        outcome: AnalyticsInsertionOutcome,
        requestMilliseconds: Int,
        readyMilliseconds: Int?,
        toggleStopMilliseconds: Int?,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordInsertionLatency(
                path: path,
                outcome: outcome,
                requestMilliseconds: requestMilliseconds,
                readyMilliseconds: readyMilliseconds,
                toggleStopMilliseconds: toggleStopMilliseconds,
                at: date
            )
        }
    }

    func recordOnboardingStarted(origin: AnalyticsOnboardingOrigin, context: AnalyticsContext) async {
        await self.write(context: context) { database, date in
            try database.recordOnboardingStarted(origin: origin, at: date)
        }
    }

    func recordOnboardingStepViewed(
        _ step: AnalyticsOnboardingStep,
        origin: AnalyticsOnboardingOrigin,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordOnboardingStepViewed(step, origin: origin, at: date)
        }
    }

    func recordOnboardingStepCompleted(
        _ step: AnalyticsOnboardingStep,
        outcome: AnalyticsOnboardingOutcome,
        origin: AnalyticsOnboardingOrigin,
        completesFlow: Bool,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordOnboardingStepCompleted(
                step,
                outcome: outcome,
                origin: origin,
                completesFlow: completesFlow,
                at: date
            )
        }
    }

    func recordOnboardingTryoutAttemptStarted(
        startMethod: AnalyticsOnboardingTryoutStartMethod,
        origin: AnalyticsOnboardingOrigin,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordOnboardingTryoutAttemptStarted(
                startMethod: startMethod,
                origin: origin,
                at: date
            )
        }
    }

    func recordOnboardingTryoutAttemptResult(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage?,
        origin: AnalyticsOnboardingOrigin,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordOnboardingTryoutAttemptResult(
                outcome: outcome,
                failureStage: failureStage,
                origin: origin,
                at: date
            )
        }
    }

    func finishOnboardingTryout(
        outcome: AnalyticsOnboardingTryoutOutcome,
        failureStage: AnalyticsOnboardingTryoutFailureStage?,
        origin: AnalyticsOnboardingOrigin,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.finishOnboardingTryout(
                outcome: outcome,
                failureStage: failureStage,
                origin: origin,
                at: date
            )
        }
    }

    func skipOnboardingTryout(origin: AnalyticsOnboardingOrigin, completesFlow: Bool, context: AnalyticsContext) async {
        await self.write(context: context) { database, date in
            try database.skipOnboardingTryout(origin: origin, at: date)
            try database.recordOnboardingStepCompleted(.playground, outcome: .skipped, origin: origin, completesFlow: completesFlow, at: date)
        }
    }

    func recordModelDownloadStarted(
        id: String,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordModelDownloadStarted(id: id, descriptor: descriptor, source: source, at: date)
        }
    }

    func recordModelDownloadFinished(
        id: String,
        descriptor: AnalyticsModelDescriptor,
        source: AnalyticsModelDownloadSource,
        outcome: AnalyticsModelDownloadOutcome,
        duration: TimeInterval?,
        context: AnalyticsContext
    ) async {
        await self.write(context: context) { database, date in
            try database.recordModelDownloadFinished(
                id: id,
                descriptor: descriptor,
                source: source,
                outcome: outcome,
                duration: duration,
                at: date
            )
        }
    }

    private func write(
        context: AnalyticsContext,
        operation: (AnalyticsDatabase, Date) throws -> Void
    ) async {
        guard self.identity.report == .detailed, self.apply(context) else { return }
        do {
            let database = try self.database(for: context)
            try operation(database, Date())
            self.startFlushLoopIfNeeded()
        } catch {
            return
        }
    }

    /// All event types pass through here, including activity, beta reports and retries on launch.
    private func apply(_ context: AnalyticsContext?) -> Bool {
        let id = context?.distinctID
        guard self.identity.installID == id else { return false }
        if self.identity.needsPurge {
            self.activeUploadTask?.cancel()
            self.stopFlushLoop()
            self.context = nil
            do {
                try self.purgeStoredAnalyticsIfPresent()
                self.database = nil
                self.identity.didPurge(for: id)
            } catch {
                // Keep the durable purge request. No new work can run until cleanup succeeds.
                return false
            }
        }
        guard let context, context.config.isConfigured, self.identity.installID == id else { return false }
        self.context = context
        return true
    }

    private func database(for context: AnalyticsContext) throws -> AnalyticsDatabase {
        if let database { return database }
        let url = try self.databaseURL()
        let database = try AnalyticsDatabase(
            url: url,
            distinctID: context.distinctID,
            appVersion: context.appVersion
        )
        self.database = database
        return database
    }

    private func databaseURL() throws -> URL {
        if let storageURL { return storageURL }
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directoryName = Bundle.main.bundleIdentifier ?? "FluidVoice"
        return applicationSupport
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent("Analytics", isDirectory: true)
            .appendingPathComponent(self.identity.report.databaseName)
    }

    private func purgeStoredAnalyticsIfPresent() throws {
        if let database {
            try database.purgeAll()
            return
        }
        let url = try self.databaseURL()
        // fileExists also returns false when access fails. Only a missing file is safe to skip.
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileReadNoSuchFile {
            return
        }
        // Opening for cleanup must never create an installation ID.
        try AnalyticsDatabase(url: url, distinctID: "", appVersion: "").purgeAll()
    }

    private func startFlushLoopIfNeeded() {
        guard self.flushTask == nil,
              let context,
              self.identity.installID == context.distinctID,
              context.config.isConfigured
        else { return }
        self.flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.flushIfNeeded()
            }
        }
    }

    private func stopFlushLoop() {
        self.flushTask?.cancel()
        self.flushTask = nil
    }

    private func flushIfNeeded() async {
        guard !self.isFlushing,
              let context,
              self.identity.installID == context.distinctID,
              context.config.isConfigured,
              let database
        else { return }

        self.isFlushing = true
        defer {
            self.activeUploadTask = nil
            self.isFlushing = false
        }

        let items: [AnalyticsOutboxItem]
        do {
            if self.identity.report == .detailed { try database.finalizeDays(before: Date()) }
            items = try database.readyOutbox(limit: self.batchSize, at: Date())
        } catch {
            return
        }
        guard !items.isEmpty else { return }
        guard self.identity.installID == context.distinctID else { return }

        let ids = items.map(\.id)
        let uploadTask = Task {
            guard self.identity.installID == context.distinctID else {
                throw CancellationError()
            }
            return try await self.send(items: items, context: context)
        }
        self.activeUploadTask = uploadTask

        let status: Int
        do {
            status = try await uploadTask.value
        } catch {
            guard self.identity.installID == context.distinctID else { return }
            try? database.retry(ids: ids, at: Date())
            return
        }
        guard self.identity.installID == context.distinctID else { return }

        switch status {
        case 200..<300:
            try? database.acknowledgeUploaded(ids: ids, at: Date())
        case 408, 429, 500...599:
            try? database.retry(ids: ids, at: Date())
        default:
            try? database.discardPermanently(ids: ids)
        }
    }

    private func send(items: [AnalyticsOutboxItem], context: AnalyticsContext) async throws -> Int {
        let config = context.config
        guard let url = URL(string: config.postHogHost)?.appendingPathComponent("batch") else {
            throw URLError(.badURL)
        }
        let batch = try items.map { item in
            try item.eventForUpload()
        }
        let body: [String: Any] = ["api_key": config.postHogApiKey, "batch": batch]
        let data = try JSONSerialization.data(withJSONObject: body)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        try Task.checkCancellation()
        guard self.identity.installID == context.distinctID else { throw CancellationError() }
        let (_, response) = try await self.session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return httpResponse.statusCode
    }
}
