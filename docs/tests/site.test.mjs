import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  DEFAULT_CACHE_TTL_MS,
  DEFAULT_RATE_LIMIT_BACKOFF_MS,
  DEFAULT_STALE_TTL_MS,
  MAX_RATE_LIMIT_BACKOFF_MS,
  RATE_LIMIT_STORAGE_KEY,
  fetchJsonWithTimeout,
  getCacheStorage,
  isRateLimited,
  parseRateLimitBackoffMs,
  readCacheEntry,
  recordRateLimit,
  writeCacheEntry,
} from "../lib/github-client.js";

import {
  REPO_OWNER,
  REPO_NAME,
  RELEASES_FALLBACK_URL,
  RELEASES_LIST_URL,
  RELEASES_API_URL,
  RELEASE_CACHE_KEY,
  RELEASE_CACHE_TTL_MS,
  RELEASE_FETCH_TIMEOUT_MS,
  SAFE_DMG_ASSET_NAME_RE,
  isSafeDmgAssetName,
  isTrustedDownloadUrl,
  sanitizeVersion,
  resolveLatestRelease,
  formatBytes,
  readCachedRelease,
  writeCachedRelease,
  formatReleasePresentation,
} from "../lib/release-resolver.js";

import {
  REPO_API_URL,
  REPO_STATS_CACHE_KEY,
  REPO_STATS_CACHE_TTL_MS,
  readCachedRepoStats,
  resolveRepoStats,
  writeCachedRepoStats,
} from "../lib/repo-stats.js";

import {
  effectiveTheme,
  initCopyButtons,
  initLatestRelease,
  initLightbox,
  initRepoStars,
  initThemeToggle,
} from "../script.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SITE_DIR = path.resolve(__dirname, "..");

function createMemoryStorage() {
  const backing = new Map();
  return {
    backing,
    getItem: (key) => (backing.has(key) ? backing.get(key) : null),
    setItem: (key, value) => backing.set(key, String(value)),
    removeItem: (key) => backing.delete(key),
  };
}

function createClassList(initial = []) {
  const classes = new Set(initial);
  return {
    contains: (name) => classes.has(name),
    add: (name) => classes.add(name),
    remove: (name) => classes.delete(name),
    toggle: (name, force) => {
      const shouldAdd = force === undefined ? !classes.has(name) : Boolean(force);
      if (shouldAdd) {
        classes.add(name);
      } else {
        classes.delete(name);
      }
      return shouldAdd;
    },
  };
}

function createEventTarget() {
  const listeners = new Map();
  return {
    addEventListener(type, fn) {
      if (!listeners.has(type)) {
        listeners.set(type, []);
      }
      listeners.get(type).push(fn);
    },
    async dispatch(type, event = {}) {
      for (const fn of listeners.get(type) || []) {
        await fn(event);
      }
    },
  };
}

function createTimerMock() {
  let nextId = 1;
  const active = new Map();
  return {
    active,
    setTimeout(fn, ms) {
      const id = nextId++;
      active.set(id, { fn, ms });
      return id;
    },
    clearTimeout(id) {
      active.delete(id);
    },
    flushAll() {
      const entries = Array.from(active.entries());
      active.clear();
      for (const [, entry] of entries) {
        entry.fn();
      }
    },
  };
}

function createValidReleasePayload(overrides = {}) {
  return {
    tag_name: "v1.2.0",
    draft: false,
    prerelease: false,
    body: "Long release notes body that should not be cached",
    author: { login: "tsndr", avatar_url: "https://avatars.githubusercontent.com/u/1" },
    html_url: "https://github.com/tsndr/clipster/releases/tag/v1.2.0",
    assets: [
      {
        name: "Clipster-1.2.0.dmg",
        size: 4404019,
        browser_download_url:
          "https://github.com/tsndr/clipster/releases/download/v1.2.0/Clipster-1.2.0.dmg",
      },
    ],
    ...overrides,
  };
}

test("github-client storage selection prefers localStorage and falls back to sessionStorage", () => {
  const local = createMemoryStorage();
  const session = createMemoryStorage();

  assert.equal(getCacheStorage({ localStorage: local, sessionStorage: session }), local);

  const throwingLocal = {
    getItem() {
      throw new Error("denied");
    },
    setItem() {
      throw new Error("denied");
    },
  };
  assert.equal(getCacheStorage({ localStorage: throwingLocal, sessionStorage: session }), session);

  const throwingWindow = {
    get localStorage() {
      throw new Error("SecurityError");
    },
    get sessionStorage() {
      throw new Error("SecurityError");
    },
  };
  assert.equal(getCacheStorage(throwingWindow), null);
  assert.equal(getCacheStorage(null), null);
});

