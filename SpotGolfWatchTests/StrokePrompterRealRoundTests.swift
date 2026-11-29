import XCTest
import CoreLocation
import CourseDataSwift
@testable import SpotGolfWatch

/// Replays real rounds through `HoleAdvancer` and `StrokePrompter`, the way the watch feeds
/// them, with a player who answers each question at its wrist tap: Yes when the suggestion is
/// one the player really turned into a stroke on the phone, No otherwise. The rounds are the
/// exports in the git-ignored `Data/Simulations` folder, so this is skipped wherever they are
/// missing.
final class StrokePrompterRealRoundTests: XCTestCase {

    private static let projectDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// A stroke of the real round that came from a suggestion.
    private struct RealStroke {
        let holeIndex: Int
        let suggestionID: UUID
    }

    /// One question the watch asked.
    private struct Asked {
        let seconds: TimeInterval
        let question: StrokePrompter.Question
        let tappedWrist: Bool
        let wasStroke: Bool
    }

    private struct Replay {
        var asked: [Asked] = []
        var wristTaps = 0
        var finderRuns = 0
        var real: [RealStroke] = []
        var round: Round
    }

    /// The real round's strokes that came from suggestions, from its `timeline/strokes.csv`.
    private func realStrokes(in folder: URL) throws -> [RealStroke] {
        // Split at any line end: a CRLF is one character, which a split at "\n" would miss
        let lines = try String(contentsOf: folder.appendingPathComponent("timeline/strokes.csv"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        let header = try XCTUnwrap(lines.first)
        let hole = try XCTUnwrap(header.firstIndex(of: "holeIndex"))
        let suggestion = try XCTUnwrap(header.firstIndex(of: "suggestionID"))
        return lines.dropFirst().compactMap { fields in
            guard fields.count > max(hole, suggestion), let holeIndex = Int(fields[hole]),
                  let id = UUID(uuidString: fields[suggestion]) else { return nil }
            return RealStroke(holeIndex: holeIndex, suggestionID: id)
        }
    }

    /// Replays the round's stream in the order the watch recorded it.
    private func replay(_ name: String) throws -> Replay {
        let folder = Self.projectDirectory.appendingPathComponent("Data/Simulations/\(name)")
        let streamURL = folder.appendingPathComponent("stream.bin")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: streamURL.path), "The real round is not on this machine")

        let selection = try JSONDecoder().decode(CourseSelection.self, from: Data(contentsOf: folder.appendingPathComponent("course.json")))
        let records = StreamRecord.records(in: try Data(contentsOf: streamURL))
        let start = try XCTUnwrap(records.first?.timestamp)
        let round = Round(date: start, courseSelection: selection)
        round.addCenterPins()
        var replay = Replay(round: round)
        replay.real = try realStrokes(in: folder)
        let realIDs = Set(replay.real.map(\.suggestionID))

        var prompter = StrokePrompter(since: start)
        var advancer = HoleAdvancer(moving: .playingHole)
        var recording = StrokePrompter.Recording()
        var finderRuns = 0

        for record in records {
            switch record {
            case .swing(let swing):
                recording.swings.append(swing)
                prompter.swing(swing)
            case .contact(let contact):
                recording.contacts.append(contact)
                prompter.contact(contact)
            case .event(let event):
                recording.events.append(event)
            case .fix(let point):
                recording.points.append(point)
                let location = CLLocation(coordinate: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
                                          altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: point.timestamp)
                if let next = advancer.advance(location: location, courseSelection: selection, holeIndex: round.playingHoleIndex) {
                    round.setPlayingHole(next, at: point.timestamp)
                }
                let tapped = prompter.fix(location, now: point.timestamp, round: round) {
                    finderRuns += 1
                    return recording
                }
                if tapped {
                    replay.wristTaps += 1
                    prompter.screenWoke(now: point.timestamp, round: round) { recording }
                }
                // The player answers every question in the run the wrist tap started
                var isFirst = tapped
                while case .question(let question) = prompter.pane {
                    let wasStroke = realIDs.contains(question.id)
                    replay.asked.append(Asked(seconds: point.timestamp.timeIntervalSince(start), question: question,
                                              tappedWrist: isFirst, wasStroke: wasStroke))
                    isFirst = false
                    if wasStroke {
                        if let added = prompter.yes(now: point.timestamp, round: round, bag: .standard) {
                            round.addStroke(added.stroke, toHoleIndex: added.holeIndex)
                        }
                        if case .club(let choice) = prompter.pane, let guess = choice.guess {
                            _ = prompter.pickClub(guess, now: point.timestamp)
                        }
                    } else {
                        prompter.no(now: point.timestamp)
                    }
                }
                prompter.screenSlept(now: point.timestamp)
            }
        }
        replay.finderRuns = finderRuns
        return replay
    }

