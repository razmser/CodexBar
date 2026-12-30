#if os(macOS)
import Foundation
import Testing
import WebKit
@testable import CodexBarCore

struct ProviderProxyRoutingTests {
    @MainActor
    @Test
    func `already open Codex web stores follow changes to the proxy selection`() {
        let stores = OpenAIDashboardProxyStores()
        let settings = ProviderProxySettings(url: "http://127.0.0.1:8080", providers: [.codex])
        let first = stores.configure(.nonPersistent(), settings: .init())
        stores.update(settings)
        let second = stores.configure(.nonPersistent(), settings: settings)
        #expect(first.proxyConfigurations.first?.allowFailover == false)
        #expect(second.proxyConfigurations.first?.allowFailover == false)
        stores.update(.init(url: settings.url, providers: [.openai]))
        #expect(first.proxyConfigurations.isEmpty)
        #expect(second.proxyConfigurations.isEmpty)
    }

    @MainActor
    @Test
    func `the app-wide proxy never replaces an enabled Codex proxy in web views`() throws {
        let codex = ProviderProxySettings(url: "http://127.0.0.1:8080", providers: [.codex])
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let store = configuration.websiteDataStore
        // A blank app-wide setting clears the store's proxies unless the Codex proxy owns the route.
        try ProviderNetworkProxy.$selectionForTesting.withValue(.app("")) {
            try ProviderProxySettings.$overrideForTesting.withValue(codex) {
                try ProviderNetworkProxy.configureWebKit(configuration)
                #expect(store.proxyConfigurations.count == 1)
            }
            try ProviderProxySettings.$overrideForTesting.withValue(.init()) {
                try ProviderNetworkProxy.configureWebKit(configuration)
                #expect(store.proxyConfigurations.isEmpty)
            }
        }
    }

    @MainActor
    @Test
    func `turning off the Codex proxy hands open web stores to the app-wide proxy`() {
        let stores = OpenAIDashboardProxyStores()
        let codex = ProviderProxySettings(url: "http://127.0.0.1:8080", providers: [.codex])
        let store = stores.configure(.nonPersistent(), settings: codex)
        ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:9090")) {
            stores.update(.init())
        }
        #expect(store.proxyConfigurations.count == 1)
        ProviderNetworkProxy.$selectionForTesting.withValue(.app("")) {
            stores.update(codex)
            stores.update(.init())
        }
        #expect(store.proxyConfigurations.isEmpty)
    }

    @Test
    func `agy receives the Antigravity proxy only while its switch is on`() {
        let base = ["PATH": "/usr/bin", "HTTPS_PROXY": "http://inherited.invalid:1"]
        for (provider, expected) in [
            (UsageProvider.antigravity, "http://127.0.0.1:8080"), (.gemini, "http://inherited.invalid:1"),
        ] {
            let settings = ProviderProxySettings(url: "http://127.0.0.1:8080", providers: [provider])
            let environment = ProviderProxySettings.$overrideForTesting.withValue(settings) {
                AntigravityCLIUsageFetchStrategy.childEnvironment(base)
            }
            #expect(environment["HTTPS_PROXY"] == expected)
        }
    }

    @Test(arguments: [true, false])
    func `the Gemini curl retry runs under an app-wide proxy only when Gemini has its own`(
        hasOwnProxy: Bool) async throws
    {
        let url = try #require(URL(string: "https://provider.invalid/usage"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let loader = GeminiStatusProbe.dataLoaderWithCurlFallback(
            primary: { _ in throw URLError(.timedOut) },
            fallback: { _ in (Data("curl".utf8), response) })
        let settings = ProviderProxySettings(url: "http://127.0.0.1:8080", providers: hasOwnProxy ? [.gemini] : [])
        let result = await ProviderNetworkProxy.$selectionForTesting.withValue(.app("http://127.0.0.1:9090")) {
            await ProviderProxySettings.$overrideForTesting.withValue(settings) {
                try? await loader(URLRequest(url: url))
            }
        }
        #expect((result != nil) == hasOwnProxy)
    }

    @Test(arguments: ProviderProxySettings.supportedProviders, ["http", "https"])
    func `remote requests from each selected provider reach the rejecting CONNECT proxy`(
        provider: UsageProvider, scheme: String) async throws
    {
        let proxy = try LoopbackHTTPTestServer { _, _ in
            "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let proxyPort = try await proxy.start()
        defer { proxy.stop() }
        let settings = ProviderProxySettings(url: "http://127.0.0.1:\(proxyPort)", providers: [provider])
        // CFNetwork bypasses proxies for loopback destinations. Use a reserved remote hostname.
        let target = "provider.invalid:8443"
        let request = try URLRequest(url: #require(URL(string: "\(scheme)://\(target)/usage")), timeoutInterval: 3)
        // Drive the production entry point; the request must not fall back to the direct session.
        let result = try? await ProviderProxySettings.$overrideForTesting.withValue(settings) {
            try await ProviderHTTPClient.shared(for: provider).data(for: request)
        }
        #expect((result?.1 as? HTTPURLResponse)?.statusCode != 200)
        #expect(proxy.requests.value.contains { $0.hasPrefix("CONNECT \(target) ") })
        #expect(settings.configurations(for: provider).first?.allowFailover == false)
    }

    @Test
    func `Gemini curl contacts only the selected proxy even with an inherited wildcard exception`() async throws {
        let proxy = try LoopbackHTTPTestServer { _, _ in
            "HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let origin = try LoopbackHTTPTestServer { _, _ in
            "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let proxyPort = try await proxy.start()
        defer { proxy.stop() }
        let originPort = try await origin.start()
        defer { origin.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = ProviderProxySettings(url: "http://127.0.0.1:\(proxyPort)", providers: [.gemini])
        let target = "provider.invalid:\(originPort)"
        let request = try URLRequest(url: #require(URL(string: "https://\(target)/usage")), timeoutInterval: 3)
        let config = try GeminiStatusProbe.writeCurlRequest(request, to: directory, proxySettings: settings)
        let arguments = GeminiStatusProbe.curlArguments(for: config, proxySettings: settings)
        // Give curl a reachable direct origin without changing system DNS.
        let result = try await SubprocessRunner.run(
            binary: "/usr/bin/curl",
            arguments: arguments + ["--resolve", "\(target):127.0.0.1"],
            environment: ["HOME": directory.path, "NO_PROXY": "*", "no_proxy": "*"],
            timeout: 5,
            acceptsNonZeroExit: true,
            label: "synthetic Gemini proxy")
        #expect(result.stdout.hasSuffix("__CODEXBAR_HTTP_STATUS__:000"))
        #expect(proxy.requests.value.contains { $0.hasPrefix("CONNECT \(target) ") })
        #expect(origin.connections.value == 0)
    }
}
#endif
