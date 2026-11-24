"use strict";

// ── State ──
let enabled = true;
let interceptAll = true;
let interceptedCount = 0;
const XDM_SCHEME = "dmx";

// Recent URL dedup map (url -> timestamp ms) to avoid infinite redirect/intercept loops
const recentDispatches = new Map();
const DEDUP_WINDOW_MS = 2500;
const HELPER_TAB_CLOSE_DELAY_MS = 1600;
const MIN_SELECTIVE_SIZE_BYTES = 2 * 1024 * 1024; // 2 MB when interceptAll is false

const SELECTIVE_EXTENSIONS = [
  ".zip", ".rar", ".7z", ".tar", ".gz", ".tgz", ".bz2", ".xz", ".zst", ".iso",
  ".exe", ".msi", ".dmg", ".pkg", ".deb", ".rpm", ".apk", ".xapk",
  ".mp4", ".mkv", ".webm", ".avi", ".mov", ".flv", ".m4v",
  ".mp3", ".flac", ".wav", ".m4a", ".aac", ".ogg", ".opus",
  ".pdf", ".epub", ".torrent"
];

const SELECTIVE_MIME_PREFIXES = [
  "video/",
  "audio/",
  "application/zip",
  "application/x-rar",
  "application/vnd.rar",
  "application/x-7z",
  "application/gzip",
  "application/x-gzip",
  "application/x-bzip2",
  "application/x-xz",
  "application/x-tar",
  "application/x-iso9660-image",
  "application/x-bittorrent",
  "application/pdf",
  "application/epub+zip",
  "application/vnd.android.package-archive",
  "application/x-msdownload",
  "application/octet-stream"
];

function updateBadge(hasError = false) {
  if (!browser.browserAction) return;
  if (!enabled) {
    browser.browserAction.setBadgeText({ text: "OFF" }).catch(() => {});
    browser.browserAction.setBadgeBackgroundColor({ color: "#6E6E80" }).catch(() => {});
    return;
  }
  if (hasError) {
    browser.browserAction.setBadgeText({ text: "!" }).catch(() => {});
    browser.browserAction.setBadgeBackgroundColor({ color: "#FF5252" }).catch(() => {});
    return;
  }
  browser.browserAction.setBadgeText({ text: "" }).catch(() => {});
}

// Load persisted settings
browser.storage.local
  .get(["xdmEnabled", "interceptAll", "interceptedCount", "lastError"])
  .then((r) => {
    enabled = r.xdmEnabled ?? true;
    interceptAll = r.interceptAll ?? true;
    interceptedCount = typeof r.interceptedCount === "number" ? r.interceptedCount : 0;
    updateBadge(Boolean(r.lastError));
  })
  .catch(() => {});

browser.storage.onChanged.addListener((changes) => {
  if (changes.xdmEnabled) enabled = Boolean(changes.xdmEnabled.newValue);
  if (changes.interceptAll) interceptAll = Boolean(changes.interceptAll.newValue);
  if (changes.interceptedCount && typeof changes.interceptedCount.newValue === "number") {
    interceptedCount = changes.interceptedCount.newValue;
  }
  const hasError = changes.lastError ? Boolean(changes.lastError.newValue) : false;
  updateBadge(hasError);
});

// Helper to determine ignored URL protocols/schemes.
// NOTE: blob:, data:, file:, and filesystem: MUST be ignored because external desktop
// apps cannot read Firefox's origin-scoped in-memory Blobs or local file URLs.
function shouldIgnoreUrl(url) {
  if (!url || typeof url !== "string") return true;
  const lower = url.trim().toLowerCase();
  if (!lower) return true;
  const ignoredPrefixes = [
    "dmx://",
    "blob:",
    "data:",
    "file:",
    "filesystem:",
    "javascript:",
    "vbscript:",
    "about:",
    "chrome://",
    "moz-extension://",
    "chrome-extension://",
    "safari-web-extension://"
  ];
  return ignoredPrefixes.some((prefix) => lower.startsWith(prefix));
}

