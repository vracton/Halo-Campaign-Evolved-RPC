const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const apiKey = document.getElementById("api-key");
const extraEnabled = document.getElementById("extra-enabled");
const minimizeOnClose = document.getElementById("minimize-on-close");
const installButton = document.getElementById("install-button");

function storedBoolean(key, fallback) {
  const value = localStorage.getItem(key);
  return value === null ? fallback : value === "true";
}

apiKey.value = localStorage.getItem("openxbl_key") || "";
extraEnabled.checked = storedBoolean("extra_info_enabled", true);
minimizeOnClose.checked = storedBoolean("minimize_on_close", true);

async function pushSettings() {
  const settings = {
    apiKey: apiKey.value.trim(),
    extraInfoEnabled: extraEnabled.checked,
    minimizeOnClose: minimizeOnClose.checked,
  };
  localStorage.setItem("openxbl_key", settings.apiKey);
  localStorage.setItem("extra_info_enabled", String(settings.extraInfoEnabled));
  localStorage.setItem("minimize_on_close", String(settings.minimizeOnClose));
  await invoke("update_settings", settings);
}

let saveTimer;
apiKey.addEventListener("input", () => {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => pushSettings().catch(console.error), 350);
});
extraEnabled.addEventListener("change", () => pushSettings().catch(console.error));
minimizeOnClose.addEventListener("change", () => pushSettings().catch(console.error));
installButton.addEventListener("click", () => invoke("open_install_page").catch(console.error));

function renderStatus(status) {
  const appStatus = document.getElementById("app-status");
  const appDot = document.getElementById("app-dot");
  const xblStatus = document.getElementById("xbl-status");
  const extraCard = document.getElementById("extra-card");
  const extraStatus = document.getElementById("extra-status");
  const extraDetail = document.getElementById("extra-detail");

  appDot.className = "dot";
  if (status.broadcasting) {
    appStatus.textContent = "Broadcasting";
    appDot.classList.add("active");
  } else if (status.gameRunning) {
    appStatus.textContent = "Game detected";
    appDot.classList.add("waiting");
  } else {
    appStatus.textContent = "Waiting for game";
    appDot.classList.add("waiting");
  }

  xblStatus.textContent = status.xblStatus || "Waiting";
  xblStatus.classList.toggle(
    "error",
    /required|invalid|error|rate limit/i.test(status.xblStatus || ""),
  );

  extraCard.classList.toggle("missing", !status.telemetryDetected);
  extraCard.classList.toggle("detected", status.telemetryDetected);
  const gameActive = status.gameRunning || status.broadcasting;
  const incompatible = status.telemetryIncompatible;
  const notInstalled =
    gameActive && !status.telemetryDirectoryExists && !status.telemetryDetected;
  extraStatus.textContent = status.telemetryDetected
    ? "Detected"
    : incompatible
      ? "Incompatible versions"
    : notInstalled
      ? "Not installed"
      : "Not detected";
  extraDetail.textContent = status.telemetryDetected
    ? "Lua telemetry is active"
    : incompatible
      ? "Lua telemetry and app versions do not match"
    : notInstalled
      ? "Lua telemetry is not installed"
      : "Lua telemetry was not detected";
  extraDetail.title = "";
  installButton.textContent = incompatible
    ? "Install"
    : notInstalled
      ? "Download"
      : "Fix?";
  installButton.hidden = status.telemetryDetected;
}

await pushSettings();
listen("status_update", (event) => renderStatus(event.payload));
renderStatus(await invoke("get_status"));
