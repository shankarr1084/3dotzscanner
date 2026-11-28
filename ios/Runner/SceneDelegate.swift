import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// A document opened while the app is running ("Open in", share sheet
  /// "Copy to"). Files opened at launch are found in Documents/Inbox by
  /// IncomingFiles.take(), which Dart calls at startup.
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    IncomingFiles.shared.received(URLContexts.map(\.url))
  }
}
