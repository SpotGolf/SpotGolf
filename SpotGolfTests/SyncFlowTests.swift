import XCTest
import CoreLocation
import CourseDataSwift
@testable import SpotGolf

/// A phone and a watch talking through fake transports: every flow in the messaging plan,
/// with lost, repeated, late, and out-of-order messages.
@MainActor
final class SyncFlowTests: XCTestCase {

    private var pair: SyncPair!

    override func setUp() async throws {
        try await super.setUp()
        pair = SyncPair()
    }

    override func tearDown() async throws {
        pair.cleanUp()
        pair = nil
        try await super.tearDown()
    }

    private func phoneRound(_ id: UUID) -> Round? { pair.phoneRounds.round(id) }
    private func watchRound(_ id: UUID) -> Round? { pair.watchRounds.round(id) }

    private func locations(_ seconds: Range<Int>, from start: Date = StreamFixtures.start) -> [CLLocation] {
        seconds.map { second in
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 39.95545, longitude: -105.0422),
                       altitude: 1620, horizontalAccuracy: 5, verticalAccuracy: 3,
                       timestamp: start.addingTimeInterval(TimeInterval(second)))
        }
    }

    // MARK: - Start round

    func testStartRoundBecomesActiveWhenWatchConfirms() throws {
        let id = pair.startRound()

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
        let watch = try XCTUnwrap(watchRound(id))
        XCTAssertEqual(watch.status, .active)
        XCTAssertEqual(watch.course.name, "Test Course")
        XCTAssertEqual(watch.playingHoleIndex, 0)
        XCTAssertEqual(pair.watchAppLaunches, 1)
    }

    func testStartWithARoundInProgressAddsNoRound() {
        let id = pair.startRound()

        let second = pair.phone.startRound(courseSelection: .test)

        XCTAssertEqual(second, id)
        XCTAssertEqual(pair.phoneRounds.rounds.count, 1)
    }

    func testStartWaitsForUnreachableWatchThenSendsWhenReachable() {
        pair.setReachable(false)

        let id = pair.startRound()

        XCTAssertEqual(phoneRound(id)?.status, .starting)
        XCTAssertEqual(pair.phone.startState, .waiting)
        XCTAssertNil(watchRound(id))

        pair.setReachable(true)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.status, .active)
    }

    func testStartTimesOutThenRetryWorks() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05)
        pair.setReachable(false)
        let id = pair.startRound()

        let timedOut = expectation(description: "start timed out")
        Task { @MainActor in
            while pair.phone.startState != .timedOut {
                try? await Task.sleep(for: .milliseconds(10))
            }
            timedOut.fulfill()
        }
        wait(for: [timedOut], timeout: 2)
        XCTAssertEqual(phoneRound(id)?.status, .starting)

        // Timed out, the phone still sends the start when the watch becomes reachable
        pair.setReachable(true)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
        XCTAssertEqual(pair.watchAppLaunches, 1)
    }

    func testStartKeepsBeingSentAfterTimeout() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05, retryDelay: 0.02)
        // Sends fail without a reachability change, so only the retry timer can send again
        pair.phoneTransport.dropsSends = true
        let id = pair.startRound()

        let timedOut = expectation(description: "start timed out")
        Task { @MainActor in
            while pair.phone.startState != .timedOut {
                try? await Task.sleep(for: .milliseconds(10))
            }
            timedOut.fulfill()
        }
        wait(for: [timedOut], timeout: 2)
        let sentBeforeFix = pair.phoneTransport.sentMessages { if case .startRound = $0 { return true } else { return nil } }.count
        XCTAssertGreaterThan(sentBeforeFix, 1)

        pair.phoneTransport.dropsSends = false

        let active = expectation(description: "round active")
        Task { @MainActor in
            while phoneRound(id)?.status != .active {
                try? await Task.sleep(for: .milliseconds(10))
            }
            active.fulfill()
        }
        wait(for: [active], timeout: 2)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(pair.watchAppLaunches, 1)
    }

    func testRetryAfterTimeoutRelaunchesTheWatchApp() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05)
        pair.setReachable(false)
        let id = pair.startRound()

        let timedOut = expectation(description: "start timed out")
        Task { @MainActor in
            while pair.phone.startState != .timedOut {
                try? await Task.sleep(for: .milliseconds(10))
            }
            timedOut.fulfill()
        }
        wait(for: [timedOut], timeout: 2)

        pair.phone.retryStart(id)
        XCTAssertEqual(pair.watchAppLaunches, 2)
        XCTAssertEqual(pair.phone.startState, .waiting)

        pair.setReachable(true)
        XCTAssertEqual(phoneRound(id)?.status, .active)
    }

    func testCancelAfterTimeoutStopsTheResends() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05, retryDelay: 0.02)
        pair.phoneTransport.dropsSends = true
        let id = pair.startRound()

        let timedOut = expectation(description: "start timed out")
        Task { @MainActor in
            while pair.phone.startState != .timedOut {
                try? await Task.sleep(for: .milliseconds(10))
            }
            timedOut.fulfill()
        }
        wait(for: [timedOut], timeout: 2)

        pair.phone.cancelStart(id)
        let sentAtCancel = pair.phoneTransport.sent.count

        let waited = expectation(description: "past several retry delays")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            waited.fulfill()
        }
        wait(for: [waited], timeout: 2)
        XCTAssertNil(phoneRound(id))
        XCTAssertEqual(pair.phoneTransport.sent.count, sentAtCancel)
    }

    func testLostReplyToStartIsCoveredByTheWatchsOwnConfirmation() {
        pair.phoneTransport.dropsReplies = true

        let id = pair.startRound()

        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
    }

    func testWatchOnAnotherVersionRefusesTheRound() {
        pair.watch.version = "0.4.0"

        let id = pair.startRound()

        XCTAssertEqual(phoneRound(id)?.status, .starting)
        XCTAssertEqual(pair.phone.startState, .needsWatchUpdate(watchVersion: "0.4.0"))
        XCTAssertNil(watchRound(id))
    }

    func testRetryAfterUpdatingTheWatchStartsTheRound() {
        pair.watch.version = "0.4.0"
        let id = pair.startRound()
        XCTAssertEqual(pair.phone.startState, .needsWatchUpdate(watchVersion: "0.4.0"))

        pair.watch.version = pair.phone.version
        pair.phone.retryStart(id)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
    }

    func testVersionIsCheckedBeforeTheChecks() {
        pair.watch.version = "0.4.0"
        let checks = FakeChecks(on: pair.watch, result: .failed(.missingPermissions([.motion])))

        let id = pair.startRound()

        XCTAssertEqual(pair.phone.startState, .needsWatchUpdate(watchVersion: "0.4.0"))
        XCTAssertEqual(checks.runs, 0)
    }

    func testWatchMissingPermissionsRefusesTheRound() {
        _ = FakeChecks(on: pair.watch, result: .failed(.missingPermissions([.motion, .health])))

        let id = pair.startRound()

        XCTAssertEqual(phoneRound(id)?.status, .starting)
        XCTAssertEqual(pair.phone.startState, .needsPermissions([.motion, .health]))
        XCTAssertNil(watchRound(id))
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))
    }

    func testRetryAfterGrantingPermissionsStartsTheRound() {
        let checks = FakeChecks(on: pair.watch, result: .failed(.missingPermissions([.location])))
        let id = pair.startRound()
        XCTAssertEqual(pair.phone.startState, .needsPermissions([.location]))

        // A refused round waits for the user, even when the watch comes back in range
        checks.result = .passed
        pair.setReachable(false)
        pair.setReachable(true)
        XCTAssertEqual(phoneRound(id)?.status, .starting)

        pair.phone.retryStart(id)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
    }

    func testRefusedStartDoesNotTimeOut() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05)
        _ = FakeChecks(on: pair.watch, result: .failed(.missingPermissions([.motion])))
        let id = pair.startRound()

        waitPast(0.15)

        XCTAssertEqual(pair.phone.startState, .needsPermissions([.motion]))
    }

    func testRoundAlreadyRecordingIsConfirmedWithoutChecks() {
        let id = pair.startRound()
        XCTAssertEqual(watchRound(id)?.status, .active)
        let checks = FakeChecks(on: pair.watch, result: .failed(.missingPermissions([.motion])))

        // A repeat of the same start, after its confirmation was lost
        pair.phoneRounds.update(id) { $0.status = .starting }
        pair.phone.retryStart(id)

        XCTAssertEqual(checks.runs, 0)
        XCTAssertEqual(phoneRound(id)?.status, .active)
    }

    // MARK: - Pre-round checks

    func testRoundStartsOnceTheChecksPass() {
        let checks = FakeChecks(on: pair.watch)

        let id = pair.startRound()

        XCTAssertEqual(pair.phone.startState, .checking)
        XCTAssertNil(watchRound(id), "the watch takes the round only once the checks pass")
        XCTAssertEqual(checks.runs, 1)

        checks.finish(id, .passed)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertNil(pair.phone.startState)
    }

    func testFailedChecksRefuseWithWhatFailedAndRetryRunsThemAgain() {
        let checks = FakeChecks(on: pair.watch)
        let id = pair.startRound()
        let failures: [CheckFailure] = [.sensor("microphone", .notReal), .noLocation]

        checks.finish(id, .failed(.checksFailed(failures)))

        XCTAssertEqual(pair.phone.startState, .checksFailed(failures))
        XCTAssertEqual(phoneRound(id)?.status, .starting)
        XCTAssertNil(watchRound(id))

        checks.result = .passed
        pair.phone.retryStart(id)

        XCTAssertEqual(checks.runs, 2)
        XCTAssertEqual(phoneRound(id)?.status, .active)
    }

    func testCheckingKeepsSendingTheStartWithoutTimingOut() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05, retryDelay: 0.02)
        let checks = FakeChecks(on: pair.watch)
        let id = pair.startRound()

        waitPast(0.15)

        XCTAssertEqual(pair.phone.startState, .checking)
        let starts = pair.phoneTransport.sentMessages { if case .startRound = $0 { return true } else { return nil } }.count
        XCTAssertGreaterThan(starts, 2)
        XCTAssertEqual(checks.runs, 1, "a start while the checks run does not start them again")
    }

    func testLostAckIsPickedUpByTheNextStart() {
        pair.cleanUp()
        pair = SyncPair(startTimeout: 0.05, retryDelay: 0.02)
        let checks = FakeChecks(on: pair.watch)
        let id = pair.startRound()

        pair.watchTransport.dropsSends = true
        checks.finish(id, .passed)
        pair.watchTransport.dropsSends = false
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(pair.phone.startState, .checking)

        let active = expectation(description: "round active")
        Task { @MainActor in
            while phoneRound(id)?.status != .active {
                try? await Task.sleep(for: .milliseconds(10))
            }
            active.fulfill()
        }
        wait(for: [active], timeout: 2)
        XCTAssertEqual(checks.runs, 1)
    }

    private func waitPast(_ seconds: TimeInterval) {
        let waited = expectation(description: "waited")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            waited.fulfill()
        }
        wait(for: [waited], timeout: 2)
    }

    /// The watch starts the round, but both its reply and its own confirmation are lost.
    private func startRoundLosingConfirmation() -> UUID {
        pair.phoneTransport.dropsReplies = true
        pair.watchTransport.dropsSends = true
        let id = pair.startRound()
        pair.phoneTransport.dropsReplies = false
        pair.watchTransport.dropsSends = false
        return id
    }

    func testRepeatedStartIsSafe() {
        let id = startRoundLosingConfirmation()
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(phoneRound(id)?.status, .starting)

        pair.phone.retryStart(id)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(pair.watchRounds.rounds.count, 1)
    }

    func testCancelDeletesRoundTheWatchDidStart() {
        let id = startRoundLosingConfirmation()
        XCTAssertNotNil(watchRound(id))

        pair.phone.cancelStart(id)

        XCTAssertNil(phoneRound(id))
        XCTAssertNil(watchRound(id))
        XCTAssertNil(pair.phone.startState)
    }

    func testCancelReachesWatchThroughQueueWhenUnreachable() {
        let id = startRoundLosingConfirmation()
        pair.setReachable(false)

        pair.phone.cancelStart(id)
        XCTAssertNotNil(watchRound(id))

        pair.phoneTransport.deliverQueued()
        XCTAssertNil(watchRound(id))
    }

    func testLargeCourseIsSentInChunks() throws {
        let selection = try largeSelection()

        let id = pair.startRound(selection)

        let chunks = pair.phoneTransport.sentMessages { message -> SyncChunk? in
            if case .chunk(let chunk) = message { return chunk }
            return nil
        }
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(watchRound(id)?.course.name, selection.course.name)
        XCTAssertEqual(phoneRound(id)?.status, .active)
    }

    func testLostChunkMeansNoConfirmationUntilRetry() throws {
        let selection = try largeSelection()

        pair.phoneTransport.holdsSends = true
        let id = pair.startRound(selection)
        XCTAssertGreaterThan(pair.phoneTransport.heldCount, 1)
        pair.phoneTransport.discardHeld(at: 0)
        pair.phoneTransport.releaseHeld(reversed: true)

        XCTAssertNil(watchRound(id))
        XCTAssertEqual(phoneRound(id)?.status, .starting)

        pair.phoneTransport.holdsSends = false
        pair.phone.retryStart(id)

        XCTAssertEqual(phoneRound(id)?.status, .active)
    }

    func testStartEndsAnotherRoundStillRecordingOnWatch() {
        let old = pair.watchRounds.startRound(courseSelection: .test).id
        // The watch can't send, so its stream for the round the phone doesn't know stays put
        pair.watchTransport.isReachable = false
        pair.watch.record(locations(0..<3))

        let id = pair.startRound()

        XCTAssertEqual(watchRound(old)?.status, .ended)
        XCTAssertEqual(watchRound(old)?.lastSeq, 2)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(pair.watchRounds.activeRound?.id, id)
    }

    func testResumedRoundContinuesStreamIndexes() throws {
        let id = pair.startRound()
        pair.watch.record(locations(0..<5))
        pair.phone.endRound(id)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
        // Fully acknowledged, so the watch deleted its copy
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))

        pair.phone.resumeRound(id)
        pair.watch.record(locations(10..<13))

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.streamBase, 5)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 8)
    }

    // MARK: - Stream

    func testFixesStreamToPhoneAsRecorded() {
        let id = pair.startRound()

        pair.watch.record(locations(0..<10))

        XCTAssertEqual(pair.phoneStreams.records(for: id), pair.watchStreams.records(for: id))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 10)
        XCTAssertEqual(pair.watch.sender.cursors[id], 10)
    }

    func testRecordsWhileUnreachableCatchUpOnReconnect() {
        let id = pair.startRound()
        pair.setReachable(false)

        pair.watch.record(locations(0..<100))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 0)

        pair.setReachable(true)

        XCTAssertEqual(pair.phoneStreams.count(for: id), 100)
    }

    func testLargeBacklogIsSentInCappedBatches() {
        let id = pair.startRound()
        pair.setReachable(false)
        pair.watch.record(locations(0..<5_000))

        pair.setReachable(true)

        XCTAssertEqual(pair.phoneStreams.count(for: id), 5_000)
        let batches = pair.watchTransport.sentMessages { message -> StreamBatch? in
            if case .streamBatch(let batch) = message, !batch.records.isEmpty { return batch }
            return nil
        }
        XCTAssertGreaterThanOrEqual(batches.count, 4)
        XCTAssertTrue(batches.allSatisfy { $0.records.count <= StreamSender.maxBatchBytes })
    }

    func testLostBatchIsSentAgain() {
        let id = pair.startRound()
        pair.watchTransport.dropsSends = true
        pair.watch.record(locations(0..<5))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 0)

        pair.watchTransport.dropsSends = false
        pair.watch.record(locations(5..<6))

        XCTAssertEqual(pair.phoneStreams.records(for: id), pair.watchStreams.records(for: id))
    }

    func testLostReplyIsSentAgainAndOverlapIsSkipped() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<2))
        pair.watchTransport.dropsReplies = true
        pair.watch.record(locations(2..<5))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
        XCTAssertEqual(pair.watch.sender.cursors[id], 2)

        pair.watchTransport.dropsReplies = false
        pair.watch.record(locations(5..<6))

        XCTAssertEqual(pair.phoneStreams.count(for: id), 6)
        XCTAssertEqual(pair.phoneStreams.records(for: id), pair.watchStreams.records(for: id))
    }

    func testGapIsDiscardedAndFixedInOneRoundTrip() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<10))
        // The phone loses records it had already acknowledged
        pair.phoneStreams.truncate(id, to: 4)

        pair.watch.record(locations(10..<11))

        let batches = pair.watchTransport.sentMessages { message -> StreamBatch? in
            if case .streamBatch(let batch) = message { return batch }
            return nil
        }
        XCTAssertEqual(batches.suffix(2).map(\.from), [10, 4])
        XCTAssertEqual(pair.phoneStreams.records(for: id), pair.watchStreams.records(for: id))
    }

    func testPhoneRejectsBatchAfterGap() {
        let id = pair.phoneRounds.startRound(courseSelection: .test).id
        let batch = StreamBatch(roundID: id, from: 5, records: StreamRecord.data(for: StreamFixtures.fixes(5..<8)))

        let ack = pair.phone.receiver.receive(batch)

        XCTAssertEqual(ack, StreamAck(roundID: id, have: 0))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 0)
    }

    func testRelaunchedWatchLearnsWhereToContinue() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<5))

        // A relaunch loses the cursor; the empty batch asks the phone for it
        let relaunched = WatchSync(sync: pair.watchSync, rounds: pair.watchRounds, streams: pair.watchStreams)
        XCTAssertNil(relaunched.sender.cursors[id])
        relaunched.sender.pump()

        XCTAssertEqual(relaunched.sender.cursors[id], 5)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
    }

    func testPhoneReachabilityTellsWatchWhereToContinue() {
        let id = pair.startRound()
        pair.watchTransport.dropsSends = true
        pair.watch.record(locations(0..<3))
        pair.watchTransport.dropsSends = false
        XCTAssertEqual(pair.phoneStreams.count(for: id), 0)

        // No new fix, but the phone's message restarts the watch's sending
        pair.phoneTransport.isReachable = false
        pair.phoneTransport.isReachable = true

        XCTAssertEqual(pair.phoneStreams.count(for: id), 3)
    }

    func testStreamForRoundPhoneDoesNotKnowIsDeleted() {
        let id = pair.watchRounds.startRound(courseSelection: .test).id

        pair.watch.record(locations(0..<3))

        XCTAssertFalse(pair.watchStreams.hasStream(for: id))
    }

    // MARK: - Log chunks

    /// The watch's chunk sender and the phone's receiver, each with its own log in a temporary folder.
    private struct LogPair {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let watchFile: LogFile
        let phoneFile: LogFile
        let sender: LogChunkSender
        let receiver: LogChunkReceiver
        let defaults: UserDefaults

        @MainActor
        init(_ pair: SyncPair) {
            watchFile = LogFile(directory: folder.appendingPathComponent("watch"), maxFileBytes: LogChunkSender.maxFileBytes, keptFiles: 0)
            phoneFile = LogFile(directory: folder.appendingPathComponent("phone"))
            sender = LogChunkSender(file: watchFile, transport: pair.watchTransport,
                                    outbox: folder.appendingPathComponent("outbox"))
            defaults = UserDefaults(suiteName: UUID().uuidString)!
            let receiver = LogChunkReceiver(file: phoneFile, defaults: defaults)
            self.receiver = receiver
            let sender = sender
            pair.phoneSync.fileHandler = { url, metadata in
                guard let name = metadata[LogChunk.FileKey.chunk] as? String else { return }
                receiver.receive(url, name: name)
            }
            pair.watchSync.fileTransferFinished = { metadata, error in
                sender.transferFinished(metadata, error: error)
            }
            pair.watch.onSendLog = { sender.closeChunk() }
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }

        func line(_ message: String, roundID: UUID? = nil) -> LogLine {
            LogLine(timestamp: StreamFixtures.start, device: .watch, level: .notice, category: "sensors",
                    roundID: roundID, message: message)
        }

        var phoneText: String {
            String(decoding: phoneFile.allData(), as: UTF8.self)
        }
    }

    func testWatchLogChunkReachesThePhoneLog() {
        let logs = LogPair(pair)
        defer { logs.remove() }
        let id = UUID()
        logs.watchFile.write(logs.line("outside"))
        logs.watchFile.write(logs.line("in the round", roundID: id))

        logs.sender.closeChunk()
        XCTAssertEqual(logs.sender.chunks().count, 1)
        pair.watchTransport.deliverFiles()

        XCTAssertEqual(logs.phoneText, [logs.line("outside"), logs.line("in the round", roundID: id)]
            .map { $0.text + "\n" }.joined())
        XCTAssertTrue(logs.sender.chunks().isEmpty, "Deleted once it arrived")
        XCTAssertEqual(logs.watchFile.currentSize, 0)
    }

    func testChunksArriveInTheOrderTheyWereMade() {
        let logs = LogPair(pair)
        defer { logs.remove() }
        logs.watchFile.write(logs.line("first"))
        logs.sender.closeChunk(now: StreamFixtures.start)
        logs.watchFile.write(logs.line("second"))
        logs.sender.closeChunk(now: StreamFixtures.start.addingTimeInterval(60))

        pair.watchTransport.deliverFiles()

        XCTAssertEqual(logs.phoneText, logs.line("first").text + "\n" + logs.line("second").text + "\n")
    }

    func testPhoneAskingForTheLogClosesTheWatchChunk() {
        let logs = LogPair(pair)
        defer { logs.remove() }
        logs.watchFile.write(logs.line("waiting"))

        pair.phoneSync.queue(.sendLog)
        pair.phoneTransport.deliverQueued()
        pair.watchTransport.deliverFiles()

        XCTAssertEqual(logs.phoneText, logs.line("waiting").text + "\n")
    }

    func testChunkStillInTheOutboxGoesAgainAtLaunchUnlessOnItsWay() {
        let logs = LogPair(pair)
        defer { logs.remove() }
        logs.watchFile.write(logs.line("before the kill"))
        logs.sender.closeChunk()
        XCTAssertEqual(pair.watchTransport.outstandingFileTransfers.count, 1)

        // The system still has the transfer: it is not sent again
        LogChunkSender(file: logs.watchFile, transport: pair.watchTransport, outbox: logs.sender.outbox).recoverAtLaunch()
        XCTAssertEqual(pair.watchTransport.outstandingFileTransfers.count, 1)

        // The system lost it: it goes again
        let fresh = FakeTransport()
        LogChunkSender(file: logs.watchFile, transport: fresh, outbox: logs.sender.outbox).recoverAtLaunch()
        XCTAssertEqual(fresh.outstandingFileTransfers.map { $0[LogChunk.FileKey.chunk] as? String },
                       [logs.sender.chunks().first?.lastPathComponent])
    }

    func testDeveloperModeSettingReachesTheWatch() {
        let pair = SyncPair(startTimeout: 0.05)
        defer { UserDefaults.standard.removeObject(forKey: WatchSync.developerModeKey) }
        XCTAssertFalse(WatchSync.developerMode, "Off until the phone says otherwise")
        pair.phone.developerMode = { true }

        pair.startRound()

        XCTAssertTrue(WatchSync.developerMode)
    }

    func testGreenZoneSettingReachesTheWatch() {
        let pair = SyncPair(startTimeout: 0.05)
        defer { UserDefaults.standard.removeObject(forKey: WatchSync.greenZoneKey) }
        XCTAssertEqual(WatchSync.greenZone, HoleShape.chipZoneMargin, "The default until the phone says")
        pair.phone.greenZone = { 20 }

        pair.startRound()

        XCTAssertEqual(WatchSync.greenZone, 20)
    }

    func testWatchQuestionTimeoutAndBagReachTheWatchWithTheRound() {
        let pair = SyncPair(startTimeout: 0.05)
        defer {
            UserDefaults.standard.removeObject(forKey: WatchSync.questionTimeoutKey)
            UserDefaults.standard.removeObject(forKey: WatchSync.bagKey)
        }
        XCTAssertEqual(WatchSync.questionTimeout, RoundSettingsMessage.defaultQuestionTimeout, "The default until the phone says")
        XCTAssertEqual(WatchSync.bag, GolfBag(clubs: []), "No bag until the phone sends one")
        let bag = GolfBag(clubs: GolfBag.standard.clubs, distances: [Club.named("7i")!: 152])
        pair.phone.questionTimeout = { 20 }
        pair.phone.bag = { bag }

        pair.startRound()

        XCTAssertEqual(WatchSync.questionTimeout, 20)
        XCTAssertEqual(WatchSync.bag, bag)
        XCTAssertEqual(WatchSync.bag.distance(of: Club.named("7i")!), 152)
        XCTAssertTrue(WatchSync.bag.clubs.contains { $0.kind == .putter })
    }

    func testAChangedTimeoutOrBagReachesTheWatchWhenTheRoundIsOpened() {
        let pair = SyncPair(startTimeout: 0.05)
        defer {
            for key in [WatchSync.questionTimeoutKey, WatchSync.bagKey, WatchSync.greenZoneKey, WatchSync.developerModeKey] {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        var received: [RoundSettingsMessage] = []
        pair.watch.onSettings = { received.append($0) }
        let id = pair.startRound()
        let bag = GolfBag(ids: ["dr", "7i", "pu"])
        pair.phone.questionTimeout = { 5 }
        pair.phone.bag = { bag }

        pair.phone.sendSettings()

        XCTAssertEqual(WatchSync.questionTimeout, 5)
        XCTAssertEqual(WatchSync.bag, bag)
        XCTAssertEqual(received, [RoundSettingsMessage(roundID: id, developerMode: false, greenZone: HoleShape.chipZoneMargin,
                                                       questionTimeout: 5, bag: bag.sent)])
    }

    func testSettingsSentWhenTheRoundIsOpenedReachTheWatch() {
        let pair = SyncPair(startTimeout: 0.05)
        defer {
            UserDefaults.standard.removeObject(forKey: WatchSync.greenZoneKey)
            UserDefaults.standard.removeObject(forKey: WatchSync.developerModeKey)
        }
        var received: [RoundSettingsMessage] = []
        pair.watch.onSettings = { received.append($0) }
        let id = pair.startRound()
        XCTAssertEqual(WatchSync.greenZone, HoleShape.chipZoneMargin)
        pair.phone.greenZone = { 20 }
        pair.phone.developerMode = { true }

        pair.phone.sendSettings()

        XCTAssertEqual(WatchSync.greenZone, 20)
        XCTAssertTrue(WatchSync.developerMode)
        XCTAssertEqual(received, [RoundSettingsMessage(roundID: id, developerMode: true, greenZone: 20)])
    }

    func testSettingsForAnotherRoundAreIgnored() {
        let pair = SyncPair(startTimeout: 0.05)
        defer { UserDefaults.standard.removeObject(forKey: WatchSync.greenZoneKey) }
        var received = 0
        pair.watch.onSettings = { _ in received += 1 }
        pair.startRound()

        pair.phoneSync.send(.settings(RoundSettingsMessage(roundID: UUID(), developerMode: true, greenZone: 40)))

        XCTAssertEqual(WatchSync.greenZone, HoleShape.chipZoneMargin)
        XCTAssertEqual(received, 0)
    }

    // MARK: - Putt Data Sharing

    func testPuttSharingSettingsReachTheWatch() throws {
        let pair = SyncPair()
        defer { UserDefaults.standard.removeObject(forKey: WatchSync.phoneSettingsKey) }
        var received: [PhoneSettingsMessage] = []
        pair.watch.onPhoneSettings = { received.append($0) }
        let settings = PhoneSettingsMessage(consentVersion: 1, sharerID: UUID(), equipment: PuttSharing.Equipment(ball: .soft))

        pair.phoneSync.queue(.phoneSettings(settings))
        pair.phoneTransport.deliverQueued()

        XCTAssertEqual(received, [settings])
        XCTAssertEqual(WatchSync.phoneSettings, settings, "Kept for the next launch")
    }

    func testAFinishedSessionsNoticeReachesThePhone() {
        let pair = SyncPair()
        var received: [PuttSessionNotice] = []
        pair.phone.onPuttSession = { received.append($0) }
        let notice = PuttSessionNotice(sessionID: UUID(), date: Date(), drillsFinished: 2, size: 5, hasLocation: false)

        pair.watchSync.queue(.puttSession(notice))
        pair.watchTransport.deliverQueued()

        XCTAssertEqual(received, [notice])
    }

    func testAFileReachesThePhoneAndTheWatchHearsItArrived() throws {
        let pair = SyncPair()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("session".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var arrived: [(Data?, String?)] = []
        var finished: [String?] = []
        pair.phoneSync.fileHandler = { url, metadata in
            arrived.append((try? Data(contentsOf: url), metadata[PuttSharing.FileKey.sessionID] as? String))
        }
        pair.watchSync.fileTransferFinished = { metadata, error in
            XCTAssertNil(error)
            finished.append(metadata[PuttSharing.FileKey.sessionID] as? String)
        }

        pair.watchSync.transport.transferFile(file, metadata: [PuttSharing.FileKey.sessionID: "abc"])
        XCTAssertEqual(pair.watchSync.transport.outstandingFileTransfers.count, 1)
        pair.watchTransport.deliverFiles()

        XCTAssertEqual(arrived.map(\.0), [Data("session".utf8)])
        XCTAssertEqual(arrived.map(\.1), ["abc"])
        XCTAssertEqual(finished, ["abc"])
        XCTAssertEqual(pair.watchSync.transport.outstandingFileTransfers.count, 0)
    }

    func testRoundDeletedOnThePhoneReachesTheWatch() {
        let pair = SyncPair(startTimeout: 0.05)
        let id = pair.startRound()
        pair.phone.endRound(id)
        var deleted: [UUID] = []
        pair.watch.onRoundDeleted = { deleted.append($0) }
        pair.phoneTransport.isReachable = false

        pair.phoneRounds.deleteRound(id)
        pair.phoneTransport.isReachable = true
        pair.phoneTransport.deliverQueued()

        XCTAssertEqual(deleted, [id])
    }

    func testCancelledRoundReachesTheWatchAsDeleted() {
        let pair = SyncPair(startTimeout: 0.05)
        pair.phoneTransport.isReachable = false
        let id = pair.startRound()
        var deleted: [UUID] = []
        pair.watch.onRoundDeleted = { deleted.append($0) }

        pair.phone.cancelStart(id)
        pair.phoneTransport.isReachable = true
        pair.phoneTransport.deliverQueued()

        XCTAssertEqual(Set(deleted), [id])
    }

    func testWatchPruningItsOwnRoundsDeletesNoCapture() {
        let pair = SyncPair(startTimeout: 0.05)
        let id = pair.startRound()
        var deleted: [UUID] = []
        pair.watch.onRoundDeleted = { deleted.append($0) }

        pair.watchRounds.deleteRound(id)
        pair.watchTransport.deliverQueued()

        XCTAssertEqual(deleted, [])
    }

    // MARK: - Swings

    func testSwingReachesThePhoneInTheStream() {
        let id = pair.startRound()
        let swing = StrokeSuggestion.swing(at: StreamFixtures.start.addingTimeInterval(2.5), peakG: 13)
        pair.watch.record(locations(0..<3))
        pair.watch.record(swing)
        pair.watch.record(locations(3..<5))

        XCTAssertEqual(pair.phoneStreams.swings(for: id), [swing])
    }

    /// The GPS path from hole 1's tee to its green, then to hole 2's tee.
    private func pathToSecondTee() -> [CLLocation] {
        var seconds: TimeInterval = 0
        func at(_ north: Double, _ east: Double) -> CLLocation {
            defer { seconds += 1 }
            let point = PathCourse.coordinate(north: north, east: east)
            return CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.lat, longitude: point.lon),
                              altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 3,
                              timestamp: StreamFixtures.start.addingTimeInterval(seconds))
        }
        var path: [CLLocation] = []
        path += (0..<30).map { _ in at(0, 0) }                            // tee 1
        path += stride(from: 2.0, through: 300, by: 2).map { at($0, 0) }  // walk to green 1
        path += (0..<60).map { _ in at(300, 0) }                          // putting
        path += stride(from: 2.0, through: 60, by: 2).map { at(300, $0) } // walk to tee 2
        path += (0..<30).map { _ in at(300, 60) }                         // tee 2
        return path
    }

    // MARK: - End round: phone starts it

    func testPhoneEndWaitsForStreamThenEnds() {
        let id = pair.startRound()
        pair.watchTransport.dropsSends = true
        pair.watch.record(locations(0..<5))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 0)

        pair.phone.endRound(id)

        XCTAssertEqual(watchRound(id)?.status, .ended)
        XCTAssertEqual(phoneRound(id)?.status, .ending)
        XCTAssertEqual(phoneRound(id)?.lastSeq, 4)

        pair.watchTransport.dropsSends = false
        pair.watch.sender.pump()

        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))
    }

    func testPhoneEndWithNoRecordsEndsAtOnce() {
        let id = pair.startRound()

        pair.phone.endRound(id)

        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertNil(phoneRound(id)?.lastSeq)
    }

    func testPhoneEndDropsWatchRecordsAfterEndTime() {
        let id = pair.startRound()
        let now = Date()
        pair.watch.record(locations(-5..<0, from: now))
        // The watch keeps recording past the phone's end time before it hears about it
        pair.phoneTransport.dropsSends = true
        pair.phone.endRound(id)
        pair.watch.record(locations(30..<35, from: now))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 10)

        pair.phoneTransport.dropsSends = false
        pair.setReachable(false)
        pair.setReachable(true)

        XCTAssertEqual(watchRound(id)?.lastSeq, 4)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
    }

    func testPhoneEndReachesUnreachableWatchThroughQueueAndCanBeForced() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<3))
        pair.setReachable(false)
        pair.watch.record(locations(3..<6))

        pair.phone.endRound(id)
        XCTAssertEqual(phoneRound(id)?.status, .ending)

        pair.phone.forceEnd(id)
        XCTAssertEqual(phoneRound(id)?.status, .ended)

        // The watch gets the end later; its remaining records up to the end time still arrive
        pair.phoneTransport.deliverQueued()
        XCTAssertEqual(watchRound(id)?.status, .ended)
        pair.setReachable(true)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 6)
    }

    func testRepeatedEndRequestGetsTheSameLastSeq() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<4))
        pair.phone.endRound(id)
        let request = EndRequest(roundID: id, endedAt: phoneRound(id)!.endedAt!)

        var replies: [SyncMessage] = []
        pair.phoneSync.send(.endRequest(request), reply: { replies.append($0) })
        pair.phoneSync.send(.endRequest(request), reply: { replies.append($0) })

        XCTAssertEqual(replies, Array(repeating: .endAck(EndAck(roundID: id, lastSeq: 3)), count: 2))
    }

    // MARK: - End round: watch starts it

    func testWatchEndTellsPhoneLastSeqAndPhoneDrains() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<3))
        pair.watchTransport.holdsSends = true
        pair.watch.record(locations(3..<6))

        pair.watch.endRound()

        XCTAssertEqual(watchRound(id)?.status, .ended)
        XCTAssertEqual(watchRound(id)?.lastSeq, 5)
        pair.watchTransport.holdsSends = false
        pair.watchTransport.releaseHeld(reversed: true)

        XCTAssertEqual(watchRound(id)?.endConfirmed, true)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 6)
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))
    }

    func testWatchEndAtAnEarlierTimeDropsTheRecordsAfterIt() {
        let id = pair.startRound()
        let now = Date()
        pair.setReachable(false)
        pair.watch.record(locations(-10..<0, from: now))
        let endedAt = now.addingTimeInterval(-5.5)

        pair.watch.endRound(at: endedAt)

        XCTAssertEqual(watchRound(id)?.lastSeq, 4)
        XCTAssertEqual(watchRound(id)?.endedAt, endedAt)
        pair.setReachable(true)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(phoneRound(id)?.endedAt, endedAt)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
    }

    func testWatchEndAtAnEarlierTimeHidesRecordsThePhoneAlreadyHas() {
        let id = pair.startRound()
        let now = Date()
        pair.watch.record(locations(-10..<0, from: now))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 10)
        let endedAt = now.addingTimeInterval(-5.5)

        pair.watch.endRound(at: endedAt)

        XCTAssertEqual(watchRound(id)?.lastSeq, 4)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(phoneRound(id)?.endedAt, endedAt)
        XCTAssertEqual(pair.phoneStreams.points(for: id, until: endedAt).count, 5)
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))
    }

    func testEndedRoundIsUnsentUntilThePhoneHasAllOfIt() {
        let id = pair.startRound()
        XCTAssertNil(pair.watch.unsentRound)
        pair.setReachable(false)
        pair.watch.record(locations(0..<3))

        pair.watch.endRound()

        XCTAssertEqual(pair.watch.unsentRound?.id, id)

        pair.setReachable(true)

        XCTAssertNil(pair.watch.unsentRound)
    }

    func testWatchEndWhilePhoneUnreachableIsSentOnReconnect() {
        let id = pair.startRound()
        pair.setReachable(false)
        pair.watch.record(locations(0..<3))

        pair.watch.endRound()

        XCTAssertEqual(watchRound(id)?.status, .ended)
        XCTAssertEqual(watchRound(id)?.endConfirmed, false)
        XCTAssertEqual(phoneRound(id)?.status, .active)

        pair.setReachable(true)

        XCTAssertEqual(watchRound(id)?.endConfirmed, true)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 3)
    }

    func testWatchEndReachesPhoneThroughQueue() {
        let id = pair.startRound()
        pair.setReachable(false)
        pair.watch.endRound()

        pair.watchTransport.deliverQueued()

        XCTAssertEqual(phoneRound(id)?.status, .ended)
    }

    func testBothEndAtTheSameTime() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<4))
        pair.phoneTransport.holdsSends = true
        pair.watchTransport.holdsSends = true

        pair.phone.endRound(id)
        pair.watch.endRound()
        pair.phoneTransport.holdsSends = false
        pair.watchTransport.holdsSends = false
        pair.phoneTransport.releaseHeld()
        pair.watchTransport.releaseHeld()

        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(phoneRound(id)?.lastSeq, 3)
        XCTAssertEqual(watchRound(id)?.status, .ended)
        XCTAssertEqual(watchRound(id)?.endConfirmed, true)
    }

    func testEndForRoundWatchNoLongerKnowsKeepsPhoneRecords() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<5))
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
        // The watch lost the round, for example because its saved rounds could not be read
        pair.watchRounds.deleteRound(id)

        pair.phone.endRound(id)

        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
    }

    func testQueuedEndRequestTellsPhoneTheLastRecord() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<3))
        pair.setReachable(false)
        pair.phone.endRound(id)
        XCTAssertEqual(phoneRound(id)?.status, .ending)

        // The request reaches the watch through the queue, which has no reply
        pair.phoneTransport.deliverQueued()
        XCTAssertEqual(watchRound(id)?.status, .ended)
        pair.watchTransport.deliverQueued()

        XCTAssertEqual(phoneRound(id)?.lastSeq, 2)
        XCTAssertEqual(phoneRound(id)?.status, .ended)
    }

    func testFailedEndRequestIsSentAgain() {
        pair.cleanUp()
        pair = SyncPair(retryDelay: 0.05)
        let id = pair.startRound()
        pair.watch.record(locations(0..<3))
        pair.phoneTransport.dropsSends = true

        pair.phone.endRound(id)
        XCTAssertEqual(phoneRound(id)?.status, .ending)
        pair.phoneTransport.dropsSends = false

        let ended = expectation(description: "round ended")
        Task { @MainActor in
            while phoneRound(id)?.status != .ended {
                try? await Task.sleep(for: .milliseconds(10))
            }
            ended.fulfill()
        }
        wait(for: [ended], timeout: 2)
        XCTAssertEqual(phoneRound(id)?.lastSeq, 2)
    }

    func testReplyWithNoMessageDoesNotStopTheStream() {
        _ = pair.startRound()
        // The phone answers with nothing
        pair.phoneSync.handler = { _ in nil }

        pair.watch.record(locations(0..<3))

        XCTAssertFalse(pair.watch.sender.isInFlight)
    }

    func testWatchDeletesRoundsThePhoneHasFullyAfterADay() {
        let id = pair.startRound()
        pair.watch.record(locations(0..<3))
        pair.phone.endRound(id)
        XCTAssertFalse(pair.watchStreams.hasStream(for: id))

        pair.watch.pruneFinishedRounds()
        XCTAssertNotNil(watchRound(id))

        pair.watch.pruneFinishedRounds(now: Date().addingTimeInterval(WatchSync.finishedRoundKeepTime + 60))
        XCTAssertNil(watchRound(id))
    }

    // MARK: - Resume

    func testCancelledResumeKeepsTheRound() throws {
        let id = pair.startRound()
        pair.watch.record(locations(0..<5))
        pair.phone.endRound(id)
        let endedAt = try XCTUnwrap(phoneRound(id)?.endedAt)
        pair.setReachable(false)

        pair.phone.resumeRound(id)
        XCTAssertEqual(phoneRound(id)?.status, .starting)
        pair.phone.cancelStart(id)

        XCTAssertEqual(phoneRound(id)?.status, .ended)
        XCTAssertEqual(phoneRound(id)?.endedAt, endedAt)
        XCTAssertNil(phoneRound(id)?.resumedFromEnd)
        XCTAssertEqual(pair.phoneStreams.count(for: id), 5)
        XCTAssertTrue(pair.phoneTransport.sentMessages { message -> CancelRound? in
            if case .cancelRound(let cancel) = message { return cancel }
            return nil
        }.isEmpty)
    }

    // MARK: - Strokes

    func testStrokesReachWatchAndOlderSnapshotIsIgnored() throws {
        let id = pair.startRound()
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 39.9, longitude: -105.0))
        pair.phoneTransport.holdsSends = true

        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: stroke)
        pair.phoneRounds.moveStroke(stroke, to: CLLocationCoordinate2D(latitude: 39.91, longitude: -105.0), in: id)
        pair.phoneTransport.holdsSends = false
        pair.phoneTransport.releaseHeld(reversed: true)

        let watch = try XCTUnwrap(watchRound(id))
        XCTAssertEqual(watch.strokesVersion, 2)
        XCTAssertEqual(watch.hole(at: 0).strokes.first?.latitude, 39.91)
    }

    func testDeleteBeforeAddCannotBringStrokeBack() {
        let id = pair.startRound()
        let stroke = Stroke(coordinate: CLLocationCoordinate2D(latitude: 39.9, longitude: -105.0))
        pair.phoneTransport.holdsSends = true

        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: stroke)
        pair.phoneRounds.removeStroke(stroke, from: id)
        pair.phoneTransport.holdsSends = false
        pair.phoneTransport.releaseHeld(reversed: true)

        XCTAssertEqual(watchRound(id)?.allStrokes, [])
        XCTAssertEqual(watchRound(id)?.strokesVersion, 2)
    }

    func testLostSnapshotIsFixedByTheNext() {
        let id = pair.startRound()
        pair.phoneTransport.dropsSends = true
        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: Stroke(coordinate: .init(latitude: 39.9, longitude: -105)))
        XCTAssertEqual(watchRound(id)?.allStrokes.count, 0)

        pair.phoneTransport.dropsSends = false
        pair.phoneRounds.addStroke(to: id, holeIndex: 1, stroke: Stroke(coordinate: .init(latitude: 39.8, longitude: -105)))

        XCTAssertEqual(watchRound(id)?.allStrokes.count, 2)
    }

    func testContextDeliversStrokesWhileUnreachable() {
        let id = pair.startRound()
        pair.setReachable(false)
        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: Stroke(coordinate: .init(latitude: 39.9, longitude: -105)))

        pair.phoneTransport.deliverContext()

        XCTAssertEqual(watchRound(id)?.allStrokes.count, 1)
    }

    // MARK: - Strokes added on the watch

    /// A stroke the player confirmed on the watch, from a suggestion.
    private func watchStroke(suggestion: UUID = UUID(), second: TimeInterval = 600) -> Stroke {
        Stroke(coordinate: CLLocationCoordinate2D(latitude: 39.9, longitude: -105.0), club: Club.named("5i"),
               origin: .suggestion(id: suggestion), hitAt: Date().addingTimeInterval(second))
    }

    func testAStrokeAddedOnTheWatchReachesThePhoneAndIsNoLongerKept() throws {
        let id = pair.startRound()
        let stroke = watchStroke()

        pair.watch.addStroke(stroke, holeIndex: 2)

        XCTAssertEqual(phoneRound(id)?.hole(at: 2).strokes, [stroke])
        XCTAssertEqual(phoneRound(id)?.watchChangeNumber, 1)
        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 0, "The hole the phone shows does not follow the stroke")
        let watch = try XCTUnwrap(watchRound(id))
        XCTAssertEqual(watch.hole(at: 2).strokes, [stroke])
        XCTAssertEqual(watch.pendingWatchChanges, [], "The phone's strokes said it was applied")
        XCTAssertEqual(watch.strokesVersion, phoneRound(id)?.strokesVersion)
    }

    func testAClubPickedOnTheWatchReachesThePhone() throws {
        let id = pair.startRound()
        let stroke = watchStroke()
        pair.watch.addStroke(stroke, holeIndex: 0)

        pair.watch.setStrokeClub(strokeID: stroke.id, club: try XCTUnwrap(Club.named("7i")))

        XCTAssertEqual(phoneRound(id)?.hole(at: 0).strokes.map(\.clubID), ["7i"])
        XCTAssertEqual(watchRound(id)?.hole(at: 0).strokes.map(\.clubID), ["7i"])
        XCTAssertEqual(phoneRound(id)?.watchChangeNumber, 2)
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])
    }

    func testAStrokeAddedWithThePhoneOutOfReachIsOnTheWatchAtOnceAndOnThePhoneLater() {
        let id = pair.startRound()
        let stroke = watchStroke()
        pair.setReachable(false)

        pair.watch.addStroke(stroke, holeIndex: 0)

        XCTAssertEqual(watchRound(id)?.allStrokes, [stroke])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges.map(\.number), [1])
        XCTAssertEqual(phoneRound(id)?.allStrokes, [])

        // The queued copy arrives while neither can send
        pair.watchTransport.deliverQueued()
        XCTAssertEqual(phoneRound(id)?.allStrokes, [stroke])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges.map(\.number), [1], "The watch has not heard yet")

        pair.phoneTransport.deliverContext()
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])
        XCTAssertEqual(watchRound(id)?.allStrokes, [stroke])
    }

    func testStrokeChangesAreSentAgainWhenThePhoneIsBackInReachAndAppliedOnce() {
        let id = pair.startRound()
        let first = watchStroke(second: 600)
        let second = watchStroke(second: 900)
        pair.setReachable(false)
        pair.watch.addStroke(first, holeIndex: 0)
        pair.watch.addStroke(second, holeIndex: 0)

        pair.setReachable(true)

        XCTAssertEqual(phoneRound(id)?.allStrokes, [first, second])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])

        // The queued copies arrive late: the first holds one change, the second both
        pair.watchTransport.deliverQueued()
        XCTAssertEqual(phoneRound(id)?.allStrokes, [first, second])
        XCTAssertEqual(phoneRound(id)?.watchChangeNumber, 2)
        XCTAssertEqual(watchRound(id)?.allStrokes, [first, second])
    }

    func testASnapshotFromBeforeThePhoneAppliedAStrokeDoesNotTakeItOffTheWatch() {
        let id = pair.startRound()
        let onWatch = watchStroke()
        let onPhone = Stroke(coordinate: CLLocationCoordinate2D(latitude: 39.8, longitude: -105.0))
        // The watch's change is on its way while the phone changes a stroke of its own
        pair.watchTransport.holdsSends = true
        pair.watch.addStroke(onWatch, holeIndex: 1)

        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: onPhone)

        XCTAssertEqual(watchRound(id)?.holes.map(\.strokes), [[onPhone], [onWatch]])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges.map(\.number), [1])

        pair.watchTransport.holdsSends = false
        pair.watchTransport.releaseHeld()
        XCTAssertEqual(phoneRound(id)?.holes.map(\.strokes), [[onPhone], [onWatch]])
        XCTAssertEqual(watchRound(id)?.holes.map(\.strokes), [[onPhone], [onWatch]])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])
    }

    func testAStrokeFromTheWatchDeletedOnThePhoneStaysDeleted() throws {
        let id = pair.startRound()
        let stroke = watchStroke()
        pair.watch.addStroke(stroke, holeIndex: 0)

        pair.phoneRounds.removeStroke(stroke, from: id)

        XCTAssertEqual(phoneRound(id)?.allStrokes, [])
        XCTAssertEqual(watchRound(id)?.allStrokes, [])
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])
    }

    func testASuggestionTakenOnThePhoneFirstIsNotAddedAgainFromTheWatch() {
        let id = pair.startRound()
        let suggestion = UUID()
        let onPhone = watchStroke(suggestion: suggestion)
        pair.watchTransport.holdsSends = true
        pair.watch.addStroke(watchStroke(suggestion: suggestion), holeIndex: 0)

        pair.phoneRounds.addStroke(to: id, holeIndex: 0, stroke: onPhone)
        pair.watchTransport.holdsSends = false
        pair.watchTransport.releaseHeld()

        XCTAssertEqual(phoneRound(id)?.allStrokes, [onPhone])
        XCTAssertEqual(watchRound(id)?.allStrokes, [onPhone], "The watch's own stroke gives way")
        XCTAssertEqual(watchRound(id)?.pendingWatchChanges, [])
    }

    func testAStrokeChangeForARoundThePhoneDoesNotKnowIsIgnored() {
        pair.startRound()
        let unknown = StrokeChanges(roundID: UUID(), changes: [StrokeChange(number: 1, change: .add(stroke: watchStroke(), holeIndex: 0))])

        pair.watchSync.send(.strokeChanges(unknown))

        XCTAssertEqual(pair.phoneRounds.rounds.flatMap(\.allStrokes), [])
    }

    // MARK: - The hole each device shows

    /// How many messages the two devices have sent.
    private func sentCount() -> Int {
        pair.phoneTransport.sent.count + pair.watchTransport.sent.count
    }

    func testAHolePickedOnThePhoneDoesNotReachTheWatch() {
        let id = pair.startRound()
        let before = sentCount()
        let now = Date()

        pair.phoneRounds.setDisplayHole(3, roundID: id, at: now, holds: true)
        pair.phoneRounds.holdDisplayHole(roundID: id, at: now.addingTimeInterval(10))
        pair.phoneTransport.deliverContext()

        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 3)
        XCTAssertEqual(watchRound(id)?.playingHoleIndex, 0)
        XCTAssertEqual(watchRound(id)?.displayHoleIndex, 0)
        XCTAssertEqual(watchRound(id)?.isDisplayHoleHeld(at: now), false)
        XCTAssertEqual(sentCount(), before, "A hole change sends nothing")
    }

    func testAHolePickedOnTheWatchDoesNotReachThePhone() {
        let id = pair.startRound()
        let before = sentCount()

        pair.watchRounds.setPlayingHole(1)
        pair.watchTransport.deliverContext()

        XCTAssertEqual(watchRound(id)?.playingHoleIndex, 1)
        XCTAssertEqual(watchRound(id)?.playingHoleChanges.map(\.holeIndex), [1])
        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 0)
        XCTAssertEqual(phoneRound(id)?.playingHoleIndex, 0)
        XCTAssertEqual(phoneRound(id)?.playingHoleChanges, [])
        XCTAssertEqual(sentCount(), before, "A hole change sends nothing")
    }

    func testAResumedRoundKeepsEachDevicesOwnHole() {
        let id = pair.startRound()
        pair.watchRounds.setPlayingHole(6)
        pair.phone.endRound(id)
        pair.phoneRounds.setDisplayHole(4, roundID: id)

        pair.phone.resumeRound(id)

        XCTAssertEqual(phoneRound(id)?.status, .active)
        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 4)
        XCTAssertEqual(watchRound(id)?.status, .active)
        XCTAssertEqual(watchRound(id)?.playingHoleIndex, 6)
    }

    /// A fix on hole `hole`'s tee, `second` seconds in.
    private func onTee(_ hole: Int, second: TimeInterval) -> CLLocation {
        let tee = PathCourse.coordinate(north: PathCourse.tees[hole].north, east: PathCourse.tees[hole].east)
        return StreamFixtures.location(second, latitude: tee.lat, longitude: tee.lon)
    }

    func testTheWatchsFixesMoveThePhonesHoleOn() {
        let id = pair.startRound(PathCourse.selection)

        pair.watch.record([onTee(1, second: 0)])

        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 1)
        // The watch's hole is moved by the watch's own advancer, never by the phone's
        XCTAssertEqual(watchRound(id)?.playingHoleIndex, 0)
        // The timeline is set by strokes, not by the hole shown
        XCTAssertEqual(phoneRound(id)?.startedHoles, [0])
    }

    func testFixesThatArriveLateStillMoveThePhonesHoleOn() {
        let id = pair.startRound(PathCourse.selection)
        pair.setReachable(false)
        pair.watch.record([onTee(1, second: 0)])
        pair.watch.record([onTee(2, second: 600)])
        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 0)

        pair.setReachable(true)

        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 2)
    }

    func testAHeldHoleOnThePhoneStaysWhenTheWatchsFixesArrive() {
        let id = pair.startRound(PathCourse.selection)

        // As a spot edit does
        pair.phoneRounds.holdDisplayHole(roundID: id)
        pair.watch.record([onTee(1, second: 0)])

        XCTAssertEqual(phoneRound(id)?.displayHoleIndex, 0)
    }

    // MARK: - Pins

    private func onGreen(_ hole: Int, east: Double = 0) -> CLLocationCoordinate2D {
        let green = PathCourse.greens[hole]
        return PathCourse.coordinate(north: green.north, east: green.east + east).clLocation.coordinate
    }

    func testStartedRoundHasCenterPinsOnBothDevices() {
        let id = pair.startRound(PathCourse.selection)

        XCTAssertEqual(phoneRound(id)?.pins.map { $0?.source }, [.center, .center, .center])
        XCTAssertEqual(watchRound(id)?.pins, phoneRound(id)?.pins)
    }

    func testPinSetOnWatchReachesPhone() {
        let id = pair.startRound(PathCourse.selection)

        pair.watchRounds.setPin(onGreen(1), holeIndex: 1)

        XCTAssertNotNil(phoneRound(id)?.pin(onHole: 1))
        XCTAssertEqual(phoneRound(id)?.pins, watchRound(id)?.pins)
    }

    func testPinSetOnPhoneReachesWatch() {
        let id = pair.startRound(PathCourse.selection)

        pair.phoneRounds.setPin(onGreen(2), holeIndex: 2, roundID: id)

        XCTAssertNotNil(watchRound(id)?.pin(onHole: 2))
        XCTAssertEqual(watchRound(id)?.pins, phoneRound(id)?.pins)
    }

    func testPinContextReachesPhone() {
        let id = pair.startRound(PathCourse.selection)
        pair.setReachable(false)
        pair.watchRounds.setPin(onGreen(0), holeIndex: 0)

        pair.watchTransport.deliverContext()

        XCTAssertEqual(phoneRound(id)?.pins, watchRound(id)?.pins)
    }

    func testResumedRoundKeepsItsPinsOnTheWatch() {
        let id = pair.startRound(PathCourse.selection)
        pair.watchRounds.setPin(onGreen(2), holeIndex: 2)
        pair.phone.endRound(id)
        pair.watchRounds.deleteRound(id)

        pair.phone.resumeRound(id)

        XCTAssertEqual(watchRound(id)?.pins, phoneRound(id)?.pins)
        XCTAssertNotNil(watchRound(id)?.pin(onHole: 2))
    }

    // MARK: - Hole timeline

    private func stroke(hitAt: Date? = nil) -> Stroke {
        Stroke(coordinate: .init(latitude: 39.9, longitude: -105), hitAt: hitAt)
    }

    func testFirstStrokeOnAHoleStartsItOnThePhone() {
        let id = pair.startRound()
        let hitAt = Date().addingTimeInterval(600)

        pair.phoneRounds.addStroke(to: id, holeIndex: 1, stroke: stroke(hitAt: hitAt))

        XCTAssertEqual(phoneRound(id)?.startedHoles, [0, 1])
        XCTAssertEqual(phoneRound(id)?.startOfHole(1), hitAt)
        XCTAssertEqual(watchRound(id)?.allStrokes.count, 1)
    }

    func testWatchContextLeavesThePhonesStartsAlone() {
        let id = pair.startRound()
        let stroke = stroke(hitAt: Date().addingTimeInterval(600))
        pair.phoneRounds.addStroke(to: id, holeIndex: 1, stroke: stroke)
        pair.setReachable(false)
        pair.phoneRounds.removeStroke(stroke, from: id)

        pair.watchRounds.setPlayingHole(2, roundID: id)
        if let round = watchRound(id) {
            pair.watch.snapshots.updateContext(round)
        }
        pair.watchTransport.deliverContext()

        XCTAssertEqual(phoneRound(id)?.startedHoles, [0])
    }

    // MARK: - Import

    private func importedRound() -> (round: Round, records: [StreamRecord]) {
        var round = Round(date: StreamFixtures.start, courseSelection: .test)
        round.ensureHole(0)
        let records = locations(0..<10).map { StreamRecord.fix(TrackPoint(location: $0)) } +
            [StreamRecord.swing(StrokeSuggestion.swing(at: StreamFixtures.start.addingTimeInterval(9.5), peakG: 13))]
        return (round, records.sorted { $0.timestamp < $1.timestamp })
    }

    func testImportedRoundStaysActiveAndKeepsItsTimeline() {
        var round = Round(date: StreamFixtures.start, courseSelection: PathCourse.selection)
        round.startHole(1, at: StreamFixtures.start.addingTimeInterval(400))
        let records = pathToSecondTee().map { StreamRecord.fix(TrackPoint(location: $0)) }

        XCTAssertTrue(pair.phone.importRound(round, records: records))

        XCTAssertEqual(phoneRound(round.id)?.status, .active)
        XCTAssertEqual(pair.phoneStreams.count(for: round.id), records.count)
        XCTAssertEqual(phoneRound(round.id)?.holeStarts, round.holeStarts)
    }

    func testImportIsRefusedWhileAnotherRoundIsInProgress() {
        pair.startRound()
        let (round, records) = importedRound()

        XCTAssertFalse(pair.phone.importRound(round, records: records))

        XCTAssertNil(phoneRound(round.id))
        XCTAssertFalse(pair.phoneStreams.hasStream(for: round.id))
    }
}

/// The watch's pre-round checks, ending when the test says, or at once with `result`. The
/// watch's closures keep it alive.
@MainActor
private final class FakeChecks {
    var result: PreRoundCheckState?
    private(set) var runs = 0
    private var states: [UUID: PreRoundCheckState] = [:]
    private weak var watch: WatchSync?

    init(on watch: WatchSync, result: PreRoundCheckState? = nil) {
        self.watch = watch
        self.result = result
        watch.preRoundCheck = { self.states[$0] ?? .notRun }
        watch.runPreRoundChecks = { id in
            self.runs += 1
            self.states[id] = .running
            if let result = self.result {
                self.finish(id, result)
            }
        }
    }

    func finish(_ id: UUID, _ state: PreRoundCheckState) {
        states[id] = state
        watch?.preRoundChecksFinished(id)
    }
}
