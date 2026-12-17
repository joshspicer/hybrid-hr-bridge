import Foundation

/// The commit this build came from. Xcode Cloud writes the real hash here (ci_scripts/ci_post_clone.sh);
/// local builds keep "n/a". Pattern from joshspicer/skills ios-project-setup.
nonisolated struct GitCommit {
    static let hash: String = "n/a"

    /// "1.0 (42) · abc1234", shown in Settings and at the top of every log.
    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build)) · \(hash)"
    }
}
