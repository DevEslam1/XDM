const browserAPI = typeof browser !== "undefined" ? browser : chrome;

// Listen for page context requests
browserAPI.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg && msg.type === "getPageContext") {
    sendResponse({
      pageUrl:   window.location.href,
      pageTitle: document.title,
      referrer:  document.referrer,
    });
  }
});

const DOWNLOAD_EXT_RE = /\.(zip|rar|7z|tar|gz|bz2|xz|iso|dmg|pkg|exe|msi|apk|ipa|deb|rpm|pdf|mp4|mkv|avi|mov|webm|mp3|flac|wav|m4a|torrent)(\?|#|$)/i;

function isIgnorableUrl(url) {
  if (!url || typeof url !== "string") return true;
  const lower = url.trim().toLowerCase();
  return (
    lower.startsWith("blob:") ||
    lower.startsWith("data:") ||
    lower.startsWith("javascript:") ||
    lower.startsWith("about:") ||
    lower.startsWith("dmx://")
  );
}

function filenameFromAnchor(a) {
  const attr = a.getAttribute("download");
  if (attr && attr.trim()) return attr.trim();
  try {
    const parsed = new URL(a.href);
    const seg = parsed.pathname.split("/").pop();
    return seg ? decodeURIComponent(seg) : "";
  } catch (e) {
    return "";
  }
}

// Intercept downloadable link clicks (covers iOS Safari where browser.downloads is unavailable)
document.addEventListener("click", (e) => {
  const a = e.target && e.target.closest ? e.target.closest("a[href]") : null;
  if (!a || !a.href) return;
  const href = a.href;
  if (isIgnorableUrl(href)) return;

  const lower = href.toLowerCase();
  const isMagnet = lower.startsWith("magnet:");
  const hasDownloadAttr = a.hasAttribute("download");
  const isDownloadExt = DOWNLOAD_EXT_RE.test(href);

  if (!isMagnet && !hasDownloadAttr && !isDownloadExt) return;

  e.preventDefault();
  e.stopPropagation();
  browserAPI.runtime.sendMessage({
    type: "downloadLink",
    url: href,
    filename: isMagnet ? "" : filenameFromAnchor(a),
    referer: window.location.href,
  });
}, true);
