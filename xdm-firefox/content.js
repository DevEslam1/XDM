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
    const anchor = target.closest('a[href^="magnet:"], a[href^="MAGNET:"]');
    if (!anchor) return;
    const href = anchor.getAttribute("href") || "";
    if (!href.toLowerCase().startsWith("magnet:")) return;

    e.preventDefault();
    e.stopPropagation();

    ext.runtime
      .sendMessage({
        type: "magnetClick",
        url: href,
        referrer: String(window.location.href || "")
      })
      .catch(() => {});
  },
  true
);
