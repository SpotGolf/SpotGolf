import SwiftUI

/// The golf bag in Settings: each change is saved as it is made. See
/// plans/2026-10-10-golf-bag.md.
struct GolfBagView: View {
    @Environment(PhoneServices.self) private var services
    @AppStorage(SettingsKey.bagSetUp) private var isSetUp = false

    var body: some View {
        GolfBagForm(bag: services.golfBag.saved)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Distances") {
                        ClubDistancesView()
                    }
                    .accessibilityIdentifier("EditDistances")
                }
            }
            // The player has seen their bag here, so the setup at launch is not shown again
            .onAppear { isSetUp = true }
    }
}

/// The clubs the player carries: a button per club, filled when it is in the bag. Settings and
/// the setup at launch (`BagSetupView`) both show it.
struct GolfBagForm: View {
    @Binding var bag: GolfBag
    /// Why the player sets up their bag, at the top of the setup at launch.
    var intro: LocalizedStringKey?

    var body: some View {
        Form {
            if let intro {
                Section {
                    Text(intro)
                        .accessibilityIdentifier("BagSetupIntro")
                }
            }
            Section {
                ForEach(ClubKind.allCases, id: \.self) { kind in
                    Section {
                        ClubGrid(clubs: Club.all.filter { $0.kind == kind },
                                 isSelected: { bag.contains($0) },
                                 isEnabled: { bag.contains($0) || !bag.isFull }) { club in
                            bag.toggle(club)
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                        .listRowSeparator(.hidden, edges: .bottom)
                    } header: {
                        Text(kind.title)
                    }
                }
            } header: {
                Text("\(bag.clubs.count) of \(GolfBag.capacity) clubs")
                    .accessibilityIdentifier("BagCount")
            } footer: {
                Text("Tap a club to add it to your bag or take it out. A bag holds at most \(GolfBag.capacity) clubs.")
            }
        }
        .navigationTitle("Golf Bag")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension GolfBagStore {
    /// The saved bag, for the Settings screens: a change to it is saved at once.
    var saved: Binding<GolfBag> {
        Binding {
            self.bag
        } set: {
            self.update(to: $0)
        }
    }
}
