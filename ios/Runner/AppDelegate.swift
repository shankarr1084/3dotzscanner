import AVFoundation
import Flutter
import PDFKit
import UIKit
import UniformTypeIdentifiers
import Vision
import VisionKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var secureWindowChannel: FlutterMethodChannel?
  private var ocrChannel: FlutterMethodChannel?
  private var clipboardChannel: FlutterMethodChannel?
  private var filesChannel: FlutterMethodChannel?
  private var pdfChannel: FlutterMethodChannel?
  private var printChannel: FlutterMethodChannel?
  private var qrChannel: FlutterMethodChannel?
  private var diagnosticsChannel: FlutterMethodChannel?
  private let qrScanner = QrScanner()
  private let filePicker = FilePicker()
  private let pdfImporter = PdfImporter()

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
      if call.method == "prepare" {
        result(true)  // Vision's languages are part of iOS.
        return
      }
      guard call.method == "recognize",
        let args = call.arguments as? [String: Any],
        let data = (args["image"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      TextRecognizer.recognize(data, language: args["language"] as? String) { outcome in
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

    // Dart: lib/core/logging/error_log.dart (DeviceInfo)
    let diagnostics = FlutterMethodChannel(
      name: "com.threedotz.scanner/diagnostics", binaryMessenger: messenger)
    diagnostics.setMethodCallHandler { call, result in
      guard call.method == "info" else {
        result(FlutterMethodNotImplemented)
        return
      }
      var system = utsname()
      uname(&system)
      let model = withUnsafeBytes(of: &system.machine) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
      }
      let info = Bundle.main.infoDictionary ?? [:]
      let version = info["CFBundleShortVersionString"] as? String ?? "?"
      let build = info["CFBundleVersion"] as? String ?? "?"
      result([
        "appVersion": "\(version) (\(build))",
        "model": model,  // e.g. iPhone15,4 = iPhone 15
        "os": "iOS \(UIDevice.current.systemVersion)",
      ])
    }
    diagnosticsChannel = diagnostics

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
      guard let self = self else { return }
      switch call.method {
      case "takeIncoming":
        result(IncomingFiles.shared.take())
      case "pickFile":
        self.filePicker.pick(types: [.data], multiple: false, result: result)
      case "pickFiles":
        let args = call.arguments as? [String: Any]
        let mimes = (args?["mimeTypes"] as? [String]) ?? []
        let types = mimes.compactMap { mime -> UTType? in
          mime == "image/*" ? .image : UTType(mimeType: mime)
        }
        self.filePicker.pick(
          types: types.isEmpty ? [.data] : types, multiple: true, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    filesChannel = files
    IncomingFiles.shared.channel = files

    // Dart: lib/features/import/pdf_renderer.dart
    let pdf = FlutterMethodChannel(name: "com.threedotz.scanner/pdf", binaryMessenger: messenger)
    pdf.setMethodCallHandler { [weak self] call, result in
      guard let self = self, let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.pdfImporter.handle(method: call.method, args: args, result: result)
    }
    pdfChannel = pdf

    // Dart: lib/features/print/print_service.dart
    let printing = FlutterMethodChannel(
      name: "com.threedotz.scanner/print", binaryMessenger: messenger)
    printing.setMethodCallHandler { call, result in
      guard call.method == "printPdf",
        let args = call.arguments as? [String: Any],
        let data = (args["pdf"] as? FlutterStandardTypedData)?.data
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      PdfPrinter.print(
        data, jobName: (args["jobName"] as? String) ?? "Document",
        origin: args["origin"] as? [Double], result: result)
    }
    printChannel = printing

    // Dart: lib/features/qr/qr_scanner.dart
    let qr = FlutterMethodChannel(name: "com.threedotz.scanner/qr", binaryMessenger: messenger)
    qr.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "scan":
        self?.qrScanner.scan(result: result)
      case "open":
        guard let args = call.arguments as? [String: Any],
          let string = args["url"] as? String, let url = URL(string: string),
          let scheme = url.scheme?.lowercased(),
          ["http", "https", "mailto", "tel", "sms"].contains(scheme)
        else {
          result(FlutterError(code: "bad_url", message: nil, details: nil))
          return
        }
        UIApplication.shared.open(url) { ok in
          result(ok ? nil : FlutterError(code: "no_app", message: nil, details: nil))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    qrChannel = qr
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
    // Documents/Inbox briefly holds files shared into the app.
    if var inbox = IncomingFiles.inboxURL {
      try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
      try? inbox.setResourceValues(values)
    }
  }
}

private func topViewController() -> UIViewController? {
  let scene = UIApplication.shared.connectedScenes
    .compactMap { $0 as? UIWindowScene }
    .first { $0.activationState == .foregroundActive }
  guard var top = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
    return nil
  }
  while let presented = top.presentedViewController { top = presented }
  return top
}

/// Lets the user choose files with the system document picker. asCopy: the
/// app gets private copies in its tmp folder and no access to anything else.
/// Single mode returns the copy's path; multiple mode returns
/// [{path, name}]. Nil if cancelled.
final class FilePicker: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?
  private var multiple = false

  func pick(types: [UTType], multiple: Bool, result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "busy", message: "picker already open", details: nil))
      return
    }
    guard let top = topViewController() else {
      result(FlutterError(code: "no_ui", message: "no window", details: nil))
      return
    }
    pending = result
    self.multiple = multiple
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
    picker.delegate = self
    picker.allowsMultipleSelection = multiple
    top.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    if multiple {
      pending?(urls.map { ["path": $0.path, "name": $0.lastPathComponent] })
    } else {
      pending?(urls.first?.path)
    }
    pending = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(nil)
    pending = nil
  }
}