test("github-client rate-limit header parsing, backoff recording, and timeout aborts", async () => {
  const t0 = 1_700_000_000_000;

  assert.equal(parseRateLimitBackoffMs({ "Retry-After": "120" }, t0), 120_000);
  const futureHttpDate = new Date(t0 + 90_000).toUTCString();
  assert.equal(parseRateLimitBackoffMs({ "retry-after": futureHttpDate }, t0), 90_000);

  const resetEpochSec = Math.floor((t0 + 300_000) / 1000);
  assert.equal(
    parseRateLimitBackoffMs(new Headers({ "X-RateLimit-Reset": String(resetEpochSec) }), t0),
    300_000,
  );

  assert.equal(
    parseRateLimitBackoffMs({ "Retry-After": "999999" }, t0),
    MAX_RATE_LIMIT_BACKOFF_MS,
  );
  assert.equal(parseRateLimitBackoffMs(null, t0), DEFAULT_RATE_LIMIT_BACKOFF_MS);
  assert.equal(
    parseRateLimitBackoffMs({ "Retry-After": "invalid" }, t0),
    DEFAULT_RATE_LIMIT_BACKOFF_MS,
  );

  const storage = createMemoryStorage();
  assert.equal(isRateLimited(storage, t0), false);
  assert.equal(recordRateLimit(storage, 60_000, t0), true);
  assert.ok(storage.backing.has(RATE_LIMIT_STORAGE_KEY));
  assert.equal(isRateLimited(storage, t0 + 59_999), true);
  assert.equal(isRateLimited(storage, t0 + 60_000), false);

  writeCacheEntry(storage, "k", { n: 1 }, t0);
  const fresh = readCacheEntry(storage, "k", (v) => v, { now: t0 + 1000 });
  assert.equal(fresh.isFresh, true);
  const stale = readCacheEntry(storage, "k", (v) => v, {
    now: t0 + DEFAULT_CACHE_TTL_MS + 1000,
  });
  assert.equal(stale.isFresh, false);
  const expired = readCacheEntry(storage, "k", (v) => v, {
    now: t0 + DEFAULT_STALE_TTL_MS,
  });
  assert.equal(expired, null);

  const timers = createTimerMock();
  let aborted = false;
  const resultPromise = fetchJsonWithTimeout("https://api.github.com/test", {
    timeoutMs: 500,
    setTimeoutImpl: timers.setTimeout,
    clearTimeoutImpl: timers.clearTimeout,
    fetchImpl: (_url, opts) =>
      new Promise((_resolve, reject) => {
        opts.signal.addEventListener("abort", () => {
          aborted = true;
          reject(new Error("AbortError"));
        });
      }),
  });
  timers.flushAll();
  const result = await resultPromise;
  assert.equal(aborted, true);
  assert.equal(result.ok, false);
  assert.equal(result.status, 0);
  assert.equal(timers.active.size, 0);
});

test("release-resolver constants, strict URL validation, and asset filename validation", () => {
  assert.equal(REPO_OWNER, "tsndr");
  assert.equal(REPO_NAME, "clipster");
  assert.equal(RELEASES_FALLBACK_URL, "https://github.com/tsndr/clipster/releases/latest");
  assert.equal(RELEASES_API_URL, "https://api.github.com/repos/tsndr/clipster/releases/latest");

  assert.equal(
    isTrustedDownloadUrl(
      "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster-1.0.0.dmg",
    ),
    true,
  );
  assert.equal(
    isTrustedDownloadUrl(
      "https://github.com/TSNDR/CLIPSTER/releases/download/v1.0.0/Clipster.dmg",
      "download",
    ),
    true,
  );
  assert.equal(isTrustedDownloadUrl(RELEASES_FALLBACK_URL, "release"), true);
  assert.equal(isTrustedDownloadUrl(RELEASES_LIST_URL, "release"), true);
  assert.equal(
    isTrustedDownloadUrl("https://github.com/tsndr/clipster/releases/tag/v1.2.0", "release"),
    true,
  );

  assert.equal(isTrustedDownloadUrl(RELEASES_FALLBACK_URL, "download"), false);
  assert.equal(
    isTrustedDownloadUrl(
      "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster-1.0.0.dmg",
      "release",
    ),
    false,
  );

  const rejectedUrls = [
    "http://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg",
    "https://evil.github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg",
    "https://github.com.evil.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg",
    "https://github.com/other/clipster/releases/download/v1.0.0/Clipster.dmg",
    "https://user:pass@github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/../v1.0.0/Clipster.dmg",
    "https://github.com/tsndr/clipster/releases/download/%2e%2e/Clipster.dmg",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg?raw=1",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg?",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg#frag",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster.dmg#",
    "https://github.com/tsndr/clipster/releases/",
    "https://github.com/tsndr/clipster/releases/latest/",
    "https://github.com/tsndr/clipster/releases//latest",
    "https://github.com/tsndr/clipster/releases/edit/v1.0.0",
    "https://github.com/tsndr/clipster/releases/tag/v1.0.0/extra",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0",
    "https://github.com/tsndr/clipster/releases/download/v1.0.0/-evil.dmg",
    "javascript:alert(1)",
    "",
    null,
  ];
  for (const url of rejectedUrls) {
    assert.equal(isTrustedDownloadUrl(url), false, `Expected URL to be rejected: ${url}`);
  }

  assert.equal(SAFE_DMG_ASSET_NAME_RE.test("Clipster-1.0.0.dmg"), true);
  assert.equal(isSafeDmgAssetName("Clipster-1.0.0.dmg"), true);
  assert.equal(isSafeDmgAssetName("Clipster_1.2.3.DMG"), true);
  for (const badName of [
    "-Clipster-1.0.0.dmg",
    "--version.dmg",
    ".hidden.dmg",
    "Clipster 1.0.0.dmg",
    "Clipster;rm.dmg",
    "Clipster$(id).dmg",
    "foo..bar.dmg",
    "dir/Clipster.dmg",
    "Clipster-1.0.0.zip",
    "",
    null,
  ]) {
    assert.equal(
      isSafeDmgAssetName(badName),
      false,
      `Expected asset name to be rejected: ${badName}`,
    );
  }
});

