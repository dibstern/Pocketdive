// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Darwin
import Foundation

// The caller owns an empty private staging directory containing the downloaded
// ZIP. Nothing in the archive may run while preparing or validating an update.
enum UpdateStage {
  private enum Failure: String, LocalizedError {
    case archive = "The update archive is incomplete or has an unexpected layout."
    case checksum = "The download does not match this release."
    case gh = "Install GitHub CLI with Homebrew and sign in to verify updates."
    case proof = "GitHub could not verify this build. Check your GitHub CLI sign-in."
    case version = "The download is not a newer build of the selected release."
    case signature = "The app or helper has an unexpected signature."
    case identity = "The original Apple Development signing identity is unavailable."
    case timedOut = "Update verification timed out."
    case stage = "The update could not be staged."
    var errorDescription: String? { rawValue + " You can review the release on GitHub." }
  }

  private static let gh = "/opt/homebrew/bin/gh"
  private static let codesign = "/usr/bin/codesign"
  private static let appID = "local.pocketdive.mac"
  private static let helperPath = "Contents/Helpers/pocketdive-host"
  private static let files = FileManager.default

  // No shell, inherited GitHub token, alternate GitHub host, inherited loader
  // settings or interactive stdin. Never echo command output to logs or UI.
  @discardableResult
  private static func run(_ tool: String, _ args: [String], _ error: Failure,
                          seconds: Int = 20) throws -> String {
    let log = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: log, options: .withoutOverwriting)
    defer { try? files.removeItem(at: log) }
    let sink = try FileHandle(forWritingTo: log)
    defer { try? sink.close() }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: tool)
    task.arguments = args
    task.currentDirectoryURL = URL(fileURLWithPath: "/")
    task.environment = [
      "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C",
      "GH_HOST": "github.com", "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
      "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat",
    ]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = sink
    task.standardError = sink
    let done = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in done.signal() }
    do { try task.run() } catch { throw Failure.stage }
    guard done.wait(timeout: .now() + .seconds(seconds)) == .success else {
      if task.isRunning { kill(task.processIdentifier, SIGKILL) }
      throw Failure.timedOut
    }
    guard task.terminationReason == .exit, task.terminationStatus == 0,
          try sink.offset() < 256 * 1024 else { throw error }
    return try String(contentsOf: log, encoding: .utf8)
  }

  private static let root = "Pocketdive.app/"
  private static let required = Set([
    "", "Contents/", "Contents/Info.plist", "Contents/_CodeSignature/", "Contents/_CodeSignature/CodeResources",
    "Contents/Helpers/", helperPath, "Contents/MacOS/", "Contents/MacOS/Pocketdive",
    "Contents/Resources/", "Contents/Resources/Phone/", "Contents/Resources/Phone/assets/",
  ] + ["Pocketdive.icns", "PocketdiveLicense.txt", "ThirdParty.txt", "MicrophoneLicense.txt", "sky.webp"]
    .map { "Contents/Resources/" + $0 }
    + ["index.html", "home.html", "manifest.webmanifest", "apple-touch-icon.png", "mark.svg",
       "voice-worklet.js", "sky.webp", "license.txt", "third-party.txt"].map { "Contents/Resources/Phone/" + $0 })

  private static func mode(_ path: String) -> String {
    if path.isEmpty || path.hasSuffix("/") { return "drwxr-xr-x" }
    return [helperPath, "Contents/MacOS/Pocketdive"].contains(path) ? "-rwxr-xr-x" : "-rw-r--r--"
  }

  // Info-ZIP long format with numeric time, header and totals disabled.
  // Only the two binaries are executable. No aliases, links or extra files.
  static func preflight(_ archive: URL) throws -> Set<String> {
    try validateListing(run("/usr/bin/zipinfo", ["-lT-h-t", archive.path], .archive))
  }

  static func validateListing(_ listing: String) throws -> Set<String> {
    var entries = Set<String>(), assets = Set<String>(), size = 0
    for line in listing.split(separator: "\n") {
      let fields = line.split(separator: " ")
      guard fields.count == 9, fields[2] == "unx", let bytes = Int(fields[3]),
        (0...64 * 1024 * 1024).contains(bytes), fields[8].hasPrefix(root),
        entries.count < 96 else { throw Failure.archive }
      let path = String(fields[8].dropFirst(root.count))
      guard fields[0] == mode(path), entries.insert(path).inserted,
            (bytes == 0) == (path.isEmpty || path.hasSuffix("/")) else { throw Failure.archive }
      size += bytes
      guard size <= 128 * 1024 * 1024 else { throw Failure.archive }
      if !required.contains(path) {
        guard path.range(of: #"^Contents/Resources/Phone/assets/[A-Za-z0-9_-]{1,180}\.(js|css|woff2)\z"#,
                         options: .regularExpression) != nil else { throw Failure.archive }
        assets.insert(String(path.split(separator: ".").last!))
      }
    }
    guard entries.isSuperset(of: required), assets == ["js", "css", "woff2"],
          Set(entries.map { $0.lowercased() }).count == entries.count else { throw Failure.archive }
    return entries
  }

  static func selfTest() -> Bool {
    let names = Array(required) + ["js", "css", "woff2"].map { "Contents/Resources/Phone/assets/test." + $0 }
    let listing = names.map {
      "\(mode($0)) 2.1 unx \(mode($0).first == "d" ? 0 : 1) bx 0 stor 20260101.000000 \(root)\($0)"
    }.joined(separator: "\n")
    guard (try? validateListing(listing)) == Set(names) else { return false }
    guard [
      listing + "\n" + listing,
      listing.replacingOccurrences(of: "test.js", with: "../test.js"),
      listing.replacingOccurrences(of: "-rw-r--r--", with: "lrwxrwxrwx"),
      listing.replacingOccurrences(of: "unx 1 ", with: "unx 999999999 "),
    ].allSatisfy({ (try? validateListing($0)) == nil }) else { return false }
    // The CI self-test runs inside the independently extracted ZIP. Only
    // inspect that copy here. This path can never install or sign anything.
    guard let path = ProcessInfo.processInfo.environment["POCKETDIVE_TEST_ARCHIVE"] else { return true }
    let app = Bundle.main.bundleURL
    let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do {
      try files.createDirectory(at: dir, withIntermediateDirectories: false,
                                attributes: [.posixPermissions: 0o700])
      defer { try? files.removeItem(at: dir) }
      try checkFiles(app, preflight(URL(fileURLWithPath: path)))
      guard try identity(app, appID, dir) == nil,
            try identity(app.appendingPathComponent(helperPath), appID + ".helper", dir) == nil
      else { return false }
      return true
    } catch { return false }
  }

  private static func checkFiles(_ app: URL, _ expected: Set<String>) throws {
    var remaining = expected
    func check(_ path: String) throws {
      let url = path.isEmpty ? app : app.appendingPathComponent(path)
      let info = try files.attributesOfItem(atPath: url.path)
      switch info[.type] as? FileAttributeType {
      case .typeDirectory:
        guard remaining.remove(path.isEmpty ? "" : path + "/") != nil else { throw Failure.archive }
        for name in try files.contentsOfDirectory(atPath: url.path) {
          try check(path.isEmpty ? name : path + "/" + name)
        }
      case .typeRegular:
        guard remaining.remove(path) != nil, info[.referenceCount] as? Int == 1 else { throw Failure.archive }
      default: throw Failure.archive
      }
    }
    try check("")
    guard remaining.isEmpty else { throw Failure.archive }
  }

  private static func build(_ app: URL, tag: String? = nil) throws -> Int {
    let bytes = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    guard let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
          info["CFBundleIdentifier"] as? String == appID, info["CFBundleExecutable"] as? String == "Pocketdive",
          tag == nil || info["PocketdiveRelease"] as? String == tag,
          let raw = info["CFBundleVersion"] as? String, let version = Int(raw), version > 0
    else { throw Failure.version }
    return version
  }

  private struct Identity: Equatable {
    let leaf: Data
    let requirement: String
  }

  private static func identity(_ url: URL, _ id: String, _ directory: URL) throws -> Identity? {
    try run(codesign, ["--verify", "--deep", "--strict", url.path], .signature)
    let lines = try run(codesign, ["--display", "-vv", "-r-", url.path], .signature)
      .components(separatedBy: "\n")
    guard lines.contains("Identifier=" + id) else { throw Failure.signature }
    if lines.contains("Signature=adhoc") { return nil }
    let apple = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
    guard lines.contains(where: { $0.hasPrefix("Authority=Apple Development: ") }),
          let dr = lines.first(where: { $0.hasPrefix("designated => ") }) else { throw Failure.identity }
    try run(codesign, ["--verify", "--strict", "-R", apple, url.path], .identity)
    let prefix = directory.appendingPathComponent(UUID().uuidString).path
    try run(codesign, ["--display", "--extract-certificates=" + prefix, url.path], .identity)
    return Identity(leaf: try Data(contentsOf: URL(fileURLWithPath: prefix + "0")), requirement: dr)
  }

  // Offered only after an explicit request. Keep names and fingerprints local.
  struct Certificate {
    let name, fingerprint: String
  }
  static func developmentCertificates() throws -> [Certificate] {
    let list = try run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], .identity)
    return list.components(separatedBy: "\n").compactMap { line -> Certificate? in
      let fields = line.split(separator: "\"")
      guard fields.count >= 2, fields[1].hasPrefix("Apple Development: "),
        let key = fields[0].split(separator: " ").last, key.count == 40,
        key.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
      return Certificate(name: String(fields[1]), fingerprint: String(key).uppercased())
    }
  }
  // security and codesign select identities by certificate fingerprint.
  private static func fingerprint(_ id: Identity) -> String {
    Insecure.SHA1.hash(data: id.leaf).map { String(format: "%02X", $0) }.joined()
  }
  private static func verifySignatures(current: URL, app: URL, directory: URL, firstSigner: Certificate?) throws {
    let helper = app.appendingPathComponent(helperPath)
    let helperID = appID + ".helper"
    guard try identity(app, appID, directory) == nil, try identity(helper, helperID, directory) == nil
    else { throw Failure.signature }
    let old = try identity(current, appID, directory)
    let oldHelper = try identity(current.appendingPathComponent(helperPath), helperID, directory)
    guard old?.leaf == oldHelper?.leaf else { throw Failure.identity }
    let selector: String
    if let old {
      guard firstSigner == nil else { throw Failure.identity }
      selector = fingerprint(old)
    } else if let firstSigner {
      selector = firstSigner.fingerprint
    } else { return }
    guard try developmentCertificates().contains(where: { $0.fingerprint == selector }) else {
      throw Failure.identity
    }
    let args = ["--force", "--sign", selector, "--timestamp", "--options", "runtime"]
    try run(codesign, args + ["--identifier", helperID, helper.path], .identity, seconds: 60)
    try run(codesign, args + [app.path], .identity, seconds: 60)
    guard let signed = try identity(app, appID, directory),
      let signedHelper = try identity(helper, helperID, directory),
      signed.leaf == signedHelper.leaf, fingerprint(signed) == selector,
      old == nil || (old == signed && oldHelper == signedHelper) else { throw Failure.identity }
  }

  static func prepare(archive: URL, commit: String, checksum: String, tag: String, current: URL, firstSigner: Certificate?) throws -> URL {
    let directory = archive.deletingLastPathComponent()
    let app = directory.appendingPathComponent("Pocketdive.app")
    guard commit.range(of: #"^[0-9a-f]{40}\z"#, options: .regularExpression) != nil,
          tag.range(of: #"^tailscale-v[0-9]+\.[0-9]+\.[0-9]+-[1-9][0-9]*\z"#, options: .regularExpression) != nil,
          !files.fileExists(atPath: app.path) else { throw Failure.version }
    let file = try archive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard file.isRegularFile == true, file.isSymbolicLink == false, let size = file.fileSize,
          (1...64 * 1024 * 1024).contains(size) else { throw Failure.archive }
    let data = try Data(contentsOf: archive)
    guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == checksum
    else { throw Failure.checksum }
    guard files.isExecutableFile(atPath: gh) else { throw Failure.gh }
    try run(gh, ["attestation", "verify", archive.path, "--repo", "dibstern/Pocketdive",
                 "--signer-workflow", "dibstern/Pocketdive/.github/workflows/tailscale-mac.yml",
                 "--source-ref", "refs/heads/tailscale-private", "--source-digest", commit,
                 "--deny-self-hosted-runners"], .proof, seconds: 60)
    let entries = try preflight(archive)
    try run("/usr/bin/ditto", ["-x", "-k", "--norsrc", archive.path, directory.path], .archive)
    try checkFiles(app, entries)
    let candidate = try build(app, tag: tag)
    let running = try build(current)
    // Initial local signing may re-install only this exact release. Normal
    // updates must always advance both release number and bundle version.
    if firstSigner != nil {
      guard tag == MacRelease.installed && candidate == running else { throw Failure.version }
    } else if candidate <= running { throw Failure.version }
    try verifySignatures(current: current, app: app, directory: directory, firstSigner: firstSigner)
    return app
  }
}
