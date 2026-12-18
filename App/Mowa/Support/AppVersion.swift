import Foundation

/// Which build is installed: version, build number and git commit.
enum AppVersion {
    /// "0.1.0 (1) · d23fa48". The commit ends in "+" when the build had uncommitted changes.
    static let text: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let version = "\(short) (\(build))"
        return commit.map { "\(version) · \($0)" } ?? version
    }()

    /// Written at build time by "Record git commit" in project.yml; nil if git wasn't available.
    private static var commit: String? {
        guard let url = Bundle.main.url(forResource: "build-commit", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let commit = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return commit.isEmpty ? nil : commit
    }
}
