# Mowa: offline dictation for iPhone. PRD

Version 0.4 (draft), 2026-12-12.
Status: content draft. Facts about FluidAudio and the models were checked on 2026-12-12 against FluidAudio's documentation (version 0.17.7) and the Hugging Face model cards.

Changes in v0.4 (owner Q&A, 2026-12-12):
- Speaker labels are dropped (D11). G5, FR-20 to FR-23, the speaker models and the speaker milestone (old M4) are gone, and old M5 is now M4. Accuracy of the text is the top requirement.
- Audio is kept until it is transcribed, then deleted (D4 changed). It goes to a rolling buffer on disk, so a crash no longer loses recorded speech.
- iCloud sync is dropped (D6, FR-50). No paid Apple Developer Program (D3, R10). Update: the first device install showed Xcode needs a signing team, so the app is signed with a free Personal Team (D3, R10).
- The app's interface is in Polish (D10).
- Most sessions are mainly in one language, and Polish speech often contains English words. There is no language lock (D5, FR-10).
- Live words run only while the transcript is on screen. The battery target is split into screen locked and screen on (FR-2, NFR-3).
- Added: what "one pass" means in NFR-2, the ł rule for search (FR-43), cutting long speech at a quiet moment (§8.2), catching up without dropping audio (FR-9), and two new risks with M0 tests (R13, R14).
- The app is called Mowa, Polish for "speech" (Q8).
- Q2 to Q8 are answered. No questions are open.

Earlier versions: v0.3 made Parakeet Ultra the source of saved text (D1) and set the phone to an iPhone 16 Pro or newer (D9). v0.2 checked the facts against FluidAudio's documentation and the model cards, changed live-draft option B to Nemotron Unified, and limited custom vocabulary to English terms.

## 1. Summary

Mowa (Polish for "speech") is a private iPhone app for long dictation sessions in Polish and English. It shows the words on screen while they are spoken, works entirely on the phone with no network, and keeps the transcripts for later. Audio is kept only until it has been transcribed, then deleted.

Speech recognition: Parakeet Ultra, a retrained version of NVIDIA's Parakeet TDT 0.6B v3, running on the iPhone's Neural Engine through the FluidAudio Swift SDK.

## 2. Goals

- **G1 Live text.** Words appear while the person speaks.
- **G2 Long sessions.** Sessions of several hours, including with the screen locked, without losing text.
- **G3 Accuracy.** Stored text in Polish and English has the quality of Parakeet Ultra. This is the top requirement.
- **G4 Offline.** No network access in any feature.
- **G6 Library.** Transcripts are saved, and easy to find, read, copy and export later.

(G5, speaker labels, was dropped in v0.4.)

## 3. Non-goals

- App Store or TestFlight distribution, accounts, payments, analytics, third-party crash reporting.
- Keeping audio after it has been transcribed, and playing audio back.
- Speaker labels, i.e. marking who said what (D11).
- Sync of any kind, iCloud included (D6).
- Audio from files, phone calls or other apps.
- Languages other than Polish and English. Parakeet Ultra supports 25, but only these two are tested.
- A setting that locks the app to one language.
- Translation, summaries or AI rewriting.
- iPad, Mac, Apple Watch, and a keyboard extension for typing into other apps.

## 4. User and context

- One user, the owner, on their own iPhone 16 Pro or newer. Sometimes other people are in the room (meetings, conversations). Their speech is transcribed too, but not labelled by speaker.
- Sessions last from a minute to several hours. The phone lies on a table or sits in a pocket, often with the screen locked.
- Most sessions are mainly in one language. Polish speech often contains English words: names and technical terms.
- Rooms range from quiet to noisy (best effort).

## 5. Settled decisions