test("sanitizeVersion normalizes valid semver tags and rejects invalid tags", () => {
  assert.equal(sanitizeVersion("v1.0.0"), "v1.0.0");
  assert.equal(sanitizeVersion("1.2.3"), "v1.2.3");
  assert.equal(sanitizeVersion("  v1.2.3-beta.1  "), "v1.2.3-beta.1");
  assert.equal(sanitizeVersion("2.0.0-rc.1+build.42"), "v2.0.0-rc.1+build.42");

  for (const invalid of ["v1.0", "v01.2.3", "latest", "v1.0.0<script>", "", null, 123]) {
    assert.equal(sanitizeVersion(invalid), null);
  }
});

test("resolveLatestRelease resolves trusted DMG asset and rejects unsafe assets, drafts, and malformed payloads", () => {
  const payload = createValidReleasePayload({
    assets: [
      {
        name: "update.json",
        size: 512,
        browser_download_url:
          "https://github.com/tsndr/clipster/releases/download/v1.2.0/update.json",
      },
      {
        name: "-evil-flag.dmg",
        size: 1000,
        browser_download_url:
          "https://github.com/tsndr/clipster/releases/download/v1.2.0/-evil-flag.dmg",
      },
      {
        name: "Clipster-1.2.0.dmg",
        size: 4404019,
        browser_download_url:
          "https://github.com/tsndr/clipster/releases/download/v1.2.0/Clipster-1.2.0.dmg",
      },
    ],
  });

  assert.deepEqual(resolveLatestRelease(payload), {
    version: "v1.2.0",
    downloadUrl:
      "https://github.com/tsndr/clipster/releases/download/v1.2.0/Clipster-1.2.0.dmg",
    releaseUrl: "https://github.com/tsndr/clipster/releases/tag/v1.2.0",
    assetName: "Clipster-1.2.0.dmg",
    sizeBytes: 4404019,
    isDirectDownload: true,
  });

  const untrustedPayload = createValidReleasePayload({
    html_url: "https://evil.example.com/release",
    assets: [
      {
        name: "Clipster-1.2.0.dmg",
        size: 4404019,
        browser_download_url: "https://evil.example.com/Clipster-1.2.0.dmg",
      },
      {
        name: "Clipster-js.dmg",
        size: 1000,
        browser_download_url: "javascript:alert(1)",
      },
    ],
  });
  assert.deepEqual(resolveLatestRelease(untrustedPayload), {
    version: "v1.2.0",
    downloadUrl: RELEASES_FALLBACK_URL,
    releaseUrl: RELEASES_FALLBACK_URL,
    assetName: null,
    sizeBytes: null,
    isDirectDownload: false,
  });

  const draft = resolveLatestRelease(createValidReleasePayload({ draft: true }));
  const prerelease = resolveLatestRelease(createValidReleasePayload({ prerelease: true }));
  for (const rejected of [draft, prerelease, resolveLatestRelease(null), resolveLatestRelease({})]) {
    assert.deepEqual(rejected, {
      version: null,
      downloadUrl: RELEASES_FALLBACK_URL,
      releaseUrl: RELEASES_FALLBACK_URL,
      assetName: null,
      sizeBytes: null,
      isDirectDownload: false,
    });
  }
});

test("formatBytes and formatReleasePresentation format values cleanly", () => {
  assert.equal(formatBytes(512), "512 B");
  assert.equal(formatBytes(1536), "1.5 KB");
  assert.equal(formatBytes(4404019), "4.2 MB");
  assert.equal(formatBytes(1073741824), "1.0 GB");
  for (const invalid of [0, -100, NaN, Infinity, "4096", null]) {
    assert.equal(formatBytes(invalid), null);
  }

  assert.deepEqual(
    formatReleasePresentation({
      version: "v1.0.0",
      downloadUrl:
        "https://github.com/tsndr/clipster/releases/download/v1.0.0/Clipster-1.0.0.dmg",
      releaseUrl: "https://github.com/tsndr/clipster/releases/tag/v1.0.0",
      assetName: "Clipster-1.0.0.dmg",
      sizeBytes: 4404019,
      isDirectDownload: true,
    }),
    {
      installButtonLabel: "Download DMG",
      metaText: "v1.0.0 · 4.2 MB · Universal DMG · macOS 14.0+",
      notesUrl: "https://github.com/tsndr/clipster/releases/tag/v1.0.0",
      notesLabel: "Release notes",
    },
  );

  assert.deepEqual(
    formatReleasePresentation({
      version: null,
      downloadUrl: RELEASES_FALLBACK_URL,
      releaseUrl: RELEASES_FALLBACK_URL,
      assetName: null,
      sizeBytes: null,
      isDirectDownload: false,
    }),
    {
      installButtonLabel: "View on GitHub Releases",
      metaText: "GitHub Releases · macOS 14.0+",
      notesUrl: RELEASES_LIST_URL,
      notesLabel: "All releases",
    },
  );
});

