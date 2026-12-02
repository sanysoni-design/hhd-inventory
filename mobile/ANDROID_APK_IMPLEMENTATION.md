# HHD Tracking Android APK

## Approved pilot decisions

- Delivery: Android APK wrapping the existing React/Vite application.
- Barcode input: Android camera and external Bluetooth/USB scanners.
- Connectivity: online only; no offline transaction queue.
- Backend: reuse the existing Supabase project, authentication, authorization, and HOTO APIs.
- Production web app: unchanged by the Android work until the APK passes acceptance testing.

## Repository findings

- Frontend: `frontend/` (React 19 + Vite 8).
- HOTO scan component: `frontend/src/operations/HotoWizard.jsx`.
- Existing external scanner path: the scan inputs accept keyboard-wedge input and submit on Enter.
- Existing camera path: `getUserMedia` + browser `BarcodeDetector`; this needs Android WebView device testing because native barcode recognition support varies.
- Existing production URL: `https://hhd-inventory.vercel.app`.

## Proposed implementation

### 1. Capacitor shell
Add Capacitor Core, CLI and Android platform to the frontend. Build the existing Vite app into local Android WebView assets rather than shipping a production WebView that remotely loads arbitrary content. Keep the current Vercel web deployment independent.

### 2. Native camera scanning
Integrate the Google ML Kit based Capacitor barcode-scanning plugin. On Android, open the native scanner for supported barcode formats and return the decoded value to the existing HOTO validation callbacks. Keep the current web camera scanner as a browser fallback. Request camera permission only when the user opens the scanner.

### 3. External scanners
Retain the existing keyboard-wedge input behavior. Validate common Bluetooth HID and USB HID scanners that type the barcode and send Enter. Do not add a second scanning workflow unless a tested scanner model requires it.

### 4. Build and distribution
Add a reproducible Android build workflow. Produce a signed release APK only after the organization supplies/approves a signing key; until then use a debug APK for internal testing. Do not commit signing keys or credentials. Distribute the pilot APK through the approved internal channel.

### 5. Security and configuration
- Do not embed Supabase service-role keys or other server secrets in the APK.
- Reuse only the existing public client configuration and authenticated server-side authorization.
- Keep HTTPS enforced; no cleartext traffic.
- Do not persist HOTO transactions offline.
- Ensure logout/session expiry behavior is tested on Android.
- Restrict Android navigation to approved application origins and handle external links safely.

## Acceptance tests before Tauru pilot

1. Install and launch on the supported Android versions/devices.
2. Login/logout and role-based access for Site IT, Asset Manager and Custodian.
3. Camera permission grant, denial, revocation and retry.
4. Camera scan of GC/TL ID and HHD barcode; verify decoded value is passed once only.
5. Bluetooth scanner and USB OTG scanner input; test Enter suffix and rapid repeated scans.
6. Existing HOTO validations: invalid worker, inactive/wrong-site worker, duplicate/unknown HHD, handover, takeover and manual override audit.
7. Network loss during an action: show a clear failure and do not create a duplicate transaction on retry.
8. Verify transaction appears in the existing web application and audit history.
9. Confirm FMRTS and Rider workflows remain outside the pilot scope.

## Build prerequisites / open technical checks

- Confirm the exact Vite environment variable names and where the current production build obtains the Supabase URL and anonymous key before creating the local Android build.
- Confirm minimum Android version and the actual Android devices used at Tauru DC.
- Confirm whether internal distribution requires a company-managed signing certificate. Never use a personal or committed signing key.
- Generate and test the Android project, ML Kit plugin integration, and APK in CI/device testing before merging to main.

## Rollout boundary

This branch is for the Android client only. It must not modify production database schema, HR sync, existing HOTO business rules, or the current Vercel production deployment. FMRTS and Rider processes remain deferred until the pilot is successful.
