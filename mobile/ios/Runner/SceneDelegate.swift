import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // Covers the app-switcher snapshot. See docs/design/2026-12-16-screenshot-block.md.
  private var cover: UIView?

  override func sceneWillResignActive(_ scene: UIScene) {
    super.sceneWillResignActive(scene)
    guard cover == nil, let window = window else { return }
    let v = UIView(frame: window.bounds)
    v.backgroundColor = .systemBackground
    v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(v)
    cover = v
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    cover?.removeFromSuperview()
    cover = nil
  }
}
