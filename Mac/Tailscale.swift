// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// Discovery is read-only. The helper rechecks this Mac's MagicDNS name and
// the selected node ID against live Tailscale status before starting Serve.
struct TailscaleConfig: Decodable, Sendable {
  struct Device: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let os: String
    let online: Bool

    var label: String {
      let safeOS = (1...32).contains(os.utf8.count) && os.utf8.allSatisfy { (32...126).contains($0) }
      return "\(name) · \(safeOS ? os : "Unknown OS") · \(online ? "Online" : "Offline")"
    }
  }

  let host: String
  let devices: [Device]

  static var helperURL: URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pocketdive-host")
  }

  static func decode(_ data: Data) -> Self? {
    guard let config = try? JSONDecoder().decode(Self.self, from: data), config.validHost,
      Set(config.devices.map(\.id)).count == config.devices.count,
      config.devices.allSatisfy({ device in
        !device.id.isEmpty && device.id.utf8.allSatisfy { (33...126).contains($0) }
          && Self.validLabel(device.name[...])
      })
    else { return nil }
    return config
  }

  enum Discovery: Sendable {
    case found(TailscaleConfig)
    case failed(String)
  }

  static func discover() async -> Discovery {
    // The CLI can take several seconds. Drain output off the main actor
    // before waiting for exit, even when the list is larger than the pipe.
    await withCheckedContinuation { (continuation: CheckedContinuation<Discovery, Never>) in
      DispatchQueue.global(qos: .userInitiated).async {
        let helper = Process()
        let output = Pipe()
        helper.executableURL = Self.helperURL
        helper.arguments = ["-list-devices"]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = output
        helper.standardError = output
        do {
          try helper.run()
          let data = output.fileHandleForReading.readDataToEndOfFile()
          helper.waitUntilExit()
          if helper.terminationReason == .exit, helper.terminationStatus == 0, let list = Self.decode(data) {
            continuation.resume(returning: .found(list))
          } else if helper.terminationReason == .exit, helper.terminationStatus == 1, data.count <= 180,
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !message.isEmpty, !message.contains(where: { $0.isNewline }) {
            // The bundled helper reports a single setup instruction on failure.
            continuation.resume(returning: .failed(message))
          } else {
            continuation.resume(returning: .failed("Couldn’t read your Tailscale devices. Reconnect and refresh."))
          }
        } catch {
          continuation.resume(returning: .failed("Couldn’t start the device helper. Reinstall Pocketdive."))
        }
      }
    }
  }

  private static func validLabel(_ label: Substring) -> Bool {
    (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
      && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
  }

  private var validHost: Bool {
    guard host.utf8.count <= 253, host.hasSuffix(".ts.net") else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count == 4 && labels.allSatisfy(Self.validLabel)
  }

  func accepts(_ invitation: String, homeScreen: Bool) -> Bool {
    guard validHost else { return false }
    if homeScreen {
      return invitation.utf8.elementsEqual("https://\(host):9443/app".utf8)
    }
    let prefix = "https://\(host):9443/#tail="
    guard invitation.utf8.starts(with: prefix.utf8) else { return false }
    let key = invitation.utf8.dropFirst(prefix.utf8.count)
    return key.count == 43 && key.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    }
  }
}
