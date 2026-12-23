'use strict';

const toggleEnabled = document.getElementById('toggle-enabled');
const statusDot = document.getElementById('status-dot');
const statusTitle = document.getElementById('status-title');
const statusDetail = document.getElementById('status-detail');
const guideBox = document.getElementById('guide-box');
const guideTitle = document.getElementById('guide-title');
const guideBody = document.getElementById('guide-body');
const btnAction = document.getElementById('btn-action');
const actionFeedback = document.getElementById('action-feedback');
const panelState = document.getElementById('panel-state');
const btnSettings = document.getElementById('btn-settings');
const btnRefresh = document.getElementById('btn-refresh');

const INSTALLERS = {
  mac: {
    buttonLabel: '下载 macOS 本地助手',
    assetPath: 'installers/AutoSidePanel-macOS-Installer.zip',
    filename: 'AutoSidePanel-macOS-Installer.zip',
    guideBody: '下载后解压并打开 Install-AutoSidePanel.command 完成安装，然后点击「重新检测」。'
  },
  win: {
    buttonLabel: '下载 Windows 本地助手',
    assetPath: 'installers/Install-AutoSidePanel-Windows.cmd',
    filename: 'Install-AutoSidePanel-Windows.cmd',
    guideBody: '下载后双击 Install-AutoSidePanel-Windows.cmd 完成安装，然后点击「重新检测」。'
  }
};

let detectedOs = null;
let currentActionMode = null; // 'download' | 'permission' | null

async function getCurrentOs() {
  if (detectedOs) {
    return detectedOs;
  }
  try {
    const info = await chrome.runtime.getPlatformInfo();
    detectedOs = info.os;
  } catch {
    detectedOs = 'unknown';
  }
  return detectedOs;
}

function setDotState(state) {
  statusDot.className = 'status-dot';
  if (state) {
    statusDot.classList.add(state);
  }
}

function hideActionFeedback() {
  actionFeedback.textContent = '';
  actionFeedback.classList.add('hidden');
  actionFeedback.classList.remove('is-error');
}

function showActionFeedback(text, isError = false) {
  actionFeedback.textContent = text;
  actionFeedback.classList.toggle('is-error', isError);
  actionFeedback.classList.remove('hidden');
}

function showGuide(title, body, options = {}) {
  const { isError = false, actionLabel = null, actionMode = null } = options;
  guideTitle.textContent = title;
  guideBody.textContent = body;
  guideBox.classList.toggle('is-error', isError);
  guideBox.classList.remove('hidden');
  currentActionMode = actionMode;

  if (actionLabel && actionMode) {
    btnAction.textContent = actionLabel;
    btnAction.classList.remove('hidden');
  } else {
    btnAction.classList.add('hidden');
    hideActionFeedback();
  }
}

function hideGuide() {
  guideBox.classList.add('hidden');
  btnAction.classList.add('hidden');
  currentActionMode = null;
  hideActionFeedback();
}