function extractBaseName(fullPathOrName) {
  if (!fullPathOrName || typeof fullPathOrName !== "string") return "";
  const parts = fullPathOrName.split(/[\\/]/);
  const last = (parts[parts.length - 1] || "").trim();
  return last.replace(/[\x00-\x1F<>:"|?*]/g, "_");
}

function matchesSelectiveRules(downloadItem, url) {
  const lowerUrl = (url || "").toLowerCase().split("?")[0].split("#")[0];
  const lowerFile = extractBaseName(downloadItem.filename || "").toLowerCase();
  const lowerMime = (downloadItem.mime || "").toLowerCase();

  if (lowerUrl.startsWith("magnet:")) return true;
  if (SELECTIVE_EXTENSIONS.some((ext) => lowerUrl.endsWith(ext) || lowerFile.endsWith(ext))) {
    return true;
  }
  if (lowerMime && SELECTIVE_MIME_PREFIXES.some((prefix) => lowerMime.startsWith(prefix))) {
    return true;
  }
  if (typeof downloadItem.totalBytes === "number" && downloadItem.totalBytes >= MIN_SELECTIVE_SIZE_BYTES) {
    return true;
  }
  return false;
}

function isDuplicateDispatch(url) {
  const now = Date.now();
  for (const [key, ts] of recentDispatches.entries()) {
    if (now - ts > DEDUP_WINDOW_MS) {
      recentDispatches.delete(key);
    }
  }
  if (recentDispatches.has(url)) return true;
  recentDispatches.set(url, now);
  if (recentDispatches.size > 200) {
    const firstKey = recentDispatches.keys().next().value;
    recentDispatches.delete(firstKey);
  }
  return false;
}

function recordError(message) {
  browser.storage.local
    .set({
      lastError: String(message || "Could not reach DMX desktop app"),
      lastErrorAt: new Date().toISOString()
    })
    .catch(() => {});
  updateBadge(true);
}

function recordSuccess(isIncognito) {
  if (!isIncognito) {
    interceptedCount += 1;
    browser.storage.local
      .set({ interceptedCount, lastError: "" })
      .catch(() => {});
  } else {
    browser.storage.local.set({ lastError: "" }).catch(() => {});
  }
  updateBadge(false);
}

// ──────────────────────────────────────────────────────────────
// PRIMARY: Intercept browser downloads when enabled
// ──────────────────────────────────────────────────────────────
browser.downloads.onCreated.addListener((downloadItem) => {
  if (!enabled) return;

  // Never leak private-browsing downloads to external history unless explicitly sent
  if (downloadItem.incognito) return;

  const url = downloadItem.finalUrl || downloadItem.url;
  if (shouldIgnoreUrl(url)) return;

  if (!interceptAll && !matchesSelectiveRules(downloadItem, url)) {
    return;
  }

  if (isDuplicateDispatch(url)) return;

  const safeName = extractBaseName(downloadItem.filename || "");
  const referrer = downloadItem.referrer || "";

  // 1. Cancel & erase the browser's duplicate download entry
  browser.downloads
    .cancel(downloadItem.id)
    .catch(() => {})
    .finally(() => {
      browser.downloads.erase({ id: downloadItem.id }).catch(() => {});
    });

  // 2. Dispatch deep link into DMX
  openInXdm(url, safeName, referrer, Boolean(downloadItem.incognito));
});

// ──────────────────────────────────────────────────────────────
// SECONDARY: Intercept magnet: link navigation before it errors
// ──────────────────────────────────────────────────────────────
browser.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (!enabled) return {};
    if (details.incognito) return {};
    if (details.url && details.url.toLowerCase().startsWith("magnet:")) {
      if (!isDuplicateDispatch(details.url)) {
        openInXdm(details.url, "", details.originUrl || "", false);
      }
      return { cancel: true };
    }
    return {};
  },
  { urls: ["<all_urls>"] },
  ["blocking"]
);

// ──────────────────────────────────────────────────────────────
// Listen for messages from content.js & popup.js
// ──────────────────────────────────────────────────────────────
browser.runtime.onMessage.addListener((msg, sender) => {
  if (!msg || typeof msg !== "object") return undefined;

  if (msg.type === "magnetClick" && typeof msg.url === "string") {
    if (!enabled) return Promise.resolve({ ok: false, reason: "disabled" });
    if (sender && sender.tab && sender.tab.incognito) {
      return Promise.resolve({ ok: false, reason: "incognito" });
    }
    if (!msg.url.toLowerCase().startsWith("magnet:")) {
      return Promise.resolve({ ok: false, reason: "invalid_scheme" });
    }
    if (!isDuplicateDispatch(msg.url)) {
      openInXdm(msg.url, "", msg.referrer || "", false);
    }
    return Promise.resolve({ ok: true });
  }

  if (msg.type === "sendUrlToXdm" && typeof msg.url === "string") {
    if (shouldIgnoreUrl(msg.url) && !msg.url.toLowerCase().startsWith("magnet:")) {
      return Promise.resolve({
        ok: false,
        error: "This page URL cannot be downloaded by DMX."
      });
    }
    return openInXdm(msg.url, msg.filename || "", msg.referrer || "", Boolean(msg.incognito));
  }

  if (msg.type === "clearError") {
    browser.storage.local.set({ lastError: "" }).catch(() => {});
    updateBadge(false);
    return Promise.resolve({ ok: true });
  }

  return undefined;
});

// ──────────────────────────────────────────────────────────────
// Build & fire the dmx:// deep link in a self-closing background helper tab
// (never overwrites the user's active tab URL if the desktop app is offline)
// ──────────────────────────────────────────────────────────────
function openInXdm(url, filename, referrer, isIncognito = false) {
  let deepLink = `${XDM_SCHEME}://add?url=${encodeURIComponent(url)}`;
  if (filename) {
    deepLink += `&name=${encodeURIComponent(filename)}`;
  }
  if (referrer && !isIncognito) {
    deepLink += `&referrer=${encodeURIComponent(referrer)}`;
  }
  deepLink += "&source=browser_ext";

  return browser.tabs
    .create({ url: deepLink, active: false })
    .then((createdTab) => {
      recordSuccess(isIncognito);
      if (createdTab && typeof createdTab.id === "number") {
        setTimeout(() => {
          browser.tabs.remove(createdTab.id).catch(() => {});
        }, HELPER_TAB_CLOSE_DELAY_MS);
      }
      return { ok: true };
    })
    .catch((err) => {
      console.warn("[DMX] Could not launch DMX protocol handler:", err);
      recordError(
        "DMX desktop app did not respond to dmx:// link. Ensure DMX is installed and running."
      );
      return {
        ok: false,
        error: "Could not open DMX desktop app. Check that DMX is installed."
      };
    });
}
