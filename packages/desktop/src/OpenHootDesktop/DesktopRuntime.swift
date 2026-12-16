import Foundation
import OpenHootConfiguration
import OpenHootContracts

package enum DesktopRuntime {
    package static let info = RuntimeMetadata.info(platform: .desktop)
    package static let brandMarkURL = CoreResources.url(forResource: "mark", withExtension: "svg")

    /// Built on this Mac (`scripts/build.sh`, or run from source without build metadata). CI,
    /// preview and stable builds are not, and do not offer the core's diagnostics page.
    package static var localBuild: Bool { (info?.build?.buildEnvironment ?? .dev) == .dev }
}
