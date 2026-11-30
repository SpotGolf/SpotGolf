import SwiftUI

/// The golf bag setup, shown in place of the app at each launch until the player has set up
/// their bag: the Golf Bag screen, then the Club Distances screen, each with why it matters and
/// a way to leave it for later. Changes are kept in a draft: Next saves the clubs, Done saves the
/// distances, and Later saves nothing.
struct BagSetupView: View {
    @Environment(PhoneServices.self) private var services
    @AppStorage(SettingsKey.bagSetUp) private var isSetUp = false
    /// The bag as the player has changed it here, not yet saved.
    @State private var draft: GolfBag
    @State private var showsDistances = false
    @State private var isEditingDistance = false
    /// Closes the setup, on to the round list.
    private let onClose: () -> Void

    init(bag: GolfBag, onClose: @escaping () -> Void) {
        _draft = State(initialValue: bag)
        self.onClose = onClose
    }

    /// Whether a launch shows the setup. UI tests skip it unless they ask for it.
    static func shows(isSetUp: Bool, isUITesting: Bool, uiTestAsksForIt: Bool) -> Bool {
        isUITesting ? uiTestAsksForIt : !isSetUp
    }

    var body: some View {
        NavigationStack {
            GolfBagForm(bag: $draft,
                        intro: "Pick the clubs you carry. SpotGolf uses your bag to guess the club for each shot and to suggest a club for the next one.")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    BagSetupBar(title: "Next", identifier: "BagSetupNext", action: next, later: onClose)
                }
                .navigationDestination(isPresented: $showsDistances) {
                    ClubDistancesForm(bag: $draft,
                                      intro: "Set how far you hit each club. SpotGolf uses these distances to guess and suggest clubs until it has learned from your own shots.",
                                      isEditing: $isEditingDistance)
                        .navigationBarBackButtonHidden()
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            // The keyboard's Done comes first, which puts the distance being typed in the draft
                            if !isEditingDistance {
                                BagSetupBar(title: "Done", identifier: "BagSetupDone", action: done, later: onClose)
                            }
                        }
                }
        }
        // A bag that arrives from iCloud replaces the draft, so Next does not save an old bag over it
        .onChange(of: services.golfBag.bag) { _, bag in
            draft = bag
        }
        // Set up on another phone, as iCloud just told this one
        .onChange(of: isSetUp) { _, isSetUp in
            if isSetUp && !showsDistances {
                onClose()
            }
        }
    }

    private func next() {
        services.golfBag.update(to: draft)
        showsDistances = true
        isSetUp = true
    }

    private func done() {
        services.golfBag.update(to: draft)
        onClose()
    }
}

/// The buttons at the bottom of each setup screen: the one that saves and goes on, then Later,
/// with where to find the setup afterwards.
private struct BagSetupBar: View {
    let title: LocalizedStringKey
    let identifier: String
    let action: () -> Void
    let later: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Button(action: action) {
                Text(title)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier(identifier)
            Button(action: later) {
                Text("Later")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("BagSetupLater")
            Text("You can set this up later in Settings.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("BagSetupLaterNote")
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}
