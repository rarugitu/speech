# M4: Vocabulary, Live Activity, finishing touches. Coding tasks

Prepared 2026-12-18 from the code at `d992510`. Requirements: [PRD](../prd/PRD-hello.md) §6.3, FR-7, FR-61, FR-62, NFR-11 and §10 (M4).
History and setup: [DEVELOPMENT-LOG.md](DEVELOPMENT-LOG.md).

**Status: not started.** The owner has made all the decisions (§3). T1 is postponed (owner, 2026-12-18): T5 and the 80% check wait for it, the other tasks don't.

## 1. What is left

| M4 item | Today | Missing | Task |
|---|---|---|---|
| Custom vocabulary (FR-30) | Nothing | Correcting names and terms in saved text | T2, T4, T5 |
| Vocabulary editor (FR-62) | Nothing | All of it | T3 |
| Live Activity (FR-7) | Nothing | Elapsed time and buttons to pause, resume and stop, on the Lock Screen and in the Dynamic Island | T7 |
| Settings, About (FR-61) | Done | Only the credit for the new model | T5 |
| Accessibility (NFR-11, P1, in no milestone so far) | Most controls have labels | Large text sizes, a few VoiceOver gaps | T8 |

Not in M4: tags, folders and favourites (FR-48, P2).

**Exit criterion (PRD §10)** *(device)*: vocabulary terms are fixed in at least 80% of their occurrences in the test set, with no new errors. The test set doesn't exist yet: the owner records it in T1, and T6 measures it.

## 2. What we found out about the vocabulary

Read from FluidAudio 0.17.7's source and the files of Parakeet CTC 110M (revision `accdafd`) on 2026-12-18. Nothing was run on a phone or a Mac.

