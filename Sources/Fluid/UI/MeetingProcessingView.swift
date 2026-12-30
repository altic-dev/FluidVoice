import SwiftUI

enum MeetingProcessingStep: Int, CaseIterable, Hashable {
    case saving
    case identifyingSpeakers
    case transcribing
    case finalizing

    var label: String {
        switch self {
        case .saving: "Saving"
        case .identifyingSpeakers: "Identifying speakers"
        case .transcribing: "Transcribing"
        case .finalizing: "Finalizing"
        }
    }
}

enum MeetingProcessingStepStatus: Equatable {
    case completed
    case active
    case pending

    var accessibilityLabel: String {
        switch self {
        case .completed: "complete"
        case .active: "in progress"
        case .pending: "waiting"
        }
    }
}

/// Maps every backend `MeetingProcessingStage` (including `.pending` and tail `.completed`)
/// to an active step so the processing view always shows ongoing work.
struct MeetingProcessingPresentation: Equatable {
    let activeStep: MeetingProcessingStep
    let headline: String

    init(stage: MeetingProcessingStage) {
        switch stage {
        case .pending:
            self.activeStep = .saving
            self.headline = "Preparing audio"
        case .saving:
            self.activeStep = .saving
            self.headline = "Saving audio"
        case .identifyingSpeakers:
            self.activeStep = .identifyingSpeakers
            self.headline = "Identifying speakers"
        case .transcribing:
            self.activeStep = .transcribing
            self.headline = "Transcribing speech"
        case .finalizing:
            self.activeStep = .finalizing
            self.headline = "Finalizing transcript"
        case .completed:
            self.activeStep = .finalizing
            self.headline = "Finishing up"
        }
    }

    func status(for step: MeetingProcessingStep) -> MeetingProcessingStepStatus {
        if step.rawValue < self.activeStep.rawValue { return .completed }
        if step == self.activeStep { return .active }
        return .pending
    }
}

struct MeetingProcessingCanvas: View {
    let session: MeetingSession
    let stage: MeetingProcessingStage

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var processingStartedAt = Date()

    var body: some View {
        let presentation = MeetingProcessingPresentation(stage: self.stage)
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xxl) {
            self.documentHeader

            FluidHairline()

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xl) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    MeetingProcessingWaveform()
                    self.stageHeader(presentation: presentation)
                }

                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    ForEach(MeetingProcessingStep.allCases, id: \.self) { step in
                        self.stepRow(step, status: presentation.status(for: step))
                    }
                }
            }
            .frame(maxWidth: 380, alignment: .leading)
            .padding(.top, self.theme.metrics.spacing.md)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: self.session.id, initial: true) { _, _ in
            self.processingStartedAt = self.initialProcessingStartDate(fallback: Date())
        }
    }

    private func initialProcessingStartDate(fallback: Date) -> Date {
        if let attemptStart = self.session.processingAttempts.last?.startedAt, attemptStart <= fallback {
            return attemptStart
        }
        if let endedAt = self.session.endedAt, endedAt <= fallback {
            return endedAt
        }
        return fallback
    }

    private var documentHeader: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            MeetingDocumentTitle(title: self.session.displayTitle)
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                self.meetingMetadata
                if let event = self.session.calendarLink?.event {
                    MeetingInviteeLine(event: event)
                }
            }
        }
    }

    private var meetingMetadata: some View {
        let languageName = MeetingRetranscriptionLanguage.displayName(for: self.session.languageCode)
        let sourceName = self.session.captureSourceName
        let durationText = MeetingRecordingCanvas.durationText(self.session.duration)
        let dateText = self.session.startedAt.formatted(date: .abbreviated, time: .omitted)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: self.theme.metrics.spacing.md) {
                Text(dateText).fixedSize()
                Text("·").accessibilityHidden(true)
                Label(durationText, systemImage: "clock").fixedSize()
                Text("·").accessibilityHidden(true)
                Label(sourceName, systemImage: self.session.mode.capturesComputerAudio ? "macwindow" : "person.2")
                    .lineLimit(1)
                Text("·").accessibilityHidden(true)
                Label(languageName, systemImage: "globe").lineLimit(1)
            }
            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.xs) {
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Text(dateText).fixedSize()
                    Text("·").accessibilityHidden(true)
                    Label(durationText, systemImage: "clock").fixedSize()
                }
                HStack(spacing: self.theme.metrics.spacing.sm) {
                    Label(sourceName, systemImage: self.session.mode.capturesComputerAudio ? "macwindow" : "person.2")
                        .lineLimit(1)
                    Text("·").accessibilityHidden(true)
                    Label(languageName, systemImage: "globe").lineLimit(1)
                }
            }
        }
        .font(self.theme.typography.caption)
        .foregroundStyle(self.theme.palette.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(dateText), \(durationText), \(sourceName), \(languageName)")
    }

    private func stageHeader(presentation: MeetingProcessingPresentation) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(self.processingStartedAt))
            let elapsedText = MeetingRecordingCanvas.durationText(elapsed)
            let stepText = "Step \(presentation.activeStep.rawValue + 1) of \(MeetingProcessingStep.allCases.count)"

            HStack(alignment: .firstTextBaseline, spacing: self.theme.metrics.spacing.md) {
                MeetingProcessingShimmerText(text: presentation.headline)
                    .id(presentation.headline)
                    .transition(.opacity)
                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.2), value: presentation.headline)
                Spacer(minLength: self.theme.metrics.spacing.md)
                Text(elapsedText)
                    .font(self.theme.typography.codeCaption)
                    .monospacedDigit()
                    .foregroundStyle(self.theme.palette.tertiaryText)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(presentation.headline). \(stepText), \(elapsedText) elapsed.")
        }
    }

    private func stepRow(_ step: MeetingProcessingStep, status: MeetingProcessingStepStatus) -> some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            MeetingProcessingStepGlyph(status: status)
            Text(step.label)
                .font(status == .active ? self.theme.typography.captionStrong : self.theme.typography.caption)
                .foregroundStyle(self.stepLabelColor(for: status))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.label), \(status.accessibilityLabel)")
    }

    private func stepLabelColor(for status: MeetingProcessingStepStatus) -> Color {
        switch status {
        case .completed: self.theme.palette.secondaryText
        case .active: self.theme.palette.primaryText
        case .pending: self.theme.palette.tertiaryText
        }
    }
}

