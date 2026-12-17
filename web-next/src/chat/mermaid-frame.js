// Runs inside the sandboxed iframe that renders Mermaid diagrams. The iframe
// has no same-origin access to the app; it only returns SVG strings.
(function () {
  var initialized = "";
  function fail(id, e) {
    parent.postMessage({ type: "oi-mermaid-result", id: id, error: String(e && e.message ? e.message : e) }, "*");
  }
  window.addEventListener("message", function (event) {
    var data = event.data;
    if (!data || typeof data !== "object" || data.type !== "oi-mermaid-render") return;
    var id = data.id;
    try {
      var m = window.mermaid;
      if (!m) throw new Error("mermaid is not available");
      if (initialized !== data.theme) {
        m.initialize({
          startOnLoad: false,
          securityLevel: "strict",
          theme: data.theme,
          htmlLabels: false,
          themeVariables: { fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif", fontSize: "14px" },
        });
        initialized = data.theme;
      }
      Promise.resolve(m.render("oi-mermaid-" + data.id, data.code)).then(
        function (out) {
          parent.postMessage({ type: "oi-mermaid-result", id: id, svg: String((out && out.svg) || "") }, "*");
        },
        function (e) {
          fail(id, e);
        },
      );
    } catch (e) {
      fail(id, e);
    }
  });
  parent.postMessage({ type: "oi-mermaid-ready" }, "*");
})();
