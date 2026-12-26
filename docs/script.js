import { getCacheStorage } from "./lib/github-client.js";
import {
  RELEASE_FETCH_TIMEOUT_MS,
  fetchLatestRelease,
  formatReleasePresentation,
  isSafeDmgAssetName,
} from "./lib/release-resolver.js";
import { fetchRepoStats } from "./lib/repo-stats.js";

const THEME_STORAGE_KEY = "clipster-theme";

function getLocalStorageFallback(win) {
  try {
    if (win && "localStorage" in win) {
      return win.localStorage;
    }
  } catch {
    return null;
  }
  try {
    return typeof localStorage !== "undefined" ? localStorage : null;
  } catch {
    return null;
  }
}

export function effectiveTheme(doc = document, win = window) {
  const explicit = doc.documentElement.getAttribute("data-theme");
  if (explicit === "dark" || explicit === "light") {
    return explicit;
  }
  if (win && typeof win.matchMedia === "function") {
    return win.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  }
  return "light";
}

export function initThemeToggle(deps = {}) {
  const doc = deps.document ?? document;
  const win = deps.window ?? window;
  const storage =
    deps.storage !== undefined ? deps.storage : getLocalStorageFallback(win);
  const themeToggle = doc.getElementById("theme-toggle");

  if (!themeToggle) {
    return;
  }

  themeToggle.addEventListener("click", () => {
    const next = effectiveTheme(doc, win) === "dark" ? "light" : "dark";
    doc.documentElement.setAttribute("data-theme", next);
    if (storage && typeof storage.setItem === "function") {
      try {
        storage.setItem(THEME_STORAGE_KEY, next);
      } catch {
        // Ignore storage errors in restricted browsing contexts.
      }
    }
  });
}

export function initCopyButtons(deps = {}) {
  const doc = deps.document ?? document;
  const nav =
    deps.navigator !== undefined
      ? deps.navigator
      : typeof navigator !== "undefined"
        ? navigator
        : null;
  const setTimer = deps.setTimeout ?? ((fn, ms) => window.setTimeout(fn, ms));
  const clearTimer = deps.clearTimeout ?? ((id) => window.clearTimeout(id));
  const liveRegion =
    deps.liveRegion !== undefined
      ? deps.liveRegion
      : typeof doc.querySelector === "function"
        ? doc.querySelector("[data-live-status]")
        : null;

  function announce(message) {
    if (!liveRegion) {
      return;
    }
    liveRegion.textContent = "";
    liveRegion.textContent = message;
  }

  function resolveCopyText(button) {
    if (button.dataset && button.dataset.copyText) {
      return button.dataset.copyText;
    }
    if (button.dataset && button.dataset.copyTarget && typeof doc.getElementById === "function") {
      const target = doc.getElementById(button.dataset.copyTarget);
      return target ? target.textContent || "" : "";
    }
    return "";
  }

  const buttons = Array.from(doc.querySelectorAll("[data-copy-text], [data-copy-target]"));
  for (const button of buttons) {
    const originalLabel = button.textContent || "Copy";
    let resetTimer = null;

    button.addEventListener("click", async () => {
      const text = resolveCopyText(button);
      if (!text) {
        return;
      }
      if (resetTimer !== null) {
        clearTimer(resetTimer);
      }
      const canCopy =
        nav && nav.clipboard && typeof nav.clipboard.writeText === "function";
      if (!canCopy) {
        button.textContent = "Unavailable";
        button.classList.remove("is-copied");
        announce("Clipboard unavailable");
      } else {
        try {
          await nav.clipboard.writeText(text);
          button.textContent = "Copied";
          button.classList.add("is-copied");
          announce("Copied to clipboard");
        } catch {
          button.textContent = "Failed";
          button.classList.remove("is-copied");
          announce("Copy failed");
        }
      }
      resetTimer = setTimer(() => {
        button.textContent = originalLabel;
        button.classList.remove("is-copied");
        resetTimer = null;
      }, 1600);
    });
  }
}

export function initLightbox(deps = {}) {
  const doc = deps.document ?? document;
  const win = deps.window ?? window;
  const lightbox = doc.getElementById("lightbox");
  const lightboxImg = doc.getElementById("lightbox-img");
  const lightboxClose = doc.getElementById("lightbox-close");
  let activeTrigger = null;

  function openLightbox(trigger) {
    if (!lightbox || !lightboxImg) {
      return;
    }
    const isDark = effectiveTheme(doc, win) === "dark";
    const src = trigger.getAttribute(isDark ? "data-zoom-dark" : "data-zoom-light");
    if (!src) {
      return;
    }
    activeTrigger = trigger;
    lightboxImg.src = src;
    lightboxImg.alt = trigger.getAttribute("data-zoom-alt") || "";
    lightbox.hidden = false;
    if (lightboxClose && typeof lightboxClose.focus === "function") {
      lightboxClose.focus();
    }
  }

  function closeLightbox() {
    if (!lightbox || lightbox.hidden) {
      return;
    }
    lightbox.hidden = true;
    if (lightboxImg) {
      lightboxImg.src = "";
    }
    if (activeTrigger && typeof activeTrigger.focus === "function") {
      activeTrigger.focus();
      activeTrigger = null;
    }
  }

  const triggers = Array.from(doc.querySelectorAll("[data-zoom-dark]"));
  for (const trigger of triggers) {
    trigger.addEventListener("click", () => {
      openLightbox(trigger);
    });
  }

  if (lightboxClose) {
    lightboxClose.addEventListener("click", closeLightbox);
  }

  if (lightbox) {
    lightbox.addEventListener("click", (event) => {
      if (event.target === lightbox) {
        closeLightbox();
      }
    });
  }

  if (typeof doc.addEventListener === "function") {
    doc.addEventListener("keydown", (event) => {
      if (event.key === "Escape") {
        closeLightbox();
      }
    });
  }
}

