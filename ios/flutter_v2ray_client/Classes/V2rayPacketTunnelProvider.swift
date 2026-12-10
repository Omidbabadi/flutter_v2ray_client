import Foundation
import NetworkExtension
import Darwin

/// Reusable base `NEPacketTunnelProvider` implementation for `flutter_v2ray_client` on iOS.
///
/// Host applications can subclass `V2rayPacketTunnelProvider` in their NetworkExtension target:
/// ```swift
/// import flutter_v2ray_client
///
/// class PacketTunnelProvider: V2rayPacketTunnelProvider {}
/// ```
open class V2rayPacketTunnelProvider: NEPacketTunnelProvider {
    public static let lastStopFileName = "v2ray_last_stop.json"
    public static let stopReasonTrafficLimit = "TRAFFIC_LIMIT_REACHED"

    private let defaultMtu: Int = 1500
    private let defaultApiPort: Int = 10085
    private var activeApiPort: Int = 10085
    private var groupIdentifier: String = ""

    private let stateLock = NSLock()
    private var trafficLimitBytes: Int64 = 0
    private var lastDownload: Int64 = 0
    private var lastUpload: Int64 = 0
    private var stopReason: String = ""
    private var lastStopPersisted: Bool = false
    private var trafficMonitorTimer: DispatchSourceTimer?

    open override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let protoConfig = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration ?? [:]

        let groupId = (options?["groupIdentifier"] as? String)
            ?? (protoConfig["groupIdentifier"] as? String)
            ?? ""
        self.groupIdentifier = groupId
        V2rayLogManager.shared.configure(groupIdentifier: groupId)

        let rawConfig = (options?["config"] as? String)
            ?? (protoConfig["config"] as? String)
            ?? readSharedConfig(groupIdentifier: groupId)
            ?? ""

        guard !rawConfig.isEmpty else {
            let err = NSError(
                domain: "V2rayPacketTunnelProvider",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Missing Xray JSON configuration in providerConfiguration or options."]
            )
            V2rayLogManager.shared.log("startTunnel failed: \(err.localizedDescription)", level: "E", tag: "V2rayPacketTunnelProvider")
            completionHandler(err)
            return
        }

        let bypassSubnets = (options?["bypassSubnets"] as? [String])
            ?? (protoConfig["bypassSubnets"] as? [String])
            ?? []

        let limit = (options?["trafficLimitBytes"] as? NSNumber)?.int64Value
            ?? (protoConfig["trafficLimitBytes"] as? NSNumber)?.int64Value
            ?? 0

        stateLock.lock()
        self.trafficLimitBytes = max(0, limit)
        self.lastDownload = 0
        self.lastUpload = 0
        self.stopReason = ""
        self.lastStopPersisted = false
        stateLock.unlock()

        stopTrafficMonitor()
        clearLastStop(groupIdentifier: groupId)

        let prepared = V2rayConfigUtilities.prepareRuntimeConfig(
            rawConfig,
            enableTrafficStats: true,
            apiPort: defaultApiPort,
            injectTunInbound: true,
            tunName: "xray0",
            mtu: defaultMtu
        )
        self.activeApiPort = prepared.apiPort

        let networkSettings = buildTunnelNetworkSettings(
            dnsServers: prepared.dnsServers,
            bypassSubnets: bypassSubnets,
            mtu: defaultMtu
        )

        V2rayLogManager.shared.log("Applying tunnel network settings (MTU=\(defaultMtu), DNS=\(prepared.dnsServers.joined(separator: ",")))", level: "I", tag: "V2rayPacketTunnelProvider")

