import Foundation

/// How the app was launched, read once from the launch arguments. UI tests pass these to run
/// without a paired device, iCloud, or permissions, and to set up rounds.
struct LaunchOptions {
    /// `--ui-testing`: running under UI tests on a simulator.
    var isUITesting = false
    /// `--keep-rounds` (watch): keeps saved rounds, for tests that relaunch mid-round.
    var keepsRounds = false
    /// `--start-round` (watch): starts a round on the watch alone.
    var startsRound = false
    /// `--needs-app-update` (phone): shows the update notice, as when iCloud has a newer format.
    var needsAppUpdate = false
    /// `--drill-consent` (watch): Putt Data Sharing as if the phone had sent consent.
    var hasDrillConsent = false
    /// `--ask-strokes` (watch): the first change of the playing hole asks about a shot and then
    /// a putt on the first hole, as walking away from them does. UI tests have no swings to find.
    var asksAboutStrokes = false
    /// `--bag-setup` (phone): shows the golf bag setup, which UI tests otherwise skip.
    var showsBagSetup = false

    init(isUITesting: Bool = false, keepsRounds: Bool = false, startsRound: Bool = false, needsAppUpdate: Bool = false,
         hasDrillConsent: Bool = false, asksAboutStrokes: Bool = false, showsBagSetup: Bool = false) {
        self.isUITesting = isUITesting
        self.keepsRounds = keepsRounds
        self.startsRound = startsRound
        self.needsAppUpdate = needsAppUpdate
        self.hasDrillConsent = hasDrillConsent
        self.asksAboutStrokes = asksAboutStrokes
        self.showsBagSetup = showsBagSetup
    }

    init(arguments: [String]) {
        isUITesting = arguments.contains("--ui-testing")
        keepsRounds = arguments.contains("--keep-rounds")
        startsRound = arguments.contains("--start-round")
        needsAppUpdate = arguments.contains("--needs-app-update")
        hasDrillConsent = arguments.contains("--drill-consent")
        asksAboutStrokes = arguments.contains("--ask-strokes")
        showsBagSetup = arguments.contains("--bag-setup")
    }

    static let current = LaunchOptions(arguments: CommandLine.arguments)
}