async function renderStatus(status) {
  toggleEnabled.checked = Boolean(status.enabled);

  if (!status.connected) {
    const os = await getCurrentOs();
    const installer = INSTALLERS[os] || null;

    setDotState('warn');
    statusTitle.textContent = '未连接本地助手';
    statusDetail.textContent = '需要安装本地助手，才能控制任意侧边栏。';
    panelState.textContent = '侧边栏：未连接';

    if (installer) {
      showGuide('安装本地助手', installer.guideBody, {
        actionLabel: installer.buttonLabel,
        actionMode: 'download'
      });
    } else {
      showGuide('暂不支持当前系统', '当前仅提供 macOS 与 Windows 本地助手。');
    }
    return;
  }

  if (!status.accessibilityGranted) {
    setDotState('error');
    statusTitle.textContent = '需要开启辅助功能权限';
    statusDetail.textContent = '本地助手已连接，需要辅助功能权限才能控制侧边栏。';
    panelState.textContent = '侧边栏：无权限';
    showGuide(
      '开启辅助功能权限',
      '点击下方按钮前往「辅助功能」，添加 Auto Side Panel（若提示选取范围，点「选取 App」选中 Google Chrome），再点击「重新检测」。',
      {
        isError: true,
        actionLabel: '开启辅助功能权限',
        actionMode: 'permission'
      }
    );
    return;
  }

  hideGuide();

  if (!status.enabled) {
    setDotState('');
    statusTitle.textContent = '已暂停';
    statusDetail.textContent = '本地助手已就绪，开启右上角开关即可生效。';
  } else {
    setDotState('ok');
    statusTitle.textContent = '运行正常';
    const platformLabel = status.platform === 'windows' ? 'Windows' : 'macOS';
    statusDetail.textContent = `${platformLabel} 本地助手已连接，视频全屏时会自动处理侧边栏。`;
  }

  if (status.panel && status.panel.isOpen) {
    const title = status.panel.title ? `（${status.panel.title}）` : '';
    panelState.textContent = `侧边栏：已打开${title}`;
    panelState.title = status.panel.title || '';

    // Surface actionable tip only when current side panel is unpinned and has no shortcut configured
    if (status.enabled && status.panel.isPinned === false && !status.matchedShortcutDisplay) {
      showGuide(
        '建议：开启无感恢复',
        '当前侧边栏未固定且未配快捷键，退出全屏时需通过扩展菜单尝试恢复（列表过长时可能失败）。建议将其固定到工具栏，或在「设置」中配置快捷键。',
        {
          actionLabel: '配置快捷键',
          actionMode: 'settings'
        }
      );
    }
  } else {
    panelState.textContent = '侧边栏：未打开';
    panelState.title = '';
  }
}

async function triggerInstallerDownload() {
  const os = await getCurrentOs();
  const installer = INSTALLERS[os];
  if (!installer) {
    return;
  }

  btnAction.disabled = true;
  hideActionFeedback();

  try {
    const url = chrome.runtime.getURL(installer.assetPath);

    if (chrome.downloads && typeof chrome.downloads.download === 'function') {
      await chrome.downloads.download({
        url,
        filename: installer.filename,
        conflictAction: 'uniquify',
        saveAs: false
      });
    } else {
      const link = document.createElement('a');
      link.href = url;
      link.download = installer.filename;
      document.body.appendChild(link);
      link.click();
      link.remove();
    }

    showActionFeedback('已开始下载，请打开下载的文件完成安装。');
  } catch (err) {
    showActionFeedback(`下载失败：${err.message || '请重试'}`, true);
  } finally {
    btnAction.disabled = false;
  }
}

async function triggerPermissionRequest() {
  btnAction.disabled = true;
  hideActionFeedback();

  try {
    const res = await chrome.runtime.sendMessage({ type: 'POPUP_REQUEST_PERMISSION' });
    if (res && res.accessibilityGranted) {
      await refreshStatus();
      return;
    }
    showActionFeedback('已打开系统设置，添加并允许 Auto Side Panel 后点击「重新检测」。');
  } catch (err) {
    showActionFeedback(`请求失败：${err.message || '请重试'}`, true);
  } finally {
    btnAction.disabled = false;
  }
}

async function refreshStatus() {
  btnRefresh.disabled = true;
  setDotState('');
  statusTitle.textContent = '正在检测本地助手…';
  statusDetail.textContent = '连接中，请稍候';

  try {
    const status = await chrome.runtime.sendMessage({ type: 'POPUP_GET_STATUS' });
    await renderStatus(status);
  } catch (err) {
    await renderStatus({
      enabled: toggleEnabled.checked,
      connected: false,
      error: err.message
    });
  } finally {
    btnRefresh.disabled = false;
  }
}

toggleEnabled.addEventListener('change', async () => {
  const nextEnabled = toggleEnabled.checked;
  try {
    await chrome.runtime.sendMessage({
      type: 'POPUP_SET_ENABLED',
      enabled: nextEnabled
    });
    await refreshStatus();
  } catch {
    toggleEnabled.checked = !nextEnabled;
  }
});

btnAction.addEventListener('click', () => {
  if (currentActionMode === 'download') {
    void triggerInstallerDownload();
  } else if (currentActionMode === 'permission') {
    void triggerPermissionRequest();
  } else if (currentActionMode === 'settings') {
    void chrome.runtime.openOptionsPage();
  }
});

btnSettings.addEventListener('click', () => {
  void chrome.runtime.openOptionsPage();
});

btnRefresh.addEventListener('click', () => {
  void refreshStatus();
});

void refreshStatus();
