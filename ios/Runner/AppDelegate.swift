import UIKit
import Flutter

@main
@objc class AppDelegate: FlutterAppDelegate {
    private var servicePlugin: IosServicePlugin?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)

        if let controller = window?.rootViewController as? FlutterViewController {
            let plugin = IosServicePlugin(messenger: controller.binaryMessenger)
            self.servicePlugin = plugin
        }

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
}
