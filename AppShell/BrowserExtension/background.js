chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.create({
    id: "send-to-swifttor",
    title: "Download with SwiftTor",
    contexts: ["link"]
  });
});

chrome.contextMenus.onClicked.addListener(async (info) => {
  if (info.menuItemId !== "send-to-swifttor" || !info.linkUrl) return;
  const { port = "8089", token = "", useTLS = false } = await chrome.storage.sync.get(["port", "token", "useTLS"]);
  const scheme = useTLS ? "https" : "http";
  const headers = { "Content-Type": "application/json" };
  if (token) headers["Authorization"] = `Bearer ${token}`;
  await fetch(`${scheme}://127.0.0.1:${port}/api/v1/magnets`, {
    method: "POST",
    headers,
    body: JSON.stringify({ uri: info.linkUrl })
  }).catch(() => {});
});
