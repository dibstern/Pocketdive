// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

private let blue = Color(red: 0.30, green: 0.66, blue: 1)
private let ink = Color(red: 0.05, green: 0.098, blue: 0.17)
private let sky = Bundle.main.url(forResource: "sky", withExtension: "webp").flatMap { NSImage(contentsOf: $0) }

struct PairingCodeField: View {
  @Binding var digits: String
  @FocusState private var focused: Bool
  static let prompt = "6-digit code"
  static let pointSize: CGFloat = 17

  static func clean(_ value: String) -> String {
    String(value.lazy.filter { $0.isASCII && $0.isNumber }.prefix(6))
  }

  var body: some View {
    // The rest of the menu uses small controls. A small native rounded
    // field clips a custom font even when the outside frame grows.
    let face = Font.system(size: Self.pointSize, weight: .medium, design: .monospaced)
    TextField("Pairing code", text: $digits, prompt: Text(Self.prompt).font(face))
      .textFieldStyle(.plain).controlSize(.large).font(face)
      .multilineTextAlignment(.center).lineLimit(1).focused($focused)
      .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44)
      .background {
        RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.08))
          .onTapGesture { focused = true }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 10)
          .stroke(focused ? blue : Color.white.opacity(0.25), lineWidth: focused ? 2 : 1)
          .allowsHitTesting(false)
      }
      .accessibilityLabel("Six-digit pairing code")
      .accessibilityHint("Enter the digits shown on your phone, then choose Connect my phone.")
      .onChange(of: digits) { _, value in
        let cleaned = Self.clean(value)
        if value != cleaned { digits = cleaned }
      }
  }
}

struct Panel: View {
  @ObservedObject var m: Model
  @AppStorage("checkForUpdates") private var checkDaily = false
  @State private var terms = false
  @State private var accessHelp = false

  var body: some View {
    ViewThatFits(in: .vertical) {
      menu.fixedSize(horizontal: false, vertical: true)
      ScrollView { menu }.frame(height: m.menuHeight)
    }.frame(width: 358).frame(maxHeight: m.menuHeight)
      .fixedSize(horizontal: false, vertical: true).background(ink)
      .onDisappear { terms = false; accessHelp = false }
      .task {
        while !Task.isCancelled && !m.testMode {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          if !m.ended && !m.readyForQR { m.checkSetup() }
        }
      }
  }

