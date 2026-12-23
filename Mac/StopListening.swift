// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// The same evidence is required for a manual mute and for a requested stop.
// A missing control or a connection in progress cannot confirm a mute.
struct IdleConfirmation {
  private var samples = 0

  mutating func observe(_ action: Listening.Action?) -> Bool {
    samples = action == .start ? samples + 1 : 0
    return samples >= 4
  }
}

// The mic button is a toggle. Never press an idle button, even on a retry.
// A pending connection can turn into a live one while cancellation is in flight.
struct StopListening {
  enum Step { case wait, press, confirmed }
  private var acknowledged: Listening.Action?
  private var idle = IdleConfirmation()
  private var nextPress = 0
  private var ticks = 0
  private let minimumTicks: Int

  init(starting: Bool) {
    minimumTicks = starting ? 12 : 4
  }

  mutating func check(_ state: Listening.Action?) -> Step {
    ticks += 1
    if idle.observe(state), ticks >= minimumTicks { return .confirmed }
    guard let state, state != .start, state != acknowledged, ticks >= nextPress else { return .wait }
    nextPress = ticks + 4
    return .press
  }

  mutating func pressed(_ state: Listening.Action) { acknowledged = state }
}
