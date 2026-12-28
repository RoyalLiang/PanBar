import Foundation
import Combine

/// 包装 provider 优先级 + Finnhub Key 的偏好。读取自 SettingsRepository,变更时落库 + 通知。
@MainActor
final class DataSourcePreferences: ObservableObject {
    @Published var preferences: [Market: ProviderPreference]
    @Published private(set) var finnhubKey = ""
    @Published private(set) var credentialError = false

    func setKey(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try CredentialStore.save(value)
            try repo.remove(BackupBundle.legacyKey)
            finnhubKey = value
            onFinnhubKeyChange?(value)
            credentialError = false
        } catch {
            credentialError = true
        }
    }

    var onPreferencesChange: (([Market: ProviderPreference]) -> Void)?
    var onFinnhubKeyChange: ((String) -> Void)?

    private let repo: SettingsRepository

    enum Keys {
        static let providerPrefs = "provider_prefs"
    }

    init(repo: SettingsRepository) {
        self.repo = repo
        // 加载 prefs
        if let json = repo.string(Keys.providerPrefs),
           let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([String: ProviderPreference].self, from: data) {
            var loaded: [Market: ProviderPreference] = [:]
            for (k, v) in decoded {
                if let m = Market(rawValue: k) { loaded[m] = v.normalized(for: m) }
            }
            // 用默认值补全缺失市场
            for market in Market.allCases where loaded[market] == nil {
                loaded[market] = ProviderPreference.defaults[market]
            }
            self.preferences = loaded
        } else {
            self.preferences = ProviderPreference.defaults
        }
        do {
            let stored = try CredentialStore.read()
            self.finnhubKey = stored ?? ""
            if let old = repo.string(BackupBundle.legacyKey) {
                if stored == nil && !old.isEmpty {
                    try CredentialStore.save(old)
                    guard try CredentialStore.read() == old else { throw StoreError.invalidRecord }
                    self.finnhubKey = old
                }
                try repo.remove(BackupBundle.legacyKey)
            }
        } catch {
            // Preserve the legacy entry until a Keychain write has succeeded.
            self.credentialError = true
        }
    }

    func updatePreferences(_ prefs: [Market: ProviderPreference]) {
        self.preferences = prefs
        persist()
        onPreferencesChange?(prefs)
    }

    private func persist() {
        let encoded = preferences.reduce(into: [String: ProviderPreference]()) { acc, kv in
            acc[kv.key.rawValue] = kv.value
        }
        if let data = try? JSONEncoder().encode(encoded),
           let json = String(data: data, encoding: .utf8) {
            try? repo.set(Keys.providerPrefs, json)
        }
    }
}
