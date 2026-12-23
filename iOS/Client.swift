// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import SwiftUI
import VisionKit
import WebKit

struct Invitation {
  let origin: String
  let nonce: String

  @MainActor init?(_ text: String) {
    guard text.utf8.count < 256 else { return nil }
    let parts = text.components(separatedBy: "/#tail=")
    guard parts.count == 2, PairingKey.validOrigin(parts[0]), parts[1].utf8.count == 43,
      parts[1].utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
        || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
    origin = parts[0]
    nonce = parts[1]
  }
}

// Each time the viewer opens it gets a new, short-lived bridge. A callback
// from a discarded web view cannot sign for, or forget, a later pairing.
@MainActor final class Connection: Identifiable {
  let id = UUID()
  let key: PairingKey
  private var invitation: String?
  private var started = false
  private(set) var live = false
  private(set) var active = true
  weak var view: WKWebView?

  init(key: PairingKey, invitation: String? = nil) {
    self.key = key
    self.invitation = invitation
  }
  func begin() throws -> String {
    guard active, !started else { throw PairingKey.Failure.invalid }
    started = true
    if key.approved { return "resume" }
    guard let nonce = invitation else { throw PairingKey.Failure.invalid }
    invitation = nil
    return try key.enroll(invitation: nonce)
  }
  func approve() throws {
    guard active, started else { throw PairingKey.Failure.invalid }
    try key.approve()
    live = true
  }
  func stop() {
    guard active else { return }
    active = false
    live = false
    invitation = nil
    if let view {
      view.isHidden = true
      view.configuration.userContentController.removeScriptMessageHandler(forName: "pocketdive", contentWorld: .page)
      view.evaluateJavaScript("window.dispatchEvent(new Event('pocketdive-suspend'))", completionHandler: nil)
      view.setCameraCaptureState(.none, completionHandler: nil)
      view.setMicrophoneCaptureState(.none, completionHandler: nil)
      view.stopLoading()
      view.uiDelegate = nil
      view.navigationDelegate = nil
      view.loadHTMLString("", baseURL: nil)
    }
    view = nil
  }
}

@MainActor final class PhoneModel: ObservableObject {
  @Published private(set) var session: Connection?
  @Published var candidate: Invitation?
  @Published var scanning = false
  @Published var notice = ""
  @Published private(set) var paired = false
  @Published private(set) var locked = false
  private var autoOpen = true

  func activate() {
    guard autoOpen, session == nil else { return }
    autoOpen = false
    reconnect()
  }
  func reconnect() {
    guard session == nil else { return }
    do {
      let key = try PairingKey.restore()
      locked = false
      paired = key != nil
      if let key {
        notice = ""
        session = Connection(key: key)
      }
    } catch {
      locked = true
      notice = "Unlock your iPhone and check your passcode settings, then try again."
    }
  }
  func scan() async {
    guard DataScannerViewController.isSupported,
      await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable
    else {
      notice = "Allow camera access in Settings or scan with the Camera app to use Safari."
      return
    }
    guard UIApplication.shared.applicationState == .active else { return }
    notice = ""
    scanning = true
  }
  func receive(_ text: String) {
    guard scanning else { return }
    scanning = false
    candidate = Invitation(text)
    if candidate == nil { notice = "Scan a new Tailscale pairing code in the Pocketdive menu on your Mac." }
  }
  func pair() {
    guard let candidate, session == nil else { return }
    self.candidate = nil
    do {
      guard try PairingKey.restore() == nil else { reconnect(); return }
      let key = try PairingKey(origin: candidate.origin)
      session = Connection(key: key, invitation: candidate.nonce)
    } catch {
      notice = "Pairing requires a device passcode and an unlocked iPhone. Check Settings and try again."
    }
  }
  func disconnect(_ reason: String) {
    paired = session?.key.approved ?? paired
    session?.stop()
    session = nil
    notice = reason
  }
  func background() {
    autoOpen = true
    scanning = false
    candidate = nil
    if session != nil { disconnect("") }
  }
  func forget() {
    disconnect("")
    do {
      try PairingKey.forget()
      paired = false
      locked = false
      notice = "Pairing removed. If your Mac is still waiting, choose End session on the Mac."
    } catch {
      locked = true
      notice = "Couldn’t remove the key. End the session on your Mac and try again after unlocking."
    }
  }
}

