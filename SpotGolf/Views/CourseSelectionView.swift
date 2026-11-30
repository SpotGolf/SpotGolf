import SwiftUI
import os
import CoreLocation
import CourseDataSwift

/// The new round questions: course, then holes, nines and starting hole, then tee. A sheet with its own Cancel,
/// or with `isTab`, the New Round tab's screen, in the home screen's navigation stack.
struct CourseSelectionView: View {
    /// Shown in the New Round tab rather than a sheet: no navigation stack of its own and no
    /// Cancel, since another tab leaves.
    var isTab = false
    /// The tab form's search text. Its field is in the tab bar, above the tab buttons.
    var tabSearchText: Binding<String>?
    /// The tab form sets this while it shows the course list, the step the search is for.
    var showsCourseList: Binding<Bool>?
    var onRoundStarted: ((UUID) -> Void)?
    /// When set, picking a course calls this instead of starting a round.
    var onCourseSelected: ((CourseSelection) -> Void)?

    @Environment(PhoneServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    /// The sheet form's search text, from its own search field.
    @State private var sheetSearchText = ""
    /// The course is picked, and these are the answers to the holes, nines and starting hole.
    @State private var setup: RoundSetup?
    /// The holes are picked and the tee is next.
    @State private var nines: CourseSelection?
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        if isTab {
            steps
        } else {
            NavigationStack {
                steps
            }
        }
    }

    private var searchText: String {
        tabSearchText?.wrappedValue ?? sheetSearchText
    }

    private var isOnCourseList: Bool {
        nines == nil && setup == nil
    }

