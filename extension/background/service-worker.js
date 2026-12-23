'use strict';

const HOST_NAME = 'com.autosidepanel.host';
const STORAGE_ENABLED_KEY = 'enabled';
const STORAGE_SHORTCUTS_KEY = 'panelShortcuts';
const STORAGE_SESSIONS_KEY = 'fullscreenSessions';
const STORAGE_LAST_STATUS_KEY = 'lastHostStatus';
const REQUEST_TIMEOUT_MS = 10000;

// Ephemeral port transport only (all business state is persisted in chrome.storage)
let nativePort = null;
const pendingRequests = new Map();
let requestSeq = 0;

function nextRequestId() {
  requestSeq += 1;
  return `req-${Date.now()}-${requestSeq}`;
}

async function isExtensionEnabled() {
  const data = await chrome.storage.local.get({ [STORAGE_ENABLED_KEY]: true });
  return Boolean(data[STORAGE_ENABLED_KEY]);
}

async function getShortcutRules() {
  const data = await chrome.storage.local.get({ [STORAGE_SHORTCUTS_KEY]: [] });
  return Array.isArray(data[STORAGE_SHORTCUTS_KEY]) ? data[STORAGE_SHORTCUTS_KEY] : [];
}

function findMatchingShortcut(panel, rules) {
  if (!panel || !Array.isArray(rules) || rules.length === 0) {
    return null;
  }
  const fields = [panel.title, panel.toolbarButtonName, panel.toolbarButtonDescription]
    .filter(Boolean)
    .map((s) => String(s).trim().toLowerCase());
  if (fields.length === 0) {
    return null;
  }

  for (const rule of rules) {
    const match = String(rule?.match || '').trim().toLowerCase();
    if (!match || !rule.shortcut || !rule.shortcut.code) continue;
    if (fields.some((f) => f === match || f.includes(match) || match.includes(f))) {
      return rule.shortcut;
    }
  }
  return null;
}

async function getSessions() {
  const data = await chrome.storage.session.get({ [STORAGE_SESSIONS_KEY]: {} });
  return data[STORAGE_SESSIONS_KEY] || {};
}

async function saveSessions(sessions) {
  await chrome.storage.session.set({ [STORAGE_SESSIONS_KEY]: sessions });
}

async function setLastHostStatus(status) {
  await chrome.storage.session.set({
    [STORAGE_LAST_STATUS_KEY]: {
      ...status,
      updatedAt: Date.now()
    }
  });
}

function rejectAllPending(reason) {
  for (const [, entry] of pendingRequests.entries()) {
    clearTimeout(entry.timer);
    entry.reject(new Error(reason));
  }
  pendingRequests.clear();
}

function disconnectNativePortIfIdle() {
  (async () => {
    const sessions = await getSessions();
    const hasActiveMonitoring = Object.values(sessions).some(
      (s) => s && s.autoClosedByUs && !s.userToggled
    );
    if (!hasActiveMonitoring && pendingRequests.size === 0 && nativePort) {
      try {
        nativePort.disconnect();
      } catch {
        // Ignore disconnect error
      }
      nativePort = null;
    }
  })();
}

function ensureNativePort() {
  if (nativePort) {
    return nativePort;
  }

  const port = chrome.runtime.connectNative(HOST_NAME);
  nativePort = port;

  port.onMessage.addListener((message) => {
    void handleNativeMessage(message);
  });

  port.onDisconnect.addListener(() => {
    const errMsg = chrome.runtime.lastError?.message || '本地助手连接已断开';
    if (nativePort === port) {
      nativePort = null;
    }
    rejectAllPending(errMsg);
  });

  return port;
}

