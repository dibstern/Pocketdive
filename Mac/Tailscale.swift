// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Independently pin the QR to the machine selected at setup. The helper
// validates the full configuration, including the login and phone addresses.
struct TailscaleConfig: Decodable {
  let host: String

  static func load() -> Self? {
    guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
      let data = try? Data(contentsOf: folder.appendingPathComponent("Pocketdive/tailscale.json")),
      let config = try? JSONDecoder().decode(Self.self, from: data), config.validHost
    else { return nil }
    return config
  }

  private var validHost: Bool {
    guard host.utf8.count <= 253, host.hasSuffix(".ts.net") else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count == 4 && labels.allSatisfy { label in
      (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
        && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
  }

  func accepts(_ invitation: String) -> Bool {
    let prefix = "https://\(host):9443/#tail="
    guard validHost, invitation.utf8.starts(with: prefix.utf8) else { return false }
    let key = invitation.utf8.dropFirst(prefix.utf8.count)
    return key.count == 43 && key.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    }
  }
}
