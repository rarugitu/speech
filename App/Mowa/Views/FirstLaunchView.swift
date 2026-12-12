import SwiftUI
import MowaEngine
import UIKit

/// First launch: explanation, microphone permission, one-time model
/// preparation with progress (FR-60).
struct FirstLaunchView: View {
    @Environment(SessionController.self) private var controller
    @Environment(\.openURL) private var openURL
    let onFinished: () -> Void

    private enum Step { case welcome, microphoneDenied, preparing }
    @State private var step: Step = .welcome

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "waveform")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Mowa")
                    .font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 12) {
                    Label("Zamienia mowę na tekst po polsku i po angielsku.", systemImage: "text.bubble")
                    Label("Działa w całości na tym iPhonie, bez internetu.", systemImage: "wifi.slash")
                    Label("Nie przechowuje nagrań: dźwięk jest usuwany zaraz po zamianie na tekst.", systemImage: "lock")
                    Label("Działa także przy zablokowanym ekranie.", systemImage: "iphone")
                }
                .font(.body)

                switch step {
                case .welcome:
                    Button {
                        Task { await begin() }
                    } label: {
                        Text("Zezwól na mikrofon i przygotuj")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                case .microphoneDenied:
                    Text("Bez dostępu do mikrofonu Mowa nie może dyktować. Włącz mikrofon dla Mowy w Ustawieniach.")
                        .foregroundStyle(.secondary)
                    Button("Otwórz Ustawienia") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Sprawdź ponownie") {
                        Task { await begin() }
                    }

                case .preparing:
                    preparationView
                }
            }
            .padding(24)
        }
    }

    @ViewBuilder
    private var preparationView: some View {
        switch controller.engineState {
        case .notPrepared, .preparing:
            VStack(alignment: .leading, spacing: 8) {
                ProgressView()
                Text(progressText)
                    .foregroundStyle(.secondary)
                Text("Przygotowanie modeli odbywa się tylko raz i trwa kilka sekund.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .ready:
            Label("Gotowe", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text("Nie udało się przygotować modeli.")
                    .font(.headline)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Spróbuj ponownie") {
                    Task { await prepare() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var progressText: String {
        if case .preparing(let text) = controller.engineState { return text }
        return "Przygotowywanie modeli…"
    }

    private func begin() async {
        guard await MicrophonePermission.request() else {
            step = .microphoneDenied
            return
        }
        step = .preparing
        await prepare()
    }

    private func prepare() async {
        await controller.prepareEngines()
        if controller.isEngineReady { onFinished() }
    }
}