/// Files shared into the app. iOS copies them into Documents/Inbox (which
/// is backed up and visible in Files when file sharing is on, so files must
/// not stay there); take() moves them into a private temporary folder and
/// returns [{path, name}] for Dart to import and then delete.
final class IncomingFiles {
  static let shared = IncomingFiles()
  weak var channel: FlutterMethodChannel?

  static var inboxURL: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Inbox", isDirectory: true)
  }

  /// URLs from scene(_:openURLContexts:). Files outside the Inbox (not
  /// expected, as documents aren't opened in place) are copied into it.
  func received(_ urls: [URL]) {
    let fm = FileManager.default
    guard let inbox = Self.inboxURL else { return }
    try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
    for url in urls where url.isFileURL {
      if url.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL {
        continue
      }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let target = inbox.appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(url.pathExtension)
      try? fm.copyItem(at: url, to: target)
    }
    channel?.invokeMethod("incomingAvailable", arguments: nil)
  }

  func take() -> [[String: String]] {
    let fm = FileManager.default
    guard let inbox = Self.inboxURL,
      let items = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
    else { return [] }
    let dir = fm.temporaryDirectory.appendingPathComponent("incoming", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var out: [[String: String]] = []
    for item in items.prefix(100) {
      let target = dir.appendingPathComponent(UUID().uuidString)
      do {
        try fm.moveItem(at: item, to: target)
        out.append(["path": target.path, "name": item.lastPathComponent])
      } catch {
        try? fm.removeItem(at: item)
      }
    }
    // Anything beyond the limit is not kept around.
    for item in items.dropFirst(100) { try? fm.removeItem(at: item) }
    return out
  }
}

/// Renders pages of a PDF chosen for import with PDFKit (part of iOS), one at
/// a time, so a long PDF never has to be in memory as images all at once.
/// All work runs on one serial queue; documents are referenced by handle.
final class PdfImporter {
  private let queue = DispatchQueue(label: "com.threedotz.scanner.pdf", qos: .userInitiated)
  private var docs: [Int: PDFDocument] = [:]
  private var nextHandle = 1

  func handle(method: String, args: [String: Any], result: @escaping FlutterResult) {
    queue.async {
      let reply = self.run(method: method, args: args)
      DispatchQueue.main.async { result(reply) }
    }
  }

