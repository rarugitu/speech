import SwiftUI
import MowaEngine

/// Settings (FR-61): live text, timestamps, keep screen on, About, and
/// diagnostics for the M0/M2 measurements (NFR-1, NFR-3).
struct SettingsView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.showTimestamps) private var showTimestamps = true
    @AppStorage(SettingsKey.keepScreenOn) private var keepScreenOn = false
    @AppStorage(SettingsKey.liveText) private var liveText = true
    @State private var timings: [String: TimeInterval] = [:]
    @State private var battery: [BatteryMeasurement] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Tekst na żywo", isOn: $liveText)
                        .onChange(of: liveText) { controller.liveTextSettingChanged() }
                    Toggle("Pokazuj znaczniki czasu", isOn: $showTimestamps)
                } header: {
                    Text("Transkrypcja")
                } footer: {
                    Text("Tekst na żywo pokazuje słowa na szaro w trakcie mówienia, tylko gdy ekran sesji jest widoczny. Wyłączenie oszczędza baterię; tekst końcowy pojawia się wtedy po każdej przerwie.")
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
                    ForEach(Self.timingOrder.filter { timings[$0] != nil }, id: \.self) { key in
                        LabeledContent(Self.timingLabels[key] ?? key, value: PolishFormat.seconds(timings[key] ?? 0))
                    }
                } header: {
                    Text("Diagnostyka")
                } footer: {
                    Text("Czasy przygotowania modeli przy ostatnim uruchomieniu.")
                }
                metricsSection
                memorySection
                batterySection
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

    // MARK: - Measurements (NFR-1, NFR-3, NFR-5)

    private static let timingOrder = ["speechModel", "voiceDetector", "total"]
    private static let timingLabels = [
        "speechModel": "Model mowy",
        "voiceDetector": "Wykrywanie mowy",
        "total": "Razem",
    ]

    @ViewBuilder
    private var memorySection: some View {
        Section {
            if let m = controller.metrics, let start = m.memoryStartMB, let peak = m.memoryPeakMB, let latest = m.memoryLatestMB {
                LabeledContent("Na początku", value: megabytes(start))
                LabeledContent(controller.isSessionActive ? "Teraz" : "Na końcu", value: megabytes(latest))
                LabeledContent("Najwięcej", value: megabytes(peak))
                LabeledContent("Wzrost w sesji", value: (latest - start >= 0 ? "+" : "") + megabytes(latest - start))
            } else {
                Text("Brak pomiarów. Nagraj sesję.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(controller.isSessionActive ? "Pamięć – bieżąca sesja" : "Pamięć – ostatnia sesja")
        } footer: {
            Text("Cel (NFR-5): pamięć nie rośnie wraz z długością sesji. Po kilku minutach „Wzrost w sesji” powinien zostać mniej więcej stały, także po 3 godzinach.")
        }
    }

    private func megabytes(_ value: Double) -> String {
        PolishFormat.number(value, fractionDigits: 0) + " MB"
    }

    @ViewBuilder
    private var metricsSection: some View {
        Section {
            if let m = controller.metrics {
                latencyRow("Tekst na żywo – mediana", m.draftLatencyP50, target: nil)
                latencyRow("Tekst na żywo – 90%", m.draftLatencyP90, target: 1.0)
                latencyRow("Tekst końcowy – mediana", m.finalLatencyP50, target: nil)
                latencyRow("Tekst końcowy – 90%", m.finalLatencyP90, target: 2.0)
                LabeledContent("Szybkość rozpoznawania", value: m.realTimeFactor.map { PolishFormat.number($0, fractionDigits: 0) + "× czasu rzeczywistego" } ?? "–")
                LabeledContent("Odświeżenia na żywo", value: "\(m.draftRuns) (pominięte: \(m.draftSkips))")
                LabeledContent("Fragmenty końcowe", value: "\(m.finalRuns)")
            } else {
                Text("Brak pomiarów. Nagraj sesję.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(controller.isSessionActive ? "Opóźnienia – bieżąca sesja" : "Opóźnienia – ostatnia sesja")
        } footer: {
            Text("Cele (NFR-1): tekst na żywo do 1,0 s, tekst końcowy do 2,0 s po przerwie, dla 90% przypadków.")
        }
    }

    private func latencyRow(_ title: String, _ value: Double?, target: Double?) -> some View {
        LabeledContent(title) {
            if let value {
                let text = PolishFormat.seconds(value)
                if let target, value > target {
                    Text(text).foregroundStyle(.orange)
                } else {
                    Text(text)
                }
            } else {
                Text("–")
            }
        }
    }

    @ViewBuilder
    private var batterySection: some View {
        Section {
            if battery.isEmpty {
                Text("Brak pomiarów. Sesje dłuższe niż minuta zapisują zużycie baterii.")
                    .foregroundStyle(.secondary)
            }
            ForEach(battery) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.startedAt.formatted(date: .abbreviated, time: .shortened))
                        Spacer()
                        Text(percentText(entry))
                            .foregroundStyle(isOverTarget(entry) ? .orange : .primary)
                    }
                    Text("\(PolishFormat.duration(entry.durationSeconds)) · \(Int((entry.startLevel * 100).rounded()))% → \(Int((entry.endLevel * 100).rounded()))% · \(entry.liveTextUsed ? "z tekstem na żywo" : "bez tekstu na żywo")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Bateria")
        } footer: {
            Text("Cele (NFR-3): do 15% na godzinę przy zablokowanym ekranie, do 25% na godzinę z włączonym ekranem i tekstem na żywo. Wiarygodne od ok. 30 minut nagrania; sesje podczas ładowania są pomijane.")
        }
        .task(id: controller.isSessionActive) {
            battery = BatteryLog.load()
        }
    }

    private func percentText(_ entry: BatteryMeasurement) -> String {
        if entry.wasCharging { return "ładowanie" }
        guard let perHour = entry.percentPerHour else { return "za krótka" }
        return PolishFormat.number(perHour, fractionDigits: 1) + "%/h"
    }

    private func isOverTarget(_ entry: BatteryMeasurement) -> Bool {
        guard let perHour = entry.percentPerHour else { return false }
        return perHour > (entry.liveTextUsed ? 25 : 15)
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
