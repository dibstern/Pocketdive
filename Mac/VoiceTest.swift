// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

// Exercise the legacy local voice bridge, approval pipe, meter and teardown.
// This path runs only with the synthetic host. It cannot select a device or
// invoke Skydive. No invitation, secret or comparison code is printed.
@MainActor
extension Model {
  enum TestError: Error { case unavailable, timeout, unexpected }

  func testVoice() async throws {
    guard testMode, child == nil else { throw TestError.unavailable }
    let key = SymmetricKey(size: .bits256)
    let hex = key.withUnsafeBytes { bytes in bytes.map { String(format: "%02x", $0) }.joined() }
    startVoiceTest(key: hex)
    defer { stop() }
    guard browser, child?.arguments == ["-panel", "-web-voice", "-demo"] else {
      throw TestError.unavailable
    }
    startNativeTest()
    guard browser, !running, qr == nil else { throw TestError.unexpected }
    try await waitFor { self.webReady }
    var request = URLRequest(url: URL(string: "ws://127.0.0.1:49877/voice")!)
    request.setValue("http://127.0.0.1:5173", forHTTPHeaderField: "Origin")
    let ws = URLSession.shared.webSocketTask(with: request)
    ws.resume()
    defer { ws.cancel(with: .normalClosure, reason: nil) }
    let code = String(Int.random(in: 100000...999999))
    func proof(_ role: String) -> String {
      let message = Data(("pocketdive-voice-v1/" + role + "/" + code).utf8)
      return Data(HMAC<SHA256>.authenticationCode(for: message, using: key)).base64EncodedString()
    }
    let auth = try JSONSerialization.data(withJSONObject: ["code": code, "proof": proof("browser")])
    try await ws.send(.string(String(decoding: auth, as: UTF8.self)))
    for stage in ["confirm", "ready"] {
      guard case .string(let text) = try await ws.receive(),
        let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String],
        message["stage"] == stage, message["proof"] == proof("mac")
      else { throw TestError.unexpected }
    }
    let frame = Data(repeating: 64, count: 960)
    try await ws.send(.data(frame))
    try await waitFor { self.connected && self.voice && self.level > 0 }
    try await ws.send(.string("mute"))
    try await waitFor { self.connected && !self.voice && self.level == 0 }
    try await ws.send(.data(frame))
    try await waitFor { self.voice }
    ws.cancel(with: .normalClosure, reason: nil)
    try await waitFor { !self.connected && !self.voice && !self.browser && self.child == nil }
  }

  private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<150 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw TestError.timeout
  }
}
