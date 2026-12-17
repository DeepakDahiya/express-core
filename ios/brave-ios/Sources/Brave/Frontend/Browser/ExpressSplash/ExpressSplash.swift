// Copyright (c) 2026 The Express Browser Authors. All rights reserved.
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import QuartzCore
import UIKit
import os.log

extension Notification.Name {
  /// The launch splash has gone (Android's `UgcSplash.addGoneObserver`): whatever waited on it,
  /// such as the walkthrough or the new tab page's prompts, can look again.
  public static let expressSplashDidFinish = Notification.Name("ExpressSplashDidFinish")
}

/// The UGC splash (ugc-splash-handoff, Android's `UgcSplash`): shown each time the app starts,
/// over the browser while it starts up underneath.
///
/// It covers the whole screen from the scene's first frame, in a window of its own above the
/// browser's (`SceneDelegate` shows it as the scene connects). When it ends depends on the app
/// being ready: the new tab page on screen, or the tab the app reopened to when that isn't the
/// new tab page. The splash plays to its finished phrase and holds there until then, then fades
/// into it. Whatever would otherwise come up over the new tab page at launch (the walkthrough,
/// the sign-in screen, the new tab page's prompts) waits for it to go: check `isShowing`, and
/// hold the work with `whenFinished(_:)` or `expressSplashDidFinish`.
///
/// Coming back to the app while it is still running is no launch, and neither is another window
/// (scene) opening in a running app. A launch that opens something (a link, a notification, a
/// Handoff or Siri activity) goes straight through, as on Android; here the dark launch screen
/// is carried into the browser by a still cover that fades as soon as the browser is up.
///
/// The static launch screen (`LaunchScreen.storyboard`) is the splash's first frame: the
/// background under the grain, nothing else until 40 ms in.
///
/// Debug launch arguments:
/// - `-ExpressReplaySplash YES`: shows the splash on every launch, links included, and replays
///   it each time the app comes back to the foreground (as if the app were ready, like Android's
///   QA Preferences entry).
/// - `-ExpressSplashSlowMotion 5`: plays the splash five times slower, to check frames.
/// - `-ExpressSkipSplash YES`: no splash.
@MainActor
public enum ExpressSplash {
  /// The splash stops waiting for the app after this long and fades anyway.
  static let readyTimeout: TimeInterval = 8
  /// Never up longer than this, whatever happened to the app.
  static let maxShown: TimeInterval = 12
  /// Reduce Motion shows the finished phrase still, for at least this long.
  static let stillMinimum: TimeInterval = 1

  private static var current: ExpressSplashPresentation?
  /// A scene already connected in this process.
  private static var launchedInProcess = false
  private static var held: [@MainActor () -> Void] = []

  /// The splash is on screen (playing, holding or fading).
  public static var isShowing: Bool { current != nil }

  /// Runs `action` once the splash has gone, if it is showing (Android's `runWhenGone`).
  ///
  /// - Returns: Whether it was held for later. False means the splash isn't showing: run it now.
  @discardableResult
  public static func whenFinished(_ action: @escaping @MainActor () -> Void) -> Bool {
    guard current != nil else { return false }
    held.append(action)
    return true
  }

  /// Shows the splash over `scene` if it is connecting for an app launch. Called as the scene's
  /// window is made visible, so it covers the very first frame (Android's `maybeShowOnLaunch`).
  public static func showOnLaunch(in scene: UIWindowScene, options: UIScene.ConnectionOptions) {
    let newProcess = !launchedInProcess
    launchedInProcess = true
    var replayEveryTime = false
    #if DEBUG
    let defaults = UserDefaults.standard
    if defaults.bool(forKey: "ExpressSkipSplash") { return }
    replayEveryTime = defaults.bool(forKey: "ExpressReplaySplash")
    if replayEveryTime { replayOnForeground(of: scene) }
    #endif
    guard newProcess, current == nil else { return }
    if opensContent(options), !replayEveryTime {
      Logger.module.info("UGC splash: launch opens content; plain cover, no splash")
      show(in: scene, kind: .cover)
      return
    }
    Logger.module.info("UGC splash: app launch, showing")
    show(in: scene, kind: .launch)
  }

  /// Plays the splash now over `scene`, as if the app were already ready (Android's
  /// `playForQa`).
  public static func replay(in scene: UIWindowScene) {
    guard current == nil else { return }
    Logger.module.info("UGC splash: replay")
    show(in: scene, kind: .preview)
  }

