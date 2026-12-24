import Foundation

enum TunnelFiles {
  static func root() throws -> URL {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "FlClashAppGroup") as? String,
          let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw TunnelError("FlClash App Group is unavailable") }
    return url
  }

  static func home() throws -> URL {
    let directory = try root().appendingPathComponent("Core", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    )
    return directory
  }

  static func socketPath() throws -> String {
    try root().appendingPathComponent("c").path
  }
}

struct TunnelError: LocalizedError {
  let message: String

  init(_ message: String) { self.message = message }

  var errorDescription: String? { message }
}
