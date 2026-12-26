@testable import FluidVoice_Debug
import Foundation
import SwiftUI
import XCTest

@MainActor
final class ReleaseHighlightsPolicyTests: XCTestCase {
    func testReleaseCardsFitBothAppearancesAndBuilds() {
        for scheme in [ColorScheme.light, .dark] {
            for hasPrivateAI in [false, true] {
                let content = ReleaseHighlightsContent.current(hasPrivateAI: hasPrivateAI)
                for expanded in [false, true] {
                    let view = ReleaseHighlightsView(
                        canExplore: expanded,
                        showsIllustrations: expanded,
                        version: content.release,
                        content: content,
                        onClose: { _ in }
                    )
                    .appTheme(.adaptive(accent: FluidBrandColors.blue, colorScheme: scheme))
                    .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let size = host.fittingSize
                    XCTAssertEqual(size.width, AppTheme.Look.releaseHighlightsWidth, accuracy: 1)
                    XCTAssertGreaterThan(size.height, AppTheme.Look.releaseIllustrationHeight)
                    XCTAssertLessThanOrEqual(size.height, AppTheme.Look.releaseHighlightsExpandedHeight - 16)
                    guard !expanded else { continue }
                    let narrow = NSHostingView(rootView: view)
                    narrow.frame = NSRect(x: 0, y: 0, width: 784, height: 432)
                    narrow.layoutSubtreeIfNeeded()
                    func hasScrollView(_ parent: NSView) -> Bool {
                        parent is NSScrollView || parent.subviews.contains(where: hasScrollView)
                    }
                    if size.height > narrow.bounds.height {
                        XCTAssertTrue(hasScrollView(narrow))
                    }
                }
            }
        }
    }