test("release cache stores only minimal sanitized fields, enforces TTL/stale window, and re-validates on read", () => {
  assert.equal(RELEASE_CACHE_TTL_MS, 10 * 60 * 1000);
  assert.equal(RELEASE_FETCH_TIMEOUT_MS, 6000);

  const storage = createMemoryStorage();
  const payload = createValidReleasePayload();
  const t0 = 1_700_000_000_000;

  assert.equal(writeCachedRelease(storage, payload, t0), true);
  const rawStored = storage.getItem(RELEASE_CACHE_KEY);
  assert.ok(rawStored);
  assert.doesNotMatch(rawStored, /Long release notes body/);
  assert.doesNotMatch(rawStored, /avatar_url/);

  const parsedStored = JSON.parse(rawStored);
  assert.deepEqual(Object.keys(parsedStored.data).sort(), [
    "assetName",
    "downloadUrl",
    "isDirectDownload",
    "releaseUrl",
    "sizeBytes",
    "version",
  ]);

  const fresh = readCachedRelease(storage, t0 + 60_000);
  assert.equal(fresh.version, "v1.2.0");
  assert.equal(fresh.isDirectDownload, true);

  assert.equal(readCachedRelease(storage, t0 + RELEASE_CACHE_TTL_MS), null);
  assert.equal(
    readCachedRelease(storage, t0 + RELEASE_CACHE_TTL_MS, RELEASE_CACHE_TTL_MS, {
      allowStale: true,
    }).version,
    "v1.2.0",
  );
  assert.equal(readCachedRelease(storage, t0 - 1), null);

  storage.setItem(
    RELEASE_CACHE_KEY,
    JSON.stringify({
      fetchedAt: t0,
      data: {
        version: null,
        downloadUrl: "https://evil.example.com/bad.dmg",
        releaseUrl: "https://evil.example.com/release",
        assetName: "bad.dmg",
        sizeBytes: 100,
        isDirectDownload: true,
      },
    }),
  );
  assert.equal(readCachedRelease(storage, t0 + 1000), null);
});

test("initThemeToggle toggles theme attribute and persists to storage", async () => {
  const attrs = new Map();
  const button = createEventTarget();
  const doc = {
    documentElement: {
      getAttribute: (k) => (attrs.has(k) ? attrs.get(k) : null),
      setAttribute: (k, v) => attrs.set(k, v),
    },
    getElementById: (id) => (id === "theme-toggle" ? button : null),
  };
  const win = { matchMedia: () => ({ matches: true }) };
  const storage = createMemoryStorage();

  assert.equal(effectiveTheme(doc, win), "dark");
  initThemeToggle({ document: doc, window: win, storage });

  await button.dispatch("click");
  assert.equal(attrs.get("data-theme"), "light");
  assert.equal(storage.getItem("clipster-theme"), "light");

  await button.dispatch("click");
  assert.equal(attrs.get("data-theme"), "dark");
  assert.equal(storage.getItem("clipster-theme"), "dark");
});

test("initCopyButtons handles data-copy-text, data-copy-target, failure, unavailable clipboard, and timer reset", async () => {
  function makeButton(dataset) {
    const target = createEventTarget();
    return {
      ...target,
      textContent: "Copy",
      dataset,
      classList: createClassList(),
    };
  }

  {
    const btnText = makeButton({ copyText: "shasum -a 256 -c -- Clipster-1.2.0.dmg.sha256" });
    const btnTarget = makeButton({ copyTarget: "install-code" });
    const codeEl = { textContent: "git clone https://github.com/tsndr/clipster.git" };
    const liveRegion = { textContent: "" };
    const timers = createTimerMock();
    const written = [];

    initCopyButtons({
      document: {
        querySelector: (sel) => (sel === "[data-live-status]" ? liveRegion : null),
        querySelectorAll: () => [btnText, btnTarget],
        getElementById: (id) => (id === "install-code" ? codeEl : null),
      },
      navigator: {
        clipboard: {
          async writeText(text) {
            written.push(text);
          },
        },
      },
      setTimeout: timers.setTimeout,
      clearTimeout: timers.clearTimeout,
    });

    await btnText.dispatch("click");
    assert.deepEqual(written, ["shasum -a 256 -c -- Clipster-1.2.0.dmg.sha256"]);
    assert.equal(btnText.textContent, "Copied");
    assert.equal(btnText.classList.contains("is-copied"), true);
    assert.equal(liveRegion.textContent, "Copied to clipboard");

    const firstTimerId = Array.from(timers.active.keys())[0];
    await btnText.dispatch("click");
    assert.equal(timers.active.has(firstTimerId), false);

    await btnTarget.dispatch("click");
    assert.equal(written[written.length - 1], "git clone https://github.com/tsndr/clipster.git");

    timers.flushAll();
    assert.equal(btnText.textContent, "Copy");
    assert.equal(btnText.classList.contains("is-copied"), false);
    assert.equal(btnTarget.textContent, "Copy");
  }

  {
    const btn = makeButton({ copyText: "cmd" });
    const liveRegion = { textContent: "" };
    const timers = createTimerMock();

    initCopyButtons({
      document: {
        querySelector: () => liveRegion,
        querySelectorAll: () => [btn],
      },
      navigator: {
        clipboard: {
          async writeText() {
            throw new Error("NotAllowedError");
          },
        },
      },
      setTimeout: timers.setTimeout,
      clearTimeout: timers.clearTimeout,
    });

    await btn.dispatch("click");
    assert.equal(btn.textContent, "Failed");
    assert.equal(liveRegion.textContent, "Copy failed");
    timers.flushAll();
    assert.equal(btn.textContent, "Copy");
  }

  {
    const btn = makeButton({ copyText: "cmd" });
    const liveRegion = { textContent: "" };
    const timers = createTimerMock();

    initCopyButtons({
      document: {
        querySelector: () => liveRegion,
        querySelectorAll: () => [btn],
      },
      navigator: {},
      setTimeout: timers.setTimeout,
      clearTimeout: timers.clearTimeout,
    });

    await btn.dispatch("click");
    assert.equal(btn.textContent, "Unavailable");
    assert.equal(liveRegion.textContent, "Clipboard unavailable");
    timers.flushAll();
    assert.equal(btn.textContent, "Copy");
  }
});

