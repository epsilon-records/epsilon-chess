import Foundation

private final class CoreBundleToken {}

public enum CoreResources {
    public static func url(for name: String, extension ext: String) -> URL? {
        let frameworkBundle = Bundle(for: CoreBundleToken.self)
        let mainResourceURL = Bundle.main.resourceURL?.appendingPathComponent(
            "EpsilonChess_ChessCore.bundle", isDirectory: true
        )
        let mainResourceBundle = mainResourceURL.flatMap { Bundle(url: $0) }
        var resourceURL = frameworkBundle.url(
            forResource: name, withExtension: ext
        )
        if resourceURL == nil {
            resourceURL = mainResourceBundle?.url(
                forResource: name, withExtension: ext
            )
        }
        #if SWIFT_PACKAGE
        // Bundle.module is generated with build-machine paths. Never touch it from
        // an installed .app: a missing packaged resource must fail closed, not trap.
        if resourceURL == nil && Bundle.main.bundleURL.pathExtension != "app" {
            resourceURL = Bundle.module.url(
                forResource: name, withExtension: ext
            )
        }
        #endif
        return resourceURL
    }
}
