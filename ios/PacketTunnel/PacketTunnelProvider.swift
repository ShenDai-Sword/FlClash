import Foundation
import NetworkExtension
import Mobile
import os

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let appGroupId = "__APP_GROUP_ID__"
    private var logFileURL: URL?

    private func homeDir() -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupId)?
            .appendingPathComponent("FlClash", isDirectory: true)
    }

    private func log(_ message: String) {
        let availMB = os_proc_available_memory() / (1024 * 1024)
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] [availMem=\(availMB)MB] \(message)\n"
        guard let url = logFileURL else { return }
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let dir = homeDir() else {
            completionHandler(NSError(domain: "FlClash", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "App Group container not accessible: \(appGroupId)"
            ]))
            return
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        logFileURL = dir.appendingPathComponent("packet_tunnel.log")
        log("startTunnel invoked, homeDir=\(dir.path)")

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "172.19.0.2")
        settings.mtu = 1500

        let ipv4 = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        ipv4.excludedRoutes = [
            NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "127.0.0.0", subnetMask: "255.0.0.0"),
            NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
            NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0")
        ]
        settings.ipv4Settings = ipv4

        let dns = NEDNSSettings(servers: ["172.19.0.2"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                self.log("setTunnelNetworkSettings failed: \(error.localizedDescription)")
                completionHandler(error)
                return
            }

            guard let tunFd = self.resolveTunnelFileDescriptor() else {
                self.log("Failed to resolve utun file descriptor")
                completionHandler(NSError(domain: "FlClash", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Unable to locate utun file descriptor"
                ]))
                return
            }
            self.log("Resolved utun fd=\(tunFd)")

            let initJson = "{\"home-dir\":\"\(dir.path)\",\"version\":16}"
            let configPath = dir.appendingPathComponent("config.yaml").path
            let setupJson = "{\"config-path\":\"\(configPath)\"}"

            MobileQuickSetup(initJson, setupJson, TunnelSetupBridge { [weak self] errMsg in
                guard let self = self else { return }
                if !errMsg.isEmpty {
                    self.log("QuickSetup error: \(errMsg)")
                } else {
                    self.log("QuickSetup succeeded")
                }
                let ok = MobileStartTun(
                    tunFd,
                    IosTunHandler(),
                    "gvisor",
                    "172.19.0.1/30",
                    "172.19.0.2",
                    "{\"mtu\":1500}"
                )
                self.log("MobileStartTun returned \(ok)")
                if ok {
                    completionHandler(nil)
                } else {
                    completionHandler(NSError(domain: "FlClash", code: 3, userInfo: [
                        NSLocalizedDescriptionKey: "MobileStartTun failed"
                    ]))
                }
            })
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        log("stopTunnel reason=\(reason.rawValue)")
        MobileStopTun()
        MobileForceGC()
        completionHandler()
    }

    override func handleAppMessage(
        _ messageData: Data,
        completionHandler: ((Data?) -> Void)?
    ) {
        guard let payload = String(data: messageData, encoding: .utf8) else {
            completionHandler?(nil)
            return
        }
        MobileInvokeMethod(payload, TunnelRpcBridge(completion: completionHandler))
    }

    private func resolveTunnelFileDescriptor() -> Int32? {
        if let fd = packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32, fd > 0 {
            return fd
        }
        // Fallback: scan descriptors for utun socket on iOS 15/16
        var buf = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        for fd: Int32 in 0..<1024 {
            var len = socklen_t(buf.count)
            if getsockopt(fd, 2 /* SYSPROTO_CONTROL */, 2 /* UTUN_OPT_IFNAME */, &buf, &len) == 0 {
                let name = String(cString: buf)
                if name.hasPrefix("utun") {
                    return fd
                }
            }
        }
        return nil
    }
}

private final class IosTunHandler: NSObject, MobileTunHandlerProtocol {
    func protect(_ fd: Int32, ret0_: UnsafeMutablePointer<ObjCBool>?) throws {
        // iOS NEPacketTunnelProvider automatically routes extension sockets outside the tunnel.
        ret0_?.pointee = ObjCBool(true)
    }

    func resolveUid(_ protocol_: Int32, source: String?, target: String?, ret0_: UnsafeMutablePointer<Int32>?) throws {
        ret0_?.pointee = -1
    }

    func resolvePackage(_ uid: Int32, error: NSErrorPointer) -> String {
        return ""
    }
}

private final class TunnelSetupBridge: NSObject, MobileResultHandlerProtocol {
    private let onDone: (String) -> Void
    init(onDone: @escaping (String) -> Void) {
        self.onDone = onDone
    }
    func onResult(_ data: Data?) throws {
        let msg = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        onDone(msg)
    }
}

private final class TunnelRpcBridge: NSObject, MobileResultHandlerProtocol {
    private let completion: ((Data?) -> Void)?
    init(completion: ((Data?) -> Void)?) {
        self.completion = completion
    }
    func onResult(_ data: Data?) throws {
        completion?(data)
    }
}