| # | Decision | Notes |
|---|---|---|
| D1 | Recognition is Parakeet Ultra through FluidAudio (Core ML on the Neural Engine). Ultra is moondream's retraining of Parakeet TDT 0.6B v3, with the same architecture, 25 languages and API. | Owner decisions, 2026-12-12: first Parakeet v3 through FluidAudio, then Ultra for its accuracy (Polish word error rate on FLEURS 5.5% vs 6.7%). Fallback: Parakeet v3, a one-line change. |
| D2 | Fully offline. All models ship inside the app and load from the app bundle with `AsrModels.load(from:)`. FluidAudio's offline mode is switched on at startup (`ModelHub.offlineMode = true`), so it refuses every download. | With offline mode on, a missing model file raises an error that lists the missing files, instead of starting a download. |
| D3 | Private distribution: installed from Xcode onto the owner's iPhone, with Developer Mode on, signed with a free Apple Account's Personal Team. No App Store, no TestFlight, no paid Apple Developer Program. | Owner, 2026-12-12. First planned without any Apple ID; the first device install showed Xcode requires a team, so Personal Team was chosen. Installs expire after 7 days (R10). |
| D4 | Audio is kept only until it is transcribed. It goes to a rolling buffer in the app's own storage, and each stretch's audio is deleted as soon as its confirmed text is saved. Nothing is kept for playback or later processing. | Owner, 2026-12-12. This replaces "audio is never stored". Usually only a few seconds of audio are on disk. After a crash, leftover audio is transcribed at the next launch, then deleted. |
| D5 | Languages are Polish and English. English words often appear inside Polish sentences. There is no language lock. | Owner, 2026-12-12. Ultra detects the language itself and has no language setting. |
| D6 | Transcripts are stored on the device only. There is no sync. | Owner, 2026-12-12: iCloud sync dropped. |
| D7 | Audio comes only from the microphone (built-in or connected, e.g. AirPods). | |
| D8 | Text appears word by word while speaking. | Ultra is not a streaming model. §8 explains the design. The owner decides how firm this is after seeing M0's numbers. |
| D9 | The phone is an iPhone 16 Pro or newer (A18 Pro chip or later). | Owner, 2026-12-12. |
| D10 | The app's interface is in Polish only. | Owner, 2026-12-12. Dates and numbers use Polish formats. |
| D11 | No speaker labels. | Owner, 2026-12-12: the accuracy of the text comes first. |

## 6. Functional requirements

Priorities: **P0** must be in the first usable version, **P1** should follow soon after, **P2** comes later.

### 6.1 Recording and live text

- **FR-1 (P0)** One tap starts a session and one tap stops it. Sessions can be paused and resumed.
- **FR-2 (P0)** Live draft: words appear on screen while they're spoken (target in NFR-1). Draft words look different from confirmed text (e.g. grey) and may still change. The draft is only worked out while the transcript is on screen. With the screen locked or the app in the background, only confirmed text is produced.
- **FR-3 (P0)** Confirmed text: when the speaker pauses, or after at most 14 s of continuous speech, Parakeet Ultra transcribes that stretch. Its text, with punctuation and capitals, replaces the draft. Only confirmed text is saved.
- **FR-4 (P0)** The session keeps running when the screen locks or the app goes to the background.
- **FR-5 (P0)** Interruptions: during a phone call, Siri or an alarm, the session pauses, then resumes on its own afterwards. Connecting or disconnecting AirPods or another microphone doesn't end the session.
- **FR-6 (P0)** A session can run for at least 3 hours without a break. Memory use stays flat apart from the text itself.
- **FR-7 (P1)** A Lock Screen and Dynamic Island Live Activity shows the elapsed time and has buttons to pause, resume and stop. They work without unlocking where iOS allows it; if iOS won't restart the microphone while locked, resuming opens the app. Transcript text is never shown there (owner, 2026-12-18).
- **FR-8 (P1)** The transcript scrolls automatically. After the user scrolls back, a "jump to live" button appears.
- **FR-9 (P0)** If transcription falls behind (the phone is hot, or only the CPU can be used while locked), the audio waits in the buffer and none of it is dropped. The screen shows that the text is catching up.

### 6.2 Languages

- **FR-10 (P0)** Polish and English are both transcribed without the user choosing a language. Most sessions are mainly in one language, and Polish sentences often contain English words (names, technical terms). The M0 test set includes such sentences, and errors on the English words are counted separately.

### 6.3 Vocabulary

- **FR-30 (P1)** A custom word list (names, jargon, optional misspelled variants) is applied to confirmed text. FluidAudio supports this for Parakeet TDT models such as Ultra, but not in streaming mode. Its keyword model (Parakeet CTC 110M) is English-only. The main use is English names and terms inside Polish speech, which is untested (R4). Polish terms can't be boosted: the keyword model has no Polish letters. A text rule covers them: it corrects words that match a term or one of its listed variants. Polish endings are kept, and a word is left alone when the rule isn't sure. If the keyword model isn't good enough, the text rule ships alone (owner, 2026-12-18).