  /// The browser has started (its tabs are set up), whatever it shows.
  static func noteBrowserUp() {
    guard let current, current.kind == .cover else { return }
    current.setReady("browser up")
  }

  /// The browser is up on a tab that isn't the new tab page (the app reopened where the reader
  /// left it), so the splash can fade into it (Android's `onTabShown`).
  static func noteTabShown() {
    current?.setReady("tab shown")
  }

  // MARK: - Private

  private static var slowMotion: Double {
    #if DEBUG
    let factor = UserDefaults.standard.double(forKey: "ExpressSplashSlowMotion")
    return factor > 1 ? factor : 1
    #else
    return 1
    #endif
  }

  /// A link, a notification, or a Handoff, Spotlight or Siri activity: something to open.
  private static func opensContent(_ options: UIScene.ConnectionOptions) -> Bool {
    !options.urlContexts.isEmpty || !options.userActivities.isEmpty
      || options.notificationResponse != nil
  }

  private static func show(in scene: UIWindowScene, kind: ExpressSplashPresentation.Kind) {
    let presentation = ExpressSplashPresentation(scene: scene, kind: kind, slowMotion: slowMotion)
    current = presentation
    presentation.start()
  }

  fileprivate static func didFinish(_ presentation: ExpressSplashPresentation) {
    guard current === presentation else { return }
    current = nil
    let actions = held
    held = []
    for action in actions { action() }
    NotificationCenter.default.post(name: .expressSplashDidFinish, object: nil)
  }

  #if DEBUG
  private static var replayObserver: NSObjectProtocol?

  private static func replayOnForeground(of scene: UIWindowScene) {
    guard replayObserver == nil else { return }
    // At launch this arrives while the launch splash shows, and does nothing.
    replayObserver = NotificationCenter.default.addObserver(
      forName: UIScene.willEnterForegroundNotification,
      object: scene,
      queue: .main
    ) { [weak scene] _ in
      MainActor.assumeIsolated {
        if let scene { ExpressSplash.replay(in: scene) }
      }
    }
  }
  #endif
}

/// One showing of the splash: its window, the wait for the app, and the fade (the lifecycle
/// half of Android's `UgcSplashView`).
@MainActor
private final class ExpressSplashPresentation {
  enum Kind {
    /// The app is starting: holds until the app is ready.
    case launch
    /// A replay: the app is ready already.
    case preview
    /// A launch that opens content: the launch screen's frame only, until the browser is up.
    case cover
  }

  let kind: Kind
  private let scene: UIWindowScene
  private let window: UIWindow
  private let view: ExpressSplashView
  private let slowMotion: Double
  private let shownAt = CACurrentMediaTime()

  private var ready = false
  private var phraseAt: CFTimeInterval?
  private var fadeStarted = false
  private var finished = false
  private var tasks: [Task<Void, Never>] = []
  private var observers: [NSObjectProtocol] = []
  /// The windows kept from screen readers while it shows.
  private var quietedWindows: [WeakWindow] = []

  init(scene: UIWindowScene, kind: Kind, slowMotion: Double) {
    self.scene = scene
    self.kind = kind
    self.slowMotion = slowMotion
    let style: ExpressSplashView.Style =
      kind == .cover ? .cover : (UIAccessibility.isReduceMotionEnabled ? .still : .animated)
    view = ExpressSplashView(style: style, slowMotion: slowMotion)
    window = UIWindow(windowScene: scene)
  }

  private var sinceShown: Int { Int((CACurrentMediaTime() - shownAt) * 1000) }

  func start() {
    view.onPhraseUp = { [weak self] in self?.phraseUp() }
    view.onTap = { [weak self] in
      guard let self, self.kind != .cover else { return }
      Logger.module.info("UGC splash: tapped at \(self.sinceShown, privacy: .public) ms")
      self.view.skipToPhrase()
    }

    // Above the browser and everything it presents, below the status bar and the browser lock
    // (`WindowProtection`, at the status bar's level + 1).
    window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 50)
    window.backgroundColor = .clear
    window.overrideUserInterfaceStyle = .dark
    window.rootViewController = ExpressSplashViewController(splashView: view)
    // Visible, but never the key window: the browser keeps the keyboard and its responders.
    window.isHidden = false
    quietBrowserForScreenReaders()

