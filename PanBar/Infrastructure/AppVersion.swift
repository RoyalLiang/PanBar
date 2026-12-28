import Foundation

enum AppVersion {
    static let repository = "RoyalLiang/PanBar"
    static let homepage = URL(string: "https://github.com/" + repository)!

    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static var displayShort: String { "v" + short }
}
