import "./retired.css";
import {
  LEGACY_LAST_WRITE_KEY,
  LEGACY_STORAGE_KEY,
  createRecoveryPayload,
  parseLegacyBrowserState
} from "./recovery-core.js";

const summary = document.querySelector("#recovery-summary");
const downloadButton = document.querySelector("#download-recovery");

let recoveryPayload = null;

try {
  const rawState = localStorage.getItem(LEGACY_STORAGE_KEY);
  const legacyState = parseLegacyBrowserState(rawState);
  const lastLocalWriteAt = localStorage.getItem(LEGACY_LAST_WRITE_KEY);
  recoveryPayload = createRecoveryPayload({
    legacyState,
    lastLocalWriteAt,
    origin: window.location.origin
  });
  summary.textContent = `Found an old copy with ${legacyState.items.length} items on this browser.`;
  downloadButton.hidden = false;
} catch (error) {
  summary.textContent =
    error?.code === "NO_LEGACY_STATE"
      ? "No old Cupboard copy was found in this browser."
      : "An old copy was found but could not be read safely.";
}

downloadButton.addEventListener("click", () => {
  if (!recoveryPayload) return;

  const blob = new Blob([JSON.stringify(recoveryPayload, null, 2)], {
    type: "application/json"
  });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = `cupboard-browser-recovery-${new Date()
    .toISOString()
    .replaceAll(":", "-")}.json`;
  document.body.append(link);
  link.click();
  link.remove();
  URL.revokeObjectURL(url);
  summary.textContent = `Recovery file created with ${recoveryPayload.legacyState.items.length} items.`;
});
