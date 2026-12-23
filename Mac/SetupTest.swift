// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

@MainActor extension Model {
  // Exercise the QR gate without asking macOS for a permission or making a room.
  func testSetup() -> Bool {
    guard testMode, child == nil, testStopListening(), testCodeEntry() else { return false }
    let sample = Model()
    sample.testMode = true
    sample.displays = [Display(id: 10, name: "Main"), Display(id: 11, name: "External")]
    sample.selectedDisplay = 10
    sample.driver = false
    guard sample.allowVoice, !sample.allowCamera, sample.autoListen,
      !sample.readyForQR, sample.sessionArguments == nil, sample.child == nil else { return false }
    let host = NSHostingController(rootView: Panel(m: sample))
    let measured = host.sizeThatFits(in: CGSize(width: 358, height: sample.menuHeight))
    guard measured.height < 400, abs(measured.height - host.view.fittingSize.height) < 1 else { return false }
    sample.popoverOpen = true
    sample.refreshDevices()
    guard !sample.discovering, sample.config == nil, sample.child == nil else { return false }
    sample.screenOK = true
    sample.allowVoice = false
    let inventory = """
      {"host":"mac.example.ts.net","devices":[
        {"id":"node1","name":"test-phone","os":"iOS","online":true},
        {"id":"node2","name":"test-tablet","os":"iPadOS","online":false}
      ]}
      """
    guard let config = TailscaleConfig.decode(Data(inventory.utf8)),
      TailscaleConfig.decode(Data(inventory.replacingOccurrences(of: "node2", with: "node1").utf8)) == nil,
      TailscaleConfig.decode(Data(inventory.replacingOccurrences(of: "ts.net", with: "example.org").utf8)) == nil
    else { return false }
    sample.updateDevices(TailscaleConfig(host: config.host, devices: []))
    guard sample.selectedDeviceID.isEmpty, sample.sessionArguments == nil else { return false }
    sample.updateDevices(config)
    guard sample.selectedDeviceID.isEmpty, sample.sessionArguments == nil else { return false }
    sample.selectedDeviceID = "unknown"
    guard sample.sessionArguments == nil else { return false }
    sample.selectedDeviceID = "node2"
    guard sample.selectedDevice?.online == false, sample.selectedDevice?.name == "test-tablet",
      sample.sessionArguments?.contains("node2") == true else { return false }
    sample.updateDevices(TailscaleConfig(host: config.host, devices: [config.devices[0]]))
    guard sample.selectedDeviceID.isEmpty, sample.sessionArguments == nil else { return false }
    sample.selectedDeviceID = "node1"
    let replacement = TailscaleConfig.Device(id: "new-node", name: "test-phone", os: "iOS", online: true)
    sample.updateDevices(TailscaleConfig(host: config.host, devices: [replacement]))
    guard sample.selectedDeviceID.isEmpty, sample.sessionArguments == nil else { return false }
    sample.updateDevices(config)
    sample.selectedDeviceID = "node1"
    sample.updateDevices(TailscaleConfig(host: "other.example.ts.net", devices: config.devices))
    guard sample.selectedDeviceID.isEmpty, sample.sessionArguments == nil else { return false }
    sample.updateDevices(config)
    sample.selectedDeviceID = "node1"
    sample.updateDevices(config)
    let flags = ["-panel", "-tailscale", "-phone-id", "node1", "-expected-host", config.host, "-displays"]
    guard !sample.homeScreen, sample.sessionArguments == flags + ["10"], testHomeScreen(config) else { return false }
    sample.homeScreen = true
    guard sample.sessionArguments == flags + ["10", "-home-screen"] else { return false }
    sample.homeScreen = false
    sample.selectedDisplay = 99
    guard sample.sessionArguments == nil else { return false }
    sample.selectedDisplay = 11
    sample.allowCamera = true
    guard sample.sessionArguments == flags + ["11", "-allow-camera"] else { return false }
    sample.allowVoice = true
    guard !sample.readyForQR else { return false }
    sample.driver = true
    sample.autoListen = false
    guard sample.readyForQR, sample.sessionArguments?.last == "-allow-voice" else { return false }
    sample.autoListen = true
    sample.skydiveOK = true
    guard !sample.readyForQR else { return false }
    sample.accessOK = true
    guard sample.sessionArguments?.last == "-sync-voice", MenuMark.image().isTemplate, MenuMark.image().isValid
    else { return false }
    sample.dismissed()
    guard sample.allowVoice, !sample.allowCamera, sample.autoListen, sample.selectedDeviceID.isEmpty,
      sample.config == nil else { return false }
    sample.pocket = true
    sample.connected = true
    sample.input = Pipe()
    for invalid in ["1 0", "1 03", "1 -1", "1 4294967296", "1 42 extra"] {
      sample.event("voice " + invalid)
      guard !sample.voice else { return false }
    }
    sample.event("voice 1 42")
    guard sample.voice else { return false }
    sample.event("recovering 1")
    guard !sample.voice, sample.recovering, sample.connected else { return false }
    sample.disableVoice()
    guard !sample.allowVoice, sample.connected, let pipe = sample.input,
      pipe.fileHandleForReading.availableData == Data("disable-voice\n".utf8) else { return false }
    sample.event("recovering 0")
    sample.event("voice 1 43")
    guard !sample.recovering, !sample.voice, !sample.allowVoice else { return false }
    sample.event("session -")
    guard !sample.pocket, !sample.connected, sample.allowVoice else { return false }
    sample.popoverOpen = true
    let testKey = String(repeating: "A", count: 43)
    for prefix in [
      "https://example.org/#tail=", "https://other.example.ts.net:9443/#tail=",
      "http://mac.example.ts.net:9443/#tail=", "https://mac.example.ts.net:443/#tail=",
      "https://mac.example.ts.net:9443/?tail=", "https://mac.example.ts.net:9443/#tail=x",
    ] {
      sample.pocket = true
      sample.updateDevices(config)
      sample.selectedDeviceID = "node1"
      sample.event("pocket " + prefix + testKey)
      guard sample.qr == nil, !sample.pocket else { return false }
    }
    sample.pocket = true
    sample.updateDevices(config)
    sample.selectedDeviceID = "node1"
    sample.event("pocket https://mac.example.ts.net:9443/#tail=" + testKey)
    guard sample.qr != nil else { return false }
    sample.event("session pocket")
    guard !sample.connected, !sample.pocket else { return false }
    sample.pocket = true
    sample.event("verify phone")
    guard !sample.verifyingPhone, !sample.pocket else { return false }
    func simulateScan() {
      sample.popoverOpen = true
      sample.pocket = true
      sample.updateDevices(config)
      sample.selectedDeviceID = "node1"
      sample.event("pocket https://mac.example.ts.net:9443/#tail=" + testKey)
      sample.event("pairing 1")
      sample.event("verify phone")
    }
    simulateScan()
    guard sample.qr == nil, sample.verifyingPhone, !sample.canApprove else { return false }
    for invalid in ["1", "00000", "a12345", "1234567", "１２３４５６"] {
      sample.phoneDigits = invalid
      guard !sample.canApprove else { return false }
    }
    sample.phoneDigits = "001234"
    guard sample.canApprove else { return false }
    sample.dismissed()
    guard !sample.canApprove, !sample.verifyingPhone, sample.phoneDigits.isEmpty else { return false }
    simulateScan()
    let approval = Pipe()
    sample.input = approval
    sample.closePopover = { [weak sample] in sample?.dismissed() }
    sample.phoneDigits = "001234"
    sample.approvePhone()
    sample.event("session pocket")
    guard sample.connected, !sample.popoverOpen, sample.selectedDeviceID == "node1" else { return false }
    sample.dismissed()
    sample.stop()
    guard sample.selectedDeviceID.isEmpty, approval.fileHandleForReading.readDataToEndOfFile() == Data("allow 001234\nvisible\n".utf8)
      else { return false }
    let rects = [CGRect(x: 0, y: 0, width: 1512, height: 949),
                 CGRect(x: -1024, y: 40, width: 1024, height: 540),
                 CGRect(x: 80, y: -900, width: 1280, height: 800)]
    for area in rects {
      for x in [area.minX, area.midX + 280, area.maxX] {
        let anchor = CGRect(x: x - 14, y: area.maxY, width: 28, height: 33)
        for height in [310, 440, 580, 700] {
          let result = MenuPlacement.frame(size: CGSize(width: 358, height: height),
                                           anchor: anchor, visible: area)
          guard area.contains(result), result.width == 358 else { return false }
          guard result.maxY == area.maxY - 6 else { return false }
        }
      }
    }
    return true
  }

