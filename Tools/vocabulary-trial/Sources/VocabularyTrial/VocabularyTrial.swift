import FluidAudio
import Foundation

/// Tries FluidAudio's keyword model on the owner's recordings (docs/M4-TASKS.md, T1).
///
/// Reads `terms.txt` and the recordings in `TestData/vocabulary/`, and writes what the
/// word list would change to `wynik.txt` there. Git ignores that folder.
@main
struct VocabularyTrial {
    /// Minimum similarity between what was heard and a term. Higher is stricter.
    static let similarities: [Float] = [0.6, 0.7]
    static let audioTypes: Set<String> = ["m4a", "wav", "mp3", "caf", "aiff", "flac"]

    static func main() async {
        // Debug builds of FluidAudio otherwise log every word they compare.
        AppLogger.minimumLevel = .warning
        do {
            try await run()
        } catch {
            print("BŁĄD: \(error.localizedDescription)")
            exit(1)
        }
    }

    static func run() async throws {
        // …/Tools/vocabulary-trial/Sources/VocabularyTrial/VocabularyTrial.swift → repo
        var repo = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { repo.deleteLastPathComponent() }
        let folder = repo.appendingPathComponent("TestData/vocabulary", isDirectory: true)
        let ultra = repo.appendingPathComponent("Models/parakeet-ultra-coreml", isDirectory: true)

        guard FileManager.default.fileExists(atPath: ultra.path) else {
            throw TrialError("Brak modelu w \(ultra.path). Uruchom scripts/fetch-models.sh.")
        }
        let termsFile = folder.appendingPathComponent("terms.txt")
        guard FileManager.default.fileExists(atPath: termsFile.path) else {
            throw TrialError("Brak pliku \(termsFile.path).")
        }
        let terms = try CustomVocabularyContext.loadVocabularyFile(at: termsFile).terms
        guard !terms.isEmpty else { throw TrialError("Wpisz hasła do \(termsFile.path).") }

        let recordings = try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { audioTypes.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !recordings.isEmpty else { throw TrialError("Brak nagrań w \(folder.path).") }

        print("Ładowanie modeli. Za pierwszym razem model haseł (ok. 100 MB) pobiera się z internetu…")
        let recognizer = AsrManager(config: .default)
        try await recognizer.loadModels(AsrModels.loadLocal(from: ultra, version: .ultra))
        let keywordModels = try await CtcModels.downloadAndLoad()
        let keywordFolder = CtcModels.defaultCacheDirectory(for: keywordModels.variant)
        let tokenizer = try await CtcTokenizer.load(from: keywordFolder)

        // Terms without token IDs are skipped without a word, so add them here.
        let vocabulary = CustomVocabularyContext(terms: terms.map {
            CustomVocabularyTerm(text: $0.text, aliases: $0.aliases, ctcTokenIds: tokenizer.encode($0.text))
        })
        let spotter = CtcKeywordSpotter(models: keywordModels, blankId: keywordModels.vocabulary.count)
        let rescorer = try await VocabularyRescorer.create(
            spotter: spotter,
            vocabulary: vocabulary,
            // FluidAudio names the rescue pass as the main source of false replacements.
            config: VocabularyRescorer.Config(spotterRescueEnabled: false),
            ctcModelDirectory: keywordFolder
        )
        let boost = ContextBiasingConstants.rescorerConfig(forVocabSize: terms.count).cbw

        var report = "Hasła: " + terms.map(\.text).joined(separator: ", ") + "\n"
        for recording in recordings {
            print("Rozpoznawanie: \(recording.lastPathComponent)")
            let samples = try AudioConverter().resampleAudioFile(recording)
            var state = TdtDecoderState.make(decoderLayers: await recognizer.decoderLayerCount)
            let heard = try await recognizer.transcribe(samples, decoderState: &state, language: .polish)

            report += "\n=== \(recording.lastPathComponent)\n"
            let reference = recording.deletingPathExtension().appendingPathExtension("txt")
            if let said = try? String(contentsOf: reference, encoding: .utf8) {
                report += "Powiedziane: \(said.trimmingCharacters(in: .whitespacesAndNewlines))\n"
            }
            report += "Bez listy:   \(heard.text)\n"

            guard let timings = heard.tokenTimings, !timings.isEmpty else {
                report += "Nic nie rozpoznano.\n"
                continue
            }
            let spotted = try await spotter.spotKeywordsWithLogProbs(
                audioSamples: samples, customVocabulary: vocabulary)
            for similarity in similarities {
                let result = rescorer.ctcTokenRescore(
                    transcript: heard.text,
                    tokenTimings: timings,
                    logProbs: spotted.logProbs,
                    frameDuration: spotted.frameDuration,
                    cbw: boost,
                    minSimilarity: similarity
                )
                report += "Zmiany przy \(similarity): \(result.replacements.count)\n"
                for change in result.replacements {
                    report += "  \(change.originalWord) → \(change.replacementWord ?? "")\n"
                }
            }
        }

        let output = folder.appendingPathComponent("wynik.txt")
        try report.write(to: output, atomically: true, encoding: .utf8)
        print("\n\(report)\nZapisano: \(output.path)")
    }
}

struct TrialError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
