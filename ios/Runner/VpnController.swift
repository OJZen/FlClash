import Flutter
import NetworkExtension
import Security

final class VpnController {
  private var manager: NETunnelProviderManager?

  func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "flclash/ios_vpn", binaryMessenger: messenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self else { return result(FlutterMethodNotImplemented) }
        Task { @MainActor in
          do {
            switch call.method {
            case "home": result(try TunnelFiles.home().path)
            case "startLocal":
              guard concord_start(nil) == 0 else { throw TunnelError("Concord could not start") }
              result(nil)
            case "systemDns": result(TunnelDns.upstreams())
            case "status": result(try await self.status())
            case "start": result(try await self.start())
            case "stop":
              try await self.stop()
              result(nil)
            default: result(FlutterMethodNotImplemented)
            }
          } catch {
            result(FlutterError(code: "ios_vpn", message: error.localizedDescription, details: nil))
          }
        }
      }
  }

  @MainActor private var providerID: String {
    get throws {
      guard let bundleID = Bundle.main.bundleIdentifier else {
        throw TunnelError("FlClash bundle identifier is missing")
      }
      return bundleID + ".PacketTunnel"
    }
  }

  @MainActor private func load() async throws -> NETunnelProviderManager? {
    if let manager { return manager }
    let id = try providerID
    manager = try await NETunnelProviderManager.loadAllFromPreferences().first {
      ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == id
    }
    return manager
  }

  @MainActor private func connectionInfo(_ manager: NETunnelProviderManager) throws -> [String: Any]? {
    let connection = manager.connection
    guard connection.status == .connected || connection.status == .reasserting,
          let config = manager.protocolConfiguration as? NETunnelProviderProtocol,
          let token = config.providerConfiguration?["token"] as? String
    else { return nil }
    return [
      "path": try TunnelFiles.socketPath(),
      "token": token,
      "since": Int64((connection.connectedDate ?? Date()).timeIntervalSince1970 * 1000),
    ]
  }

  @MainActor private func status() async throws -> [String: Any]? {
    guard let current = try await load() else { return nil }
    return try connectionInfo(current)
  }

  @MainActor private func start() async throws -> [String: Any] {
    let current = try await load() ?? NETunnelProviderManager()
    if let info = try connectionInfo(current) { return info }
    if current.connection.status == .connecting { return try await waitForStart(current) }
    if current.connection.status == .disconnecting { try await waitForStop(current.connection) }

    var random = [UInt8](repeating: 0, count: 16)
    guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
      throw TunnelError("A VPN session token could not be created")
    }
    let profile = NETunnelProviderProtocol()
    profile.providerBundleIdentifier = try providerID
    profile.serverAddress = "FlClash"
    profile.providerConfiguration = ["token": random.map { String(format: "%02x", $0) }.joined()]
    current.localizedDescription = "FlClash"
    current.protocolConfiguration = profile
    current.isEnabled = true
    try await current.saveToPreferences()
    try await current.loadFromPreferences()
    manager = current
    let upstreams = TunnelDns.upstreams(excludingTunnel: true)
    try current.connection.startVPNTunnel(options: [TunnelDns.upstreamsOption: upstreams as NSArray])
    return try await waitForStart(current)
  }

  @MainActor private func waitForStart(_ current: NETunnelProviderManager) async throws -> [String: Any] {
    for attempt in 0..<160 {
      if let info = try connectionInfo(current) { return info }
      let status = current.connection.status
      if attempt > 3 && (status == .disconnected || status == .invalid) {
        do { try await current.connection.fetchLastDisconnectError() }
        catch { throw TunnelError(error.localizedDescription) }
        throw TunnelError("FlClash VPN disconnected during startup")
      }
      try await Task.sleep(nanoseconds: 250_000_000)
    }
    throw TunnelError("FlClash VPN did not connect in time")
  }

  @MainActor private func stop() async throws {
    guard let connection = try await load()?.connection else { return }
    connection.stopVPNTunnel()
    try await waitForStop(connection)
  }

  @MainActor private func waitForStop(_ connection: NEVPNConnection) async throws {
    for _ in 0..<100 {
      if connection.status == .disconnected || connection.status == .invalid { return }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw TunnelError("FlClash VPN did not stop in time")
  }
}
