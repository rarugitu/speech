import Charts
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import MowaCore
import MowaEngine

private enum BackupResult {
    case exported(Int, inAppFolder: Bool)
    case failed(String)
}

/// Settings (FR-61): live text, timestamps, keep screen on, backup (FR-47), About, and
/// diagnostics for the M0/M2 measurements (NFR-1, NFR-3, NFR-5).
struct SettingsView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var sessions: [SessionRecord]
    @AppStorage(SettingsKey.showTimestamps) private var showTimestamps = true
    @AppStorage(SettingsKey.keepScreenOn) private var keepScreenOn = false
    @AppStorage(SettingsKey.liveText) private var liveText = true
    @State private var timings: [String: TimeInterval] = [:]
    @State private var battery: [BatteryMeasurement] = []
    @State private var isPreparingBackup = false
    @State private var isSavingBackup = false
    @State private var backupFolder: ExportFolderDocument?
    @State private var backupResult: BackupResult?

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
                backupSection
                Section {
                    NavigationLink("O aplikacji") { AboutView() }
                }
                Section {
                    LabeledContent("Modele", value: engineStateText)
                    ForEach(Self.timingOrder.filter { timings[$0] != nil }, id: \.self) { key in
                        LabeledContent(Self.timingLabels[key] ?? key, value: timingText(timings[key] ?? 0))
                    }
                } header: {
                    Text("Diagnostyka")
                } footer: {
                    Text("Czasy przygotowania modeli przy ostatnim uruchomieniu.")
                }
                metricsSection
                memorySection
                batterySection
                Section {
                    LabeledContent("Wersja", value: AppVersion.text)
                        .textSelection(.enabled)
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
            .fileExporter(
                isPresented: $isSavingBackup,
                document: backupFolder,
                contentTypes: [.folder],
                defaultFilename: backupFolder?.export.folderName,
                onCompletion: { backupFinished($0) },
                onCancellation: { backupFolder = nil }
            )
        }
    }

    // MARK: - Backup (FR-47)

    private var backupSection: some View {
        Section {
            Button {
                Task { await exportAll(toAppFolder: true) }
            } label: {
                HStack {
                    Text("Eksportuj wszystkie sesje")
                    if isPreparingBackup {
                        Spacer()
                        ProgressView()
                            .accessibilityLabel("Przygotowywanie kopii")
                    }
                }
            }
            .disabled(sessions.isEmpty || isPreparingBackup)
            Button("Eksportuj w inne miejsce…") {
                Task { await exportAll(toAppFolder: false) }
            }
            .disabled(sessions.isEmpty || isPreparingBackup)
            switch backupResult {
            case .exported(let count, let inAppFolder):
                Text("Wyeksportowano \(count) \(PolishFormat.plural(count, one: "sesję", few: "sesje", many: "sesji"))"
                    + (inAppFolder ? ". Pliki → Na moim iPhonie → Mowa → Kopie zapasowe." : ""))
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.orange)
            case nil:
                EmptyView()
            }
        } header: {
            Text("Kopia zapasowa")
        } footer: {
            Text("Zapisuje folder z plikiem Markdown dla każdej sesji, która ma tekst: w aplikacji Pliki, w folderze Mowa na tym iPhonie. Usunięcie aplikacji usuwa transkrypcje razem z tym folderem, więc najpierw wyeksportuj je w inne miejsce, np. na iCloud Drive.")
        }
    }

    private func exportAll(toAppFolder: Bool) async {
        isPreparingBackup = true
        backupResult = nil
        defer { isPreparingBackup = false }
        do {
            let export = try await LibraryExporter.exportAll(from: context.container, includeTimestamps: showTimestamps)
            guard !export.files.isEmpty else {
                backupResult = .failed("Żadna sesja nie ma jeszcze tekstu do wyeksportowania.")
                return
            }
            if toAppFolder {
                _ = try await BackupFolder.save(export)
                backupResult = .exported(export.files.count, inAppFolder: true)
                return
            }
            backupFolder = ExportFolderDocument(export: export)
            isSavingBackup = true
        } catch {
            backupResult = .failed("Nie udało się zrobić kopii: \(error.localizedDescription)")
        }
    }

    private func backupFinished(_ result: Result<URL, any Error>) {
        let count = backupFolder?.export.files.count ?? 0
        backupFolder = nil
        switch result {
        case .success:
            backupResult = .exported(count, inAppFolder: false)
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            backupResult = .failed("Nie udało się zapisać kopii: \(error.localizedDescription)")
        }
    }

    // MARK: - Measurements (NFR-1, NFR-3, NFR-5)

    private static let timingOrder = ["speechModel", "voiceDetector", "total"]
    private static let timingLabels = [
        "speechModel": "Model mowy",
        "voiceDetector": "Wykrywanie mowy",
        "total": "Razem",
    ]

    /// "< 0,01 s" instead of "0,00 s" for a step that was near-instant (the voice
    /// detector on a warm launch).
    private func timingText(_ seconds: TimeInterval) -> String {
        seconds < 0.005 ? "< " + PolishFormat.seconds(0.01) : PolishFormat.seconds(seconds)
    }

    /// Memory (NFR-5). Growth counts from 5 minutes in: the footprint at the very start is
    /// taken before the speech model has run, so "end − start" alone mixes a one-time jump
    /// with real growth (2026-12-14: 52 → 664 MB with no way to tell which). With the
    /// screen locked the footprint drops to ~60 MB and back (2026-12-17, about 20 times an
    /// hour); growth and the rate use each minute's highest sample, so drops don't count.
    @ViewBuilder
    private var memorySection: some View {
        Section {
            if let t = controller.metrics?.memory, let start = t.startMB, let peak = t.peakMB, let latest = t.latestMB {
                LabeledContent("Na początku", value: megabytes(start))
                LabeledContent("Po 5 minutach", value: t.warmMB.map(megabytes) ?? "–")
                LabeledContent(controller.isSessionActive ? "Teraz" : "Na końcu", value: megabytes(latest))
                LabeledContent("Najwięcej", value: megabytes(peak))
                if !controller.isSessionActive, let after = t.afterSessionMB {
                    LabeledContent("Po zakończeniu", value: megabytes(after))
                }
                LabeledContent("Spadki pamięci", value: "\(t.dropCount)")
                LabeledContent("Wzrost od 5. minuty", value: t.growthSinceWarmMB.map(signedMegabytes) ?? "–")
                LabeledContent("Tempo wzrostu") {
                    if let rate = t.growthPerHourMB {
                        let text = signedMegabytes(rate) + "/h"
                        if rate > MemoryTimeline.growthRateWarningMBPerHour {
                            Text(text).foregroundStyle(.orange)
                        } else {
                            Text(text)
                        }
                    } else {
                        Text("–")
                    }
                }
                if t.points.count >= 2 {
                    MemoryChart(timeline: t)
                        .padding(.vertical, 8)
                }
            } else {
                Text("Brak pomiarów. Nagraj sesję.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(controller.isSessionActive ? "Pamięć – bieżąca sesja" : "Pamięć – ostatnia sesja")
        } footer: {
            Text("Cel (NFR-5): pamięć nie rośnie wraz z długością sesji. Skok na początku, gdy model mowy zaczyna pracować, się nie liczy: wzrost jest liczony od 5. minuty, z najwyższej wartości w każdej minucie. „Tempo wzrostu” (po ok. 20 minutach) powinno być bliskie zera, także po 3 godzinach; powyżej 25 MB/h jest na pomarańczowo (próg roboczy). Przy zablokowanym ekranie pamięć modelu bywa na chwilę zwalniana poza aplikacją (spadek do ok. 60 MB); „Spadki pamięci” liczą takie chwile i nie są wyciekiem. Linia na wykresie to najwyższa wartość w minucie, jaśniejsze pole sięga do najniższej. „Po zakończeniu” nie wlicza się do wzrostu. Przesuń palcem po wykresie, aby odczytać wartości.")
        }
    }

    private func megabytes(_ value: Double) -> String {
        PolishFormat.number(value, fractionDigits: 0) + " MB"
    }

    private func signedMegabytes(_ value: Double) -> String {
        (value.rounded() >= 0 ? "+" : "−") + megabytes(abs(value))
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
                if let paused = m.stretchesEndedByPause, let cut = m.stretchesCutAtMaxLength {
                    LabeledContent("Zakończone przerwą", value: "\(paused)")
                    LabeledContent("Cięte po 14 s mowy", value: "\(cut)")
                }
            } else {
                Text("Brak pomiarów. Nagraj sesję.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(controller.isSessionActive ? "Opóźnienia – bieżąca sesja" : "Opóźnienia – ostatnia sesja")
        } footer: {
            Text("Cele (NFR-1): tekst na żywo do 1,0 s, tekst końcowy do 2,0 s po przerwie, dla 90% przypadków. Tekst końcowy jest mierzony od przerwy, więc fragmenty cięte po 14 s ciągłej mowy się do niego nie liczą.")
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
                    Text("\(PolishFormat.duration(entry.durationSeconds)) · ok. \(Int((entry.startLevel * 100).rounded()))% → \(Int((entry.endLevel * 100).rounded()))% · \(entry.liveTextUsed ? "z tekstem na żywo" : "bez tekstu na żywo")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Bateria")
        } footer: {
            Text("Cele (NFR-3): do 15% na godzinę przy zablokowanym ekranie, do 25% na godzinę z włączonym ekranem i tekstem na żywo. iOS podaje aplikacjom poziom baterii zaokrąglony do 5%, więc może się różnić od paska stanu, a wynik jest zakresem: im dłuższa sesja, tym węższy. Pomarańczowy: zużycie może przekraczać cel. Wynik od 20 minut nagrania (krótsze: „za krótka”), bez sesji podczas ładowania.")
        }
        .task(id: controller.isSessionActive) {
            battery = BatteryLog.load()
        }
    }

    private func percentText(_ entry: BatteryMeasurement) -> String {
        if entry.wasCharging { return "ładowanie" }
        guard let range = entry.percentPerHourRange else { return "za krótka" }
        return PolishFormat.number(range.lowerBound, fractionDigits: 0) + "–"
            + PolishFormat.number(range.upperBound, fractionDigits: 0) + "%/h"
    }

    /// True when the use may be over the target: the top of the range is.
    private func isOverTarget(_ entry: BatteryMeasurement) -> Bool {
        guard let range = entry.percentPerHourRange else { return false }
        return range.upperBound > (entry.liveTextUsed ? 25 : 15)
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

/// The app's footprint per minute over a session (NFR-5). The line is each minute's
/// highest sample: a jump in the first minutes, then flat, is the expected shape; a line
/// that keeps climbing is a leak. The lighter band reaches down to each minute's lowest
/// sample, which shows the drops with the screen locked. The dashed rule marks the
/// 5-minute baseline. Drag across the chart to read a value.
private struct MemoryChart: View {
    let timeline: MemoryTimeline
    @State private var selectedMinute: Double?

    private static let warmUpMinute = MemoryTimeline.warmUpSeconds / 60

    private var selectedPoint: MemoryTimeline.Point? {
        guard let selectedMinute else { return nil }
        return timeline.points.min {
            abs($0.seconds / 60 - selectedMinute) < abs($1.seconds / 60 - selectedMinute)
        }
    }

    var body: some View {
        Chart {
            ForEach(timeline.points, id: \.seconds) { point in
                AreaMark(
                    x: .value("Minuta", point.seconds / 60),
                    yStart: .value("Najmniej (MB)", point.lowestMB),
                    yEnd: .value("Najwięcej (MB)", point.megabytes)
                )
                .foregroundStyle(.blue.opacity(0.25))
                LineMark(
                    x: .value("Minuta", point.seconds / 60),
                    y: .value("Pamięć (MB)", point.megabytes)
                )
                .foregroundStyle(.blue)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if timeline.latestSeconds >= MemoryTimeline.warmUpSeconds {
                RuleMark(x: .value("Minuta", Self.warmUpMinute))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        if selectedPoint == nil {
                            Text("5 min")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
            }
            if let point = selectedPoint {
                RuleMark(x: .value("Minuta", point.seconds / 60))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .foregroundStyle(.secondary)
                    .annotation(
                        position: .top,
                        spacing: 2,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        Text("\(Int((point.seconds / 60).rounded())) min · \(rangeText(point))")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.background.secondary, in: .rect(cornerRadius: 4))
                    }
                PointMark(
                    x: .value("Minuta", point.seconds / 60),
                    y: .value("Pamięć (MB)", point.megabytes)
                )
                .foregroundStyle(.blue)
                .symbolSize(64)
            }
        }
        .chartXSelection(value: $selectedMinute)
        .chartXAxisLabel("min")
        .chartYAxisLabel("MB")
        .frame(height: 160)
        .accessibilityLabel("Pamięć aplikacji w kolejnych minutach sesji: najwięcej i najmniej w każdej minucie")
    }

    /// "668 MB", or "60–668 MB" for a minute with a drop.
    private func rangeText(_ point: MemoryTimeline.Point) -> String {
        let high = PolishFormat.number(point.megabytes, fractionDigits: 0)
        guard point.megabytes - point.lowestMB >= 1 else { return high + " MB" }
        return PolishFormat.number(point.lowestMB, fractionDigits: 0) + "–" + high + " MB"
    }
}

/// Licences and attribution for every bundled model (FR-61, R9).
struct AboutView: View {
    var body: some View {
        List {
            Section {
                LabeledContent("Wersja", value: AppVersion.text)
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
