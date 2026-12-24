import Foundation

enum TunnelDns {
  static let server = "198.18.0.2"
  static let upstreamsOption = "dnsServers"

  static func upstreams(excludingTunnel: Bool = false) -> [String] {
    let servers = flclash_system_resolvers() as? [String] ?? []
    return excludingTunnel ? servers.filter { $0 != "\(server):53" } : servers
  }
}
