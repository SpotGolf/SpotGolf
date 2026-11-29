import Foundation

/// One change of the hole the watch thinks the player is on (`Round.playingHoleIndex`): the
/// watch's GPS moved it on, or the player tapped an arrow. The watch keeps every change of a
/// round, so it can say which hole a shot or a putt was hit on after the hole has moved on.
/// Never sent to the phone.
struct PlayingHoleChange: Codable, Equatable {
    var holeIndex: Int
    /// When the player was put on the hole.
    var changedAt: Date
}