  private func run(method: String, args: [String: Any]) -> Any? {
    switch method {
    case "open":
      guard let path = args["path"] as? String,
        let doc = PDFDocument(url: URL(fileURLWithPath: path))
      else { return FlutterError(code: "open_failed", message: nil, details: nil) }
      if doc.isLocked {
        guard let password = args["password"] as? String else {
          return FlutterError(code: "password_required", message: nil, details: nil)
        }
        if !doc.unlock(withPassword: password) {
          return FlutterError(code: "wrong_password", message: nil, details: nil)
        }
      }
      let handle = nextHandle
      nextHandle += 1
      docs[handle] = doc
      return ["handle": handle, "pageCount": doc.pageCount]
    case "render":
      guard let handle = args["handle"] as? Int, let doc = docs[handle],
        let index = args["index"] as? Int, let page = doc.page(at: index)
      else { return FlutterError(code: "render_failed", message: "bad page", details: nil) }
      let maxSide = CGFloat((args["maxSide"] as? Int) ?? 2000)
      var box = page.bounds(for: .mediaBox).size
      if page.rotation % 180 != 0 { box = CGSize(width: box.height, height: box.width) }
      let scale = maxSide / max(box.width, box.height, 1)
      let size = CGSize(width: max(1, (box.width * scale).rounded()), height: max(1, (box.height * scale).rounded()))
      let thumb = page.thumbnail(of: size, for: .mediaBox)
      guard let jpeg = Self.opaqueJpeg(thumb, size: size) else {
        return FlutterError(code: "render_failed", message: nil, details: nil)
      }
      return FlutterStandardTypedData(bytes: jpeg)
    case "close":
      if let handle = args["handle"] as? Int { docs.removeValue(forKey: handle) }
      return nil
    case "decodeImage":
      // HEIC and other formats Dart can't decode; drawing bakes in the
      // orientation and drops all metadata.
      guard let path = args["path"] as? String, let image = UIImage(contentsOfFile: path)
      else { return FlutterError(code: "decode_failed", message: nil, details: nil) }
      let maxSide = CGFloat((args["maxSide"] as? Int) ?? 4000)
      let scale = min(1, maxSide / max(image.size.width, image.size.height, 1))
      let size = CGSize(
        width: max(1, (image.size.width * scale).rounded()),
        height: max(1, (image.size.height * scale).rounded()))
      guard let jpeg = Self.opaqueJpeg(image, size: size) else {
        return FlutterError(code: "decode_failed", message: nil, details: nil)
      }
      return FlutterStandardTypedData(bytes: jpeg)
    default:
      return FlutterMethodNotImplemented
    }
  }

  /// White background (transparent PDF areas would otherwise turn black),
  /// scale 1 so `size` is in pixels.
  private static func opaqueJpeg(_ image: UIImage, size: CGSize) -> Data? {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let rendered = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
      UIColor.white.setFill()
      ctx.fill(CGRect(origin: .zero, size: size))
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    return rendered.jpegData(compressionQuality: 0.92)
  }
}

/// Live QR/barcode scanning with VisionKit's DataScannerViewController
/// (iOS 16+, A12 chip or newer): Apple's own camera UI, on device. Replies
/// with the first code recognised, or nil if the user cancels.
final class QrScanner: NSObject, UIAdaptivePresentationControllerDelegate {
  private var pending: FlutterResult?
  private weak var presented: UIViewController?
  private var delegateBox: AnyObject?  // DataScannerViewControllerDelegate (iOS 16+)

  func scan(result: @escaping FlutterResult) {
    guard pending == nil else {
      result(FlutterError(code: "busy", message: nil, details: nil))
      return
    }
    guard #available(iOS 16.0, *), DataScannerViewController.isSupported else {
      result(FlutterError(code: "unsupported", message: nil, details: nil))
      return
    }
    pending = result
    AVCaptureDevice.requestAccess(for: .video) { granted in
      DispatchQueue.main.async {
        guard granted, DataScannerViewController.isAvailable else {
          self.finish(FlutterError(code: "unavailable", message: nil, details: nil))
          return
        }
        self.present()
      }
    }
  }

  @available(iOS 16.0, *)
  private func present() {
    guard let top = topViewController() else {
      finish(FlutterError(code: "scan_failed", message: "no window", details: nil))
      return
    }
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode()],
      qualityLevel: .balanced,
      recognizesMultipleItems: false,
      isHighFrameRateTrackingEnabled: false,
      isPinchToZoomEnabled: true,
      isGuidanceEnabled: true,
      isHighlightingEnabled: true)
    let delegate = ScannerDelegate { [weak self] value, format in
      self?.finish(["value": value, "format": format])
    }
    delegateBox = delegate
    scanner.delegate = delegate
    scanner.navigationItem.title = "Scan QR code"
    scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel,
      primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
    let nav = UINavigationController(rootViewController: scanner)
    nav.presentationController?.delegate = self
    presented = nav
    top.present(nav, animated: true) {
      do {
        try scanner.startScanning()
      } catch {
        self.finish(FlutterError(code: "scan_failed", message: nil, details: nil))
      }
    }
  }

  /// Swiped down to dismiss.
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finish(nil)
  }

  private func finish(_ value: Any?) {
    guard let result = pending else { return }
    pending = nil
    if #available(iOS 16.0, *),
      let scanner = (presented as? UINavigationController)?.viewControllers.first
        as? DataScannerViewController
    {
      scanner.stopScanning()
    }
    delegateBox = nil
    if let vc = presented, vc.presentingViewController != nil {
      vc.dismiss(animated: true) { result(value) }
    } else {
      result(value)
    }
    presented = nil
  }
}