    /// Prints what the watch asked, for reading a replay by eye.
    private func describe(_ name: String, _ replay: Replay) {
        print("STROKE PROMPTS \(name): \(replay.asked.count) questions, \(replay.wristTaps) wrist taps, \(replay.finderRuns) finder runs, \(replay.real.count) real strokes from suggestions")
        for asked in replay.asked {
            let minutes = Int(asked.seconds) / 60, seconds = Int(asked.seconds) % 60
            print("STROKE PROMPTS   \(String(format: "%3d:%02d", minutes, seconds)) \(asked.tappedWrist ? "tap" : "   ") \(asked.wasStroke ? "YES" : "no ") \(asked.question.text)")
        }
        let askedIDs = Set(replay.asked.map(\.question.id))
        for (index, stroke) in replay.real.enumerated() where !askedIDs.contains(stroke.suggestionID) {
            print("STROKE PROMPTS   not asked: real stroke \(index + 1) on hole index \(stroke.holeIndex)")
        }
    }

    /// Checks a replay against the round the player really recorded.
    private func check(_ name: String, questions: Int, wristTaps: Int, strokes: Int, notAsked: Int,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        let replay = try replay(name)
        describe(name, replay)
        let askedIDs = Set(replay.asked.map(\.question.id))

        XCTAssertEqual(replay.asked.count, questions, "\(name): questions asked", file: file, line: line)
        XCTAssertEqual(replay.wristTaps, wristTaps, "\(name): wrist taps", file: file, line: line)
        XCTAssertEqual(replay.asked.filter(\.wasStroke).count, strokes, "\(name): questions about a real stroke", file: file, line: line)
        XCTAssertEqual(replay.real.filter { !askedIDs.contains($0.suggestionID) }.count, notAsked,
                       "\(name): real strokes not asked about", file: file, line: line)
        XCTAssertEqual(replay.round.allStrokes.count, strokes, "\(name): each Yes is one stroke", file: file, line: line)
        // The hole of a stroke: the hole the watch was playing when it was hit is the hole the
        // player put it on, the last putt of each hole included
        for asked in replay.asked {
            guard let real = replay.real.first(where: { $0.suggestionID == asked.question.id }) else { continue }
            XCTAssertEqual(asked.question.candidate.holeIndex, real.holeIndex, "\(name): \(asked.question.text)", file: file, line: line)
        }
        // A wrist tap for every run of questions, and a run only for putts on one green
        XCTAssertLessThanOrEqual(replay.finderRuns, replay.asked.count * 2, "\(name): StrokeFinder runs", file: file, line: line)
    }

    /// Broadlands, 2026-10-26: nine holes, 44 strokes, 39 of them from suggestions. The three
    /// not asked about: a chip the player added from a stop suggestion, a full swing on the green
    /// that `StrokeFinder` no longer offers, and the tee shot of hole 4. There the player kept a
    /// 10 g practice swing made 96 s before the 29 g shot; the watch asks about the shot, which
    /// counts here as one of the two questions answered No.
    func testBroadlands() throws {
        try check("broadlands-golf-course-2026-10-26", questions: 38, wristTaps: 35, strokes: 36, notAsked: 3)
    }

    /// Walnut Creek, 2026-11-17: eighteen holes, the back nine first, 72 strokes from
    /// suggestions. The one not asked about is a chip from a stop suggestion. Twelve questions
    /// are answered No: practice swings and swings after holing out.
    func testWalnutCreek() throws {
        try check("walnut-creek-golf-preserve-2026-11-17", questions: 83, wristTaps: 76, strokes: 71, notAsked: 1)
    }
}
