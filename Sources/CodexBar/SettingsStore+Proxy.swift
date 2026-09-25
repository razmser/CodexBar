import CodexBarCore
import Foundation

extension SettingsStore {
    var httpsProxyURL: String {
        get { self.defaultsState.httpsProxyURL }
        set {
            self.defaultsState.httpsProxyURL = newValue
            self.userDefaults.set(newValue, forKey: "httpsProxyURL")
            self.applyProxySettings()
        }
    }

    var proxySettings: ProviderProxySettings {
        ProviderProxySettings(
            url: self.httpsProxyURL,
            providers: Set(self.defaultsState.httpsProxyProviders.compactMap(UsageProvider.init(rawValue:))))
    }

    func usesHTTPSProxy(_ provider: UsageProvider) -> Bool {
        self.defaultsState.httpsProxyProviders.contains(provider.rawValue)
    }

    func setUsesHTTPSProxy(_ enabled: Bool, for provider: UsageProvider) {
        var providers = Set(self.defaultsState.httpsProxyProviders)
        if enabled {
            providers.insert(provider.rawValue)
        } else {
            providers.remove(provider.rawValue)
        }
        self.defaultsState.httpsProxyProviders = providers.sorted()
        self.userDefaults.set(self.defaultsState.httpsProxyProviders, forKey: "httpsProxyProviders")
        self.applyProxySettings()
    }

    func applyProxySettings() {
        // Test stores must never change networking for other suites running in parallel.
        guard !Self.isRunningTests else { return }
        ProviderProxySettings.current = self.proxySettings
    }
}
