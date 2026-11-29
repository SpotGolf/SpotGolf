import Foundation

/// Every message sent between the phone and the watch. Each is encoded on its own, and
/// replies are messages too.
enum SyncMessage: Codable, Equatable {
    case startRound(StartRound)
    case startRoundAck(StartRoundAck)
    case startRoundRefused(StartRoundRefused)
    /// Watch → phone, in reply to a start: the watch is running its pre-round checks.
    case startRoundChecking(StartRoundChecking)
    case cancelRound(CancelRound)
    /// Phone → watch: the round was deleted on the phone, so the watch deletes its capture.
    case roundDeleted(RoundDeleted)
    case endRequest(EndRequest)
    case endRound(EndRound)
    case endAck(EndAck)
    case streamBatch(StreamBatch)
    case streamAck(StreamAck)
    case pins(PinsMessage)
    case strokes(StrokesSnapshot)
    /// Phone → watch: the settings the watch follows, sent when the round is opened on the phone.
    case settings(RoundSettingsMessage)
    /// The latest pins, strokes and settings, sent as application context.
    case context(SyncContext)
    /// Part of a message too large for one send.
    case chunk(SyncChunk)
    /// Phone → watch, queued: consent and the equipment profile for Putt Data Sharing.
    case phoneSettings(PhoneSettingsMessage)
    /// Watch → phone, queued: a drill session finished and its file is on its way.
    case puttSession(PuttSessionNotice)
    /// Phone → watch, queued: send the log written so far, for "Share logs…".
    case sendLog
    /// Watch → phone, sent and queued: the stroke changes the player made on the watch. The
    /// phone replies with its strokes.
    case strokeChanges(StrokeChanges)
}

/// Phone → watch. The watch replies `StartRoundAck` once the round is active,
/// `StartRoundChecking` while its pre-round checks run, or `StartRoundRefused` when its app is
/// not `version` or the checks failed.
struct StartRound: Codable, Equatable {
    let roundID: UUID
    let date: Date
    /// `CourseSelection.trimmed`, JSON, gzipped.
    let course: Data
    let pins: [PinLocation?]
    let strokes: StrokesSnapshot
    /// The first stream index for the round: nonzero when an ended round is resumed.
    let streamBase: Int
    /// The phone app's version. The watch app must be the same, or it refuses the round.
    let version: String
    /// The phone's Developer Mode setting: the watch records a capture on the greens.
    let developerMode: Bool
    /// The phone's Green Zone setting: meters from the green's edge the watch listens for contacts in.
    let greenZone: Double
    /// The phone's Watch question timeout setting: seconds a stroke question stays up with no tap.
    let questionTimeout: TimeInterval
    /// The player's bag, for the watch's club pane and club guess.
    let bag: [BagClub]

    init(roundID: UUID, date: Date, course: Data,
         pins: [PinLocation?], strokes: StrokesSnapshot, streamBase: Int, version: String,
         developerMode: Bool = false,
         greenZone: Double = HoleShape.chipZoneMargin,
         questionTimeout: TimeInterval = RoundSettingsMessage.defaultQuestionTimeout,
         bag: [BagClub] = []) {
        self.roundID = roundID
        self.date = date
        self.course = course
        self.pins = pins
        self.strokes = strokes
        self.streamBase = streamBase
        self.version = version
        self.developerMode = developerMode
        self.greenZone = greenZone
        self.questionTimeout = questionTimeout
        self.bag = bag
    }

    /// The settings the round starts with.
    var settings: RoundSettingsMessage {
        RoundSettingsMessage(roundID: roundID, developerMode: developerMode, greenZone: greenZone,
                             questionTimeout: questionTimeout, bag: bag)
    }
}

extension StartRound {
    /// A phone from before versions were checked sends none; it is never the watch's. One with
    /// no Developer Mode setting has it off, and none before the Green Zone setting sends a zone, which is the default.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roundID = try values.decode(UUID.self, forKey: .roundID)
        date = try values.decode(Date.self, forKey: .date)
        course = try values.decode(Data.self, forKey: .course)
        pins = try values.decode([PinLocation?].self, forKey: .pins)
        strokes = try values.decode(StrokesSnapshot.self, forKey: .strokes)
        streamBase = try values.decode(Int.self, forKey: .streamBase)
        version = try values.decodeIfPresent(String.self, forKey: .version) ?? ""
        developerMode = try values.decodeIfPresent(Bool.self, forKey: .developerMode) ?? false
        greenZone = try values.decodeIfPresent(Double.self, forKey: .greenZone) ?? HoleShape.chipZoneMargin
        questionTimeout = try values.decodeIfPresent(TimeInterval.self, forKey: .questionTimeout)
            ?? RoundSettingsMessage.defaultQuestionTimeout
        bag = try values.decodeIfPresent([BagClub].self, forKey: .bag) ?? []
    }
}