private struct MeetingProcessingWaveform: View {
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = self.theme.palette.primaryText

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: self.reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let cycle = 2.6
            let phase = (time / cycle).truncatingRemainder(dividingBy: 1.0)
            let waveCenter = -0.22 + phase * 1.44

            Canvas { drawContext, size in
                guard size.width > 12, size.height > 8 else { return }
                let barWidth: CGFloat = 2.5
                let gap: CGFloat = 5.5
                let stride = barWidth + gap
                let count = max(12, Int((size.width + gap) / stride))
                let centerY = size.height / 2
                let maxBarHeight = size.height - 4

                for index in 0..<count {
                    let normalized = count > 1 ? Double(index) / Double(count - 1) : 0
                    let silhouette = Self.speechEnvelope(at: normalized)

                    let amplitude: Double
                    let opacity: Double
                    if self.reduceMotion {
                        amplitude = silhouette
                        opacity = 0.36
                    } else {
                        let distance = abs(normalized - waveCenter)
                        let crest = exp(-(distance * distance) / 0.022)
                        let ripple = sin(time * 2.6 - normalized * 7.5) * 0.08
                        amplitude = min(1.0, max(0.14, silhouette + ripple + crest * 0.30))
                        opacity = 0.22 + 0.58 * crest
                    }

                    let barHeight = max(4, maxBarHeight * CGFloat(amplitude))
                    let rect = CGRect(
                        x: CGFloat(index) * stride,
                        y: centerY - barHeight / 2,
                        width: barWidth,
                        height: barHeight
                    )
                    drawContext.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                        with: .color(ink.opacity(opacity))
                    )
                }
            }
        }
        .frame(height: 32)
        .accessibilityHidden(true)
    }

    /// Deterministic conversational silhouette with natural pauses.
    private static func speechEnvelope(at x: Double) -> Double {
        let pause = 0.58 + 0.42 * abs(sin(x * .pi * 2.8 + 0.4))
        let syllables = 0.42
            + 0.22 * sin(x * 23.0 + 0.6)
            + 0.14 * cos(x * 41.0 - 1.1)
        let edgeTaper = sin(min(1, max(0, x)) * .pi)
        let tapered = 0.28 + 0.72 * pow(edgeTaper, 0.35)
        return min(0.72, max(0.18, syllables * pause * tapered))
    }
}

private struct MeetingProcessingShimmerText: View {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if self.reduceMotion {
            Text(self.text)
                .font(self.theme.typography.sectionTitle)
                .foregroundStyle(self.theme.palette.primaryText)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let cycle = 2.0
                let phase = context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: cycle) / cycle
                let center = CGFloat(-0.2 + phase * 1.4)
                let leading = max(0, min(1, center - 0.22))
                let middle = max(0, min(1, center))
                let trailing = max(0, min(1, center + 0.22))
                let base = self.theme.palette.primaryText.opacity(0.64)
                let peak = self.theme.palette.primaryText

                Text(self.text)
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(
                        LinearGradient(
                            stops: [
                                .init(color: base, location: 0),
                                .init(color: base, location: leading),
                                .init(color: peak, location: middle),
                                .init(color: base, location: trailing),
                                .init(color: base, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
            .accessibilityLabel(Text(self.text))
        }
    }
}

private struct MeetingProcessingStepGlyph: View {
    let status: MeetingProcessingStepStatus

    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            switch self.status {
            case .completed:
                Image(systemName: "checkmark")
                    .font(.fluidSystem(size: 10.5, weight: .semibold))
                    .foregroundStyle(self.theme.palette.secondaryText)
            case .active:
                MeetingProcessingSpinner(accent: self.theme.palette.accent)
            case .pending:
                Circle()
                    .fill(self.theme.palette.tertiaryText.opacity(0.45))
                    .frame(width: 5, height: 5)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

private struct MeetingProcessingSpinner: View {
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let size: CGFloat = 13
    private let lineWidth: CGFloat = 1.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: self.reduceMotion)) { context in
            let angle = self.reduceMotion
                ? 0
                : (context.date.timeIntervalSinceReferenceDate * 270).truncatingRemainder(dividingBy: 360)

            ZStack {
                Circle()
                    .stroke(self.accent.opacity(0.22), lineWidth: self.lineWidth)
                if self.reduceMotion {
                    Circle()
                        .fill(self.accent)
                        .frame(width: self.size * 0.4, height: self.size * 0.4)
                } else {
                    Circle()
                        .trim(from: 0.0, to: 0.32)
                        .stroke(self.accent, style: StrokeStyle(lineWidth: self.lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(angle))
                }
            }
            .frame(width: self.size, height: self.size)
        }
        .accessibilityHidden(true)
    }
}