async function handleNativeMessage(message) {
  if (!message || typeof message !== 'object') {
    return;
  }

  if (message.requestId && pendingRequests.has(message.requestId)) {
    const entry = pendingRequests.get(message.requestId);
    pendingRequests.delete(message.requestId);
    clearTimeout(entry.timer);
    entry.resolve(message);
    return;
  }

  if (message.event === 'user_toggled_during_fullscreen') {
    const sessions = await getSessions();
    let changed = false;

    for (const [winKey, session] of Object.entries(sessions)) {
      if (!session) continue;
      const matchesSession =
        (message.sessionId && session.sessionId === message.sessionId) ||
        (typeof message.windowId === 'number' && session.windowId === message.windowId);
      if (matchesSession && !session.userToggled) {
        sessions[winKey] = {
          ...session,
          userToggled: true
        };
        changed = true;
      }
    }

    if (changed) {
      await saveSessions(sessions);
      disconnectNativePortIfIdle();
    }
  }
}

async function sendNativeCommand(payload) {
  const requestId = nextRequestId();
  const port = ensureNativePort();

  return await new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pendingRequests.delete(requestId);
      reject(new Error('本地助手响应超时'));
    }, REQUEST_TIMEOUT_MS);

    pendingRequests.set(requestId, { resolve, reject, timer });

    try {
      port.postMessage({ ...payload, requestId });
    } catch (err) {
      clearTimeout(timer);
      pendingRequests.delete(requestId);
      reject(err);
    }
  });
}

async function getWindowContext(windowId, tabId) {
  let win = null;
  let tab = null;

  try {
    if (typeof windowId === 'number') {
      win = await chrome.windows.get(windowId, { populate: true });
    } else {
      win = await chrome.windows.getLastFocused({ populate: true });
    }
  } catch {
    win = null;
  }

  if (typeof tabId === 'number') {
    try {
      tab = await chrome.tabs.get(tabId);
    } catch {
      tab = null;
    }
  }

  if (!tab && win && Array.isArray(win.tabs)) {
    tab = win.tabs.find((t) => t.active) || win.tabs[0] || null;
  }

  return {
    windowId: win?.id ?? windowId ?? -1,
    tabTitle: tab?.title || '',
    left: win?.left ?? 0,
    top: win?.top ?? 0,
    width: win?.width ?? 0,
    height: win?.height ?? 0,
    state: win?.state || 'normal'
  };
}

function classifyHostError(errorMessage) {
  const msg = String(errorMessage || '');
  if (
    msg.includes('not found') ||
    msg.includes('forbidden') ||
    msg.includes('Native host has exited')
  ) {
    return 'not_installed';
  }
  return 'error';
}

async function handleVideoFullscreenEnter(sender) {
  const enabled = await isExtensionEnabled();
  if (!enabled) {
    return;
  }

  const tab = sender.tab;
  if (!tab || typeof tab.windowId !== 'number') {
    return;
  }

  const windowId = tab.windowId;
  const frameId = typeof sender.frameId === 'number' ? sender.frameId : 0;
  const winKey = String(windowId);
  const sessions = await getSessions();
  const existing = sessions[winKey];

  if (existing && existing.active) {
    // Already tracking fullscreen in this window; record additional frame if needed
    const frames = new Set(existing.frames || []);
    frames.add(`${tab.id}:${frameId}`);
    sessions[winKey] = { ...existing, frames: Array.from(frames) };
    await saveSessions(sessions);
    return;
  }

  const sessionId = `win-${windowId}-${Date.now()}`;
  const windowContext = await getWindowContext(windowId, tab.id);

  const initialSession = {
    sessionId,
    windowId,
    tabId: tab.id,
    frames: [`${tab.id}:${frameId}`],
    active: true,
    autoClosedByUs: false,
    userToggled: false,
    savedPanel: null,
    enteredAt: Date.now()
  };

  sessions[winKey] = initialSession;
  await saveSessions(sessions);

  try {
    const shortcutRules = await getShortcutRules();
    const res = await sendNativeCommand({
      action: 'enter_fullscreen',
      sessionId,
      shortcutRules: shortcutRules.map((r) => ({ match: r.match, shortcut: r.shortcut })),
      window: windowContext
    });

    await setLastHostStatus({
      connected: true,
      platform: res.platform || 'unknown',
      accessibilityGranted: res.accessibilityGranted !== false,
      panel: res.savedPanel || null,
      error: res.ok ? null : res.error || null
    });

    const latestSessions = await getSessions();
    const current = latestSessions[winKey];
    if (!current || current.sessionId !== sessionId) {
      // Session already ended while native command was in flight
      if (res.closed) {
        void sendNativeCommand({
          action: 'stop_monitor',
          sessionId
        }).catch(() => {});
      }
      return;
    }

    latestSessions[winKey] = {
      ...current,
      autoClosedByUs: Boolean(res.wasOpen && res.closed),
      savedPanel: res.savedPanel || null
    };
    await saveSessions(latestSessions);

    if (!latestSessions[winKey].autoClosedByUs) {
      disconnectNativePortIfIdle();
    }
  } catch (err) {
    await setLastHostStatus({
      connected: false,
      state: classifyHostError(err.message),
      error: err.message
    });
  }
}