### 6.4 Library

- **FR-40 (P0)** Sessions save automatically as they go: each confirmed stretch is written straight away, and the audio behind it is deleted. A crash, kill or empty battery loses at most the last second of audio. The rest is transcribed at the next launch.
- **FR-41 (P0)** The session list shows date, start time, duration, word count and a title. The title is taken from the first words and can be edited once the session has ended.
- **FR-42 (P0)** The session view shows the full transcript with timestamps.
- **FR-43 (P0)** Full-text search across all sessions ignores case and Polish accents, so "zolw" finds "żółw". Unicode doesn't define "ł" as "l" plus an accent mark, so standard accent folding leaves it unchanged. Search needs an explicit ł→l rule, applied to both the stored text and the query. A query of several words finds a session when all of them are in the same stretch, or all in the title (owner, 2026-12-18).
- **FR-44 (P0)** A session can be copied or shared as plain text or Markdown, with or without timestamps.
- **FR-45 (P1)** The user can correct the text of any stretch, and corrections are kept. A session that is recording or being recovered can be read but not changed (owner, 2026-12-18).
- **FR-46 (P0)** A session can be deleted, with a confirmation step.
- **FR-47 (P1)** All sessions can be exported at once as Markdown files to the Files app, as a backup. With no sync, this is how a copy gets off the phone. The export is a folder with one file per session; timestamps follow the setting in FR-61 (owner, 2026-12-18). From M4 the folder also holds the custom word list as a text file.
- **FR-48 (P2)** Tags or folders, and favourites.

### 6.5 Setup and settings

- **FR-60 (P0)** On first launch the app asks for microphone permission with a short explanation, then prepares the models once (Neural Engine compilation, a few seconds) while showing progress.
- **FR-61 (P0)** Settings cover showing timestamps, an option to keep the screen on during sessions, and an About page with model licences and attribution.
- **FR-62 (P1)** The custom vocabulary editor (FR-30). A list can be pasted in as text, which is how a backup is restored. Changes apply from the next session (owner, 2026-12-18).

## 7. Non-functional requirements

Targets marked *provisional* are set properly from the measurements in M0.

- **NFR-1 Latency (provisional).** Live words appear within 1.0 s of being spoken (90th percentile). Confirmed text appears within 2.0 s of the speaker pausing (90th percentile). Measured on the owner's iPhone.
- **NFR-2 Accuracy.** On the owner's test set (M0), confirmed text is no more than 1 percentage point worse in word error rate than Parakeet Ultra transcribing the same recordings in one pass. "One pass" means FluidAudio's `SlidingWindowAsrManager` run over each whole recording. In other words, the app's chunking must not damage the model's quality. Absolute Polish and English targets come from the M0 baseline. Errors on English words inside Polish sentences are reported separately.
- **NFR-3 Battery (provisional).** Screen locked, confirmed text only: at most 15% of the battery per hour. Screen on with live words: at most 25% per hour. The 25% is a placeholder, set properly in M0.
- **NFR-4 Heat.** When the phone heats up, the app first slows the live draft, then lets confirmed text fall behind, with the audio waiting on disk. It never stops a session or drops audio because of heat.
- **NFR-5 Memory.** Memory doesn't grow with session length, and peak use stays well within the limit for an iPhone Pro (measured in M0).
- **NFR-6 Offline.** No network requests in any flow. Checked by running every flow in airplane mode and by inspecting network activity in Instruments.
- **NFR-7 Privacy.** Audio is on disk only until it is transcribed: once a session is complete, no audio files remain. Buffer files are excluded from device backups and never exported. Audio and transcripts use iOS data protection class "until first unlock", so recording and saving keep working while the phone is locked. Checked by inspecting the app's files after sessions and after crash recovery.
- **NFR-8 Reliability.** If the app is killed mid-session, at most the last second of audio is lost. On the next launch, the leftover audio is transcribed, the interrupted session is completed, and the audio is deleted.
- **NFR-9 Start time.** After the first launch, recording starts within 1 s of tapping. Models load when the app opens.
- **NFR-10 App size.** About 0.7–1.9 GB, depending on the M0 choices (§9). This is fine for a private install.
- **NFR-11 Accessibility (P1).** Dynamic Type, plus Polish VoiceOver labels on every control.

