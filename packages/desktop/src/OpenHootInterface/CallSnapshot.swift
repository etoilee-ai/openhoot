/// Local observations only. A source is the outer app, independent of its audio service PID.
/// An unavailable snapshot is different from a successful read with no inputs.
package struct CallSnapshot: Sendable {
    package enum Control: Sendable { case waiting, live, gone }

    package let inputs: Set<String>
    package let controls: [String: Control]
    package let device: UInt32?

    package init(_ inputs: Set<String>, controls: [String: Control] = [:], device: UInt32? = nil) {
        self.inputs = inputs
        self.controls = controls
        self.device = device
    }

    package var eligible: Set<String> { inputs.filter { controls[$0] != .waiting } }
    package var live: Set<String> { inputs.filter { controls[$0] == .live } }

    package static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "com.google.Chrome.dev",
        "org.chromium.Chromium", "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "com.brave.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "app.zen-browser.zen",
        "ai.perplexity.comet", "com.openai.atlas", "com.ardia.browser", "com.apple.WebKit",
    ]

    package static let adoptable: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2",
        "com.cisco.webexmeetingsapp", "com.cisco.webex2", "cisco-systems.spark",
    ]
}
