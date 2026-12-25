# XDM / DMX Security Model & Cryptographic Standards

This document describes the cryptographic backup formats, local server isolation, network guards, and release signing controls implemented in XDM.

```text
┌──────────────────────────────────────────────────────────────┐
│                     XDM Security Layers                      │
└──────────────────────────────────────────────────────────────┘
  ├── Encrypted Backup & Restore
  │   ├── BackupRestoreService: PBKDF2-HMAC-SHA256 + AES-256-GCM (AEAD)
  │   └── Legacy XDMCRYPT4: PBKDF2-HMAC-SHA256 (100k) + AES-256-CBC + HMAC-SHA256
  │
  ├── Local HTTP Services Isolation
  │   ├── RemoteApiService: Disabled by default, 256-bit Bearer token,
  │   │   loopback-only unless LAN mode is explicitly enabled, CSP,
  │   │   rate limiting (120 req/min), 64 KB body cap, DNS rebinding guard
  │   └── TorrentStreamingServer: Loopback-only (127.0.0.1), 128-bit
  │       session token in path, canonical path containment (p.isWithin)
  │
  ├── Archive & Network Defenses
  │   ├── PostDownloadProcessor: Zip-Slip / path-traversal containment check
  │   ├── SSRFGuard & RedirectGuard: Scheme & private-network protections
  │   └── UserScript Sandboxing: Blocks unsafe eval() / Function() execution
  │
  └── Release Signing Assurance
      └── Gradle release builds require configured signing credentials; debug keys rejected
```

## 1. Encrypted Backup & Restore (`BackupRestoreService`)
- **Key Derivation**: PBKDF2-HMAC-SHA256 with a cryptographically secure random salt.
- **Authenticated Encryption**: AES-256-GCM with a fresh random nonce per export, providing both confidentiality and tamper detection.
- **Legacy Compatibility**: Older `XDMCRYPT4` backups (PBKDF2 100,000 rounds + AES-256-CBC + Encrypt-then-MAC HMAC-SHA256 with constant-time verification) remain supported.

## 2. Remote Web UI & REST API (`RemoteApiService`)
- **Zero Attack Surface by Default**: Disabled until explicitly toggled on in `Settings → Network → Remote Web UI`.
- **Authentication**: Every `/api/*` endpoint requires a cryptographically random 256-bit `Authorization: Bearer <token>` header validated in constant time.
- **Network Binding**: Binds exclusively to `127.0.0.1` with Host-header DNS-rebinding checks unless the user explicitly enables **Allow Wi-Fi / LAN Access**.
- **Hardening**: Enforces strict `Content-Security-Policy`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Cache-Control: no-store`, 64 KB payload limits, and per-minute rate limiting.

## 3. Torrent Streaming Server (`TorrentStreamingServer`)
- Binds exclusively to `InternetAddress.loopbackIPv4` on an ephemeral port.
- Requires a per-session 128-bit random token in `/stream/<token>/<torrentId>/<fileIndex>`.
- Validates resolved file paths via `p.canonicalize` and `p.isWithin(savePath, candidate)` before reading disk bytes.

## 4. Release Signing Enforcement
- Android Release builds fail fast if `android/key.properties` or signing environment variables are missing, preventing accidental debug-signed release distribution.
- Secrets (`key.properties`, `.jks` keystores, and API tokens) are excluded from Git tracking.
