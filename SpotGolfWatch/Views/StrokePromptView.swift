import SwiftUI

/// Covers the round while the watch asks whether a suggestion is a stroke, and then which club
/// a shot was hit with. Our own view, like the end round prompt: an alert's message keeps its
/// full size. See plans/2026-11-19-watch-stroke-prompts.md.
struct StrokePromptView: View {
    @Environment(WatchServices.self) private var services

    let pane: StrokePrompter.Pane

    var body: some View {
        Group {
            switch pane {
            case .question(let question): questionPane(question)
            case .club(let choice): clubPane(choice)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    private func questionPane(_ question: StrokePrompter.Question) -> some View {
        ScrollView {
            VStack(spacing: 8) {
                Text(question.text)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("strokeQuestion")
                HStack(spacing: 8) {
                    Button("No") {
                        services.answerStrokeQuestion(yes: false)
                    }
                    .accessibilityIdentifier("strokeNo")
                    Button("Yes") {
                        services.answerStrokeQuestion(yes: true)
                    }
                    .tint(.green)
                    .accessibilityIdentifier("strokeYes")
                }
            }
            .padding(.horizontal, 4)
        }
        // A new question starts at its top, not where the last one was scrolled to
        .id(question.id)
    }

    /// Every club in the bag, with the guessed club marked and scrolled to. Tapping the marked
    /// club keeps it.
    private func clubPane(_ choice: StrokePrompter.ClubChoice) -> some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    ForEach(choice.clubs) { club in
                        Button {
                            services.pickStrokeClub(club)
                        } label: {
                            HStack {
                                Text(club.name)
                                Spacer()
                                if club == choice.guess {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.green)
                                        .accessibilityLabel("Guessed club")
                                }
                            }
                        }
                        .id(club.id)
                        .accessibilityIdentifier("strokeClub-\(club.id)")
                    }
                } header: {
                    Text("Which club?")
                        .accessibilityIdentifier("strokeClubTitle")
                }
            }
            .onAppear {
                if let guess = choice.guess {
                    proxy.scrollTo(guess.id, anchor: .center)
                }
            }
        }
    }
}