export async function initLatestRelease(deps = {}) {
  const doc = deps.document ?? document;
  const win = deps.window ?? (typeof window !== "undefined" ? window : null);
  const storage = deps.storage !== undefined ? deps.storage : getCacheStorage(win);
  const fetchImpl = deps.fetch ?? globalThis.fetch;
  const now = deps.now ?? (() => Date.now());
  const setTimer = deps.setTimeout ?? globalThis.setTimeout;
  const clearTimer = deps.clearTimeout ?? globalThis.clearTimeout;
  const AbortControllerImpl = deps.AbortController ?? globalThis.AbortController;
  const timeoutMs = deps.timeoutMs ?? RELEASE_FETCH_TIMEOUT_MS;

  const downloadLinks = Array.from(doc.querySelectorAll("[data-download-link]"));
  const versionBadges = Array.from(doc.querySelectorAll("[data-release-version]"));
  const installDownloadText = doc.getElementById("install-download-text");
  const releaseMeta = doc.getElementById("release-meta");
  const releaseNotesLink = doc.querySelector("[data-release-notes-link]");
  const checksumCode = doc.querySelector("[data-checksum-code]");
  const checksumCopyBtn = doc.querySelector("[data-checksum-copy]");

  function applyRelease(release) {
    for (const link of downloadLinks) {
      link.href = release.downloadUrl;
    }

    if (release.version) {
      for (const badge of versionBadges) {
        badge.textContent = release.version;
        badge.hidden = false;
      }
    }

    const presentation = formatReleasePresentation(release);

    if (installDownloadText) {
      installDownloadText.textContent = presentation.installButtonLabel;
    }

    if (releaseNotesLink) {
      releaseNotesLink.href = presentation.notesUrl;
      releaseNotesLink.textContent = presentation.notesLabel;
    }

    if (releaseMeta) {
      releaseMeta.textContent = presentation.metaText;
    }

    if (isSafeDmgAssetName(release.assetName)) {
      const checksumCmd = `shasum -a 256 -c -- ${release.assetName}.sha256`;
      if (checksumCode) {
        checksumCode.textContent = checksumCmd;
      }
      if (checksumCopyBtn) {
        checksumCopyBtn.dataset.copyText = checksumCmd;
      }
    }
  }

  const release = await fetchLatestRelease({
    storage,
    now,
    fetchImpl,
    setTimeoutImpl: setTimer,
    clearTimeoutImpl: clearTimer,
    AbortControllerImpl,
    timeoutMs,
  });

  if (release && (release.version !== null || release.isDirectDownload)) {
    applyRelease(release);
    return release;
  }

  return null;
}

export async function initRepoStars(deps = {}) {
  const doc = deps.document ?? document;
  const win = deps.window ?? (typeof window !== "undefined" ? window : null);
  const storage = deps.storage !== undefined ? deps.storage : getCacheStorage(win);
  const fetchImpl = deps.fetch ?? globalThis.fetch;
  const now = deps.now ?? (() => Date.now());
  const setTimer = deps.setTimeout ?? globalThis.setTimeout;
  const clearTimer = deps.clearTimeout ?? globalThis.clearTimeout;
  const AbortControllerImpl = deps.AbortController ?? globalThis.AbortController;
  const timeoutMs = deps.timeoutMs ?? RELEASE_FETCH_TIMEOUT_MS;

  const starCountBadges = Array.from(doc.querySelectorAll("[data-star-count]"));

  function applyStats(stats) {
    if (stats.stars <= 0) {
      return;
    }

    const formattedCount = stats.stars.toLocaleString("en-US");
    const unitLabel = stats.stars === 1 ? " star" : " stars";
    for (const badge of starCountBadges) {
      const valueEl =
        typeof badge.querySelector === "function"
          ? badge.querySelector("[data-star-count-value]")
          : null;
      const unitEl =
        typeof badge.querySelector === "function"
          ? badge.querySelector("[data-star-count-unit]")
          : null;
      if (valueEl) {
        valueEl.textContent = formattedCount;
        if (unitEl) {
          unitEl.textContent = unitLabel;
        }
      } else {
        badge.textContent = formattedCount;
      }
      badge.hidden = false;
    }
  }

  const stats = await fetchRepoStats({
    storage,
    now,
    fetchImpl,
    setTimeoutImpl: setTimer,
    clearTimeoutImpl: clearTimer,
    AbortControllerImpl,
    timeoutMs,
  });

  if (stats) {
    applyStats(stats);
    return stats;
  }

  return null;
}

if (typeof document !== "undefined" && typeof window !== "undefined") {
  initThemeToggle();
  initCopyButtons();
  initLightbox();
  initLatestRelease();
  initRepoStars();
}