- **It can't boost Polish names.** The keyword model knows none of ą ć ę ł ń ó ś ź ż, no digits, and no punctuation except `'` and `.`. "Łódź" becomes five tokens, four of them "unknown".
- **It may prefer an English term to a correct Polish word.** It compares the term's score with the score of what Parakeet wrote, and a Polish word with unknown letters probably scores too low.
- **It ignores Polish endings.** "Kubernetesie" is close enough to "Kubernetes" to be replaced, which loses the ending. That would be a new error.
- **Its ready-made rewrite drops punctuation**: "kubernetis," becomes "Kubernetes". The variant that only reports candidates (`ctcTokenEvaluateCandidates`) gives exact positions instead, so Mowa can do the replacing.
- **`VocabularyBoostingSession` doesn't work offline from the app bundle.** It looks for `tokenizer.json` in a download folder. The parts it is made of do accept a folder (T5).

So the vocabulary has two steps: a text rule in MowaCore, which also works for Polish names, and the keyword model, which only proposes English terms. The text rule has the last word.

## 3. Decisions (owner, 2026-12-18)

| # | Question | Decision |
|---|---|---|
| V1 | What if the keyword model does badly in T1? | Ship the text rule alone (T2–T4) and skip T5. It fixes what matches a listed term or variant, Polish names included. |
| V2 | What about Polish endings? | Keep them: "kubernetisie" → "Kubernetesie". When unsure, leave what Parakeet wrote. |
| V3 | Where is the list stored? | In its own JSON file, not in the database. There is no migration yet, so a failed schema change would lock the owner out of the transcripts. |
| V4 | Which text is corrected? | Saved text only, not the grey words. A session keeps the list it started with. |
| V5 | How does "Zakończ" work on the Lock Screen? | One tap, without unlocking, **if iOS allows it** (T7 checks). The Lock Screen shows time and state, never the transcript. |
| V6 | What does "80%" mean? | Of the occurrences that are wrong without the list, at least 80% are right with it. |
| V7 | Is the list backed up? | Yes. "Eksportuj wszystkie sesje" adds `Słownik.txt`, which can be pasted back into the app. |
| V8 | Are there other buttons on the Lock Screen? | Yes, "Pauza" and "Wznów". If iOS won't restart the microphone while the phone is locked, "Wznów" opens the app. |

Also recorded in the PRD (FR-7, FR-30, FR-47, FR-62, §9, §10).

## 4. Rules for every task

- **One agent, one task, one branch** (`m4-t2-vocabulary-core`). Start from the newest `main`. Read this section, §2 and the task before writing code.
- Never commit to `main`, and open a PR only when the owner asks.
- **No database schema change** (V3).
- **Logic goes into `MowaCore`** where possible: it is the only code that Linux and the PR check can test. Run `swift test` in `Packages/MowaCore`.
- **`App/` and `MowaEngine` don't compile on Linux, and PRs don't build them.** If you couldn't build them, say so in the log and in your report. Before merging: ⌘B and ⌘U in Xcode, or `gh workflow run CI --ref <branch>` if GitHub has a free macOS runner.
- New files under `App/` and changes in `project.yml` need `xcodegen generate`.
- Interface text in Polish (D10). No network in the app (NFR-6).
- Dictation never depends on the vocabulary or the Live Activity. If either fails, the session goes on without it.
- Tick the boxes here and update `DEVELOPMENT-LOG.md` in the same branch.

## 5. Order

| Task | Who | Needs | Can run beside |
|---|---|---|---|
| T1. Try the keyword model | Owner, Mac | – | everything |
| T2. Core: list and correction rule | Agent, Linux | – | T7, T8 |
| T3. App: storage and editor | Agent + Xcode | T2 | T6, T8 |
| T4. Apply the list to saved text | Agent + Xcode | T3 | T6, T8 |
| T5. Engine: keyword model | Agent + Xcode | T1 passed, T4 | T6, T8 |
| T6. Measuring tool | Agent + Mac | T2 | everything |
| T7. Live Activity | Agent + Xcode | – | T1, T2, T6, T8 |
| T8. Accessibility | Agent + Xcode | – | everything |
| T9. Device check, close M4 | Owner | all | – |

**Can start at any time:** T1 (postponed), T2, T7 and T8. They share no code files.

**Files that several tasks change:** `SessionController.swift` (T4, T7), `MowaApp.swift` (T3, T7), `SettingsView.swift` (T3, T4, T5) and `EngineProvider.swift` (T4, T5). Do those tasks one after the other. Every task also adds to the log: write your own subsection, so that merging stays simple.

## 6. Tasks

### T1. Owner: try the keyword model on the Mac (R4)

Decides whether T5 is worth building. The tool in `Tools/vocabulary-trial/` runs FluidAudio's keyword model on your recordings. It isn't part of the app. It uses the Ultra model from `Models/` and downloads the keyword model (about 100 MB) to the Mac on the first run.

- [ ] List 10 or more English terms you really use, one per line, in `TestData/vocabulary/terms.txt`. Misspelled variants go after a colon: `Kubernetes: kuber netis`.
- [ ] Record 5–10 minutes in short files in `TestData/vocabulary/` (git ignores it):
  - Polish sentences with these terms, each at least 3 times, also with endings ("w Kubernetesie", "z GitHuba");
  - at least 3 minutes of ordinary Polish without any of them.
- [ ] Write what was said into a `.txt` with the same name as each recording. T6 needs it.
- [ ] Open `Tools/vocabulary-trial/Package.swift` in Xcode, choose the scheme `VocabularyTrial` and **My Mac**, and press ⌘R. Close `Mowa.xcodeproj` first if Xcode can't load the package.
- [ ] Read `TestData/vocabulary/wynik.txt`: for each recording, the text without the list and every word the list would change, at two levels of strictness (0.6 and 0.7).

**Passed when** at least 8 of 10 wrongly written terms are found, and ordinary Polish words are left alone. If some are replaced at 0.6, judge by 0.7. Lost endings don't count here: T2 handles them.

### T2. Core: the word list and the correction rule

**Files:** new `Vocabulary.swift` and `VocabularyCorrector.swift` in `Packages/MowaCore/Sources/MowaCore/`, tests.

```swift
public struct VocabularyEntry: Codable, Sendable, Equatable, Identifiable { id: UUID, term: String, variants: [String] }
public struct Vocabulary: Codable, Sendable, Equatable { entries: [VocabularyEntry] }
/// A term the engine heard, as a UTF-8 range of the text. Made by T5.
public struct VocabularyProposal: Sendable, Equatable { utf8Range: Range<Int>, term: String }
public struct VocabularyChange: Sendable, Equatable { from: String, to: String }
public struct VocabularyCorrector: Sendable {
    public init(_ vocabulary: Vocabulary)
    public func correct(_ text: String, proposals: [VocabularyProposal] = []) -> (text: String, changes: [VocabularyChange])
}
```

- [ ] Checks for the editor, each with its own error case: empty term, term under 3 characters (FluidAudio skips those), the same term or variant twice (ignoring case), a comma, colon or line break in a term or variant, more than 100 terms (FluidAudio gets stricter above that).
- [ ] The list as text and back, for the backup (V7): one term per line, variants after a colon, separated by commas: `Kubernetes: kuber netis, kubernetis`. Reading skips empty lines and lines starting with `#`, and reports lines that fail a check instead of dropping them silently.
- [ ] `VocabularyEntry.canBeHeard`: true if the term has only a–z, spaces, `'` and `.`. Only those go to the keyword model.
- [ ] `correct` looks at whole words, and at runs of words for terms and variants of several words. Text outside a replaced word, punctuation included, stays byte for byte the same.
- [ ] For each word or run, in this order:
  1. **Same as the term or a variant**, ignoring case and spaces: write the term. Polish accents may be missing ("pieszynski"), but not different ("kasią" is not "Kasia").
  2. **The term ends in a vowel and only its ending differs** ("javą"): fix upper and lower case only.
  3. **Stem plus a Polish ending**: write the term plus that ending, with a hyphen if the term ends in a capital ("iOS-a"). Without a proposal the stem must be the same as the term or a variant. With one, take the ending whose stem is closest to the term (Levenshtein).
     Endings: a, ą, ach, ami, e, ę, em, i, ie, iem, o, om, owi, owie, ów, u, y, ze.
  4. **Unsure: leave it.** The term ends in a vowel and rule 2 didn't apply, or it ends in t or d and the consonant changed ("reakcie").
  5. **A proposal with no ending**: write the term.
  - A capital at the start stays ("Kubektl" → "Kubectl").