struct StartRoundAck: Codable, Equatable {
    let roundID: UUID
}

/// Watch → phone, in reply to a start while the pre-round checks run. The ack or refusal
/// follows as its own message, and as the reply to a later start.
struct StartRoundChecking: Codable, Equatable {
    let roundID: UUID
}

/// Watch → phone, in place of `StartRoundAck`. The watch can't record the round.
struct StartRoundRefused: Codable, Equatable {
    enum Reason: Equatable {
        /// The watch can't record until these permissions are granted on it.
        case missingPermissions([AppPermission])
        /// The watch app is not the phone app's version: the watch app must be updated first.
        case versionMismatch(watchVersion: String)
        /// The watch's pre-round checks found something that would not work during the round.
        case checksFailed([CheckFailure])
    }

    let roundID: UUID
    let reason: Reason

    init(roundID: UUID, reason: Reason) {
        self.roundID = roundID
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case roundID, missing, watchVersion, failures
    }

    /// A refusal from before versions were checked has only `missing`. A permission this build
    /// does not know, from a newer watch, is left out rather than making the whole refusal
    /// unreadable.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roundID = try values.decode(UUID.self, forKey: .roundID)
        if let watchVersion = try values.decodeIfPresent(String.self, forKey: .watchVersion) {
            reason = .versionMismatch(watchVersion: watchVersion)
        } else if let failures = try values.decodeIfPresent([CheckFailure].self, forKey: .failures) {
            reason = .checksFailed(failures)
        } else {
            let names = try values.decodeIfPresent([String].self, forKey: .missing) ?? []
            reason = .missingPermissions(names.compactMap(AppPermission.init(rawValue:)))
        }
    }

    /// `missing` is always written, so a phone from before versions were checked still reads it.
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(roundID, forKey: .roundID)
        switch reason {
        case .missingPermissions(let missing):
            try values.encode(missing, forKey: .missing)
        case .versionMismatch(let watchVersion):
            try values.encode([AppPermission](), forKey: .missing)
            try values.encode(watchVersion, forKey: .watchVersion)
        case .checksFailed(let failures):
            try values.encode([AppPermission](), forKey: .missing)
            try values.encode(failures, forKey: .failures)
        }
    }
}

/// Phone → watch. The phone gave up starting the round.
struct CancelRound: Codable, Equatable {
    let roundID: UUID
}

/// Phone → watch. The round was deleted on the phone; the watch deletes its capture.
struct RoundDeleted: Codable, Equatable {
    let roundID: UUID
}

/// Phone → watch. The phone ended the round; the watch replies `EndAck`.
struct EndRequest: Codable, Equatable {
    let roundID: UUID
    let endedAt: Date
}

/// Watch → phone. The watch ended the round; the phone replies `EndAck`.
struct EndRound: Codable, Equatable {
    let roundID: UUID
    let endedAt: Date
    /// The index of the last stream record, or nil when the watch recorded nothing.
    let lastSeq: Int?
}

struct EndAck: Codable, Equatable {
    let roundID: UUID
    /// From the watch: its last stream record. From the phone: not used.
    let lastSeq: Int?
}

/// Watch → phone. Stream records `from..<from + count`. Empty records ask for the phone's `have`.
struct StreamBatch: Codable, Equatable {
    let roundID: UUID
    let from: Int
    /// `StreamRecord` records back to back.
    let records: Data
}

/// Phone → watch. The phone holds records `0..<have` with no gaps.
struct StreamAck: Codable, Equatable {
    let roundID: UUID
    /// Nil when the phone does not know the round; the watch then deletes its stream.
    let have: Int?
}

/// Both ways. Each hole's pin by play index, as in `Round.pins`; per hole, `PinLocation.isReplaced(by:)` picks.
struct PinsMessage: Codable, Equatable {
    let roundID: UUID
    let pins: [PinLocation?]
}

/// Phone → watch. Every stroke in the round. The watch keeps the highest version.
struct StrokesSnapshot: Codable, Equatable {
    let roundID: UUID
    let version: Int
    /// Strokes per hole index.
    let holes: [[Stroke]]
    /// The number of the watch's last stroke change the phone has applied, or 0 before any. The
    /// watch stops keeping its changes up to it.
    let appliedWatchChange: Int

    init(roundID: UUID, version: Int, holes: [[Stroke]], appliedWatchChange: Int = 0) {
        self.roundID = roundID
        self.version = version
        self.holes = holes
        self.appliedWatchChange = appliedWatchChange
    }
}

