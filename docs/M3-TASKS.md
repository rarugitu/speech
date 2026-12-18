# M3: Library. Coding tasks

Prepared 2026-12-18 from the code at `d67c05c`. Requirements: [PRD](../prd/PRD-hello.md) §6.4 and §10 (M3).
History and setup: [DEVELOPMENT-LOG.md](DEVELOPMENT-LOG.md).

## 1. What is left

| M3 item | Today | Missing | Task |
|---|---|---|---|
| Export everything (FR-47) | Nothing | All of it. It is the only backup: deleting the app deletes the transcripts. | T1, T2 |
| Copy, share, Markdown and plain text (FR-44) | Copy works. Share sends the text as a string. | A real `.md` / `.txt` file, which the exit check "files open in Files and Notes" needs. | T1, T3 |
| Search (FR-43) | Works, with ł→l and highlighting | The 300 ms check. Search runs on the main thread at every keystroke. Words from different stretches don't match together. | T4, T5 |
| Correcting text (FR-45) | Works | Safe during a running session. Errors are hidden. | T6 |
| Titles (FR-41) | Work | Same as above. The automatic title keeps the old words after a correction. | T6 |
| Deleting (FR-46) | Works, with confirmation | Leftover audio of an interrupted session stays until the next launch. Errors are hidden. | T6 |

Not in M3: tags, folders and favourites (FR-48, P2).

**Exit criteria (PRD §10)**

| Criterion | Covered by |
|---|---|
| *(auto)* Searching 100 seeded sessions takes under 300 ms | T4 (matching, Linux), T5 (with the database, simulator) |
| *(auto)* "zolw" finds "żółw", and "Lodz" finds "Łódź" | T4, T5 |
| *(device)* Exported files open in Files and Notes | T7 |

## 2. Choices to confirm

The tasks assume the recommended option. Each one is cheap to change before its task starts. Once confirmed, record them in the PRD.

| # | Question | Recommended | Why |
|---|---|---|---|
| C1 | Should a search for two words find a session where they are in different stretches? | **Yes.** Every word must occur somewhere in the session, title included. | A stretch is at most 14 s, so today "budżet Kraków" misses a meeting that mentions both a minute apart. |
| C2 | Export all as a folder or a zip? | **A folder** of `.md` files. | FR-47 asks for Markdown files in Files. They open directly, with nothing to unpack. |
| C3 | Timestamps in the exported files? | **Follow the setting** "Pokazuj znaczniki czasu". | No extra switch. |
| C4 | Can a session be renamed or corrected while it is recording or being recovered? | **No**, only afterwards. | The recorder is then the only writer of the session, as `SwiftDataTranscriptSink` already assumes. |

## 3. Rules for every task

- **No database schema change.** `PersistenceStack` stops the app if the store can't be opened, and there is no migration yet. Nothing in M3 needs a new field.
- **Logic goes into `MowaCore`** where possible: only its tests run on PRs.
- **App code isn't compiled on PRs.** Before merging a PR that touches `App/`, build and test it in Xcode (⌘B, ⌘U), or run `gh workflow run CI --ref <branch>` if GitHub has a free macOS runner.
- New files under `App/` need `xcodegen generate`.
- Interface text in Polish (D10), no network (NFR-6).
- Update `DEVELOPMENT-LOG.md` in the same PR.

## 4. Order

| PR | Tasks | Depends on |
|---|---|---|
| A. Export | T1 → T2, T3 | – |
| B. Search | T4 → T5 | – |
| C. Safe edits | T6 | A and B merged (same view files) |
| D. Close M3 | T7 | A, B, C |

Export goes first, because it is the only protection against losing transcripts.

## 5. Tasks

### T1. Core: file names and safe Markdown

**Files:** `TranscriptExport.swift`, new `ExportFileNamer.swift` (both in `Packages/MowaCore/Sources/MowaCore/`), tests.

