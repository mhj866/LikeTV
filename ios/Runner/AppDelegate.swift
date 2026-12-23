import Flutter
import UIKit
import CoreBluetooth

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var bleBridge: BleBridge?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // UIScene / 隐式引擎工程通过 registrar 获取 messenger，不假设 rootViewController。
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "QingyuBleBridge") {
      bleBridge?.dispose()
      bleBridge = BleBridge(messenger: registrar.messenger())
    }
  }
}

// 放在已加入 Xcode Sources 的文件内，克隆工程后无需手动勾选 Target Membership。
final class BleBridge: NSObject, FlutterStreamHandler, CBCentralManagerDelegate, CBPeripheralDelegate {
  private let methods: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var sink: FlutterEventSink?
  private var central: CBCentralManager?
  private var permissionResult: FlutterResult?
  private var permissionTimeout: DispatchWorkItem?
  private var scanTimeout: DispatchWorkItem?
  private var connectTimeout: DispatchWorkItem?
  private var scanning = false
  private var backgroundObserver: NSObjectProtocol?
  private var lastEmitTimes: [UUID: TimeInterval] = [:]
  private let deviceThrottleInterval: TimeInterval = 0.3

  // GATT 连接与自动服务发现状态（必须强引用 CBPeripheral，否则 CoreBluetooth 会静默释放）。
  private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
  private var peripheralNames: [UUID: String] = [:]
  private var activePeripheral: CBPeripheral?
  private var connectionState = "disconnected"
  private var pendingCharacteristicDiscoveries = 0

