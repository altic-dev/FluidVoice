import SwiftUI
import UniformTypeIdentifiers

/// The year summary always uses totals only, independent of individual slide exports.
struct ReviewCardContent: Equatable {
    let year: Int
    let scope: String
    let words: Int
    let dictations: Int
    let days: Int
    let saved: String?

    var metrics: [(String, String)] {
        [("dictations", self.dictations.formatted()), ("active days", self.days.formatted())]
            + (self.saved.map { [("est. time saved", $0)] } ?? [])
    }

    init(review: YearReview, typingWPM: Int) {
        self.year = review.period.year
        self.scope = review.period.scope
        self.words = review.words
        self.dictations = review.count
        self.days = review.days
        let minutes = StatsSnapshot.savedMinutes(words: review.words, typingWPM: typingWPM)
        self.saved = minutes > 0 ? StatsSnapshot.formatMinutes(minutes) : nil
    }
}

struct YearReviewCard: View {
    enum Format: String, CaseIterable {
        case landscape = "X post"
        case story = "Story"

        var size: CGSize {
            self == .story ? CGSize(width: 540, height: 960) : CGSize(width: 800, height: 450)
        }
    }

    let content: ReviewCardContent
    let format: Format
    private let secondary = Color(white: 0.71)
    private var tall: Bool {
        self.format == .story
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.025)
            ReviewLightWave(ink: .white)
                .frame(width: self.tall ? 540 : 298, height: self.tall ? 242 : 224)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: self.tall ? .white : .clear, location: 0),
                            .init(color: .white, location: 0.18),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .offset(x: self.tall ? 0 : 502, y: self.tall ? 406 : 94)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    FluidVoiceBrandIcon(size: 50)
                    self.text("FluidVoice", 22)
                    Spacer()
                    self.text(String(self.content.year), 21, color: self.secondary)
                }
                .padding(.leading, -5)
                Spacer().frame(height: self.tall ? 65 : 28)
                self.text("My year out loud", self.tall ? 33 : 26, color: self.secondary)
                self.text(self.content.words.formatted(), self.tall ? 110 : 102)
                    .frame(maxWidth: self.tall ? 462 : 423, alignment: .leading)
                self.text("words dictated", self.tall ? 31 : 28, color: .white)
                Spacer()
                self.totals
            }
            .padding(.horizontal, self.tall ? 38 : 43)
            .padding(.top, self.tall ? 80 : 26)
            .padding(.bottom, self.tall ? 100 : 38)
        }
        .frame(width: self.format.size.width, height: self.format.size.height)
        .clipped()
        .environment(\.layoutDirection, .leftToRight)
    }

    private func text(_ value: String, _ size: CGFloat, color: Color = .white) -> some View {
        Text(verbatim: value)
            .font(.fluidSystem(size: size, weight: size >= 30 ? .semibold : .medium))
            .tracking(-size * 0.025)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.42)
    }

    private var totals: some View {
        return VStack(alignment: .leading, spacing: self.tall ? 38 : 23) {
            if !self.tall { Rectangle().fill(self.secondary.opacity(0.32)).frame(height: 1) }
            let layout = self.tall ? AnyLayout(VStackLayout(spacing: 17)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
            layout {
                ForEach(self.content.metrics, id: \.0) { label, value in
                    if self.tall {
                        HStack {
                            self.text(label, 22, color: self.secondary)
                            Spacer()
                            self.text(value, 33)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            self.text(value, 33)
                            self.text(label, 16, color: self.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if !self.tall { self.text(self.content.scope, 15, color: self.secondary) }
            }
            if self.tall { self.text(self.content.scope, 18, color: self.secondary) }
        }
    }

    func rendered() -> NSBitmapImageRep? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 2
        return renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
    }
}

/// Capture the selection and settings once so changing format keeps the same highlight.
struct ReviewSlide {
    let scene: ReviewScene
    let review: YearReview
    let typingWPM: Int
    let weekdays: Bool
}

enum ReviewExport: Identifiable {
    case summary(ReviewCardContent)
    case slide(ReviewSlide)

    var id: String {
        switch self {
        case .summary: "My year out loud"
        case let .slide(slide): slide.scene.label
        }
    }

    var year: Int {
        switch self {
        case let .summary(content): content.year
        case let .slide(slide): slide.review.period.year
        }
    }

    var disclosure: String? {
        switch self {
        case .summary: "Totals only. Your apps, chats and dictionary stay private."
        case let .slide(slide) where !slide.scene.bars.isEmpty: "This image includes the app names and icons shown above."
        case .slide: nil
        }
    }

    var imageDescription: String {
        switch self {
        case let .summary(content):
            return "FluidVoice \(self.year), \(content.words) words, \(content.dictations) dictations, \(content.days) active days"
        case let .slide(slide):
            let scene = slide.scene
            return [scene.label, scene.title, scene.detail, scene.caption].joined(separator: ". ")
        }
    }

    @MainActor func rendered(format: YearReviewCard.Format) async -> NSBitmapImageRep? {
        switch self {
        case let .summary(content):
            return YearReviewCard(content: content, format: format).rendered()
        case let .slide(slide):
            for app in slide.scene.bars {
                await HistoryAppIcon.preload(appName: app.name)
            }
            guard !Task.isCancelled else { return nil }
            let renderer = ImageRenderer(content: ReviewSlideCard(slide: slide, format: format))
            renderer.scale = 2
            return renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
        }
    }
}

private struct ReviewSlideCard: View {
    let slide: ReviewSlide
    let format: YearReviewCard.Format

    var body: some View {
        let portrait = self.format == .story
        let period = self.slide.review.period
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                FluidVoiceBrandIcon(size: 44)
                Text("FluidVoice").font(.fluidSystem(size: 21, weight: .semibold))
                Spacer()
                Text(String(period.year)).font(.fluidSystem(size: 21, weight: .medium))
                    .foregroundStyle(Color(white: 0.7))
            }
            .padding(.leading, -4)
            Spacer()
            Text(self.slide.scene.label)
                .font(.fluidSystem(size: portrait ? 22 : 17, weight: .medium))
                .foregroundStyle(Color(white: 0.7))
                .frame(maxWidth: .infinity, alignment: portrait || self.slide.scene.id == .finale ? .center : .leading)
                .padding(.bottom, portrait ? 20 : 12)
            ReviewSceneBody(
                scene: self.slide.scene,
                review: self.slide.review,
                typingWPM: self.slide.typingWPM,
                weekdays: self.slide.weekdays,
                motion: ReviewMotion(time: ReviewPlayback.duration),
                portrait: portrait
            )
            .frame(height: portrait ? nil : 268)
            Spacer()
            if period.now < period.end {
                Text(period.scope).font(.fluidSystem(size: portrait ? 18 : 14))
                    .foregroundStyle(Color(white: 0.7))
                    .frame(maxWidth: .infinity, alignment: portrait ? .center : .trailing)
            }
        }
        .padding(.horizontal, portrait ? 38 : 40)
        .padding(.top, portrait ? 80 : 24)
        .padding(.bottom, portrait ? 100 : 24)
        .frame(width: self.format.size.width, height: self.format.size.height)
        .foregroundStyle(.white)
        .background(Color(white: 0.025))
        .clipped()
        .appTheme(.dark)
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct YearReviewShareSheet: View {
    let export: ReviewExport
    @Environment(\.dismiss) private var dismiss
    @State private var format = YearReviewCard.Format.landscape
    @State private var bitmap: NSBitmapImageRep?
    @State private var loading = true
    @State private var copied = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                if case .summary = self.export {
                    Text("Share my year").fluidText(.sheetTitle)
                    Spacer()
                }
                Picker("Format", selection: self.$format) {
                    ForEach(YearReviewCard.Format.allCases, id: \.self) { format in
                        Text(format.rawValue).tag(format)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
                if case .slide = self.export { Spacer() }
                Button("Done") { self.dismiss() }.fluidAction().keyboardShortcut(.cancelAction)
            }
            if self.loading {
                ProgressView("Preparing image…").frame(height: 360)
            } else if let bitmap, let cgImage = bitmap.cgImage {
                let image = Image(decorative: cgImage, scale: 2)
                image.resizable().scaledToFit().frame(height: 300)
                    .accessibilityLabel(self.export.imageDescription)
                if let disclosure = self.export.disclosure {
                    Text(disclosure).fluidText(.label)
                }
                HStack {
                    ShareLink(item: image, preview: SharePreview(self.export.id, image: image)) {
                        Text("Share")
                    }.fluidAction(.primary)
                    Button(self.copied ? "Copied" : "Copy image") {
                        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
                        NSPasteboard.general.clearContents()
                        self.copied = NSPasteboard.general.setData(data, forType: .png)
                    }.fluidAction()
                    Button("Save PNG…") { self.save(bitmap) }.fluidAction()
                }
            } else {
                Text("Couldn’t prepare the image.")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .padding(24)
        .frame(width: 650)
        .task(id: self.format) {
            self.copied = false
            self.error = nil
            self.loading = true
            let bitmap = await self.export.rendered(format: self.format)
            guard !Task.isCancelled else { return }
            self.bitmap = bitmap
            self.loading = false
        }
    }

    private func save(_ bitmap: NSBitmapImageRep) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "FluidVoice \(self.export.year) - \(self.export.id) - \(self.format.rawValue).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url, options: .atomic)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
