import Darwin
import Foundation
import NetworkExtension

final class PacketBridge {
  private static let packetLimit = 64
  private let queue = DispatchQueue(label: "flclash.packet-flow")
  private let flow: NEPacketTunnelFlow
  private var descriptor: Int32
  private var source: DispatchSourceRead?

  static func open(_ flow: NEPacketTunnelFlow) throws -> (PacketBridge, UInt64) {
    var descriptors = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
      throw TunnelError("Could not open the packet bridge")
    }
    let bridge = PacketBridge(flow, descriptor: descriptors[0])
    guard fcntl(descriptors[0], F_SETFL, O_NONBLOCK) == 0 else {
      Darwin.close(descriptors[1])
      bridge.stop()
      throw TunnelError("Could not configure the packet bridge")
    }
    for descriptor in descriptors {
      var size: Int32 = 128 * 1024
      _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }
    let handle = concord_adopt_fd(descriptors[1])
    guard handle != 0 else {
      bridge.stop()
      throw TunnelError("Concord refused the packet bridge descriptor")
    }
    return (bridge, handle)
  }

  private init(_ flow: NEPacketTunnelFlow, descriptor: Int32) {
    self.flow = flow
    self.descriptor = descriptor
  }

  func start() {
    queue.sync {
      guard descriptor >= 0 && source == nil else { return }
      let fd = descriptor
      let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
      reader.setEventHandler { [weak self] in self?.drain() }
      reader.setCancelHandler { Darwin.close(fd) }
      source = reader
      reader.activate()
      receivePackets()
    }
  }

  func stop() {
    queue.sync {
      guard descriptor >= 0 else { return }
      if let source { source.cancel() } else { Darwin.close(descriptor) }
      descriptor = -1
      source = nil
    }
  }

  private func receivePackets() {
    flow.readPackets { [weak self] packets, protocols in
      guard let self else { return }
      self.queue.async {
        guard self.descriptor >= 0 else { return }
        for (packet, family) in zip(packets, protocols) {
          self.send(packet, family: family.uint32Value)
        }
        self.receivePackets()
      }
    }
  }

  private func send(_ packet: Data, family: UInt32) {
    guard family == AF_INET || family == AF_INET6 else { return }
    var ordered = family.bigEndian
    var header = withUnsafeBytes(of: &ordered) { Data($0) }
    header.append(packet)
    header.withUnsafeBytes {
      _ = Darwin.send(descriptor, $0.baseAddress, $0.count, 0)
    }
  }

  private func drain() {
    guard descriptor >= 0 else { return }
    var packets = [Data]()
    var families = [NSNumber]()
    var frame = [UInt8](repeating: 0, count: 65_580)
    for _ in 0..<Self.packetLimit {
      let size = recv(descriptor, &frame, frame.count, 0)
      if size <= 4 { break }
      let family = frame.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) }
      guard family == AF_INET || family == AF_INET6 else { continue }
      packets.append(Data(frame[4..<size]))
      families.append(NSNumber(value: family))
    }
    if !packets.isEmpty { flow.writePackets(packets, withProtocols: families) }
  }
}
