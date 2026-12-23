// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

// Checks are read-only. Installation is a separate, explicit local action
// and uses only the attested, tested Mac archive from this fork.
struct MacRelease: Equatable {
  static let repository = "dibstern/Pocketdive"
  static let file = "Pocketdive-Tailscale-arm64.zip"
  static let releases = URL(string: "https://github.com/\(repository)/releases")!
  static let endpoint = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
  static let installed = Bundle.main.object(forInfoDictionaryKey: "PocketdiveRelease") as? String ?? ""
  let tag: String
  let commit: String
  let checksum: String
  let size: Int
  var download: URL { Self.releases.appendingPathComponent("download/\(tag)/\(Self.file)") }

  enum Failure: LocalizedError {
    case invalid, location, failedSwap, failedStart, needsRecovery
    var errorDescription: String? {
      switch self {
      case .invalid: return "Couldn’t verify the release from GitHub. Check Releases and try again."
      case .location: return "Move Pocketdive.app to a writable Applications folder, then reopen it."
      case .failedSwap: return "Couldn’t replace the app. Check folder permissions or install from Releases."
      case .failedStart: return "The update couldn’t launch. The previous version has been restored."
      case .needsRecovery: return "The update couldn’t launch. Check the backup in Finder before reinstalling."
      }
    }
  }

  private struct Feed: Decodable {
    struct Asset: Decodable {
      let name, browser_download_url, state: String
      let size: Int
      let digest: String?
    }
    let tag_name, target_commitish: String
    let draft, prerelease: Bool
    let assets: [Asset]
  }

  private static func version(_ tag: String) throws -> [Int] {
    let prefix = "tailscale-v"
    guard tag.hasPrefix(prefix) else { throw Failure.invalid }
    let pair = tag.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
    guard pair.count == 2 else { throw Failure.invalid }
    let fields = pair[0].split(separator: ".", omittingEmptySubsequences: false) + [pair[1]]
    guard fields.count == 4 else { throw Failure.invalid }
    let numbers = try fields.map { part -> Int in
      guard part.count <= 8, let n = Int(part), n >= 0, String(n) == part else { throw Failure.invalid }
      return n
    }
    guard numbers[3] > 0 else { throw Failure.invalid }
    return numbers
  }

  static func offer(_ data: Data, after current: String, signingCurrent: Bool = false) throws -> Self? {
    guard data.count <= 512_000, let feed = try? JSONDecoder().decode(Feed.self, from: data),
      !feed.draft, !feed.prerelease else { throw Failure.invalid }
    let tag = feed.tag_name
    let newer = try version(current).lexicographicallyPrecedes(version(tag))
    guard signingCurrent ? tag == current : newer else { return nil }
    let matches = feed.assets.filter { $0.name == file }
    guard matches.count == 1, let asset = matches.first, asset.state == "uploaded",
      (1...64*1024*1024).contains(asset.size), let digest = asset.digest,
      digest.hasPrefix("sha256:"), digest.count == 71, feed.target_commitish.count == 40,
      (String(digest.dropFirst(7)) + feed.target_commitish).utf8.allSatisfy({
        (48...57).contains($0) || (97...102).contains($0)
      }) else { throw Failure.invalid }
    let result = Self(tag: tag, commit: feed.target_commitish, checksum: String(digest.dropFirst(7)), size: asset.size)
    guard result.download.absoluteString == asset.browser_download_url else { throw Failure.invalid }
    return result
  }

  // The release download uses a short-lived URL at GitHub's asset host.
  // Never follow an arbitrary URL from JSON or send credentials.
  private final class Redirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void) {
      let permitted = response.url?.host == "github.com" && MacRelease.assetHost(request.url)
      completionHandler(permitted ? request : nil)
    }
  }
  static func assetHost(_ url: URL?) -> Bool {
    guard let url else { return false }
    return url.scheme == "https" && url.host == "release-assets.githubusercontent.com"
      && url.port == nil && url.user == nil && url.password == nil
  }
  private static func session() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config, delegate: Redirect(), delegateQueue: nil)
  }
  static func latest(signingCurrent: Bool = false) async throws -> Self? {
    let client = session()
    defer { client.invalidateAndCancel() }
    var request = URLRequest(url: endpoint, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Pocketdive-Tailscale", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await client.data(for: request)
    guard response.url == endpoint, (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalid }
    return try offer(data, after: installed, signingCurrent: signingCurrent)
  }

  static func installLocation(_ app: URL) -> Bool {
    let fm = FileManager.default
    let parent = app.deletingLastPathComponent()
    let roots = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
    return app.lastPathComponent == "Pocketdive.app" && app.resolvingSymlinksInPath().path == app.path
      && roots.contains(where: { $0.path == parent.path }) && fm.isWritableFile(atPath: parent.path)
  }

  func stage(current: URL, folder: URL, firstSigner: UpdateStage.Certificate?) async throws -> URL {
    let client = Self.session()
    defer { client.invalidateAndCancel() }
    let (temp, response) = try await client.download(from: download)
    defer { try? FileManager.default.removeItem(at: temp) }
    guard (response as? HTTPURLResponse)?.statusCode == 200,
      response.url == download || Self.assetHost(response.url),
      try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize == size else { throw Failure.invalid }
    let archive = folder.appendingPathComponent(Self.file)
    try FileManager.default.moveItem(at: temp, to: archive)
    return try await Task.detached {
      try UpdateStage.prepare(archive: archive, commit: commit, checksum: checksum, tag: tag, current: current, firstSigner: firstSigner)
    }.value
  }

  static func exchange(_ a: URL, _ b: URL) throws {
    guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.failedSwap }
  }
}

