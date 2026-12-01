import Foundation
import CourseDataSwift

struct CourseSelection: Codable, Equatable, Sendable {
    let course: Course
    let selectedSubCourseIndices: [Int]
    /// The tee the player picked, from `teeNames`. Nil for rounds started before tees were picked.
    let teeName: String?
    /// A shotgun start: the 0-based place in nine order of the first hole played. Nil is hole 1,
    /// so selections from before shotgun starts read and write as they did.
    private let startHoleIndex: Int?
    /// The holes of the course that come before the first selected nine and are not played: the
    /// front nine's holes for a round on the back nine alone, so its holes are 10 to 18. Nil is none.
    private let holeNumberOffset: Int?
    /// True when the course has three or more nines. Kept apart from the course because
    /// `trimmed` drops the nines that are not played. Nil is false.
    private let hasManyNines: Bool?

    /// Hole numbers only follow the order the nines are picked in on a course with three or more
    /// nines. On a course with two nines the holes keep their numbers, front nine first:
    /// - Both nines with the back nine picked first become front, back, starting on the back
    ///   nine's first hole. The playing order is the same, and its first hole is hole 10.
    /// - The back nine alone is holes 10 to 18.
    init(course: Course, selectedSubCourseIndices: [Int], teeName: String? = nil, startHoleIndex: Int = 0) {
        var indices = selectedSubCourseIndices
        var start = startHoleIndex
        var offset = 0
        if let (front, back) = course.frontAndBack {
            let frontHoles = course.subCourses[front].holes.count
            let backHoles = course.subCourses[back].holes.count
            if indices == [back, front] {
                indices = [front, back]
                let count = frontHoles + backHoles
                // The hole at place `start` of back, front is at this place of front, back
                start = count > 0 && start > 0 && start < count ? (start + frontHoles) % count : frontHoles
            } else if indices == [back] {
                offset = frontHoles
            }
        }
        self.init(course: course, selectedSubCourseIndices: indices, teeName: teeName, startHoleIndex: start,
                  holeNumberOffset: offset, hasManyNines: course.subCourses.count >= 3)
    }

    /// The selection as given, with nothing worked out from the course.
    private init(course: Course, selectedSubCourseIndices: [Int], teeName: String?, startHoleIndex: Int,
                 holeNumberOffset: Int, hasManyNines: Bool) {
        self.course = course
        self.selectedSubCourseIndices = selectedSubCourseIndices
        self.teeName = teeName
        self.startHoleIndex = startHoleIndex == 0 ? nil : startHoleIndex
        self.holeNumberOffset = holeNumberOffset == 0 ? nil : holeNumberOffset
        self.hasManyNines = hasManyNines ? true : nil
    }

    /// The same nines and starting hole with `tee` picked.
    func with(tee: String?) -> CourseSelection {
        CourseSelection(course: course, selectedSubCourseIndices: selectedSubCourseIndices, teeName: tee,
                        startHoleIndex: startIndex, holeNumberOffset: holeNumberOffset ?? 0,
                        hasManyNines: showsNineNames)
    }

    /// The tees a player can pick: the course's tees, then its combo tees.
    var teeNames: [String] {
        course.tees.map(\.name) + course.comboTees.map(\.name)
    }

    /// The yards of `hole` from `tee`. A combo tee uses the tee the hole names for it.
    static func yards(of hole: Hole, tee: String) -> Int? {
        hole.yardages[tee] ?? hole.comboTees[tee].flatMap { hole.yardages[$0] }
    }

    /// The yards of the hole at `index` from the picked tee. Nil without a tee or its yards.
    func yards(holeIndex index: Int) -> Int? {
        let holes = orderedHoles
        guard let teeName, index >= 0, index < holes.count else { return nil }
        return Self.yards(of: holes[index], tee: teeName)
    }

    /// The tee played on the hole at `index`: the picked tee, or for a combo tee the tee the hole
    /// names for it. Nil without a tee.
    func teeName(holeIndex index: Int) -> String? {
        let holes = orderedHoles
        guard let teeName, index >= 0, index < holes.count else { return nil }
        return holes[index].comboTees[teeName] ?? teeName
    }

    /// The color of `tee` as "#RRGGBB". A combo tee has the color of its first tee.
    func teeColor(_ tee: String) -> String {
        let name = course.comboTees.first { $0.name == tee }?.tees.first ?? tee
        return course.tees.first { $0.name == name }?.color ?? TeeDefinition.defaultColor(for: name)
    }

    /// Each hole in nine order with the nine it belongs to: each selected nine in the order
    /// chosen, and within a nine by hole number, whatever order the course data lists them in.
    private var nineOrderHoles: [(nine: String, hole: Hole)] {
        selectedSubCourseIndices.flatMap { index in
            guard index >= 0, index < course.subCourses.count else { return [(nine: String, hole: Hole)]() }
            let subCourse = course.subCourses[index]
            return subCourse.holes.sorted { $0.number < $1.number }.map { (nine: subCourse.name, hole: $0) }
        }
    }

