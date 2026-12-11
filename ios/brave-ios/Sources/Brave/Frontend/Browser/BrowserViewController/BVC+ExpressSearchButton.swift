// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import ExpressCore
import ObjectiveC
import Shared
import SwiftUI
import UIKit
import Web

// The Comments button's search mode in the browser (Android's `SearchButtonController` wiring
// in `BrowsingModeBottomToolbarCoordinator`, and `SearchResultsPage.open`/`close`): which pages
// are web searches, the results page opening as a circle from the button and closing back into
// it, and the button's half of `ExpressSearchHost`.

extension BrowserViewController {
  /// The Comments button's search mode (one per browser).
  var expressSearchButton: ExpressSearchButtonController {
    if let button = objc_getAssociatedObject(self, &expressSearchButtonKey)
      as? ExpressSearchButtonController
    {
      return button
    }
    let button = ExpressSearchButtonController(browser: self)
    objc_setAssociatedObject(self, &expressSearchButtonKey, button, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return button
  }

  /// The web search on `url` when the Comments button should be in search mode: AI search is on
  /// (`ExpressSearchClient.isEnabled`), the tab isn't private, and `url` is the default engine's
  /// results page. Whitespace collapsed, at most 200 characters (Android's `searchQueryOf`).
  func expressSearchQuery(for url: URL?) -> String? {
    guard ExpressSearchClient.isEnabled, let url, url.scheme == "http" || url.scheme == "https",
      !InternalURL.isValid(url: url), !privateBrowsingManager.isPrivateBrowsing,
      tabManager.selectedTab?.isPrivate != true,
      let raw = profile.searchEngines.queryForSearchURL(url, forType: .standard)
    else { return nil }
    let query = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !query.isEmpty else { return nil }
    return String(query.prefix(ExpressSearchButtonController.maxQueryChars))
  }

  /// Runs the pill's rules again for the page on screen (search mode was switched off): the
  /// ordinary pill and the page's own count.
  func expressSearchRefreshPill() {
    let url = tabManager.selectedTab?.visibleURL
    let isNewTabPage = url.flatMap { InternalURL($0) }?.isAboutHomeURL == true
    updateExpressCommentsPill(for: url, isNewTabPage: isNewTabPage)
  }

  /// Opens the results page for `query` full screen, as a circle growing out of the Comments
  /// button (450 ms ease-in-out) while the website dims to 70% behind it. `onOpening`: the
  /// circle has started (the fan's cards go over it).
  @discardableResult
  func presentExpressSearchResults(
    query: String,
    answer: ExpressSearchUGC?,
    onOpening: (() -> Void)? = nil
  ) -> UIViewController? {
    var presenter: UIViewController = self
    while let next = presenter.presentedViewController, !next.isBeingDismissed {
      presenter = next
    }
    let model = ExpressSearchResultsModel(query: query, answer: answer, host: self)
    let controller = ExpressSearchResultsController(
      model: model,
      origin: { [weak self] in self?.expressSearchButton.tileCenterInWindow() },
      onOpening: onOpening
    )
    // Streams and the composer present over the page.
    model.presenter = controller
    presenter.present(controller, animated: true)
    return controller
  }

  // MARK: ExpressSearchHost (the button's half)

  func expressSearchCloseResults(animated: Bool, completion: (() -> Void)?) {
    guard let results = expressSearchButton.results, let presenting = results.presentingViewController
    else {
      completion?()
      return
    }
    // The page is going: stop its clocks and players now (Back has already done this).
    (results as? ExpressSearchResultsController)?.model.release()
    if results.isBeingPresented || results.isBeingDismissed, let coordinator = results.transitionCoordinator {
      // Mid-transition: close once it has run (nothing more if it was already closing).
      let closing = results.isBeingDismissed
      _ = coordinator.animate(alongsideTransition: nil) { [weak self] _ in
        if closing {
          completion?()
        } else {
          self?.expressSearchCloseResults(animated: animated, completion: completion)
        }
      }
      return
    }
    let close = {
      presenting.dismiss(animated: animated, completion: completion)
    }
    if results.presentedViewController != nil {
      // A stream or the composer over the page goes first, without its own animation, so the
      // page itself closes into the button.
      results.dismiss(animated: false, completion: close)
    } else {
      close()
    }
  }

  func expressSearchFallBackToPageComments() {
    expressSearchCloseResults(animated: true) { [weak self] in
      guard let self else { return }
      self.expressSearchButton.switchOff()
      guard let url = self.tabManager.selectedTab?.visibleURL else { return }
      self.presentExpressComments(for: .forPage(url))
    }
  }

  var expressSearchButtonFeedback: ExpressSearchButtonFeedback? {
    expressSearchButton
  }

  /// A short toast just above the comments pill (Android's `Toast.LENGTH_SHORT`).
  func expressSearchToast(_ message: String) {
    let toast = UIHostingController(rootView: ExpressSearchToastBox(message: message))
    toast.view.backgroundColor = .clear
    toast.view.isUserInteractionEnabled = false
    addChild(toast)
    view.addSubview(toast.view)
    toast.didMove(toParent: self)
    toast.view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
      toast.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      toast.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      toast.view.bottomAnchor.constraint(equalTo: expressCommentsPill.view.topAnchor, constant: -12),
      toast.view.heightAnchor.constraint(equalToConstant: 120),
    ])
    toast.view.alpha = 0
    UIAccessibility.post(notification: .announcement, argument: message)
    UIView.animate(withDuration: 0.29) { toast.view.alpha = 1 }
    Task { @MainActor [weak toast] in
      try? await Task.sleep(nanoseconds: UInt64(ExpressToast.Length.short.seconds * 1_000_000_000))
      UIView.animate(withDuration: 0.36) {
        toast?.view.alpha = 0
      } completion: { _ in
        toast?.willMove(toParent: nil)
        toast?.view.removeFromSuperview()
        toast?.removeFromParent()
      }
    }
  }
}

