// SPDX-License-Identifier: GPL-3.0-only
#if targetEnvironment(simulator)
import CryptoKit
import Foundation

// Run only from the simulator smoke test, using a process-local software key.
@MainActor func testPairingKey() throws {
  enum Check: Error { case failed }
  let origin = "https://mac.example.ts.net:9443"
  let invalid = [
    "http://mac.example.ts.net:9443", "https://mac.example.ts.net",
    "https://mac.example.ts.net:443", "https://device@mac.example.ts.net:9443",
    "https://mac.example.ts.net.other:9443", "https://mac.example.evil.ts.net:9443",
    "https://-mac.example.ts.net:9443", "https://mac..ts.net:9443",
    "https://mac.e_xample.ts.net:9443", "https://mac.\(String(repeating: "a", count: 64)).ts.net:9443",
    origin + "/", origin + "?query", origin + "#fragment", origin + "\n",
  ]
  for url in invalid {
    guard (try? PairingKey(origin: url)) == nil else { throw Check.failed }
  }
  let invitation = String(repeating: "A", count: 43)
  let ticket = String(repeating: "_", count: 42) + "8"
  try PairingKey.forget()
  defer { try? PairingKey.forget() }
  let key = try PairingKey(origin: origin)
  guard !key.approved, (try? key.approve()) == nil,
    (try? key.enroll(invitation: invitation + "A")) == nil else { throw Check.failed }
  let line = try key.enroll(invitation: invitation)
  let fields = line.components(separatedBy: " ")
  guard fields.count == 4, fields[0] == "auth", fields[1] == invitation, fields[2].count == 87,
    fields[3].count == 86, (try? key.enroll(invitation: invitation)) == nil,
    (try? key.sign(action: "resume", ticket: ticket)) == nil, try PairingKey.restore() == nil
  else { throw Check.failed }

  func decode(_ value: String) throws -> Data {
    let padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
      + String(repeating: "=", count: (4 - value.count % 4) % 4)
    guard let bytes = Data(base64Encoded: padded) else { throw Check.failed }
    return bytes
  }
  let point = try P256.Signing.PublicKey(x963Representation: decode(fields[2]))
  func check(_ raw: String, _ action: String, _ challenge: String) throws {
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(raw))
    let message = "Pocketdive/1\n\(origin)\n\(action)\n\(challenge)"
    guard raw.count == 86, point.isValidSignature(signature, for: Data(message.utf8)),
      !point.isValidSignature(signature, for: Data(message.replacingOccurrences(of: "mac.", with: "other.").utf8)),
      !point.isValidSignature(signature, for: Data(message.replacingOccurrences(of: action, with: "invalid").utf8))
    else { throw Check.failed }
  }
  try check(fields[3], "auth", invitation)
  try key.approve()
  guard let restored = try PairingKey.restore(), restored.approved, restored.origin == origin
  else { throw Check.failed }
  try restored.approve()
  guard (try? restored.sign(action: "auth", ticket: invitation)) == nil,
    (try? restored.sign(action: "resume", ticket: String(repeating: "!", count: 43))) == nil,
    (try? restored.sign(action: "close", ticket: ticket + "\n")) == nil
  else { throw Check.failed }
  try check(restored.sign(action: "resume", ticket: ticket), "resume", ticket)
  let close = String(repeating: "-", count: 42) + "A"
  try check(restored.sign(action: "close", ticket: close), "close", close)
  let replacement = try PairingKey(origin: origin)
  _ = try replacement.enroll(invitation: invitation)
  guard (try? replacement.approve()) == nil else { throw Check.failed }
  try PairingKey.forget()
  guard try PairingKey.restore() == nil, !key.approved, !restored.approved,
    (try? key.sign(action: "resume", ticket: ticket)) == nil, (try? replacement.approve()) == nil
  else { throw Check.failed }
}
#endif
