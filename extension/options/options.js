'use strict';

const STORAGE_SHORTCUTS_KEY = 'panelShortcuts';

const form = document.getElementById('shortcut-form');
const inputMatch = document.getElementById('input-match');
const inputKey = document.getElementById('input-key');
const modButtons = Array.from(document.querySelectorAll('.mod-btn'));
const btnDetectCurrent = document.getElementById('btn-detect-current');
const formFeedback = document.getElementById('form-feedback');
const ruleList = document.getElementById('rule-list');
const emptyTip = document.getElementById('empty-tip');

let isMac = false;
const selectedMods = { meta: false, ctrl: false, alt: false, shift: false };
let selectedCode = null;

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

function syncModifierButtons() {
  for (const btn of modButtons) {
    const mod = btn.dataset.mod;
    const active = Boolean(selectedMods[mod]);
    btn.classList.toggle('active', active);
    btn.setAttribute('aria-pressed', String(active));
  }
}

function resetComposer() {
  selectedMods.meta = false;
  selectedMods.ctrl = false;
  selectedMods.alt = false;
  selectedMods.shift = false;
  selectedCode = null;
  inputKey.value = '';
  syncModifierButtons();
}

function applyPlatformModLabels() {
  const labels = isMac
    ? { meta: '⌘', ctrl: '⌃', alt: '⌥', shift: '⇧' }
    : { ctrl: 'Ctrl', alt: 'Alt', shift: 'Shift', meta: 'Win' };
  const order = isMac ? ['meta', 'ctrl', 'alt', 'shift'] : ['ctrl', 'alt', 'shift', 'meta'];

  const group = document.getElementById('mod-group');
  for (const mod of order) {
    const btn = modButtons.find((b) => b.dataset.mod === mod);
    if (btn) {
      btn.textContent = labels[mod];
      group.appendChild(btn);
    }
  }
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

for (const btn of modButtons) {
  btn.addEventListener('click', () => {
    const mod = btn.dataset.mod;
    selectedMods[mod] = !selectedMods[mod];
    syncModifierButtons();
    hideFeedback();
    inputKey.focus();
  });
}

inputKey.addEventListener('focus', () => {
  inputKey.classList.add('recording');
  if (!selectedCode) {
    inputKey.placeholder = '按主键';
  }
});

inputKey.addEventListener('blur', () => {
  inputKey.classList.remove('recording');
  inputKey.placeholder = '主键';
});

inputKey.addEventListener('keydown', (event) => {
  event.preventDefault();
  event.stopPropagation();

  if (event.code === 'Backspace' || event.code === 'Delete') {
    selectedCode = null;
    inputKey.value = '';
    return;
  }

  if (MODIFIER_CODES.has(event.code)) {
    return;
  }

  hideFeedback();

  // If the user physically held modifier keys (and Chrome did not intercept it), sync them automatically.
  // If they pressed a single key (e.g., "M"), preserve the toggled modifier buttons.
  if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) {
    selectedMods.meta = Boolean(event.metaKey);
    selectedMods.ctrl = Boolean(event.ctrlKey);
    selectedMods.alt = Boolean(event.altKey);
    selectedMods.shift = Boolean(event.shiftKey);
    syncModifierButtons();
  }

  selectedCode = event.code;
  inputKey.value = formatCodeLabel(event.code);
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
  if (!selectedCode) {
    showFeedback('请点选修饰键并在「主键」框按下对应按键（如 M）。', true);
    inputKey.focus();
    return;
  }

  const hasModifier = selectedMods.meta || selectedMods.ctrl || selectedMods.alt;
  if (!hasModifier && !/^F([1-9]|1[0-2])$/.test(selectedCode)) {
    showFeedback('请至少点选一个修饰键（⌘ / Ctrl / Alt），或使用 F1-F12 功能键。', true);
    return;
  }

  const shortcut = {
    code: selectedCode,
    meta: selectedMods.meta,
    ctrl: selectedMods.ctrl,
    alt: selectedMods.alt,
    shift: selectedMods.shift
  };
  shortcut.display = formatShortcutDisplay(shortcut);

  const rules = await loadRules();
  const norm = match.toLowerCase();
  const filtered = rules.filter((r) => String(r.match || '').trim().toLowerCase() !== norm);
  const nextRule = {
    id: `sc-${Date.now()}`,
    match,
    shortcut
  };
  const next = [nextRule, ...filtered];
  await saveRules(next);
  renderRules(next);

  inputMatch.value = '';
  resetComposer();
  showFeedback(`已保存「${match}」的快捷键：${shortcut.display}`);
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
      inputKey.focus();
      showFeedback(`已识别当前侧边栏：${simplified}，请点选修饰键并按下主键。`);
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
  applyPlatformModLabels();
  const rules = await loadRules();
  renderRules(rules);
}

void init();
