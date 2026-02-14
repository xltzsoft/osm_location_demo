# Design: Fix BLE Stability

## Context

`BleManager` is a Dart singleton managing BLE connections via `flutter_blue_plus`. It handles auto-connect on startup, service discovery, authentication (write 0xFF×17 to char 8901), and periodic polling of battery data (chars 8902/8903). The app has a floating window mode (Android overlay) where BLE data is displayed via `_updateFloatingData()` in `main.dart`.

### Current Problems

1. **No scan retry**: `startScanAndConnect()` runs a single 5s scan. If the device isn't found, it silently fails.
2. **Aggressive reconnect on disconnect**: `_handleConnectionState` triggers reconnect after 200ms on any disconnect — including intentional lifecycle transitions (floating window toggle).
3. **No lifecycle awareness**: Entering/exiting floating window doesn't protect the BLE connection. The app may trigger redundant `init()` calls or the Android system may disconnect BLE when the activity moves to background.
4. **No scan timeout**: There's no upper bound on auto-retry attempts.

## Goals / Approach

### 1. Add retry scan with 10s interval

Modify `startScanAndConnect()` to:
- Run a 5s scan attempt
- If device not found, schedule a retry after 10s
- Track retry state with `_scanRetryTimer` and `_scanStartTime`
- Stop retrying after 6 minutes (`_maxScanDuration = Duration(minutes: 6)`)
- Expose `_autoScanGaveUp` flag so UI can show status

### 2. Lifecycle guards

Add a `_isConnecting` flag to prevent concurrent connection attempts. The `_connectToDevice()` method should be guarded:
- If already connecting → return early
- If already connected to the same device → skip reconnect
- Clear the flag on success or failure

### 3. Floating window transition protection

In `main.dart`, the `_enableFloatingWindow()` and `_disableFloatingWindow()` methods should NOT touch BLE state. BLE runs independently in the singleton. The floating window only reads BLE data via `BleManager().isConnected` and `BleManager().lastBatteryLevel`.

### 4. Manual scan resets timeout

When user manually scans from `BleScanScreen`, calling `saveDevice()` should:
- Reset `_autoScanGaveUp` flag
- Reset `_scanStartTime`
- Enable `_shouldReconnect`

## Key Changes

| File | Change |
|------|--------|
| `lib/ble/ble_manager.dart` | Add `_scanRetryTimer`, `_scanStartTime`, `_autoScanGaveUp`, `_isConnecting`. Refactor `startScanAndConnect()` with retry loop. Guard `_connectToDevice()`. |
| `lib/ble/ble_manager.dart` | Add `resetScanTimeout()` method for manual scan reset |
| `lib/screens/ble_scan_screen.dart` | Call `BleManager().resetScanTimeout()` when user manually connects |
| `lib/main.dart` | No BLE-related changes needed — floating window already just reads from singleton |

## Risks / Trade-offs

- **Battery drain**: Repeated BLE scans every 10s for up to 6 minutes may impact battery. Mitigated by the 6-minute hard cap.
- **Scan conflicts**: If user opens `BleScanScreen` while auto-scan is running, scans may conflict. Mitigated by stopping auto-scan when manual scan is initiated.