@available(iOS 16.0, *)
private final class ScannerDelegate: NSObject, DataScannerViewControllerDelegate {
  private let onCode: (String, String) -> Void
  private var done = false

  init(onCode: @escaping (String, String) -> Void) { self.onCode = onCode }

  func dataScanner(
    _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
    allItems: [RecognizedItem]
  ) {
    guard !done else { return }
    for item in addedItems {
      if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
        done = true
        let raw = barcode.observation.symbology.rawValue
        let format = raw.replacingOccurrences(of: "VNBarcodeSymbology", with: "")
        onCode(value, format)
        return
      }
    }
  }
}

/// System print dialog for an in-memory PDF. Replies when the dialog closes
/// (true if a job was sent). `origin` ([x, y, w, h] in window points) anchors
/// the popover on iPad.
enum PdfPrinter {
  static func print(_ pdf: Data, jobName: String, origin: [Double]?, result: @escaping FlutterResult) {
    guard UIPrintInteractionController.isPrintingAvailable else {
      result(FlutterError(code: "unavailable", message: nil, details: nil))
      return
    }
    let controller = UIPrintInteractionController.shared
    let info = UIPrintInfo.printInfo()
    info.outputType = .general
    info.jobName = jobName
    controller.printInfo = info
    controller.printingItem = pdf
    let completion: UIPrintInteractionController.CompletionHandler = { controller, completed, error in
      controller.printingItem = nil
      if error != nil {
        result(FlutterError(code: "print_failed", message: nil, details: nil))
      } else {
        result(completed)
      }
    }
    if UIDevice.current.userInterfaceIdiom == .pad, let view = topViewController()?.view {
      let rect: CGRect
      if let o = origin, o.count == 4 {
        rect = CGRect(x: o[0], y: o[1], width: o[2], height: o[3])
      } else {
        rect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
      }
      controller.present(from: rect, in: view, animated: true, completionHandler: completion)
    } else {
      controller.present(animated: true, completionHandler: completion)
    }
  }
}

/// On-device OCR with Apple's Vision framework (part of iOS: no network, no
/// third-party code). Returns one entry per recognised line with a bounding
/// box normalised to 0...1, origin top-left.
enum TextRecognizer {
  enum Failure: Error { case undecodableImage }

  /// Recognition languages in priority order for the app's setting:
  /// a chosen script, or (automatic) the phone's preferred languages that
  /// Vision supports, then English.
  static func languages(for setting: String?, supported: [String]) -> [String] {
    let wanted: [String]
    switch setting {
    case "chinese": wanted = ["zh-Hans", "zh-Hant"]
    case "japanese": wanted = ["ja-JP"]
    case "korean": wanted = ["ko-KR"]
    default:
      wanted = Locale.preferredLanguages.flatMap { pref -> [String] in
        let code = pref.split(separator: "-").first.map(String.init) ?? pref
        return supported.filter { $0.split(separator: "-").first.map(String.init) == code }
      }
    }
    var out: [String] = []
    for l in wanted + ["en-US"] where supported.contains(l) && !out.contains(l) {
      out.append(l)
    }
    return out
  }

  static func recognize(
    _ data: Data, language: String? = nil,
    completion: @escaping (Result<[[String: Any]], Error>) -> Void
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
      if let supported = try? request.supportedRecognitionLanguages() {
        let langs = languages(for: language, supported: supported)
        if !langs.isEmpty { request.recognitionLanguages = langs }
      }
      // Automatic: Vision may still pick another supported language. A
      // chosen script is used as given.
      if #available(iOS 16.0, *) {
        request.automaticallyDetectsLanguage = language == nil || language == "auto"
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
