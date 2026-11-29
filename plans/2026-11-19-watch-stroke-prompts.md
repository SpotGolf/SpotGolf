# Stroke prompts on the watch

Branch: `feat/watch-stroke-prompts`. Phone and watch.

Rows marked * are my choices. You have not confirmed them.

## Goal

When the watch finds a stroke suggestion, it asks the player to turn it into a stroke, on the watch. For a player whose phone is locked to a push cart.

## Flow

```
        full swing while standing still, or putt heard
                              │
              ┌───────────────┴────────────────┐
              ▼                                ▼
   player looks at the watch          player walks 15 m
   under 15 m from the spot           from the spot
              │                                │
              │                                ▼
              │                           wrist tap
              └───────────────┬────────────────┘
                              ▼
                        question pane
              ┌───────────────┼────────────────┐
              ▼               ▼                ▼
             Yes              No         no tap (10 s)
              │               │                │
              ▼               ▼                ▼
        stroke added     pane closes      pane closes
              │
              ▼
          club pane
        (shots only)
```

The rules below say what each answer leaves behind.

## Rules

The watch asks about two kinds of suggestion, and never about a stop suggestion:

| Kind | What it is |
|---|---|
| Shot | A full swing (10 g or more) made while standing still |
| Putt | A contact `StrokeFinder` accepts as a putt |

| | Rule | For |
|---|---|---|
| 1 | The watch finds suggestions with the phone's `StrokeFinder` | Both |
| 2 | A new suggestion is "to ask": the watch still has to ask the player about it | Both |
| 3 | Trigger 1: the screen wakes less than 15 m from a "to ask" suggestion. Question, no wrist tap. So every look before the wrist tap asks: at 5 m, a player who stepped aside after the shot was asked by neither trigger | Both |
| 4 | Trigger 2: a fix 15 m or more from a "to ask" suggestion. Wrist tap and question. Putts wait longer: rule 21 | Both |
| 5 | Several suggestions waiting are asked one at a time, oldest first, after one wrist tap | Both |
| 6 | The question is on its own pane, with Yes and No. See "The question" | Both |
| 7 | Yes adds the stroke at once | Both |
| 8 | Yes uses the guessed club. Then the club pane | Shots |
| 9 | Yes uses the putter. No club pane | Putts |
| 10 | No only closes the pane. The suggestion stays on both devices, and is not asked about again | Both |
| 11 | A newer full swing at the spot asks again, after No as well. Practice swings and the shot are one suggestion | Shots |
| 12 | No tap within the timeout closes the pane. The suggestion is still "to ask", and trigger 1 asks at every look | Both |
| 13 | The timeout is 10 s, set in the phone's Settings | Both |
| 14 | After No or no tap, the suggestion stays on the phone's map, where it can still be turned into a stroke. After Yes it is hidden while its stroke exists, as on the phone today. Deleting the stroke brings it back | Both |
| 15* | No tap also closes the questions waiting behind it. They stay "to ask", like the one not answered. No tap on the club pane closes them too | Both |
| 16* | After a timeout, trigger 2 asks again only after the player has been back within 5 m of the spot. GPS drift around the 15 m line must not tap the wrist again and again | Both |
| 17* | After a timeout, trigger 2 also asks again after a newer full swing at the spot | Shots |
| 18* | "Newer" compares the time of the latest full swing at the spot with the time of the answer | Shots |
| 19* | The 10 s count only while the screen is awake. A pane not looked at for 30 s closes as a timeout | Both |
| 20* | `StrokeFinder` runs only when the screen wakes after a full swing or a contact, and when a fix is 15 m from one not looked at yet | Both |
| 21* | Trigger 2 for putts: a fix outside the Green Zone, and 15 m or more from each of the hole's "to ask" putts. They are asked about together. So nothing is asked while the player is still putting, as on the walk to the ball after a long putt | Putts |
| 22* | A suggestion that reaches trigger 2 while a pane is up waits behind it, with no second wrist tap | Both |
| 23* | The watch asks only about what was hit since it reached the hole before the one it is playing. Older suggestions are left for the phone. A wrong tap on an arrow, and the tap back, lose nothing | Both |
| 24* | The watch's answers are not saved. After the watch app restarts in a round, it asks only about what is hit from then on | Both |
| 25* | After Yes the watch does not ask again, also when the stroke is deleted on the phone | Both |
| 26* | Full swings at one spot more than 60 s apart are suggestions of their own: practice swings long before the shot, or swings made while waiting after it. Of the shots within 15 m of each other on a hole, the watch asks only about the strongest. A shot the player answered No to hides no other | Shots |
| 27 | Trigger 1 asks about a shot only 10 s or more after the last full swing at its spot. A look right after a practice swing is for the yardage | Shots |
| 28 | A missed wrist tap: the question closed without the screen ever being awake. The next time the screen wakes, anywhere, the watch asks about it once, with no wrist tap. Several are asked oldest first. After that look, rules 12 and 16 apply as before | Both |

