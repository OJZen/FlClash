import Foundation

final class CoreSession: @unchecked Sendable {
  private typealias Reply = CheckedContinuation<[String: Any], Error>
  private let lock = NSLock()
  private var session: UInt64 = 0
  private var sequence = 0
  private var pending: [Int: Reply] = [:]

  init() throws {
    let context = Unmanaged.passRetained(self).toOpaque()
    session = concord_open_callback({ context, data, length in
      guard let context, let data else { return false }
      Unmanaged<CoreSession>.fromOpaque(context).takeUnretainedValue()
        .receive(Data(bytes: data, count: length))
      return true
    }, context, { context in
      guard let context else { return }
      Unmanaged<CoreSession>.fromOpaque(context).release()
    })
    guard session != 0 else { throw TunnelError("Concord refused the extension session") }
  }

  func call(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
    try await withCheckedThrowingContinuation { reply in
      let (handle, id) = lock.withLock {
        sequence += 1
        pending[sequence] = reply
        return (session, sequence)
      }
      do {
        let bytes = try JSONSerialization.data(withJSONObject: [
          "jsonrpc": "2.0", "id": id, "method": method, "params": params,
        ])
        let accepted = bytes.withUnsafeBytes {
          concord_send(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard accepted != 0 else { throw TunnelError("Concord session is closed") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in
          self?.take(id)?.resume(throwing: TunnelError("Concord did not answer \(method)"))
        }
      } catch {
        take(id)?.resume(throwing: error)
      }
    }
  }

  private func take(_ id: Int) -> Reply? {
    lock.withLock { pending.removeValue(forKey: id) }
  }

  private func receive(_ bytes: Data) {
    guard let message = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
          let id = message["id"] as? Int, let reply = take(id) else { return }
    if let error = message["error"] as? [String: Any] {
      let data = error["data"] as? [String: Any]
      let detail = data?["state"] as? String ?? data?["kind"] as? String
      let message = error["message"] as? String ?? "Concord request failed"
      reply.resume(throwing: TunnelError(detail.map { "\(message) (\($0))" } ?? message))
    } else {
      reply.resume(returning: message["result"] as? [String: Any] ?? [:])
    }
  }

  func close() {
    let (handle, replies) = lock.withLock {
      let handle = session
      let replies = pending
      session = 0
      pending.removeAll()
      return (handle, replies)
    }
    if handle != 0 { concord_close(handle) }
    for reply in replies.values { reply.resume(throwing: TunnelError("Concord session is closed")) }
  }
}