  private var menu: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .leading) {
        Color.blue
        if let sky { Image(nsImage: sky).resizable().scaledToFill() }
        LinearGradient(colors: [ink.opacity(0.54), .clear], startPoint: .leading, endPoint: .trailing)
        VStack(alignment: .leading, spacing: 4) {
          Text("Pocketdive").font(.system(size: 25, weight: .bold, design: .rounded))
          Text("Private sharing over Tailscale.").font(.callout.weight(.medium))
        }.padding(19)
      }.frame(width: 358, height: 150).clipped()

      VStack(alignment: .leading, spacing: 14) {
        if m.installingUpdate {
          HStack {
            ProgressView().controlSize(.small)
            Text("Checking and installing the update…")
          }
          detail("Pocketdive will reopen automatically. No session will start.")
        } else if m.connected {
          live
        } else if m.ended {
          Text("Session closed").font(.title3.bold())
          action("Review access", "arrow.clockwise") { m.notice = ""; m.opened() }
        } else if m.verifyingPhone {
          verification
        } else if m.pocket {
          pairing
        } else {
          setup
        }
        if !m.notice.isEmpty {
          Text(m.notice).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if m.updateIdle && !m.installingUpdate {
          if let release = m.availableUpdate {
            action("Install \(release.tag.dropFirst(11)) and restart", "arrow.down.circle") { m.installUpdate() }
              .disabled(m.checkingUpdate)
            detail("Requires a signed-in GitHub CLI. macOS may ask for permissions again.")
          }
          if !m.updateMessage.isEmpty { detail(m.updateMessage) }
        }
        Divider()
        HStack {
          if m.updateIdle && !m.installingUpdate {
            Menu {
              Button("Check for updates") { m.checkForUpdates() }.disabled(m.checkingUpdate)
              Toggle("Check GitHub daily when opened", isOn: $checkDaily)
                .onChange(of: checkDaily) { _, enabled in
                  if enabled { m.checkForUpdates() }
                }
              Button("Set up local signing…") { m.chooseSigningIdentity() }.disabled(m.checkingUpdate)
              Button("View releases on GitHub") { NSWorkspace.shared.open(MacRelease.releases) }
            } label: {
              Text(m.checkingUpdate ? "Checking…" : "Updates · " + String(MacRelease.installed.dropFirst(11)))
            }.menuStyle(.borderlessButton).fixedSize()
          } else {
            Text("One phone · No time limit").foregroundStyle(.secondary)
          }
          Spacer()
          Button("Quit Pocketdive") { NSApp.terminate(nil) }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(m.installingUpdate)
        }
      }.padding(19)
    }.frame(width: 358).background(ink).foregroundStyle(.white).preferredColorScheme(.dark)
      .toggleStyle(.switch).controlSize(.small).tint(blue)
  }

  @ViewBuilder private var setup: some View {
    if m.installingMic {
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Setting up your microphone…").font(.headline)
      }
    } else {
      devicePicker
      if m.config?.devices.isEmpty == false { sharingOptions }
    }
  }

  private var devicePicker: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Label("Tailscale device", systemImage: "network").font(.headline)
        Spacer()
        if m.discovering {
          ProgressView().controlSize(.small)
        } else {
          Button { m.refreshDevices() } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
          }.buttonStyle(.plain).foregroundStyle(blue)
        }
      }
      if m.discovering {
        detail("Looking for your devices…")
      } else if let config = m.config {
        if config.devices.isEmpty {
          detail("No eligible devices found. Sign in to Tailscale on your phone with the same account, then refresh.")
        } else {
          Picker("Tailscale device", selection: $m.selectedDeviceID) {
            Text("Choose a device…").tag("")
            ForEach(config.devices) { device in
              Text(verbatim: device.label).tag(device.id)
            }
          }.labelsHidden().frame(maxWidth: .infinity)
          if m.selectedDevice?.online == false {
            detail("This device appears offline. Open Tailscale on it before scanning.")
          }
        }
      } else {
        detail(m.discoveryError.isEmpty ? "Connect Tailscale on this Mac and refresh the device list." : m.discoveryError)
      }
    }
  }

  @ViewBuilder private var sharingOptions: some View {
    if !m.screenOK {
      heading("Show your Mac on your phone", "display")
      detail("Allow Screen Recording, then choose one display to share.")
      action("Allow screen access", "display") { m.permissions(false, fromSetup: true) }
    } else {
      Picker("Display", selection: $m.selectedDisplay) {
        ForEach(m.displays) { display in
          Text(display.name).tag(display.id)
        }
      }
      Picker("Pair using", selection: $m.homeScreen) {
        Text("Browser / iOS").tag(false)
        Text("Home Screen").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
      detail(m.homeScreen
        ? "Add Pocketdive from Safari. Reopen its icon to reconnect without renewing an app signature."
        : "Scan with Camera for a browser tab or use the Pocketdive iPhone app.")
      setting("Allow phone microphone", "Send audio to BlackHole when unmuted. Apps using it can hear you.", $m.allowVoice)
      if m.allowVoice && m.driver {
        setting("Sync Skydive’s mic", "Switch Mac input and control Skydive when you unmute. Spoken commands can operate your Mac.", $m.autoListen)
      }
      setting("Allow phone camera", "Show the phone’s camera on your Mac when you turn it on.", $m.allowCamera)
      if m.readyForQR {
        action(m.stopping == nil ? "Show pairing code" : "Closing previous session…", "qrcode") { m.startPocket() }
          .disabled(m.sessionArguments == nil || m.stopping != nil)
      } else {
        voiceSetup
      }
    }
  }

  @ViewBuilder private var voiceSetup: some View {
    if m.needsRestart {
      heading("Restart to enable voice", "arrow.clockwise")
      detail("Your microphone is installed. Restart your Mac when you’re ready.")
    } else if !m.driver {
      microphoneConsent
    } else if !m.skydiveOK {
      heading("Open Skydive", "waveform")
      detail("Select Skydive in the ChatGPT sidebar on this Mac.")
      action("Open ChatGPT", "arrow.up.right") { m.openSkydiveSetup() }
    } else if !m.accessOK && m.autoListen {
      heading("Talk to Skydive", "waveform")
      detail("Accessibility lets Pocketdive control Skydive’s mic. It grants broad access to your Mac.")
      action("Allow Accessibility", "accessibility") { m.permissions(true, fromSetup: true) }
      Button(accessHelp ? "Hide help" : "Already allowed?") { accessHelp.toggle() }
        .buttonStyle(.plain).foregroundStyle(blue)
      if accessHelp {
        detail("In Accessibility, remove Pocketdive with −. Click + and add this copy again, then turn it on.")
        Button("Show this copy in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
      }
    }
  }

  @ViewBuilder private var microphoneConsent: some View {
    heading("Use your iPhone mic", "mic")
    if let text = MicrophoneSetup.license, MicrophoneSetup.validBundle {
      detail("Pocketdive downloads BlackHole 2ch from Existential Audio. Setup needs admin approval and a Mac restart.")
      Button { terms.toggle() } label: {
        Label(terms ? "Hide license" : "View license", systemImage: terms ? "chevron.up" : "chevron.down")
          .font(.system(size: 13, weight: .medium))
      }.buttonStyle(.plain).foregroundStyle(blue)
      if terms {
        ScrollView {
          Text(text).textSelection(.enabled).font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.frame(height: 150).background(.white.opacity(0.07), in: .rect(cornerRadius: 10))
      }
      if m.installFailed { detail("Couldn’t install the microphone. Try again or continue without voice.") }
      action("Agree & Install", "mic") { m.installDriver() }
    } else {
      detail("The microphone component couldn’t be verified. Get a fresh copy of Pocketdive.")
    }
  }

  private var verification: some View {
    VStack(alignment: .leading, spacing: 12) {
      heading("Check your phone", "lock.iphone")
      if let device = m.selectedDevice {
        detail("Enter the six digits from \(device.name) within one minute. You have one attempt.")
      }
      PairingCodeField(digits: $m.phoneDigits)
      detail("Share \(m.displayName) without a time limit. Phone camera \(m.allowCamera ? "allowed" : "blocked"). Microphone \(m.allowVoice ? "allowed" : "blocked").")
      if m.allowVoice && m.autoListen { detail("Skydive can act on voice commands from this phone.") }
      action("Connect my phone", "checkmark.shield") { m.approvePhone() }
        .disabled(!m.canApprove).opacity(m.canApprove ? 1 : 0.5)
      Button("Decline") { m.stop(); m.ended = true }
        .buttonStyle(.plain).foregroundStyle(blue).frame(maxWidth: .infinity)
    }
  }

  private var pairing: some View {
    VStack(spacing: 11) {
      if let device = m.selectedDevice {
        Text(m.pairing ? "Connecting to \(device.name)…" : "Pair \(device.name)")
          .font(.system(size: 18, weight: .semibold))
      }
      if let qr = m.qr {
        code(qr)
        if let host = m.config?.host { detail("Check the link opens \(host) on port 9443.") }
        if let digits = m.homeCode {
          detail("First time only, scan with Camera and open in Safari. Choose Share → Add to Home Screen.")
          detail("Open the icon and enter this code within two minutes.")
          Text(verbatim: "\(digits.prefix(4)) \(digits.suffix(4))")
            .font(.system(size: 22, weight: .semibold, design: .monospaced))
            .accessibilityLabel("One-time code")
            .accessibilityValue(Text(verbatim: digits.map { String($0) }.joined(separator: " ")))
        } else {
          detail("Scan in the Pocketdive iPhone app or use your phone’s camera to open the browser. The code expires in two minutes. Keep it private.")
        }
      } else {
        ProgressView().frame(height: 74)
        detail(m.pairing ? "Keep this menu open until your screen appears." : "Creating a private connection…")
      }
      Button("Cancel") { m.stop() }.buttonStyle(.plain).foregroundStyle(blue)
    }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
  }

  private var live: some View {
    VStack(alignment: .leading, spacing: 14) {
      heading(m.recovering ? "Waiting for your phone" : "Sharing over Tailscale", "iphone.gen3")
      if let device = m.selectedDevice { detail("Paired device · \(device.name)") }
      if m.recovering {
        detail(m.homeScreen
          ? "Sharing is paused. Open Pocketdive from the Home Screen to reconnect with mic and camera off. End session revokes the pairing."
          : "Sharing is paused. Reopen Pocketdive or return to the same browser tab to reconnect with mic and camera off. End session revokes the pairing.")
      } else {
        detail("Your phone can see \(m.displayName). End the session to revoke access.")
      }
      if m.allowCamera {
        Label(m.cameraOn ? "Phone camera on" : "Phone camera off", systemImage: m.cameraOn ? "video.fill" : "video.slash")
      }
      if m.allowVoice {
        meter
        Button { m.disableVoice() } label: {
          Label("Turn off voice for this session", systemImage: "mic.slash")
        }.buttonStyle(.plain).foregroundStyle(blue)
      } else {
        detail("Voice is disabled. Pair again to allow it.")
      }
      action("End session", "power") {
        m.stop()
        m.ended = true
      }
    }
  }

  private var meter: some View {
    HStack {
      Image(systemName: m.voice ? "mic.fill" : "mic.slash").foregroundStyle(m.voice ? blue : Color.gray)
      Text(m.voice ? "Phone mic live" : "Phone mic off")
      Spacer()
      HStack(spacing: 3) {
        ForEach(0..<18) { i in
          Capsule().fill(i < m.level ? blue : Color.white.opacity(0.18)).frame(
            width: 4, height: CGFloat([6, 10, 15, 12, 18, 9][i % 6]))
        }
      }
    }.padding(12).background(.white.opacity(0.07), in: .rect(cornerRadius: 12))
  }

  private func heading(_ title: String, _ symbol: String) -> some View {
    Label(title, systemImage: symbol).font(.system(size: 17, weight: .semibold))
  }
  private func code(_ qr: NSImage) -> some View {
    let size: CGFloat = m.homeScreen ? 150 : 204
    return Image(nsImage: qr).interpolation(.none).resizable().frame(width: size, height: size)
      .padding(17).background(.white, in: .rect(cornerRadius: 17))
      .accessibilityLabel("Private pairing QR code")
  }
  private func detail(_ text: String) -> some View {
    Text(text).font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.76))
      .fixedSize(horizontal: false, vertical: true)
  }
  private func setting(_ title: String, _ explanation: String, _ value: Binding<Bool>) -> some View {
    HStack(alignment: .top, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 14, weight: .semibold))
        detail(explanation)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Toggle(title, isOn: value).labelsHidden().accessibilityLabel(title).accessibilityHint(explanation)
    }
  }
  func action(_ title: String, _ icon: String, _ perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity)
        .padding(.vertical, 11).background(Color(red: 0.04, green: 0.36, blue: 0.8), in: .capsule)
    }.buttonStyle(.plain)
  }
}