- [ ] An invalid or overlapping proposal range is ignored. An empty list returns the text as it is.

**Tests:** this table, which a prototype of the rule already reproduces:

| Heard | Term (variant) | Proposed | Result |
|---|---|---|---|
| kubernetis | Kubernetes | yes | Kubernetes |
| kubernetesa | Kubernetes | no | Kubernetesa |
| kubernetisie | Kubernetes | yes | Kubernetesie |
| kuber netisa | Kubernetes (kuber netis) | no | Kubernetesa |
| git haba | GitHub | yes | GitHuba |
| dokerze | Docker | yes | Dockerze |
| iosa | iOS | no | iOS-a |
| type skrypt | TypeScript | yes | TypeScript |
| type skrypcie | TypeScript | yes | unchanged |
| reakcie | React | yes | unchanged |
| javą | Java | yes | Javą |
| klod | Claude (klod) | no | Claude |
| kloda | Claude (klod) | yes | unchanged |
| pieszynski | Pieszyński | no | Pieszyński |
| kasią | Kasia | yes | Kasią |
| Kubektl | kubectl | yes | Kubectl |
| kłódka | Claude (klod) | no | unchanged |

Also: a list written as text and read back is the same. "Mam kubernetis, i git haba." keeps its comma and full stop. 100 terms on a 14 s stretch (about 40 words) take under 10 ms.

**Done when:** the new tests pass on Linux and the existing ones still do.

### T3. App: storage and editor (FR-62)