  init(messenger: FlutterBinaryMessenger) {
    methods = FlutterMethodChannel(name: "qingyu/ble/methods", binaryMessenger: messenger)
    events = FlutterEventChannel(name: "qingyu/ble/events", binaryMessenger: messenger)
    super.init()
    events.setStreamHandler(self)
    methods.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "disposed", message: "原生桥接已释放", details: nil))
        return
      }
      switch call.method {
      case "getState":
        self.ensureCentralIfAuthorized()
        result(self.status())
      case "requestPermissions": self.requestPermissions(result)
      case "startScan": self.startScan(result)
      case "stopScan":
        self.stopScan(notifyIfIdle: false)
        result(self.status(message: "扫描已停止"))
      case "connect": self.connect(call.arguments, result: result)
      case "disconnect":
        self.disconnect(message: "已主动断开 GATT 连接")
        result(self.connectionPayload(message: "已主动断开 GATT 连接"))
      case "openSettings":
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
          result(FlutterError(code: "settings", message: "无法打开设置", details: nil)); return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] opened in
          guard let self = self else { return }
          result(self.status(message: opened ? "设置完成后返回，再次申请权限或扫描。" : "请手动打开系统设置。"))
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stopScan(notifyIfIdle: false) }
  }

  /// 已获得系统授权时安全初始化 CentralManager（不会再次弹出系统授权框）。
  private func ensureCentralIfAuthorized() {
    if central == nil && CBManager.authorization == .allowedAlways {
      central = CBCentralManager(delegate: self, queue: .main,
        options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
  }

  private func cancelPendingPermission(errorCode: String? = nil, message: String? = nil) {
    permissionTimeout?.cancel()
    permissionTimeout = nil
    let reply = permissionResult
    permissionResult = nil
    if let code = errorCode {
      reply?(FlutterError(code: code, message: message ?? code, details: nil))
    }
  }

  private func state() -> String {
    switch CBManager.authorization {
    case .notDetermined: return "permissionRequired"
    case .denied: return "deniedForever"
    case .restricted: return "restricted"
    case .allowedAlways: break
    @unknown default: return "unknown"
    }
    guard let central = central else { return "uninitialized" }
    switch central.state {
    case .poweredOn: return "ready"
    case .poweredOff: return "poweredOff"
    case .unsupported: return "unsupported"
    case .unauthorized: return "deniedForever"
    case .resetting: return "resetting"
    case .unknown: return "initializing"
    @unknown default: return "unknown"
    }
  }

  private func status(message: String? = nil) -> [String: Any] {
    let current = state()
    let messages = [
      "permissionRequired": "请点击申请权限，iOS 将显示系统蓝牙授权框。",
      "deniedForever": "蓝牙权限被拒绝，请前往应用设置开启；iOS 不会重复弹框。",
      "restricted": "蓝牙受到系统限制，请检查设备管理或家长控制。",
      "uninitialized": "蓝牙已授权，正在初始化原生蓝牙管理器。",
      "ready": scanning ? "正在接收 BLE 广播…" : "权限已授权，蓝牙可用。",
      "poweredOff": "请在系统设置中开启蓝牙。",
      "unsupported": "此设备不支持 BLE，请使用 iPhone 真机。",
      "resetting": "蓝牙正在重置，请稍后重试。",
      "initializing": "蓝牙正在初始化，请稍后开始扫描。"
    ]
    return ["type": "status", "state": current, "message": message ?? messages[current] ?? current,
            "scanning": scanning]
  }

  private func requestPermissions(_ result: @escaping FlutterResult) {
    guard permissionResult == nil else {
      result(FlutterError(code: "busy", message: "已有权限请求进行中", details: nil)); return
    }
    if let central = central,
       CBManager.authorization != .notDetermined,
       central.state != .unknown,
       central.state != .resetting {
      result(status()); return
    }
    permissionResult = result
    // 若上次授权超时且仍为 notDetermined，重置 central 以避免再次卡死等待。
    if central != nil && CBManager.authorization == .notDetermined {
      central?.delegate = nil
      central = nil
    }
    // iOS 没有 Android 式 requestPermissions；首次创建 CentralManager 触发系统授权。
    // 不在应用启动或未授权订阅流时创建，避免未经用户点击就弹窗。
    if central == nil {
      central = CBCentralManager(delegate: self, queue: .main,
        options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      let reply = self.permissionResult
      self.permissionResult = nil
      self.permissionTimeout = nil
      reply?(self.status(message: "授权或初始化仍在等待，请完成系统弹窗后重试。"))
    }
    permissionTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timeout)
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    if central.state != .poweredOn {
      stopScan(notifyIfIdle: false, emitStatus: false)
      if activePeripheral != nil {
        clearConnectionState(state: "disconnected", message: "蓝牙已关闭，GATT 连接已断开。", emit: true)
      }
    }
    sink?(status())
    if CBManager.authorization != .notDetermined && central.state != .unknown && central.state != .resetting {
      permissionTimeout?.cancel()
      permissionTimeout = nil
      let reply = permissionResult
      permissionResult = nil
      reply?(status())
    }
  }

  private func startScan(_ result: FlutterResult) {
    ensureCentralIfAuthorized()
    guard state() == "ready", let central = central else { result(status()); return }
    guard sink != nil else {
      result(FlutterError(code: "no_listener", message: "请先订阅 EventChannel", details: nil)); return
    }
    guard !scanning else { result(status()); return }
    lastEmitTimes.removeAll()
    scanning = true
    central.scanForPeripherals(withServices: nil,
      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    let timeout = DispatchWorkItem { [weak self] in self?.stopScan(message: "扫描结束（10 秒）") }
    scanTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    result(status())
  }

  func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                      advertisementData: [String: Any], rssi RSSI: NSNumber) {
    guard scanning else { return }
    // CoreBluetooth 中 RSSI == 127 表示信号强度不可用，过滤避免误排到列表顶部。
    let rssiValue = RSSI.intValue
    guard rssiValue != 127 else { return }

    let rawLocalName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let rawPeripheralName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines)
    let name: String
    if let local = rawLocalName, !local.isEmpty {
      name = local
    } else if let peripheralName = rawPeripheralName, !peripheralName.isEmpty {
      name = peripheralName
    } else {
      name = "未命名 BLE 设备"
    }

    // 缓存外设强引用与名称，供后续 GATT 连接使用。
    discoveredPeripherals[peripheral.identifier] = peripheral
    peripheralNames[peripheral.identifier] = name

    let now = ProcessInfo.processInfo.systemUptime
    if let lastTime = lastEmitTimes[peripheral.identifier],
       now - lastTime < deviceThrottleInterval {
      return
    }
    lastEmitTimes[peripheral.identifier] = now

    let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
    // iOS 不暴露 MAC；identifier 是本机的 UUID，不能与 Android MAC 跨平台匹配。
    sink?(["type": "device", "id": peripheral.identifier.uuidString,
           "name": name,
           "rssi": rssiValue, "serviceUuids": uuids.map { $0.uuidString }])
  }

  private func connect(_ arguments: Any?, result: FlutterResult) {
    ensureCentralIfAuthorized()
    guard state() == "ready", let central = central else {
      result(status())
      return
    }
    guard let args = arguments as? [String: Any],
          let idString = args["id"] as? String,
          let uuid = UUID(uuidString: idString) else {
      result(FlutterError(code: "invalid_args", message: "缺少有效的设备 UUID", details: nil))
      return
    }
    guard let peripheral = discoveredPeripherals[uuid]
            ?? central.retrievePeripherals(withIdentifiers: [uuid]).first else {
      result(FlutterError(code: "not_found", message: "未找到目标 BLE 设备，请重新扫描后再连接", details: nil))
      return
    }

    // 连接前停止扫描，提升 GATT 连接与服务发现稳定性。
    stopScan(notifyIfIdle: false, emitStatus: true)
    if let existing = activePeripheral, existing.identifier != peripheral.identifier {
      disconnect(message: "正在切换连接设备", emit: false)
    }

    connectTimeout?.cancel()
    pendingCharacteristicDiscoveries = 0
    activePeripheral = peripheral
    peripheral.delegate = self
    connectionState = "connecting"

    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self, let target = self.activePeripheral else { return }
      if self.central?.state == .poweredOn {
        self.central?.cancelPeripheralConnection(target)
      }
      self.clearConnectionState(state: "failed", message: "GATT 连接超时（15 秒），请确认设备处于可连接广播状态。", emit: true)
    }
    connectTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)

    central.connect(peripheral, options: nil)
    let payload = connectionPayload(message: "正在连接 \(deviceDisplayName(for: peripheral))…")
    result(payload)
  }

  private func disconnect(message: String = "已断开连接", emit: Bool = true) {
    connectTimeout?.cancel()
    connectTimeout = nil
    let target = activePeripheral
    if let target = target, central?.state == .poweredOn {
      central?.cancelPeripheralConnection(target)
    }
    clearConnectionState(state: "disconnected", message: message, emit: emit)
  }

  private func clearConnectionState(state: String, message: String, emit: Bool) {
    connectTimeout?.cancel()
    connectTimeout = nil
    pendingCharacteristicDiscoveries = 0
    let previous = activePeripheral
    previous?.delegate = nil
    activePeripheral = nil
    connectionState = state
    if emit {
      sink?(connectionPayload(peripheral: previous, message: message, services: []))
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    guard peripheral.identifier == activePeripheral?.identifier else { return }
    connectTimeout?.cancel()
    connectTimeout = nil
    connectionState = "discovering"
    pendingCharacteristicDiscoveries = 0
    sink?(connectionPayload(peripheral: peripheral, message: "GATT 已连接，正在自动发现服务…", services: []))
    peripheral.discoverServices(nil)
  }

  func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
    guard peripheral.identifier == activePeripheral?.identifier else { return }
    let detail = error?.localizedDescription ?? "未知错误"
    clearConnectionState(state: "failed", message: "GATT 连接失败：\(detail)", emit: true)
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    guard peripheral.identifier == activePeripheral?.identifier else { return }
    let msg = error != nil ? "GATT 连接意外断开：\(error!.localizedDescription)" : "GATT 连接已断开"
    clearConnectionState(state: "disconnected", message: msg, emit: true)
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
    guard peripheral.identifier == activePeripheral?.identifier else { return }
    if let error = error {
      connectionState = "failed"
      sink?(connectionPayload(peripheral: peripheral, message: "发现服务失败：\(error.localizedDescription)", services: []))
      return
    }
    let services = peripheral.services ?? []
    if services.isEmpty {
      connectionState = "connected"
      sink?(connectionPayload(peripheral: peripheral, message: "连接成功，但未发现 GATT 服务。", services: []))
      return
    }
    pendingCharacteristicDiscoveries = services.count
    for service in services {
      peripheral.discoverCharacteristics(nil, for: service)
    }
  }

  func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
    guard peripheral.identifier == activePeripheral?.identifier else { return }
    if pendingCharacteristicDiscoveries > 0 {
      pendingCharacteristicDiscoveries -= 1
    }
    if pendingCharacteristicDiscoveries == 0 {
      connectionState = "connected"
      let serialized = serializeServices(peripheral.services ?? [])
      sink?(connectionPayload(
        peripheral: peripheral,
        message: "连接成功，已自动发现 \(serialized.count) 个 GATT 服务。",
        services: serialized
      ))
    }
  }

  private func serializeServices(_ services: [CBService]) -> [[String: Any]] {
    return services.map { service in
      let chars = (service.characteristics ?? []).map { char -> [String: Any] in
        return [
          "uuid": char.uuid.uuidString,
          "properties": describeProperties(char.properties)
        ]
      }
      return [
        "uuid": service.uuid.uuidString,
        "characteristics": chars
      ]
    }
  }

  private func describeProperties(_ props: CBCharacteristicProperties) -> [String] {
    var result: [String] = []
    if props.contains(.read) { result.append("read") }
    if props.contains(.write) { result.append("write") }
    if props.contains(.writeWithoutResponse) { result.append("writeWithoutResponse") }
    if props.contains(.notify) { result.append("notify") }
    if props.contains(.indicate) { result.append("indicate") }
    return result
  }

  private func deviceDisplayName(for peripheral: CBPeripheral?) -> String {
    guard let peripheral = peripheral else { return "" }
    if let cached = peripheralNames[peripheral.identifier], !cached.isEmpty {
      return cached
    }
    let trimmed = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? "未命名 BLE 设备" : trimmed
  }

  private func connectionPayload(
    peripheral: CBPeripheral? = nil,
    message: String,
    services: [[String: Any]] = []
  ) -> [String: Any] {
    let target = peripheral ?? activePeripheral
    return [
      "type": "connection",
      "connectionState": connectionState,
      "deviceId": target?.identifier.uuidString ?? "",
      "deviceName": deviceDisplayName(for: target),
      "message": message,
      "services": services
    ]
  }

  private func stopScan(message: String = "扫描已停止", notifyIfIdle: Bool = true, emitStatus: Bool = true) {
    scanTimeout?.cancel()
    scanTimeout = nil
    let wasScanning = scanning
    scanning = false
    lastEmitTimes.removeAll()
    if wasScanning && central?.state == .poweredOn {
      central?.stopScan()
    }
    if emitStatus && (wasScanning || notifyIfIdle) {
      sink?(status(message: message))
    }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    ensureCentralIfAuthorized()
    events(status())
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    stopScan(notifyIfIdle: false, emitStatus: false)
    disconnect(message: "监听已取消", emit: false)
    cancelPendingPermission(errorCode: "cancelled", message: "监听已取消")
    return nil
  }

  func dispose() {
    sink = nil
    stopScan(notifyIfIdle: false, emitStatus: false)
    disconnect(message: "原生桥接已释放", emit: false)
    cancelPendingPermission(errorCode: "disposed", message: "原生桥接已释放")
    discoveredPeripherals.removeAll()
    peripheralNames.removeAll()
    central?.delegate = nil
    central = nil
    if let observer = backgroundObserver {
      NotificationCenter.default.removeObserver(observer)
      backgroundObserver = nil
    }
    methods.setMethodCallHandler(nil)
    events.setStreamHandler(nil)
  }

  deinit {
    scanTimeout?.cancel()
    connectTimeout?.cancel()
    permissionTimeout?.cancel()
    if scanning && central?.state == .poweredOn {
      central?.stopScan()
    }
    if let target = activePeripheral, central?.state == .poweredOn {
      central?.cancelPeripheralConnection(target)
    }
    if let observer = backgroundObserver { NotificationCenter.default.removeObserver(observer) }
  }
}
