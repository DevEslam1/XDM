"use strict";

const ext = typeof browser !== "undefined" ? browser : chrome;

const toggleEnabled = document.getElementById("toggleEnabled");
const toggleAll = document.getElementById("toggleAll");
const rowAll = document.getElementById("rowAll");
const statusText = document.getElementById("statusText");
const counterText = document.getElementById("counterText");
const errorBanner = document.getElementById("errorBanner");
const errorMessage = document.getElementById("errorMessage");
const dismissErrorBtn = document.getElementById("dismissErrorBtn");
const sendTabBtn = document.getElementById("sendTabBtn");

// Hydrate localized strings strictly via textContent (XSS-safe)
function applyI18n() {
  if (!ext.i18n || typeof ext.i18n.getMessage !== "function") return;
  document.querySelectorAll("[data-i18n]").forEach((el) => {
    const key = el.getAttribute("data-i18n");
    if (!key) return;
    const msg = ext.i18n.getMessage(key);
    if (msg) {
      el.textContent = msg;
    }
  });
}

function renderCounter(count) {
  const safeCount = typeof count === "number" && count >= 0 ? count : 0;
  counterText.textContent =
    safeCount === 1
      ? "1 download redirected"
      : `${safeCount} downloads redirected`;
}

function renderError(errStr) {
  const clean = typeof errStr === "string" ? errStr.trim() : "";
  if (clean) {
    errorMessage.textContent = clean;
    errorBanner.hidden = false;
  } else {
    errorMessage.textContent = "";
    errorBanner.hidden = true;
  }
}

function updateStatus(isEnabled, isAll) {
  toggleEnabled.setAttribute("aria-checked", String(isEnabled));
  toggleAll.setAttribute("aria-checked", String(isAll));
  toggleAll.disabled = !isEnabled;
  rowAll.classList.toggle("disabled", !isEnabled);

  if (!isEnabled) {
    statusText.textContent = "DMX: Interception paused";
    statusText.classList.add("status-off");
  } else {
    statusText.textContent = isAll
      ? "DMX: Intercepting all downloads"
      : "DMX: Media & large files only";
    statusText.classList.remove("status-off");
  }
}

applyI18n();

ext.storage.local
  .get(["xdmEnabled", "interceptAll", "interceptedCount", "lastError"])
  .then((r) => {
    const isEnabled = r.xdmEnabled ?? true;
    const isAll = r.interceptAll ?? true;
    toggleEnabled.checked = isEnabled;
    toggleAll.checked = isAll;
    updateStatus(isEnabled, isAll);
    renderCounter(r.interceptedCount ?? 0);
    renderError(r.lastError || "");
  })
  .catch(() => {
    renderError("Unable to read extension storage.");
  });

toggleEnabled.addEventListener("change", () => {
  const isEnabled = toggleEnabled.checked;
  ext.storage.local.set({ xdmEnabled: isEnabled }).catch(() => {});
  updateStatus(isEnabled, toggleAll.checked);
});

toggleAll.addEventListener("change", () => {
  const isAll = toggleAll.checked;
  ext.storage.local.set({ interceptAll: isAll }).catch(() => {});
  updateStatus(toggleEnabled.checked, isAll);
});

dismissErrorBtn.addEventListener("click", () => {
  renderError("");
  ext.runtime.sendMessage({ type: "clearError" }).catch(() => {});
});

sendTabBtn.addEventListener("click", () => {
  sendTabBtn.disabled = true;
  ext.tabs
    .query({ active: true, currentWindow: true })
    .then((tabs) => {
      const activeTab = tabs && tabs[0];
      if (!activeTab || !activeTab.url) {
        renderError("No active tab URL available.");
        return;
      }
      return ext.runtime
        .sendMessage({
          type: "sendUrlToXdm",
          url: activeTab.url,
          filename: "",
          referrer: "",
          incognito: Boolean(activeTab.incognito)
        })
        .then((res) => {
          if (res && res.ok) {
            statusText.textContent = "Sent to DMX!";
            statusText.classList.remove("status-off");
          } else if (res && res.error) {
            renderError(res.error);
          }
        });
    })
    .catch(() => {
      renderError("Could not communicate with DMX background worker.");
    })
    .finally(() => {
      sendTabBtn.disabled = false;
    });
});