**Files:** new `App/Mowa/Persistence/VocabularyStore.swift`, new `App/Mowa/Views/VocabularyView.swift`, `LibraryExporter.swift`, `SettingsView.swift`, `MowaApp.swift`, app tests.

- [ ] `VocabularyStore` (`@MainActor @Observable`): loads and saves `Vocabulary` as `Application Support/Vocabulary/vocabulary.json`. Atomic write, data protection "until first unlock", like `PersistenceStack.storeDirectory()`.
- [ ] A file that can't be read is renamed to `vocabulary-uszkodzony.json` and the editor says so. The app starts with an empty list and never crashes. A failed save keeps the edit on screen and shows the error.
- [ ] Settings → "Transkrypcja" → "Słownik", with the number of terms ("3 hasła", use `PolishFormat.plural`).
- [ ] `VocabularyView`: list in alphabetical order, add, edit, delete by swipe. A term has "Hasło" and "Błędne warianty", one per line. The checks from T2 show next to the field, and "Zapisz" is off while there is an error.
- [ ] "Wklej listę": adds the terms from pasted text (the format from T2). A term already in the list gets the new variants. Lines that can't be read are shown.
- [ ] Export (V7): `Słownik.txt` in the folder of "Eksportuj wszystkie sesje", if the list isn't empty. Today `SettingsView` counts the files for "Wyeksportowano 42 sesje" and turns the button off without sessions: the list must not count as a session, and a list alone can be exported.
- [ ] Footer: what the list does, that it applies from the next session, and that deleting the app deletes it.

**Tests (app):** save and load; a damaged file is kept and the list is empty; a failed save leaves the old file; the export contains the list and the session count is right.

**Done when:** terms added in the editor are still there after the app restarts.

### T4. Apply the list to saved text (FR-30)

**Files:** new `VocabularyRecognizer.swift` (MowaCore), `DictationPipeline.swift`, `EngineProvider.swift`, `SessionController.swift`, `BatteryLog.swift` (`StoredMetrics`), `SettingsView.swift`, tests.

- [ ] `VocabularyRecognizer: SpeechRecognizer` (an actor) wraps another recognizer, runs `VocabularyCorrector` on its text and collects the changes. An error from the wrapped recognizer is passed on, so the pipeline's retry still works.
- [ ] `DictationPipeline.init` gets `draftRecognizer: (any SpeechRecognizer)? = nil`. `runDraft` uses it, or `recognizer` if it is nil. The `SpeechRecognizer` protocol doesn't change.
- [ ] `EngineProvider.recognizer(vocabulary:)` returns the plain recognizer for an empty list, otherwise the wrapped one. T5 then changes only this place.
- [ ] `SessionController` reads the list once at the start of a session and of recovery, uses the wrapped recognizer for saved text, and the plain one for the grey words.
- [ ] Diagnostyka: "Poprawki ze słownika" with the count, and below it the changes of the last session ("kubernetis → Kubernetes, 3×"). Save only the count, as an optional field of `StoredMetrics`. The words stay in memory, because they are transcript text and must not outlive a deleted session.

**Tests (core):** saved text is corrected and the draft isn't; recovery corrects too; a recognizer that fails once still gives corrected text.

**Done when:** with the term "Pieszyński" in the list, saying it gives "Pieszyński" in the saved transcript.

### T5. Engine: the keyword model

Only if T1 passed. **Files:** `fetch-models.sh`, `models.lock`, `ModelCatalog.swift`, new `KeywordBooster.swift` (MowaEngine), `ParakeetRecognizer.swift`, `EngineProvider.swift`, `SettingsView.swift`.

**Model files**
- [ ] Add `FluidInference/parakeet-ctc-110m-coreml` to `SPECS`: `MelSpectrogram.mlmodelc/`, `AudioEncoder.mlmodelc/`, `vocab.json`, `tokenizer.json`. About 103 MB, revision `accdafd`.
- [ ] `--update-lock` moves **every** model to its newest revision. Check that the diff of `models.lock` only adds lines for this model.
- [ ] The model is optional: keep it out of `ModelCatalog.missingFiles`. Without it, T4 still works.

