// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WebKit

// The phone uses the same viewer the Mac serves to Safari. No URL bar,
// custom URL schemes, injected invitation, shared cookies or TLS overrides.
struct Viewer: UIViewRepresentable {
  let connection: Connection
  let model: PhoneModel

  func makeCoordinator() -> Bridge { Bridge(connection, model) }
  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = false
    configuration.allowsAirPlayForMediaPlayback = false
    configuration.userContentController.addScriptMessageHandler(context.coordinator,
      contentWorld: .page, name: "pocketdive")
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.isOpaque = false
    view.allowsLinkPreview = false
    view.scrollView.contentInsetAdjustmentBehavior = .never
    view.navigationDelegate = context.coordinator
    view.uiDelegate = context.coordinator
    connection.view = view
    let target = URL(string: connection.key.origin + "/")!
    view.load(URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15))
    context.coordinator.startTimeout()
    return view
  }
  func updateUIView(_ view: WKWebView, context: Context) {}
  static func dismantleUIView(_ view: WKWebView, coordinator: Bridge) {
    coordinator.connection.stop()
  }

  @MainActor final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    let connection: Connection
    weak var model: PhoneModel?
    private var accepted = false
    private var began = false
    private var navigated = false
    private var current: Bool { connection.active && model?.session === connection }

    init(_ connection: Connection, _ model: PhoneModel) {
      self.connection = connection
      self.model = model
    }
    func startTimeout() {
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(20))
        if let self, !self.began { self.failed() }
      }
    }
    private func failed() {
      guard current else { return }
      model?.disconnect("Couldn’t reach your Mac. Check Tailscale and the Mac session. If it ended, forget this pairing and scan again.")
    }
    private func accepts(_ url: URL?) -> Bool {
      current && url?.absoluteString == connection.key.origin + "/"
    }
    private func trusts(_ frame: WKFrameInfo, _ origin: WKSecurityOrigin) -> Bool {
      accepted && frame.isMainFrame && origin.protocol == "https" && origin.port == 9443
        && "https://\(origin.host):9443" == connection.key.origin
        && accepts(connection.view?.url)
    }
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard !navigated, action.targetFrame?.isMainFrame == true, action.request.httpMethod == "GET",
        accepts(action.request.url) else { decisionHandler(.cancel); return }
      navigated = true
      decisionHandler(.allow)
    }
    func webView(_ view: WKWebView, decidePolicyFor navigation: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
      guard navigation.isForMainFrame, !accepted, let response = navigation.response as? HTTPURLResponse,
        accepts(response.url), response.statusCode == 200, response.mimeType == "text/html",
        response.value(forHTTPHeaderField: "X-Pocketdive-Viewer") == "1"
      else { decisionHandler(.cancel); failed(); return }
      accepted = true
      decisionHandler(.allow)
    }
    func webView(_ view: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
      view.stopLoading()
      failed()
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
      failed()
    }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed() }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { failed() }

    func webView(_ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
      // The host additionally disables unauthorized devices via Permissions-Policy.
      let ok = connection.live && connection.key.approved && trusts(frame, origin)
        && UIApplication.shared.applicationState == .active
      decisionHandler(ok ? .prompt : .deny)
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
      guard message.name == "pocketdive", message.webView === connection.view,
        trusts(message.frameInfo, message.frameInfo.securityOrigin),
        let fields = message.body as? [String: String], let action = fields["action"] else {
        replyHandler(nil, "Unavailable")
        return
      }
      do {
        switch action {
        case "begin" where !began && fields.count == 1:
          let command = try connection.begin()
          began = true
          replyHandler(command, nil)
        case "approved" where began && fields.count == 1:
          try connection.approve()
          replyHandler("ok", nil)
        case "resume" where began && fields.count == 2 && connection.key.approved:
          guard let ticket = fields["ticket"] else { throw PairingKey.Failure.invalid }
          replyHandler(try connection.key.sign(action: "resume", ticket: ticket), nil)
        case "disconnect" where fields.count == 1:
          replyHandler("ok", nil)
          model?.disconnect("Disconnected. No screen, microphone or camera is being shared.")
        case "forget" where fields.count == 1:
          replyHandler("ok", nil)
          model?.forget()
        default:
          replyHandler(nil, "Unavailable")
        }
      } catch {
        replyHandler(nil, "Device key unavailable")
        if current {
          model?.disconnect("Couldn't use the device key. Check your passcode, end the session on your Mac and pair again.")
        }
      }
    }
  }
}

#if targetEnvironment(simulator)
@MainActor func testLifecycle() throws {
  enum Check: Error { case failed }
  let origin = "https://mac.example.ts.net:9443"
  let text = origin + "/#tail=" + String(repeating: "A", count: 43)
  guard Invitation(text) != nil, Invitation(text + "a") == nil,
    Invitation(text.replacingOccurrences(of: "/#", with: "/?")) == nil,
    Invitation(text.replacingOccurrences(of: "9443", with: "443")) == nil
  else { throw Check.failed }
  let model = PhoneModel()
  model.candidate = Invitation(text)
  model.pair()
  guard let session = model.session else { throw Check.failed }
  _ = try session.begin()
  model.background()
  model.activate()
  guard model.session == nil, !session.active, (try? session.approve()) == nil else { throw Check.failed }
  model.candidate = Invitation(text)
  model.pair()
  guard let next = model.session else { throw Check.failed }
  _ = try next.begin()
  try next.approve()
  model.background()
  guard !next.active, !next.live, model.session == nil else { throw Check.failed }
  model.activate()
  guard let resumed = model.session, try resumed.begin() == "resume", !resumed.live else { throw Check.failed }
  try resumed.approve()
  model.disconnect("")
  guard model.session == nil, model.paired else { throw Check.failed }
  model.forget()
  model.background()
  model.activate()
  guard model.session == nil, !model.paired, try PairingKey.restore() == nil else { throw Check.failed }
}
#endif
