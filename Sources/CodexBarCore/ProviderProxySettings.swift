import Foundation
#if canImport(Network)
import Network
#endif

/// App-owned proxy preferences. An empty URL leaves existing networking behavior untouched.
public struct ProviderProxySettings: Sendable, Equatable {
    public static let supportedProviders: [UsageProvider] = [.codex, .openai, .claude, .gemini]
    static let cliNoProxy = "localhost,127.0.0.1,::1"

    private static let lock = NSLock()
    private nonisolated(unsafe) static var stored = ProviderProxySettings()

    /// Settings consulted by provider clients at request time. Only the app process updates it.
    public static var current: ProviderProxySettings {
        get { self.lock.withLock { self.stored } }
        set { self.lock.withLock { self.stored = newValue } }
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
        guard self.isEnabled(for: provider) else { return base }
        var environment = base
        environment["HTTPS_PROXY"] = self.url
        environment["https_proxy"] = self.url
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
