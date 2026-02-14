import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import '../ble/ble_manager.dart';

class BleScanScreen extends StatefulWidget {
  const BleScanScreen({super.key});

  @override
  State<BleScanScreen> createState() => _BleScanScreenState();
}

class _BleScanScreenState extends State<BleScanScreen> {
  List<ScanResult> _scanResults = [];
  bool _isScanning = false;
  StreamSubscription? _scanSubscription;

  @override
  void initState() {
    super.initState();
    // Task 4.2: Stop auto-scan to avoid conflicts with manual scan
    BleManager().stopAutoScan();
    _checkPermissions().then((_) {
      _startScan();
    });
  }

  @override
  void dispose() {
    _scanSubscription?.cancel();
    super.dispose();
  }

  Future<void> _checkPermissions() async {
    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ].request();
  }

  Future<void> _startScan() async {
    setState(() => _isScanning = true);
    // Listen to scan results
    _scanSubscription?.cancel();
    _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
      if (mounted) {
        setState(() => _scanResults = results);
      }
    });

    // Start scan
    // Scan for all devices or specific UUID '8900' if possible
    // Note: Some devices don't advertise service UUID, so scanning all is safer for demo
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 15));

    if (mounted) {
      setState(() => _isScanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect Battery Device')),
      body: Column(
        children: [
          if (_isScanning) const LinearProgressIndicator(),
          Expanded(
            child: ListView.builder(
              itemCount: _scanResults.length,
              itemBuilder: (context, index) {
                final r = _scanResults[index];
                final name = r.device.platformName.isNotEmpty
                    ? r.device.platformName
                    : "Unknown Device";
                return ListTile(
                  title: Text(name),
                  subtitle: Text(r.device.remoteId.toString()),
                  trailing: const Icon(Icons.bluetooth),
                  onTap: () async {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Connecting...')));
                    await FlutterBluePlus.stopScan();
                    await BleManager().saveDevice(r.device);
                    if (mounted) {
                      Navigator.pop(context);
                    }
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _isScanning ? null : _startScan,
        child: const Icon(Icons.refresh),
      ),
    );
  }
}
