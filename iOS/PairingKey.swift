// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import Security

// One device-bound signing key per locally approved Mac session. The web
// viewer receives a public point and action-specific signatures only.
@MainActor final class PairingKey {
  enum Failure: Error { case invalid, unavailable }
  #if targetEnvironment(simulator)
  // Exercise the protocol without using the simulator's persistent Keychain.
  private typealias SigningKey = P256.Signing.PrivateKey
  private static var simulated: (origin: String, key: SigningKey)?
  #else
  private typealias SigningKey = SecureEnclave.P256.Signing.PrivateKey
  #endif

  let origin: String
  private let key: SigningKey
  private enum State { case fresh, offered, approved }
  private var state = State.fresh
  private static var generation = UUID()
  private let generationAtCreation = PairingKey.generation
  var approved: Bool { state == .approved && generationAtCreation == Self.generation }

  // Require the precise ASCII origin that the Mac includes in its challenge.
  // Reject URL normalization, credentials, paths, query and fragment here.
  static func validOrigin(_ origin: String) -> Bool {
    let prefix = "https://", suffix = ".ts.net:9443"
    guard origin.hasPrefix(prefix), origin.hasSuffix(suffix),
      origin.utf8.count <= prefix.count + 127 + suffix.count else { return false }
    let host = origin.dropFirst(prefix.count).dropLast(suffix.count)
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    return labels.count == 2 && labels.allSatisfy { label in
      (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
        && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
  }

  init(origin: String) throws {
    guard Self.validOrigin(origin) else { throw Failure.invalid }
    self.origin = origin
    #if targetEnvironment(simulator)
    key = SigningKey()
    #else
    guard SecureEnclave.isAvailable,
      let control = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .privateKeyUsage, nil)
    else { throw Failure.unavailable }
    key = try SigningKey(compactRepresentable: false, accessControl: control)
    #endif
  }

  private init(origin: String, restored: SigningKey) throws {
    guard Self.validOrigin(origin) else { throw Failure.invalid }
    self.origin = origin
    key = restored
    state = .approved
  }

  private static func encode(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  private func proof(_ action: String, _ challenge: String) throws -> String {
    guard generationAtCreation == Self.generation, challenge.utf8.count == 43 else { throw Failure.invalid }
    let padded = challenge.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/") + "="
    guard let data = Data(base64Encoded: padded), data.count == 32, Self.encode(data) == challenge
    else { throw Failure.invalid }
    let message = Data("Pocketdive/1\n\(origin)\n\(action)\n\(challenge)".utf8)
    return Self.encode(try key.signature(for: message).rawRepresentation)
  }

  func enroll(invitation: String) throws -> String {
    guard state == .fresh else { throw Failure.invalid }
    let signature = try proof("auth", invitation)
    state = .offered
    return "auth \(invitation) \(Self.encode(key.publicKey.x963Representation)) \(signature)"
  }

  // Call only on the Mac's authenticated approval, never just on scanning.
  func approve() throws {
    if approved { return }
    guard generationAtCreation == Self.generation, state == .offered, try Self.restore() == nil
    else { throw Failure.invalid }
    #if targetEnvironment(simulator)
    Self.simulated = (origin, key)
    #else
    try save()
    #endif
    state = .approved
  }

  // The host issues fresh 15-second tickets, consumes them once, and checks
  // their action. Recheck the live slot so stale web views cannot reuse a key.
  func sign(action: String, ticket: String) throws -> String {
    guard approved, action == "resume" || action == "close",
      let current = try Self.restore(), current.origin == origin,
      current.key.publicKey.x963Representation == key.publicKey.x963Representation
    else { throw Failure.invalid }
    return try proof(action, ticket)
  }

  static func restore() throws -> PairingKey? {
    #if targetEnvironment(simulator)
    guard let saved = simulated else { return nil }
    return try PairingKey(origin: saved.origin, restored: saved.key)
    #else
    var request = slot
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else { throw Failure.unavailable }

    // Keychain entries can outlive an uninstall. Only accept this install's
    // unbacked marker. A transient protected-data error must not erase a key.
    let marker: Data?
    do { marker = try Data(contentsOf: markerURL()) }
    catch CocoaError.fileReadNoSuchFile { marker = nil }
    guard marker == Data(SHA256.hash(data: data)) else {
      try removeSlot()
      return nil
    }
    let saved = try JSONDecoder().decode(Record.self, from: data)
    return try PairingKey(origin: saved.origin, restored: SigningKey(dataRepresentation: saved.wrapped))
    #endif
  }

  static func forget() throws {
    generation = UUID()
    #if targetEnvironment(simulator)
    simulated = nil
    #else
    // Try both erasures even if protected storage becomes unavailable.
    var failed = false
    do { try FileManager.default.removeItem(at: markerURL()) }
    catch CocoaError.fileNoSuchFile {}
    catch { failed = true }
    try removeSlot()
    if failed { throw Failure.unavailable }
    #endif
  }

  #if !targetEnvironment(simulator)
  private struct Record: Codable {
    let origin: String
    let wrapped: Data  // Opaque Secure Enclave representation, device bound.
  }
  private static var slot: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "Pocketdive.Tailscale.v1",
      kSecAttrAccount as String: "active",
      kSecAttrSynchronizable as String: false,
    ]
  }

  private static func markerURL() throws -> URL {
    try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: true).appendingPathComponent("pairing.marker")
  }

  private func save() throws {
    let data = try JSONEncoder().encode(Record(origin: origin, wrapped: key.dataRepresentation))
    var url = try Self.markerURL()
    try Data(SHA256.hash(data: data)).write(to: url, options: [.atomic, .completeFileProtection])
    var properties = URLResourceValues()
    properties.isExcludedFromBackup = true
    try url.setResourceValues(properties)

    var entry = Self.slot
    entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    entry[kSecValueData as String] = data
    guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else {
      try? FileManager.default.removeItem(at: url)
      throw Failure.unavailable
    }
  }

  private static func removeSlot() throws {
    let status = SecItemDelete(slot as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
  }
  #endif
}
