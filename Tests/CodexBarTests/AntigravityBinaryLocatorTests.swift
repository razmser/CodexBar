import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityBinaryLocatorTests {
    @Test(arguments: ["/nonexistent-agy-guard", "", "   ", "agy"])
    func `unusable env override fails without ambient fallback`(override: String) {
        // The ambient binary exists on every lookup channel (login PATH, env
        // PATH, well-known install paths); a set-but-unusable override must
        // still fail resolution so a background fetch can never spawn it.
        let ambient = "/opt/homebrew/bin/agy"
        let fileManager = AntigravityLocatorMockFileManager(executables: [
            ambient,
            "/Applications/Gemini.app/Contents/Helpers/agy",
        ])
        let commandV: (String, String?, TimeInterval, FileManager) -> String? = { _, _, _, _ in
            Issue.record("An unusable override must not run shell lookup")
            return ambient
        }
        let aliasResolver: (String, String?, TimeInterval, FileManager, String) -> String? = { _, _, _, _, _ in
            Issue.record("An unusable override must not run alias lookup")
            return ambient
        }

        let resolved = BinaryLocator.resolveAntigravityBinary(
            env: ["ANTIGRAVITY_CLI_PATH": override, "PATH": "/opt/homebrew/bin"],
            loginPATH: ["/opt/homebrew/bin"],
            commandV: commandV,
            aliasResolver: aliasResolver,
            fileManager: fileManager,
            home: "/home/test")

        #expect(resolved == nil)
    }

    @Test
    func `usable env override is used without other lookups`() {
        let overridePath = "/custom/bin/agy"
        let fileManager = AntigravityLocatorMockFileManager(executables: [overridePath])
        let commandV: (String, String?, TimeInterval, FileManager) -> String? = { _, _, _, _ in
            Issue.record("A usable override must not run shell lookup")
            return nil
        }
        let aliasResolver: (String, String?, TimeInterval, FileManager, String) -> String? = { _, _, _, _, _ in
            Issue.record("A usable override must not run alias lookup")
            return nil
        }

        let resolved = BinaryLocator.resolveAntigravityBinary(
            env: ["ANTIGRAVITY_CLI_PATH": overridePath],
            loginPATH: nil,
            commandV: commandV,
            aliasResolver: aliasResolver,
            fileManager: fileManager,
            home: "/home/test")

        #expect(resolved == overridePath)
    }

    @Test
    func `proxy selection finds the native agy behind a shell wrapper on PATH`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let wrapper = root.appendingPathComponent("bin/agy")
        let native = root.appendingPathComponent("native/agy")
        for file in [wrapper, native] {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        try FileManager.default.createSymbolicLink(at: native, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        let path = [wrapper, native].map { $0.deletingLastPathComponent().path }
        for (provider, expected) in [(UsageProvider.antigravity, native), (.gemini, wrapper)] {
            let settings = ProviderProxySettings(url: "http://proxy.invalid", providers: [provider])
            ProviderProxySettings.$overrideForTesting.withValue(settings) {
                #expect(BinaryLocator.resolveAntigravityBinary(env: [:], loginPATH: path) == expected.path)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `native executable check rejects a FIFO without blocking and accepts symlinked binaries`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fifo = root.appendingPathComponent("agy")
        #expect(mkfifo(fifo.path, 0o700) == 0)
        #expect(FileManager.default.isExecutableFile(atPath: fifo.path))
        let link = root.appendingPathComponent("linked-agy")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))

        let start = Date()
        #expect(!BinaryLocator.isNativeExecutable(at: fifo))
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(BinaryLocator.isNativeExecutable(at: link))
    }

    @Test
    func `install detection still reports a shell wrapper agy while the proxy is on`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let wrapper = root.appendingPathComponent("bin/agy")
        try FileManager.default.createDirectory(
            at: wrapper.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: wrapper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        let path = [wrapper.deletingLastPathComponent().path]
        let settings = ProviderProxySettings(url: "http://proxy.invalid", providers: [.antigravity])
        ProviderProxySettings.$overrideForTesting.withValue(settings) {
            #expect(BinaryLocator.resolveAntigravityBinary(
                env: [:],
                loginPATH: path,
                commandV: { _, _, _, _ in nil },
                home: root.path,
                forLaunch: false) == wrapper.path)
            #expect(GeminiConsumerTierMigration.isAntigravityAvailable(env: [:], loginPATH: path))
        }
    }

    @Test
    func `without override well known paths still resolve`() {
        let homebrewPath = "/opt/homebrew/bin/agy"
        let fileManager = AntigravityLocatorMockFileManager(executables: [homebrewPath])
        let commandV: (String, String?, TimeInterval, FileManager) -> String? = { _, _, _, _ in nil }
        let aliasResolver: (String, String?, TimeInterval, FileManager, String) -> String? = { _, _, _, _, _ in nil }

        let resolved = BinaryLocator.resolveAntigravityBinary(
            env: ["SHELL": "/bin/zsh"],
            loginPATH: nil,
            commandV: commandV,
            aliasResolver: aliasResolver,
            fileManager: fileManager,
            home: "/home/test")

        #expect(resolved == homebrewPath)
    }

    @Test(arguments: ["/bin/agy", nil] as [String?])
    func `minimal fallback preserves a hit or no executable`(expected: String?) {
        let resolved = BinaryLocator.resolveAntigravityBinary(
            env: [:],
            loginPATH: nil,
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: AntigravityLocatorMockFileManager(executables: Set([expected].compactMap(\.self))),
            home: "/home/test")

        #expect(resolved == expected)
    }

    @Test(arguments: ["/Applications", "/home/test/Applications"])
    func `Gemini bundled helper is the last fallback`(applications: String) {
        let bundled = "\(applications)/Gemini.app/Contents/Helpers/agy"
        let installed = "/custom/bin/agy"
        let fileManager = AntigravityLocatorMockFileManager(executables: [bundled, installed])
        let fallback = BinaryLocator.resolveAntigravityBinary(
            env: [:],
            loginPATH: nil,
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: fileManager,
            home: "/home/test")
        #expect(fallback == bundled)

        let shellCLI = BinaryLocator.resolveAntigravityBinary(
            env: [:],
            loginPATH: nil,
            commandV: { _, _, _, _ in installed },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: fileManager,
            home: "/home/test")
        #expect(shellCLI == installed)
    }

    @Test
    func `other providers retain unusable override fallback`() {
        let ambient = "/ambient/bin/claude"
        let resolved = BinaryLocator.resolve(
            .claudeCLI,
            env: ["CLAUDE_CLI_PATH": "/missing/claude", "PATH": "/ambient/bin"],
            loginPATH: nil,
            commandV: { _, _, _, _ in nil },
            aliasResolver: { _, _, _, _, _ in nil },
            fileManager: AntigravityLocatorMockFileManager(executables: [ambient]),
            home: "/home/test")

        #expect(resolved == ambient)
    }
}

private final class AntigravityLocatorMockFileManager: FileManager {
    private let executables: Set<String>

    init(executables: Set<String>) {
        self.executables = executables
    }

    override func isExecutableFile(atPath path: String) -> Bool {
        self.executables.contains(path)
    }
}
