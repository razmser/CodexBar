import AppKit
import CodexBarCore
import Foundation

enum GeminiLoginRunner {
    private static let geminiConfigDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini")
    private static let credentialsFile = "oauth_creds.json"

    private static func clearCredentials() {
        let fm = FileManager.default
        let filesToDelete = [credentialsFile, "google_accounts.json"]
        for file in filesToDelete {
            let path = self.geminiConfigDir.appendingPathComponent(file)
            try? fm.removeItem(at: path)
        }
    }

    struct Result {
        enum Outcome {
            case success
            case missingBinary
            case launchFailed(String)
            /// Google's consumer-tier shutdown was observed: launching Gemini CLI would only fail its
            /// OAuth step, so keep the stored credentials and steer the user to Antigravity instead.
            case consumerTierDeprecated
        }

        let outcome: Outcome
    }

    static func run(
        consumerTierDeprecationObserved: Bool = false,
        onCredentialsCreated: (@Sendable () -> Void)? = nil) async -> Result
    {
        guard !consumerTierDeprecationObserved else {
            return Result(outcome: .consumerTierDeprecated)
        }
        return await Task(priority: .userInitiated) {
            let env = ProcessInfo.processInfo.environment
            guard let binary = BinaryLocator.resolveGeminiBinary(
                env: env,
                loginPATH: LoginShellPathCache.shared.current)
            else {
                return Result(outcome: .missingBinary)
            }

            let tempDir = FileManager.default.temporaryDirectory
            let scriptURL = tempDir.appendingPathComponent("gemini_login_\(UUID().uuidString).command")
            do {
                try Self.writeLoginScript(binary: binary, to: scriptURL, proxy: .current)

                // Clear existing credentials before auth (enables clean account switch).
                Self.clearCredentials()
                if let callback = onCredentialsCreated {
                    Self.watchForCredentials(callback: callback)
                }

                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                try await NSWorkspace.shared.open(scriptURL, configuration: config)

                // Clean up script after Terminal has time to read it
                let scriptPath = scriptURL.path
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                    try? FileManager.default.removeItem(atPath: scriptPath)
                }

                return Result(outcome: .success)
            } catch {
                try? FileManager.default.removeItem(at: scriptURL)
                return Result(outcome: .launchFailed(error.localizedDescription))
            }
        }.value
    }

    static func writeLoginScript(binary: String, to url: URL, proxy: ProviderProxySettings) throws {
        // Terminal starts its own shell. Apply the overrides inside the script, after its login environment.
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let environment = proxy.environment([:], for: .gemini)
        let exports = environment.sorted { $0.key < $1.key }.map { "export \($0.key)=\(quote($0.value))" }
        let lines = ["#!/bin/bash", "/bin/rm -f -- \"$0\"", "cd ~"] + exports + ["exec \(quote(binary))"]
        try CredentialFileWriter.writePrivate(Data(lines.joined(separator: "\n").utf8), to: url) { staged in
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
        }
    }

    /// Watch for credentials file to be created, then call callback once
    private static func watchForCredentials(callback: @escaping @Sendable () -> Void, timeout: TimeInterval = 300) {
        let credsPath = self.geminiConfigDir.appendingPathComponent(self.credentialsFile).path

        DispatchQueue.global(qos: .utility).async {
            let startTime = Date()
            while Date().timeIntervalSince(startTime) < timeout {
                if FileManager.default.fileExists(atPath: credsPath) {
                    // Small delay to ensure file is fully written
                    Thread.sleep(forTimeInterval: 0.5)
                    callback()
                    return
                }
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
    }
}
