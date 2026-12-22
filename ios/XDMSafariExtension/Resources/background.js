const browserAPI = typeof browser !== "undefined" ? browser : chrome;

let enabled = true;

browserAPI.storage.local.get("xdmEnabled", (r) => {
  if (r && typeof r.xdmEnabled !== "undefined") {
    enabled = r.xdmEnabled;
  }
});

browserAPI.storage.onChanged.addListener((changes) => {
  if (changes.xdmEnabled) {
    enabled = changes.xdmEnabled.newValue;
  }
});

function shouldIgnoreUrl(url) {
  if (!url || typeof url !== "string") return true;
  const lower = url.trim().toLowerCase();
  const ignoredPrefixes = [
    "dmx://",
    "about:",
    "chrome://",
    "moz-extension://",
    "safari-web-extension://",
    "blob:",
    "data:"
  ];
  return ignoredPrefixes.some(prefix => lower.startsWith(prefix));
}

function openInXdm(url, filename, referer) {
  if (shouldIgnoreUrl(url)) return;
  let deepLink = `dmx://add?url=${encodeURIComponent(url)}`;
  if (filename) {
    deepLink += `&name=${encodeURIComponent(filename)}`;
  }
  if (referer) {
    deepLink += `&referer=${encodeURIComponent(referer)}`;
  }
  deepLink += `&source=browser_ext`;

  // Open the deep link via tabs API, falling back to native extension handler
  browserAPI.tabs.create({ url: deepLink }, () => {
    if (browserAPI.runtime.lastError) {
      console.warn("[XDM] tabs.create error, sending native message fallback");
      try {
        browserAPI.runtime.sendNativeMessage({ openUrl: deepLink });
      } catch (err) {
        console.error("[XDM] Native message error:", err);
      }
    }
  });
}

// ── Intercept Safari downloads where browser.downloads is supported ──
if (browserAPI.downloads && browserAPI.downloads.onCreated) {
  browserAPI.downloads.onCreated.addListener((downloadItem) => {
    if (!enabled) return;

    const url = downloadItem.url || downloadItem.finalUrl;
    if (shouldIgnoreUrl(url)) return;

    console.log("[XDM] Safari download intercept:", url);

    try {
      browserAPI.downloads.cancel(downloadItem.id, () => {});
    } catch (e) {
      console.warn("[XDM] Failed to cancel browser download:", e);
    }

    const referer = downloadItem.referrer || "";
    openInXdm(url, downloadItem.filename || "", referer);
  });
}

// Listen for intercepted download link messages from content script (needed on iOS)
browserAPI.runtime.onMessage.addListener((msg, sender) => {
  if (!enabled || !msg) return;
  if (msg.type === "downloadLink") {
    const referer = msg.referer || (sender && sender.tab && sender.tab.url) || "";
    openInXdm(msg.url, msg.filename || "", referer);
  }
});