test("initLightbox opens themed screenshot and closes on Escape", async () => {
  const docTarget = createEventTarget();
  const lightbox = { ...createEventTarget(), hidden: true };
  const lightboxImg = { src: "", alt: "" };
  let closeFocused = false;
  const lightboxClose = {
    ...createEventTarget(),
    focus() {
      closeFocused = true;
    },
  };
  let triggerFocused = false;
  const trigger = {
    ...createEventTarget(),
    getAttribute(name) {
      if (name === "data-zoom-dark") return "assets/history-popup-dark.png";
      if (name === "data-zoom-light") return "assets/history-popup-light.png";
      if (name === "data-zoom-alt") return "Clipster popup";
      return null;
    },
    focus() {
      triggerFocused = true;
    },
  };

  const doc = {
    ...docTarget,
    documentElement: { getAttribute: () => "dark" },
    getElementById(id) {
      if (id === "lightbox") return lightbox;
      if (id === "lightbox-img") return lightboxImg;
      if (id === "lightbox-close") return lightboxClose;
      return null;
    },
    querySelectorAll: (sel) => (sel === "[data-zoom-dark]" ? [trigger] : []),
  };

  initLightbox({ document: doc, window: { matchMedia: () => ({ matches: false }) } });

  await trigger.dispatch("click");
  assert.equal(lightbox.hidden, false);
  assert.equal(lightboxImg.src, "assets/history-popup-dark.png");
  assert.equal(lightboxImg.alt, "Clipster popup");
  assert.equal(closeFocused, true);

  await docTarget.dispatch("keydown", { key: "Escape" });
  assert.equal(lightbox.hidden, true);
  assert.equal(lightboxImg.src, "");
  assert.equal(triggerFocused, true);
});

