import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var secureWindowChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    excludeAppDataFromBackup()
    PrivacyCover.shared.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Dart: lib/core/security/secure_window.dart
    let channel = FlutterMethodChannel(
      name: "com.threedotz.scanner/secure_window",
      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "setSecure",
        let args = call.arguments as? [String: Any],
        let enabled = args["enabled"] as? Bool
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      PrivacyCover.shared.enabled = enabled
      result(nil)
    }
    secureWindowChannel = channel
  }

  /// Encrypted pages and the index live under Application Support
  /// (path_provider's getApplicationSupportDirectory). They can only be
  /// decrypted with this device's Keychain key, so keep them out of iCloud /
  /// computer backups altogether.
  private func excludeAppDataFromBackup() {
    let fm = FileManager.default
    guard var url = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return }
    try? fm.createDirectory(at: url, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? url.setResourceValues(values)
  }
}

/// iOS counterpart of Android's FLAG_SECURE (iOS has no way to block
/// screenshots): covers the window whenever the scene is inactive, so the
/// app-switcher snapshot shows no documents, and while the screen is being
/// recorded or mirrored.
///
/// Uses scene notifications rather than overriding SceneDelegate methods, so
/// FlutterSceneDelegate's own lifecycle handling stays untouched.
final class PrivacyCover {
  static let shared = PrivacyCover()

  /// On by default, so content is covered even before Dart has started.
  var enabled = true {
    didSet { refreshAll() }
  }

  private var inactiveScenes = Set<ObjectIdentifier>()
  private var covers: [ObjectIdentifier: UIView] = [:]

  func start() {
    let nc = NotificationCenter.default
    nc.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) {
      [weak self] note in
      guard let scene = note.object as? UIWindowScene else { return }
      self?.inactiveScenes.insert(ObjectIdentifier(scene))
      self?.refresh(scene)
    }
    nc.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) {
      [weak self] note in
      guard let scene = note.object as? UIWindowScene else { return }
      self?.inactiveScenes.remove(ObjectIdentifier(scene))
      self?.refresh(scene)
    }
    nc.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) {
      [weak self] note in
      guard let scene = note.object as? UIWindowScene else { return }
      self?.inactiveScenes.remove(ObjectIdentifier(scene))
      self?.covers.removeValue(forKey: ObjectIdentifier(scene))
    }
    nc.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) {
      [weak self] _ in self?.refreshAll()
    }
  }

  private func refreshAll() {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      refresh(scene)
    }
  }

  private func refresh(_ scene: UIWindowScene) {
    let id = ObjectIdentifier(scene)
    let cover = enabled && (inactiveScenes.contains(id) || scene.screen.isCaptured)
    guard cover else {
      covers.removeValue(forKey: id)?.removeFromSuperview()
      return
    }
    guard let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
    else { return }
    if let existing = covers[id] {
      window.bringSubviewToFront(existing)
      return
    }
    let view = makeCover(frame: window.bounds)
    window.addSubview(view)
    covers[id] = view
  }

  private func makeCover(frame: CGRect) -> UIView {
    let view = UIView(frame: frame)
    view.backgroundColor = .systemBackground
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    let icon = UIImageView(image: UIImage(systemName: "lock.fill"))
    icon.tintColor = .secondaryLabel
    icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44)
    icon.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(icon)
    NSLayoutConstraint.activate([
      icon.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      icon.centerYAnchor.constraint(equalTo: view.centerYAnchor),
    ])
    return view
  }
}
