import XCTest
@testable import SpotGolf

final class SyncCodecTests: XCTestCase {

    private let roundID = UUID()

    func testMessageRoundTrips() throws {
        let message = SyncMessage.endRound(EndRound(roundID: roundID, endedAt: Date(timeIntervalSince1970: 1_700_000_000), lastSeq: 41))

        let payload = try SyncCodec.payload(message)

        XCTAssertEqual(payload.keys.sorted(), ["m"])
        XCTAssertEqual(SyncCodec.message(in: payload), message)
    }

    func testStartRoundRefusedRoundTrips() throws {
        let message = SyncMessage.startRoundRefused(StartRoundRefused(roundID: roundID, reason: .missingPermissions([.location, .health])))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testVersionRefusalRoundTrips() throws {
        let message = SyncMessage.startRoundRefused(StartRoundRefused(roundID: roundID, reason: .versionMismatch(watchVersion: "0.4.0")))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testChecksFailedRefusalRoundTrips() throws {
        let failures: [CheckFailure] = [.workoutNotRunning, .sensor("microphone", .notReal), .sensor("deviceMotion", .noData), .noLocation]
        let message = SyncMessage.startRoundRefused(StartRoundRefused(roundID: roundID, reason: .checksFailed(failures)))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testPuttSharingMessagesRoundTrip() throws {
        let settings = SyncMessage.phoneSettings(PhoneSettingsMessage(consentVersion: 1, sharerID: UUID(),
                                                                      equipment: PuttSharing.Equipment(hand: .left, grip: .claw)))
        let notice = SyncMessage.puttSession(PuttSessionNotice(sessionID: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000),
                                                                drillsFinished: 8, size: 80_000_000, hasLocation: true))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(settings)), settings)
        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(notice)), notice)
    }

    func testRoundDeletedRoundTrips() throws {
        let message = SyncMessage.roundDeleted(RoundDeleted(roundID: roundID))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testStartRoundCheckingRoundTrips() throws {
        let message = SyncMessage.startRoundChecking(StartRoundChecking(roundID: roundID))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testRefusalWithOnlyMissingPermissionsIsReadAsBeforeVersionsWereChecked() throws {
        let json = #"{"roundID":"\#(roundID.uuidString)","missing":["motion"]}"#

        let refused = try JSONDecoder().decode(StartRoundRefused.self, from: Data(json.utf8))

        XCTAssertEqual(refused.reason, .missingPermissions([.motion]))
    }

    func testVersionRefusalStillWritesMissingForOlderPhones() throws {
        let data = try JSONEncoder().encode(StartRoundRefused(roundID: roundID, reason: .versionMismatch(watchVersion: "0.4.0")))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(fields["missing"] as? [String], [])
        XCTAssertEqual(fields["watchVersion"] as? String, "0.4.0")
    }

    func testPinsRoundTrip() throws {
        let pin = PinLocation(coordinate: .init(latitude: 39.9, longitude: -105.1),
                              setAt: Date(timeIntervalSince1970: 1_700_000_000))
        let message = SyncMessage.pins(PinsMessage(roundID: roundID, pins: [nil, nil, nil, pin]))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testStreamBatchAndAckRoundTrip() throws {
        let batch = SyncMessage.streamBatch(StreamBatch(roundID: roundID, from: 3, records: Data([0, 1])))
        let ack = SyncMessage.streamAck(StreamAck(roundID: roundID, have: 3))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(batch)), batch)
        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(ack)), ack)
    }

    func testStrokeChangesRoundTrip() throws {
        let stroke = Stroke(coordinate: .init(latitude: 39.9, longitude: -105.1), club: Club.named("5i"),
                            origin: .suggestion(id: UUID()), hitAt: Date(timeIntervalSince1970: 1_700_000_000))
        let message = SyncMessage.strokeChanges(StrokeChanges(roundID: roundID, changes: [
            StrokeChange(number: 1, change: .add(stroke: stroke, holeIndex: 3)),
            StrokeChange(number: 2, change: .setClub(strokeID: stroke.id, clubID: "7i")),
        ]))

        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(message)), message)
    }

    func testStrokesFromBeforeTheWatchChangedStrokesHaveAppliedNone() throws {
        let strokes = StrokesSnapshot(roundID: roundID, version: 4, holes: [[]], appliedWatchChange: 3)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: try SyncCodec.encode(.strokes(strokes)), format: nil) as? [String: Any])
        var inner = try XCTUnwrap((plist["strokes"] as? [String: Any])?["_0"] as? [String: Any])
        inner.removeValue(forKey: "appliedWatchChange")
        plist["strokes"] = ["_0": inner]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        guard case .strokes(let decoded) = try SyncCodec.decode(data) else { return XCTFail("Not strokes") }
        XCTAssertEqual(decoded.appliedWatchChange, 0)
        XCTAssertEqual(decoded.version, 4)
        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(.strokes(strokes))), .strokes(strokes))
    }

    func testSettingsFromBeforeTheWatchAskedAboutStrokesHaveTheDefaultTimeoutAndNoBag() throws {
        let settings = RoundSettingsMessage(roundID: roundID, developerMode: true, greenZone: 20, questionTimeout: 30,
                                            bag: GolfBag(ids: ["dr", "pu"]).sent)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: try SyncCodec.encode(.settings(settings)), format: nil) as? [String: Any])
        var inner = try XCTUnwrap((plist["settings"] as? [String: Any])?["_0"] as? [String: Any])
        inner.removeValue(forKey: "questionTimeout")
        inner.removeValue(forKey: "bag")
        plist["settings"] = ["_0": inner]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        guard case .settings(let decoded) = try SyncCodec.decode(data) else { return XCTFail("Not settings") }
        XCTAssertEqual(decoded, RoundSettingsMessage(roundID: roundID, developerMode: true, greenZone: 20))
        XCTAssertEqual(decoded.questionTimeout, RoundSettingsMessage.defaultQuestionTimeout)
        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(.settings(settings))), .settings(settings))
    }

    func testStartRoundFromBeforeTheWatchAskedAboutStrokesHasTheDefaultTimeoutAndNoBag() throws {
        let start = StartRound(roundID: roundID, date: Date(timeIntervalSince1970: 1_700_000_000), course: Data([1]),
                               pins: [], strokes: StrokesSnapshot(roundID: roundID, version: 0, holes: []),
                               streamBase: 0, version: "0.9.0", questionTimeout: 30, bag: GolfBag(ids: ["dr", "pu"]).sent)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: try SyncCodec.encode(.startRound(start)), format: nil) as? [String: Any])
        var inner = try XCTUnwrap((plist["startRound"] as? [String: Any])?["_0"] as? [String: Any])
        inner.removeValue(forKey: "questionTimeout")
        inner.removeValue(forKey: "bag")
        plist["startRound"] = ["_0": inner]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        guard case .startRound(let decoded) = try SyncCodec.decode(data) else { return XCTFail("Not a start") }
        XCTAssertEqual(decoded.questionTimeout, RoundSettingsMessage.defaultQuestionTimeout)
        XCTAssertEqual(decoded.bag, [])
        guard case .startRound(let full) = try SyncCodec.decode(try SyncCodec.encode(.startRound(start))) else { return XCTFail("Not a start") }
        XCTAssertEqual(full.settings, RoundSettingsMessage(roundID: roundID, developerMode: false, greenZone: HoleShape.chipZoneMargin,
                                                           questionTimeout: 30, bag: GolfBag(ids: ["dr", "pu"]).sent))
    }

    func testTheBagIsSentWithEachClubsYards() {
        let bag = GolfBag(clubs: GolfBag.standard.clubs, distances: [Club.named("dr")!: 251])

        XCTAssertEqual(bag.sent.first, BagClub(clubID: "dr", distance: 251))
        XCTAssertEqual(bag.sent.last, BagClub(clubID: "pu", distance: nil), "The putter has no distance")
        XCTAssertEqual(GolfBag(bag.sent), bag)
        XCTAssertEqual(GolfBag([BagClub(clubID: "7i", distance: 150), BagClub(clubID: "no such club", distance: 1)]).clubs.map(\.id), ["7i"])
    }

    func testSendLogRoundTrips() throws {
        XCTAssertEqual(SyncCodec.message(in: try SyncCodec.payload(.sendLog)), .sendLog)
    }

    func testStartRoundWithNoDeveloperModeHasItOff() throws {
        let start = StartRound(roundID: roundID, date: Date(timeIntervalSince1970: 1_700_000_000), course: Data([1]),
                               pins: [], strokes: StrokesSnapshot(roundID: roundID, version: 0, holes: []),
                               streamBase: 0, version: "0.9.0", developerMode: true)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: try SyncCodec.encode(.startRound(start)), format: nil) as? [String: Any])
        var inner = try XCTUnwrap((plist["startRound"] as? [String: Any])?["_0"] as? [String: Any])
        inner.removeValue(forKey: "developerMode")
        plist["startRound"] = ["_0": inner]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        guard case .startRound(let decoded) = try SyncCodec.decode(data) else { return XCTFail("Not a start") }
        XCTAssertFalse(decoded.developerMode)
        guard case .startRound(let full) = try SyncCodec.decode(try SyncCodec.encode(.startRound(start))) else { return XCTFail("Not a start") }
        XCTAssertTrue(full.developerMode)
    }

    func testStartRoundFromBeforeTheGreenZoneSettingHasTheDefault() throws {
        let start = StartRound(roundID: roundID, date: Date(timeIntervalSince1970: 1_700_000_000), course: Data([1]),
                               pins: [], strokes: StrokesSnapshot(roundID: roundID, version: 0, holes: []),
                               streamBase: 0, version: "0.9.0", greenZone: 25)
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: try SyncCodec.encode(.startRound(start)), format: nil) as? [String: Any])
        var inner = try XCTUnwrap((plist["startRound"] as? [String: Any])?["_0"] as? [String: Any])
        inner.removeValue(forKey: "greenZone")
        plist["startRound"] = ["_0": inner]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)

        guard case .startRound(let decoded) = try SyncCodec.decode(data) else { return XCTFail("Not a start") }
        XCTAssertEqual(decoded.greenZone, HoleShape.chipZoneMargin)
        guard case .startRound(let full) = try SyncCodec.decode(try SyncCodec.encode(.startRound(start))) else { return XCTFail("Not a start") }
        XCTAssertEqual(full.greenZone, 25)
    }

    func testStreamRecordsAreStoredAsRawBytes() throws {
        let records = StreamRecord.data(for: StreamFixtures.fixes(0..<1_000))
        let message = SyncMessage.streamBatch(StreamBatch(roundID: roundID, from: 0, records: records))

        let encoded = try SyncCodec.encode(message)

        // Base64 would add a third; a binary plist adds only a small header
        XCTAssertLessThan(encoded.count, records.count + 500)
    }

    func testEmptyOrUnreadablePayloadHasNoMessage() {
        XCTAssertNil(SyncCodec.message(in: [:]))
        XCTAssertNil(SyncCodec.message(in: ["m": Data([1, 2, 3])]))
        XCTAssertNil(SyncCodec.message(in: ["type": "endRound"]))
    }

    func testSmallMessageIsOnePayload() throws {
        let payloads = try SyncCodec.payloads(for: .cancelRound(CancelRound(roundID: roundID)))

        XCTAssertEqual(payloads.count, 1)
        XCTAssertEqual(SyncCodec.message(in: payloads[0]), .cancelRound(CancelRound(roundID: roundID)))
    }

    func testLargeMessageIsSplitIntoChunksUnderTheLimit() throws {
        let message = largeMessage()

        let payloads = try SyncCodec.payloads(for: message)

        XCTAssertGreaterThan(payloads.count, 1)
        for payload in payloads {
            let data = try XCTUnwrap(payload["m"] as? Data)
            XCTAssertLessThanOrEqual(data.count, SyncCodec.maxMessageBytes)
            guard case .chunk = SyncCodec.message(in: payload) else {
                return XCTFail("Every payload should be a chunk")
            }
        }
    }

    func testChunksJoinInAnyOrder() throws {
        let message = largeMessage()
        let chunks = try SyncCodec.payloads(for: message).compactMap { payload -> SyncChunk? in
            guard case .chunk(let chunk) = SyncCodec.message(in: payload) else { return nil }
            return chunk
        }
        var assembler = ChunkAssembler()

        var results: [SyncMessage] = []
        for chunk in chunks.reversed() {
            if let whole = assembler.add(chunk) {
                results.append(whole)
            }
        }

        XCTAssertEqual(results, [message])
        XCTAssertFalse(assembler.hasTransfers)
    }

    func testRepeatedChunkDoesNotCompleteEarly() throws {
        let chunks = SyncCodec.chunks(of: try SyncCodec.encode(largeMessage()))
        var assembler = ChunkAssembler()

        XCTAssertNil(assembler.add(chunks[0]))
        XCTAssertNil(assembler.add(chunks[0]))
        XCTAssertTrue(assembler.hasTransfers)
    }

    func testUnfinishedTransferIsDroppedAfterMaxAge() throws {
        let chunks = SyncCodec.chunks(of: try SyncCodec.encode(largeMessage()))
        let start = Date()
        var assembler = ChunkAssembler()
        XCTAssertNil(assembler.add(chunks[0], now: start))

        // The rest arrive too late: the first chunk is gone, so the message never completes
        for chunk in chunks.dropFirst() {
            XCTAssertNil(assembler.add(chunk, now: start.addingTimeInterval(ChunkAssembler.maxAge + 1)))
        }
    }

    /// A stream batch too large for one message.
    private func largeMessage() -> SyncMessage {
        var random = SystemRandomNumberGenerator()
        let bytes = (0..<150_000).map { _ in UInt8.random(in: 0...255, using: &random) }
        return .streamBatch(StreamBatch(roundID: roundID, from: 0, records: Data(bytes)))
    }
}