test("initLatestRelease handles cache hit, fetch success, stale fallback, 403/429 backoff, timeout abort, malformed 200, and filename validation", async () => {
  function createReleaseDom() {
    const downloadLinks = [
      { href: RELEASES_FALLBACK_URL },
      { href: RELEASES_FALLBACK_URL },
      { href: RELEASES_FALLBACK_URL },
    ];
    const versionBadges = [
      { textContent: "", hidden: true },
      { textContent: "", hidden: true },
    ];
    const installDownloadText = { textContent: "Download for macOS" };
    const releaseMeta = { textContent: "GitHub Releases · macOS 14.0+" };
    const releaseNotesLink = { href: RELEASES_LIST_URL, textContent: "All releases" };
    const checksumCode = { textContent: "shasum -a 256 -c -- Clipster-<version>.dmg.sha256" };
    const checksumCopyBtn = {
      dataset: { copyText: "shasum -a 256 -c -- Clipster-<version>.dmg.sha256" },
    };

    const doc = {
      querySelectorAll(sel) {
        if (sel === "[data-download-link]") return downloadLinks;
        if (sel === "[data-release-version]") return versionBadges;
        return [];
      },
      querySelector(sel) {
        if (sel === "[data-release-notes-link]") return releaseNotesLink;
        if (sel === "[data-checksum-code]") return checksumCode;
        if (sel === "[data-checksum-copy]") return checksumCopyBtn;
        return null;
      },
      getElementById(id) {
        if (id === "install-download-text") return installDownloadText;
        if (id === "release-meta") return releaseMeta;
        return null;
      },
    };
    return {
      doc,
      downloadLinks,
      versionBadges,
      installDownloadText,
      releaseMeta,
      releaseNotesLink,
      checksumCode,
      checksumCopyBtn,
    };
  }

  const t0 = 1_700_000_000_000;

  // 1. Fetch success + checksum uses `--`
  {
    const dom = createReleaseDom();
    const storage = createMemoryStorage();
    let fetchCalls = 0;
    await initLatestRelease({
      document: dom.doc,
      storage,
      now: () => t0,
      fetch: async () => {
        fetchCalls++;
        return {
          ok: true,
          status: 200,
          headers: new Headers(),
          json: async () => createValidReleasePayload(),
        };
      },
    });
    assert.equal(fetchCalls, 1);
    for (const link of dom.downloadLinks) {
      assert.equal(
        link.href,
        "https://github.com/tsndr/clipster/releases/download/v1.2.0/Clipster-1.2.0.dmg",
      );
    }
    for (const badge of dom.versionBadges) {
      assert.equal(badge.textContent, "v1.2.0");
      assert.equal(badge.hidden, false);
    }
    assert.equal(dom.installDownloadText.textContent, "Download DMG");
    assert.equal(dom.releaseMeta.textContent, "v1.2.0 · 4.2 MB · Universal DMG · macOS 14.0+");
    assert.equal(dom.releaseNotesLink.href, "https://github.com/tsndr/clipster/releases/tag/v1.2.0");
    assert.equal(dom.releaseNotesLink.textContent, "Release notes");
    assert.equal(dom.checksumCode.textContent, "shasum -a 256 -c -- Clipster-1.2.0.dmg.sha256");
    assert.equal(
      dom.checksumCopyBtn.dataset.copyText,
      "shasum -a 256 -c -- Clipster-1.2.0.dmg.sha256",
    );

    // 2. Fresh cache hit does not call fetch
    const dom2 = createReleaseDom();
    await initLatestRelease({
      document: dom2.doc,
      storage,
      now: () => t0 + 60_000,
      fetch: async () => {
        fetchCalls++;
        throw new Error("should not fetch on fresh cache");
      },
    });
    assert.equal(fetchCalls, 1);
    assert.equal(dom2.versionBadges[0].textContent, "v1.2.0");

    // 3. Stale fallback when offline/network fails (within 24h)
    const dom3 = createReleaseDom();
    await initLatestRelease({
      document: dom3.doc,
      storage,
      now: () => t0 + RELEASE_CACHE_TTL_MS + 60_000,
      fetch: async () => {
        fetchCalls++;
        throw new Error("Network offline");
      },
    });
    assert.equal(fetchCalls, 2);
    assert.equal(dom3.versionBadges[0].textContent, "v1.2.0");
    assert.equal(dom3.installDownloadText.textContent, "Download DMG");
  }

  // 4. 403 / 429 rate-limit backoff records backoff and skips network during backoff window
  {
    const dom = createReleaseDom();
    const storage = createMemoryStorage();
    writeCachedRelease(storage, createValidReleasePayload({ tag_name: "v1.1.0" }), t0);

    let fetchCalls = 0;
    const tStale = t0 + RELEASE_CACHE_TTL_MS + 5000;
    await initLatestRelease({
      document: dom.doc,
      storage,
      now: () => tStale,
      fetch: async () => {
        fetchCalls++;
        return {
          ok: false,
          status: 429,
          headers: new Headers({ "Retry-After": "180" }),
        };
      },
    });
    assert.equal(fetchCalls, 1);
    assert.equal(dom.versionBadges[0].textContent, "v1.1.0");

    const dom2 = createReleaseDom();
    await initLatestRelease({
      document: dom2.doc,
      storage,
      now: () => tStale + 30_000,
      fetch: async () => {
        fetchCalls++;
        throw new Error("should be skipped during backoff");
      },
    });
    assert.equal(fetchCalls, 1);
    assert.equal(dom2.versionBadges[0].textContent, "v1.1.0");

    const storage403 = createMemoryStorage();
    let calls403 = 0;
    const resetEpoch = Math.floor((t0 + 240_000) / 1000);
    const res403 = await initLatestRelease({
      document: createReleaseDom().doc,
      storage: storage403,
      now: () => t0,
      fetch: async () => {
        calls403++;
        return {
          ok: false,
          status: 403,
          headers: new Headers({ "X-RateLimit-Reset": String(resetEpoch) }),
        };
      },
    });
    assert.equal(res403, null);
    assert.equal(calls403, 1);
    await initLatestRelease({
      document: createReleaseDom().doc,
      storage: storage403,
      now: () => t0 + 60_000,
      fetch: async () => {
        calls403++;
        throw new Error("should skip fetch during 403 backoff");
      },
    });
    assert.equal(calls403, 1);
  }

  // 5. Timeout abort preserves static fallback
  {
    const dom = createReleaseDom();
    const storage = createMemoryStorage();
    const timers = createTimerMock();
    let aborted = false;

    const p = initLatestRelease({
      document: dom.doc,
      storage,
      now: () => t0,
      timeoutMs: 100,
      setTimeout: timers.setTimeout,
      clearTimeout: timers.clearTimeout,
      fetch: (_url, opts) =>
        new Promise((_resolve, reject) => {
          opts.signal.addEventListener("abort", () => {
            aborted = true;
            reject(new Error("AbortError"));
          });
        }),
    });
    timers.flushAll();
    const res = await p;
    assert.equal(aborted, true);
    assert.equal(res, null);
    assert.equal(dom.installDownloadText.textContent, "Download for macOS");
  }

  // 6. Malformed or draft 200 payload does NOT clobber static download button label
  {
    for (const badPayload of [{}, { draft: true, tag_name: "v2.0.0" }, { tag_name: "invalid" }]) {
      const dom = createReleaseDom();
      const storage = createMemoryStorage();
      const res = await initLatestRelease({
        document: dom.doc,
        storage,
        now: () => t0,
        fetch: async () => ({
          ok: true,
          status: 200,
          headers: new Headers(),
          json: async () => badPayload,
        }),
      });
      assert.equal(res, null);
      assert.equal(dom.installDownloadText.textContent, "Download for macOS");
      assert.equal(dom.downloadLinks[0].href, RELEASES_FALLBACK_URL);
      assert.equal(dom.versionBadges[0].hidden, true);
    }
  }

  // 7. Unsafe asset filename (leading dash) is rejected and does not overwrite checksum command
  {
    const dom = createReleaseDom();
    const storage = createMemoryStorage();
    await initLatestRelease({
      document: dom.doc,
      storage,
      now: () => t0,
      fetch: async () => ({
        ok: true,
        status: 200,
        headers: new Headers(),
        json: async () =>
          createValidReleasePayload({
            assets: [
              {
                name: "-evil.dmg",
                size: 1234,
                browser_download_url:
                  "https://github.com/tsndr/clipster/releases/download/v1.2.0/-evil.dmg",
              },
            ],
          }),
      }),
    });
    assert.equal(
      dom.checksumCode.textContent,
      "shasum -a 256 -c -- Clipster-<version>.dmg.sha256",
    );
    assert.equal(dom.installDownloadText.textContent, "View on GitHub Releases");
  }
});

