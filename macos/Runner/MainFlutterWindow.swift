import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let environment = ProcessInfo.processInfo.environment
    if environment["FILM_PLAN"] != nil || environment["CAPTURE_OUT"] != nil {
      NSApp.setActivationPolicy(.accessory)
      self.alphaValue = 0
    }
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    let size = NSSize(width: 1280, height: 800)
    self.setContentSize(size)
    self.center()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
