'use strict';

const toggleEnabled = document.getElementById('toggle-enabled');
const statusDot = document.getElementById('status-dot');
const statusTitle = document.getElementById('status-title');
const statusDetail = document.getElementById('status-detail');
const guideBox = document.getElementById('guide-box');
const guideTitle = document.getElementById('guide-title');
const guideBody = document.getElementById('guide-body');
const btnDownload = document.getElementById('btn-download');
const downloadFeedback = document.getElementById('download-feedback');
const panelState = document.getElementById('panel-state');
const btnRefresh = document.getElementById('btn-refresh');

const MAC_DMG_INSTALLER = {
  buttonLabel: '下载 macOS 本地助手',
  assetPath: 'installers/AutoSidePanel-macOS.dmg',
  filename: 'AutoSidePanel-macOS.dmg',
  guideBody: '下载后双击 AutoSidePanel-macOS.dmg，打开安装器完成安装，然后点击「重新检测」。'
};

const MAC_ZIP_INSTALLER = {
  buttonLabel: '下载 macOS 本地助手',
  assetPath: 'installers/AutoSidePanel-macOS-Installer.zip',
  filename: 'AutoSidePanel-macOS-Installer.zip',
  guideBody: '下载后解压并打开 Install-AutoSidePanel.command 完成安装，然后点击「重新检测」。'
};

const WIN_INSTALLER = {
  buttonLabel: '下载 Windows 本地助手',
  assetPath: 'installers/Install-AutoSidePanel-Windows.cmd',
  filename: 'Install-AutoSidePanel-Windows.cmd',
  guideBody: '下载后双击 Install-AutoSidePanel-Windows.cmd 完成安装，然后点击「重新检测」。'
};

let detectedOs = null;
let cachedInstaller = undefined;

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

async function resolveInstaller() {
  if (cachedInstaller !== undefined) {
    return cachedInstaller;
  }
  const os = await getCurrentOs();
  if (os === 'win') {
    cachedInstaller = WIN_INSTALLER;
    return cachedInstaller;
  }
  if (os === 'mac') {
    try {
      const dmgUrl = chrome.runtime.getURL(MAC_DMG_INSTALLER.assetPath);
      const res = await fetch(dmgUrl, { method: 'HEAD' });
      if (res.ok) {
        cachedInstaller = MAC_DMG_INSTALLER;
        return cachedInstaller;
      }
    } catch {
      // Fall back to open-source script installer zip when local DMG is not present
    }
    cachedInstaller = MAC_ZIP_INSTALLER;
    return cachedInstaller;
  }
  cachedInstaller = null;
  return null;
}

function setDotState(state) {
  statusDot.className = 'status-dot';
  if (state) {
    statusDot.classList.add(state);
  }
}

function hideDownloadFeedback() {
  downloadFeedback.textContent = '';
  downloadFeedback.classList.add('hidden');
  downloadFeedback.classList.remove('is-error');
}

function showDownloadFeedback(text, isError = false) {
  downloadFeedback.textContent = text;
  downloadFeedback.classList.toggle('is-error', isError);
  downloadFeedback.classList.remove('hidden');
}

function showGuide(title, body, options = {}) {
  const { isError = false, installer = null } = options;
  guideTitle.textContent = title;
  guideBody.textContent = body;
  guideBox.classList.toggle('is-error', isError);
  guideBox.classList.remove('hidden');

  if (installer) {
    btnDownload.textContent = installer.buttonLabel;
    btnDownload.classList.remove('hidden');
  } else {
    btnDownload.classList.add('hidden');
    hideDownloadFeedback();
  }
}

function hideGuide() {
  guideBox.classList.add('hidden');
  btnDownload.classList.add('hidden');
  hideDownloadFeedback();
}

async function renderStatus(status) {
  toggleEnabled.checked = Boolean(status.enabled);

  if (!status.connected) {
    const installer = await resolveInstaller();

    setDotState('warn');
    statusTitle.textContent = '未连接本地助手';
    statusDetail.textContent = '需要安装本地助手，才能控制任意侧边栏。';
    panelState.textContent = '侧边栏：未连接';

    if (installer) {
      showGuide('安装本地助手', installer.guideBody, { installer });
    } else {
      showGuide('暂不支持当前系统', '当前仅提供 macOS 与 Windows 本地助手。');
    }
    return;
  }

  if (!status.accessibilityGranted) {
    setDotState('error');
    statusTitle.textContent = '缺少辅助功能权限';
    statusDetail.textContent = '本地助手已连接，但尚未获得操作浏览器界面的权限。';
    panelState.textContent = '侧边栏：无权限';
    showGuide(
      '开启权限步骤（macOS）',
      '打开「系统设置 → 隐私与安全性 → 辅助功能」，勾选 Google Chrome，然后点击「重新检测」。',
      { isError: true }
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
  } else {
    panelState.textContent = '侧边栏：未打开';
  }
}

async function triggerInstallerDownload() {
  const installer = await resolveInstaller();
  if (!installer) {
    return;
  }

  btnDownload.disabled = true;
  hideDownloadFeedback();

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

    showDownloadFeedback('已开始下载，请打开下载的文件完成安装。');
  } catch (err) {
    showDownloadFeedback(`下载失败：${err.message || '请重试'}`, true);
  } finally {
    btnDownload.disabled = false;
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

btnDownload.addEventListener('click', () => {
  void triggerInstallerDownload();
});

btnRefresh.addEventListener('click', () => {
  void refreshStatus();
});

void refreshStatus();