private var expressSearchButtonKey: UInt8 = 0

private struct ExpressSearchToastBox: View {
  let message: String

  var body: some View {
    ExpressToastView(toast: ExpressToast(message: message))
      .padding(.horizontal, 24)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
  }
}

// MARK: - The results page's controller

/// The results page full screen over the browser (Android's `SearchResultsPage` in its window
/// layer): ink, light status bar, opening and closing as a circle on the Comments button. The
/// website stays underneath (`overFullScreen`), so "your reaction lives here" plays on it as the
/// page closes. Streams and the composer present over it.
final class ExpressSearchResultsController: UIHostingController<ExpressSearchResultsPage> {
  let model: ExpressSearchResultsModel
  /// Held here: `transitioningDelegate` is weak.
  private let circle: ExpressSearchCircleTransition

  init(
    model: ExpressSearchResultsModel,
    origin: @escaping () -> CGPoint?,
    onOpening: (() -> Void)?
  ) {
    self.model = model
    circle = ExpressSearchCircleTransition(origin: origin, onOpening: onOpening)
    super.init(rootView: ExpressSearchResultsPage(model: model))
    modalPresentationStyle = .overFullScreen
    transitioningDelegate = circle
    modalPresentationCapturesStatusBarAppearance = true
    // The ink hero and top bar use fixed colours; the sheet's feed cards follow the app's own
    // theme, exactly like Home's (Android's cards follow night mode the same way).
  }

  @available(*, unavailable)
  required init(coder: NSCoder) {
    fatalError()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    // Ink under the page, so the circle never shows a blank frame.
    view.backgroundColor = ExpressSearchStyle.uiInk
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    // On screen (again): videos may play.
    model.pageAppeared()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // The circle has finished opening: the hero plays its arrival (once; later appearances,
    // after a full-screen stream closes, are ignored by the model).
    model.pageDidOpen()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // Closing by any route (Back, a Send, the fallback to page comments, the browser dismissing
    // what it presented): stop the page's clocks and players. Safe after Back's own release.
    if isBeingDismissed || presentingViewController?.isBeingDismissed == true {
      model.release()
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    model.pageDisappeared()
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}

/// The results page's circle (Android's circular reveal from the button: 24 pt to the farthest
/// corner, 450 ms ease-in-out, and back on close), with the website dimming to 70% behind it.
/// Reduced motion: a 200 ms crossfade.
final class ExpressSearchCircleTransition: NSObject, UIViewControllerTransitioningDelegate {
  /// The button's centre in window coordinates, asked for at each open and close.
  let origin: () -> CGPoint?
  let onOpening: (() -> Void)?
  /// The dim over the website, from the open to the close.
  fileprivate weak var dim: UIView?

  init(origin: @escaping () -> CGPoint?, onOpening: (() -> Void)?) {
    self.origin = origin
    self.onOpening = onOpening
  }

  func animationController(
    forPresented presented: UIViewController,
    presenting: UIViewController,
    source: UIViewController
  ) -> UIViewControllerAnimatedTransitioning? {
    ExpressSearchCircleAnimator(transition: self, isOpening: true)
  }

  func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
    ExpressSearchCircleAnimator(transition: self, isOpening: false)
  }
}

private final class ExpressSearchCircleAnimator: NSObject, UIViewControllerAnimatedTransitioning {
  private static let smallRadius: CGFloat = 24
  /// The website behind the open page: 70%.
  private static let dimAlpha: CGFloat = 0.3