    func testVersionLedgerOwnershipInterruptionPersistenceAndReleaseContent() throws {
        let owner = UUID()
        let other = UUID()
        var policy = ReleaseHighlightsPolicy()
        XCTAssertNil(policy.request(owner: owner, version: "", eligible: true))
        XCTAssertNil(policy.request(owner: owner, version: "1.6.10-beta.7", eligible: false))

        let first = try XCTUnwrap(policy.request(owner: owner, version: "1.6.10-beta.7", eligible: true))
        XCTAssertTrue(policy.seenVersions.isEmpty, "Opening alone must not acknowledge an interrupted popup")
        XCTAssertNil(policy.request(owner: other, version: first.version, eligible: true), "One presentation across windows")
        XCTAssertTrue(policy.beginDismiss(id: first.id, acknowledge: true))
        XCTAssertFalse(policy.beginDismiss(id: first.id, acknowledge: true))
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: true, manual: true))
        XCTAssertNil(policy.finishDismiss(id: UUID(), eligible: true))
        XCTAssertEqual(policy.session?.id, first.id)
        XCTAssertEqual(policy.finishDismiss(id: first.id, eligible: true), true)
        XCTAssertEqual(policy.seenVersions, [first.version])
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: true))

        policy.requestManual(owner: owner)
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: false))
        let deferred = try XCTUnwrap(policy.request(owner: owner, version: first.version, eligible: true))
        policy.requestManual(owner: owner)
        XCTAssertEqual(policy.finishDismiss(id: deferred.id, eligible: true), true)
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: true))
        policy.requestManual(owner: owner)
        policy.abandon(owner: owner)
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: true))

        let replay = try XCTUnwrap(policy.request(owner: owner, version: first.version, eligible: true, manual: true))
        XCTAssertTrue(policy.beginDismiss(id: replay.id, acknowledge: true))
        policy.interrupt(id: replay.id)
        XCTAssertEqual(policy.finishDismiss(id: replay.id, eligible: false), false)
        XCTAssertEqual(policy.seenVersions, [first.version])
        let resumedReplay = try XCTUnwrap(policy.request(owner: owner, version: first.version, eligible: true))
        XCTAssertEqual(policy.finishDismiss(id: resumedReplay.id, eligible: true), true)
        let next = try XCTUnwrap(policy.request(owner: other, version: "1.6.10-beta.8", eligible: true))
        policy.interrupt(id: next.id)
        XCTAssertEqual(policy.finishDismiss(id: next.id, eligible: true), false)
        let retry = try XCTUnwrap(policy.request(owner: other, version: next.version, eligible: true))
        policy.abandon(owner: owner)
        XCTAssertEqual(policy.session?.id, retry.id)
        policy.abandon(owner: other)
        XCTAssertNil(policy.session)
        XCTAssertNil(policy.finishDismiss(id: retry.id, eligible: true))
        XCTAssertFalse(policy.seenVersions.contains(next.version))

        for version in ["1.6.10-beta.8", "1.6.10", "1.6.11"] {
            let session = try XCTUnwrap(policy.request(owner: owner, version: version, eligible: true))
            XCTAssertEqual(policy.finishDismiss(id: session.id, eligible: true), true)
            XCTAssertNil(policy.request(owner: owner, version: version, eligible: true))
        }
        XCTAssertNil(policy.request(owner: owner, version: first.version, eligible: true))

        var bounded = ReleaseHighlightsPolicy(seenVersions: [""] + (0..<80).map { "1.0.\($0)" } + ["1.0.79"])
        XCTAssertEqual(bounded.seenVersions.count, ReleaseHighlightsPolicy.historyLimit)
        let boundedSession = try XCTUnwrap(bounded.request(owner: owner, version: "2.0.0", eligible: true))
        XCTAssertEqual(bounded.finishDismiss(id: boundedSession.id, eligible: true), true)
        XCTAssertEqual(bounded.seenVersions.count, ReleaseHighlightsPolicy.historyLimit)
        XCTAssertEqual(bounded.seenVersions.last, "2.0.0")

        var updates = ReleaseHighlightsPolicy(seenVersions: ["1.6.12-beta.1"])
        let installedVersion = "1.6.12-beta.1"
        let initialBuild = try XCTUnwrap(updates.request(owner: owner, version: installedVersion, build: "29", eligible: true))
        XCTAssertEqual(updates.finishDismiss(id: initialBuild.id, eligible: true), true)
        updates = ReleaseHighlightsPolicy(seenVersions: updates.seenVersions)
        XCTAssertNil(updates.request(owner: owner, version: installedVersion, build: "29", eligible: true))
        XCTAssertNil(updates.request(owner: owner, version: installedVersion, build: "30", eligible: false))
        let newBuild = try XCTUnwrap(updates.request(owner: owner, version: installedVersion, build: "30", eligible: true))
        updates.interrupt(id: newBuild.id)
        XCTAssertEqual(updates.finishDismiss(id: newBuild.id, eligible: false), false)
        let recovered = try XCTUnwrap(updates.request(owner: owner, version: installedVersion, build: "30", eligible: true))
        XCTAssertNil(updates.finishDismiss(id: newBuild.id, eligible: true))
        XCTAssertEqual(updates.finishDismiss(id: recovered.id, eligible: true), true)
        XCTAssertNil(updates.request(owner: owner, version: installedVersion, build: "30", eligible: true))
        let futureVersion = try XCTUnwrap(updates.request(owner: owner, version: "1.7.0", build: "31", eligible: true))
        XCTAssertEqual(updates.finishDismiss(id: futureVersion.id, eligible: true), true)

        let suite = "ReleaseHighlightsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(policy.seenVersions, forKey: ReleaseHighlightsPolicy.seenKey)
        let restored = ReleaseHighlightsPolicy(seenVersions: defaults.stringArray(forKey: ReleaseHighlightsPolicy.seenKey) ?? [])
        XCTAssertEqual(restored.seenVersions, policy.seenVersions)

        let version = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertFalse(version.isEmpty)
        for privateAI in [false, true] {
            let content = ReleaseHighlightsContent.current(hasPrivateAI: privateAI)
            XCTAssertEqual(content.release, version, "Update What’s New for the version being shipped")
            XCTAssertEqual(content.features.count, 3)
            XCTAssertEqual(Set(content.features.map(\.id)).count, content.features.count)
            XCTAssertEqual(content.features.map(\.destination), [privateAI ? .cleanupModel : .cleanupStyles, .voiceEngine, .meetings])
            for feature in content.features {
                XCTAssertFalse(feature.title.isEmpty)
                XCTAssertFalse(feature.detail.isEmpty)
                XCTAssertFalse(feature.action.isEmpty)
            }
            let firstFeature = try XCTUnwrap(content.features.first)
            XCTAssertEqual(content.title.contains("Splash 1.2"), privateAI)
            XCTAssertEqual(firstFeature.detail.contains("16 languages"), privateAI)
            XCTAssertEqual(firstFeature.eyebrow == "EXPERIMENTAL", privateAI)
            XCTAssertEqual(content.features[1].preview, CPUArchitecture.isAppleSilicon ? .indic : .speechModels)
            XCTAssertEqual(content.features[2].preview, .meeting)
            XCTAssertTrue(content.features[2].title.contains("Pause and resume"))
            let indic = ReleaseHighlightsContent.current(hasPrivateAI: privateAI, supportsIndic: true)
            XCTAssertEqual(indic.features[1].preview, .indic)
            XCTAssertTrue(indic.features[1].detail.contains("26 Indian languages"))
            let intel = ReleaseHighlightsContent.current(hasPrivateAI: privateAI, supportsIndic: false)
            XCTAssertEqual(intel.features[1].preview, .speechModels)
            XCTAssertFalse(intel.features[1].title.contains("Indic"))
            XCTAssertEqual(content.notes.map(\.title), ["Your year out loud"])
            XCTAssertTrue(content.notes.allSatisfy { !$0.detail.isEmpty })
        }
    }
}