  private func testHomeScreen(_ config: TailscaleConfig) -> Bool {
    let sample = Model()
    sample.testMode = true
    let url = "https://mac.example.ts.net:9443/app"
    func begin(_ home: Bool = true) {
      sample.popoverOpen = true
      sample.pocket = true
      sample.updateDevices(config)
      sample.selectedDeviceID = "node1"
      sample.homeScreen = home
    }
    for bad in ["1234567", "123456789", "1234567a", "１２３４５６７８"] {
      begin()
      sample.event("home-code " + bad)
      guard !sample.pocket, sample.homeCode == nil else { return false }
    }
    begin(false)
    sample.event("home-code 00123456")
    guard !sample.pocket, sample.homeCode == nil else { return false }
    begin()
    sample.event("pocket " + url)
    guard !sample.pocket, sample.qr == nil else { return false }
    for bad in [url + "/", url + "#tail=test", url + "?code=test",
                "https://other.example.ts.net:9443/app", "http://mac.example.ts.net:9443/app"] {
      begin()
      sample.event("home-code 00123456")
      sample.event("pocket " + bad)
      guard !sample.pocket, sample.homeCode == nil, sample.qr == nil else { return false }
    }
    begin()
    sample.event("home-code 00123456")
    sample.event("pocket " + url)
    guard sample.qr != nil, sample.homeCode == "00123456", !sample.canApprove else { return false }
    sample.event("pairing 1")
    sample.event("verify phone")
    guard sample.qr == nil, sample.homeCode == nil, sample.verifyingPhone else { return false }
    sample.phoneDigits = "00123456"
    guard !sample.canApprove else { return false }
    sample.phoneDigits = "001234"
    guard sample.canApprove else { return false }
    sample.dismissed()
    return !sample.homeScreen && sample.homeCode == nil && sample.phoneDigits.isEmpty
  }