async function finalizeFullscreenExit(windowId, options = {}) {
  const winKey = String(windowId);
  const sessions = await getSessions();
  const session = sessions[winKey];

  if (!session || !session.active) {
    return;
  }

  if (typeof options.tabId === 'number' && typeof options.frameId === 'number') {
    const frames = new Set(session.frames || []);
    frames.delete(`${options.tabId}:${options.frameId}`);
    if (frames.size > 0) {
      sessions[winKey] = { ...session, frames: Array.from(frames) };
      await saveSessions(sessions);
      return;
    }
  }

  delete sessions[winKey];
  await saveSessions(sessions);

  const enabled = await isExtensionEnabled();
  const shouldReopen =
    !options.skipReopen &&
    enabled &&
    Boolean(session.autoClosedByUs) &&
    !session.userToggled;

  try {
    if (shouldReopen) {
      const windowContext = await getWindowContext(windowId, session.tabId);
      const shortcutRules = await getShortcutRules();
      const matchedShortcut = findMatchingShortcut(session.savedPanel, shortcutRules);
      const res = await sendNativeCommand({
        action: 'exit_fullscreen',
        sessionId: session.sessionId,
        shouldReopen: true,
        savedPanel: session.savedPanel,
        shortcut: matchedShortcut,
        window: windowContext
      });

      await setLastHostStatus({
        connected: true,
        platform: res.platform || 'unknown',
        accessibilityGranted: res.accessibilityGranted !== false,
        lastAction: res.reason || (res.reopened ? 'reopened' : 'skipped'),
        error: res.ok ? null : res.error || null
      });
    } else if (session.autoClosedByUs) {
      await sendNativeCommand({
        action: 'stop_monitor',
        sessionId: session.sessionId
      });
    }
  } catch (err) {
    await setLastHostStatus({
      connected: false,
      state: classifyHostError(err.message),
      error: err.message
    });
  } finally {
    disconnectNativePortIfIdle();
  }
}

async function queryStatusForPopup() {
  const enabled = await isExtensionEnabled();
  const windowContext = await getWindowContext();

  try {
    const res = await sendNativeCommand({
      action: 'ping',
      window: windowContext
    });

    if (res.ok === false && res.error === 'daemon_not_running') {
      const status = {
        enabled,
        connected: false,
        state: 'not_installed',
        accessibilityGranted: false,
        panel: { isOpen: false },
        error: '本地助手后台服务未运行'
      };
      await setLastHostStatus(status);
      disconnectNativePortIfIdle();
      return status;
    }

    const shortcutRules = await getShortcutRules();
    const matchedShortcut = findMatchingShortcut(res.panel, shortcutRules);
    const status = {
      enabled,
      connected: true,
      platform: res.platform || 'unknown',
      version: res.version || '1.2.0',
      accessibilityGranted: res.accessibilityGranted !== false,
      panel: res.panel || { isOpen: false },
      matchedShortcutDisplay: matchedShortcut?.display || null,
      shortcutCount: shortcutRules.length,
      error: res.ok ? null : res.error || null
    };
    await setLastHostStatus(status);
    disconnectNativePortIfIdle();
    return status;
  } catch (err) {
    const status = {
      enabled,
      connected: false,
      state: classifyHostError(err.message),
      accessibilityGranted: false,
      panel: { isOpen: false },
      error: err.message
    };
    await setLastHostStatus(status);
    return status;
  }
}

