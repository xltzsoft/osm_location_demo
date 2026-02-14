# Tasks: Fix BLE Stability

## 1. Add scan retry and timeout logic to BleManager

- [x] 1.1 Add new state fields: `_scanRetryTimer`, `_scanStartTime`, `_autoScanGaveUp`, `_isConnecting`
- [x] 1.2 Refactor `startScanAndConnect()` to retry every 10s on scan failure
- [x] 1.3 Add 6-minute timeout check — set `_autoScanGaveUp = true` and stop retries
- [x] 1.4 Add `resetScanTimeout()` method that clears `_autoScanGaveUp` and `_scanStartTime`

## 2. Guard concurrent connection attempts

- [x] 2.1 Add `_isConnecting` guard to `_connectToDevice()` — return early if already connecting
- [x] 2.2 Skip connection if device is already connected to the same device
- [x] 2.3 Ensure `_isConnecting` is cleared on both success and failure paths

## 3. Ensure floating window transitions don't disrupt BLE

- [x] 3.1 Verify `_enableFloatingWindow()` does not call any BLE init/disconnect methods
- [x] 3.2 Verify `_disableFloatingWindow()` does not call any BLE init/disconnect methods
- [x] 3.3 Verify `dispose()` in `_MapScreenState` does not dispose the BLE singleton

## 4. Manual scan resets timeout

- [x] 4.1 Call `BleManager().resetScanTimeout()` in `saveDevice()` when user manually connects
- [x] 4.2 Stop auto-scan timer when `BleScanScreen` is opened (avoid scan conflicts)

## 5. Clean up subscriptions and timers

- [x] 5.1 Cancel `_scanRetryTimer` in `disconnect()` and `dispose()`
- [x] 5.2 Ensure `_scanSubscription` is properly cancelled after each scan attempt before retry
