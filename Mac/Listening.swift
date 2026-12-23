// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ApplicationServices

@MainActor final class Listening {
  enum Action { case start, stop, pending }
  var work: Task<Void, Never>?
  private(set) var managed = false
  private(set) var stopping = false
  private var listening = false
  var ready: (() -> Void)?
  var report: ((String) -> Void)?
  func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
    return value
  }
  func button() -> (Action, AXUIElement)? {
    guard AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.openai.sky.dive"
      ).first
    else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.25)
    let windows = attr(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
    var nodes = windows.filter { attr($0, kAXTitleAttribute) as? String == "Skydive Launcher" }
    if nodes.isEmpty { nodes = windows }
    var idle: AXUIElement?
    var remaining = 100
    while let el = nodes.popLast(), remaining > 0 {
      remaining -= 1
      if attr(el, kAXRoleAttribute) as? String == kAXButtonRole {
        for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
          switch attr(el, key) as? String {
          case "Speak to Skydive", "Unmute microphone": idle = el
          case "Mute microphone": return (.stop, el)
          case "Cancel voice connection": return (.pending, el)
          default: break
          }
        }
      }
      if let children = attr(el, kAXChildrenAttribute) as? [AXUIElement] {
        nodes.append(contentsOf: children)
      }
    }
    return idle.map { (.start, $0) }
  }
  func press(_ b: AXUIElement) -> Bool {
    AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
  }
  func start() {
    work?.cancel()
    stopping = false
    listening = false
    managed = true
    work = Task { [weak self] in
      guard let self else { return }
      guard AXIsProcessTrusted() else {
        report?("Allow Pocketdive in Accessibility to operate Skydive’s microphone button.")
        return
      }
      for _ in 0..<12 {
        if let cable = Inputs.cable, Inputs.current == cable { break }
        try? await Task.sleep(for: .milliseconds(50))
      }
      guard !Task.isCancelled else { return }
      guard let cable = Inputs.cable, Inputs.current == cable else {
        report?("Skydive stayed muted. Check the BlackHole input and try again.")
        return
      }
      guard
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive")
          .isEmpty
      else {
        report?("Open Skydive in ChatGPT first.")
        return
      }
      if button() == nil {
        // Open the launcher once. Never send a blind Command-D to the front app.
        for down in [true, false] {
          let e = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down)
          e?.flags = .maskControl
          e?.post(tap: .cghidEventTap)
        }
      }
      var requested = false
      for _ in 0..<40 {
        guard !Task.isCancelled else { return }
        if let (state, b) = button() {
          if state == .stop {
            listening = true
            ready?()
            report?("")
            return
          }
          if state == .pending { requested = true }
          if state == .start && !requested {
            requested = press(b)
            if !requested { break }
          }
        }
        try? await Task.sleep(for: .milliseconds(125))
      }
      if !Task.isCancelled { report?("Check Skydive. Listening couldn’t be confirmed.") }
    }
  }
  // Stop and verify by reading Skydive's own controls. A successful AXPress
  // alone never confirms that the microphone has stopped.
  func finish(force: Bool = false, completion: @escaping (Bool) -> Void) {
    guard managed || force else { completion(true); return }
    guard !stopping else { return }
    work?.cancel()
    stopping = true
    var check = StopListening(starting: !listening)
    func sample() -> Bool {
      guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.sky.dive").isEmpty
      else { return true }
      let current = button()
      switch check.check(current?.0) {
      case .confirmed: return true
      case .press:
        if let (state, element) = current, state != .start, press(element) { check.pressed(state) }
      case .wait: break
      }
      return false
    }
    let alreadyOff = sample()
    work = Task { [weak self] in
      guard let self else { return }
      var confirmed = alreadyOff
      for _ in 0..<32 where !confirmed {
        do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
        guard !Task.isCancelled else { return }
        confirmed = sample()
      }
      guard !Task.isCancelled else { return }
      stopping = false
      managed = !confirmed
      listening = false
      report?(confirmed ? "" : "Phone muted. Check Skydive’s microphone on this Mac.")
      completion(confirmed)
    }
  }
}
