// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ApplicationServices
import CoreImage
import SwiftUI

func makeCode(_ invitation: String) -> NSImage? {
  guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
  f.setValue(Data(invitation.utf8), forKey: "inputMessage")
  f.setValue("M", forKey: "inputCorrectionLevel")
  guard let raw = f.outputImage else { return nil }
  let img = raw.transformed(by: .init(scaleX: 8, y: 8))
  guard let cg = CIContext().createCGImage(img, from: img.extent) else { return nil }
  return NSImage(cgImage: cg, size: img.extent.size)
}
@MainActor final class Model: ObservableObject {
  @Published var checkingUpdate = false
  @Published var installingUpdate = false
  @Published var availableUpdate: MacRelease?
  @Published var updateMessage = ""
  @Published var browser = false
  @Published var pocket = false
  @Published var pairing = false
  @Published var verifyingPhone = false
  @Published var phoneDigits = ""
  @Published var homeScreen = false
  @Published private(set) var homeCode: String?
  private var submitted = false
  private var awaitingDismissal = false
  @Published var recovering = false
  private var activeSession: NSObjectProtocol?
  @Published var screenOK = false
  @Published var accessOK = false
  private var permissionWait: Task<Void, Never>?
  @Published var skydiveOK = false
  @Published var cameraOn = false
  @Published var ended = false
  // Only the selected display is ever passed to the helper. A voice grant
  // permits the phone to unmute, but never starts capture by itself.
  struct Display: Identifiable {
    let id: CGDirectDisplayID
    let name: String
  }
  @Published var displays: [Display] = []
  @Published var selectedDisplay: CGDirectDisplayID = 0
  @Published var allowCamera = false
  @Published var allowVoice = true
  @Published var autoListen = true
  @Published private(set) var config: TailscaleConfig?
  @Published var selectedDeviceID = ""
  @Published private(set) var discoveryError = ""
  @Published private var discovery: Task<Void, Never>?

  var discovering: Bool { discovery != nil }
  var selectedDevice: TailscaleConfig.Device? {
    config?.devices.first(where: { $0.id == selectedDeviceID })
  }

  func refreshDevices() {
    guard !testMode, popoverOpen, child == nil, !pocket, !connected, !discovering else { return }
    discoveryError = ""
    discovery = Task { @MainActor [weak self] in
      let result = await TailscaleConfig.discover()
      // A dismissed popover or a later request cannot inherit a stale result.
      guard !Task.isCancelled, let self else { return }
      self.discovery = nil
      switch result {
      case .found(let devices): self.updateDevices(devices)
      case .failed(let message):
        self.updateDevices(nil)
        self.discoveryError = message
      }
    }
  }

  func updateDevices(_ next: TailscaleConfig?) {
    // Only retain an explicit choice on refresh of the same inventory.
    // A matching display name alone never selects a replacement device.
    let match = next?.devices.first(where: { $0.id == selectedDeviceID })
    if next?.host != config?.host || match == nil || match?.name != selectedDevice?.name {
      selectedDeviceID = ""
    }
    config = next
  }

  var displayName: String {
    displays.first(where: { $0.id == selectedDisplay })?.name ?? "Display unavailable"
  }

  func refreshDisplays() {
    let primary = CGMainDisplayID()
    displays = NSScreen.screens.enumerated().compactMap { index, screen in
      guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
        id != 0 else { return nil }
      let label = "\(index + 1). \(screen.localizedName)" + (id == primary ? " (main)" : "")
      return Display(id: id, name: label)
    }
    selectedDisplay = primary
  }

  private func resetAccess() {
    homeScreen = false
    homeCode = nil
    allowVoice = true
    autoListen = true
    allowCamera = false
    selectedDisplay = CGMainDisplayID()
    discovery?.cancel()
    discovery = nil
    discoveryError = ""
    selectedDeviceID = ""
    if !popoverOpen { config = nil }
  }

