import Foundation
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
  private static let ipv4 = "198.18.0.1"
  private static let ipv6 = "fdfe:dcba:9876::1"
  private static let mtu = 1500

  @MainActor private var session: CoreSession?
  @MainActor private var bridge: PacketBridge?
  @MainActor private var pressure: DispatchSourceMemoryPressure?
  @MainActor private var startup: Task<Void, Error>?
  @MainActor private var listening = false

  override func startTunnel(options: [String: NSObject]?) async throws {
    try await begin(upstreams: options?[TunnelDns.upstreamsOption] as? [String] ?? [])
  }

  @MainActor private func begin(upstreams: [String]) async throws {
    let start = Task { try await configure(upstreams: upstreams) }
    startup = start
    do {
      try await start.value
    } catch {
      await shutDown()
      throw error
    }
    startup = nil
  }

  @MainActor private func configure(upstreams: [String]) async throws {
    guard let profile = protocolConfiguration as? NETunnelProviderProtocol,
          let token = profile.providerConfiguration?["token"] as? String,
          token.utf8.count == 32
    else { throw TunnelError("FlClash VPN configuration is incomplete") }

    guard concord_start(nil) == 0 else { throw TunnelError("Concord could not start") }
    let core = try CoreSession()
    session = core
    _ = try await core.call("core.hello", [
      "protocol": ["min": 1, "max": 1],
      "client": ["name": "FlClash iOS VPN", "version": "1"],
    ])
    _ = try await core.call("core.init", ["home": try TunnelFiles.home().path])
    let currentUpstreams = TunnelDns.upstreams(excludingTunnel: true)
    _ = try await core.call("network.update", [
      "dnsServers": currentUpstreams.isEmpty ? upstreams : currentUpstreams,
    ])
    _ = try await core.call("config.apply", ["source": ["replay": [:]]])
    try Task.checkCancellation()

    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: Self.ipv4)
    let ipv4 = NEIPv4Settings(addresses: [Self.ipv4], subnetMasks: ["255.255.255.252"])
    ipv4.includedRoutes = [.default()]
    settings.ipv4Settings = ipv4
    let ipv6 = NEIPv6Settings(addresses: [Self.ipv6], networkPrefixLengths: [126])
    ipv6.includedRoutes = [.default()]
    settings.ipv6Settings = ipv6
    let dns = NEDNSSettings(servers: [TunnelDns.server])
    dns.matchDomains = [""]
    settings.dnsSettings = dns
    settings.mtu = NSNumber(value: Self.mtu)

    let (packets, handle) = try PacketBridge.open(packetFlow)
    bridge = packets
    _ = try await core.call("tun.start", [
      "source": ["kind": "inherited", "handle": handle],
      "mtu": Self.mtu,
      "address": ["\(Self.ipv4)/30", "\(Self.ipv6)/126"],
      "dns": [TunnelDns.server],
    ])
    try Task.checkCancellation()
    try await setTunnelNetworkSettings(settings)
    try Task.checkCancellation()
    guard concord_listen(try TunnelFiles.socketPath(), token) == 0 else {
      throw TunnelError("Concord could not open the App Group socket")
    }
    listening = true
    packets.start()
    observePressure()
  }

  @MainActor private func observePressure() {
    let source = DispatchSource.makeMemoryPressureSource(
      eventMask: [.normal, .warning, .critical], queue: .main)
    source.setEventHandler { [weak self] in
      guard let data = self?.pressure?.data else { return }
      concord_memory_pressure(data.contains(.critical) ? 3 : data.contains(.warning) ? 2 : 0)
    }
    pressure = source
    source.activate()
  }

  override func stopTunnel(with reason: NEProviderStopReason) async {
    await end()
  }

  @MainActor private func end() async {
    let start = startup
    startup = nil
    start?.cancel()
    _ = await start?.result
    await shutDown()
  }

  @MainActor private func shutDown() async {
    pressure?.cancel()
    pressure = nil
    if listening {
      concord_listen_stop()
      listening = false
    }
    let core = session
    session = nil
    if let core {
      _ = try? await core.call("tun.stop")
      core.close()
    }
    bridge?.stop()
    bridge = nil
  }
}
