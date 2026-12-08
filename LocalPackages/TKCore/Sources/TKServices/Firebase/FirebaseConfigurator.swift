import FirebaseCore
import FirebaseMessaging
import FirebasePerformance
import Foundation

public final class FirebaseConfigurator: NSObject {
    public static let configurator = FirebaseConfigurator()

    override private init() {}

    public func configure() {
        guard FirebaseApp.app() == nil else { return }
        if let options = FirebaseOptions.defaultOptions() {
            if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
                options.bundleID = bundleID
            }
            FirebaseApp.configure(options: options)
        } else {
            FirebaseApp.configure()
        }
    }
}