        setTunnelNetworkSettings(networkSettings) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                V2rayLogManager.shared.log("setTunnelNetworkSettings failed: \(error.localizedDescription)", level: "E", tag: "V2rayPacketTunnelProvider")
                completionHandler(error)
                return
            }

            guard let tunFd = self.resolveTunnelFileDescriptor(), tunFd > 0 else {
                let err = NSError(
                    domain: "V2rayPacketTunnelProvider",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to resolve a valid utun file descriptor from NetworkExtension."]
                )
                V2rayLogManager.shared.log("startTunnel failed: \(err.localizedDescription)", level: "E", tag: "V2rayPacketTunnelProvider")
                completionHandler(err)
                return
            }

            do {
                let datDir = LibXrayBridge.shared.prepareAssetsDirectory(groupIdentifier: self.groupIdentifier).path
                let configFileURL = self.resolveRuntimeConfigFileURL(groupIdentifier: self.groupIdentifier)

                try LibXrayBridge.shared.startXray(
                    configJSON: prepared.config,
                    datDir: datDir,
                    configFileURL: configFileURL,
                    tunFd: tunFd
                )
                self.startTrafficMonitorIfNeeded()
                V2rayLogManager.shared.log("Tunnel started successfully (tunFd=\(tunFd))", level: "I", tag: "V2rayPacketTunnelProvider")
                completionHandler(nil)
            } catch {
                V2rayLogManager.shared.log("Failed to start Xray core inside tunnel: \(error.localizedDescription)", level: "E", tag: "V2rayPacketTunnelProvider")
                completionHandler(error)
            }
        }
    }

    open override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        V2rayLogManager.shared.log("Stopping tunnel (reason=\(reason.rawValue))", level: "I", tag: "V2rayPacketTunnelProvider")
        stopTrafficMonitor()

        if let stats = LibXrayBridge.shared.queryOutboundTraffic(apiPort: activeApiPort) {
            stateLock.lock()
            lastDownload = max(lastDownload, stats.download)
            lastUpload = max(lastUpload, stats.upload)
            stateLock.unlock()
        }

        persistLastStopIfNeeded()
        LibXrayBridge.shared.stopXray()
        completionHandler()
    }

    open override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)? = nil) {
        guard let message = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any],
              let command = message["command"] as? String else {
            completionHandler?(nil)
            return
        }

        switch command {
        case "queryStats":
            let stats = LibXrayBridge.shared.queryOutboundTraffic(apiPort: activeApiPort) ?? (0, 0)
            stateLock.lock()
            lastDownload = max(lastDownload, stats.download)
            lastUpload = max(lastUpload, stats.upload)
            let currentReason = stopReason
            stateLock.unlock()
            let response: [String: Any] = [
                "download": stats.download,
                "upload": stats.upload,
                "stopReason": currentReason
            ]
            let data = try? JSONSerialization.data(withJSONObject: response)
            completionHandler?(data)

        case "measureDelay":
            let url = (message["url"] as? String) ?? "https://google.com/generate_204"
            DispatchQueue.global(qos: .userInitiated).async {
                let delay = LibXrayBridge.shared.measureConnectedDelay(url: url)
                let response: [String: Any] = ["delay": delay]
                let data = try? JSONSerialization.data(withJSONObject: response)
                completionHandler?(data)
            }

        case "getCoreVersion":
            let response: [String: Any] = ["version": LibXrayBridge.shared.getCoreVersion()]
            let data = try? JSONSerialization.data(withJSONObject: response)
            completionHandler?(data)

        default:
            completionHandler?(nil)
        }
    }

    // MARK: - Traffic Limit Monitoring & Last-Stop Persistence

    private func startTrafficMonitorIfNeeded() {
        stateLock.lock()
        let limit = trafficLimitBytes
        stateLock.unlock()
        guard limit > 0 else { return }

        stopTrafficMonitor()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            self?.checkTrafficLimit()
        }
        timer.resume()
        stateLock.lock()
        self.trafficMonitorTimer = timer
        stateLock.unlock()
    }

    private func stopTrafficMonitor() {
        stateLock.lock()
        let timer = trafficMonitorTimer
        trafficMonitorTimer = nil
        stateLock.unlock()
        timer?.cancel()
    }

    private func checkTrafficLimit() {
        guard let stats = LibXrayBridge.shared.queryOutboundTraffic(apiPort: activeApiPort) else {
            return
        }
        var shouldStop = false
        var limit: Int64 = 0
        stateLock.lock()
        lastDownload = max(lastDownload, stats.download)
        lastUpload = max(lastUpload, stats.upload)
        limit = trafficLimitBytes
        if limit > 0 && stopReason.isEmpty && (lastDownload + lastUpload) >= limit {
            stopReason = Self.stopReasonTrafficLimit
            shouldStop = true
        }
        stateLock.unlock()

        if shouldStop {
            V2rayLogManager.shared.log(
                "Traffic limit of \(limit) bytes reached inside extension, cancelling tunnel.",
                level: "I",
                tag: "V2rayPacketTunnelProvider"
            )
            stopTrafficMonitor()
            persistLastStopIfNeeded()
            LibXrayBridge.shared.stopXray()
            cancelTunnelWithError(nil)
        }
    }

    private func persistLastStopIfNeeded() {
        stateLock.lock()
        if lastStopPersisted {
            stateLock.unlock()
            return
        }
        lastStopPersisted = true
        let reason = stopReason
        let upload = lastUpload
        let download = lastDownload
        stateLock.unlock()

        guard let url = resolveLastStopFileURL(groupIdentifier: groupIdentifier) else {
            return
        }
        let payload: [String: Any] = [
            "stopReason": reason,
            "upload": upload,
            "download": download,
            "stoppedAt": Int64(Date().timeIntervalSince1970 * 1000)
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func clearLastStop(groupIdentifier: String) {
        guard let url = resolveLastStopFileURL(groupIdentifier: groupIdentifier) else {
            return
        }
        try? FileManager.default.removeItem(at: url)
    }

    private func resolveLastStopFileURL(groupIdentifier: String) -> URL? {
        if !groupIdentifier.isEmpty,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) {
            return container.appendingPathComponent(Self.lastStopFileName)
        }
        return nil
    }

    // MARK: - Network Settings Construction

    private func buildTunnelNetworkSettings(
        dnsServers: [String],
        bypassSubnets: [String],
        mtu: Int
    ) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "26.26.26.2")
        settings.mtu = NSNumber(value: mtu)

        // IPv4 configuration (matches Android V2rayVPNService 26.26.26.1/30)
        let ipv4Settings = NEIPv4Settings(addresses: ["26.26.26.1"], subnetMasks: ["255.255.255.252"])
        if bypassSubnets.isEmpty {
            ipv4Settings.includedRoutes = [NEIPv4Route.default()]
        } else {
            var includedRoutes: [NEIPv4Route] = []
            for cidr in bypassSubnets {
                if let route = parseIPv4CIDR(cidr) {
                    includedRoutes.append(route)
                }
            }
            ipv4Settings.includedRoutes = includedRoutes.isEmpty ? [NEIPv4Route.default()] : includedRoutes
        }
        settings.ipv4Settings = ipv4Settings

        // IPv6 sinkhole configuration (matches Android fd00:1:fd00:1:fd00:1:fd00:1/126)
        let ipv6Settings = NEIPv6Settings(
            addresses: ["fd00:1:fd00:1:fd00:1:fd00:1"],
            networkPrefixLengths: [126]
        )
        ipv6Settings.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6Settings

        // DNS Settings
        let dnsSettings = NEDNSSettings(servers: dnsServers.isEmpty ? ["1.1.1.1", "8.8.8.8"] : dnsServers)
        dnsSettings.matchDomains = [""]
        settings.dnsSettings = dnsSettings

        return settings
    }

    private func parseIPv4CIDR(_ cidr: String) -> NEIPv4Route? {
        let parts = cidr.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/")
        guard parts.count == 2,
              let prefixLength = Int(parts[1]),
              (0...32).contains(prefixLength) else {
            return nil
        }
        let ip = String(parts[0])
        let maskInt: UInt32 = prefixLength == 0 ? 0 : (~UInt32(0) << (32 - prefixLength))
        let mask = String(
            format: "%d.%d.%d.%d",
            (maskInt >> 24) & 0xFF,
            (maskInt >> 16) & 0xFF,
            (maskInt >> 8) & 0xFF,
            maskInt & 0xFF
        )
        return NEIPv4Route(destinationAddress: ip, subnetMask: mask)
    }

    // MARK: - TUN File Descriptor Discovery

    /// Locates the underlying `utun` file descriptor created by `NEPacketTunnelProvider`
    /// using public POSIX socket inspection (`AF_SYSTEM` + `SYSPROTO_CONTROL` / `UTUN_OPT_IFNAME`),
    /// avoiding private KVC (`packetFlow.socket.fileDescriptor`).
    private func resolveTunnelFileDescriptor() -> Int32? {
        let sysprotoControl: Int32 = 2   // SYSPROTO_CONTROL
        let utunOptIfname: Int32 = 2     // UTUN_OPT_IFNAME
        var buf = [CChar](repeating: 0, count: Int(IFNAMSIZ) + 1)

        for fd: Int32 in 0...1024 {
            var storage = sockaddr_storage()
            var addrLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let peerRes = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getpeername(fd, $0, &addrLen)
                }
            }
            guard peerRes == 0, Int32(storage.ss_family) == AF_SYSTEM else {
                continue
            }

            var len = socklen_t(IFNAMSIZ)
            buf[0] = 0
            if getsockopt(fd, sysprotoControl, utunOptIfname, &buf, &len) == 0 {
                buf[Int(IFNAMSIZ)] = 0
                let name = String(cString: buf)
                if name.hasPrefix("utun") {
                    return fd
                }
            }
        }

        return nil
    }

    // MARK: - Shared Container Helpers

    private func resolveRuntimeConfigFileURL(groupIdentifier: String) -> URL {
        if !groupIdentifier.isEmpty,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) {
            return container.appendingPathComponent("xray_runtime_config.json")
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("xray_runtime_config.json")
    }

    private func readSharedConfig(groupIdentifier: String) -> String? {
        guard !groupIdentifier.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            return nil
        }
        let url = container.appendingPathComponent("xray_shared_config.json")
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
