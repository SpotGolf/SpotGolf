import Foundation

/// The settings saved to iCloud: Stroke Suggestions, Clubs and Pins. The rest stay on the phone.
/// See plans/2026-10-22-cloudkit-sync.md.
struct SyncedSettings: Codable, Equatable {
    struct Club: Codable, Equatable {
        var clubID: String
        /// Nil for the putter.
        var distance: Int?
    }

    var stationaryThreshold: Double
    var greenZone: Double
    /// Seconds a stroke question stays up on the watch with no tap.
    var watchQuestionTimeout: Double
    var sharePins: Bool
    /// Sorted by club ID, so the same bag always compares equal.
    var clubs: [Club]
    /// The player has set up their golf bag, so no phone shows the setup again.
    var bagSetUp: Bool

    /// The settings as this phone has them.
    @MainActor
    init(defaults: UserDefaults, bag: GolfBagStore) {
        stationaryThreshold = defaults.double(forKey: SettingsKey.stationaryThreshold)
        greenZone = defaults.double(forKey: SettingsKey.greenZone)
        watchQuestionTimeout = defaults.double(forKey: SettingsKey.watchQuestionTimeout)
        sharePins = defaults.bool(forKey: SettingsKey.sharePins)
        clubs = bag.entries.map { Club(clubID: $0.clubID, distance: $0.distance) }
        bagSetUp = defaults.bool(forKey: SettingsKey.bagSetUp)
    }

    init(stationaryThreshold: Double, greenZone: Double,
         watchQuestionTimeout: Double = RoundSettingsMessage.defaultQuestionTimeout, sharePins: Bool, clubs: [Club],
         bagSetUp: Bool = false) {
        self.stationaryThreshold = stationaryThreshold
        self.greenZone = greenZone
        self.watchQuestionTimeout = watchQuestionTimeout
        self.sharePins = sharePins
        self.clubs = clubs.sorted { $0.clubID < $1.clubID }
        self.bagSetUp = bagSetUp
    }

    /// Settings saved before the watch asked about strokes have the default timeout, and ones
    /// saved before the golf bag setup have a bag that is not set up.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stationaryThreshold = try values.decode(Double.self, forKey: .stationaryThreshold)
        greenZone = try values.decode(Double.self, forKey: .greenZone)
        watchQuestionTimeout = try values.decodeIfPresent(Double.self, forKey: .watchQuestionTimeout)
            ?? RoundSettingsMessage.defaultQuestionTimeout
        sharePins = try values.decode(Bool.self, forKey: .sharePins)
        clubs = try values.decode([Club].self, forKey: .clubs)
        bagSetUp = try values.decodeIfPresent(Bool.self, forKey: .bagSetUp) ?? false
    }

    /// Makes this phone's settings match.
    @MainActor
    func apply(defaults: UserDefaults, bag: GolfBagStore) {
        defaults.set(stationaryThreshold, forKey: SettingsKey.stationaryThreshold)
        defaults.set(greenZone, forKey: SettingsKey.greenZone)
        defaults.set(watchQuestionTimeout, forKey: SettingsKey.watchQuestionTimeout)
        defaults.set(sharePins, forKey: SettingsKey.sharePins)
        defaults.set(bagSetUp, forKey: SettingsKey.bagSetUp)
        if bag.entries.map({ Club(clubID: $0.clubID, distance: $0.distance) }) != clubs {
            bag.replace(with: clubs.map { ($0.clubID, $0.distance) })
        }
    }
}
