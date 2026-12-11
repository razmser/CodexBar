import Foundation
import Testing
@testable import CodexBarCore

struct ProviderProxySettingsTests {
    @Test
    func `proxy is off by default and rejects malformed endpoints`() {
        #expect(ProviderProxySettings().isValid)
        #expect(!ProviderProxySettings().isEnabled(for: .codex))
        for url in [
            "localhost:8080",
            "socks5://localhost:1080",
            "http://",
            "http://host:0",
            "http://host:65536",
            "http://host/path",
            "http://:password@host",
            "http://host?q=1",
        ] {
            #expect(!ProviderProxySettings(url: url, providers: [.codex]).isValid)
        }
        for url in ["http://localhost:8080", "https://proxy.example", "http://[::1]:3128/"] {
            #expect(ProviderProxySettings(url: url).isValid)
        }
    }

    @Test
    func `authenticated proxies decode credentials and preserve CLI URL encoding`() {
        let url = "https://proxy%40user:p%3Aa%25ss@proxy.example:8443"
        let settings = ProviderProxySettings(url: url, providers: Set(ProviderProxySettings.supportedProviders))
        #expect(settings.isValid)
        #expect(settings.credentials?.username == "proxy@user")
        #expect(settings.credentials?.password == "p:a%ss")
        for provider in ProviderProxySettings.supportedProviders {
            #expect(settings.isEnabled(for: provider))
            #expect(settings.environment([:], for: provider)["HTTPS_PROXY"] == url)
            #expect(settings.configurations(for: provider).count == 1)
            #expect(settings.configurations(for: provider).first?.allowFailover == false)
        }
        #expect(settings.configurations(for: .cursor).isEmpty)
        #expect(ProviderProxySettings(url: "http://user@host").credentials?.password.isEmpty == true)
        #expect(ProviderProxySettings(url: "http://host").credentials == nil)
    }

    @Test
    func `only selected providers receive the app proxy environment`() {
        let settings = ProviderProxySettings(url: "  http://localhost:8080\n", providers: [.claude])
        let base = [
            "HTTPS_PROXY": "http://existing:1234",
            "https_proxy": "http://existing:1234",
            "NO_PROXY": "*",
            "no_proxy": "chatgpt.com,.claude.com",
            "http_proxy": "http://other:3128",
            "ALL_PROXY": "socks5://other:1080",
            "HOME": "/synthetic",
        ]
        let claude = settings.environment(base, for: .claude)
        #expect(claude["HTTPS_PROXY"] == "http://localhost:8080")
        for key in ["https_proxy", "HTTP_PROXY", "http_proxy", "ALL_PROXY", "all_proxy"] {
            #expect(claude[key] == "http://localhost:8080")
        }
        #expect(claude["NO_PROXY"] == "localhost,127.0.0.1,::1")
        #expect(claude["no_proxy"] == claude["NO_PROXY"])
        #expect(claude["HOME"] == "/synthetic")
        #expect(settings.environment(base, for: .codex) == base)
        #expect(settings.environment(base, for: .openai) == base)
        #expect(settings.environment(base, for: .gemini) == base)
        #expect(ProviderProxySettings(url: "", providers: [.claude]).environment(base, for: .claude) == base)
    }

    @Test
    func `Claude OAuth usage keeps its uncached guarded session when proxied`() throws {
        let request = try URLRequest(url: #require(URL(string: "https://example.com/usage")))
        let client = ClaudeOAuthUsageFetcher.usageTransport
        let settings = ProviderProxySettings(url: "https://proxy.example", providers: [.claude])
        let session = try #require(client.proxiedSession(for: request, settings: settings))
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.proxyConfigurations.count == 1)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(session.configuration.timeoutIntervalForResource == 90)
        #expect(session.delegate is ProviderHTTPRedirectGuardDelegate)
    }

    @Test
    func `Gemini cookie transport proxies only through its isolated session`() throws {
        #expect(ProviderHTTPClient.shared(for: .gemini) === ProviderHTTPClient.gemini)
        let jar = ProviderPluginCookieJar()
        let delegate = ProviderPluginCookieTransport.CookieRedirectDelegate(jar: jar, id: "gemini-cookie-test")
        let request = try URLRequest(url: #require(URL(string: "https://gemini.google.com/usage")))
        let settings = ProviderProxySettings(url: "http://localhost:8080", providers: [.gemini])
        let gemini = ProviderPluginCookieTransport(base: ProviderHTTPClient.gemini, jar: jar, id: "gemini-cookie-test")

        let session = try #require(gemini.proxiedSession(for: request, delegate: delegate, settings: settings))
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.proxyConfigurations.count == 1)
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(session.configuration.httpShouldSetCookies == false)
        #expect(session.configuration.urlCredentialStorage == nil)
        #expect(session.configuration.urlCache == nil)
        #expect(session.delegate === delegate)

        // Proxy off, or a client without a provider, keeps the shared isolated session.
        #expect(gemini.proxiedSession(for: request, delegate: delegate, settings: ProviderProxySettings()) == nil)
        let shared = ProviderPluginCookieTransport(base: ProviderHTTPClient.shared, jar: jar, id: "gemini-cookie-test")
        #expect(shared.proxiedSession(for: request, delegate: delegate, settings: settings) == nil)
        let injected = ProviderPluginCookieTransport(
            base: ProviderHTTPClient(provider: .gemini), jar: jar, id: "gemini-cookie-test")
        #expect(injected.proxiedSession(for: request, delegate: delegate, settings: settings) == nil)
    }

