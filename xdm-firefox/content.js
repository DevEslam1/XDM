"use strict";

const ext = typeof browser !== "undefined" ? browser : chrome;
let xdmEnabled = true;
const isIncognitoContext = Boolean(ext.extension && ext.extension.inIncognitoContext);

// Cache xdmEnabled locally so click capture can call e.preventDefault() synchronously.
if (ext.storage && ext.storage.local) {
  ext.storage.local
    .get(["xdmEnabled"])
    .then((r) => {
      xdmEnabled = r.xdmEnabled ?? true;
    })
    .catch(() => {});
}

if (ext.storage && ext.storage.onChanged) {
  ext.storage.onChanged.addListener((changes) => {
    if (changes.xdmEnabled) {
      xdmEnabled = Boolean(changes.xdmEnabled.newValue);
    }
  });
}

// Provides sanitized page context (URL, title, referrer) on request from DMX popup/background.
ext.runtime.onMessage.addListener((msg) => {
  if (msg && msg.type === "getPageContext") {
    return Promise.resolve({
      pageUrl: String(window.location.href || ""),
      pageTitle: String(document.title || ""),
      referrer: String(document.referrer || "")
    });
  }
  return undefined;
});

// Intercept direct magnet: anchor clicks synchronously so Firefox never navigates to
// an unhandled-protocol error page when DMX interception is enabled.
// (Note: blob: and data: links are intentionally left to Firefox so in-memory JS exports work.)
document.addEventListener(
  "click",
  (e) => {
    if (!xdmEnabled || isIncognitoContext) return;
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) {
      return;
    }
    const target = e.target;
    if (!target || typeof target.closest !== "function") return;
    const anchor = target.closest("a[href]");
    if (!anchor) return;
    const href = (anchor.href || anchor.getAttribute("href") || "").trim();
    const lower = href.toLowerCase();
    if (
      !href ||
      lower.startsWith("blob:") ||
      lower.startsWith("data:") ||
      lower.startsWith("javascript:") ||
      lower.startsWith("about:") ||
      lower.startsWith("dmx://")
    ) {
      return;
    }

    if (lower.startsWith("magnet:")) {
      e.preventDefault();
      e.stopPropagation();
      ext.runtime
        .sendMessage({
          type: "magnetClick",
          url: href,
          referrer: String(window.location.href || "")
        })
        .catch(() => {});
      return;
    }

    const DOWNLOAD_EXT_RE = /\.(zip|rar|7z|tar|gz|bz2|xz|iso|dmg|pkg|exe|msi|apk|ipa|deb|rpm|pdf|mp4|mkv|avi|mov|webm|mp3|flac|wav|m4a|torrent)(\?|#|$)/i;
    if (!anchor.hasAttribute("download") && !DOWNLOAD_EXT_RE.test(href)) return;

    const dlAttr = (anchor.getAttribute("download") || "").trim();
    let filename = dlAttr;
    if (!filename) {
      try {
        const seg = new URL(href).pathname.split("/").pop();
        filename = seg ? decodeURIComponent(seg) : "";
      } catch (_) {}
    }

    e.preventDefault();
    e.stopPropagation();
    ext.runtime
      .sendMessage({
        type: "downloadLink",
        url: href,
        filename,
        referer: String(window.location.href || "")
      })
      .catch(() => {});
  },
  true
);
