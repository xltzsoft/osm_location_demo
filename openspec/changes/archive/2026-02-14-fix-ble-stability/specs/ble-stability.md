# Spec: BLE Auto-Retry Scan

## ADDED Requirements

### Requirement: Auto-retry scan on failure

- **GIVEN** BleManager has a saved device ID and calls `startScanAndConnect()`
- **WHEN** the 5-second scan completes without finding the target device
- **THEN** a retry scan is scheduled after 10 seconds

### Requirement: Retry continues until connected

- **GIVEN** a scan retry is scheduled
- **WHEN** the retry scan also fails to find the device
- **THEN** another retry is scheduled after 10 seconds (repeating pattern)

### Requirement: Successful connection stops retries

- **GIVEN** auto-retry scanning is active
- **WHEN** the target device is found and connected
- **THEN** all retry timers are cancelled and no further scans are scheduled

---

# Spec: BLE Scan Timeout

## ADDED Requirements

### Requirement: 6-minute scan timeout

- **GIVEN** auto-retry scanning has been active
- **WHEN** 6 minutes have elapsed since the first scan attempt without successful connection
- **THEN** all retry timers are cancelled and `_autoScanGaveUp` is set to true

### Requirement: No automatic scanning after timeout

- **GIVEN** `_autoScanGaveUp` is true
- **WHEN** `startScanAndConnect()` is called from `init()` (automatic)
- **THEN** scanning does not start

### Requirement: Manual scan resets timeout

- **GIVEN** `_autoScanGaveUp` is true
- **WHEN** user manually connects via `saveDevice()` or `BleScanScreen`
- **THEN** `_autoScanGaveUp` is reset to false, `_scanStartTime` is cleared, and normal reconnect behavior resumes

---

# Spec: BLE Connection Lifecycle Stability

## CHANGED Requirements

### Requirement: Guard against concurrent connections

- **GIVEN** `_connectToDevice()` is already in progress (`_isConnecting == true`)
- **WHEN** `_connectToDevice()` is called again (e.g., from reconnect timer)
- **THEN** the second call returns immediately without action

### Requirement: Skip reconnect if already connected

- **GIVEN** device is already connected (`device.isConnected == true`)
- **WHEN** `_connectToDevice()` is called
- **THEN** the call returns without attempting a new connection

### Requirement: Floating window transitions preserve BLE

- **GIVEN** BLE is connected and polling
- **WHEN** user enables or disables floating window mode
- **THEN** BLE connection, auth state, and polling continue uninterrupted
