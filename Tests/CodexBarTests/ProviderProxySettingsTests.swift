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
        let settings = ProviderProxySettings(url: url, providers: [.codex, .openai, .claude])
        #expect(settings.isValid)
        #expect(settings.credentials?.username == "proxy@user")
        #expect(settings.credentials?.password == "p:a%ss")
        for provider in ProviderProxySettings.supportedProviders {
            #expect(settings.isEnabled(for: provider))
            #expect(settings.environment([:], for: provider)["HTTPS_PROXY"] == url)
            #expect(settings.configurations(for: provider).count == 1)
            #expect(settings.configurations(for: provider).first?.allowFailover == false)
        }
        #expect(settings.configurations(for: .gemini).isEmpty)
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
            "HOME": "/synthetic",
        ]
        let claude = settings.environment(base, for: .claude)
        #expect(claude["HTTPS_PROXY"] == "http://localhost:8080")
        #expect(claude["https_proxy"] == "http://localhost:8080")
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
        #expect(codex.proxiedSession(for: httpRequest, settings: settings) == nil)
        #expect(codex.proxiedSession(for: request, settings: ProviderProxySettings()) == nil)
    }
}