    let center = NotificationCenter.default
    observers.append(
      center.addObserver(forName: .expressNewTabPageDidAppear, object: nil, queue: .main) {
        [weak self] _ in
        // Android's `UgcSplash.onHomeShown` (from `BraveNewTabPageLayout`).
        MainActor.assumeIsolated { self?.setReady("home shown") }
      }
    )
    observers.append(
      center.addObserver(forName: UIScene.didDisconnectNotification, object: scene, queue: .main) {
        [weak self] _ in
        // The window goes with the scene: nothing should keep waiting on the splash.
        MainActor.assumeIsolated { self?.finish("scene gone") }
      }
    )
    observers.append(
      center.addObserver(
        forName: UIScene.didEnterBackgroundNotification,
        object: scene,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.view.skipToPhrase() }
      }
    )
    observers.append(
      center.addObserver(
        forName: UIScene.willEnterForegroundNotification,
        object: scene,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.view.resumeGrainIfNeeded() }
      }
    )

    if kind == .preview {
      ready = true
    } else {
      after(ExpressSplash.readyTimeout * slowMotion) { [weak self] in
        self?.setReady("timeout")
      }
    }
    after(ExpressSplash.maxShown * slowMotion) { [weak self] in
      guard let self, !self.finished else { return }
      Logger.module.warning(
        "UGC splash: still up after \(self.sinceShown, privacy: .public) ms; removed"
      )
      self.finish("max shown")
    }
    if view.style != .animated {
      // The finished phrase (or the launch screen's frame) is up from the first frame.
      phraseUp()
    }
    if view.style != .cover {
      Task { @MainActor [weak self] in
        guard let self, !self.finished else { return }
        UIAccessibility.post(notification: .screenChanged, argument: self.view)
      }
    }
  }

  // MARK: The wait

  func setReady(_ reason: String) {
    guard !ready, !finished else { return }
    ready = true
    Logger.module.info(
      "UGC splash: ready (\(reason, privacy: .public)) at \(self.sinceShown, privacy: .public) ms"
    )
    maybeFade()
  }

  private func phraseUp() {
    guard phraseAt == nil, !finished else { return }
    phraseAt = CACurrentMediaTime()
    Logger.module.info("UGC splash: phrase up after \(self.sinceShown, privacy: .public) ms")
    maybeFade()
  }

  /// The phrase has been seen and the app is ready: the fade.
  private func maybeFade() {
    guard !finished, !fadeStarted, ready, let phraseAt else { return }
    if view.style == .still {
      let wait = ExpressSplash.stillMinimum * slowMotion - (CACurrentMediaTime() - phraseAt)
      if wait > 0 {
        after(wait) { [weak self] in self?.maybeFade() }
        return
      }
    }
    fadeStarted = true
    Logger.module.info("UGC splash: fading after \(self.sinceShown, privacy: .public) ms")
    // Touches reach the browser while it fades.
    window.isUserInteractionEnabled = false
    view.fadeOut(duration: ExpressSplashTimeline.tOutDuration / 1000 * slowMotion) {
      [weak self] in
      self?.finish("faded")
    }
  }

  private func finish(_ reason: String) {
    guard !finished else { return }
    finished = true
    Logger.module.info(
      "UGC splash: done (\(reason, privacy: .public)) after \(self.sinceShown, privacy: .public) ms"
    )
    for task in tasks { task.cancel() }
    tasks = []
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    releaseBrowserForScreenReaders()
    window.isHidden = true
    window.rootViewController = nil
    ExpressSplash.didFinish(self)
    UIAccessibility.post(notification: .screenChanged, argument: nil)
  }

  private func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
    tasks.append(
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        guard !Task.isCancelled else { return }
        action()
      }
    )
  }

  // MARK: Screen readers

  /// Screen readers stay on the splash, not on the browser starting up under it. The browser
  /// lock's window, above the splash, stays reachable.
  private func quietBrowserForScreenReaders() {
    for other in scene.windows
    where other !== window && other.windowLevel < window.windowLevel
      && !other.accessibilityElementsHidden
    {
      other.accessibilityElementsHidden = true
      quietedWindows.append(WeakWindow(window: other))
    }
  }

  private func releaseBrowserForScreenReaders() {
    for entry in quietedWindows {
      entry.window?.accessibilityElementsHidden = false
    }
    quietedWindows = []
  }

  private struct WeakWindow {
    weak var window: UIWindow?
  }
}

/// The splash window's root: light status bar text over the dark splash (Android holds light
/// system-bar icons while it shows).
@MainActor
private final class ExpressSplashViewController: UIViewController {
  private let splashView: ExpressSplashView

  init(splashView: ExpressSplashView) {
    self.splashView = splashView
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    view = splashView
  }

  override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
}