test("repo-stats validates payloads and stores minimal cache", () => {
  assert.equal(REPO_API_URL, "https://api.github.com/repos/tsndr/clipster");
  assert.equal(REPO_STATS_CACHE_TTL_MS, 10 * 60 * 1000);

  assert.deepEqual(resolveRepoStats({ stargazers_count: 0 }), { stars: 0 });
  assert.deepEqual(resolveRepoStats({ stargazers_count: 42 }), { stars: 42 });
  for (const invalid of [
    null,
    undefined,
    [],
    {},
    { stargazers_count: -1 },
    { stargazers_count: 1.5 },
  ]) {
    assert.equal(resolveRepoStats(invalid), null);
  }

  const storage = createMemoryStorage();
  const t0 = 1_700_000_000_000;
  assert.equal(
    writeCachedRepoStats(storage, { stargazers_count: 33, description: "Extra raw field" }, t0),
    true,
  );
  const rawStored = storage.getItem(REPO_STATS_CACHE_KEY);
  assert.doesNotMatch(rawStored, /Extra raw field/);
  assert.deepEqual(JSON.parse(rawStored).data, { stars: 33 });
  assert.deepEqual(readCachedRepoStats(storage, t0 + 60_000), { stars: 33 });
  assert.equal(readCachedRepoStats(storage, t0 + REPO_STATS_CACHE_TTL_MS), null);
});

test("initRepoStars handles 0 stars, singular/plural formatting, and fresh cache hits", async () => {
  function createStarsDom() {
    const valueEl = { textContent: "" };
    const unitEl = { textContent: " stars" };
    const starBadge = {
      hidden: true,
      textContent: "",
      querySelector(sel) {
        if (sel === "[data-star-count-value]") return valueEl;
        if (sel === "[data-star-count-unit]") return unitEl;
        return null;
      },
    };
    const doc = {
      querySelectorAll: (sel) => (sel === "[data-star-count]" ? [starBadge] : []),
    };
    return { doc, starBadge, valueEl, unitEl };
  }

  const t0 = 1_700_000_000_000;

  // 0 stars keeps badge hidden
  {
    const dom = createStarsDom();
    const storage = createMemoryStorage();
    await initRepoStars({
      document: dom.doc,
      storage,
      now: () => t0,
      fetch: async () => ({
        ok: true,
        status: 200,
        headers: new Headers(),
        json: async () => ({ stargazers_count: 0 }),
      }),
    });
    assert.equal(dom.starBadge.hidden, true);
  }

  // 1 star uses singular unit
  {
    const dom = createStarsDom();
    const storage = createMemoryStorage();
    await initRepoStars({
      document: dom.doc,
      storage,
      now: () => t0,
      fetch: async () => ({
        ok: true,
        status: 200,
        headers: new Headers(),
        json: async () => ({ stargazers_count: 1 }),
      }),
    });
    assert.equal(dom.starBadge.hidden, false);
    assert.equal(dom.valueEl.textContent, "1");
    assert.equal(dom.unitEl.textContent, " star");
  }

  // Multi-thousand count formats with commas and uses fresh cache on second load
  {
    const dom = createStarsDom();
    const storage = createMemoryStorage();
    let fetchCalls = 0;
    await initRepoStars({
      document: dom.doc,
      storage,
      now: () => t0,
      fetch: async () => {
        fetchCalls++;
        return {
          ok: true,
          status: 200,
          headers: new Headers(),
          json: async () => ({ stargazers_count: 1250 }),
        };
      },
    });
    assert.equal(fetchCalls, 1);
    assert.equal(dom.starBadge.hidden, false);
    assert.equal(dom.valueEl.textContent, "1,250");
    assert.equal(dom.unitEl.textContent, " stars");

    const dom2 = createStarsDom();
    await initRepoStars({
      document: dom2.doc,
      storage,
      now: () => t0 + 30_000,
      fetch: async () => {
        fetchCalls++;
        throw new Error("should use cache");
      },
    });
    assert.equal(fetchCalls, 1);
    assert.equal(dom2.valueEl.textContent, "1,250");
    assert.equal(dom2.starBadge.hidden, false);
  }
});