async function reinjectMonitorIntoOpenTabs() {
  if (!chrome.scripting || typeof chrome.scripting.executeScript !== 'function') {
    return;
  }
  try {
    const tabs = await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] });
    for (const tab of tabs) {
      if (typeof tab.id !== 'number') continue;
      try {
        await chrome.scripting.executeScript({
          target: { tabId: tab.id, allFrames: true },
          files: ['content/fullscreen-monitor.js']
        });
      } catch {
        // Ignore tabs where scripting is disallowed (e.g., Chrome Web Store, discarded tabs)
      }
    }
  } catch {
    // Ignore query failures
  }
}

// --- Top-level event registrations (MV3 requirement) ---

chrome.runtime.onInstalled.addListener(async (details) => {
  if (details.reason === 'install') {
    await chrome.storage.local.set({ [STORAGE_ENABLED_KEY]: true });
  }
  await reinjectMonitorIntoOpenTabs();
});

chrome.runtime.onStartup.addListener(async () => {
  await reinjectMonitorIntoOpenTabs();
});

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || typeof message !== 'object') {
    return;
  }

  if (message.type === 'VIDEO_FULLSCREEN_ENTER') {
    (async () => {
      await handleVideoFullscreenEnter(sender);
      sendResponse({ ok: true });
    })();
    return true;
  }

  if (message.type === 'VIDEO_FULLSCREEN_EXIT') {
    (async () => {
      const windowId = sender.tab?.windowId;
      if (typeof windowId === 'number') {
        await finalizeFullscreenExit(windowId, {
          tabId: sender.tab.id,
          frameId: typeof sender.frameId === 'number' ? sender.frameId : 0
        });
      }
      sendResponse({ ok: true });
    })();
    return true;
  }

  if (message.type === 'POPUP_GET_STATUS') {
    (async () => {
      const status = await queryStatusForPopup();
      sendResponse(status);
    })();
    return true;
  }

  if (message.type === 'POPUP_REQUEST_PERMISSION') {
    (async () => {
      try {
        const res = await sendNativeCommand({ action: 'request_permission' });
        disconnectNativePortIfIdle();
        sendResponse({
          ok: Boolean(res.ok),
          accessibilityGranted: Boolean(res.accessibilityGranted),
          error: res.error || null
        });
      } catch (err) {
        sendResponse({
          ok: false,
          accessibilityGranted: false,
          error: err.message
        });
      }
    })();
    return true;
  }

  if (message.type === 'POPUP_SET_ENABLED') {
    (async () => {
      const nextEnabled = Boolean(message.enabled);
      await chrome.storage.local.set({ [STORAGE_ENABLED_KEY]: nextEnabled });
      if (!nextEnabled) {
        const sessions = await getSessions();
        for (const session of Object.values(sessions)) {
          if (session && session.autoClosedByUs) {
            await finalizeFullscreenExit(session.windowId, { skipReopen: true });
          }
        }
      }
      sendResponse({ ok: true, enabled: nextEnabled });
    })();
    return true;
  }
});

chrome.tabs.onRemoved.addListener(async (tabId, removeInfo) => {
  if (removeInfo.isWindowClosing) {
    return;
  }
  const sessions = await getSessions();
  const session = sessions[String(removeInfo.windowId)];
  if (session && session.active && session.tabId === tabId) {
    await finalizeFullscreenExit(removeInfo.windowId);
  }
});

chrome.tabs.onUpdated.addListener(async (tabId, changeInfo, tab) => {
  if (changeInfo.status !== 'loading') {
    return;
  }
  const sessions = await getSessions();
  const session = sessions[String(tab.windowId)];
  if (session && session.active && session.tabId === tabId) {
    await finalizeFullscreenExit(tab.windowId);
  }
});

chrome.windows.onRemoved.addListener(async (windowId) => {
  const sessions = await getSessions();
  if (sessions[String(windowId)]) {
    await finalizeFullscreenExit(windowId, { skipReopen: true });
  }
});