    private var steps: some View {
        Group {
            if let nines {
                teeSelectionView(nines)
            } else if let setup {
                roundSetupView(Binding(get: { self.setup ?? setup }, set: { self.setup = $0 }))
            } else {
                courseListView
            }
        }
        .onChange(of: isOnCourseList, initial: true) { _, onList in
            showsCourseList?.wrappedValue = onList
        }
        .onDisappear {
            showsCourseList?.wrappedValue = false
        }
        .navigationTitle(nines != nil ? "Select Tee" : setup != nil ? "Select Holes" : "Select Course")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Back is at the bottom of the holes and tee steps, where Next is
            if isOnCourseList, !isTab {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
    }

    /// Back at the bottom of a step's list, with `next` beside it on a step that has one.
    private func stepButtons(back: @escaping () -> Void, next: (title: LocalizedStringKey, isDisabled: Bool, action: () -> Void)? = nil) -> some View {
        Section {
            HStack(spacing: 12) {
                Button(action: back) {
                    Text("Back")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                if let next {
                    Button(action: next.action) {
                        Text(next.title)
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(next.isDisabled)
                }
            }
            .controlSize(.large)
            // The buttons are the row: no row behind them, and each takes its own taps
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
    }

    /// From the holes back to the course list.
    private func backToCourses() {
        setup = nil
        errorMessage = nil
    }

    /// From the tees back to the holes.
    private func backFromTees() {
        nines = nil
    }

    // MARK: - Course List (Phase 1)

    private var courseListView: some View {
        List {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Loading course...")
                        Spacer()
                    }
                }
            }

            if !searchText.isEmpty {
                let results = services.courseService.searchCourses(query: searchText)
                if results.isEmpty {
                    Section {
                        Text("No courses found")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("Search Results") {
                        ForEach(results, id: \.path) { entry in
                            courseRow(entry: entry, distance: nil)
                        }
                    }
                }
            } else if let location = services.locationManager.lastLocation {
                let nearby = services.courseService.nearbyCourses(from: location)
                if nearby.isEmpty {
                    Section {
                        Text("No courses nearby")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("Nearby Courses") {
                        ForEach(nearby, id: \.entry.path) { result in
                            courseRow(entry: result.entry, distance: result.distanceMiles)
                        }
                    }
                }
            } else {
                Section {
                    Text("Determining location...")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                EmptyView()
            } footer: {
                Text("WARNING: SpotGolf uses open source data built using [CourseBuilder](https://github.com/SpotGolf/CourseBuilder) and stored in [CourseData](https://github.com/SpotGolf/CourseData). If you don't see the course you want, feel free to submit a PR with your course JSON file.")
                    .accessibilityIdentifier("CourseDataNote")
            }
        }
        .modifier(SheetSearch(isOn: !isTab, text: $sheetSearchText))
        .scrollDismissesKeyboard(.immediately)
        .task {
            services.locationManager.startUpdating()
            await services.courseService.refreshIndex()
        }
        .onDisappear {
            if services.roundStore.currentRound == nil {
                services.locationManager.stopUpdating()
            }
        }
    }

    private func courseRow(entry: CourseIndexEntry, distance: Double?) -> some View {
        Button {
            Task {
                await fetchAndSelect(entry: entry)
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(entry.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text([entry.city, entry.state].compactMap { $0 }.joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let distance {
                    Text(String(format: "%.1f mi", distance))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isLoading)
    }

    private func fetchAndSelect(entry: CourseIndexEntry) async {
        isLoading = true
        errorMessage = nil
        do {
            setup = RoundSetup(course: try await services.courseService.fetchCourse(path: entry.path))
        } catch {
            Log.courses.error("Could not load course \(entry.path): \(String(describing: error))")
            errorMessage = String(localized: "Failed to load course: \(error.localizedDescription)")
        }
        isLoading = false
    }

    // MARK: - Holes, Nines and Starting Hole (Phase 2)

    private func roundSetupView(_ setup: Binding<RoundSetup>) -> some View {
        let course = setup.wrappedValue.course
        return List {
            Section("Holes") {
                Picker("Holes", selection: setup.holeCount) {
                    Text(verbatim: "9").tag(9)
                    Text(verbatim: "18").tag(18)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("HoleCount")
            }

            if setup.wrappedValue.asksForNines {
                Section {
                    ForEach(Array(course.subCourses.enumerated()), id: \.offset) { index, subCourse in
                        Button {
                            setup.wrappedValue.toggleNine(index)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(subCourse.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text("\(subCourse.holes.count) holes")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let order = setup.wrappedValue.pickOrder(ofNine: index) {
                                    Text("\(order)")
                                        .font(.caption)
                                        .fontWeight(.bold)
                                        .foregroundStyle(.white)
                                        .frame(width: 24, height: 24)
                                        .background(Circle().fill(.blue))
                                }
                            }
                        }
                        .accessibilityIdentifier("Nine-\(subCourse.name)")
                    }
                } header: {
                    Text("Nines")
                } footer: {
                    if setup.wrappedValue.ninesToPick == 2 {
                        Text("Pick two nines, in the order you play them.")
                    } else {
                        Text("Pick one nine.")
                    }
                }
            }

            if setup.wrappedValue.asksForStartingHole {
                Section {
                    let options = setup.wrappedValue.startingHoleOptions
                    if !setup.wrappedValue.startsOnAnyHole, options.count > 1 {
                        Picker("Starting hole", selection: setup.startingHole) {
                            ForEach(options, id: \.self) { hole in
                                Text(verbatim: "\(hole)").tag(hole)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("StartingHoleOptions")
                    }
                    Toggle("Shotgun/Other", isOn: setup.startsOnAnyHole)
                        .accessibilityIdentifier("ShotgunOther")
                    if setup.wrappedValue.startsOnAnyHole {
                        let range = setup.wrappedValue.startingHoleRange
                        Stepper(value: Binding(get: { setup.wrappedValue.clampedStartingHole },
                                               set: { setup.wrappedValue.startingHole = $0 }), in: range) {
                            LabeledContent("Starting hole", value: "\(setup.wrappedValue.clampedStartingHole)")
                        }
                        .disabled(range.count <= 1)
                        .accessibilityIdentifier("StartingHole")
                    }
                } header: {
                    Text("Starting hole")
                } footer: {
                    if setup.wrappedValue.startsOnAnyHole {
                        Text("Holes advance from the starting hole to the last one, then from hole 1.")
                    }
                }
            }

            stepButtons(back: backToCourses,
                        next: (title: !course.tees.isEmpty ? "Next" : onCourseSelected == nil ? "Start Round" : "Select",
                               isDisabled: !setup.wrappedValue.isComplete,
                               action: { selectNines(setup.wrappedValue.selection) }))
        }
    }

    // MARK: - Tee Selection (Phase 3)

    private func teeSelectionView(_ nines: CourseSelection) -> some View {
        List {
            Section {
                ForEach(nines.teeNames, id: \.self) { tee in
                    Button {
                        select(nines.with(tee: tee))
                    } label: {
                        HStack {
                            Circle()
                                .fill(Color(hex: nines.teeColor(tee)))
                                .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                                .frame(width: 20, height: 20)
                            Text(tee)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Spacer()
                            if let yards = totalYards(nines, tee: tee) {
                                Text("\(yards) yds")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("Tee-\(tee)")
                }
            } footer: {
                Text("You can change the tee later, from the menu on the map.")
                    .accessibilityIdentifier("TeeChangeNote")
            }

            stepButtons(back: backFromTees)
        }
    }

    /// The yards of the picked holes from `tee`, or nil when a hole has none from it.
    private func totalYards(_ nines: CourseSelection, tee: String) -> Int? {
        let yards = nines.orderedHoles.map { CourseSelection.yards(of: $0, tee: tee) }
        guard !yards.isEmpty, !yards.contains(nil) else { return nil }
        return yards.compactMap { $0 }.reduce(0, +)
    }

    /// Goes on to the tee, or picks the course when it has no tees.
    private func selectNines(_ selection: CourseSelection) {
        if selection.teeNames.isEmpty {
            select(selection)
        } else {
            nines = selection
        }
    }

    private func select(_ selection: CourseSelection) {
        if let onCourseSelected {
            dismiss()
            onCourseSelected(selection)
            return
        }
        let roundID = services.phoneSync.startRound(courseSelection: selection)
        if !isTab {
            dismiss()
        }
        onRoundStarted?(roundID)
    }
}

/// The system search field, for the sheet form only: the tab form's is in the tab bar.
private struct SheetSearch: ViewModifier {
    let isOn: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isOn {
            content.searchable(text: $text, prompt: "Search courses")
        } else {
            content
        }
    }
}

/// The New Round tab's search field, at the top of the tab bar. Cancel empties it and puts the
/// keyboard away.
struct CourseSearchField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search courses", text: $text)
                    .focused(isFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { isFocused.wrappedValue = false }
                    .accessibilityIdentifier("CourseSearch")
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Color(.tertiarySystemFill), in: Capsule())
            if isFocused.wrappedValue {
                Button("Cancel") {
                    text = ""
                    isFocused.wrappedValue = false
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}
