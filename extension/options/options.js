'use strict';

const STORAGE_SHORTCUTS_KEY = 'panelShortcuts';

const form = document.getElementById('shortcut-form');
const inputMatch = document.getElementById('input-match');
const inputShortcut = document.getElementById('input-shortcut');
const btnDetectCurrent = document.getElementById('btn-detect-current');
const formFeedback = document.getElementById('form-feedback');
const ruleList = document.getElementById('rule-list');
const emptyTip = document.getElementById('empty-tip');

let isMac = false;
let pendingShortcut = null;

const MODIFIER_CODES = new Set([
  'ShiftLeft', 'ShiftRight',
  'ControlLeft', 'ControlRight',
  'AltLeft', 'AltRight',
  'MetaLeft', 'MetaRight',
  'CapsLock'
]);

const CODE_DISPLAY_MAP = {
  Space: 'Space',
  Minus: '-',
  Equal: '=',
  BracketLeft: '[',
  BracketRight: ']',
  Backslash: '\\',
  Semicolon: ';',
  Quote: "'",
  Comma: ',',
  Period: '.',
  Slash: '/',
  Backquote: '`',
  Enter: 'Enter',
  Tab: 'Tab',
  Escape: 'Esc',
  Backspace: 'Backspace',
  ArrowUp: '↑',
  ArrowDown: '↓',
  ArrowLeft: '←',
  ArrowRight: '→'
};

function formatCodeLabel(code) {
  if (code.startsWith('Key') && code.length === 4) {
    return code.slice(3);
  }
  if (code.startsWith('Digit') && code.length === 6) {
    return code.slice(5);
  }
  if (/^F([1-9]|1[0-2])$/.test(code)) {
    return code;
  }
  return CODE_DISPLAY_MAP[code] || code;
}

function formatShortcutDisplay(sc) {
  const parts = [];
  if (isMac) {
    if (sc.ctrl) parts.push('⌃');
    if (sc.alt) parts.push('⌥');
    if (sc.shift) parts.push('⇧');
    if (sc.meta) parts.push('⌘');
    parts.push(formatCodeLabel(sc.code));
    return parts.join('');
  }
  if (sc.ctrl) parts.push('Ctrl');
  if (sc.alt) parts.push('Alt');
  if (sc.shift) parts.push('Shift');
  if (sc.meta) parts.push('Win');
  parts.push(formatCodeLabel(sc.code));
  return parts.join('+');
}

function simplifyPanelTitle(rawTitle) {
  const trimmed = String(rawTitle || '').trim();
  if (!trimmed) return '';
  for (const sep of [': ', '：', ' - ', ' — ']) {
    const idx = trimmed.indexOf(sep);
    if (idx > 0 && idx <= 32) {
      return trimmed.slice(0, idx).trim();
    }
  }
  return trimmed;
}

function showFeedback(text, isError = false) {
  formFeedback.textContent = text;
  formFeedback.classList.toggle('is-error', isError);
  formFeedback.classList.remove('hidden');
}

function hideFeedback() {
  formFeedback.classList.add('hidden');
}

async function loadRules() {
  const data = await chrome.storage.local.get({ [STORAGE_SHORTCUTS_KEY]: [] });
  return Array.isArray(data[STORAGE_SHORTCUTS_KEY]) ? data[STORAGE_SHORTCUTS_KEY] : [];
}

async function saveRules(rules) {
  await chrome.storage.local.set({ [STORAGE_SHORTCUTS_KEY]: rules });
}

function renderRules(rules) {
  ruleList.replaceChildren();
  if (rules.length === 0) {
    emptyTip.classList.remove('hidden');
    return;
  }
  emptyTip.classList.add('hidden');

  for (const rule of rules) {
    const item = document.createElement('div');
    item.className = 'rule-item';

    const info = document.createElement('div');
    info.className = 'rule-info';

    const nameEl = document.createElement('span');
    nameEl.className = 'rule-match';
    nameEl.textContent = rule.match;

    const badge = document.createElement('span');
    badge.className = 'shortcut-badge';
    badge.textContent = rule.shortcut?.display || formatShortcutDisplay(rule.shortcut);

    info.appendChild(nameEl);
    info.appendChild(badge);

    const delBtn = document.createElement('button');
    delBtn.type = 'button';
    delBtn.className = 'delete-btn';
    delBtn.textContent = '删除';
    delBtn.addEventListener('click', async () => {
      const current = await loadRules();
      const next = current.filter((r) => r.id !== rule.id);
      await saveRules(next);
      renderRules(next);
    });

    item.appendChild(info);
    item.appendChild(delBtn);
    ruleList.appendChild(item);
  }
}

