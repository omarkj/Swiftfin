//
// Swiftfin is subject to the terms of the Mozilla Public
// License, v2.0. If a copy of the MPL was not distributed with this
// file, you can obtain one at https://mozilla.org/MPL/2.0/.
//
// Copyright (c) 2026 Jellyfin & Jellyfin Contributors
//

import FactoryKit
import Foundation
import Logging

#if os(tvOS)
import TsnetProxy
#endif

extension Container {

    var tailnetProxyService: Factory<TailnetProxyService> {
        self { TailnetProxyService() }.singleton
    }
}

/// Fronts the embedded tsnet static library (`Tsnet/`) with a Swift API and
/// points `URLSessionConfiguration.swiftfin` at the local proxy port it
/// hands back, so all Jellyfin API/image traffic is transparently dialed
/// out over a Tailscale tailnet.
///
/// tvOS-only: this exists specifically because tvOS does not grant
/// third-party apps the NetworkExtension entitlement a packet-tunnel
/// provider would need, so a userspace local proxy is the workaround. On
/// other platforms `start` throws immediately.
final class TailnetProxyService {

    /// Keychain key the reusable/ephemeral Tailscale pre-auth key is stored
    /// under. Deliberately not a `Defaults` key — it shouldn't sit in
    /// plaintext `UserDefaults`.
    static let authKeyKeychainKey = "tailnetProxyAuthKey"

    enum ProxyError: LocalizedError {

        case unsupportedPlatform
        case startFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedPlatform:
                "The tailnet proxy is only available on tvOS."
            case .startFailed:
                "Failed to start the tailnet proxy."
            }
        }
    }

    private let logger = Logger.swiftfin()

    private(set) var port: Int?

    var isRunning: Bool { port != nil }

    /// Starts (or, if already running, no-ops and returns) the local proxy
    /// and reconfigures `URLSessionConfiguration.swiftfin` to route through
    /// it. Must be called before any `URLSession` is created from that
    /// configuration — `URLSession` snapshots its configuration at init, so
    /// sessions created earlier will keep dialing out directly.
    @discardableResult
    func start(authKey: String, hostname: String, controlURL: String?) throws -> Int {
        #if os(tvOS)
        if let port {
            return port
        }

        let stateDir = Self.stateDirectory
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)

        let startedPort = stateDir.path.withCString { cStateDir in
            authKey.withCString { cAuthKey in
                hostname.withCString { cHostname in
                    (controlURL ?? "").withCString { cControlURL in
                        TsnetStartProxy(
                            UnsafeMutablePointer(mutating: cStateDir),
                            UnsafeMutablePointer(mutating: cAuthKey),
                            UnsafeMutablePointer(mutating: cHostname),
                            UnsafeMutablePointer(mutating: cControlURL)
                        )
                    }
                }
            }
        }

        guard startedPort > 0 else {
            logger.error("tsnet proxy failed to start")
            throw ProxyError.startFailed
        }

        logger.info("tsnet proxy listening on 127.0.0.1:\(startedPort)")

        port = Int(startedPort)
        applyProxyConfiguration(port: Int(startedPort))
        return Int(startedPort)
        #else
        throw ProxyError.unsupportedPlatform
        #endif
    }

    func stop() {
        #if os(tvOS)
        TsnetStopProxy()
        #endif
        port = nil
        applyProxyConfiguration(port: nil)
    }

    private func applyProxyConfiguration(port: Int?) {
        URLSessionConfiguration.swiftfin.connectionProxyDictionary = port.map(Self.proxyDictionary)
    }

    private static func proxyDictionary(port: Int) -> [AnyHashable: Any] {
        [
            kCFNetworkProxiesHTTPEnable: 1,
            kCFNetworkProxiesHTTPProxy: "127.0.0.1",
            kCFNetworkProxiesHTTPPort: port,
            kCFNetworkProxiesHTTPSEnable: 1,
            kCFNetworkProxiesHTTPSProxy: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort: port,
        ]
    }

    private static var stateDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("tsnet", isDirectory: true)
    }
}
