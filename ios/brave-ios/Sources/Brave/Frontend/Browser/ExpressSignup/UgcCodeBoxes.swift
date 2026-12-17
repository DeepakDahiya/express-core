// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import UIKit

/// The verification code as a row of boxes over one hidden input, ported from Android's
/// `UgcCodeBoxes` (ugc-signup-handoff, src/components/OtpBoxes.tsx). A single real input is what
/// keeps paste and the code AutoFill from Messages working (iPhone apps can't read the SMS, as
/// Android's SMS Retriever does; the keyboard offers the code instead). The box that takes the
/// next digit shows a blinking caret; every box turns accent while the code verifies.
final class UgcCodeBoxes: UIView, UITextFieldDelegate {
  /// Every change, typed, pasted or filled in: digits only. `allAtOnce` is true when the whole
  /// code arrived in one edit into empty boxes, as AutoFill from Messages (or a paste) does.
  var onCodeChanged: ((_ code: String, _ allAtOnce: Bool) -> Void)?
  /// The hidden input gained or lost focus.
  var onFocusChanged: (() -> Void)?

  private static let caretBlink: TimeInterval = 0.5

  /// The input behind the boxes: covers them, so a tap anywhere on them focuses it.
  let input = UITextField()
  private let row = UIStackView()
  private var boxes: [UIView] = []
  private var digits: [UILabel] = []
  private var carets: [UIView] = []
  private(set) var length = 0
  private var verifying = false
  private var caretOn = true
  private var blinkTimer: Timer?

  override init(frame: CGRect) {
    super.init(frame: frame)
    row.axis = .horizontal
    row.spacing = 8
    row.distribution = .fillEqually
    row.isUserInteractionEnabled = false
    row.accessibilityElementsHidden = true
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)

    // Its text and caret never show.
    input.textColor = .clear
    input.tintColor = .clear
    input.backgroundColor = .clear
    input.borderStyle = .none
    input.font = UgcSignupFonts.text(16, 400)
    input.keyboardType = .numberPad
    input.textContentType = .oneTimeCode
    input.autocorrectionType = .no
    input.spellCheckingType = .no
    input.keyboardAppearance = .dark
    input.accessibilityLabel = "Verification code"
    input.delegate = self
    input.addTarget(self, action: #selector(edited), for: .editingChanged)
    input.translatesAutoresizingMaskIntoConstraints = false
    addSubview(input)

    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      input.leadingAnchor.constraint(equalTo: leadingAnchor),
      input.trailingAnchor.constraint(equalTo: trailingAnchor),
      input.topAnchor.constraint(equalTo: topAnchor),
      input.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    setLength(4)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// How many digits the code has.
  func setLength(_ length: Int) {
    guard length != self.length else { return }
    self.length = length
    for box in boxes { box.removeFromSuperview() }
    boxes = []
    digits = []
    carets = []
    for _ in 0..<length {
      let box = UIView()
      box.backgroundColor = UgcSignupColors.field
      box.layer.cornerRadius = 14
      box.layer.cornerCurve = .continuous
      box.layer.borderWidth = 1.5
      box.layer.borderColor = UgcSignupColors.line.cgColor

      let digit = UILabel()
      digit.font = UgcSignupFonts.display(26, 600)
      digit.textColor = UgcSignupColors.inkStrong
      digit.textAlignment = .center
      digit.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(digit)

      let caret = UIView()
      caret.backgroundColor = UgcSignupColors.accent
      caret.layer.cornerRadius = 1
      caret.isHidden = true
      caret.translatesAutoresizingMaskIntoConstraints = false
      box.addSubview(caret)

      NSLayoutConstraint.activate([
        digit.leadingAnchor.constraint(equalTo: box.leadingAnchor),
        digit.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        digit.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        caret.widthAnchor.constraint(equalToConstant: 2),
        caret.heightAnchor.constraint(equalToConstant: 26),
        caret.centerXAnchor.constraint(equalTo: box.centerXAnchor),
        caret.centerYAnchor.constraint(equalTo: box.centerYAnchor),
      ])
      row.addArrangedSubview(box)
      boxes.append(box)
      digits.append(digit)
      carets.append(caret)
    }
    input.text = ""
    updateBoxes()
  }

  var code: String { input.text ?? "" }

  /// Sets the code, as a reset does; the listener hears about it.
  func setCode(_ code: String) {
    input.text = code
    caretOn = true
    updateBoxes()
    onCodeChanged?(code, false)
  }

  /// While the code verifies: every filled box accent, no caret, no typing.
  func setVerifying(_ verifying: Bool) {
    self.verifying = verifying
    input.isEnabled = !verifying
    updateBoxes()
  }

  override func willMove(toWindow newWindow: UIWindow?) {
    super.willMove(toWindow: newWindow)
    if newWindow == nil {
      blinkTimer?.invalidate()
      blinkTimer = nil
    }
  }

  // MARK: Input

  func textField(
    _ textField: UITextField,
    shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    let current = textField.text ?? ""
    guard let swiftRange = Range(range, in: current) else { return false }
    let proposed = current.replacingCharacters(in: swiftRange, with: string)
    let sanitized = String(proposed.filter { ("0"..."9").contains($0) }.prefix(length))
    if sanitized == proposed { return true }
    // Digits only, at most `length`, whatever was typed or pasted.
    let allAtOnce = current.isEmpty && sanitized.count == length
    textField.text = sanitized
    changed(sanitized, allAtOnce: allAtOnce)
    return false
  }

  @objc private func edited() {
    let text = input.text ?? ""
    // A whole code in one edit into empty boxes: AutoFill from Messages, or a paste.
    let allAtOnce = lastReported.isEmpty && text.count == length && length > 1
    changed(text, allAtOnce: allAtOnce)
  }

  private var lastReported = ""

  private func changed(_ code: String, allAtOnce: Bool) {
    lastReported = code
    caretOn = true
    updateBoxes()
    onCodeChanged?(code, allAtOnce)
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    caretOn = true
    updateBoxes()
    onFocusChanged?()
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    caretOn = true
    updateBoxes()
    onFocusChanged?()
  }

  // MARK: Drawing

  private func updateBoxes() {
    let code = Array(self.code)
    if lastReported != self.code { lastReported = self.code }
    let caretAt = input.isFirstResponder && !verifying && code.count < length ? code.count : -1
    for i in 0..<length {
      let filled = i < code.count
      digits[i].text = filled ? String(code[i]) : ""
      let activated = i == caretAt || (verifying && filled)
      let color: UIColor =
        activated ? UgcSignupColors.accent : filled ? UgcSignupColors.lineFilled : UgcSignupColors.line
      boxes[i].layer.borderColor = color.cgColor
      carets[i].isHidden = !(i == caretAt && caretOn)
    }
    blinkTimer?.invalidate()
    blinkTimer = nil
    if caretAt >= 0 {
      blinkTimer = Timer.scheduledTimer(withTimeInterval: Self.caretBlink, repeats: false) {
        [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.caretOn.toggle()
          self.updateBoxes()
        }
      }
    } else {
      caretOn = true
    }
  }
}
