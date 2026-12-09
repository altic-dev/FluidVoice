import Foundation

/// Web browsers on the Mac. A browser holds every kind of writing, one per site, so Cleanup Styles places its sites
/// and never the whole app. App IDs compare without case: cleanup settings store them lowercased.
nonisolated enum WebBrowsers {
    private static let bundleIDs: Set<String> = [
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
        "com.google.chrome",
        "com.google.chrome.beta",
        "com.google.chrome.dev",
        "com.google.chrome.canary",
        "org.chromium.chromium",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.beta",
        "com.microsoft.edgemac.dev",
        "com.microsoft.edgemac.canary",
        "com.brave.browser",
        "com.brave.browser.beta",
        "com.brave.browser.nightly",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "company.thebrowser.dia",
        "company.thebrowser.browser",
        "at.studio.asidebrowser",
        "ai.perplexity.comet",
        "com.openai.atlas",
        "app.zen-browser.zen",
        "com.kagi.kagimacos",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
        "com.operasoftware.operagx",
        "com.duckduckgo.macos.browser",
        "com.sigmaos.sigmaos.macos",
        "net.imput.helium",
    ]

    static func contains(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return self.bundleIDs.contains(bundleID.lowercased())
    }
}
