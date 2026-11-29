import Foundation

/// A change the player made to a round's strokes on the watch. The phone owns the strokes: the
/// watch makes the change on its own copy at once, numbers it, and keeps it until a strokes
/// snapshot says the phone has applied it. See plans/2026-11-19-watch-stroke-prompts.md.
struct StrokeChange: Codable, Equatable {
    enum Change: Codable, Equatable {
        /// A stroke the player confirmed from a suggestion, added to its hole in the order it was hit.
        case add(stroke: Stroke, holeIndex: Int)
        /// The club picked for a stroke the watch added. `Club.id`.
        case setClub(strokeID: UUID, clubID: String)
    }

    /// Counted up from 1 for each change the watch makes in the round.
    let number: Int
    let change: Change
}

/// Watch → phone, sent and queued. Every stroke change the phone has not yet said it applied,
/// oldest first, so a message that arrives late, twice or out of order does no harm: the phone
/// applies the changes numbered after the last one it applied.
struct StrokeChanges: Codable, Equatable {
    let roundID: UUID
    let changes: [StrokeChange]
}