extension StrokesSnapshot {
    /// A snapshot from before the watch changed strokes has applied none.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roundID = try values.decode(UUID.self, forKey: .roundID)
        version = try values.decode(Int.self, forKey: .version)
        holes = try values.decode([[Stroke]].self, forKey: .holes)
        appliedWatchChange = try values.decodeIfPresent(Int.self, forKey: .appliedWatchChange) ?? 0
    }
}

/// The phone's settings the watch follows during a round. Sent with the round start, again
/// each time the round is opened on the phone, and in the context, so a change made mid-round
/// reaches the watch without a new round.
struct RoundSettingsMessage: Codable, Equatable {
    /// The default for the phone's Watch question timeout setting, in seconds.
    static let defaultQuestionTimeout: TimeInterval = 10

    let roundID: UUID
    let developerMode: Bool
    /// Meters from the green's edge the watch listens for contacts in.
    let greenZone: Double
    /// Seconds a stroke question, or its club pane, stays up on the watch with no tap.
    let questionTimeout: TimeInterval
    /// The player's bag, for the watch's club pane and club guess. The watch has no bag of its own.
    let bag: [BagClub]

    init(roundID: UUID, developerMode: Bool, greenZone: Double,
         questionTimeout: TimeInterval = RoundSettingsMessage.defaultQuestionTimeout, bag: [BagClub] = []) {
        self.roundID = roundID
        self.developerMode = developerMode
        self.greenZone = greenZone
        self.questionTimeout = questionTimeout
        self.bag = bag
    }
}

extension RoundSettingsMessage {
    /// Settings from before the watch asked about strokes have the default timeout and no bag.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        roundID = try values.decode(UUID.self, forKey: .roundID)
        developerMode = try values.decode(Bool.self, forKey: .developerMode)
        greenZone = try values.decode(Double.self, forKey: .greenZone)
        questionTimeout = try values.decodeIfPresent(TimeInterval.self, forKey: .questionTimeout)
            ?? Self.defaultQuestionTimeout
        bag = try values.decodeIfPresent([BagClub].self, forKey: .bag) ?? []
    }
}

/// A club in the player's bag as the phone sends it to the watch.
struct BagClub: Codable, Equatable {
    /// `Club.id`.
    let clubID: String
    /// How far the player hits it, in yards. Nil for the putter.
    let distance: Int?
}

extension GolfBag {
    /// The bag the phone sent. IDs that are not clubs are dropped.
    init(_ sent: [BagClub]) {
        var distances: [Club: Int] = [:]
        var clubs: [Club] = []
        for entry in sent {
            guard let club = Club.named(entry.clubID) else { continue }
            clubs.append(club)
            distances[club] = entry.distance
        }
        self.init(clubs: clubs, distances: distances)
    }

    /// The bag as it is sent to the watch.
    var sent: [BagClub] {
        clubs.map { BagClub(clubID: $0.id, distance: distance(of: $0)) }
    }
}

/// The hole each device shows is its own and is never sent: see `Round.displayHole` and
/// `Round.playingHoleIndex`.
struct SyncContext: Codable, Equatable {
    let pins: PinsMessage?
    let strokes: StrokesSnapshot?
    /// Absent in contexts from before settings were sent.
    let settings: RoundSettingsMessage?

    init(pins: PinsMessage?, strokes: StrokesSnapshot?, settings: RoundSettingsMessage? = nil) {
        self.pins = pins
        self.strokes = strokes
        self.settings = settings
    }
}

struct SyncChunk: Codable, Equatable {
    let transferID: UUID
    let index: Int
    let totalChunks: Int
    let data: Data
}

extension SyncMessage {
    /// The kind of message, for logs. The whole message can be large.
    var name: String {
        switch self {
        case .startRound: "startRound"
        case .startRoundAck: "startRoundAck"
        case .startRoundRefused: "startRoundRefused"
        case .startRoundChecking: "startRoundChecking"
        case .cancelRound: "cancelRound"
        case .roundDeleted: "roundDeleted"
        case .endRequest: "endRequest"
        case .endRound: "endRound"
        case .endAck: "endAck"
        case .streamBatch: "streamBatch"
        case .streamAck: "streamAck"
        case .pins: "pins"
        case .strokes: "strokes"
        case .settings: "settings"
        case .context: "context"
        case .chunk: "chunk"
        case .phoneSettings: "phoneSettings"
        case .puttSession: "puttSession"
        case .sendLog: "sendLog"
        case .strokeChanges: "strokeChanges"
        }
    }
}
