import Foundation

/// Errors from the engine layer. Descriptions are in Polish (the app's only UI language, PRD D10).
public enum EngineError: Error, LocalizedError, Equatable {
    /// Model files missing from the app bundle (relative paths under `Models/`).
    case modelsMissing([String])
    /// `prepare(progress:)` has not finished successfully yet.
    case notPrepared
    /// The user has not allowed microphone access.
    case microphonePermissionDenied
    /// The audio engine or audio session could not start.
    case audioEngineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelsMissing(let files):
            return "Brakuje plików modeli w aplikacji: \(files.joined(separator: ", ")). "
                + "Uruchom scripts/fetch-models.sh na Macu i zbuduj aplikację ponownie."
        case .notPrepared:
            return "Modele mowy nie są jeszcze przygotowane."
        case .microphonePermissionDenied:
            return "Brak dostępu do mikrofonu. Włącz go w Ustawieniach > Prywatność > Mikrofon."
        case .audioEngineFailed(let detail):
            return "Nie udało się uruchomić nagrywania: \(detail)"
        }
    }
}
