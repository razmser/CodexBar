import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct GeminiLoginRunnerTests {
    @Test(arguments: [true, false])
    func `Terminal login applies only the Gemini proxy after shell startup`(selected: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let binary = directory.appendingPathComponent("fake 'gemini")
        let stub = "#!/bin/bash\nprintf '%s\\n' \"$https_proxy\" \"$HTTP_PROXY\" \"$no_proxy\""
        try Data(stub.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let script = directory.appendingPathComponent("login.command")
        let proxy = ProviderProxySettings(url: "http://u:p'a@proxy.invalid:3128", providers: selected ? [.gemini] : [])
        try GeminiLoginRunner.writeLoginScript(binary: binary.path, to: script, proxy: proxy)
        let attributes = try FileManager.default.attributesOfItem(atPath: script.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)

        let process = Process()
        process.executableURL = script
        let inherited = ["HOME": directory.path, "https_proxy": "old", "HTTP_PROXY": "old", "no_proxy": "*"]
        process.environment = inherited
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let text = try #require(String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8))
        let expected = proxy.environment(inherited, for: .gemini)
        #expect(text == ["https_proxy", "HTTP_PROXY", "no_proxy"].map { expected[$0]! + "\n" }.joined())
        #expect(!FileManager.default.fileExists(atPath: script.path))
    }

    @Test
    func `skips the Gemini CLI when the consumer tier deprecation was observed`() async {
        let result = await GeminiLoginRunner.run(consumerTierDeprecationObserved: true) {
            Issue.record("Credentials watcher must not be armed when the Gemini CLI is skipped")
        }
        guard case .consumerTierDeprecated = result.outcome else {
            Issue.record("Expected consumerTierDeprecated outcome, got \(result.outcome)")
            return
        }
    }
}