    @Test
    func `CLI proxy URLs spell out the effective port`() {
        let cases: [(String, String?)] = [
            ("http://proxy.example", "http://proxy.example:80"),
            ("https://proxy.example/", "https://proxy.example:443"),
            ("HTTP://proxy.example:3128", "http://proxy.example:3128"),
            ("http://[::1]", "http://[::1]:80"),
            ("https://proxy%40user:p%3Aa%25ss@proxy.example", "https://proxy%40user:p%3Aa%25ss@proxy.example:443"),
        ]
        for (url, expected) in cases {
            let settings = ProviderProxySettings(url: url, providers: [.gemini])
            #expect(settings.explicitPortURL(for: .gemini) == expected)
            #expect(settings.explicitPortURL(for: .codex) == nil)
        }
    }

    @Test
    func `proxy credentials with control characters are rejected everywhere`() {
        let base = ["HOME": "/synthetic"]
        for url in [
            "http://user:p%0A@proxy.example:8080",
            "http://user:p%0D@proxy.example:8080",
            "http://us%0Aer:pass@proxy.example:8080",
            "http://us%0Der@proxy.example:8080",
            "http://us\rer@proxy.example:8080",
        ] {
            let settings = ProviderProxySettings(url: url, providers: [.gemini, .claude])
            #expect(!settings.isValid)
            #expect(!settings.isEnabled(for: .gemini))
            #expect(settings.environment(base, for: .claude) == base)
            #expect(settings.configurations(for: .claude).isEmpty)
            #expect(settings.explicitPortURL(for: .gemini) == nil)
        }
        for url in [
            "http://us%40er:p%3Aa%25ss@proxy.example:8080",
            "http://us%E2%80%8Ber@proxy.example:8080",
            "http://h\u{200B}x:1",
        ] {
            #expect(ProviderProxySettings(url: url, providers: [.gemini]).isEnabled(for: .gemini))
        }
    }

    @Test
    func `credential redaction covers encoded and decoded forms`() {
        let settings = ProviderProxySettings(url: "http://proxy%40user:s%3Acret@[proxy]:8080", providers: [.gemini])
        let stderr = """
        curl: (5) Unsupported proxy syntax in 'http://proxy%40user:s%3Acret@[proxy]:8080'
        user proxy@user password s:cret
        """
        let redacted = settings.redactingCredentials(in: stderr)
        for secret in ["proxy%40user", "s%3Acret", "proxy@user", "s:cret"] {
            #expect(!redacted.contains(secret))
        }
        #expect(redacted.contains("@[proxy]:8080"))
        #expect(ProviderProxySettings(url: "http://proxy.example").redactingCredentials(in: stderr) == stderr)
    }

    @Test
    func `native sessions respect provider selection while retaining request safeguards`() throws {
        let settings = ProviderProxySettings(url: "http://localhost:8080", providers: [.codex])
        let original = CodexAuthenticatedHTTPTransport.makeConfiguration()
        let session = ProviderHTTPClient.redirectGuardedSession(configuration: original)
        defer { session.invalidateAndCancel() }
        let codex = ProviderHTTPClient(session: session, provider: .codex)
        let claude = ProviderHTTPClient(session: session, provider: .claude)
        let generic = ProviderHTTPClient(session: session)
        let request = try URLRequest(url: #require(URL(string: "https://example.com/usage")))
        let proxied = try #require(codex.proxiedSession(for: request, settings: settings))
        defer { proxied.invalidateAndCancel() }
        #expect(proxied.configuration.proxyConfigurations.count == 1)
        #expect(proxied.configuration.proxyConfigurations.first?.allowFailover == false)
        #expect(proxied.configuration.httpShouldSetCookies == false)
        #expect(proxied.configuration.urlCredentialStorage == nil)
        #expect(proxied.configuration.urlCache == nil)
        #expect(proxied.delegate is ProviderHTTPRedirectGuardDelegate)
        #expect(claude.proxiedSession(for: request, settings: settings) == nil)
        #expect(generic.proxiedSession(for: request, settings: settings) == nil)
        let httpRequest = try URLRequest(url: #require(URL(string: "http://example.com/usage")))
        let http = try #require(codex.proxiedSession(for: httpRequest, settings: settings))
        defer { http.invalidateAndCancel() }
        #expect(http.configuration.proxyConfigurations.first?.allowFailover == false)
        #expect(codex.proxiedSession(for: request, settings: ProviderProxySettings()) == nil)
    }

    @Test
    func `serve helper reads the app preference values and ignores missing or wrong types`() {
        let url = "http://127.0.0.1:3128"
        let valid = ProviderProxySettings(appPreferences: [
            ProviderProxySettings.urlDefaultsKey: url,
            ProviderProxySettings.providersDefaultsKey: ["antigravity", "claude", "not-a-provider"],
        ])
        #expect(valid == ProviderProxySettings(url: url, providers: [.antigravity, .claude]))
        #expect(valid.isEnabled(for: .antigravity))
        #expect(!valid.isEnabled(for: .codex))

        let invalidInputs: [[String: Any]] = [
            [:],
            [ProviderProxySettings.urlDefaultsKey: url],
            [ProviderProxySettings.providersDefaultsKey: ["claude"]],
            [ProviderProxySettings.urlDefaultsKey: 3128, ProviderProxySettings.providersDefaultsKey: ["claude"]],
            [ProviderProxySettings.urlDefaultsKey: url, ProviderProxySettings.providersDefaultsKey: "claude"],
        ]
        for preferences in invalidInputs {
            let settings = ProviderProxySettings(appPreferences: preferences)
            #expect(!ProviderProxySettings.supportedProviders.contains(where: settings.isEnabled(for:)))
        }
    }
}
