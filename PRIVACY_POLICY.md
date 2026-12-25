# Privacy Policy for XDM

**Last Updated: December 25, 2026**

XDM ("we", "our", or "the app") respects your privacy and is committed to protecting your personal information. This Privacy Policy describes what information is collected, how it is used, and your rights.

## 1. Information Collection and Storage
- **Downloaded Files & URLs:** All download links, file metadata, domain rules, RSS rules, speed profiles, and downloaded content are stored locally on your device in your designated storage directories and local SQLite/preferences storage. We do not transmit your download links, history, or file contents to external proprietary servers.
- **Browser Cookies:** If you use the built-in browser component, cookies and web session data remain in your local browser sandbox.
- **Torrent Data:** BitTorrent peer exchanges, trackers, and DHT interactions communicate directly with decentralized swarm peers to download requested torrent pieces.
- **Encrypted Backups:** Exported backups stay on your device or wherever you explicitly choose to share them. Optional passphrase protection encrypts backup files locally using PBKDF2-HMAC-SHA256 and AES-256-GCM.
- **Remote Web UI (Opt-In):** Disabled by default. When enabled by you in Settings, XDM runs a local HTTP server protected by a random 256-bit Bearer token on `127.0.0.1` (or your local Wi-Fi/LAN if you explicitly enable LAN access). No data leaves your local network.

## 2. Crash Reporting & Diagnostics
- If error telemetry or crash reporting is enabled, anonymized diagnostic information (stack traces, operating system version, error messages) may be sent to our crash reporting system (e.g. Sentry) to help resolve crashes and improve stability. Personally identifiable information (PII) such as passwords, auth tokens, and private paths is scrubbed before transmission.

## 3. Permissions
- **Storage & Media:** Required to save downloaded files and index completed media in the Android MediaStore / Gallery.
- **Notifications:** Used to display real-time download progress, completion notifications, and foreground service status.
- **Network Access:** Required to connect to download sources, RSS feeds, peer swarms, and optional local LAN Web UI access.
- **Battery Optimization Exemption (Optional):** Used to prevent Android OEM power managers from terminating long-running downloads in the background.

## 4. Third-Party Services
The app may query public APIs or services explicitly requested by user actions (such as fetching stream metadata, RSS feeds, or update manifests). Such requests are subject to the privacy policies of those third-party providers.

## 5. Contact
If you have questions regarding this Privacy Policy, please open an issue on the official project repository: [DevEslam1/XDM](https://github.com/DevEslam1/XDM).