test("site static security, integrity, and release hook checks", () => {
  const indexPath = path.join(SITE_DIR, "index.html");
  const html = fs.readFileSync(indexPath, "utf8");

  const localRefs = new Set();
  const refPattern = /(?:src|href|srcset)\s*=\s*["']([^"']+)["']/gi;
  for (const match of html.matchAll(refPattern)) {
    const rawValue = match[1];
    for (const part of rawValue.split(",")) {
      const candidate = part.trim().split(/\s+/)[0];
      if (
        !candidate ||
        candidate.startsWith("#") ||
        candidate.startsWith("http://") ||
        candidate.startsWith("https://") ||
        candidate.startsWith("//") ||
        candidate.startsWith("mailto:") ||
        candidate.startsWith("data:")
      ) {
        continue;
      }
      localRefs.add(candidate.replace(/^\.\//, "").split(/[?#]/, 1)[0]);
    }
  }
  assert.ok(localRefs.has("styles.css"), "Expected styles.css reference");
  assert.ok(localRefs.has("script.js"), "Expected script.js reference");
  assert.ok(localRefs.has("theme-init.js"), "Expected theme-init.js reference");
  assert.ok(localRefs.has("lib/github-client.js"), "Expected lib/github-client.js preload");
  assert.ok(localRefs.has("lib/release-resolver.js"), "Expected lib/release-resolver.js preload");
  assert.ok(localRefs.has("lib/repo-stats.js"), "Expected lib/repo-stats.js preload");

  for (const relPath of localRefs) {
    const resolved = path.resolve(SITE_DIR, relPath);
    assert.ok(
      resolved.startsWith(SITE_DIR + path.sep),
      `Local reference escapes docs directory: ${relPath}`,
    );
    assert.ok(fs.existsSync(resolved), `Missing referenced local file: ${relPath}`);
  }

  assert.match(
    html,
    /<meta\s+http-equiv="Content-Security-Policy"\s+content="default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src https:\/\/api\.github\.com; base-uri 'none'; form-action 'none';"\s*\/>/,
    "Missing strict Content-Security-Policy meta tag",
  );
  assert.match(
    html,
    /<meta\s+name="referrer"\s+content="strict-origin-when-cross-origin"\s*\/>/,
    "Missing referrer policy meta tag",
  );

  const inlineScripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>/gi)];
  assert.equal(inlineScripts.length, 0, "Inline <script> tags violate strict script-src 'self'");

  const inlineStyles = [...html.matchAll(/\sstyle\s*=\s*["']/gi)];
  assert.equal(inlineStyles.length, 0, "Inline style attributes violate strict style-src 'self'");

  const externalScripts = [...html.matchAll(/<script\b[^>]*\bsrc\s*=\s*["'](?:https?:|\/\/)/gi)];
  assert.equal(externalScripts.length, 0, "External script tags are forbidden");

  const linkTags = [...html.matchAll(/<link\b[^>]*>/gi)].map((m) => m[0]);
  const externalCdnLinks = linkTags.filter((tag) => {
    const hasExternalHref = /\bhref\s*=\s*["'](?:https?:|\/\/)/i.test(tag);
    const isCanonical = /\brel\s*=\s*["']canonical["']/i.test(tag);
    return hasExternalHref && !isCanonical;
  });
  assert.equal(externalCdnLinks.length, 0, "External CDN link tags are forbidden");

  for (const match of html.matchAll(/<a\b[^>]*\btarget\s*=\s*["']_blank["'][^>]*>/gi)) {
    const tag = match[0];
    assert.match(
      tag,
      /\brel\s*=\s*["'][^"']*\bnoopener\b[^"']*\bnoreferrer\b[^"']*["']/i,
      `target="_blank" link missing rel="noopener noreferrer": ${tag}`,
    );
  }

  const downloadLinks = [...html.matchAll(/<a\b[^>]*\bdata-download-link\b[^>]*>/gi)];
  assert.ok(downloadLinks.length >= 2, "Expected download links in hero and install sections");
  for (const match of downloadLinks) {
    assert.match(
      match[0],
      /href="https:\/\/github\.com\/tsndr\/clipster\/releases\/latest"/,
      `Download link must fall back to latest GitHub release: ${match[0]}`,
    );
  }

  const starBadges = [...html.matchAll(/\bdata-star-count(?=[\s>])/g)];
  assert.equal(starBadges.length, 2, "Expected star count badges in header and hero");
  assert.match(html, /\brole="status"\s+aria-live="polite"/, "Missing polite live region");
  assert.match(html, /shasum -a 256 -c -- /, "Checksum command should include -- end-of-options");
  assert.doesNotMatch(html, /\u2014/, "Em dash found in docs/index.html");

  const jsFiles = [
    ...fs
      .readdirSync(SITE_DIR)
      .filter((f) => f.endsWith(".js"))
      .map((f) => path.join(SITE_DIR, f)),
    ...fs
      .readdirSync(path.join(SITE_DIR, "lib"))
      .filter((f) => f.endsWith(".js"))
      .map((f) => path.join(SITE_DIR, "lib", f)),
  ];
  assert.ok(jsFiles.length >= 4, "Expected docs/*.js and docs/lib/*.js files");
  for (const filePath of jsFiles) {
    const source = fs.readFileSync(filePath, "utf8");
    assert.doesNotMatch(
      source,
      /\b(?:innerHTML|outerHTML|insertAdjacentHTML)\b/,
      `Unsafe HTML sink found in ${path.relative(SITE_DIR, filePath)}`,
    );
    assert.doesNotMatch(
      source,
      /\u2014/,
      `Em dash found in ${path.relative(SITE_DIR, filePath)}`,
    );
  }

  const css = fs.readFileSync(path.join(SITE_DIR, "styles.css"), "utf8");
  assert.doesNotMatch(css, /\u2014/, "Em dash found in docs/styles.css");
});