## The question

| Kind | Text |
|---|---|
| Shot | "Did you hit a shot on hole 5 from about 150 yards away?" |
| Putt | "Did you putt on hole 5 from about 25 feet away?" * |

| | Detail |
|---|---|
| 1 | The hole is the stroke's hole. It can be the hole before the one under "Playing": the last putt is asked about on the walk to the next tee |
| 2 | The hole is numbered through the round, as under "Playing": the first hole of a second nine is hole 10 |
| 3 | The distance tells the waiting questions apart, as after three putts |
| 4* | The distance is from the spot to the pin of the stroke's hole, or to the green's center when the pin is not known |
| 5* | A shot's distance is in whole yards. A putt's is in feet, rounded to the nearest 5 and never under 5 |
| 6 | The text never says "swing" |
| 7* | A hole with no green on the map has no distance: "Did you hit a shot on hole 5?" |

## The hole of a stroke

A stroke goes on the hole the watch was playing when it was hit: the hole under "Playing" at that time.

| | Detail |
|---|---|
| 1 | The watch keeps each change of its playing hole with its time, by GPS or by arrow. Never sent to the phone |
| 2 | `StrokeFinder` runs for the hole, over the stops made while the watch was playing it. Of what it finds, the watch keeps the shots and putts hit while it was playing the hole |
| 3 | Yes uses that hole, also when the watch has moved on since. The last putt is asked about as the player walks to the next tee |
| 4 | An arrow changes the hole from that moment on. Shots and putts hit before the tap keep their hole, and so do strokes already added |
| 5 | On both devices, a stroke taken from a suggestion goes in its hole by the time it was hit: before the first stroke taken from a later suggestion, or else last. So a chip the watch did not ask about, taken on the phone later, lands before the putts. A stroke placed by hand still goes last, and the others are not ordered against it: its time is only a guess from the GPS |

The stroke is wrong when the watch's hole is wrong at the shot:

| The watch | When | Fix |
|---|---|---|
| Moved on too early | The player stood on the next tee box before finishing the hole | "Previous" before the shot. After it, on the phone |
| Did not move on | The tee box is missing from the map, a hole was skipped, or the green was skipped and the tee shot was hit from outside the mapped tee box | "Next" before the shot. After it, on the phone |

- The question names the hole, so the player sees a wrong hole before answering. No leaves the suggestion for the phone.
- A stroke on the wrong hole is fixed on the phone only: delete the stroke, show the right hole, and accept the suggestion there.

## The club pane

| Rule |
|---|
| Shown after Yes to a shot, with the guessed club marked |
| No tap within the timeout keeps the guess |
| The pane lists every club in the bag, the putter included: a long chip can be hit with it |
| The phone sends the bag (club IDs and yards) to the watch with the round's settings *. The yards are the ones the phone's own club guesses go by |
| The guess uses the phone's rule, `ClubGuess` * |

## Sync *

The phone stays the owner of strokes. The watch sends changes; the phone applies them and sends its snapshot back.

