// Diagnostic-only extension (not committed to the suite): captures console
// errors/warnings so probes can inspect controller failures that Stimulus
// swallows. Loaded via PARITY_CAPTURE_CONSOLE=1.
(() => {
  window.__consoleErrors = [];
  const wrap = (level) => (...args) => {
    try { window.__consoleErrors.push(level + ": " + args.map(a => String(a)).join(" ").slice(0, 500)) } catch (e) {}
  };
  console.error = wrap("error");
  console.warn = wrap("warn");
  window.addEventListener("error", (event) => {
    window.__consoleErrors.push("uncaught: " + (event.message || "unknown") + " @ " + (event.filename || "") + ":" + (event.lineno || 0));
  });
})()