**Boosting**
- [ ] Load with `CtcModels.loadDirect(from:)`, which has no download path (`load(from:)` does). Load it when the app opens or the list is saved, only if a term has `canBeHeard`, and add its time to `lastPreparationTimings`.
- [ ] Make the term tokens with `CtcTokenizer.load(from:)` and `encode`, and pass them as `ctcTokenIds`: the spotter skips terms without them and doesn't say so.
- [ ] For each stretch: `CtcKeywordSpotter.spotKeywordsWithLogProbs`, then `VocabularyRescorer.create(…, ctcModelDirectory:)` (once per list) and `ctcTokenEvaluateCandidates` with the `tokenTimings` from `AsrManager.transcribe`.
- [ ] Turn candidates with `legacyOutcome == .applied` and a `baseTextUTF8Range` into `VocabularyProposal`s for the corrector.
- [ ] Start with `spotterRescueEnabled: false` (FluidAudio names the rescue as the main source of false replacements), `cbw` 4.5 and `minSimilarity` 0.60, or the value that did best in T1. Tune with T6.
- [ ] Any error, or no token timings: use the text without proposals.
- [ ] Final passes still run one at a time through `ParakeetRecognizer`'s queue.

**About page:** Parakeet CTC 110M, NVIDIA, Core ML version by FluidInference, CC-BY-4.0.

**Watch out:** in debug builds FluidAudio logs every compared word. Measure speed only in a Release build.

**Done when:** T6 shows the exit criterion is met, and a session with the list on keeps final text p90 under 2.0 s (NFR-1; 0.77 s today).

### T6. Measuring tool (exit criterion)

**Files:** new `VocabularyScore.swift` (MowaCore) with tests, new package `Tools/mowa-eval/` that uses MowaCore and MowaEngine. A separate package keeps it out of the app.

- [ ] `VocabularyScore` aligns the reference with the text without and with the list, word by word, and returns:
  - per term: occurrences (endings included), how many were right before and after;
  - new errors: words that were right before and are wrong after;
  - word error rate before and after, ignoring case and punctuation.
- [ ] `mowa-eval <folder>` runs on the Mac. It reads `terms.txt` and each recording with its `.txt`, and runs the real `DictationPipeline` twice from a file source, with and without the list. It prints the table, every new error in context, and "passed" or "failed" by V6.
- [ ] Options for `minSimilarity`, so 0.50–0.75 can be compared in one run.

**Check first on the Mac:** that MowaEngine builds for macOS. It declares it and guards the iOS-only audio code, but nobody has tried.

**Tests (core):** a fixed term, a term that was already right, a new error, a term with an ending, an empty text.

**Done when:** it prints a result for the recordings from T1. The word error rate without the list is also the missing M0 baseline (NFR-2): record it in the log.

### T7. Live Activity (FR-7)

**Files:** `project.yml`, new `App/Shared/SessionActivity.swift` (attributes and intents, in both targets), new `App/MowaWidgets/`, new `App/Mowa/Session/SessionActivityController.swift`, `SessionController.swift`, `MowaApp.swift`, app tests.

**Check first on the phone, with a small trial version.** Apple's documentation doesn't settle these, so the agent builds the trial and the owner runs it:

