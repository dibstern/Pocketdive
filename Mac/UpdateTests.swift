// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension MacRelease {
  // No live release, credentials, signing keys or real app replacement.
  static func selfTest() throws {
    let previous = "tailscale-v0.5.3-2"
    let next = "tailscale-v0.5.3-10"
    let sha = String(repeating: "a", count: 40)
    let checksum = String(repeating: "b", count: 64)
    let expected = Self(tag: next, commit: sha, checksum: checksum, size: 123)
    let asset: [String: Any] = [
      "name": file, "size": 123, "state": "uploaded", "digest": "sha256:" + checksum,
      "browser_download_url": "https://github.com/dibstern/Pocketdive/releases/download/\(next)/\(file)"
    ]
    func data(_ fields: [String: Any] = [:]) throws -> Data {
      var feed: [String: Any] = [
        "tag_name": next, "target_commitish": sha, "draft": false, "prerelease": false, "assets": [asset]
      ]
      for (key, value) in fields { feed[key] = value }
      return try JSONSerialization.data(withJSONObject: feed)
    }
    guard try offer(data(), after: previous) == expected, try offer(data(), after: next) == nil,
      try offer(data(), after: "tailscale-v0.5.4-1") == nil,
      try offer(data(), after: next, signingCurrent: true) == expected,
      try offer(data(), after: previous, signingCurrent: true) == nil,
      !assetHost(URL(string: "https://release-assets.githubusercontent.com.example.org/download")),
      !assetHost(URL(string: "http://release-assets.githubusercontent.com/download")),
      assetHost(URL(string: "https://release-assets.githubusercontent.com/download")),
      !installLocation(URL(fileURLWithPath: "/tmp/Pocketdive.app")),
      UpdateStage.selfTest() else { throw Failure.invalid }
    let invalid: [[String: Any]] = [
      ["draft": true], ["prerelease": true], ["tag_name": next + "/other"], ["target_commitish": "main"],
      ["assets": [asset, asset]], ["assets": []], ["assets": [asset.merging(["size": Int.max]) { _, b in b }]],
      ["assets": [asset.merging(["digest": "sha256:123"]) { _, b in b }]],
      ["assets": [asset.merging(["browser_download_url": "https://example.org/update.zip"]) { _, b in b }]],
    ]
    for changes in invalid {
      do { _ = try offer(data(changes), after: previous) }
      catch Failure.invalid { continue }
      throw Failure.invalid
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let old = root.appendingPathComponent("before")
    let new = root.appendingPathComponent("after")
    try fm.createDirectory(at: old, withIntermediateDirectories: false)
    try fm.createDirectory(at: new, withIntermediateDirectories: false)
    try Data("retained".utf8).write(to: old.appendingPathComponent("marker"))
    try exchange(old, new)
    guard try Data(contentsOf: new.appendingPathComponent("marker")) == Data("retained".utf8)
    else { throw Failure.failedSwap }
    try exchange(old, new)
    guard fm.fileExists(atPath: old.appendingPathComponent("marker").path) else { throw Failure.failedSwap }
  }
}