  private func testCodeEntry() -> Bool {
    // Match the panel's 358 points minus 19-point margins on either side.
    // Exercise the same inherited control size in both field states.
    let proposal = CGSize(width: 320, height: 80)
    let font = NSFont.monospacedSystemFont(ofSize: PairingCodeField.pointSize, weight: .medium)
    var emptyHeight: CGFloat?
    for value in ["", "001234"] {
      let view = PairingCodeField(digits: .constant(value)).controlSize(.small)
      let measured = NSHostingController(rootView: view).sizeThatFits(in: proposal)
      let text = value.isEmpty ? PairingCodeField.prompt : value
      let glyphs = (text as NSString).size(withAttributes: [.font: font])
      guard measured.height >= max(44, glyphs.height + 12), measured.width <= proposal.width,
        measured.width >= glyphs.width + 24 else { return false }
      if let emptyHeight, abs(emptyHeight - measured.height) > 1 { return false }
      emptyHeight = measured.height
    }
    return PairingCodeField.clean("001 234") == "001234" && PairingCodeField.clean("１２3-a456789") == "345678"
  }

  // Simulated Accessibility states only. Never press a real mic in a build.
  private func testStopListening() -> Bool {
    var watch = IdleConfirmation()
    for state: Listening.Action? in [.stop, .start, nil, .start, .pending, .start, .start, .start] {
      guard !watch.observe(state) else { return false }
    }
    guard watch.observe(.start) else { return false }
    var live = StopListening(starting: false)
    guard live.check(.stop) == .press else { return false }
    live.pressed(.stop)
    for _ in 0..<8 {
      guard live.check(.stop) == .wait else { return false }
    }
    guard live.check(nil) == .wait else { return false }
    for _ in 0..<3 { guard live.check(.start) == .wait else { return false } }
    guard live.check(.start) == .confirmed else { return false }
    var idle = StopListening(starting: false)
    for _ in 0..<8 { guard idle.check(.start) != .press else { return false } }
    var connecting = StopListening(starting: true)
    for _ in 0..<5 { guard connecting.check(.start) == .wait else { return false } }
    guard connecting.check(.pending) == .press else { return false }
    connecting.pressed(.pending)
    for _ in 0..<3 { guard connecting.check(.pending) == .wait else { return false } }
    guard connecting.check(.stop) == .press else { return false }
    connecting.pressed(.stop)
    for _ in 0..<3 { guard connecting.check(.start) == .wait else { return false } }
    guard connecting.check(.start) == .confirmed else { return false }
    var unavailable = StopListening(starting: false)
    for _ in 0..<34 { guard unavailable.check(nil) == .wait else { return false } }
    return true
  }
}