@MainActor extension Model {
  var updateIdle: Bool {
    !testMode && !running && !pocket && !connected && !installingMic && child == nil && stopping == nil
  }

  func checkForUpdates(automatic: Bool = false) {
    guard updateIdle, !checkingUpdate, !installingUpdate else { return }
    let defaults = UserDefaults.standard
    if automatic {
      guard defaults.bool(forKey: "checkForUpdates"),
        Date().timeIntervalSince1970 - defaults.double(forKey: "lastUpdateCheck") >= 86400 else { return }
    }
    defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
    checkingUpdate = true
    updateMessage = ""
    Task {
      defer { checkingUpdate = false }
      do {
        availableUpdate = try await MacRelease.latest()
        if !automatic && availableUpdate == nil { updateMessage = "You’re up to date." }
      } catch {
        if !automatic { updateMessage = "Couldn’t check GitHub Releases. Try again later." }
      }
    }
  }

  func chooseSigningIdentity() {
    guard updateIdle, !checkingUpdate, !installingUpdate else { return }
    checkingUpdate = true
    updateMessage = ""
    Task {
      defer { checkingUpdate = false }
      do {
        let identities = try await Task.detached { try UpdateStage.developmentCertificates() }.value
        guard updateIdle else { return }
        guard !identities.isEmpty else {
          updateMessage = "In Xcode Settings → Apple Accounts → Manage Certificates, create an Apple Development certificate for your personal team."
          showSetup?()
          return
        }
        let alert = NSAlert()
        alert.messageText = "Sign this copy for your Mac?"
        alert.informativeText = "Pocketdive will download and verify this release again, then sign it and future updates with the selected certificate on this Mac. Your key stays in Keychain. macOS may ask for permissions again. Use your personal team. Requires a signed-in GitHub CLI."
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 370, height: 28))
        for identity in identities {
          picker.addItem(withTitle: identity.name + " · " + String(identity.fingerprint.suffix(8)))
        }
        alert.accessoryView = picker
        alert.addButton(withTitle: "Sign and restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, updateIdle,
          identities.indices.contains(picker.indexOfSelectedItem) else { return }
        let selected = identities[picker.indexOfSelectedItem]
        guard let release = try await MacRelease.latest(signingCurrent: true) else {
          updateMessage = "Install the latest release before setting up local signing."
          showSetup?()
          return
        }
        checkingUpdate = false
        installUpdate(signing: selected, release: release)
      } catch {
        updateMessage = error.localizedDescription
        showSetup?()
      }
    }
  }

  func installUpdate(signing: UpdateStage.Certificate? = nil, release currentRelease: MacRelease? = nil) {
    guard updateIdle, !checkingUpdate, !installingUpdate, let release = currentRelease ?? availableUpdate else { return }
    cancelPermissionWait()
    installingUpdate = true
    updateMessage = ""
    Task {
      let fm = FileManager.default
      let current = Bundle.main.bundleURL
      var cleanup: URL?
      defer {
        if let cleanup { try? fm.removeItem(at: cleanup) }
        installingUpdate = false
      }
      do {
        guard MacRelease.installLocation(current) else { throw MacRelease.Failure.location }
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
          appropriateFor: current, create: true)
        cleanup = folder
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let staged = try await release.stage(current: current, folder: folder, firstSigner: signing)
        guard updateIdle, MacRelease.installLocation(current) else { throw MacRelease.Failure.location }
        try MacRelease.exchange(staged, current)
        // Keep the old bundle in staging as a rollback until Launch Services
        // has opened a distinct process for the new copy.
        do {
          let config = NSWorkspace.OpenConfiguration()
          config.createsNewApplicationInstance = true
          let next = try await NSWorkspace.shared.openApplication(at: current, configuration: config)
          guard next.processIdentifier != getpid(), !next.isTerminated,
            next.bundleIdentifier == Bundle.main.bundleIdentifier else { throw MacRelease.Failure.failedStart }
        } catch {
          do { try MacRelease.exchange(staged, current) }
          catch {
            cleanup = nil
            NSWorkspace.shared.activateFileViewerSelecting([staged])
            throw MacRelease.Failure.needsRecovery
          }
          throw MacRelease.Failure.failedStart
        }
        try? fm.removeItem(at: folder)
        cleanup = nil
        installingUpdate = false
        NSApp.terminate(nil)
      } catch {
        updateMessage = error.localizedDescription
        showSetup?()
      }
    }
  }
}