| Check | Why it is uncertain | If it fails |
|---|---|---|
| An app with a widget extension installs with the free Personal Team | The extension needs its own App ID. We found no official word on Live Activities with a free team. | Stop and tell the owner |
| The buttons work while the phone is locked | An intent can allow it (`alwaysAllowed`), but [Apple's widget guide](https://developer.apple.com/documentation/widgetkit/adding-interactivity-to-widgets-and-live-activities) says buttons on a locked device do nothing until it is unlocked | Accept Face ID first (V5) |
| "Wznów" restarts the microphone while locked, after 1 and after 10 minutes of pause | iOS normally refuses to start recording from the background ([forum](https://developer.apple.com/forums/thread/815725)). `pause()` also closes the audio session today, so iOS may suspend the app. | "Wznów" opens the app and resumes there (V8) |

For the last check, try `AudioRecordingIntent` too. Don't keep the microphone on during a pause to get around the limit: the owner would see the orange dot while "paused".

- [ ] `project.yml`: target `MowaWidgets` (app extension, `com.apple.widgetkit-extension`, bundle ID `com.rarugitu.mowa.widgets`, same version as the app, empty team), embedded in Mowa. `NSSupportsLiveActivities: true` in the app's Info.plist. No push, no App Group.
- [ ] State: recording, paused, interrupted or finishing, plus the recorded seconds and, while recording, the date the timer counts from (now − recorded seconds). iOS then runs the clock itself: send an update only when the state changes, not every second.
- [ ] Lock Screen and expanded Dynamic Island: state, time, "Pauza" or "Wznów", and "Zakończ". The height limit is 160 points. Compact: microphone and time. Interrupted: "Przerwane – otwórz Mowę" (R14). Never any transcript text (V5).
- [ ] Three intents (pause, resume, stop) that adopt `LiveActivityIntent`, so iOS runs them in the app's process. They call a handler that `MowaApp` sets, because the widget target can't see `SessionController`. Authentication policy `alwaysAllowed`, hidden from Shortcuts.
- [ ] `SessionController.resume()` only sets an error message today. It must also report the failure, so that the intent can open the app. The session then stays paused and loses nothing.
- [ ] Start the activity in `startSession()`, while the app is in the foreground. Skip it silently when Live Activities are turned off. End it at once when the session ends, also after an error.
- [ ] **Stopping and pausing with the screen locked are new.** Once the microphone closes, iOS may suspend the app before the last stretch is transcribed. Hold a `beginBackgroundTask` from the tap until its text is saved. If the time runs out, the audio stays in the buffer, so nothing is lost.
- [ ] At launch, end activities left by a killed session. A tap on a button with no session running just ends the activity.
- [ ] Known limit for the log: iOS ends a Live Activity after 8 hours. The session goes on.

**Tests (app):** the state and timer date for each `PipelineState`; the intents without a session do nothing to the library; a failed resume leaves the session paused.

**Done when:** the clock runs on the locked phone, the three buttons work as the checks above allow, and the whole text is in the library.

### T8. Accessibility (NFR-11)

**Files:** `RecordingView.swift`, `SessionListView.swift`, `SessionDetailView.swift`, `FirstLaunchView.swift`. Not `SettingsView.swift`.

- [ ] The clock has a fixed size (`RecordingView.swift:62`). Let it grow with the text size and shrink to fit one line.
- [ ] At accessibility text sizes, put "Pauza" above "Zakończ", and stack the details in `SessionRow` and the two search bars in `SessionDetailView` (`ViewThatFits`).
- [ ] VoiceOver announces when a session is interrupted, resumed and saved. It must not read out every new stretch, and the grey text gets the "updates frequently" trait.
- [ ] Check every control for a Polish label, and small orange text for contrast in light mode.

**Done when:** every screen works at the largest text size without cut-off text, and a session can be recorded, found and shared with VoiceOver alone.

### T9. Device check and closing M4

- [ ] Run `mowa-eval` on the test set: 80% and no new errors (V6).
- [ ] 30 minutes of dictation with the list on: final text p90, memory after 5 minutes, battery. Compare with log §7h.
- [ ] Lock Screen: start, lock, "Pauza", "Wznów" after 1 and 10 minutes, a phone call (R14), "Zakończ", then check that the text is complete.
- [ ] Export everything, then paste `Słownik.txt` back into an empty list.
- [ ] Kill the app during a session: the Live Activity disappears at the next launch and the text is recovered.
- [ ] Largest text size and VoiceOver on every screen, the Settings and "Słownik" screens included.
- [ ] Everything in airplane mode (NFR-6).
- [ ] Record the results in the log, update R4 and R14 in the PRD and mark M4 done.
