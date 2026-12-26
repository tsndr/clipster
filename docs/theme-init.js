(function () {
  try {
    var saved = localStorage.getItem("clipster-theme");
    if (saved === "light" || saved === "dark") {
      document.documentElement.setAttribute("data-theme", saved);
    }
  } catch (e) {
    // Ignore storage errors in restricted browsing contexts.
  }
})();
