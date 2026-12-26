(function () {
  var root = document.documentElement;
  var themeToggle = document.getElementById("theme-toggle");

  function effectiveTheme() {
    var explicit = root.getAttribute("data-theme");
    if (explicit === "dark" || explicit === "light") {
      return explicit;
    }
    return window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  }

  if (themeToggle) {
    themeToggle.addEventListener("click", function () {
      var next = effectiveTheme() === "dark" ? "light" : "dark";
      root.setAttribute("data-theme", next);
      localStorage.setItem("clipster-theme", next);
    });
  }

  var copyBtn = document.getElementById("copy-install");
  var installCode = document.getElementById("install-code");

  if (copyBtn && installCode) {
    copyBtn.addEventListener("click", function () {
      var text = installCode.textContent || "";
      var reset = function () {
        copyBtn.textContent = "Copied";
        window.setTimeout(function () {
          copyBtn.textContent = "Copy";
        }, 1600);
      };

      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(reset, function () {
          fallbackCopy(text, reset);
        });
      } else {
        fallbackCopy(text, reset);
      }
    });
  }

  function fallbackCopy(text, onDone) {
    var area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.appendChild(area);
    area.select();
    try {
      document.execCommand("copy");
      onDone();
    } catch (_) {
      // Ignore copy failure in restricted contexts.
    }
    document.body.removeChild(area);
  }

  var lightbox = document.getElementById("lightbox");
  var lightboxImg = document.getElementById("lightbox-img");
  var lightboxClose = document.getElementById("lightbox-close");
  var activeTrigger = null;

  function openLightbox(trigger) {
    if (!lightbox || !lightboxImg) return;
    var isDark = effectiveTheme() === "dark";
    var src = trigger.getAttribute(isDark ? "data-zoom-dark" : "data-zoom-light");
    if (!src) return;
    activeTrigger = trigger;
    lightboxImg.src = src;
    lightboxImg.alt = trigger.getAttribute("data-zoom-alt") || "";
    lightbox.hidden = false;
    if (lightboxClose) lightboxClose.focus();
  }

  function closeLightbox() {
    if (!lightbox || lightbox.hidden) return;
    lightbox.hidden = true;
    if (lightboxImg) lightboxImg.src = "";
    if (activeTrigger) {
      activeTrigger.focus();
      activeTrigger = null;
    }
  }

  var triggers = document.querySelectorAll("[data-zoom-dark]");
  triggers.forEach(function (trigger) {
    trigger.addEventListener("click", function () {
      openLightbox(trigger);
    });
  });

  if (lightboxClose) {
    lightboxClose.addEventListener("click", closeLightbox);
  }

  if (lightbox) {
    lightbox.addEventListener("click", function (event) {
      if (event.target === lightbox) {
        closeLightbox();
      }
    });
  }

  document.addEventListener("keydown", function (event) {
    if (event.key === "Escape") {
      closeLightbox();
    }
  });
})();
