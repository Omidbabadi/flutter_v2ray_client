#if canImport(Flutter)
import Flutter
import UIKit
import NetworkExtension

public class FlutterV2rayPlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
    private static let lastStopFileName = "v2ray_last_stop.json"

    private var methodChannel: FlutterMethodChannel?
    private var eventChannel: FlutterEventChannel?
    private var eventSink: FlutterEventSink?

    // Configuration from initializeV2Ray (accessed on main queue)
    private var providerBundleIdentifier: String = ""
    private var groupIdentifier: String = ""

    // Active connection state (accessed on main queue)
    private var isProxyOnlyMode: Bool = false
    private var activeManager: NETunnelProviderManager?
    private var vpnObserver: NSObjectProtocol?
    private var statusTimer: DispatchSourceTimer?
    private var connectedAt: Date?

    // Traffic counters (accessed on main queue)
    private var totalDownload: Int64 = 0
    private var totalUpload: Int64 = 0
    private var downloadSpeed: Int64 = 0
    private var uploadSpeed: Int64 = 0
    private var lastRawDownload: Int64 = 0
    private var lastRawUpload: Int64 = 0
    private var currentState: String = "DISCONNECTED"

    // Traffic limit: stop the tunnel once upload + download reaches it (0 = no limit).
    static let stopReasonTrafficLimit = "TRAFFIC_LIMIT_REACHED"
    private var trafficLimitBytes: Int64 = 0
    // Why the tunnel was stopped, sent as the 7th status field ("" = normal stop).
    private var stopReason: String = ""
    private var activeApiPort: Int = 10085
    private var activeLocalProxyPort: Int?
    private var activeLocalProxyIsSocks: Bool = false

    public static func register(with registrar: FlutterPluginRegistrar) {
        let methodChannel = FlutterMethodChannel(
            name: "flutter_v2ray_client",
            binaryMessenger: registrar.messenger()
        )
        let eventChannel = FlutterEventChannel(
            name: "flutter_v2ray_client/status",
            binaryMessenger: registrar.messenger()
        )

        let instance = FlutterV2rayPlugin()
        instance.methodChannel = methodChannel
        instance.eventChannel = eventChannel

        registrar.addMethodCallDelegate(instance, channel: methodChannel)
        eventChannel.setStreamHandler(instance)
    }

    deinit {
        stopStatusTimer()
        if let observer = vpnObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func finishOnMain(_ result: @escaping FlutterResult, _ value: Any?) {
        if Thread.isMainThread {
            result(value)
        } else {
            DispatchQueue.main.async {
                result(value)
            }
        }
    }

    private func runOnMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }

    private func resolvedProviderBundleId() -> String {
        if !providerBundleIdentifier.isEmpty {
            return providerBundleIdentifier
        }
        return "\(Bundle.main.bundleIdentifier ?? "com.example.example").XrayTunnel"
    }

    private func matchingManager(from managers: [NETunnelProviderManager]?) -> NETunnelProviderManager? {
        let targetBundleId = resolvedProviderBundleId()
        return managers?.first { mgr in
            guard let proto = mgr.protocolConfiguration as? NETunnelProviderProtocol else { return false }
            return proto.providerBundleIdentifier == targetBundleId
        }
    }

    // MARK: - FlutterStreamHandler

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        runOnMain { [weak self] in
            self?.eventSink = events
            self?.emitCurrentStatus()
        }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        runOnMain { [weak self] in
            self?.eventSink = nil
        }
        return nil
    }

    // MARK: - FlutterPlugin Method Call Handler

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]

        switch call.method {
        case "initializeV2Ray":
            handleInitialize(args: args, result: result)

        case "requestPermission":
            handleRequestPermission(args: args, result: result)

        case "startV2Ray":
            handleStartV2Ray(args: args, result: result)

        case "stopV2Ray":
            handleStopV2Ray(result: result)

        case "getServerDelay":
            handleGetServerDelay(args: args, result: result)

        case "getConnectedServerDelay":
            handleGetConnectedServerDelay(args: args, result: result)

        case "getCoreVersion":
            finishOnMain(result, LibXrayBridge.shared.getCoreVersion())

        case "getServiceState":
            handleGetServiceState(result: result)

        case "getLogs":
            DispatchQueue.global(qos: .userInitiated).async {
                let logs = V2rayLogManager.shared.getLogs()
                DispatchQueue.main.async {
                    result(logs)
                }
            }

        case "clearLogs":
            DispatchQueue.global(qos: .userInitiated).async {
                let cleared = V2rayLogManager.shared.clearLogs()
                DispatchQueue.main.async {
                    result(cleared)
                }
            }

        case "getPlatformVersion":
            finishOnMain(result, "iOS " + UIDevice.current.systemVersion)

        default:
            finishOnMain(result, FlutterMethodNotImplemented)
        }
    }

    // MARK: - Method Implementations

    private func handleInitialize(args: [String: Any], result: @escaping FlutterResult) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            let bundleId = (args["providerBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let groupId = (args["groupIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !bundleId.isEmpty {
                self.providerBundleIdentifier = bundleId
            } else if let mainBundleId = Bundle.main.bundleIdentifier {
                self.providerBundleIdentifier = "\(mainBundleId).XrayTunnel"
            }

            if !groupId.isEmpty {
                self.groupIdentifier = groupId
            } else if let mainBundleId = Bundle.main.bundleIdentifier {
                self.groupIdentifier = "group.\(mainBundleId)"
            }

            V2rayLogManager.shared.configure(groupIdentifier: self.groupIdentifier)
            let gid = self.groupIdentifier
            DispatchQueue.global(qos: .utility).async {
                _ = LibXrayBridge.shared.prepareAssetsDirectory(groupIdentifier: gid)
            }

            self.observeVPNStatusChanges()
            self.syncExistingTunnelState()

            V2rayLogManager.shared.log(
                "Initialized iOS V2Ray plugin (provider=\(self.providerBundleIdentifier), group=\(self.groupIdentifier))",
                level: "I",
                tag: "FlutterV2rayPlugin"
            )
            self.finishOnMain(result, nil)
        }
    }

    private func handleRequestPermission(args: [String: Any], result: @escaping FlutterResult) {
        if (args["proxy_only"] as? Bool) == true {
            finishOnMain(result, true)
            return
        }

        loadOrCreateTunnelManager { [weak self] manager, error in
            guard let self = self else {
                DispatchQueue.main.async { result(false) }
                return
            }
            self.runOnMain {
                if let error = error {
                    V2rayLogManager.shared.log("VPN permission request error: \(error.localizedDescription)", level: "E", tag: "FlutterV2rayPlugin")
                    self.finishOnMain(result, false)
                    return
                }
                guard let manager = manager else {
                    self.finishOnMain(result, false)
                    return
                }
                self.activeManager = manager
                self.finishOnMain(result, true)
            }
        }
    }

    private func handleStartV2Ray(args: [String: Any], result: @escaping FlutterResult) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            let remark = (args["remark"] as? String) ?? "Flutter V2Ray"
            let rawConfig = (args["config"] as? String) ?? ""
            let proxyOnly = (args["proxy_only"] as? Bool) ?? false
            let bypassSubnets = (args["bypass_subnets"] as? [String]) ?? []
            let limit = (args["traffic_limit_bytes"] as? NSNumber)?.int64Value ?? 0

            self.isProxyOnlyMode = proxyOnly
            self.trafficLimitBytes = max(0, limit)
            self.stopReason = ""
            self.clearLastStop()
            self.resetTrafficMetrics()

            if proxyOnly {
                self.startProxyOnlySession(remark: remark, rawConfig: rawConfig, result: result)
            } else {
                self.startVPNSession(remark: remark, rawConfig: rawConfig, bypassSubnets: bypassSubnets, result: result)
            }
        }
    }

    private func handleStopV2Ray(result: @escaping FlutterResult) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            V2rayLogManager.shared.log("Stopping V2Ray (proxyOnly=\(self.isProxyOnlyMode))", level: "I", tag: "FlutterV2rayPlugin")

            if self.isProxyOnlyMode || LibXrayBridge.shared.isCoreRunning {
                self.writeLastStop(
                    stopReason: self.stopReason,
                    upload: self.totalUpload,
                    download: self.totalDownload
                )
                LibXrayBridge.shared.stopXray()
                self.stopStatusTimer()
                self.connectedAt = nil
                self.downloadSpeed = 0
                self.uploadSpeed = 0
                self.updateStateAndEmit("DISCONNECTED")
            }

            if let manager = self.activeManager {
                manager.connection.stopVPNTunnel()
                self.stopStatusTimer()
                self.connectedAt = nil
                self.downloadSpeed = 0
                self.uploadSpeed = 0
                self.updateStateAndEmit("DISCONNECTED")
                self.finishOnMain(result, nil)
                return
            }

            NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
                guard let self = self else {
                    DispatchQueue.main.async { result(nil) }
                    return
                }
                self.runOnMain {
                    if let manager = self.matchingManager(from: managers) {
                        manager.connection.stopVPNTunnel()
                    }
                    self.stopStatusTimer()
                    self.connectedAt = nil
                    self.downloadSpeed = 0
                    self.uploadSpeed = 0
                    self.updateStateAndEmit("DISCONNECTED")
                    self.finishOnMain(result, nil)
                }
            }
        }
    }

    private func handleGetServerDelay(args: [String: Any], result: @escaping FlutterResult) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            let rawConfig = (args["config"] as? String) ?? ""
            let url = (args["url"] as? String) ?? "https://google.com/generate_204"
            let groupId = self.groupIdentifier

            DispatchQueue.global(qos: .userInitiated).async {
                let datDir = LibXrayBridge.shared.prepareAssetsDirectory(groupIdentifier: groupId).path
                let delay = LibXrayBridge.shared.measureOutboundDelay(
                    configJSON: rawConfig,
                    url: url,
                    datDir: datDir
                )
                DispatchQueue.main.async {
                    result(delay)
                }
            }
        }
    }

    private func handleGetConnectedServerDelay(args: [String: Any], result: @escaping FlutterResult) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            let url = (args["url"] as? String) ?? "https://google.com/generate_204"

            guard self.currentState == "CONNECTED" else {
                self.finishOnMain(result, -1)
                return
            }

            if self.isProxyOnlyMode {
                let port = self.activeLocalProxyPort
                let isSocks = self.activeLocalProxyIsSocks
                DispatchQueue.global(qos: .userInitiated).async {
                    let delay = LibXrayBridge.shared.measureConnectedDelay(
                        url: url,
                        localProxyPort: port,
                        isSocksProxy: isSocks
                    )
                    DispatchQueue.main.async {
                        result(delay)
                    }
                }
                return
            }

            // In VPN mode, ask the PacketTunnel extension via sendProviderMessage, falling back to direct URLSession probe
            if let session = self.activeManager?.connection as? NETunnelProviderSession,
               session.status == .connected,
               let payload = try? JSONSerialization.data(withJSONObject: ["command": "measureDelay", "url": url]) {
                do {
                    try session.sendProviderMessage(payload) { responseData in
                        if let data = responseData,
                           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                           let delay = json["delay"] as? Int {
                            DispatchQueue.main.async {
                                result(delay)
                            }
                        } else {
                            DispatchQueue.global(qos: .userInitiated).async {
                                let fallbackDelay = LibXrayBridge.shared.measureConnectedDelay(url: url)
                                DispatchQueue.main.async {
                                    result(fallbackDelay)
                                }
                            }
                        }
                    }
                    return
                } catch {
                    // Fall through to direct URLSession probe
                }
            }

            DispatchQueue.global(qos: .userInitiated).async {
                let delay = LibXrayBridge.shared.measureConnectedDelay(url: url)
                DispatchQueue.main.async {
                    result(delay)
                }
            }
        }
    }

    // MARK: - Proxy-Only Mode (In-Process LibXray)

    private func startProxyOnlySession(
        remark: String,
        rawConfig: String,
        result: @escaping FlutterResult
    ) {
        updateStateAndEmit("CONNECTING")
        let groupId = self.groupIdentifier

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let prepared = V2rayConfigUtilities.prepareRuntimeConfig(
                rawConfig,
                enableTrafficStats: true,
                apiPort: 10085,
                injectTunInbound: false
            )
            let localProxy = self.extractLocalPort(from: prepared.config)
            let datDir = LibXrayBridge.shared.prepareAssetsDirectory(groupIdentifier: groupId).path
            let configURL = FileManager.default.temporaryDirectory.appendingPathComponent("xray_proxy_config.json")

            do {
                try LibXrayBridge.shared.startXray(
                    configJSON: prepared.config,
                    datDir: datDir,
                    configFileURL: configURL,
                    tunFd: 0
                )
                DispatchQueue.main.async {
                    self.activeApiPort = prepared.apiPort
                    self.activeLocalProxyPort = localProxy?.port
                    self.activeLocalProxyIsSocks = localProxy?.isSocks ?? false
                    self.connectedAt = Date()
                    self.updateStateAndEmit("CONNECTED")
                    self.startStatusTimer()
                    V2rayLogManager.shared.log("Started proxy-only session (\(remark))", level: "I", tag: "FlutterV2rayPlugin")
                    result(nil)
                }
            } catch {
                DispatchQueue.main.async {
                    self.updateStateAndEmit("DISCONNECTED")
                    V2rayLogManager.shared.log("Proxy-only start failed: \(error.localizedDescription)", level: "E", tag: "FlutterV2rayPlugin")
                    result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
                }
            }
        }
    }

    // MARK: - VPN Mode (NETunnelProviderManager + V2rayPacketTunnelProvider)

    private func startVPNSession(
        remark: String,
        rawConfig: String,
        bypassSubnets: [String],
        result: @escaping FlutterResult
    ) {
        updateStateAndEmit("CONNECTING")
        saveSharedConfig(rawConfig)

        let limitBytes = self.trafficLimitBytes
        loadOrCreateTunnelManager(
            remark: remark,
            rawConfig: rawConfig,
            bypassSubnets: bypassSubnets,
            trafficLimitBytes: limitBytes
        ) { [weak self] manager, error in
            guard let self = self else {
                DispatchQueue.main.async {
                    result(FlutterError(code: "VPN_DEALLOCATED", message: "Plugin instance released", details: nil))
                }
                return
            }
            self.runOnMain {
                if let error = error {
                    self.updateStateAndEmit("DISCONNECTED")
                    V2rayLogManager.shared.log("Failed to configure VPN manager: \(error.localizedDescription)", level: "E", tag: "FlutterV2rayPlugin")
                    result(FlutterError(code: "VPN_CONFIG_ERROR", message: error.localizedDescription, details: nil))
                    return
                }

                guard let manager = manager else {
                    self.updateStateAndEmit("DISCONNECTED")
                    result(FlutterError(code: "VPN_MANAGER_NIL", message: "NETunnelProviderManager is nil", details: nil))
                    return
                }

                self.activeManager = manager
                let options: [String: NSObject] = [
                    "config": rawConfig as NSString,
                    "remark": remark as NSString,
                    "groupIdentifier": self.groupIdentifier as NSString,
                    "bypassSubnets": bypassSubnets as NSArray,
                    "trafficLimitBytes": NSNumber(value: limitBytes)
                ]

                let launchTunnel = {
                    do {
                        try manager.connection.startVPNTunnel(options: options)
                        V2rayLogManager.shared.log("Requested startVPNTunnel (\(remark))", level: "I", tag: "FlutterV2rayPlugin")
                        result(nil)
                    } catch {
                        self.updateStateAndEmit("DISCONNECTED")
                        V2rayLogManager.shared.log("startVPNTunnel threw error: \(error.localizedDescription)", level: "E", tag: "FlutterV2rayPlugin")
                        result(FlutterError(code: "VPN_START_ERROR", message: error.localizedDescription, details: nil))
                    }
                }

                // If a tunnel is already active, stop it first so switching servers cleanly restarts Xray.
                let currentStatus = manager.connection.status
                if currentStatus == .connected || currentStatus == .connecting || currentStatus == .reasserting {
                    V2rayLogManager.shared.log("Stopping existing VPN tunnel before starting new server (\(remark))", level: "I", tag: "FlutterV2rayPlugin")
                    self.stopTunnelAndWait(manager: manager, timeoutSeconds: 3.0) {
                        launchTunnel()
                    }
                } else {
                    launchTunnel()
                }
            }
        }
    }

    private func stopTunnelAndWait(
        manager: NETunnelProviderManager,
        timeoutSeconds: TimeInterval,
        completion: @escaping () -> Void
    ) {
        var completed = false
        var observer: NSObjectProtocol?

        let finishOnce = {
            guard !completed else { return }
            completed = true
            if let obs = observer {
                NotificationCenter.default.removeObserver(obs)
                observer = nil
            }
            completion()
        }

        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: manager.connection,
            queue: .main
        ) { _ in
            let st = manager.connection.status
            if st == .disconnected || st == .invalid {
                finishOnce()
            }
        }

        manager.connection.stopVPNTunnel()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
            finishOnce()
        }
    }

    private func loadOrCreateTunnelManager(
        remark: String = "Flutter V2Ray",
        rawConfig: String? = nil,
        bypassSubnets: [String] = [],
        trafficLimitBytes: Int64? = nil,
        completion: @escaping (NETunnelProviderManager?, Error?) -> Void
    ) {
        let targetBundleId = resolvedProviderBundleId()
        let currentGroupId = self.groupIdentifier

        NETunnelProviderManager.loadAllFromPreferences { managers, error in
            if let error = error {
                completion(nil, error)
                return
            }

            let manager = managers?.first { mgr in
                guard let proto = mgr.protocolConfiguration as? NETunnelProviderProtocol else { return false }
                return proto.providerBundleIdentifier == targetBundleId
            } ?? NETunnelProviderManager()

            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = targetBundleId
            proto.serverAddress = remark.isEmpty ? "Flutter V2Ray" : remark

            var providerConfig = proto.providerConfiguration ?? [:]
            providerConfig["groupIdentifier"] = currentGroupId
            providerConfig["remark"] = remark
            if let rawConfig = rawConfig {
                providerConfig["config"] = rawConfig
                // Always overwrite bypassSubnets on start so stale subnets from a prior session are cleared.
                providerConfig["bypassSubnets"] = bypassSubnets
            }
            if let limit = trafficLimitBytes {
                providerConfig["trafficLimitBytes"] = NSNumber(value: limit)
            }
            proto.providerConfiguration = providerConfig

            manager.protocolConfiguration = proto
            manager.localizedDescription = remark.isEmpty ? "Flutter V2Ray" : remark
            manager.isEnabled = true

            manager.saveToPreferences { saveError in
                if let saveError = saveError {
                    completion(nil, saveError)
                    return
                }
                manager.loadFromPreferences { reloadError in
                    if let reloadError = reloadError {
                        completion(nil, reloadError)
                        return
                    }
                    completion(manager, nil)
                }
            }
        }
    }

    // MARK: - VPN Status Observation & 1-Second Telemetry Timer

    private func observeVPNStatusChanges() {
        if let observer = vpnObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        vpnObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let connection = notification.object as? NEVPNConnection else {
                return
            }
            if let active = self.activeManager, connection !== active.connection {
                return
            }
            self.applyNEVPNStatus(connection.status)
        }
    }

    /// Asks the system (not our cached state) whether the tunnel is up, so a
    /// freshly launched app gets the real answer before the first status event.
    private func handleGetServiceState(result: @escaping FlutterResult) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                guard let self = self else {
                    result(["running": false])
                    return
                }
                let manager = self.matchingManager(from: managers)
                let status = manager?.connection.status
                let tunnelUp = status == .connected || status == .connecting || status == .reasserting
                let running = tunnelUp || (self.isProxyOnlyMode && self.currentState == "CONNECTED")

                if running {
                    result([
                        "running": true,
                        "stopReason": "",
                        "upload": NSNumber(value: self.totalUpload),
                        "download": NSNumber(value: self.totalDownload),
                        "stoppedAt": 0,
                    ])
                    return
                }

                if let lastStop = self.readLastStop() {
                    result([
                        "running": false,
                        "stopReason": (lastStop["stopReason"] as? String) ?? self.stopReason,
                        "upload": (lastStop["upload"] as? NSNumber) ?? NSNumber(value: self.totalUpload),
                        "download": (lastStop["download"] as? NSNumber) ?? NSNumber(value: self.totalDownload),
                        "stoppedAt": (lastStop["stoppedAt"] as? NSNumber) ?? 0,
                    ])
                } else {
                    result([
                        "running": false,
                        "stopReason": self.stopReason,
                        "upload": NSNumber(value: self.totalUpload),
                        "download": NSNumber(value: self.totalDownload),
                        "stoppedAt": 0,
                    ])
                }
            }
        }
    }

    private func syncExistingTunnelState() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            DispatchQueue.main.async {
                guard let self = self, let manager = self.matchingManager(from: managers) else { return }
                self.activeManager = manager
                self.applyNEVPNStatus(manager.connection.status)
            }
        }
    }

    private func applyNEVPNStatus(_ status: NEVPNStatus) {
        switch status {
        case .connected:
            if connectedAt == nil {
                connectedAt = Date()
            }
            updateStateAndEmit("CONNECTED")
            startStatusTimer()
        case .connecting, .reasserting:
            updateStateAndEmit("CONNECTING")
        case .disconnecting, .disconnected, .invalid:
            if !isProxyOnlyMode {
                stopStatusTimer()
                connectedAt = nil
                downloadSpeed = 0
                uploadSpeed = 0
                if let lastStop = readLastStop() {
                    if let reason = lastStop["stopReason"] as? String, !reason.isEmpty {
                        stopReason = reason
                    }
                    if let up = (lastStop["upload"] as? NSNumber)?.int64Value, up > totalUpload {
                        totalUpload = up
                    }
                    if let down = (lastStop["download"] as? NSNumber)?.int64Value, down > totalDownload {
                        totalDownload = down
                    }
                }
                updateStateAndEmit("DISCONNECTED")
            }
        @unknown default:
            break
        }
    }

    private func startStatusTimer() {
        stopStatusTimer()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            self?.tickStatusAndStats()
        }
        timer.resume()
        self.statusTimer = timer
    }

    private func stopStatusTimer() {
        statusTimer?.cancel()
        statusTimer = nil
    }

    private func tickStatusAndStats() {
        guard currentState == "CONNECTED" else { return }

        if isProxyOnlyMode {
            let apiPort = activeApiPort
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let stats = LibXrayBridge.shared.queryOutboundTraffic(apiPort: apiPort)
                DispatchQueue.main.async {
                    guard let self = self, self.currentState == "CONNECTED" else { return }
                    if let stats = stats {
                        self.updateTrafficCounters(newDownload: stats.download, newUpload: stats.upload)
                    }
                    self.emitCurrentStatus()
                }
            }
            return
        }

        // VPN mode: request stats from PacketTunnel extension
        if let session = activeManager?.connection as? NETunnelProviderSession,
           session.status == .connected,
           let payload = try? JSONSerialization.data(withJSONObject: ["command": "queryStats"]) {
            do {
                try session.sendProviderMessage(payload) { [weak self] responseData in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        if let data = responseData,
                           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                            let down = (json["download"] as? NSNumber)?.int64Value ?? 0
                            let up = (json["upload"] as? NSNumber)?.int64Value ?? 0
                            if let reason = json["stopReason"] as? String, !reason.isEmpty {
                                self.stopReason = reason
                            }
                            self.updateTrafficCounters(newDownload: down, newUpload: up)
                        }
                        self.emitCurrentStatus()
                    }
                }
                return
            } catch {
                // Fallback to emitting duration even if provider message fails
            }
        }

        emitCurrentStatus()
    }

    private func updateTrafficCounters(newDownload: Int64, newUpload: Int64) {
        if newDownload >= lastRawDownload && newUpload >= lastRawUpload {
            downloadSpeed = max(0, newDownload - lastRawDownload)
            uploadSpeed = max(0, newUpload - lastRawUpload)
            totalDownload = newDownload
            totalUpload = newUpload
        } else {
            // If Xray resets counters per query (delta mode)
            downloadSpeed = max(0, newDownload)
            uploadSpeed = max(0, newUpload)
            totalDownload += downloadSpeed
            totalUpload += uploadSpeed
        }
        lastRawDownload = newDownload
        lastRawUpload = newUpload
        enforceTrafficLimitIfNeeded()
    }

    /// Stops the tunnel once this session's upload + download reaches the limit.
    /// In VPN mode, V2rayPacketTunnelProvider also enforces the limit in the background.
    private func enforceTrafficLimitIfNeeded() {
        guard trafficLimitBytes > 0,
              stopReason.isEmpty,
              totalDownload + totalUpload >= trafficLimitBytes else {
            return
        }
        stopReason = FlutterV2rayPlugin.stopReasonTrafficLimit
        V2rayLogManager.shared.log(
            "Traffic limit of \(trafficLimitBytes) bytes reached, stopping the tunnel",
            level: "I",
            tag: "FlutterV2rayPlugin"
        )
        handleStopV2Ray(result: { _ in })
    }

    private func resetTrafficMetrics() {
        totalDownload = 0
        totalUpload = 0
        downloadSpeed = 0
        uploadSpeed = 0
        lastRawDownload = 0
        lastRawUpload = 0
    }

    private func updateStateAndEmit(_ newState: String) {
        runOnMain { [weak self] in
            guard let self = self else { return }
            self.currentState = newState
            self.emitCurrentStatus()
        }
    }

    private func emitCurrentStatus() {
        guard let sink = eventSink else { return }
        let durationStr = formatDuration(since: connectedAt)
        let payload: [String] = [
            durationStr,
            String(uploadSpeed),
            String(downloadSpeed),
            String(totalUpload),
            String(totalDownload),
            currentState,
            stopReason
        ]
        sink(payload)
    }

    private func formatDuration(since startDate: Date?) -> String {
        guard let start = startDate, currentState == "CONNECTED" else {
            return "00:00:00"
        }
        let elapsed = max(0, Int(Date().timeIntervalSince(start)))
        let hours = elapsed / 3600
        let minutes = (elapsed % 3600) / 60
        let seconds = elapsed % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, seconds)
    }

    // MARK: - Helpers

    private func lastStopFileURL() -> URL? {
        if !groupIdentifier.isEmpty,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) {
            return container.appendingPathComponent(Self.lastStopFileName)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent(Self.lastStopFileName)
    }

    private func readLastStop() -> [String: Any]? {
        guard let url = lastStopFileURL(),
              let data = try? Data(contentsOf: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func writeLastStop(stopReason: String, upload: Int64, download: Int64) {
        guard let url = lastStopFileURL() else { return }
        let payload: [String: Any] = [
            "stopReason": stopReason,
            "upload": upload,
            "download": download,
            "stoppedAt": Int64(Date().timeIntervalSince1970 * 1000)
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: []) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func clearLastStop() {
        guard let url = lastStopFileURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func saveSharedConfig(_ config: String) {
        guard !groupIdentifier.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier) else {
            return
        }
        let fileURL = container.appendingPathComponent("xray_shared_config.json")
        try? config.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private func extractLocalPort(from configJSON: String) -> (port: Int, isSocks: Bool)? {
        guard let data = configJSON.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let inbounds = root["inbounds"] as? [[String: Any]] else {
            return nil
        }
        // Prefer HTTP inbound first because iOS URLSession natively supports HTTP/HTTPS proxies in connectionProxyDictionary.
        for inbound in inbounds {
            if let proto = (inbound["protocol"] as? String)?.lowercased(),
               proto == "http",
               let port = (inbound["port"] as? NSNumber)?.intValue, port > 0 {
                return (port, false)
            }
        }
        for inbound in inbounds {
            if let proto = (inbound["protocol"] as? String)?.lowercased(),
               proto == "socks",
               let port = (inbound["port"] as? NSNumber)?.intValue, port > 0 {
                return (port, true)
            }
        }
        return nil
    }
}
#endif
