import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
struct ProxySettingsStoreTests {
    @Test
    func `proxy URL and independent provider selections persist across settings reloads`() {
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(suiteName: #function, userDefaults: defaults)
        #expect(settings.httpsProxyURL.isEmpty)
        #expect(ProviderProxySettings.supportedProviders.allSatisfy { !settings.usesHTTPSProxy($0) })
        settings.httpsProxyURL = "http://127.0.0.1:8080"
        settings.setUsesHTTPSProxy(true, for: .codex)
        settings.setUsesHTTPSProxy(true, for: .claude)
        settings.setUsesHTTPSProxy(true, for: .gemini)
        settings.setUsesHTTPSProxy(false, for: .codex)

        let reloaded = testSettingsStore(suiteName: #function, userDefaults: defaults)
        #expect(reloaded.httpsProxyURL == "http://127.0.0.1:8080")
        #expect(reloaded.usesHTTPSProxy(.claude))
        #expect(reloaded.usesHTTPSProxy(.gemini))
        #expect(!reloaded.usesHTTPSProxy(.codex))
        #expect(!reloaded.usesHTTPSProxy(.openai))
        #expect(!reloaded.usesHTTPSProxy(.antigravity))
        reloaded.setUsesHTTPSProxy(true, for: .antigravity)
        reloaded.setUsesHTTPSProxy(false, for: .gemini)
        let antigravitySettings = testSettingsStore(suiteName: #function, userDefaults: defaults)
        #expect(antigravitySettings.usesHTTPSProxy(.antigravity))
        #expect(!antigravitySettings.usesHTTPSProxy(.gemini))

        let claude = ProviderRegistry.makeEnvironment(
            base: [:], provider: .claude, settings: reloaded, tokenOverride: nil)
        let openai = ProviderRegistry.makeEnvironment(
            base: [:], provider: .openai, settings: reloaded, tokenOverride: nil)
        #expect(claude["HTTPS_PROXY"] == reloaded.httpsProxyURL)
        #expect(claude["NO_PROXY"] == "localhost,127.0.0.1,::1")
        #expect(claude["no_proxy"] == claude["NO_PROXY"])
        #expect(openai["HTTPS_PROXY"] == nil)
        reloaded.httpsProxyURL = ""
        #expect(!reloaded.proxySettings.isEnabled(for: .claude))
        #expect(reloaded.usesHTTPSProxy(.claude))
    }
}
