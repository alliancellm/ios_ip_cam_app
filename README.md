# CamApp — iOS Local-Network IP Security Camera & NVR

**CamApp** is a lightweight Swift / UIKit application that turns an iOS 15.0+ iPhone (TrollStore or rootless jailbreak / palera1n) into a 24/7 **local-network IP security camera and NVR (video recorder)**.

---

## Features

- **Live HLS Streaming:** Low-latency live video via `AVAssetWriter` (`.mpeg4AppleHLS`, fMP4 + H.264) written atomically to `Documents/hls/stream.m3u8`.
- **Single-Encoder MP4 Recording (`shared`):** Reuses the fMP4 fragments produced by the HLS encoder and writes them directly into MP4 recordings — cutting CPU and thermal load roughly in half. A dedicated dual-encoder mode (`separate`) is also available.
- **Front / Rear Camera & Video Profiles:** Configurable 1080p, 720p, 480p, or 288p resolution, 1–30 FPS, hardware NV12 pixel format, and in-flight frame backpressure protection.
- **Thermal & Power Protection:** Automatic screen dimming (tap to restore for 20s), automatic preview hiding to save GPU power, automatic thermal throttling down to `480p @ 15 FPS` under `serious` / `critical` heat, and automatic recovery once cool.
- **Automatic Storage Management:** Retention by days, max storage quota (GB), and low-disk cleanup (<10% free space), plus automatic recovery of interrupted `tmp_*.mp4` files after a crash.
- **Watchdog & Auto-Recovery:** Rebuilds the capture session with exponential backoff if frames stop arriving; optional LaunchDaemon watchdog relaunches the app if it ever exits.
- **Web Dashboard & Loopback API:** Built-in `127.0.0.1:8081` HTTP API (with CSRF `Content-Type` enforcement) served behind Nginx alongside a single-page dark-mode dashboard (**Live**, **Recordings**, **Settings**, **Log**).

---

## Project Structure

```text
.
├── Sources/                         # iOS Swift source files
│   ├── AppDelegate.swift            # App lifecycle, HUD, screen dimming & preview control
│   ├── CameraManager.swift          # AVCaptureSession, front/back camera, FPS & watchdog
│   ├── HLSWriter.swift              # Real-time fMP4 HLS segment and playlist writer
│   ├── FragmentRecorder.swift       # Single-encoder MP4 recorder sharing HLS fragments
│   ├── SegmentRecorder.swift        # Dedicated AVAssetWriter MP4 recorder (separate mode)
│   ├── StorageManager.swift         # Retention, quota & low-disk cleanup + tmp recovery
│   ├── StatusReporter.swift         # status.json telemetry and thermal throttling
│   ├── ApiServer.swift              # Loopback (127.0.0.1:8081) HTTP API server
│   ├── Settings.swift               # UserDefaults schema and value bounds clamping
│   ├── SettingsViewController.swift # In-app settings and log viewer
│   └── Config.swift                 # Directory paths, POSIX date formatting & rotating logger
├── web/
│   └── index.html                   # Single-page web control panel
├── deploy/
│   ├── nginx-cam.conf               # Nginx reverse proxy and HLS/recordings config
│   ├── camapp-watch.sh              # App watchdog script
│   └── com.local.camapp-watch.plist # Rootless LaunchDaemon plist
├── .github/workflows/build.yml      # GitHub Actions macOS IPA build workflow
├── Info.plist                       # App bundle configuration
├── entitlements.plist               # Ad-hoc signing entitlements
└── build.sh                         # Direct swiftc + ldid IPA build script (no .xcodeproj)
```

---

## Building

No `.xcodeproj` is required — the app compiles directly with `swiftc` and signs with `ldid`.

### Via GitHub Actions (Recommended)
1. Go to **Actions → build → Run workflow** in this repository.
2. Download `CamApp.ipa` from the generated `CamApp` artifact.

### Locally on macOS
```bash
brew install ldid
chmod +x build.sh
./build.sh
```
Outputs: `build/CamApp.app` and `build/CamApp.ipa`.

---

## Device Setup (TrollStore / Rootless JB + Nginx)

1. **Install the App:** Install `build/CamApp.ipa` via TrollStore, launch it once, and grant camera permission.
2. **Symlink the Documents Directory:** Copy the app's `Documents` path from the on-screen `log=` line (or the `docRoot` field in `/api/status`) and symlink it for Nginx:
   ```sh
   ln -sfn <app_Documents_directory> /var/jb/var/camroot
   ```
3. **Deploy the Web Dashboard:** Copy `web/index.html` to `/var/jb/var/www/index.html`.
   > **Note:** Safari plays HLS natively. For Chrome, Firefox, or Edge, also place `hls.min.js` at `/var/jb/var/www/hls.min.js`.
4. **Configure Nginx:** Copy `deploy/nginx-cam.conf` to `/var/jb/etc/nginx/conf.d/cam.conf` and reload Nginx. Open `http://<iphone-ip>:8080` from your local network.
   > **Security Note:** Password authentication is commented out by default for local LAN use. Uncomment `auth_basic` in `nginx-cam.conf` if you want HTTP Basic Auth.
5. **24/7 Watchdog Daemon (Optional):** Automatically relaunch CamApp within 20 seconds if it ever exits:
   ```sh
   cp deploy/camapp-watch.sh /var/jb/usr/local/bin/camapp-watch.sh
   chmod +x /var/jb/usr/local/bin/camapp-watch.sh
   cp deploy/com.local.camapp-watch.plist /var/jb/Library/LaunchDaemons/
   launchctl load -w /var/jb/Library/LaunchDaemons/com.local.camapp-watch.plist
   ```

---

## HTTP API (`/api/*`)

Nginx proxies `/api/` to the app's loopback listener (`127.0.0.1:8081`). All `POST` requests require `Content-Type: application/json`.

| Method | Endpoint | Description |
| :--- | :--- | :--- |
| `GET` | `/api/status` | Live status, FPS, bitrate, frame/drop counts, battery, thermal state, disk space, and last error |
| `GET` | `/api/settings` | Returns all settings sections, current values, and descriptions |
| `POST` | `/api/settings` | Validates, clamps, and persists submitted setting keys |
| `POST` | `/api/apply` | Applies updated settings and restarts camera, HLS, and recording |
| `POST` | `/api/reset` | Resets all settings back to defaults |
| `GET` | `/api/recordings?limit=50&offset=0` | Paginated list of recorded MP4 files (newest first) |
| `POST` | `/api/recordings/delete` | Deletes selected files (`{"names": [...]}`) or files older than N days (`{"olderThanDays": N}`) |
| `GET` | `/api/log?n=200` | Returns the last `n` lines of the application log (max 1000) |