| Message | Direction | Holds |
|---|---|---|
| Stroke changes (new) | Watch → phone, sent and queued | Every change the phone has not yet said it applied, oldest first. A change adds a stroke (ID, place, hit time, club, the suggestion's ID, and its hole) or sets a stroke's club |
| Round settings, `StartRound` | Phone → watch | Adds the timeout and the bag |
| Strokes snapshot | Phone → watch | Adds the number of the last watch change the phone has applied |

- Each watch change carries a number, counted up per round.
- The phone applies the changes numbered after the last one it applied. So a message that is late, repeated or out of order does no harm.
- The watch applies its own change to its copy of the round at once.
- The watch keeps its changes, saved, until a snapshot says the phone has applied them. It puts them back on top of any snapshot from before that.
- The watch sends its kept changes again when the phone is back in reach.
- A stroke whose suggestion was turned into a stroke on the phone first is not added again.
- A stroke deleted on the phone stays deleted.
- The phone's shown hole does not follow a stroke the watch added.

## Settings

| Setting | Where | Values |
|---|---|---|
| Watch question timeout | Phone Settings, "Stroke Suggestions" section | 5, 10, 15, 20, 30 s *. Default 10 |

Saved and sent like Green Zone. It covers the question pane and the club pane.

## Code

| File | Change |
|---|---|
| `SpotGolf/Services/StrokeFinder.swift` → `Shared/Services/` | Moved. No change to its rules |
| `Shared/Models/StrokeSuggestion.swift`, `StrokeFinder.swift` | A shot says when the last full swing at its spot was made (`latestSwingAt`), for rules 11, 17 and 18 |
| `SpotGolf/Utilities/HoleOverview.swift` → `Shared/Utilities/ClubGuess.swift`, `DistanceCalculator.swift` | The club guess for a stroke on a hole becomes `ClubGuess.club(in:round:holeIndex:strokeIndex:at:)`. The yards to the pin become `DistanceCalculator.yardsToPin`, which the question's distance also uses |
| `Shared/Models/PlayingHoleChange.swift` (new), `Round.swift`, `Shared/Services/RoundStore.swift` | The playing hole's changes with their times, and the hole at a time. Watch only |
| `Shared/Models/StrokeChange.swift` (new), `Round.swift`, `RoundStore.swift` | A watch's stroke change, the changes the watch keeps, and applying them on each side |
| `Shared/Models/SyncMessage.swift` | The new message; the timeout and bag in `RoundSettingsMessage` and `StartRound`; the applied number in `StrokesSnapshot` |
| `SpotGolf/Sync/PhoneSync.swift`, `SpotGolf/PhoneServices.swift` | Applies the watch's changes; sends the timeout and the bag |
| `SpotGolf/Models/SettingsKey.swift`, `SyncedSettings.swift`, `SpotGolf/Services/CloudSync.swift`, `SpotGolf/Views/SettingsView.swift` | The timeout setting, saved to iCloud with the other synced settings |
| `SpotGolfWatch/Services/StrokePrompter.swift` (new) | Which suggestions are "to ask" and on which hole, the triggers, the answers and the timeout. No views |
| `SpotGolfWatch/WatchServices.swift` | Feeds swings, contacts, fixes and screen wakes to the prompter; plays the wrist tap; runs the timeout |
| `SpotGolfWatch/Sync/WatchSync.swift` | Sends and keeps the watch's changes; stores the timeout and the bag |
| `SpotGolfWatch/Views/StrokePromptView.swift` (new), `WatchRoundView.swift` | The question pane and the club pane, covering the round's pages like the end round prompt |
| `SpotGolfWatch/SpotGolfWatchApp.swift` | Tells the prompter when the screen wakes |
| `Shared/Utilities/LaunchOptions.swift` | `--ask-strokes`, for the watch UI tests: the first tap on a hole arrow asks about a shot and a putt, since a UI test has no swings and no GPS track |
| String catalogs | The new text |

## Tests

| Tests | Cover |
|---|---|
| `StrokeFinderSuggestionTests`, `StrokeFinderRealRoundTests` | Pass unchanged after the move |
| `RoundTests`, `RoundStoreTests` | The playing hole's changes and the hole at a time |
| `SuggestedStrokeTests` | A stroke taken from a suggestion goes in its hole by the time it was hit |
| `StrokePrompterTests` (new, watch) | Each rule, for shots and for putts. The question's text, hole and distance. The hole of a stroke: the last putt answered after the watch moved on, and an arrow tapped before and after a shot |
| Sync tests, both sides | Add and set club; phone out of reach, then delivered; a snapshot from before the phone applied a change; a stroke deleted on the phone stays deleted |
| Settings tests | The timeout is saved, synced and sent to the watch |
| `StrokePrompterRealRoundTests` (new, watch) | The two real rounds in `Data/Simulations`, replayed with a player who answers at each wrist tap. See "Real rounds" |
| Watch UI test | The question pane, Yes, the club pane and its timeout |
| Replay of a real round on this session's simulator pair | The whole flow, by hand |

## Real rounds

Each round's stream replayed through the watch's rules. The player answers Yes when the suggestion is one they turned into a stroke on the phone that day.

| | Broadlands, 9 holes | Walnut Creek, 18 holes |
|---|---|---|
| Strokes from suggestions | 39 | 72 |
| Questions | 38 | 83 |
| Wrist taps | 35 | 76 |
| Answered Yes | 36 | 71 |
| Answered No | 2 | 12 |
| Strokes not asked about | 3 | 1 |
| Questions on the wrong hole | 0 | 0 |

- The No answers are practice swings, and swings after holing out.
- The strokes not asked about are 2 chips from stop suggestions, a full swing on the green, and one tee shot where the phone has two suggestions and the watch asks about the other.
- Rule 26 comes from these rounds: 5 tee shots had two suggestions at one spot. The player kept the first in 3 and the last in 2. The kept one was the strongest in 4. In the fifth, the player kept a 10 g swing made 96 s before a 29 g one.

## Weak points

| Case | What happens |
|---|---|
| A duff hit again from about the same spot | One question and one stroke: within 60 s it is one suggestion, and later only the strongest swing is asked about (rule 26). The other one stays on the phone |
| Stepping 15 m away to wait, or to the cart for another club | A question to ignore or answer No. Asked again after the shot |
| Three putts | Three questions in a row on leaving the green, each with its distance |
| A wrist tap not noticed | The question closes after 30 s, and the next look at the watch asks, wherever the player is (rule 28). It covers the yardages until Yes or No |
| A look within 10 s of a practice swing | No question, so the yardages show (rule 27). A later look, or walking away, asks |
| Watch GPS is good to about 5 m (16 feet) | The distance in a putt's question is rough, and two short putts can show the same one |
| Screen wake during a workout | Must be checked on a real watch |
| `StrokeFinder` on the watch | It runs over the fixes from 2 minutes before rule 23's time, not over the whole round. Its run time must still be measured on a real watch |

## Steps

| | Step | State |
|---|---|---|
| 1 | Move `StrokeFinder` and the club guess to `Shared` | Done |
| 2 | The playing hole's changes, with tests | Done |
| 3 | `StrokePrompter`, with tests | Done |
| 4 | The new message, the watch's kept changes and the phone's side, with the sync tests | Done |
| 5 | The timeout setting, and sending it and the bag to the watch | Done |
| 6 | The watch panes and the wiring in `WatchServices`, with the watch UI tests | Done |
| 7 | Replay a round on this session's simulator pair | Partly. Both real rounds replayed through the rules in a test, and the first tee shot replayed live on the watch simulator alone. Still to do by hand: a replay with the phone, to see a Yes on the watch become a stroke on the phone |
| 8 | Check screen wake and `StrokeFinder`'s run time on a real watch | To do |

## Not in this change

- Adding a stroke by hand on the watch, with no suggestion.
- Deleting a stroke on the watch, or moving one to another hole. The arrows never do either.
- A list on the watch of the suggestions not yet turned into strokes. After a wrong No, the phone is the fix.
- Penalty strokes and shot quality on the watch.