  private let transition: ExpressSearchCircleTransition
  private let isOpening: Bool

  init(transition: ExpressSearchCircleTransition, isOpening: Bool) {
    self.transition = transition
    self.isOpening = isOpening
  }

  func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
    (ExpressSearchMotion.isOn ? ExpressSearchMotion.revealMs : ExpressSearchMotion.reducedMs) / 1000
  }

  func animateTransition(using context: UIViewControllerContextTransitioning) {
    let container = context.containerView
    let duration = transitionDuration(using: context)
    let page: UIView
    let dim: UIView
    if isOpening {
      guard let to = context.viewController(forKey: .to), let toView = context.view(forKey: .to)
      else {
        context.completeTransition(false)
        return
      }
      page = toView
      page.frame = context.finalFrame(for: to)
      let newDim = UIView(frame: container.bounds)
      newDim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      newDim.backgroundColor = .black
      newDim.alpha = 0
      newDim.isUserInteractionEnabled = false
      container.addSubview(newDim)
      container.addSubview(page)
      transition.dim = newDim
      dim = newDim
      transition.onOpening?()
    } else {
      guard let fromView = context.view(forKey: .from) else {
        context.completeTransition(false)
        return
      }
      page = fromView
      dim = transition.dim ?? UIView()
    }
    let opening = isOpening
    let finish = {
      if !opening {
        page.removeFromSuperview()
        dim.removeFromSuperview()
      }
      page.layer.mask = nil
      page.alpha = 1
      context.completeTransition(!context.transitionWasCancelled)
    }

    guard ExpressSearchMotion.isOn else {
      if opening { page.alpha = 0 }
      UIView.animate(withDuration: duration) {
        page.alpha = opening ? 1 : 0
        dim.alpha = opening ? Self.dimAlpha : 0
      } completion: { _ in
        finish()
      }
      return
    }

    let bounds = page.bounds
    let center =
      transition.origin().map { page.convert($0, from: nil) }
      ?? CGPoint(x: bounds.midX, y: bounds.maxY - 60)
    let far = hypot(max(center.x, bounds.width - center.x), max(center.y, bounds.height - center.y))
    let from = Self.circle(center, opening ? Self.smallRadius : far)
    let to = Self.circle(center, opening ? far : Self.smallRadius)
    let mask = CAShapeLayer()
    mask.frame = page.bounds
    mask.path = to
    page.layer.mask = mask
    let curve = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
    CATransaction.begin()
    CATransaction.setCompletionBlock {
      if !opening {
        // Gone with the circle at the button.
        page.isHidden = true
      }
      finish()
    }
    let reveal = CABasicAnimation(keyPath: "path")
    reveal.fromValue = from
    reveal.toValue = to
    reveal.duration = duration
    reveal.timingFunction = curve
    mask.add(reveal, forKey: "reveal")
    CATransaction.commit()
    UIView.animate(
      withDuration: duration,
      delay: 0,
      options: [.curveEaseInOut, .allowUserInteraction]
    ) {
      dim.alpha = opening ? Self.dimAlpha : 0
    }
  }

  private static func circle(_ center: CGPoint, _ radius: CGFloat) -> CGPath {
    UIBezierPath(
      arcCenter: center,
      radius: max(0.5, radius),
      startAngle: 0,
      endAngle: 2 * .pi,
      clockwise: true
    ).cgPath
  }
}
