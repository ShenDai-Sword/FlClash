import Foundation
import Flutter
import NetworkExtension
import Mobile

final class IosServicePlugin: NSObject {
    static let packageName = "com.follow.clash"
    static let appGroupId = "__APP_GROUP_ID__"
    static let tunnelBundleId = "__BUNDLE_ID__.PacketTunnel"

    private let serviceChannel: FlutterMethodChannel
    private let coreChannel: FlutterMethodChannel
    private var vpnManager: NETunnelProviderManager?
    private var lastCommandRevision: Int = 0
    private var statusObserver: NSObjectProtocol?
    private let coreQueue = DispatchQueue(label: "com.follow.clash.ios.core", qos: .userInitiated)

    init(messenger: FlutterBinaryMessenger) {
        self.serviceChannel = FlutterMethodChannel(
            name: "\(Self.packageName)/service",
            binaryMessenger: messenger
        )
        self.coreChannel = FlutterMethodChannel(
            name: "\(Self.packageName)/core",
            binaryMessenger: messenger
        )
        super.init()

        serviceChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleServiceCall(call, result: result)
        }
        coreChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleCoreCall(call, result: result)
        }

        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let connection = notification.object as? NEVPNConnection else { return }
            if connection.status == .disconnected || connection.status == .invalid {
                self.serviceChannel.invokeMethod("stopped", arguments: [
                    "revision": self.lastCommandRevision,
                    "failure": NSNull()
                ])
            }
        }
    }

    deinit {
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func sharedContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupId)
    }

    private func handleServiceCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getAppGroupPath":
            result(sharedContainerURL()?.path ?? "")

        case "init":
            loadOrCreateManager { [weak self] error in
                if let error = error {
                    result(error.localizedDescription)
                    return
                }
                MobileSetEventListener(LocalEventBridge(channel: self?.serviceChannel))
                result("")
            }

        case "syncState":
            if let stateJson = call.arguments as? String,
               let dir = sharedContainerURL()?.appendingPathComponent("FlClash", isDirectory: true) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent("shared_state.json")
                try? stateJson.write(to: file, atomically: true, encoding: .utf8)
            }
            result("")

        case "start":
            if let rev = call.arguments as? Int {
                lastCommandRevision = rev
            }
            startTunnel { ok in
                result(ok)
            }

        case "stop":
            if let rev = call.arguments as? Int {
                lastCommandRevision = rev
            }
            vpnManager?.connection.stopVPNTunnel()
            result(true)

        case "shutdown":
            MobileSetEventListener(nil)
            result(true)

        case "getRunTime":
            if let manager = vpnManager,
               manager.connection.status == .connected,
               let connectedDate = manager.connection.connectedDate {
                result(Int(connectedDate.timeIntervalSince1970 * 1000))
            } else {
                result(0)
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func handleCoreCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard call.method == "invokeMethod", let payload = call.arguments as? String else {
            result(FlutterMethodNotImplemented)
            return
        }

        // If the PacketTunnel extension is active, forward RPC calls to the extension process.
        if let session = vpnManager?.connection as? NETunnelProviderSession,
           session.status == .connected || session.status == .connecting,
           let data = payload.data(using: .utf8) {
            do {
                try session.sendProviderMessage(data) { responseData in
                    DispatchQueue.main.async {
                        if let responseData = responseData {
                            result(FlutterStandardTypedData(bytes: responseData))
                        } else {
                            result(nil)
                        }
                    }
                }
                return
            } catch {
                // Fall through to local in-process core on IPC failure
            }
        }

        // Offline / VPN stopped: run in-process core for profile validation, parsing, etc.
        coreQueue.async {
            MobileInvokeMethod(payload, LocalResultBridge(result: result))
        }
    }

    private func loadOrCreateManager(completion: @escaping (Error?) -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            if let error = error {
                completion(error)
                return
            }
            let manager = managers?.first {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleId
            } ?? NETunnelProviderManager()

            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.tunnelBundleId
            proto.serverAddress = "FlClash"
            proto.providerConfiguration = [
                "appGroupId": Self.appGroupId
            ]
            manager.protocolConfiguration = proto
            manager.localizedDescription = "FlClash"
            manager.isEnabled = true

            manager.saveToPreferences { saveError in
                if let saveError = saveError {
                    completion(saveError)
                    return
                }
                manager.loadFromPreferences { loadError in
                    self?.vpnManager = manager
                    completion(loadError)
                }
            }
        }
    }

    private func startTunnel(completion: @escaping (Bool) -> Void) {
        loadOrCreateManager { [weak self] error in
            guard error == nil, let manager = self?.vpnManager else {
                completion(false)
                return
            }
            do {
                try manager.connection.startVPNTunnel(options: [
                    "appGroupId": Self.appGroupId as NSObject
                ])
                completion(true)
            } catch {
                completion(false)
            }
        }
    }
}

private final class LocalResultBridge: NSObject, MobileResultHandlerProtocol {
    private let result: FlutterResult
    init(result: @escaping FlutterResult) {
        self.result = result
    }
    func onResult(_ data: Data?) throws {
        DispatchQueue.main.async {
            if let data = data {
                self.result(FlutterStandardTypedData(bytes: data))
            } else {
                self.result(nil)
            }
        }
    }
}

private final class LocalEventBridge: NSObject, MobileResultHandlerProtocol {
    private weak var channel: FlutterMethodChannel?
    init(channel: FlutterMethodChannel?) {
        self.channel = channel
    }
    func onResult(_ data: Data?) throws {
        guard let data = data else { return }
        DispatchQueue.main.async {
            self.channel?.invokeMethod("event", arguments: FlutterStandardTypedData(bytes: data))
        }
    }
}