@main struct PocketdiveTailscale: App {
  @StateObject private var model = PhoneModel()
  @Environment(\.scenePhase) private var phase
  @State private var confirmForget = false

  var body: some Scene {
    WindowGroup {
      ZStack {
        Color(red: 0.045, green: 0.09, blue: 0.16).ignoresSafeArea()
        if let connection = model.session {
          Viewer(connection: connection, model: model)
            .id(connection.id).ignoresSafeArea().statusBarHidden()
        } else {
          home
        }
        // Hide screen content and pairing data from app-switcher snapshots.
        if phase != .active { Color.black.ignoresSafeArea() }
      }
      .preferredColorScheme(.dark)
      .onChange(of: phase, initial: true) {
        if phase == .background { model.background() }
        if phase == .active { model.activate() }
      }
      .sheet(isPresented: $model.scanning) {
        NavigationStack {
          Scanner(found: model.receive).navigationTitle("Scan your Mac’s QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { model.scanning = false } }
        }
      }
      .confirmationDialog("Forget this Mac on this iPhone?", isPresented: $confirmForget) {
        Button("Forget pairing", role: .destructive) { model.forget() }
      } message: {
        Text("You’ll need to scan again. End the session on your Mac to revoke access there too.")
      }
      #if targetEnvironment(simulator)
      .task {
        guard CommandLine.arguments.contains("--verify-client") else { return }
        do {
          try testPairingKey()
          try testLifecycle()
          let file = URL.documentsDirectory.appendingPathComponent("client-passed")
          try Data("PASS".utf8).write(to: file, options: .atomic)
        } catch { fatalError("Synthetic iPhone checks failed") }
      }
      #endif
    }
  }

  private var home: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        ZStack(alignment: .bottomLeading) {
          if let url = Bundle.main.url(forResource: "sky", withExtension: "webp"),
             let sky = UIImage(contentsOfFile: url.path) {
            Image(uiImage: sky).resizable().scaledToFill()
          }
          LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
          VStack(alignment: .leading, spacing: 6) {
            Text("Pocketdive").font(.largeTitle.bold())
            Label("Private sharing over Tailscale", systemImage: "lock.fill").font(.subheadline)
          }.padding(22)
        }.frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 24))
        if !model.notice.isEmpty { Text(model.notice).foregroundStyle(.secondary) }
        if let invitation = model.candidate {
          Text("Check your Mac’s address").font(.title2.bold())
          Text(verbatim: invitation.origin).font(.body.monospaced()).foregroundStyle(.mint)
          Text("Only continue if this address matches the Mac in front of you.")
          primary("Continue pairing", "checkmark.shield") { model.pair() }
          Button("Cancel") { model.candidate = nil }
        } else if model.paired || model.locked {
          Text("Sharing paused").font(.title2.bold())
          Text("Reconnect with the microphone and camera off. End the session on your Mac to stop all access.")
          primary("Reconnect", "arrow.clockwise") { model.reconnect() }
          Button("Forget pairing", role: .destructive) { confirmForget = true }
        } else {
          Text("Pair your Mac").font(.title2.bold())
          Text("Choose this iPhone in the Mac menu. Select Show pairing code, then scan it here.")
          primary("Scan pairing code", "qrcode.viewfinder") { Task { await model.scan() } }
          Text("Leaving the app disconnects you. Reopen it to reconnect until you end the session.")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }.padding(22).frame(maxWidth: 510)
    }.scrollBounceBehavior(.basedOnSize)
  }
  private func primary(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(name, systemImage: icon).font(.headline).padding(.vertical, 8).frame(maxWidth: .infinity)
    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
  }
}

private struct Scanner: UIViewControllerRepresentable {
  let found: (String) -> Void
  final class Handler: NSObject, DataScannerViewControllerDelegate {
    var send: ((String) -> Void)?
    func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                     allItems: [RecognizedItem]) {
      for item in items {
        guard case .barcode(let code) = item, let text = code.payloadStringValue, let send else { continue }
        self.send = nil
        scanner.stopScanning()
        send(text)
        return
      }
    }
  }
  func makeCoordinator() -> Handler { Handler() }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
      isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    context.coordinator.send = found
    Task { @MainActor in
      do { try scanner.startScanning() } catch { found("") }
    }
    return scanner
  }
  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Handler) {
    coordinator.send = nil
    scanner.stopScanning()
  }
}
