import Foundation
#if canImport(Network)
import Network
#endif

/// App-owned proxy preferences. An empty URL leaves existing networking behavior untouched.
public struct ProviderProxySettings: Sendable, Equatable {
    // Provider-specific by design: only these providers route every request and CLI launch through the proxy.
    public static let supportedProviders: [UsageProvider] = [.codex, .openai, .claude, .gemini, .antigravity]
    static let cliNoProxy = "localhost,127.0.0.1,::1"

    @TaskLocal static var overrideForTesting: ProviderProxySettings?
    private static let lock = NSLock()
    private nonisolated(unsafe) static var stored = ProviderProxySettings()

    private nonisolated(unsafe) static var helperSettings: (@Sendable () -> ProviderProxySettings)?
    package static let appHelperDomainKey = "CODEXBAR_SERVE_APP_DEFAULTS_DOMAIN"
    /// App preference keys, shared by SettingsStore and the serve helper reader.
    package static let urlDefaultsKey = "httpsProxyURL"
    package static let providersDefaultsKey = "httpsProxyProviders"

    /// The app publishes settings in memory. Its bundled serve helper reads the launching app's preferences.
    public static var current: ProviderProxySettings {
        get {
            if let overrideForTesting { return overrideForTesting }
            let (stored, read) = self.lock.withLock { (self.stored, self.helperSettings) }
            return read?() ?? stored
        }
        set { self.lock.withLock { self.stored = newValue } }
    }

    package static func configureServeHelper(environment: [String: String]) {
        #if os(macOS)
        guard let domain = environment[self.appHelperDomainKey],
              ["com.steipete.codexbar", "com.steipete.codexbar.debug"].contains(domain) else { return }
        self.lock.withLock {
            self.helperSettings = {
                let app = domain as CFString
                CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                let keys = [Self.urlDefaultsKey, Self.providersDefaultsKey] as CFArray
                let values = CFPreferencesCopyMultiple(keys, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
                return Self(appPreferences: values as? [String: Any] ?? [:])
            }
        }
        #endif
    }

    init(appPreferences: [String: Any]) {
        self.init(
            url: appPreferences[Self.urlDefaultsKey] as? String ?? "",
            providers: Set((appPreferences[Self.providersDefaultsKey] as? [String] ?? [])
                .compactMap(UsageProvider.init(rawValue:))))
    }

    public var url: String
    public var providers: Set<UsageProvider>

    public init(url: String = "", providers: Set<UsageProvider> = []) {
        self.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        self.providers = providers
    }

    public var isValid: Bool {
        self.url.isEmpty || self.endpoint != nil
    }

    var credentials: (username: String, password: String)? {
        guard let components = URLComponents(string: self.url),
              let username = components.user, !username.isEmpty
        else { return nil }
        return (username, components.password ?? "")
    }

    private var endpoint: (host: String, port: UInt16, usesTLS: Bool)? {
        guard let components = URLComponents(string: self.url),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user?.isEmpty != true,
              // Decoded credentials reach proxy auth and CLI configs; control characters there can bypass the proxy.
              !Self.containsControlCharacter(components.user), !Self.containsControlCharacter(components.password),
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/"
        else { return nil }
        let usesTLS = scheme == "https"
        guard let port = UInt16(exactly: components.port ?? (usesTLS ? 443 : 80)), port > 0 else { return nil }
        // URLComponents retains IPv6 brackets; Network expects the bare address.
        return (host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), port, usesTLS)
    }

    private static func containsControlCharacter(_ value: String?) -> Bool {
        value?.unicodeScalars.contains { $0.properties.generalCategory == .control } == true
    }

    /// Replaces every encoded and decoded form of the proxy credentials, e.g. in CLI diagnostics that echo the URL.
    func redactingCredentials(in text: String) -> String {
        guard let components = URLComponents(string: self.url) else { return text }
        let secrets = Set([
            components.percentEncodedUser, components.percentEncodedPassword, components.user, components.password,
        ].compactMap(\.self).filter { !$0.isEmpty })
        return secrets.sorted { $0.count > $1.count }.reduce(text) { text, secret in
            text.replacingOccurrences(of: secret, with: "<redacted>")
        }
    }

    private func enabledEndpoint(for provider: UsageProvider) -> (host: String, port: UInt16, usesTLS: Bool)? {
        guard Self.supportedProviders.contains(provider), self.providers.contains(provider) else { return nil }
        return self.endpoint
    }

    public func isEnabled(for provider: UsageProvider) -> Bool {
        self.enabledEndpoint(for: provider) != nil
    }

    /// The enabled proxy URL with its effective port spelled out; CLI clients such as curl default to other ports.
    func explicitPortURL(for provider: UsageProvider) -> String? {
        guard let endpoint = self.enabledEndpoint(for: provider),
              var components = URLComponents(string: self.url)
        else { return nil }
        components.scheme = endpoint.usesTLS ? "https" : "http"
        components.port = Int(endpoint.port)
        components.path = ""
        return components.string
    }

    public func environment(_ base: [String: String], for provider: UsageProvider) -> [String: String] {
        guard let url = self.explicitPortURL(for: provider) else { return base }
        var environment = base
        for key in ["HTTP_PROXY", "http_proxy", "HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"] {
            environment[key] = url
        }
        // CLI clients differ on which spelling wins. Keep loopback local without exempting provider hosts.
        environment["NO_PROXY"] = Self.cliNoProxy
        environment["no_proxy"] = Self.cliNoProxy
        return environment
    }

    #if canImport(Network)
    public func configurations(for provider: UsageProvider) -> [ProxyConfiguration] {
        guard let endpoint = self.enabledEndpoint(for: provider),
              let port = NWEndpoint.Port(rawValue: endpoint.port)
        else { return [] }
        var configuration = ProxyConfiguration(
            httpCONNECTProxy: .hostPort(host: .init(endpoint.host), port: port),
            tlsOptions: endpoint.usesTLS ? NWProtocolTLS.Options() : nil)
        if let credentials = self.credentials {
            configuration.applyCredential(username: credentials.username, password: credentials.password)
        }
        configuration.allowFailover = false
        return [configuration]
    }
    #endif
}
