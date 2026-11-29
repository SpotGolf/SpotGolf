import Foundation

extension RoundStore {
    /// Turns a stroke suggestion into a stroke on hole `holeIndex`, hit at the suggestion's time,
    /// in the order it was hit among the hole's strokes taken from suggestions (see
    /// `Round.suggestedStrokeIndex`). Where the player walked has no say in its order: a chip
    /// hit back towards the tee is still the next stroke. The suggestion is hidden while the
    /// stroke exists. The club is guessed for the stroke's place in the hole. Returns the stroke,
    /// or nil when the suggestion has no location.
    @discardableResult
    func addSuggestedStroke(_ suggestion: StrokeSuggestion, holeIndex: Int, roundID: UUID, bag: GolfBag) -> Stroke? {
        guard let coordinate = suggestion.coordinate, let round = round(roundID) else { return nil }
        // Worked out before the add, so it describes the strokes the new one joins
        let club = ClubGuess.club(in: bag, round: round, holeIndex: holeIndex,
                                  strokeIndex: round.suggestedStrokeIndex(hitAt: suggestion.timestamp, holeIndex: holeIndex),
                                  at: coordinate)
        let stroke = Stroke(coordinate: coordinate, club: club, origin: .suggestion(id: suggestion.id),
                            hitAt: suggestion.timestamp)
        addStroke(to: roundID, holeIndex: holeIndex, stroke: stroke)
        return stroke
    }
}
