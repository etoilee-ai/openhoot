import CFNetwork
import Foundation
import OpenHootPorts

import struct OpenHootContracts.CoreProblem

/// What an interactive login shell sets up: its PATH and the proxy variables the terminal uses.
package struct LoginShellEnvironment: Sendable, Equatable {
    package var path: String
    /// Only `ExecutorProxy.keys`, and only the ones with a value.
    package var proxy: [String: String]

    package init(path: String, proxy: [String: String] = [:]) {
        self.path = path
        self.proxy = proxy
    }
}

/// The proxy servers macOS uses for apps that follow the system settings, such as browsers.
/// Command line tools do not read these; OpenHoot passes them on as environment variables.
package struct SystemProxy: Sendable, Equatable {
    package struct Server: Sendable, Equatable {
        package var host: String
        package var port: Int
        package init(host: String, port: Int) {
            self.host = host
            self.port = port
        }
        package var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    }

    package var http: Server?
    package var https: Server?
    package var socks: Server?
    /// Hosts that bypass the proxy, as System Settings lists them.
    package var exceptions: [String]
    /// A proxy auto-configuration file or discovery, which command line tools cannot follow.
    package var automatic: Bool

    package init(
        http: Server? = nil, https: Server? = nil, socks: Server? = nil, exceptions: [String] = [],
        automatic: Bool = false
    ) {
        self.http = http
        self.https = https
        self.socks = socks
        self.exceptions = exceptions
        self.automatic = automatic
    }

    package static let none = SystemProxy()

    package static func current() -> SystemProxy {
        guard
            let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue()
                as? [String: Any]
        else { return .none }
        func server(_ prefix: String) -> Server? {
            guard settings["\(prefix)Enable"] as? Int == 1,
                let host = settings["\(prefix)Proxy"] as? String, !host.isEmpty,
                let port = settings["\(prefix)Port"] as? Int, port > 0
            else { return nil }
            return Server(host: host, port: port)
        }
        return SystemProxy(
            http: server("HTTP"), https: server("HTTPS"), socks: server("SOCKS"),
            exceptions: settings["ExceptionsList"] as? [String] ?? [],
            automatic: settings["ProxyAutoConfigEnable"] as? Int == 1
                || settings["ProxyAutoDiscoveryEnable"] as? Int == 1)
    }

    /// The same servers as the variables curl, Node, Bun and Rust clients read.
    package var variables: [String: String] {
        var variables: [String: String] = [:]
        func set(_ name: String, _ value: String) {
            variables[name] = value
            variables[name.uppercased()] = value
        }
        if let https { set("https_proxy", "http://\(https.address)") }
        if let http { set("http_proxy", "http://\(http.address)") }
        if https == nil, http == nil, let socks { set("all_proxy", "socks5h://\(socks.address)") }
        guard !variables.isEmpty else { return [:] }
        var seen = Set<String>()
        let bypass =
            (["localhost", "127.0.0.1", "::1"]
            + exceptions.map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 })
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        set("no_proxy", bypass.joined(separator: ","))
        return variables
    }
}

/// The proxy an agent CLI started by OpenHoot uses, and where it came from. A Finder-opened App has
/// neither the terminal's proxy variables nor a way for CLIs to follow the system proxy.
package struct ExecutorProxy: Sendable, Equatable {
    package enum Source: String, Sendable {
        /// OpenHoot itself was started with proxy variables.
        case environment
        /// The login shell sets them, as in the person's terminal.
        case shell
        /// macOS system proxy settings, as browsers use.
        case system
    }

    package static let keys = [
        "http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY",
        "ALL_PROXY", "NO_PROXY",
    ]

    package let source: Source
    /// Added to the child's environment.
    package let variables: [String: String]

    package init(source: Source, variables: [String: String]) {
        self.source = source
        self.variables = variables
    }

    /// OpenHoot's own variables first, then the terminal's, then the system's.
    package static func resolve(
        environment: [String: String], shell: [String: String]?, system: SystemProxy
    ) -> ExecutorProxy? {
        let own = picked(environment)
        if routes(own) { return ExecutorProxy(source: .environment, variables: own) }
        if let shell, routes(picked(shell)) {
            return ExecutorProxy(source: .shell, variables: picked(shell))
        }
        let system = system.variables
        return routes(system) ? ExecutorProxy(source: .system, variables: system) : nil
    }

    /// The proxy variables in an environment that have a value.
    package static func picked(_ environment: [String: String]) -> [String: String] {
        environment.filter { keys.contains($0.key) && !$0.value.isEmpty }
    }

    private static func routes(_ variables: [String: String]) -> Bool {
        variables.keys.contains { !$0.lowercased().hasPrefix("no_") }
    }

    /// The proxy's host and port, never its credentials.
    package var address: String {
        let value =
            ["https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "http_proxy", "HTTP_PROXY"]
            .lazy.compactMap { self.variables[$0] }.first ?? ""
        let text = value.contains("://") ? value : "http://\(value)"
        if let url = URLComponents(string: text), let host = url.host, !host.isEmpty {
            return url.port.map { "\(host):\($0)" } ?? host
        }
        return value.replacingOccurrences(
            of: #"^[^@]*@"#, with: "", options: .regularExpression)
    }

    /// For the person: which proxy, such as "系统代理 127.0.0.1:7890".
    package var summary: CoreProblem {
        switch source {
        case .environment:
            CoreProblem(
                "executor.proxy_environment", ["address": address],
                text: "启动 OpenHoot 时带的代理 \(address)")
        case .shell:
            CoreProblem("executor.proxy_shell", ["address": address], text: "终端里配置的代理 \(address)")
        case .system:
            CoreProblem("executor.proxy_system", ["address": address], text: "系统代理 \(address)")
        }
    }

    /// The parameters a network problem names this proxy by: `proxy` is its source.
    package var params: [String: String] { ["proxy": source.rawValue, "address": address] }
}
