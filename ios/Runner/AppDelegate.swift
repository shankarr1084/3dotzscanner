import Flutter
import UIKit
import UniformTypeIdentifiers
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var secureWindowChannel: FlutterMethodChannel?
  private var ocrChannel: FlutterMethodChannel?
  private var clipboardChannel: FlutterMethodChannel?
  private var filesChannel: FlutterMethodChannel?
  private let filePicker = FilePicker()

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

    let messenger = engineBridge.applicationRegistrar.messenger()

    // Dart: lib/features/ocr/ocr_engine.dart
    let ocr = FlutterMethodChannel(name: "com.threedotz.scanner/ocr", binaryMessenger: messenger)
    ocr.setMethodCallHandler { call, result in
      guard call.method == "recognize",
        let args = call.arguments as? [String: Any],
        let data = (args["image"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      TextRecognizer.recognize(data) { outcome in
        DispatchQueue.main.async {
          switch outcome {
          case .success(let lines): result(["lines": lines])
          case .failure(let error):
            result(FlutterError(code: "ocr_failed", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
    ocrChannel = ocr

    // Dart: lib/core/security/sensitive_clipboard.dart
    let clipboard = FlutterMethodChannel(
      name: "com.threedotz.scanner/clipboard", binaryMessenger: messenger)
    clipboard.setMethodCallHandler { call, result in
      guard call.method == "copySensitive",
        let args = call.arguments as? [String: Any],
        let text = args["text"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      let seconds = (args["clearAfterSeconds"] as? Int) ?? 60
      // localOnly: never synced to other devices via Universal Clipboard.
      // expirationDate: iOS removes the item itself, even if the app is
      // killed in the meantime.
      UIPasteboard.general.setItems(
        [[UTType.utf8PlainText.identifier: text]],
        options: [
          .localOnly: true,
          .expirationDate: Date().addingTimeInterval(TimeInterval(seconds)),
        ])
      result(nil)
    }
    clipboardChannel = clipboard

    // Dart: lib/core/files/file_picker.dart
    let files = FlutterMethodChannel(name: "com.threedotz.scanner/files", binaryMessenger: messenger)
    files.setMethodCallHandler { [weak self] call, result in
      guard call.method == "pickFile", let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.filePicker.pick(result: result)
    }
    filesChannel = files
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

/// Lets the user choose one file (e.g. a backup) with the system document
/// picker. asCopy: the app gets a private copy in its tmp folder and no
/// access to anything else. Returns the copy's path, or nil if cancelled.
final class FilePicker: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?

  func pick(result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "busy", message: "picker already open", details: nil))
      return
    }
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
      result(FlutterError(code: "no_ui", message: "no window", details: nil))
      return
    }
    while let presented = top.presentedViewController { top = presented }
    pending = result
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = false
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    pending?(urls.first?.path)
    pending = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(nil)
    pending = nil
  }
}

/// On-device OCR with Apple's Vision framework (part of iOS: no network, no
/// third-party code). Returns one entry per recognised line with a bounding
/// box normalised to 0...1, origin top-left.
enum TextRecognizer {
  enum Failure: Error { case undecodableImage }

  static func recognize(
    _ data: Data, completion: @escaping (Result<[[String: Any]], Error>) -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      guard let image = UIImage(data: data)?.cgImage else {
        completion(.failure(Failure.undecodableImage))
        return
      }
      // No completion handler: results are read after perform() returns,
      // so the Flutter reply is sent exactly once, success or failure.
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      if #available(iOS 16.0, *) {
        request.automaticallyDetectsLanguage = true
      }
      do {
        // Pages are stored upright (orientation baked in, EXIF stripped).
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
      } catch {
        completion(.failure(error))
        return
      }
      let lines: [[String: Any]] = (request.results ?? []).compactMap { obs in
        guard let candidate = obs.topCandidates(1).first else { return nil }
        let b = obs.boundingBox  // normalised, origin bottom-left
        return [
          "text": candidate.string,
          "left": Double(b.minX),
          "top": Double(1 - b.maxY),
          "width": Double(b.width),
          "height": Double(b.height),
        ]
      }
      completion(.success(lines))
    }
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
