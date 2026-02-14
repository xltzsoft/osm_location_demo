# Proposal: Fix BLE Stability

## Why

The current BLE connection is fragile during app lifecycle transitions. When the user enters floating window mode, returns from floating window, or the app is backgrounded/restored, the BLE connection frequently drops and either fails to reconnect or reinitializes entirely (re-auth, re-discover services). This disrupts the battery monitoring experience.

Additionally, the auto-connect logic on startup has no retry mechanism — if the saved device isn't found during the single 5-second scan, it silently gives up. Users must manually navigate to the BLE scan screen to reconnect.

## What

1. **Lifecycle-resilient BLE connection**: Ensure the BLE connection persists through floating window enable/disable, app background/foreground, and PiP transitions. The `BleManager` singleton should not reinitialize or trigger redundant reconnects during these transitions.

2. **Auto-retry scan with backoff**: When `init()` is called and the target device is not found, retry scanning every 10 seconds until the device is discovered and connected.

3. **6-minute scan timeout**: After 6 minutes of failed scan attempts, stop automatic scanning. Only resume if the user manually triggers a scan/connect from the BLE scan screen.

## New Capabilities

- `ble-auto-retry-scan`: Periodic 10s scan retry until connection or 6-minute timeout
- `ble-scan-timeout`: Automatic scan abandonment after 6 minutes of no signal

## Impacted Capabilities

- `ble-connection-management`: The core connect/disconnect/reconnect logic in `BleManager` needs guards against redundant operations during lifecycle transitions
- `ble-init`: The `init()` and `startScanAndConnect()` methods need retry and timeout logic

## Impact

- `lib/ble/ble_manager.dart` — primary changes (retry logic, timeout, lifecycle guards)
- `lib/main.dart` — ensure floating window transitions don't disrupt BLE
- `lib/screens/ble_scan_screen.dart` — manual scan should reset the 6-minute timeout
