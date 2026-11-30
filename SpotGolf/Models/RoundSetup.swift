import Foundation
import CourseDataSwift

/// The new round answers between the course and the tee: how many holes, which nines, and the
/// starting hole. `selection` is the course selection they make.
struct RoundSetup: Equatable {
    let course: Course

    /// 9 or 18. A course with one nine plays it twice for 18.
    var holeCount: Int {
        didSet {
            pickedNines = Array(pickedNines.prefix(ninesToPick))
            resetStartingHoleIfNotAnOption()
        }
    }

    /// The nines picked on a course with three or more, in playing order.
    private(set) var pickedNines: [Int] = []

    /// Shotgun/Other: the round starts on any hole, not only the first hole of a nine.
    var startsOnAnyHole = false {
        didSet { resetStartingHoleIfNotAnOption() }
    }

    /// The hole the round starts on, 1-based, counted through the nines of `startingHoleNines`.
    var startingHole = 1

    init(course: Course) {
        self.course = course
        holeCount = course.subCourses.count <= 1 ? 9 : 18
    }

    // MARK: - Steps

    /// The nines step: only a course with three or more nines has it.
    var asksForNines: Bool {
        course.subCourses.count >= 3
    }

    /// The starting hole step: a course with one nine always starts on hole 1.
    var asksForStartingHole: Bool {
        course.subCourses.count >= 2
    }

    /// How many nines the player picks on the nines step: two for 18 holes, one for 9.
    var ninesToPick: Int {
        holeCount == 18 ? 2 : 1
    }

    /// Every step is answered.
    var isComplete: Bool {
        !asksForNines || pickedNines.count == ninesToPick
    }

    // MARK: - Nines

    /// The 1-based place of nine `index` among the picked nines, or nil when it is not picked.
    func pickOrder(ofNine index: Int) -> Int? {
        pickedNines.firstIndex(of: index).map { $0 + 1 }
    }

    /// Picks nine `index`, or drops it when it is picked. A pick past the limit is ignored for
    /// 18 holes, and replaces the picked nine for 9.
    mutating func toggleNine(_ index: Int) {
        if let position = pickedNines.firstIndex(of: index) {
            pickedNines.remove(at: position)
        } else if pickedNines.count < ninesToPick {
            pickedNines.append(index)
        } else if ninesToPick == 1 {
            pickedNines = [index]
        }
        resetStartingHoleIfNotAnOption()
    }

    // MARK: - Starting hole

    /// The first holes of the nines the round can start on: 1 and 10 on a course with two nines.
    /// A course with three or more has only hole 1, since the order the nines are picked in says
    /// which is played first.
    var startingHoleOptions: [Int] {
        let nines = startingHoleNines
        guard !asksForNines, nines.count == 2 else { return [1] }
        return [1, holes(inNine: nines[0]) + 1]
    }

    /// The holes a shotgun start can begin on.
    var startingHoleRange: ClosedRange<Int> {
        1...max(1, startingHoleNines.map(holes(inNine:)).reduce(0, +))
    }

    /// The starting hole, kept inside the holes the round can start on.
    var clampedStartingHole: Int {
        min(max(startingHole, 1), startingHoleRange.upperBound)
    }

    /// The nines the starting hole counts through: the course's two nines, even for 9 holes, where
    /// the starting hole also picks the nine. On a course with three or more, the picked nines.
    private var startingHoleNines: [Int] {
        switch course.subCourses.count {
        case 0: []
        case 1: [0]
        case 2: frontAndBack
        default: pickedNines
        }
    }

    /// The two nines of an 18-hole course, front first.
    private var frontAndBack: [Int] {
        let names = course.subCourses.map { $0.name.lowercased() }
        if let front = names.firstIndex(of: "front"), let back = names.firstIndex(of: "back") {
            return [front, back]
        }
        return [0, 1]
    }

    private func holes(inNine index: Int) -> Int {
        course.subCourses.indices.contains(index) ? course.subCourses[index].holes.count : 0
    }

    /// Without Shotgun/Other the starting hole is one of the options, so anything else goes back
    /// to hole 1.
    private mutating func resetStartingHoleIfNotAnOption() {
        if !startsOnAnyHole, !startingHoleOptions.contains(startingHole) {
            startingHole = 1
        }
    }

    // MARK: - Selection

    /// The nines and starting hole these answers make, with no tee.
    var selection: CourseSelection {
        let start = clampedStartingHole - 1
        switch course.subCourses.count {
        case 0:
            return CourseSelection(course: course, selectedSubCourseIndices: [])
        case 1:
            return CourseSelection(course: course, selectedSubCourseIndices: holeCount == 18 ? [0, 0] : [0])
        case 2:
            let nines = frontAndBack
            if holeCount == 18 {
                return CourseSelection(course: course, selectedSubCourseIndices: nines, startHoleIndex: start)
            }
            // 9 holes: the starting hole picks the nine, and the round stays on it
            let frontHoles = holes(inNine: nines[0])
            return start < frontHoles
                ? CourseSelection(course: course, selectedSubCourseIndices: [nines[0]], startHoleIndex: start)
                : CourseSelection(course: course, selectedSubCourseIndices: [nines[1]], startHoleIndex: start - frontHoles)
        default:
            return CourseSelection(course: course, selectedSubCourseIndices: pickedNines, startHoleIndex: start)
        }
    }
}