    /// Each hole in playing order: nine order, starting at the starting hole and going round to
    /// the hole before it. Every playing-order list and lookup comes from this one, so hole
    /// indexes always agree. See plans/2026-10-17-shotgun-start.md.
    private var orderedNineHoles: [(nine: String, hole: Hole)] {
        let holes = nineOrderHoles
        let start = startIndex(count: holes.count)
        return Array(holes[start...] + holes[..<start])
    }

    /// The number of holes in the selected nines.
    var holeCount: Int {
        nineOrderHoles.count
    }

    /// The 0-based place in nine order of the first hole played: 0 for a round that starts on the
    /// first selected nine's first hole.
    var startIndex: Int {
        startIndex(count: holeCount)
    }

    private func startIndex(count: Int) -> Int {
        guard let startHoleIndex, count > 0, startHoleIndex > 0, startHoleIndex < count else { return 0 }
        return startHoleIndex
    }

    /// The number of the first hole in nine order: 1, or 10 for a round on the back nine alone.
    var firstHoleNumber: Int {
        (holeNumberOffset ?? 0) + 1
    }

    /// True when the scorecard names each nine: on a course with three or more nines, where the
    /// nines played are not simply the front and the back.
    var showsNineNames: Bool {
        hasManyNines ?? false
    }

    /// The hole number the player sees for the hole at playing-order `index`: its place in nine
    /// order, counted from `firstHoleNumber`. Past the last hole, or with no holes, it is
    /// `firstHoleNumber + index`.
    func holeNumber(at index: Int) -> Int {
        let count = holeCount
        guard index >= 0, index < count else { return firstHoleNumber + index }
        return firstHoleNumber + (index + startIndex) % count
    }

    /// The playing-order index of hole `number` (nine order). The reverse of `holeNumber(at:)`.
    func playIndex(ofHoleNumber number: Int) -> Int {
        let count = holeCount
        let place = number - firstHoleNumber
        guard place >= 0, place < count else { return place }
        return (place - startIndex + count) % count
    }

    /// The holes in playing order.
    var orderedHoles: [Hole] {
        orderedNineHoles.map(\.hole)
    }

    /// The nine's name and number of the hole at `index` in playing order, or nil past the last
    /// hole. The same hole on every phone, whichever nine a round starts on.
    func holeKey(at index: Int) -> (subCourse: String, number: Int)? {
        let holes = orderedNineHoles
        guard index >= 0, index < holes.count else { return nil }
        return (subCourse: holes[index].nine, number: holes[index].hole.number)
    }

    /// Every playing-order index of a nine's hole: two for a nine played twice, none when the
    /// round does not play it.
    func holeIndexes(subCourse: String, number: Int) -> [Int] {
        orderedNineHoles.indices.filter { orderedNineHoles[$0].nine == subCourse && orderedNineHoles[$0].hole.number == number }
    }

    /// Returns a trimmed copy with only the selected sub-courses and their referenced features.
    var trimmed: CourseSelection {
        let selectedSubCourses = selectedSubCourseIndices.compactMap { index -> SubCourse? in
            guard index >= 0, index < course.subCourses.count else { return nil }
            return course.subCourses[index]
        }
        let usedFeatureIDs = Set(
            selectedSubCourses.flatMap { $0.holes.flatMap { $0.features } } +
            selectedSubCourses.flatMap { $0.holes.compactMap(\.centerline) }
        )
        let trimmedCourse = Course(
            id: course.id,
            name: course.name,
            clubName: course.clubName,
            location: course.location,
            tees: course.tees,
            comboTees: course.comboTees,
            features: course.features.filter { usedFeatureIDs.contains($0.id) },
            subCourses: selectedSubCourses
        )
        return CourseSelection(
            course: trimmedCourse,
            selectedSubCourseIndices: Array(0..<selectedSubCourses.count),
            teeName: teeName,
            startHoleIndex: startIndex,
            holeNumberOffset: holeNumberOffset ?? 0,
            hasManyNines: showsNineNames
        )
    }
}

extension Course {
    /// The indexes of the two nines of a course with exactly two, front nine first: the nines
    /// named Front and Back, or else the nines in the order the course lists them. Nil for any
    /// other course.
    var frontAndBack: (front: Int, back: Int)? {
        guard subCourses.count == 2 else { return nil }
        let names = subCourses.map { $0.name.lowercased() }
        if let front = names.firstIndex(of: "front"), let back = names.firstIndex(of: "back") {
            return (front, back)
        }
        return (0, 1)
    }
}
