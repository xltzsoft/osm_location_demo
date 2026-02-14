import 'dart:async';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class BleManager {
  static final BleManager _instance = BleManager._internal();
  factory BleManager() => _instance;
  BleManager._internal();

  BluetoothDevice? _connectedDevice;
  BluetoothCharacteristic? _authCharacteristic; // 8901
  BluetoothCharacteristic? _statusCharacteristic; // 8902
  BluetoothCharacteristic? _cellCharacteristic; // 8903

  StreamSubscription? _authSubscription;
  StreamSubscription? _connectionStateSubscription;
  StreamSubscription? _scanSubscription;
  Timer? _pollingTimer;
  Timer? _reconnectTimer;

  // --- Task 1.1: New state fields for scan retry and lifecycle guards ---
  Timer? _scanRetryTimer;
  DateTime? _scanStartTime;
  bool _autoScanGaveUp = false;
  bool _isConnecting = false;

  static const _maxScanDuration = Duration(minutes: 6);
  static const _scanRetryInterval = Duration(seconds: 10);
  static const _singleScanTimeout = Duration(seconds: 5);

  bool _shouldReconnect = false;
  bool _isAuthenticating = false;

  final _batteryStateController = StreamController<BatteryData>.broadcast();
  Stream<BatteryData> get batteryStream => _batteryStateController.stream;
  int lastBatteryLevel = 0;

  final _connectionStateController = StreamController<bool>.broadcast();
  Stream<bool> get connectionStateStream => _connectionStateController.stream;

  // UUIDs
  final String serviceUuid = "00008900-0000-1000-8000-00805f9b34fb";
  // 8901: Notify | Write No Response
  final String authCharUuid = "00008901-0000-1000-8000-00805f9b34fb";
  // 8902: Read Only
  final String statusCharUuid = "00008902-0000-1000-8000-00805f9b34fb";
  // 8903: Read Only
  final String cellVoltageUuid = "00008903-0000-1000-8000-00805f9b34fb";

  bool get isConnected => _connectedDevice?.isConnected ?? false;
  String? get deviceName => _connectedDevice?.platformName;
  bool get autoScanGaveUp => _autoScanGaveUp;

  Future<void> init() async {
    _shouldReconnect = true;
    final prefs = await SharedPreferences.getInstance();
    final deviceId = prefs.getString('ble_device_id');
    if (deviceId != null) {
      // Task 1.3: Don't scan if we already gave up
      if (_autoScanGaveUp) {
        print("[BleManager] Auto-scan gave up previously, skipping init scan");
        return;
      }
      startScanAndConnect(deviceId);
    }
  }

  // --- Task 1.2: Refactored scan with retry every 10s ---
  Future<void> startScanAndConnect(String targetDeviceId) async {
    _shouldReconnect = true;

    if (isConnected) return;

    // Task 1.3: Check 6-minute timeout
    if (_autoScanGaveUp) {
      print("[BleManager] Auto-scan timed out, not scanning. Use manual scan.");
      return;
    }

    // Record scan start time (first attempt only)
    _scanStartTime ??= DateTime.now();

    // Check if we've exceeded the 6-minute limit
    if (DateTime.now().difference(_scanStartTime!) >= _maxScanDuration) {
      print("[BleManager] 6-minute scan limit reached, giving up auto-scan");
      _autoScanGaveUp = true;
      _scanRetryTimer?.cancel();
      _scanRetryTimer = null;
      return;
    }

    // Check if device is already connected
    List<BluetoothDevice> devs = FlutterBluePlus.connectedDevices;
    for (var d in devs) {
      if (d.remoteId.toString() == targetDeviceId) {
        await _connectToDevice(d);
        return;
      }
    }

    // Scan
    print("[BleManager] Starting scan for $targetDeviceId...");
    bool found = false;

    // Task 5.2: Cancel previous scan subscription before new scan
    _scanSubscription?.cancel();
    _scanSubscription = null;

    try {
      await FlutterBluePlus.startScan(timeout: _singleScanTimeout);
    } catch (e) {
      print("[BleManager] Scan start error: $e");
    }

    _scanSubscription = FlutterBluePlus.scanResults.listen((results) async {
      for (ScanResult r in results) {
        if (r.device.remoteId.toString() == targetDeviceId) {
          found = true;
          await FlutterBluePlus.stopScan();
          _scanSubscription?.cancel();
          _scanSubscription = null;
          _scanRetryTimer?.cancel();
          _scanRetryTimer = null;
          _scanStartTime = null; // reset on success
          await _connectToDevice(r.device);
          break;
        }
      }
    });

    // Schedule a retry check after the scan timeout + a small buffer
    _scanRetryTimer?.cancel();
    _scanRetryTimer = Timer(_scanRetryInterval, () {
      if (!found && !isConnected && _shouldReconnect && !_autoScanGaveUp) {
        print("[BleManager] Device not found, retrying scan...");
        _scanSubscription?.cancel();
        _scanSubscription = null;
        startScanAndConnect(targetDeviceId);
      }
    });
  }

  // --- Task 1.4: Reset scan timeout (called from manual connect) ---
  void resetScanTimeout() {
    _autoScanGaveUp = false;
    _scanStartTime = null;
    _scanRetryTimer?.cancel();
    _scanRetryTimer = null;
    print("[BleManager] Scan timeout reset");
  }

  /// Stop any running auto-scan (called when BleScanScreen opens)
  void stopAutoScan() {
    _scanRetryTimer?.cancel();
    _scanRetryTimer = null;
    _scanSubscription?.cancel();
    _scanSubscription = null;
    try {
      FlutterBluePlus.stopScan();
    } catch (_) {}
    print("[BleManager] Auto-scan stopped for manual scan");
  }

  Future<void> saveDevice(BluetoothDevice device) async {
    _shouldReconnect = true;
    // Task 4.1: Reset scan timeout on manual connect
    resetScanTimeout();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ble_device_id', device.remoteId.toString());

    await _connectToDevice(device);
  }

  Future<void> disconnect() async {
    _connectionStateController.add(false);
    _shouldReconnect = false;
    _reconnectTimer?.cancel();
    _pollingTimer?.cancel();
    // Task 5.1: Cancel scan retry timer on disconnect
    _scanRetryTimer?.cancel();
    _scanRetryTimer = null;
    _scanSubscription?.cancel();
    _scanSubscription = null;
    await _connectedDevice?.disconnect();
    await _authSubscription?.cancel();
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('ble_device_id');

    _connectedDevice = null;
    _authCharacteristic = null;
    _statusCharacteristic = null;
    _cellCharacteristic = null;
    _isAuthenticating = false;
    _isConnecting = false;
  }

  // --- Task 2.1, 2.2, 2.3: Guarded _connectToDevice ---
  Future<void> _connectToDevice(BluetoothDevice device) async {
    // Task 2.1: Guard against concurrent connection attempts
    if (_isConnecting) {
      print("[BleManager] Already connecting, skipping duplicate attempt");
      return;
    }

    // Task 2.2: Skip if already connected to this device
    if (_connectedDevice != null &&
        _connectedDevice!.remoteId == device.remoteId &&
        device.isConnected) {
      print("[BleManager] Already connected to ${device.remoteId}, skipping");
      // Still ensure polling is running
      if (_pollingTimer == null || !(_pollingTimer?.isActive ?? false)) {
        _startPolling();
      }
      return;
    }

    _isConnecting = true; // Task 2.3: Set flag

    try {
      print("[BleManager] Connecting to ${device.remoteId}...");

      // Cancel existing subscription to avoid duplicates
      await _connectionStateSubscription?.cancel();
      _connectionStateSubscription = device.connectionState.listen((state) {
        _handleConnectionState(device, state);
      });

      if (!device.isConnected) {
        await device.connect(autoConnect: false);
      }
      _connectedDevice = device;

      // Discover Services
      print("[BleManager] Discovering services...");
      List<BluetoothService> services = await device.discoverServices();
      BluetoothService? targetService;
      for (var s in services) {
        if (s.uuid.toString().contains("8900")) {
          targetService = s;
          print("[BleManager] Target Service Found: ${s.uuid}");
          break;
        }
      }

      if (targetService == null) {
        print("[BleManager] Target service (8900) NOT found");
        _isConnecting = false; // Task 2.3: Clear flag on failure
        return;
      }

      // Find Characteristics
      _authCharacteristic = null;
      _statusCharacteristic = null;
      _cellCharacteristic = null;

      for (var c in targetService.characteristics) {
        String uuid = c.uuid.toString();
        if (uuid.contains("8901")) _authCharacteristic = c;
        if (uuid.contains("8902")) _statusCharacteristic = c;
        if (uuid.contains("8903")) _cellCharacteristic = c;
      }

      _isConnecting = false; // Task 2.3: Clear flag on success (before auth)
      await _performAuth();
    } catch (e) {
      print("[BleManager] Connect Error: $e");
      _isConnecting = false; // Task 2.3: Clear flag on error
    }
  }

  void _handleConnectionState(
      BluetoothDevice device, BluetoothConnectionState state) {
    _connectionStateController.add(state == BluetoothConnectionState.connected);

    if (state == BluetoothConnectionState.connected) {
      print("[BleManager] Device Connected");
      _reconnectTimer?.cancel();
      // Clear scan start time on successful connection
      _scanStartTime = null;
      _autoScanGaveUp = false;
    } else if (state == BluetoothConnectionState.disconnected) {
      print("[BleManager] Device Disconnected");
      _pollingTimer?.cancel();
      _authSubscription?.cancel();
      _isAuthenticating = false;
      _isConnecting = false; // Reset connecting flag on disconnect

      if (_shouldReconnect) {
        print("[BleManager] Attempting reconnect in 2s...");
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(const Duration(seconds: 2), () {
          print("[BleManager] Reconnecting now...");
          _connectToDevice(device);
        });
      }
    }
  }

  Future<void> _performAuth() async {
    if (_authCharacteristic == null) {
      _startPolling();
      return;
    }

    if (_isAuthenticating) return;
    _isAuthenticating = true;

    try {
      print("[BleManager] Starting Auth...");
      if (_authCharacteristic!.properties.notify) {
        await _authCharacteristic!.setNotifyValue(true);
        await _authSubscription?.cancel();
        _authSubscription =
            _authCharacteristic!.onValueReceived.listen((value) {
          if (value.isNotEmpty && value[0] == 0x00) {
            print("[BleManager] Auth Notification: Success");
          }
        });
      }

      List<int> authData = List.filled(17, 0xFF);
      await Future.delayed(const Duration(milliseconds: 200));
      await _authCharacteristic!.write(authData, withoutResponse: true);
      print("[BleManager] Auth data written.");

      await Future.delayed(const Duration(milliseconds: 1000));
      _isAuthenticating = false;
      _startPolling();
    } catch (e) {
      print("[BleManager] Auth Error: $e");
      _isAuthenticating = false;
      _startPolling();
    }
  }

  void _startPolling() {
    _pollingTimer?.cancel();
    _readData();
    _pollingTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (isConnected) {
        _readData();
      } else {
        timer.cancel();
      }
    });
  }

  Future<void> _readData() async {
    if (_statusCharacteristic == null) return;

    try {
      final statusData = await _statusCharacteristic!.read();
      if (statusData.length < 16) return;

      final soc = statusData[5];
      final totalVolts = ((statusData[1] << 8) + statusData[2]) * 0.01;

      double? minCellV;

      if (soc < 20 && _cellCharacteristic != null) {
        try {
          final cellData = await _cellCharacteristic!.read();
          int minMv = 99999;
          for (int i = 0; i < cellData.length; i += 2) {
            if (i + 1 < cellData.length) {
              int mv = (cellData[i] << 8) + cellData[i + 1];
              if (mv > 0 && mv < minMv) minMv = mv;
            }
          }
          if (minMv != 99999) {
            minCellV = minMv / 1000.0;
          }
        } catch (e) {
          print("[BleManager] Read Cell Error: $e");
        }
      }

      print(
          "[BleManager] Battery Update: $soc% ${totalVolts.toStringAsFixed(2)}V");
      lastBatteryLevel = soc;
      _batteryStateController.add(BatteryData(
          soc: soc,
          voltage: totalVolts,
          minCellVoltage: minCellV,
          isLowBattery: soc < 20));
    } catch (e) {
      print("[BleManager] Polling Error: $e");
    }
  }

  // Task 5.1: Dispose cleans up all timers including scanRetryTimer
  void dispose() {
    _pollingTimer?.cancel();
    _reconnectTimer?.cancel();
    _scanRetryTimer?.cancel();
    _authSubscription?.cancel();
    _connectionStateSubscription?.cancel();
    _scanSubscription?.cancel();
    _batteryStateController.close();
    _connectionStateController.close();
  }
}

class BatteryData {
  final int soc;
  final double voltage;
  final double? minCellVoltage;
  final bool isLowBattery;

  BatteryData(
      {required this.soc,
      required this.voltage,
      this.minCellVoltage,
      required this.isLowBattery});
}
