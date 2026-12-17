// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The sign-up screen's rules without any UI, as Android's `UgcSignupLogic`: Indian mobile
/// numbers (ugc-signup-handoff src/logic/phone.ts) and the resend schedule (src/logic/resend.ts).
enum UgcSignupLogic {
  /// Seconds before "Resend code" is offered: after the first send, then after each resend.
  static let resendWaits: [Int] = [30, 60, 120]
  static let maxResends = 3
  /// How long "Code sent ✓" shows after a resend before the countdown comes back.
  static let sentFlashSeconds = 3

  /// The national digits of whatever was typed or pasted ("+91 98765-43210", "098765 43210"):
  /// digits only, a leading 91 or 0 dropped when exactly 10 digits follow it, at most 10.
  static func normalizePhone(_ raw: String?) -> String {
    guard let raw else { return "" }
    var digits = raw.filter { ("0"..."9").contains($0) }
    if digits.count == 12, digits.hasPrefix("91") {
      digits.removeFirst(2)
    } else if digits.count == 11, digits.hasPrefix("0") {
      digits.removeFirst()
    }
    return String(digits.prefix(10))
  }

  /// "98765 43210": five digits, a space, five digits, formatted as it grows.
  static func formatPhone(_ digits: String) -> String {
    digits.count <= 5 ? digits : String(digits.prefix(5)) + " " + String(digits.dropFirst(5))
  }

  /// A mobile number: 10 digits starting with 6 to 9.
  static func isValidPhone(_ digits: String) -> Bool {
    digits.count == 10 && digits.allSatisfy { ("0"..."9").contains($0) }
      && ("6"..."9").contains(digits.first!)
  }

  /// E.164 for the API. Only for a valid number.
  static func toE164(_ digits: String) -> String {
    "+91" + digits
  }

  /// The single resend button's schedule for one number. Times are
  /// `ProcessInfo.systemUptime` seconds (Android: `elapsedRealtime()`).
  ///
  /// The first send waits 30 s, the first resend 60 s and the second 120 s; after the third
  /// there are no more. The server keeps its own limits, so its "wait N seconds" always wins
  /// (`atLeast`).
  struct ResendState {
    /// Resends used; 0 means only the first send.
    let resends: Int
    /// When the button becomes available.
    let availableAt: TimeInterval
    /// Until when "Code sent ✓" shows; 0 for none.
    let flashUntil: TimeInterval

    /// Right after the first send.
    static func initial(now: TimeInterval) -> ResendState {
      ResendState(resends: 0, availableAt: now + TimeInterval(resendWaits[0]), flashUntil: 0)
    }

    func canResend(now: TimeInterval) -> Bool {
      resends < maxResends && now >= availableAt
    }

    /// After a resend at `now`; this state again when a resend isn't allowed.
    func afterResend(now: TimeInterval) -> ResendState {
      guard canResend(now: now) else { return self }
      let used = resends + 1
      let wait = used < resendWaits.count ? resendWaits[used] : 0
      return ResendState(
        resends: used,
        availableAt: now + TimeInterval(wait),
        flashUntil: now + TimeInterval(sentFlashSeconds)
      )
    }

    /// The server asked for `seconds` more: never offer a resend before then.
    func atLeast(_ seconds: Int, now: TimeInterval) -> ResendState {
      guard seconds > 0 else { return self }
      let until = now + TimeInterval(seconds)
      return until <= availableAt
        ? self : ResendState(resends: resends, availableAt: until, flashUntil: flashUntil)
    }

    /// What the button shows at `now`.
    func view(at now: TimeInterval) -> ResendView {
      if now < flashUntil { return .sent }
      if resends >= maxResends { return .locked }
      let left = max(0, Int(ceil(availableAt - now)))
      return left > 0 ? .countdown(secondsLeft: left) : .ready
    }
  }

  /// The resend button at one moment.
  enum ResendView: Equatable {
    case sent
    case locked
    case countdown(secondsLeft: Int)
    case ready

    var isEnabled: Bool { self == .ready }

    /// "0:30".
    static func countdownText(_ secondsLeft: Int) -> String {
      String(format: "%d:%02d", secondsLeft / 60, secondsLeft % 60)
    }
  }
}
