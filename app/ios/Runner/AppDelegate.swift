import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterStreamHandler {
    private let recorder = MeetingAudioRecorder()
    private var eventSink: FlutterEventSink?

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)

        if let controller = window?.rootViewController as? FlutterViewController {
            let methodChannel = FlutterMethodChannel(
                name: "com.speechtext.app/recorder",
                binaryMessenger: controller.binaryMessenger
            )
            let eventChannel = FlutterEventChannel(
                name: "com.speechtext.app/recorder_events",
                binaryMessenger: controller.binaryMessenger
            )
            eventChannel.setStreamHandler(self)
            recorder.onEvent = { [weak self] payload in
                self?.eventSink?(payload)
            }

            methodChannel.setMethodCallHandler { [weak self] call, result in
                guard let self = self else { return }
                switch call.method {
                case "start":
                    guard let args = call.arguments as? [String: Any],
                          let outputDir = args["outputDir"] as? String else {
                        result(FlutterError(code: "INVALID_ARG", message: "outputDir is required", details: nil))
                        return
                    }
                    do {
                        try self.recorder.start(outputDirPath: outputDir)
                        result(true)
                    } catch {
                        result(FlutterError(code: "START_FAILED", message: error.localizedDescription, details: nil))
                    }
                case "pause":
                    self.recorder.pause()
                    result(true)
                case "resume":
                    self.recorder.resume()
                    result(true)
                case "stop":
                    result(self.recorder.stop())
                case "status":
                    result(self.recorder.status())
                default:
                    result(FlutterMethodNotImplemented)
                }
            }
        }

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        return nil
    }
}
