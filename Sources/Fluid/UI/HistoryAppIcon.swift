import AppKit
import SwiftUI

/// Small presentation cache shared by app icons on History and Cleanup Styles; no application lookup during rendering.
/// Apps are found by name (History keeps names) or by bundle ID (cleanup modes keep IDs).
@MainActor
private final class AppIconCache {
    static let shared = AppIconCache()

    private final class Result {
        private let image: NSImage?
        private lazy var standard = self.image.map { Self.flatten($0) ?? $0 }

        init(_ image: NSImage?) {
            self.image = image
        }

        func icon(standardRange: Bool) -> NSImage? {
            standardRange ? self.standard : self.image
        }

        private static func flatten(_ image: NSImage) -> NSImage? {
            var rect = CGRect(x: 0, y: 0, width: 256, height: 256)
            guard let source = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: nil,
                      width: source.width,
                      height: source.height,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  )
            else { return nil }
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            return context.makeImage().map { NSImage(cgImage: $0, size: .zero) }
        }
    }

    private let cache = NSCache<NSString, Result>()
    private var pending: [String: Task<NSImage?, Never>] = [:]

    private init() {
        self.cache.countLimit = 48
    }

    nonisolated enum Lookup {
        case name(String)
        case bundleID(String)

        var key: String {
            switch self {
            case let .name(name): name.trimmingCharacters(in: .whitespacesAndNewlines)
            case let .bundleID(id): "bundle:" + id.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var isEmpty: Bool {
            switch self {
            case let .name(value), let .bundleID(value): value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }

        func path() -> String? {
            switch self {
            case let .name(name):
                NSWorkspace.shared.fullPath(forApplication: name.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .bundleID(id):
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id.trimmingCharacters(in: .whitespacesAndNewlines))?.path
            }
        }
    }

    /// The icon already looked up: `nil` when it has not been looked up yet, `.some(nil)` when the app has no icon.
    func cachedIcon(for lookup: Lookup, standardRange: Bool = false) -> NSImage?? {
        guard !lookup.isEmpty else { return .some(nil) }
        return self.cache.object(forKey: lookup.key as NSString).map { $0.icon(standardRange: standardRange) }
    }

    func icon(for lookup: Lookup, standardRange: Bool = false) async -> NSImage? {
        guard !lookup.isEmpty else { return nil }
        let key = lookup.key
        if let result = self.cache.object(forKey: key as NSString) { return result.icon(standardRange: standardRange) }
        if let task = self.pending[key] { return await Result(task.value).icon(standardRange: standardRange) }
        guard self.pending.count < 48 else { return nil }
        let task = Task.detached(priority: .utility) { () -> NSImage? in
            guard let path = lookup.path() else { return nil }
            return NSWorkspace.shared.icon(forFile: path)
        }
        self.pending[key] = task
        let result = await Result(task.value)
        self.cache.setObject(result, forKey: key as NSString)
        self.pending[key] = nil
        return result.icon(standardRange: standardRange)
    }
}

struct HistoryAppIcon: View {
    let appName: String
    let size: CGFloat
    /// An HDR icon turns a whole ImageRenderer export into a dim HDR image, so exported views opt out.
    let standardRange: Bool
    @State private var image: NSImage?

    /// A synchronous ImageRenderer pass cannot wait for the row's .task.
    static func preload(appName: String) async {
        _ = await AppIconCache.shared.icon(for: .name(appName))
    }

    /// Starts from the cached icon, so a row scrolling into view draws once instead of drawing a
    /// placeholder and then the icon a moment later.
    init(appName: String, size: CGFloat = 22, standardRange: Bool = false) {
        self.size = size
        self.standardRange = standardRange
        self.appName = appName
        self._image = State(initialValue: AppIconCache.shared.cachedIcon(for: .name(appName), standardRange: standardRange) ?? nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: self.size, height: self.size)
        .accessibilityLabel(self.appName.isEmpty ? "Unknown app" : self.appName)
        .help(self.appName.isEmpty ? "Unknown app" : self.appName)
        .task(id: self.appName) {
            if let cached = AppIconCache.shared.cachedIcon(for: .name(self.appName), standardRange: self.standardRange) {
                if self.image !== cached { self.image = cached }
                return
            }
            self.image = nil
            let image = await AppIconCache.shared.icon(for: .name(self.appName), standardRange: self.standardRange)
            guard !Task.isCancelled else { return }
            self.image = image
        }
    }
}

/// An app's own icon, found by bundle ID, at any size.
struct AppBundleIcon: View {
    let bundleID: String
    let size: CGFloat
    @State private var image: NSImage?

    init(bundleID: String, size: CGFloat) {
        self.bundleID = bundleID
        self.size = size
        self._image = State(initialValue: AppIconCache.shared.cachedIcon(for: .bundleID(bundleID)) ?? nil)
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: self.size, height: self.size)
        .accessibilityHidden(true)
        .task(id: self.bundleID) {
            if let cached = AppIconCache.shared.cachedIcon(for: .bundleID(self.bundleID)) {
                if self.image !== cached { self.image = cached }
                return
            }
            self.image = nil
            let image = await AppIconCache.shared.icon(for: .bundleID(self.bundleID))
            guard !Task.isCancelled else { return }
            self.image = image
        }
    }
}
