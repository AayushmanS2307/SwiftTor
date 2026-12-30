const portInput = document.getElementById("port");
const tokenInput = document.getElementById("token");
const tlsCheckbox = document.getElementById("useTLS");
const magnetInput = document.getElementById("magnet");
const statusDiv = document.getElementById("status");

chrome.storage.sync.get(["port", "token", "useTLS"], ({ port = "8089", token = "", useTLS = false }) => {
  portInput.value = port;
  tokenInput.value = token;
  tlsCheckbox.checked = Boolean(useTLS);
});

document.getElementById("send").addEventListener("click", async () => {
  const port = portInput.value.trim() || "8089";
  const token = tokenInput.value.trim();
  const useTLS = tlsCheckbox.checked;
  const scheme = useTLS ? "https" : "http";
  const uri = magnetInput.value.trim();
  await chrome.storage.sync.set({ port, token, useTLS });
  if (!uri) { statusDiv.textContent = "Saved settings."; return; }
  const headers = { "Content-Type": "application/json" };
  if (token) headers["Authorization"] = `Bearer ${token}`;
  try {
    const res = await fetch(`${scheme}://127.0.0.1:${port}/api/v1/magnets`, {
      method: "POST", headers, body: JSON.stringify({ uri })
    });
    statusDiv.textContent = res.ok ? `Sent to SwiftTor (${scheme.toUpperCase()})!` : `Error HTTP ${res.status}`;
    if (res.ok) magnetInput.value = "";
  } catch {
    statusDiv.textContent = `Could not reach ${scheme}://127.0.0.1:${port}.`;
  }
});