## 8. Models and live text

### 8.1 Which model does what

| Job | Model | When it runs | Status |
|---|---|---|---|
| Saved text (final pass) | Parakeet Ultra | At each pause, or after 14 s of continuous speech | Decided (D1) |
| Live grey words (draft pass) | Option A: Parakeet Ultra again, on the current stretch every 0.5–1 s. Option B: Nemotron Unified ASR 0.6B, an extra streaming model. | While someone speaks and the transcript is on screen | M0 decides. A first; B only if A is too slow or uses too much battery (§8.2). |
| Finding pauses | Silero VAD | Throughout the session | Decided |
| Custom vocabulary (P1) | Parakeet CTC 110M, alongside Ultra | During the final pass | English terms only (including English words in Polish speech), unless M0 shows Polish works |

So the app has one speech-to-text model (Ultra, with option A) or two (Ultra plus Nemotron Unified, with option B). Nemotron Unified would only ever produce the live grey words. The saved text always comes from Ultra.

### 8.2 Live words

Parakeet Ultra, like Parakeet v3, is not a streaming model: it transcribes a finished stretch of audio, up to a 15 s window, in one go. FluidAudio's `SlidingWindowAsrManager` runs it over long audio in overlapping ~15 s chunks. That suits recordings, not word-by-word text.

FluidAudio's streaming models:

| Model | Languages | Latency | Polish |
|---|---|---|---|
| Parakeet EOU 120M | English | chunks from 160 ms | No |
| Nemotron Speech Streaming 0.6B | English | 0.56–2.24 s | No |
| Nemotron 3.5 ASR Streaming Multilingual 0.6B | en, es, fr, it, pt, de, zh, ja | 0.56–4.48 s | No |
| Parakeet Unified 0.6B | English | 2.08 s by default | No |
| Nemotron Unified ASR 0.6B | 25 European languages | 0.56, 1.12 or 2.08 s | Yes |

So the app uses two passes, like Apple's own "volatile" and "final" speech results:

1. **Draft pass (live):** produces words as they're spoken. They may change and are shown in grey. It runs only while the transcript is on screen.
2. **Final pass:** Parakeet Ultra transcribes each finished stretch, applying the custom vocabulary. Stretches are cut at pauses detected by voice activity detection (VAD), and are at most 14 s long. This text replaces the draft and is the only text saved.

M0 measures the draft-pass options on the owner's iPhone:

| Option | How | Pros | Cons |
|---|---|---|---|
| A | Run Parakeet Ultra again on the growing current stretch every 0.5–1 s. | One model. Polish is supported. Draft and final look alike. | Highest battery and heat cost, since every update reprocesses the stretch. |
| B | Nemotron Unified ASR 0.6B, streaming at 0.56 s latency, with the language set to Polish, English or automatic. | True streaming that includes Polish. Cheaper per update. | A second large model: about 1.2 GB, or 0.6 GB as int8 (the int8 version lost accuracy on French in FluidAudio's check). Polish was only spot-checked (5 clips). |
| Fallback | No word-by-word draft: text appears after each pause. | Simplest and cheapest. | Doesn't meet D8. |

**Decision rule:** choose A if it meets NFR-1 and the screen-on battery target in NFR-3 on the owner's phone. Otherwise choose B if its Polish drafts, English words included, are readable. Otherwise the fallback is the candidate: the owner decides after M0's numbers whether it's acceptable for now (D8), and this is revisited when new models arrive.

**Pipeline:** microphone (16 kHz mono) → audio buffer (in memory, written to disk every second as 16-bit audio: about 115 MB per hour if it ever fills, normally a few seconds) → VAD (Silero: a stretch ends after 0.75 s of silence; if speech goes on, the stretch is cut by 14 s at the quietest moment of its last ~2 s, not mid-word) → draft pass, only while on screen → screen. At each pause: final pass (Parakeet Ultra with vocabulary) → database → delete that stretch's audio → screen.

## 9. Architecture and technology

- **App:** SwiftUI, Swift 6, minimum iOS 26 (assumption: M0 checks the iOS version on the phone). Runs on an iPhone 16 Pro or newer (D9). Interface in Polish (D10). FluidAudio itself needs iOS 17 or later.
- **FluidAudio:** Apache 2.0 licence. Added with Swift Package Manager at a pinned version (0.17.7 is the version its README gives on 2026-12-12), through the local wrapper package `Packages/MowaEngine`, which declares it with `traits: []`. FluidAudio 0.17.7 has a single package trait, `NemoTextProcessing` (on by default), and switching it off leaves out the NeMo text-normalisation engine, which has no Polish anyway. (v0.3 wrongly named a `Diarizer` trait.) Package traits need Swift 6.2 / Xcode 26.
- **Models:** shipped in the app bundle and loaded from there.

  | Model | Used for | Size, about | Licence |
  |---|---|---|---|
  | Parakeet Ultra: Preprocessor, Encoder, Decoder and JointDecisionv3 `.mlmodelc`, plus its vocabulary JSON | Saved text, and the live draft with option A | 630 MB | CC-BY-4.0 |
  | Silero VAD | Finding pauses | under 10 MB | MIT |
  | Parakeet CTC 110M (P1) | Custom vocabulary | 100 MB | CC-BY-4.0 |
  | Nemotron Unified ASR 0.6B streaming encoder, only with option B | Live draft | 0.6–1.2 GB | OpenMDW-1.1 |

  The models are too big for git. A script fetches them on the Mac at build time and checks their checksums.
- **Compute:** the Neural Engine and CPU only, never the GPU, because iOS blocks GPU work from apps in the background. FluidAudio states that its Neural Engine models, Ultra included, support background transcription on iOS. M0 still tests this (R2).
- **Audio:** AVAudioEngine with an AVAudioSession set up for recording. The background mode `audio` keeps the session alive while the phone is locked. Microphone processing (e.g. voice processing on or off) is tuned in M1. The audio buffer is a set of short files in Application Support, excluded from backup, each deleted once its stretch is saved (D4).
- **Storage:** SwiftData with the models Session and Segment. The custom vocabulary is a JSON file of its own, so that it needs no database change (owner, 2026-12-18). Each Segment also stores a normalised copy of its text for search (lower case, accents removed, ł→l; FR-43). Switch to SQLite full-text search only if that gets slow.
- **Licence and repo:** the app's own code is Apache-2.0 (`LICENSE`). The repo is public, so model files, test recordings and transcripts are never committed (`.gitignore`). Model licences are listed on the About page (FR-61, R9).
- **Testability:** the audio source is swappable (microphone or file). That way the whole pipeline runs on recorded test files in the simulator, in CI and on the device.
- **Build and CI:** Xcode on the owner's Mac. The repo is github.com/rarugitu/speech. CI runs on GitHub Actions macOS runners (build and unit tests on the simulator). The app reaches the phone by installing from Xcode (D3). This Linux sandbox can't build iOS apps. Checks that need the real phone (speed, battery, locked screen, microphone) are done by the owner at each milestone's end.

## 10. Milestones

Each milestone lists its tasks and exit criteria. Exit criteria are marked *(auto)* for checks CI can run and *(device)* for checks the owner runs on the iPhone.

### M0: Feasibility test on the owner's iPhone

A throwaway test app that answers the open technical questions before the real build starts.

- First, install a hello-world app on the phone from Xcode, signed the way D3 describes (R10).
- Build the test set: 20–30 minutes of the owner's own recordings (Polish, English, and Polish with English words; mostly one speaker, some with several people), with corrected reference transcripts. These recordings are for development only, are kept outside the app, and need the consent of everyone recorded.
- Ship Parakeet Ultra in the app with FluidAudio's offline mode on, and load it with no network on the owner's phone. Measure the first-launch preparation time, cold and warm load times, and peak memory. If Ultra doesn't load or run on the Neural Engine, fall back to Parakeet v3 (R7).
- Get baseline word error rates per language: Parakeet Ultra in one pass (NFR-2) and through the app's chunking pipeline. Count errors on English words inside Polish sentences separately.
- Prototype draft options A and B. Measure latency, battery per hour and heat over 30 minutes each, and judge whether the Polish drafts (English words included) are readable.
- Lock the screen for 30 minutes with transcription running. Confirm Neural Engine inference keeps working in the background on the owner's iOS version (R2).
- During a locked session, use the camera and other heavy apps for 10 minutes. Check whether iOS ends the dictation app (R13).
- Take a phone call during a locked session. Check whether the session resumes by itself afterwards (FR-5, R14).
- Try custom vocabulary on English names inside Polish speech, and on Polish names (R4).

**Exit:** a short report with the numbers. It records how the app is signed, the draft option chosen (A, B or fallback), the final NFR targets, whether locked-screen use works, whether the app survives memory pressure and phone calls while locked, and whether vocabulary works for English words in Polish speech and for Polish terms.

### M1: Core dictation (P0, no live draft yet)

Recording, the on-disk audio buffer, final text after each pause, bundled models, background running and interruptions, catching up without dropping audio, saving as it goes, crash recovery, the session list and session view, first-launch setup, and the Polish interface.

**Exit:**
- *(auto)* The pipeline produces the expected transcript from test files.
- *(auto)* Stopping the pipeline mid-file and restarting it gives the complete transcript, and no audio files remain.
- *(device)* A 1-hour session with the screen locked gives a complete transcript.
- *(device)* Every flow works in airplane mode.
- *(device)* There are no audio files in the app's files after a session.
- *(device)* After the app is killed mid-session, the next launch completes the transcript, then deletes the audio.

### M2: Live words (P0)

The chosen draft option, the draft and confirmed styles, auto-scroll, and slowing down when the phone gets hot.

**Exit:**
- *(device)* NFR-1 and NFR-3 are met.
- *(device)* A 3-hour session keeps memory flat.

### M3: Library (P0/P1)

Accent-insensitive search (with the ł rule), copy and share, Markdown and plain-text export, editing text, deleting, titles, and exporting everything.

**Exit:**
- *(auto)* Searching 100 seeded sessions takes under 300 ms.
- *(auto)* "zolw" finds "żółw", and "Lodz" finds "Łódź".
- *(device)* Exported files open in Files and Notes.

**Done 2026-12-18**, checked on the owner's iPhone. The 300 ms test with the real database still has to run once on a simulator.

### M4: Vocabulary, settings, finishing touches (P1/P2)

The custom vocabulary editor, settings, the About page with licences, and the Live Activity.

**Exit:**
- *(device)* Vocabulary terms are fixed in at least 80% of their occurrences in the test set, with no new errors (provisional). This covers English terms, including inside Polish speech, and Polish terms that the text rule can correct. The 80% counts the occurrences that are wrong without the list (owner, 2026-12-18).

(In v0.3, M4 was speaker labels and this was M5.)

## 11. Risks and uncertainties

| # | Risk | What we do |
|---|---|---|
| R1 | Word-by-word text from Parakeet Ultra, which isn't a streaming model. The only FluidAudio streaming model with Polish is Nemotron Unified, a second large model. | M0 chooses option A, B or the fallback (§8.2). |
| R2 | Transcribing with the screen locked. iOS blocks GPU work in the background. Neural Engine work in the background reportedly works on iOS 26 but was reported broken in an iOS 27 beta, and Apple treats the compute unit as a preference only. | Test in M0. Fallbacks: CPU-only processing while locked (slower; text may fall behind, FR-9) or a keep-the-screen-on mode. |
| R3 | Accuracy on the owner's audio (accent, distance from the phone, noise, English words inside Polish sentences). | Baseline in M0. |
| R4 | Custom vocabulary. FluidAudio's word boosting works only on whole stretches, and its keyword model (Parakeet CTC 110M) is English-only, so Polish terms probably won't be boosted. Whether it catches English words inside Polish speech is untested. | Test in M0. Limit FR-30 to what works, or drop it. |
| R5 | Removed in v0.4 (speaker labels dropped). | |
| R6 | Battery and heat over multi-hour sessions with one or two models running. | Measure in M0 and M2, and slow down gracefully (NFR-4). |
| R7 | FluidAudio is young and its API changes quickly. Ultra's encoder is int8, and FluidAudio's published Ultra results come from Macs. One of its int8 models failed to load on the iPhone 14 Pro's A16 chip (issue #828). Newer chips weren't reported either way. | Pin the version. M0 loads Ultra on the owner's phone first. Fallback: Parakeet v3, whose encoder isn't int8. |
| R8 | iOS 27 introduced Core AI as Core ML's successor, and FluidAudio is built on Core ML. FluidInference already publishes Core AI versions of some models (e.g. Nemotron Unified). | Low risk for a private app. Watch FluidAudio releases. |
| R9 | Licences, checked 2026-12-12. FluidAudio: Apache 2.0. Parakeet Ultra and v3: CC-BY-4.0, though NVIDIA's own page cites its Open Model License for v3. Nemotron Unified: OpenMDW-1.1. Silero VAD: MIT. Parakeet CTC 110M: CC-BY-4.0. | All allow private use. List every model with attribution on the About page. |
| R10 | App signing with a free Personal Team (D3). The install expires after 7 days and the app then won't open until it is run from Xcode again. Free teams also limit capabilities and the number of apps per device. | Settled 2026-12-12: Xcode required a team, Personal Team chosen. Reinstall from Xcode at least weekly; reinstalling over the app keeps the transcripts as long as the bundle ID and team stay the same. Don't delete the app from the phone: that deletes the transcripts (export first, FR-47). |
| R11 | The build loop. iOS apps need macOS and Xcode, and some checks need the real phone. | The loop runs on the owner's Mac and on GitHub Actions macOS runners, and the owner signs off device checks. |
| R12 | First-launch model preparation on the Neural Engine. FluidAudio measured about 3.5 s for Parakeet v3 on an iPhone 16 Pro Max. Ultra's encoder is a little bigger. | Low. Show a short progress indicator. |
| R13 | iOS ending the app in the background. With 0.7–1.9 GB of models loaded, a locked session is an early candidate when iOS needs memory, e.g. when the camera opens. Recording stops until the app is opened again. | Test in M0. Unload the draft model while locked, since the draft doesn't run then (FR-2). Crash recovery (NFR-8) keeps everything recorded up to that point. |
| R14 | Resuming after a phone call while locked. iOS may not let an app restart the microphone from the background. | Test in M0. Fallback: the Live Activity shows the session as paused, with a way back into the app. |

## 12. Open questions

None.

Answered on 2026-12-12:
- **Q1** Which iPhone: an iPhone 16 Pro or newer (D9). M0 checks the iOS version on the phone.
- **Q2** No paid Apple Developer Program. Signed with a free Personal Team, since Xcode requires a team (D3, R10). iCloud sync is dropped (D6).
- **Q3** English words appear inside Polish sentences. Most sessions are mainly in one language. No language lock (D5, FR-10).
- **Q4** Speaker labels are dropped. Audio is kept only until it is transcribed (D4, D11).
- **Q5** The interface is in Polish (D10).
- **Q6** Yes, sessions keep running with the screen locked (G2, FR-4).
- **Q7** The owner's Mac with Xcode, plus GitHub Actions macOS runners. Repo: github.com/rarugitu/speech.
- **Q8** The app is called Mowa, Polish for "speech".
- **Q9** Parakeet Ultra, not v3 (D1).
- How firm D8 (word-by-word text) is gets decided after M0's numbers.

## 13. References

- FluidAudio: https://github.com/FluidInference/FluidAudio and https://docs.fluidinference.com
  - Offline-only mode: the "Offline-only mode" section of the README
  - Manual (offline) model loading: https://docs.fluidinference.com/asr/manual-model-loading
  - Custom vocabulary: https://docs.fluidinference.com/asr/custom-vocabulary
  - Model catalog: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Models.md
  - Parakeet Ultra in FluidAudio: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/ParakeetUltra.md
  - Benchmarks: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md
  - Issue #828 (int8 models on A16): https://github.com/FluidInference/FluidAudio/issues/828
- Parakeet Ultra: https://huggingface.co/moondream/parakeet-ultra and Core ML version https://huggingface.co/FluidInference/parakeet-ultra-coreml
- Parakeet TDT 0.6B v3 (Ultra's base, and the fallback): https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 and Core ML version https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml
- Nemotron Unified ASR 0.6B: https://huggingface.co/nvidia/nemotron-labs-unified-asr-0.6b and Core ML version https://huggingface.co/FluidInference/nemotron-labs-unified-asr-0.6b-coreml
- Silero VAD (Core ML): https://huggingface.co/FluidInference/silero-vad-coreml
- Parakeet CTC 110M (Core ML, vocabulary): https://huggingface.co/FluidInference/parakeet-ctc-110m-coreml
- Background GPU limits: https://developer.apple.com/documentation/metal/preparing-your-metal-app-to-run-in-the-background
- Neural Engine in the background (forum report): https://developer.apple.com/forums/thread/832048
- Core AI (iOS 27): https://developer.apple.com/wwdc26/guides/ios/