- [ ] `ExportFileNamer`: `2026-12-12 14.03 Spotkanie.md` from the start time, the title and the format. It sorts by date in Files.
  - Replace `/`, `\`, `:` and control characters; collapse spaces; no leading or trailing dot.
  - Keep Polish letters, in composed Unicode form (NFC).
  - At most 200 UTF-8 bytes, cut between characters and never inside the extension.
  - Empty title: `Bez tytułu`.
- [ ] Names are unique within one export: ` (2)`, ` (3)`… The comparison ignores case, because a Mac's disk usually does too.
- [ ] Markdown escaping in `render`, for the title and the text:
  - a stretch starting with `#`, `-`, `+`, `>` or a number and a dot, such as "12. rocznica", which otherwise becomes a numbered list when timestamps are off;
  - `*`, `_`, `` ` ``, `[`, `]`, `<` and `\` anywhere.
  - Line breaks typed in a correction stay line breaks.
- [ ] Plain text stays exactly as it is.

**Done when:** the new tests pass on Linux and the existing export tests pass unchanged.

### T2. App: export all sessions (FR-47)

**Files:** new `App/Mowa/Persistence/LibraryExporter.swift`, new `App/Mowa/Support/ExportFolderDocument.swift`, `SettingsView.swift`, app tests.

- [ ] `LibraryExporter`, a `@ModelActor`, reads the sessions off the main thread and returns file names with their contents, using T1 and `TranscriptDocument`.
  - Skip sessions without text.
  - Include running and interrupted sessions with the text saved so far.
- [ ] `ExportFolderDocument`, a `FileDocument` that writes a folder `Mowa 2026-12-18 14.03` with `.fileExporter`. The contents stay in memory, so no transcript copies are left in the app's temporary files.
- [ ] Settings, new section "Kopia zapasowa":
  - button "Eksportuj wszystkie sesje", disabled when there are none;
  - progress while preparing;
  - then "Wyeksportowano 42 sesje" (use `PolishFormat.plural`), or the error. Cancelling shows nothing.
  - Footer: usunięcie aplikacji usuwa transkrypcje, więc najpierw zrób kopię.

**Tests (app):**
- four sessions, two of them with the same title and minute and one without text: three files, all with different names;
- corrected text is exported, not the original.

**Done when:** the folder appears in Files with one `.md` per session that has text.

**Check first in Xcode:** that `.fileExporter` accepts a folder document (`.folder`). If not, use `UIDocumentPickerViewController(forExporting:)` with a temporary folder that is deleted afterwards.

### T3. App: share a session as a file (FR-44)

**Files:** new `App/Mowa/Support/TranscriptFile.swift`, `SessionDetailView.swift:148`.

- [ ] `TranscriptFile: Transferable` with a `FileRepresentation` for `.md` and one for `.txt`, named by T1.
- [ ] `ShareLink` uses it in place of the string. "Kopiuj" still copies text.
- [ ] Build the text only when the user shares or copies. Today it is rebuilt with the menu.

**Done when:** sharing to Files saves `2026-12-12 14.03 Spotkanie.md`, and the `.txt` option saves a `.txt`.

**Check first in Xcode:** that iOS knows the Markdown type (`UTType(filenameExtension: "md")`). If not, declare it in `project.yml`.

### T4. Core: search a whole session, and the 300 ms check

**Files:** new `SearchQuery.swift` in MowaCore, `SearchNormalizer.swift:34`, tests.

- [ ] `SearchQuery(_ text:)` normalises the query **once** and keeps its words. Today every stretch normalises it again.
- [ ] `matches(title:segments:)`: every word occurs in the title or in any stretch (C1).
- [ ] `bestSegment(in:)`: the stretch with the most query words, the earliest on a tie. The result row takes its excerpt from it.
- [ ] `SearchNormalizer.matches` stays and uses `SearchQuery`.

**Tests:**
- "zolw" finds "żółw", "Lodz" finds "Łódź";
- two words in different stretches, and one in the title plus one in the text;
- a missing word means no match;
- 100 sessions of 300 stretches, a word that occurs nowhere (the slowest case): under 300 ms.

**Measured 2026-12-18** in the Linux sandbox, not on the phone, with 100 sessions × 300 stretches × 30 words and a word that occurs nowhere:

| | Release | Debug |
|---|---|---|
| Today | 112 ms | 126 ms |
| Query normalised once | 41 ms | 43 ms |

This is the matching alone, without loading from the database. The list also runs it twice per redraw (`SessionListView.swift:33` and `:59`).

### T5. App: search off the main thread

**Files:** new `App/Mowa/Persistence/LibrarySearch.swift`, `SessionListView.swift`, `CoreBridge.swift:16`, app tests.

- [ ] `LibrarySearch`, a `@ModelActor`. For each query word it fetches the stretches whose `normalizedText` contains it, so the database does the filtering. It then combines the session IDs with the title matches (C1) and returns IDs and excerpts.
- [ ] `SessionListView` keeps the results in state:
  - 200 ms after typing stops, as the transcript search does; a new keystroke cancels the old search;
  - the old results stay until the new ones arrive, and "Brak wyników" appears only after a finished search;
  - search again when a session is added, deleted or corrected.
- [ ] `SessionRow` gets its excerpt ready-made instead of sorting all stretches on each redraw.
- [ ] Remove `CoreBridge.matches` once nothing uses it.

**Tests (app), on a store on disk, because an in-memory one hides the loading cost:**
- 100 seeded sessions × 300 stretches: a common word and a missing word, each under 300 ms (median of 5);
- "zolw" and "Lodz" through `LibrarySearch`.
- Fix `MowaTests.swift:31`: its `||` hides that "zolw laka" doesn't match "łąkę". Expect "zolw lake" to match.

**Done when:** the tests pass and typing in the search field doesn't stutter on the phone.

### T6. App: safe rename, correct and delete

**Files:** `SessionController.swift`, new `App/Mowa/Persistence/LibraryEditor.swift`, both session views, app tests.

- [ ] `SessionController.isBusy(_ id:)`: true while the session is recording, stopping or being recovered. For a busy session, disable rename, correct and delete in both views, with the hint "Dostępne po zakończeniu sesji". Today only delete is blocked, and not during recovery.
- [ ] `LibraryEditor`: one place to rename, correct and delete. It replaces the four `try? context.save()` calls in the views. On an error it rolls back and the view shows the message.
- [ ] Deleting an interrupted session also deletes its leftover audio (`AudioBufferStore.removeSession`, through the controller, which owns the buffer). Today the audio stays until the next launch (NFR-7).
- [ ] Correcting one of the first stretches refreshes the title, unless the user set it.

**Tests (app):**
- a correction keeps `originalText` and updates the word count, search text and automatic title, but not a title set by the user;
- an empty new title brings the automatic one back;
- deleting a session removes its stretches and its audio folder.

**Done when:** the tests pass, and during a recording the open session can be read and searched but not changed.

### T7. Device check and closing M3

- [ ] Export all → Files → a folder on the iPhone. Open one `.md` in Files and one in Notes.
- [ ] Share one session as `.md` and one as `.txt`, to Files and to Notes.
- [ ] Check Polish letters, the timestamps and a title with `/` or `:`.
- [ ] Search in the real library: "zolw", "Lodz", two words from different parts of a session.
- [ ] Repeat the export and the search in airplane mode (NFR-6).
- [ ] Record the results in the log, mark M3 done, and change the log's "Export them first (FR-47, not built yet)".