inputShortcut.addEventListener('focus', () => {
  inputShortcut.classList.add('recording');
  if (!pendingShortcut) {
    inputShortcut.placeholder = '请直接按下组合键（如 ⌘M / Ctrl+Shift+S）';
  }
});

inputShortcut.addEventListener('blur', () => {
  inputShortcut.classList.remove('recording');
  inputShortcut.placeholder = '点击后直接按组合键';
});

inputShortcut.addEventListener('keydown', (event) => {
  event.preventDefault();
  event.stopPropagation();

  if (event.code === 'Backspace' || event.code === 'Delete') {
    pendingShortcut = null;
    inputShortcut.value = '';
    return;
  }

  if (MODIFIER_CODES.has(event.code)) {
    return;
  }

  const hasModifier = event.metaKey || event.ctrlKey || event.altKey;
  if (!hasModifier && !/^F([1-9]|1[0-2])$/.test(event.code)) {
    showFeedback('请使用包含 ⌘ / Ctrl / Alt 的组合键（或功能键 F1-F12）。', true);
    return;
  }

  hideFeedback();
  pendingShortcut = {
    code: event.code,
    meta: Boolean(event.metaKey),
    ctrl: Boolean(event.ctrlKey),
    alt: Boolean(event.altKey),
    shift: Boolean(event.shiftKey)
  };
  pendingShortcut.display = formatShortcutDisplay(pendingShortcut);
  inputShortcut.value = pendingShortcut.display;
});

form.addEventListener('submit', async (event) => {
  event.preventDefault();
  hideFeedback();

  const match = inputMatch.value.trim();
  if (!match) {
    showFeedback('请填写侧边栏名称（或点击右上角「读取当前侧边栏」）。', true);
    inputMatch.focus();
    return;
  }
  if (!pendingShortcut) {
    showFeedback('请点击快捷键输入框并按下对应的组合键。', true);
    inputShortcut.focus();
    return;
  }

  const rules = await loadRules();
  const norm = match.toLowerCase();
  const filtered = rules.filter((r) => String(r.match || '').trim().toLowerCase() !== norm);
  const nextRule = {
    id: `sc-${Date.now()}`,
    match,
    shortcut: pendingShortcut
  };
  const next = [nextRule, ...filtered];
  await saveRules(next);
  renderRules(next);

  inputMatch.value = '';
  inputShortcut.value = '';
  pendingShortcut = null;
  showFeedback(`已保存「${match}」的快捷键。`);
});

btnDetectCurrent.addEventListener('click', async () => {
  btnDetectCurrent.disabled = true;
  hideFeedback();
  try {
    const status = await chrome.runtime.sendMessage({ type: 'POPUP_GET_STATUS' });
    if (!status || !status.connected) {
      showFeedback('本地助手未连接，请先安装并开启本地助手。', true);
      return;
    }
    if (!status.accessibilityGranted) {
      showFeedback('请先开启辅助功能权限。', true);
      return;
    }
    if (status.panel && status.panel.isOpen && status.panel.title) {
      const simplified = simplifyPanelTitle(status.panel.title);
      inputMatch.value = simplified;
      inputShortcut.focus();
      showFeedback(`已识别当前侧边栏：${simplified}，请直接按下它的切换快捷键。`);
    } else {
      showFeedback('当前未检测到打开的侧边栏，请先在 Chrome 中打开目标侧边栏再试。', true);
    }
  } catch (err) {
    showFeedback(`读取失败：${err.message || '请重试'}`, true);
  } finally {
    btnDetectCurrent.disabled = false;
  }
});

async function init() {
  try {
    const info = await chrome.runtime.getPlatformInfo();
    isMac = info.os === 'mac';
  } catch {
    isMac = navigator.platform.toLowerCase().includes('mac');
  }
  const rules = await loadRules();
  renderRules(rules);
}

void init();
