import Foundation
import OpenHootSupport

package enum CoreResources {
    package static func url(forResource name: String, withExtension extensionName: String) -> URL? {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let resources: Bundle?
        if executable.deletingLastPathComponent().lastPathComponent == "MacOS",
            contents.lastPathComponent == "Contents",
            contents.deletingLastPathComponent().pathExtension == "app"
        {
            // SwiftPM 6.1's accessor cannot find installed App resources. Never fall back to the checkout.
            resources = Bundle(
                url: contents.appendingPathComponent(
                    "Resources/OpenHootConfiguration.bundle")
            )
        } else {
            resources = Bundle.module
        }
        return resources?.url(forResource: name, withExtension: extensionName)
    }
}
