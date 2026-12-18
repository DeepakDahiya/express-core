// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import UIKit
import os.log

/// The UGC sign-up screen, ported from Android's `BrowserExpressSignupPreferences` and its
/// `browser_express_ugc_signup` layout (ugc-signup-handoff): one screen, two steps under a
/// shared animated hero.
///
///     details ──Jump in──▶ code ──last digit (auto)──▶ browser
///        │                  └──Edit──▶ details (number kept)
///        └──Guest──▶ browser, as a guest (UgcGuestLogin)
///
/// New and returning numbers share the flow: the server answers "signup" or "login". The panel
/// rides the keyboard: the keyboard layout guide moves it in the keyboard's own animation, and
/// the hero reads where it is every frame (Android follows the inset animation frame by frame).
/// While a field has focus the headline collapses and the hero shrinks into the space that is
/// left. The verified code goes straight back to the browser; there is no "You're all set" step.
final class UgcSignupViewController: UIViewController, UITextFieldDelegate,
  UIGestureRecognizerDelegate
{
  private enum Step { case details, code }

  var onSkip: () -> Void
  var onFinish: () -> Void
  private let isRequired: Bool

  /// Digits in a code. The design has six; the server sends four (generatePhoneOtp in
  /// browser-express-node).
  private static let codeLength = 4

  // Layout and motion (src/theme.ts).
  private static let layoutDuration: CFTimeInterval = 0.32
  private static let layoutEase = UgcCubicBezier(0.2, 0.8, 0.2, 1)
  private static let headlineOut: TimeInterval = 0.11
  private static let headlineIn: TimeInterval = 0.22
  private static let headlineInDelay: TimeInterval = 0.22
  private static let subInDelay: TimeInterval = 0.24
  private static let stepFade: TimeInterval = 0.16
  private static let verifyMinimum: TimeInterval = 0.6
  private static let tickInterval: TimeInterval = 0.25
  private static let heroTop: CGFloat = 49
  private static let heroGapClosed: CGFloat = 30
  private static let heroGapKeyboard: CGFloat = 14
  private static let panelPadding: CGFloat = 28
  /// What the panel's content keeps above the keyboard.
  private static let keyboardGap: CGFloat = 12
  private static let formTop: CGFloat = 22
  private static let titleSize: CGFloat = 34
  private static let titleKeyboardSize: CGFloat = 28
  private static let titleLineRatio: CGFloat = 35.5 / 34
  private static let wordmarkAspect: CGFloat = 374.1 / 116

  // MARK: Views

  private let hero = UgcSignupHeroView()
  private let wordmark = UIImageView()
  private let guestButton = UgcTextButton()
  private let panelBackground = UgcPanelBackground()
  /// The panel's content: the details step or the code step.
  private let content = UIStackView()

  private let details = UIStackView()
  private let introClip = UIView()
  private var introHeight: NSLayoutConstraint!
  private let headline = UgcLabel()
  private let sub = UgcLabel()
  private var formSpaced: UgcSpaced!
  private let nameField = UgcSignupField()
  private let phoneField = UgcSignupField()
  private let detailsError = UgcLabel()
  private var detailsErrorRow: UgcSpaced!
  private let jumpIn = UgcSignupCTA(title: "Jump in", showsArrow: true)
  /// The terms line under Jump in (App Store guideline 1.2).
  private let legalNote = UgcLegalNote()

  private let codeStep = UIStackView()
  private let codeTitle = UgcLabel()
  private let codeSub = UITextView()
  private var codeSubEditRange = NSRange(location: NSNotFound, length: 0)
  private let codeBoxes = UgcCodeBoxes()
  private let codeError = UgcLabel()
  private var codeErrorRow: UgcSpaced!
  private let resendButton = UgcTextButton()
  private let verifyButton = UgcSignupCTA(title: "Verify", showsArrow: false)

  // MARK: State

  private var step = Step.details
  private var typing = false
  private var typingFraction: CGFloat = 0
  private let typingAnimator = UgcValueAnimator()
  private var introRestHeight: CGFloat = 0

  private var digits = ""
  private var resendByNumber: [String: UgcSignupLogic.ResendState] = [:]
  private var purposeByNumber: [String: String] = [:]
  private var resendState: UgcSignupLogic.ResendState?
  private var sendGeneration = 0
  private var settingCode = false
  private var verifying = false
  private var autoFilled = false
  private var tickTimer: Timer?

  private let client = ExpressAPIClient.shared
  private let account = ExpressAccount.shared

  init(isRequired: Bool, onSkip: @escaping () -> Void, onFinish: @escaping () -> Void) {
    self.isRequired = isRequired
    self.onSkip = onSkip
    self.onFinish = onFinish
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .fullScreen
    // Dark in both themes.
    overrideUserInterfaceStyle = .dark
    isModalInPresentation = isRequired
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

  // MARK: Lifecycle

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UgcSignupColors.background
    buildViews()
    bindDetails()
    bindCode()

    // A tap outside the form closes the keyboard.
    let tap = UITapGestureRecognizer(target: self, action: #selector(closeKeyboard))
    tap.cancelsTouchesInView = false
    tap.delegate = self
    view.addGestureRecognizer(tap)

    // The hero fills whatever the panel leaves above it, every frame.
    hero.region = { [weak self] in
      guard let self, self.content.bounds.height > 0 else { return nil }
      let top = self.view.safeAreaInsets.top + Self.heroTop
      let contentTop = (self.content.layer.presentation() ?? self.content.layer).frame.minY
      let gap = CGFloat.ugcLerp(Self.heroGapClosed, Self.heroGapKeyboard, self.typingFraction)
      return (top, contentTop - gap)
    }

    track("Auth Screen Viewed", flow: "signup")
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if !introHeight.isActive, step == .details, introClip.bounds.height > 0 {
      introRestHeight = introClip.bounds.height
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    stopTick()
    typingAnimator.cancel()
  }

  // MARK: Building

  private func buildViews() {
    hero.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(hero)

    // Header: the wordmark, 11 pt below the status bar, and Guest top right, centred 3 pt below
    // the wordmark's centre with a 48 pt touch target.
    wordmark.image = UIImage(named: "ugc-wordmark", in: .module, compatibleWith: nil)
    wordmark.contentMode = .scaleAspectFit
    wordmark.isAccessibilityElement = true
    wordmark.accessibilityLabel = "UGC"
    wordmark.accessibilityTraits = .header
    wordmark.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(wordmark)

    guestButton.label.text = "Guest"
    guestButton.label.font = UgcSignupFonts.text(14, 500)
    guestButton.normalColor = UgcSignupColors.dim
    guestButton.highlightedColor = UgcSignupColors.ink
    guestButton.insets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    guestButton.accessibilityLabel = "Continue as guest"
    guestButton.addTarget(self, action: #selector(continueAsGuest), for: .touchUpInside)
    guestButton.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(guestButton)

    // The panel: its top 40 pt fade into the hero.
    panelBackground.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(panelBackground)

    content.axis = .vertical
    content.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(content)

    buildDetails()
    buildCode()
    content.addArrangedSubview(details)
    content.addArrangedSubview(codeStep)
    codeStep.isHidden = true

    let safe = view.safeAreaLayoutGuide
    // The content sits 28 pt above the safe area, or 12 pt above the keyboard when that's higher.
    let restBottom = content.bottomAnchor.constraint(
      equalTo: safe.bottomAnchor,
      constant: -Self.panelPadding
    )
    restBottom.priority = .defaultHigh
    NSLayoutConstraint.activate([
      hero.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      hero.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      hero.topAnchor.constraint(equalTo: view.topAnchor),
      hero.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      wordmark.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
      wordmark.topAnchor.constraint(equalTo: safe.topAnchor, constant: 11),
      wordmark.heightAnchor.constraint(equalToConstant: 20),
      wordmark.widthAnchor.constraint(equalToConstant: 20 * Self.wordmarkAspect),

      guestButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
      guestButton.topAnchor.constraint(equalTo: safe.topAnchor),
      guestButton.heightAnchor.constraint(equalToConstant: 48),

      content.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
      content.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
      restBottom,
      content.bottomAnchor.constraint(
        lessThanOrEqualTo: safe.bottomAnchor,
        constant: -Self.panelPadding
      ),
      content.bottomAnchor.constraint(
        lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor,
        constant: -Self.keyboardGap
      ),

      panelBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      panelBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      panelBackground.topAnchor.constraint(equalTo: content.topAnchor, constant: -Self.panelPadding),
      panelBackground.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  private func buildDetails() {
    details.axis = .vertical

    // "The internet’s best reactions. Back to back.", with "reactions" in the accent colour.
    headline.numberOfLines = 0
    headline.font = UgcSignupFonts.display(36, 700)
    headline.textColor = UgcSignupColors.inkStrong
    headline.lineHeight = 37.5
    headline.letterSpacing = -0.03
    headline.accessibilityTraits = .header
    let accentWord = "reactions"
    let headlineText = "The internet’s\nbest \(accentWord).\nBack to back."
    let styledHeadline = NSMutableAttributedString(string: headlineText)
    styledHeadline.addAttribute(
      .foregroundColor,
      value: UgcSignupColors.accent,
      range: (headlineText as NSString).range(of: accentWord)
    )
    headline.setAttributedText(styledHeadline)

    sub.numberOfLines = 0
    sub.font = UgcSignupFonts.text(16, 400)
    sub.textColor = UgcSignupColors.sub
    sub.lineHeight = 22.4
    sub.setText("On everything you’re into, right now.")

    // Collapses while a field has focus, so the hero keeps its room.
    let intro = UIStackView(arrangedSubviews: [headline, UgcSpaced(sub, top: 10)])
    intro.axis = .vertical
    intro.translatesAutoresizingMaskIntoConstraints = false
    introClip.clipsToBounds = true
    introClip.addSubview(intro)
    let introBottom = intro.bottomAnchor.constraint(equalTo: introClip.bottomAnchor)
    introBottom.priority = UILayoutPriority(999)
    introHeight = introClip.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      intro.leadingAnchor.constraint(equalTo: introClip.leadingAnchor),
      intro.trailingAnchor.constraint(equalTo: introClip.trailingAnchor),
      intro.topAnchor.constraint(equalTo: introClip.topAnchor),
      introBottom,
    ])

    // "Name (optional)", with "(optional)" fainter and in the regular weight.
    let nameLabel = NSMutableAttributedString(
      string: "Name ",
      attributes: [.font: UgcSignupFonts.text(11, 500), .foregroundColor: UgcSignupColors.muted]
    )
    nameLabel.append(
      NSAttributedString(
        string: "(optional)",
        attributes: [.font: UgcSignupFonts.text(11, 400), .foregroundColor: UgcSignupColors.faint]
      )
    )
    nameField.label.attributedText = nameLabel
    nameField.setPlaceholder("Aarav")
    nameField.textField.textContentType = .givenName
    nameField.textField.autocapitalizationType = .words
    nameField.textField.autocorrectionType = .no
    nameField.textField.returnKeyType = .next
    nameField.textField.accessibilityLabel = "Name (optional)"

    phoneField.label.attributedText = NSAttributedString(
      string: "Mobile number",
      attributes: [.font: UgcSignupFonts.text(11, 500), .foregroundColor: UgcSignupColors.muted]
    )
    phoneField.setPlaceholder("98765 43210")
    phoneField.textField.keyboardType = .phonePad
    phoneField.textField.textContentType = .telephoneNumber
    phoneField.textField.accessibilityLabel = "Mobile number"

    detailsError.numberOfLines = 0
    detailsError.font = UgcSignupFonts.text(13, 400)
    detailsError.textColor = UgcSignupColors.error
    detailsErrorRow = UgcSpaced(detailsError, top: 10)
    detailsErrorRow.isHidden = true

    let form = UIStackView(arrangedSubviews: [
      nameField,
      UgcSpaced(phoneField, top: 10),
      detailsErrorRow,
      UgcSpaced(jumpIn, top: 16),
      UgcSpaced(legalNote, top: 12),
    ])
    form.axis = .vertical
    formSpaced = UgcSpaced(form, top: Self.formTop)

    details.addArrangedSubview(introClip)
    details.addArrangedSubview(formSpaced)
  }

  private func buildCode() {
    codeStep.axis = .vertical

    codeTitle.numberOfLines = 0
    codeTitle.font = UgcSignupFonts.display(Self.titleSize, 700)
    codeTitle.textColor = UgcSignupColors.inkStrong
    codeTitle.lineHeight = Self.titleSize * Self.titleLineRatio
    codeTitle.letterSpacing = -0.03
    codeTitle.accessibilityTraits = .header
    codeTitle.setText("Verify your number")

    // "Code sent to 98765 43210 · Edit", with Edit tappable.
    codeSub.isEditable = false
    codeSub.isSelectable = false
    codeSub.isScrollEnabled = false
    codeSub.backgroundColor = .clear
    codeSub.textContainerInset = .zero
    codeSub.textContainer.lineFragmentPadding = 0
    codeSub.addGestureRecognizer(
      UITapGestureRecognizer(target: self, action: #selector(codeSubTapped(_:)))
    )
    codeSub.accessibilityCustomActions = [
      UIAccessibilityCustomAction(name: "Edit number") { [weak self] _ in
        guard let self, !self.verifying else { return false }
        self.backToDetails(error: nil)
        return true
      }
    ]

    codeBoxes.translatesAutoresizingMaskIntoConstraints = false
    codeBoxes.heightAnchor.constraint(equalToConstant: 60).isActive = true

    codeError.numberOfLines = 0
    codeError.font = UgcSignupFonts.text(13, 400)
    codeError.textColor = UgcSignupColors.error
    codeErrorRow = UgcSpaced(codeError, top: 10)
    codeErrorRow.isHidden = true

    // 18 pt below the boxes in the design; 10 pt of that is padding, for a bigger target.
    resendButton.label.font = UgcSignupFonts.text(14, 500)
    resendButton.insets = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 12)

    codeStep.addArrangedSubview(codeTitle)
    codeStep.addArrangedSubview(UgcSpaced(codeSub, top: 10))
    codeStep.addArrangedSubview(UgcSpaced(codeBoxes, top: 24))
    codeStep.addArrangedSubview(codeErrorRow)
    codeStep.addArrangedSubview(UgcSpaced(resendButton, top: 8, hugsLeading: true))
    codeStep.addArrangedSubview(UgcSpaced(verifyButton, top: 12))
  }

  private func bindDetails() {
    for field in [nameField, phoneField] {
      field.textField.delegate = self
      field.textField.keyboardAppearance = .dark
    }
    nameField.textField.addTarget(self, action: #selector(nameEdited), for: .editingChanged)
    phoneField.textField.addTarget(self, action: #selector(phoneEdited), for: .editingChanged)
    jumpIn.addTarget(self, action: #selector(submitDetails), for: .touchUpInside)
  }

  private func bindCode() {
    codeBoxes.setLength(Self.codeLength)
    codeBoxes.onFocusChanged = { [weak self] in self?.onFocusChanged() }
    codeBoxes.onCodeChanged = { [weak self] code, allAtOnce in
      self?.onCodeChanged(code, allAtOnce: allAtOnce)
    }
    resendButton.addTarget(self, action: #selector(resend), for: .touchUpInside)
    verifyButton.addTarget(self, action: #selector(verifyTapped), for: .touchUpInside)
  }

  // MARK: Typing and keyboard

  @objc private func closeKeyboard() {
    view.endEditing(true)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // Only taps outside the form: not on a field, a button or the code.
    var target = touch.view
    while let current = target, current !== view {
      if current is UIControl || current is UgcSignupField || current === codeBoxes
        || current === codeSub || current === legalNote
      {
        return false
      }
      target = current.superview
    }
    return true
  }

  func textFieldDidBeginEditing(_ textField: UITextField) {
    fieldFor(textField)?.showsFocus = true
    onFocusChanged()
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    fieldFor(textField)?.showsFocus = false
    onFocusChanged()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if textField === nameField.textField {
      phoneField.textField.becomeFirstResponder()
    }
    return false
  }

  private func fieldFor(_ textField: UITextField) -> UgcSignupField? {
    textField === nameField.textField ? nameField : textField === phoneField.textField ? phoneField : nil
  }

  /// Focus moves between fields in one go; settle on the final state before animating.
  private func onFocusChanged() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.viewIfLoaded?.window != nil else { return }
      let focused =
        self.nameField.textField.isFirstResponder || self.phoneField.textField.isFirstResponder
        || self.codeBoxes.input.isFirstResponder
      self.setTyping(focused)
    }
  }

  private func setTyping(_ typing: Bool) {
    guard typing != self.typing else { return }
    self.typing = typing
    if step == .details, introRestHeight == 0 {
      view.layoutIfNeeded()
      introRestHeight = introClip.bounds.height
    }
    typingAnimator.animate(
      from: typingFraction,
      to: typing ? 1 : 0,
      duration: Self.layoutDuration,
      curve: Self.layoutEase
    ) { [weak self] fraction in
      self?.applyTypingFraction(fraction)
    }

    // The headline and sub fade out fast, and back in once the panel has settled so they never
    // show clipped.
    let options: UIView.AnimationOptions = [.beginFromCurrentState, .allowUserInteraction]
    if typing {
      UIView.animate(withDuration: Self.headlineOut, delay: 0, options: options) {
        self.headline.alpha = 0
        self.sub.alpha = 0
      }
    } else {
      UIView.animate(withDuration: Self.headlineIn, delay: Self.headlineInDelay, options: options) {
        self.headline.alpha = 1
      }
      UIView.animate(withDuration: Self.headlineIn, delay: Self.subInDelay, options: options) {
        self.sub.alpha = 1
      }
    }
  }

  /// 0 at rest, 1 while typing: collapses the headline on the details step, shrinks the title on
  /// the code step and narrows the hero's gap above the panel.
  private func applyTypingFraction(_ fraction: CGFloat) {
    typingFraction = fraction
    if fraction == 0 || introRestHeight == 0 {
      introHeight.isActive = false
    } else {
      introHeight.constant = (introRestHeight * (1 - fraction)).rounded()
      introHeight.isActive = true
    }
    formSpaced.top.constant = (CGFloat.ugcLerp(Self.formTop, 0, fraction)).rounded()
    // Sizes to a tenth of a point, so the fonts made on the way are few and reused.
    let titleSize = (CGFloat.ugcLerp(Self.titleSize, Self.titleKeyboardSize, fraction) * 10).rounded() / 10
    if codeTitle.font.pointSize != titleSize {
      codeTitle.font = UgcSignupFonts.display(titleSize, 700)
      codeTitle.lineHeight = titleSize * Self.titleLineRatio
    }
    view.layoutIfNeeded()
  }

  // MARK: Details step

  @objc private func nameEdited() {
    hero.react()
  }

  @objc private func phoneEdited() {
    // Never red while typing: the error goes on the next keystroke.
    showError(nil, in: detailsErrorRow, label: detailsError)
    hero.react()
  }

  func textField(
    _ textField: UITextField,
    shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    let current = textField.text ?? ""
    guard let swiftRange = Range(range, in: current) else { return false }
    let proposed = current.replacingCharacters(in: swiftRange, with: string)
    if textField === nameField.textField {
      // At most 40 characters; shrinking is always allowed.
      return proposed.count <= 40 || proposed.count < current.count
    }
    guard textField === phoneField.textField else { return true }
    // Digits only, shown as "98765 43210", whatever was typed, pasted or filled in.
    let formatted = UgcSignupLogic.formatPhone(UgcSignupLogic.normalizePhone(proposed))
    if formatted == proposed { return true }
    textField.text = formatted
    let end = textField.endOfDocument
    textField.selectedTextRange = textField.textRange(from: end, to: end)
    phoneEdited()
    return false
  }

  @objc private func submitDetails() {
    guard !verifying else { return }
    let digits = UgcSignupLogic.normalizePhone(phoneField.textField.text)
    guard UgcSignupLogic.isValidPhone(digits) else {
      showError("Enter a valid 10-digit mobile number.", in: detailsErrorRow, label: detailsError)
      reject()
      return
    }
    showError(nil, in: detailsErrorRow, label: detailsError)
    // Continuing past the terms line under the button agrees to them (`UgcLegalNote`).
    ExpressTermsConsent.markAgreed()
    let name = (nameField.textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    self.digits = digits

    // Back via Edit with the same number: keep its resend schedule and don't send again.
    let seen = resendByNumber[digits]
    let state = seen ?? .initial(now: Self.now)
    resendState = state
    resendByNumber[digits] = state
    goToCode()
    if seen != nil { return }

    track("OTP Requested", flow: "signup", ["has_name": !name.isEmpty])

    // The code step is already up; the code goes out meanwhile.
    sendGeneration += 1
    let generation = sendGeneration
    let phone = UgcSignupLogic.toE164(digits)
    Task { @MainActor [weak self, client] in
      do {
        let sent = try await client.requestPhoneCode(phone: phone, name: name.isEmpty ? nil : name)
        guard let self else { return }
        self.purposeByNumber[digits] = sent.purpose
        self.serverWait(digits, seconds: sent.resendAvailableInSeconds)
      } catch {
        let error = Self.authError(error)
        ExpressAnalytics.shared.capture(
          "OTP Send Failed",
          ["flow": "signup", "error": error.analyticsDescription]
        )
        guard let self else { return }
        // Not sent: next time this number sends afresh.
        self.resendByNumber[digits] = nil
        if generation == self.sendGeneration, self.step == .code, digits == self.digits {
          self.backToDetails(error: self.sendErrorText(error))
        }
      }
    }
  }

  /// The code step for `digits`.
  private func goToCode() {
    step = .code
    autoFilled = false
    setVerifying(false)
    showError(nil, in: codeErrorRow, label: codeError)
    setCodeQuietly("")
    bindCodeSub()
    // The code input takes focus before the details go, so the keyboard stays up.
    swapSteps(from: details, to: codeStep) { self.codeBoxes.input.becomeFirstResponder() }
    tick()
    track("OTP Verify Screen Viewed")
  }

  /// "Code sent to 98765 43210 · Edit".
  private func bindCodeSub() {
    let number = UgcSignupLogic.formatPhone(digits)
    let font = UgcSignupFonts.text(15, 400)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = max(0, 21 - (font.ascender - font.descender))
    let base: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: UgcSignupColors.sub,
      .paragraphStyle: paragraph,
    ]
    let sentTo = "Code sent to \(number)"
    let text = NSMutableAttributedString(string: sentTo, attributes: base)
    let numberRange = (sentTo as NSString).range(of: number)
    if numberRange.location != NSNotFound {
      text.addAttributes(
        [.foregroundColor: UgcSignupColors.ink, .font: UgcSignupFonts.text(15, 500)],
        range: numberRange
      )
    }
    text.append(NSAttributedString(string: " · ", attributes: base))
    var editAttributes = base
    editAttributes[.foregroundColor] = UgcSignupColors.accent
    editAttributes[.font] = UgcSignupFonts.text(15, 500)
    codeSubEditRange = NSRange(location: text.length, length: ("Edit" as NSString).length)
    text.append(NSAttributedString(string: "Edit", attributes: editAttributes))
    codeSub.attributedText = text
    codeSub.accessibilityLabel = "Code sent to \(number)"
  }

  @objc private func codeSubTapped(_ gesture: UITapGestureRecognizer) {
    guard !verifying, codeSubEditRange.location != NSNotFound else { return }
    let point = gesture.location(in: codeSub)
    guard let position = codeSub.closestPosition(to: point) else { return }
    let index = codeSub.offset(from: codeSub.beginningOfDocument, to: position)
    guard index >= codeSubEditRange.location,
      index <= codeSubEditRange.location + codeSubEditRange.length
    else { return }
    backToDetails(error: nil)
  }

  private func backToDetails(error: String?) {
    step = .details
    setVerifying(false)
    stopTick()
    swapSteps(from: codeStep, to: details) { self.phoneField.textField.becomeFirstResponder() }
    showError(error, in: detailsErrorRow, label: detailsError)
    if error != nil { reject() }
  }

  /// `to` fades in over `from`; `focus` runs once `to` is showing and before `from` goes, so
  /// the keyboard moves from one field to the next without closing.
  private func swapSteps(from: UIView, to: UIView, focus: () -> Void) {
    to.alpha = 0
    if to.isHidden { to.isHidden = false }
    focus()
    if !from.isHidden { from.isHidden = true }
    view.layoutIfNeeded()
    UIView.animate(withDuration: Self.stepFade, delay: 0, options: [.allowUserInteraction]) {
      to.alpha = 1
    }
  }

  // MARK: Code step

  private func onCodeChanged(_ code: String, allAtOnce: Bool) {
    if settingCode { return }
    showError(nil, in: codeErrorRow, label: codeError)
    if !code.isEmpty { hero.react() }
    // The whole code in one edit is AutoFill from Messages (a paste looks the same): Android's
    // SMS Retriever filling it in.
    if allAtOnce, code.count == Self.codeLength, step == .code, !verifying {
      autoFilled = true
      track("OTP Autofilled From SMS")
    }
    // The last digit submits, typed, pasted or filled in.
    if code.count == Self.codeLength {
      submitCode(source: autoFilled ? "sms" : "auto")
    }
  }

  @objc private func verifyTapped() {
    submitCode(source: "manual")
  }

  private func submitCode(source: String) {
    guard !verifying, step == .code else { return }
    let code = codeBoxes.code
    guard code.count >= Self.codeLength else {
      let left = Self.codeLength
      showError(
        left == 1 ? "Enter the \(left) digit." : "Enter all \(left) digits.",
        in: codeErrorRow,
        label: codeError
      )
      return
    }
    setVerifying(true)
    view.endEditing(true)
    track("OTP Submitted", ["source": source])

    let started = Self.now
    let digits = self.digits
    let phone = UgcSignupLogic.toE164(digits)
    let autoRead = autoFilled
    Task { @MainActor [weak self, client, account] in
      do {
        let tokens = try await client.verifyPhone(
          phone: phone,
          code: code,
          accessToken: account.validAccessToken,
          refreshToken: account.refreshToken
        )
        guard let self else {
          if let tokens { account.store(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken) }
          return
        }
        // Saved now, so leaving during the spinner's minimum still signs the reader in.
        if let tokens {
          account.store(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken)
          if let userID = account.claims?.userID {
            ExpressProfileModel.markPhoneVerified(userID: userID)
          }
          self.trackSignedIn(autoRead: autoRead)
        } else {
          Logger.module.info("Express dry run: sign-up finished without signing in")
        }
        self.stopTick()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // "Getting you in…" stays at least 600 ms, so it never flashes.
        let wait = max(0, Self.verifyMinimum - (Self.now - started))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
          self?.onFinish()
        }
      } catch {
        let error = Self.authError(error)
        guard let self else { return }
        self.track("OTP Verify Failed", ["error": error.analyticsDescription])
        self.setVerifying(false)
        self.setCodeQuietly("")
        self.autoFilled = false
        if error.code == "otp_rate_limited" {
          self.serverWait(digits, seconds: error.retryAfter)
        }
        self.showError(self.verifyErrorText(error), in: self.codeErrorRow, label: self.codeError)
        self.reject()
        if self.step == .code { self.codeBoxes.input.becomeFirstResponder() }
      }
    }
  }

  @objc private func resend() {
    guard !verifying, let state = resendState else { return }
    let now = Self.now
    guard state.canResend(now: now) else { return }
    let digits = self.digits
    resendState = state.afterResend(now: now)
    resendByNumber[digits] = resendState
    setCodeQuietly("")
    showError(nil, in: codeErrorRow, label: codeError)
    tick()

    let purpose = purposeByNumber[digits] ?? "signup"
    let phone = UgcSignupLogic.toE164(digits)
    Task { @MainActor [weak self, client] in
      do {
        let wait = try await client.resendPhoneCode(phone: phone, purpose: purpose)
        guard let self else { return }
        self.track("OTP Resent")
        self.serverWait(digits, seconds: wait)
      } catch {
        let error = Self.authError(error)
        guard let self else { return }
        self.serverWait(digits, seconds: error.retryAfter)
        if self.step == .code, digits == self.digits {
          self.showError(self.sendErrorText(error), in: self.codeErrorRow, label: self.codeError)
        }
      }
    }
  }

  /// The server's "not before N seconds" for `digits`; it always wins over ours.
  private func serverWait(_ digits: String, seconds: Int?) {
    guard var state = resendByNumber[digits], let seconds, seconds > 0 else { return }
    state = state.atLeast(seconds, now: Self.now)
    resendByNumber[digits] = state
    if digits == self.digits {
      resendState = state
      if step == .code { tick() }
    }
  }

  /// Redraws the resend button, and again a quarter second later while on the code step.
  private func tick() {
    stopTick()
    guard step == .code, let resendState else { return }
    let state = resendState.view(at: Self.now)
    let text: String
    let color: UIColor
    switch state {
    case .sent:
      text = "Code sent ✓"
      color = UgcSignupColors.ink
    case .locked:
      text = "Try again later"
      color = UgcSignupColors.dim
    case .countdown(let secondsLeft):
      text = "Resend in \(UgcSignupLogic.ResendView.countdownText(secondsLeft))"
      color = UgcSignupColors.dim
    case .ready:
      text = "Resend code"
      color = UgcSignupColors.accent
    }
    if resendButton.label.text != text { resendButton.label.text = text }
    resendButton.normalColor = color
    resendButton.isEnabled = state.isEnabled && !verifying
    if state != .locked {
      tickTimer = Timer.scheduledTimer(withTimeInterval: Self.tickInterval, repeats: false) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
    }
  }

  private func stopTick() {
    tickTimer?.invalidate()
    tickTimer = nil
  }

  private func setVerifying(_ verifying: Bool) {
    self.verifying = verifying
    codeBoxes.setVerifying(verifying)
    verifyButton.setBusy(verifying, title: verifying ? "Getting you in…" : "Verify")
    verifyButton.isEnabled = !verifying
    if step == .code { tick() }
  }

  /// Sets the code without it counting as a change: no auto-submit, the error stays.
  private func setCodeQuietly(_ code: String) {
    settingCode = true
    codeBoxes.setCode(code)
    settingCode = false
  }

  // MARK: Leaving

  @objc private func continueAsGuest() {
    guard !verifying else { return }
    view.endEditing(true)
    track("Registration Skipped (Auto Login)", flow: "signup")
    // The terms line covers this way in too (`UgcLegalNote`).
    ExpressTermsConsent.markAgreed()
    // Back to the browser at once; the account follows in the background (UgcGuestLogin).
    onSkip()
  }

  /// "User Signed Up" or "Login", on the account's own id.
  private func trackSignedIn(autoRead: Bool) {
    let flow = currentFlow
    ExpressAnalytics.shared.capture(
      flow == "login" ? "Login" : "User Signed Up",
      ["flow": flow, "auto_read": autoRead]
    )
  }

  // MARK: Errors

  private func sendErrorText(_ error: ExpressAuthError) -> String {
    if error.isNetwork { return "No connection. Check your internet and try again." }
    switch error.code {
    case "otp_rate_limited": return Self.rateLimitedText(error.retryAfter)
    case "invalid_phone": return "Enter a valid 10-digit mobile number."
    case "invalid_name": return "Add your name to continue."
    case "account_disabled" where !error.serverMessage.isEmpty: return error.serverMessage
    default: return "Couldn’t send a code. Try again."
    }
  }

  private func verifyErrorText(_ error: ExpressAuthError) -> String {
    if error.isNetwork { return "No connection. Check your internet and try again." }
    switch error.code {
    case "phone_challenge_not_found": return "That code has expired. Resend a new one."
    case "too_many_otp_attempts": return "Too many tries. Resend a new code."
    case "otp_rate_limited": return Self.rateLimitedText(error.retryAfter)
    case "account_disabled" where !error.serverMessage.isEmpty: return error.serverMessage
    default: return "That code didn’t work. Try again."
    }
  }

  private static func rateLimitedText(_ retryAfter: Int?) -> String {
    let seconds = (retryAfter ?? 0) > 0 ? retryAfter! : 60
    let minutes = max(1, Int(ceil(Double(seconds) / 60)))
    return "Too many attempts. Try again in \(minutes) min."
  }

  private static func authError(_ error: Error) -> ExpressAuthError {
    error as? ExpressAuthError ?? ExpressAuthError(message: error.localizedDescription, retryAfter: nil)
  }

  /// Shows `error` under the form, or hides the line for nil; read out when shown.
  private func showError(_ error: String?, in row: UIView, label: UgcLabel) {
    guard let error else {
      if !row.isHidden { row.isHidden = true }
      return
    }
    label.setText(error)
    if row.isHidden { row.isHidden = false }
    UIAccessibility.post(notification: .announcement, argument: error)
  }

  private func reject() {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
  }

  // MARK: Helpers

  /// "signup" or "login" for the number on screen.
  private var currentFlow: String { purposeByNumber[digits] ?? "signup" }

  /// Android's sign-in funnel events (`BrowserExpressAuthJourney`), tagged with the flow.
  private func track(_ event: String, flow: String? = nil, _ extra: [String: Any?] = [:]) {
    var properties: [String: Any?] = ["flow": flow ?? currentFlow]
    properties.merge(extra) { _, new in new }
    ExpressAnalytics.shared.capture(event, properties)
  }

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

// MARK: - Pieces

/// A child with Android's `layout_marginTop` above it: hiding this hides the margin too, as a
/// `GONE` view's margin goes on Android.
final class UgcSpaced: UIView {
  private(set) var top: NSLayoutConstraint!

  init(_ child: UIView, top: CGFloat, hugsLeading: Bool = false) {
    super.init(frame: .zero)
    child.translatesAutoresizingMaskIntoConstraints = false
    addSubview(child)
    self.top = child.topAnchor.constraint(equalTo: topAnchor, constant: top)
    NSLayoutConstraint.activate([
      self.top,
      child.leadingAnchor.constraint(equalTo: leadingAnchor),
      hugsLeading
        ? child.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor)
        : child.trailingAnchor.constraint(equalTo: trailingAnchor),
      child.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// The panel's background: its top 40 pt fade from clear through 94% to the page colour, then
/// the page colour (Android `browser_express_ugc_signup_panel_bg`).
final class UgcPanelBackground: UIView {
  private let fade = CAGradientLayer()
  private let solid = UIView()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    fade.colors = [
      UgcSignupColors.background.withAlphaComponent(0).cgColor,
      UgcSignupColors.panelFade.cgColor,
      UgcSignupColors.background.cgColor,
    ]
    fade.locations = [0, 0.55, 1]
    layer.addSublayer(fade)
    solid.backgroundColor = UgcSignupColors.background
    solid.translatesAutoresizingMaskIntoConstraints = false
    addSubview(solid)
    NSLayoutConstraint.activate([
      solid.leadingAnchor.constraint(equalTo: leadingAnchor),
      solid.trailingAnchor.constraint(equalTo: trailingAnchor),
      solid.topAnchor.constraint(equalTo: topAnchor, constant: 40),
      solid.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 40)
    CATransaction.commit()
  }
}

/// A 56 pt field: a small label over the input, in a rounded box that turns accent while the
/// input has focus (Android `browser_express_ugc_signup_field_bg`). A tap anywhere on it focuses
/// the input.
final class UgcSignupField: UIView {
  let label = UILabel()
  let textField = UITextField()

  var showsFocus = false {
    didSet {
      layer.borderColor = (showsFocus ? UgcSignupColors.accent : UgcSignupColors.line).cgColor
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = UgcSignupColors.field
    layer.cornerRadius = 14
    layer.cornerCurve = .continuous
    layer.borderWidth = 1
    layer.borderColor = UgcSignupColors.line.cgColor

    label.isAccessibilityElement = false
    textField.font = UgcSignupFonts.text(16, 500)
    textField.textColor = UgcSignupColors.ink
    textField.tintColor = UgcSignupColors.accent
    textField.borderStyle = .none
    textField.spellCheckingType = .no

    let stack = UIStackView(arrangedSubviews: [label, textField])
    stack.axis = .vertical
    stack.spacing = 3
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 56),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focus)))
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func setPlaceholder(_ text: String) {
    textField.attributedPlaceholder = NSAttributedString(
      string: text,
      attributes: [.foregroundColor: UgcSignupColors.placeholder, .font: UgcSignupFonts.text(16, 500)]
    )
  }

  @objc private func focus() {
    textField.becomeFirstResponder()
  }
}

/// The accent call to action, 56 pt tall (Android `browser_express_ugc_signup_cta_bg`): a label,
/// an arrow after "Jump in", and a spinner before "Getting you in…". It shrinks a little while
/// held.
final class UgcSignupCTA: UIControl {
  private static let pressedScale: CGFloat = 0.98

  private let label = UILabel()
  private let spinner = UIActivityIndicatorView(style: .medium)

  init(title: String, showsArrow: Bool) {
    super.init(frame: .zero)
    backgroundColor = UgcSignupColors.accent
    layer.cornerRadius = 16
    layer.cornerCurve = .continuous
    accessibilityTraits = .button
    isAccessibilityElement = true
    accessibilityLabel = title

    label.text = title
    label.font = UgcSignupFonts.display(17, 600)
    label.textColor = UgcSignupColors.onAccent

    spinner.color = UgcSignupColors.onAccent
    spinner.hidesWhenStopped = true
    // 18 pt, as Android's small progress bar.
    spinner.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)

    var parts: [UIView] = [spinner, label]
    if showsArrow {
      let arrow = UIImageView(image: Self.arrowImage)
      arrow.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        arrow.widthAnchor.constraint(equalToConstant: 18),
        arrow.heightAnchor.constraint(equalToConstant: 18),
      ])
      parts.append(arrow)
    }
    let stack = UIStackView(arrangedSubviews: parts)
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 10
    stack.isUserInteractionEnabled = false
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 56),
      stack.centerXAnchor.constraint(equalTo: centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
    ])
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// "Getting you in…" with the spinner, or back to the title.
  func setBusy(_ busy: Bool, title: String) {
    label.text = title
    accessibilityLabel = title
    if busy {
      spinner.startAnimating()
    } else {
      spinner.stopAnimating()
    }
  }

  override var isHighlighted: Bool {
    didSet {
      guard isHighlighted != oldValue else { return }
      let scale = isHighlighted ? Self.pressedScale : 1
      UIView.animate(withDuration: 0.1, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
        self.transform = CGAffineTransform(scaleX: scale, y: scale)
      }
    }
  }

  /// Android's `ic_browser_express_ugc_signup_arrow`: M4,9h10 M10,5l4,4l-4,4, 2 pt round stroke.
  private static let arrowImage: UIImage = {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 18, height: 18))
    return renderer.image { _ in
      let path = UIBezierPath()
      path.move(to: CGPoint(x: 4, y: 9))
      path.addLine(to: CGPoint(x: 14, y: 9))
      path.move(to: CGPoint(x: 10, y: 5))
      path.addLine(to: CGPoint(x: 14, y: 9))
      path.addLine(to: CGPoint(x: 10, y: 13))
      path.lineWidth = 2
      path.lineCapStyle = .round
      path.lineJoinStyle = .round
      UgcSignupColors.onAccent.setStroke()
      path.stroke()
    }
  }()
}

/// A text button with padding around its label ("Guest", "Resend code"); it can brighten while
/// held.
final class UgcTextButton: UIControl {
  let label = UILabel()
  var normalColor: UIColor = UgcSignupColors.dim { didSet { updateColor() } }
  var highlightedColor: UIColor? { didSet { updateColor() } }
  var insets: UIEdgeInsets = .zero {
    didSet {
      leading.constant = insets.left
      trailing.constant = -insets.right
      top.constant = insets.top
      bottom.constant = -insets.bottom
    }
  }

  private var leading: NSLayoutConstraint!
  private var trailing: NSLayoutConstraint!
  private var top: NSLayoutConstraint!
  private var bottom: NSLayoutConstraint!

  override init(frame: CGRect) {
    super.init(frame: frame)
    isAccessibilityElement = true
    accessibilityTraits = .button
    label.translatesAutoresizingMaskIntoConstraints = false
    label.isUserInteractionEnabled = false
    addSubview(label)
    leading = label.leadingAnchor.constraint(equalTo: leadingAnchor)
    trailing = label.trailingAnchor.constraint(equalTo: trailingAnchor)
    top = label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor)
    bottom = label.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
    let fit = label.topAnchor.constraint(equalTo: topAnchor)
    fit.priority = .defaultLow
    NSLayoutConstraint.activate([
      leading, trailing, top, bottom, fit,
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
    updateColor()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var accessibilityLabel: String? {
    get { super.accessibilityLabel ?? label.text }
    set { super.accessibilityLabel = newValue }
  }

  override var isHighlighted: Bool {
    didSet { updateColor() }
  }

  override var isEnabled: Bool {
    didSet {
      accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
    }
  }

  private func updateColor() {
    label.textColor = isHighlighted ? (highlightedColor ?? normalColor) : normalColor
  }
}