  var sessionArguments: [String]? {
    guard readyForQR, !discovering, let config, let device = selectedDevice,
      selectedDisplay != 0, displays.contains(where: { $0.id == selectedDisplay }) else {
      return nil
    }
    var args = ["-panel", "-tailscale", "-phone-id", device.id, "-expected-host", config.host,
                "-displays", String(selectedDisplay)]
    if homeScreen { args.append("-home-screen") }
    if allowCamera { args.append("-allow-camera") }
    if allowVoice {
      args.append("-allow-voice")
      if autoListen { args.append("-sync-voice") }
    }
    return args
  }

  let preview = PhoneCamera()
  var popoverOpen = false
  @Published var menuHeight: CGFloat = 650
  var closePopover: (() -> Void)?
  var readyForQR: Bool { screenOK && (!allowVoice || (driver && (!autoListen || (skydiveOK && accessOK)))) }
  var needsRestart: Bool { !driver && MicrophoneSetup.installed }
  @Published var installingMic = false
  @Published var installFailed = false
  var showSetup: (() -> Void)?
  @Published var running = false
  @Published var connected = false
  let listening = Listening()
  private var stopRequest: String?
  @Published var voice = false
  @Published var level = 0
  @Published var delay = ""
  @Published var notice = ""
  @Published var driver = Inputs.cable != nil
  @Published var qr: NSImage?
  var status: String {
    if recovering { return "Waiting for paired phone" }
    if connected { return voice ? "Sharing display · microphone live" : "Sharing display" }
    return pocket ? "Pairing over Tailscale" : "Off"
  }
  @Published private(set) var stopping: Process?
  var child: Process?
  var input: Pipe?
  var updateIcon: (() -> Void)?
  var testMode = false
  var webReady = false
  func refresh() {
    screenOK = CGPreflightScreenCaptureAccess()
    accessOK = AXIsProcessTrusted()
    skydiveOK = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive").isEmpty

    driver = Inputs.cable != nil
    if notice.hasPrefix("Allow Screen Recording")
      && CGPreflightScreenCaptureAccess()
    {
      notice = ""
    }
  }
  func openSkydiveSetup() {
    if let chat = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat") {
      NSWorkspace.shared.open(chat)
    } else {
      NSWorkspace.shared.open(URL(string: "https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac")!)
    }
  }
  func opened() {
    popoverOpen = true
    cancelPermissionWait()
    refresh()
    if child == nil {
      ended = false
      refreshDisplays()
      refreshDevices()
      checkForUpdates(automatic: true)
    }
  }
  var canApprove: Bool {
    pocket && popoverOpen && verifyingPhone && !connected && !submitted
      && phoneDigits.utf8.count == 6 && phoneDigits.utf8.allSatisfy { (48...57).contains($0) }
  }
  func approvePhone() {
    guard canApprove, let input else { return }
    let answer = Data("allow \(phoneDigits)\n".utf8)
    phoneDigits = ""
    submitted = true
    verifyingPhone = false
    do { try input.fileHandleForWriting.write(contentsOf: answer) }
    catch { stop() }
  }
  func dismissed() {
    popoverOpen = false
    // Acknowledge actual menu closure, never just the passage of time.
    // Later dismissals of the live controls cannot re-arm the helper.
    if awaitingDismissal {
      awaitingDismissal = false
      guard pocket, connected, let input else { stop(); return }
      do { try input.fileHandleForWriting.write(contentsOf: Data("visible\n".utf8)) }
      catch { stop() }
    } else if !connected {
      if pocket { stop() } else { resetAccess() }
    }
  }
  func startPocket() {
    guard !testMode, !installingUpdate, popoverOpen, !pocket, child == nil, stopping == nil, !connected, !installingMic else { return }
    refresh()
    guard let args = sessionArguments, CGDisplayIsActive(selectedDisplay) != 0 else {
      notice = "Choose a Tailscale device and check your display permissions, then try again."
      return
    }
    cancelPermissionWait()
    notice = ""
    ended = false
    pocket = true
    launch(args)
  }
  func installDriver() {
    // Local consent only. No launch, web URL or remote message calls this action.
    guard !testMode, popoverOpen, !installingMic, child == nil, allowVoice else { return }
    refresh()
    guard !driver, !needsRestart else { return }
    installingMic = true
    installFailed = false
    Task { @MainActor in
      let result = await MicrophoneSetup.install()
      refresh()
      installingMic = false
      installFailed = result == .failed || (result == .installed && !driver && !needsRestart)
      if !popoverOpen && !driver && result != .cancelled { showSetup?() }
    }
  }
  // Legacy listeners are only reachable from the synthetic build test.
  func startVoiceTest(key: String) {
    guard testMode, child == nil else { return }
    browser = true
    launch(["-panel", "-web-voice", "-demo"], key: key)
  }
  private func confirmBrowser(_ code: String) {
    guard testMode, browser, child?.arguments == ["-panel", "-web-voice", "-demo"],
      code.count == 6, code.allSatisfy({ $0.isNumber && $0.isASCII }) else { return }
    do { try input?.fileHandleForWriting.write(contentsOf: Data(("allow " + code + "\n").utf8)) }
    catch { stop() }
  }
  func route() {
    guard !testMode, allowVoice, autoListen else { return }
    if !voice { finishListening(); return }
    stopRequest = nil
    if !Inputs.activate() { notice = "Couldn’t switch to the phone microphone. Check voice setup and try again." }
  }
  func disableVoice() {
    guard pocket, connected, allowVoice else { return }
    do {
      // The parent pipe is the only authority that can change this grant.
      // On a write failure revoke the whole session.
      guard let input else { stop(); return }
      try input.fileHandleForWriting.write(contentsOf: Data("disable-voice\n".utf8))
    } catch { stop(); return }
    pauseVoice()
    allowVoice = false
    updateIcon?()
  }
  private func pauseVoice() {
    stopRequest = nil
    voice = false
    level = 0
    if listening.managed { route() }
  }
  func feedback(_ line: String) {
    guard pocket, connected, !recovering, allowVoice, !testMode, let input else { return }
    try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
  }
  private func finishListening() {
    guard !testMode else { return }
    listening.finish(force: stopRequest != nil) { [weak self] confirmed in
      guard let self, !voice else { return }
      // Do not expose the physical Mac mic to a listener that may still be on.
      if confirmed { Inputs.restore() }
      if let id = stopRequest {
        stopRequest = nil
        feedback((confirmed ? "stopped " : "unknown ") + id)
      }
    }
  }
  func clearSession() {
    if let activeSession { ProcessInfo.processInfo.endActivity(activeSession) }
    activeSession = nil
    recovering = false
    preview.hide()
    cameraOn = false
    pauseVoice()
    delay = ""
    connected = false
    updateIcon?()
  }
  func stop() {
    pairing = false
    verifyingPhone = false
    phoneDigits = ""
    submitted = false
    awaitingDismissal = false
    let graceful = pocket
    pocket = false
    let p = child
    child = nil
    try? input?.fileHandleForWriting.close()
    input = nil
    if let p, p.isRunning {
      if graceful {
        stopping = p
        // Closing the pipe revokes the session. Bound shutdown if the helper stalls.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
          if p.isRunning { p.terminate() }
        }
      } else { p.terminate() }
    }
    qr = nil
    running = false
    browser = false
    webReady = false
    clearSession()
    resetAccess()
  }
  func startNativeTest() {
    guard testMode, child == nil else { return }
    launch(["-panel", "-demo"])
  }
  private func launch(_ arguments: [String], key: String? = nil) {
    let p = Process()
    let pipe = Pipe()
    let control = Pipe()
    p.executableURL = TailscaleConfig.helperURL
    p.arguments = arguments
    p.standardOutput = pipe
    p.standardInput = control
    p.standardError = FileHandle.nullDevice
    // Let the previous helper release the Serve port before showing a new QR.
    p.terminationHandler = { [weak self] task in
      Task { @MainActor in
        if self?.stopping === task { self?.stopping = nil }
      }
    }
    do {
      try p.run()
      child = p
      input = control
      if let key { try control.fileHandleForWriting.write(contentsOf: Data((key + "\n").utf8)) }
      let reader = pipe.fileHandleForReading
      Task.detached { [weak self] in
        var pending = Data()
        while !Task.isCancelled {
          let next = reader.availableData
          if next.isEmpty { break }
          pending.append(next)
          if pending.count > 1024 * 1024 { break }
          while let end = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<end], as: UTF8.self)
            pending.removeSubrange(...end)
            guard let self, await self.take(line, from: p) else { return }
          }
        }
        // Drain status lines before reporting exit, even for startup errors.
        await self?.helperExited(p)
      }
    } catch { stop(); notice = "The host helper couldn’t start. Reinstall Pocketdive." }
  }
  private func helperExited(_ task: Process) {
    guard child === task else { return }
    if pocket {
      if !connected && (submitted || verifyingPhone) {
        notice = "The code didn’t match or pairing expired. Scan a new code to try again."
      } else if !connected && notice.isEmpty {
        notice = "Couldn’t pair. Check Tailscale and try again."
      }
      ended = true
    }
    stop()
  }
  private func take(_ line: String, from process: Process) -> Bool {
    guard child === process else { return false }
    event(line)
    return true
  }
  func event(_ line: String) {
    let parts = line.split(separator: " ", maxSplits: 1)
    guard parts.count == 2 else { return }
    let value = String(parts[1])
    switch parts[0] {
    case "home-code":
      guard pocket, homeScreen, popoverOpen, !connected, !pairing, qr == nil, homeCode == nil,
        selectedDevice != nil, value.utf8.count == 8, value.utf8.allSatisfy({ (48...57).contains($0) })
      else { stop(); return }
      homeCode = value
    case "pocket":
      guard pocket, popoverOpen, !connected, !pairing, qr == nil else { stop(); return }
      // The Home Screen shortcut must contain only the stable app URL.
      // Its separate one-time code must arrive before displaying the QR.
      guard selectedDevice != nil, homeScreen == (homeCode != nil),
        config?.accepts(value, homeScreen: homeScreen) == true, let code = makeCode(value) else {
        stop()
        notice = "The helper returned an invalid pairing link. Check your Tailscale configuration."
        return
      }
      qr = code
    case "verify":
      guard pocket, popoverOpen, pairing, !connected, !submitted, !verifyingPhone, value == "phone"
      else { stop(); return }
      verifyingPhone = true
    case "recovering":
      guard pocket, connected else { return }
      recovering = value == "1"
      if recovering {
        preview.hide()
        cameraOn = false
        pauseVoice()
      }
      updateIcon?()
    case "pairing":
      guard pocket, popoverOpen, !connected, !pairing, qr != nil, value == "1" else { stop(); return }
      pairing = true
      homeCode = nil
      qr = nil
    case "photo":
      guard pocket, connected, !recovering, allowCamera else { return }
      if value == "-" {
        preview.hide()
        cameraOn = false
      } else if let data = Data(base64Encoded: value), data.count <= 360 * 1024 {
        preview.show(data)
        if !cameraOn { cameraOn = true }
      }
    case "web": webReady = browser && value == "ready"
    case "confirm": confirmBrowser(value)
    case "ready":
      guard testMode, !browser else { return }
      qr = makeCode(value)
      running = true
      updateIcon?()
    case "session":
      if value == "-" {
        if pocket { ended = true; stop() } else { clearSession() }
      } else {
        guard pocket || testMode else { stop(); return }
        if pocket {
          guard popoverOpen, submitted, !connected, value == "pocket", let closePopover else { stop(); return }
          connected = true
          qr = nil
          pairing = false
          if !testMode && activeSession == nil {
            activeSession = ProcessInfo.processInfo.beginActivity(
              options: [.idleSystemSleepDisabled], reason: "Pocketdive phone session")
          }
          awaitingDismissal = true
          closePopover()
        } else {
          connected = true
        }
        updateIcon?()
      }
    case "voice":
      guard connected && !recovering && (pocket ? allowVoice : testMode) else { return }
      let turn: String?
      if value == "0" || value == "1" {
        turn = nil
      } else {
        guard pocket, autoListen, value.hasPrefix("1 "),
          let id = UInt32(value.dropFirst(2)), id > 0, value == "1 \(id)" else { return }
        turn = String(id)
      }
      voice = value != "0"
      level = 0
      route()
      if voice && autoListen && !testMode {
        // The helper checks the turn ID before accepting a state change.
        // An old observation cannot stop a new stream after reconnecting.
        listening.start(observeIdle: turn != nil) { [weak self] active in
          guard let self, self.voice else { return }
          if let turn {
            self.feedback((active ? "listening " : "idle ") + turn)
          } else if active {
            self.feedback("listening")
          }
        }
      }
      updateIcon?()
    case "stop-listening":
      guard pocket, connected, !recovering, allowVoice, !testMode, !voice, autoListen,
        let number = UInt32(value), number > 0, String(number) == value else { return }
      stopRequest = value
      finishListening()
    case "peak": level = min(18, Int(18 * sqrt(Double(value).map { $0 / 32768 } ?? 0)))
    case "delay": delay = value + " ms"
    case "error":
      switch value {
      case "tailscale": notice = "Refresh the Tailscale device list and choose your device again. Check HTTPS and make sure port 9443 is free."
      case "pair": notice = "This connection expired or was interrupted. Try a fresh code."
      case "audio": notice = "Voice is unavailable. Finish microphone setup and restart your Mac."
      case "access": notice = "Allow Pocketdive in Accessibility, then retry."
      default: notice = "Allow Pocketdive in Screen Recording, then quit and reopen Pocketdive."
      }
    default: break
    }
  }
  func cancelPermissionWait() {
    permissionWait?.cancel()
    permissionWait = nil
  }
  // The macOS prompts return before the user has chosen. Only re-open a
  // dismissed setup panel if the user is still granting access in Settings.
  func permissions(_ access: Bool, fromSetup: Bool = false) {
    guard !testMode, !access || (allowVoice && autoListen) else { return }
    cancelPermissionWait()
    if fromSetup && (access ? AXIsProcessTrusted() : CGPreflightScreenCaptureAccess()) {
      opened()
      return
    }
    if access {
      let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    } else {
      _ = CGRequestScreenCaptureAccess()
    }
    let key = access ? "Accessibility" : "ScreenCapture"
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_" + key)!)
    guard fromSetup else { return }
    permissionWait = Task { @MainActor [weak self] in
      for _ in 0..<120 {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let self, child == nil, !installingMic else { return }
        guard access ? AXIsProcessTrusted() : CGPreflightScreenCaptureAccess() else { continue }
        if popoverOpen {
          opened()
        } else if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
          showSetup?()
        }
        return
      }
    }
  }
  func checkSetup() {
    guard !testMode, !installingUpdate, popoverOpen, child == nil, !installingMic, permissionWait == nil else { return }
    if allowVoice && autoListen && !skydiveOK {
      if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive").isEmpty { opened() }
    } else if !screenOK {
      if CGPreflightScreenCaptureAccess() { opened() }
    } else if allowVoice && driver && !accessOK && autoListen && AXIsProcessTrusted() { opened() }
  }
}
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  let model = Model(), pop = NSPopover()
  var item: NSStatusItem!
  private weak var menuWindow: NSWindow?
  private var menuAnchor = CGRect.zero
  private var menuArea = CGRect.zero
  private var fitting = false
  func applicationDidFinishLaunching(_ n: Notification) {
    model.testMode = CommandLine.arguments.contains("--self-test")
    if model.testMode {
      do {
        try MacRelease.selfTest()
        print("PASS: update metadata, archive policy and atomic replacement with rollback")
      } catch {
        print("FAIL: Mac update checks")
        exit(1)
      }
      model.startNativeTest()
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let m = self.model
        let ready = m.running && m.qr != nil && m.driver == (Inputs.cable != nil)
        m.event("session 127.0.0.1")
        m.event("delay 23")
        m.event("voice 1")
        m.event("peak 16384")
        let meter = m.connected && m.voice && m.level > 0 && m.delay == "23 ms"
        m.event("session -")
        let brand = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
        let art = Bundle.main.url(forResource: "sky", withExtension: "webp").flatMap { NSImage(contentsOf: $0) }
        let ok = MicrophoneSetup.validBundle && ready && meter && !m.connected && !m.voice && m.level == 0 && m.delay.isEmpty
          && brand == "Pocketdive" && art?.isValid == true
        print("BlackHole detected:", m.driver)
        self.model.stop()
        guard m.testSetup() else { print("FAIL: menu setup"); exit(1) }
        print("PASS: simulated stop confirmation, permission change and menu layout")
        print(ok ? "PASS: helper, pipe, QR, artwork, microphone license and no bundled installer" : "FAIL")
        guard ok else { exit(1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
          print("FAIL: browser voice timeout")
          exit(1)
        }
        Task { @MainActor in
          do {
            try await m.testVoice()
            print("PASS: synthetic browser authentication, voice meter, mute and disconnect")
            exit(0)
          } catch {
            print("FAIL: synthetic browser voice")
            exit(1)
          }
        }
      }
      return
    }
    model.listening.report = { [weak self] text in self?.model.notice = text }
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.target = self
    item.button?.action = #selector(toggle)
    model.updateIcon = { [weak self] in self?.icon() }
    icon()
    pop.delegate = self
    model.closePopover = { [weak self] in self?.pop.performClose(nil) }
    model.showSetup = { [weak self] in
      if let self, !self.pop.isShown { self.toggle() }
    }
    pop.behavior = .transient
    pop.animates = false
    pop.contentViewController = NSHostingController(rootView: Panel(m: model))
    let center = NSWorkspace.shared.notificationCenter
    for event in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
      center.addObserver(self, selector: #selector(stopBrowser), name: event, object: nil)
    }
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(stopBrowser), name: Notification.Name("com.apple.screenIsLocked"), object: nil)

    NotificationCenter.default.addObserver(
      self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    // Opening the app only shows the access choices. Pairing requires a local click.
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.pop.isShown, self.model.child == nil else { return }
      self.toggle()
    }
  }
  @objc func displaysChanged() {
    if model.pocket {
      // A new monitor never expands or changes the active display grant.
      guard CGDisplayIsActive(model.selectedDisplay) == 0 else { return }
      model.stop()
      model.ended = true
      model.notice = "The shared display became unavailable. Choose another display and pair again."
    }
    model.refreshDisplays()
  }
  func popoverDidClose(_ notification: Notification) {
    if let window = menuWindow {
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
      NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: window)
    }
    menuWindow = nil
    model.dismissed()
  }
  func popoverDidShow(_ notification: Notification) {
    guard let window = pop.contentViewController?.view.window else { return }
    menuWindow = window
    // Keep this transient menu under its button and above the floating
    // Skydive launcher. Its transparent window margins do not affect layout.
    window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 4)
    for event in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(fitMenu), name: event, object: window)
    }
    fitMenu()
  }
  @objc private func fitMenu() {
    guard !fitting, let window = menuWindow, !menuArea.isEmpty else { return }
    fitting = true
    defer { fitting = false }
    let target = MenuPlacement.frame(size: window.frame.size, anchor: menuAnchor, visible: menuArea)
    if window.frame != target { window.setFrame(target, display: true) }
  }
  @objc func stopBrowser() {
    model.cancelPermissionWait()
    if model.child != nil { model.stop() }
    pop.performClose(nil)
  }
  func icon() {
    let badge = model.voice ? "mic.fill" : model.connected ? "iphone.gen3" : model.running ? "display" : nil
    item.button?.image = MenuMark.image(status: badge)
    item.button?.title = model.recovering ? " Paired" : model.connected ? (model.voice ? " Mic live" : " Sharing") : ""
    item.button?.toolTip = "Pocketdive · " + model.status
  }
  @objc func toggle() {
    if pop.isShown {
      pop.performClose(nil)
      return
    }
    guard let b = item.button, let window = b.window, let screen = window.screen ?? NSScreen.main else { return }
    menuAnchor = window.convertToScreen(b.convert(b.bounds, to: nil))
    menuArea = screen.visibleFrame
    model.menuHeight = min(650, max(120, menuArea.height - 60))
    model.opened()
    pop.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    pop.contentViewController?.view.window?.makeKey()
  }
  func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !pop.isShown { toggle() }
    return true
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    model.installingUpdate ? .terminateCancel : .terminateNow
  }
  func applicationWillTerminate(_ n: Notification) { model.stop() }
}
@main struct Main {
  @MainActor static func main() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }
}
