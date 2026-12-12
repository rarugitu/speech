import SwiftUI
import MowaEngine

/// Settings (FR-61): timestamps, keep screen on, About, and diagnostics for
/// the M0 measurements.
struct SettingsView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.showTimestamps) private var showTimestamps = true
    @AppStorage(SettingsKey.keepScreenOn) private var keepScreenOn = false
    @State private var timings: [String: TimeInterval] = [:]

    var body: some View {
        NavigationStack {
            Form {
                Section("Transkrypcja") {
                    Toggle("Pokazuj znaczniki czasu", isOn: $showTimestamps)
                }
                Section {
                    Toggle("Nie wygaszaj ekranu podczas sesji", isOn: $keepScreenOn)
                        .onChange(of: keepScreenOn) { controller.refreshIdleTimer() }
                } footer: {
                    Text("Nagrywanie działa też przy zablokowanym ekranie. Włączony ekran zużywa więcej baterii.")
                }
                Section {
                    NavigationLink("O aplikacji") { AboutView() }
                }
                Section {
                    LabeledContent("Modele", value: engineStateText)
                    ForEach(timings.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: String(format: "%.2f s", timings[key] ?? 0))
                    }
                } header: {
                    Text("Diagnostyka")
                } footer: {
                    Text("Czasy przygotowania modeli przy ostatnim uruchomieniu.")
                }
            }
            .navigationTitle("Ustawienia")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gotowe") { dismiss() }
                }
            }
            .task(id: controller.engineState) {
                timings = await EngineProvider.shared.lastPreparationTimings
            }
        }
    }

    private var engineStateText: String {
        switch controller.engineState {
        case .notPrepared: "Nie załadowane"
        case .preparing(let text): text
        case .ready: "Gotowe"
        case .failed(let message): "Błąd: \(message)"
        }
    }
}

/// Licences and attribution for every bundled model (FR-61, R9).
struct AboutView: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Wersja", value: version)
                Text("Mowa zamienia mowę na tekst w całości na tym iPhonie, bez internetu. Dźwięk jest przechowywany tylko do chwili zamiany na tekst, a potem usuwany.")
                    .font(.footnote)
            }
            Section("Modele i biblioteki") {
                credit(
                    name: "Parakeet Ultra",
                    detail: "Rozpoznawanie mowy. Autor: moondream, na podstawie NVIDIA Parakeet TDT 0.6B v3. Wersja Core ML: FluidInference.",
                    licence: "CC-BY-4.0",
                    url: "https://huggingface.co/moondream/parakeet-ultra"
                )
                credit(
                    name: "Silero VAD",
                    detail: "Wykrywanie mowy i przerw. Wersja Core ML: FluidInference.",
                    licence: "MIT",
                    url: "https://huggingface.co/FluidInference/silero-vad-coreml"
                )
                credit(
                    name: "FluidAudio",
                    detail: "Biblioteka uruchamiająca modele na Neural Engine. Autor: FluidInference.",
                    licence: "Apache-2.0",
                    url: "https://github.com/FluidInference/FluidAudio"
                )
            }
            Section("Aplikacja") {
                credit(
                    name: "Mowa",
                    detail: "Kod aplikacji.",
                    licence: "Apache-2.0",
                    url: "https://github.com/rarugitu/speech"
                )
            }
        }
        .navigationTitle("O aplikacji")
    }

    private func credit(name: String, detail: String, licence: String, url: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.headline)
            Text(detail).font(.footnote)
            Text("Licencja: \(licence)").font(.footnote).foregroundStyle(.secondary)
            if let link = URL(string: url) {
                Link(url, destination: link).font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}
