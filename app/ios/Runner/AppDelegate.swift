import AVFoundation
import CallKit
import Flutter
import PushKit
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, CXProviderDelegate, PKPushRegistryDelegate {
  private var alertChannel: FlutterMethodChannel?
  private var callKitProvider: CXProvider?
  private let callController = CXCallController()
  private var activeCallUUID: UUID?
  private var voipRegistry: PKPushRegistry?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    setupCallKit()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "com.intracom/native_alerts",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    self.alertChannel = channel

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "startKeepAliveService":
        self.requestNotificationAndPushPermissions()
        result(true)
      case "stopKeepAliveService":
        result(true)
      case "isDeviceLocked":
        // iOS does not expose lockscreen boolean to sandboxed apps; CallKit handles lockscreen automatically
        result(UIApplication.shared.applicationState != .active)
      case "showIncomingCallNotification":
        let args = call.arguments as? [String: Any]
        let callerName = args?["callerName"] as? String ?? "IntraCom User"
        let callerNumber = args?["callerNumber"] as? String ?? ""
        let isVideo = args?["isVideo"] as? Bool ?? false
        self.reportCallKitIncomingCall(callerName: callerName, callerNumber: callerNumber, isVideo: isVideo)
        result(true)
      case "cancelIncomingCallNotification":
        self.endCallKitCall()
        result(true)
      case "showMessageNotification":
        let args = call.arguments as? [String: Any]
        let senderName = args?["senderName"] as? String ?? "New Message"
        let text = args?["text"] as? String ?? ""
        self.postLocalMessageNotification(senderName: senderName, text: text)
        result(true)
      case "setShowWhenLocked":
        result(true)
      case "setSpeakerphoneOn":
        let args = call.arguments as? [String: Any]
        let enable = args?["enable"] as? Bool ?? false
        self.applyIosSpeakerphone(enable)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func applyIosSpeakerphone(_ enable: Bool) {
    DispatchQueue.main.async {
      let session = AVAudioSession.sharedInstance()
      do {
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
        try session.overrideOutputAudioPort(enable ? .speaker : .none)
        try session.setActive(true)
      } catch {}
    }
  }

  private func setupCallKit() {
    let config = CXProviderConfiguration()
    config.supportsVideo = true
    config.maximumCallsPerCallGroup = 1
    config.supportedHandleTypes = [.generic, .phoneNumber]
    if let icon = UIImage(named: "AppIcon") {
      config.iconTemplateImageData = icon.pngData()
    }
    let provider = CXProvider(configuration: config)
    provider.setDelegate(self, queue: nil)
    self.callKitProvider = provider
  }

  private func requestNotificationAndPushPermissions() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
      DispatchQueue.main.async {
        UIApplication.shared.registerForRemoteNotifications()
      }
    }
    if voipRegistry == nil {
      let registry = PKPushRegistry(queue: DispatchQueue.main)
      registry.delegate = self
      registry.desiredPushTypes = [.voIP]
      self.voipRegistry = registry
    }
  }

  private func reportCallKitIncomingCall(callerName: String, callerNumber: String, isVideo: Bool) {
    let uuid = UUID()
    activeCallUUID = uuid
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: callerNumber.isEmpty ? callerName : callerNumber)
    update.localizedCallerName = callerName
    update.hasVideo = isVideo
    callKitProvider?.reportNewIncomingCall(with: uuid, update: update) { _ in }
  }

  private func endCallKitCall() {
    guard let uuid = activeCallUUID else { return }
    let action = CXEndCallAction(call: uuid)
    let tx = CXTransaction(action: action)
    callController.request(tx) { _ in }
    activeCallUUID = nil
  }

  private func postLocalMessageNotification(senderName: String, text: String) {
    let content = UNMutableNotificationContent()
    content.title = senderName
    content.body = text
    content.sound = .default
    let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
  }

  // MARK: - UNUserNotificationCenterDelegate
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .sound, .list])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  // MARK: - CXProviderDelegate
  func providerDidReset(_ provider: CXProvider) {
    activeCallUUID = nil
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
    try? AVAudioSession.sharedInstance().setActive(true)
    alertChannel?.invokeMethod("onCallAccepted", arguments: nil)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    alertChannel?.invokeMethod("onCallDeclined", arguments: nil)
    activeCallUUID = nil
    action.fulfill()
  }

  // MARK: - PKPushRegistryDelegate (VoIP Push)
  func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
    let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    alertChannel?.invokeMethod("onVoipToken", arguments: token)
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    let data = payload.dictionaryPayload
    let callerName = data["caller_name"] as? String ?? "IntraCom User"
    let callerNumber = data["from"] as? String ?? ""
    let isVideo = (data["call_type"] as? String) == "video"
    reportCallKitIncomingCall(callerName: callerName, callerNumber: callerNumber, isVideo: isVideo)
    completion()
  }
}
