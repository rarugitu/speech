# Mowa

Private, fully offline dictation for iPhone in Polish and English. Speech is
turned into text on the phone (Parakeet Ultra on the Neural Engine via
[FluidAudio](https://github.com/FluidInference/FluidAudio)); audio is kept only
until it has been transcribed, then deleted. Requirements and decisions:
[prd/PRD-hello.md](prd/PRD-hello.md).

**Start here:** [docs/DEVELOPMENT-LOG.md](docs/DEVELOPMENT-LOG.md) explains what has been
done so far, the decisions behind it, and step-by-step setup, signing and running on the iPhone.

## Repository layout

| Path | What |
|---|---|
| `App/Mowa/` | The iOS app: SwiftUI views (Polish UI), SwiftData storage, session controller |
| `App/MowaTests/` | App unit tests (simulator) |
| `Packages/MowaCore/` | Platform-independent logic: segmentation, on-disk audio buffer, pipeline, search, export. Builds and tests on Linux too |
| `Packages/MowaEngine/` | FluidAudio adapters (Parakeet Ultra, Silero VAD), microphone capture, model loading |
| `scripts/fetch-models.sh` | Downloads the Core ML models into `Models/` and checks their checksums |
| `project.yml` | XcodeGen spec. `Mowa.xcodeproj` is generated from it: don't edit the project by hand |
| `prd/` | Product requirements |

## Building on the Mac

1. Install Xcode 26 or newer (needed for Swift 6.2 package traits and the iOS 26 SDK).
2. `brew install xcodegen git-lfs`
3. `scripts/fetch-models.sh` — downloads the models (~0.7 GB) pinned in `models.lock` into `Models/` and checks their checksums. They are
   bundled into the app and never committed.
4. `xcodegen generate`, then `open Mowa.xcodeproj`.
5. In the Mowa target, *Signing & Capabilities*: *Automatically manage signing*, Team =
   your free **Personal Team** (PRD D3, R10). Installs expire after 7 days: run from Xcode
   again weekly. Don't commit a team ID.
6. On the iPhone: *Settings → Privacy & Security → Developer Mode* on.
7. Select the iPhone and Run. The first launch asks for the microphone and prepares
   the models once.

Re-run `xcodegen generate` after pulling changes that add or move files.

## Tests

- Core logic, on macOS or Linux: `cd Packages/MowaCore && swift test`
- App tests: `xcodebuild -scheme Mowa -destination 'platform=iOS Simulator,name=<iPhone simulator>' test`
  (or ⌘U in Xcode)

CI (`.github/workflows/ci.yml`) runs the core tests on Linux and builds the app and
runs its tests on a macOS simulator, without models.

## Privacy

- No network access in any feature; FluidAudio runs in offline mode.
- Audio goes to a rolling buffer in the app's own storage and each piece is deleted
  as soon as its text is saved. Nothing is kept for playback.
- Transcripts stay on the phone (data protection "until first unlock").
- Test recordings and transcripts used during development are private: never commit
  them (`/TestData/` and audio files are ignored by git).

## Licence

Apache-2.0 for the app's own code (`LICENSE`). Model licences are listed in the app's
About page.
