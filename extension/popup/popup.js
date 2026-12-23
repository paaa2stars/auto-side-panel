'use strict';

const toggleEnabled = document.getElementById('toggle-enabled');
const statusDot = document.getElementById('status-dot');
const statusTitle = document.getElementById('status-title');
const statusDetail = document.getElementById('status-detail');
const guideBox = document.getElementById('guide-box');
const guideTitle = document.getElementById('guide-title');
const guideBody = document.getElementById('guide-body');
const panelState = document.getElementById('panel-state');
const btnRefresh = document.getElementById('btn-refresh');

function setDotState(state) {
  statusDot.className = 'status-dot';
  if (state) {
    statusDot.classList.add(state);
  }
}

function showGuide(title, body, isError = false) {
  guideTitle.textContent = title;
  guideBody.textContent = body;
  guideBox.classList.toggle('is-error', isError);
  guideBox.classList.remove('hidden');
}

function hideGuide() {
  guideBox.classList.add('hidden');
}

function renderStatus(status) {
  toggleEnabled.checked = Boolean(status.enabled);

  if (!status.connected) {
    setDotState('warn');
    statusTitle.textContent = '未连接本地助手';
    statusDetail.textContent = '需要安装本机辅助程序，才能控制任意侧边栏。';
    panelState.textContent = '侧边栏：未连接';
    showGuide(
      '安装本地助手',
      'macOS 运行 native-host/macos/install.sh；Windows 运行 native-host/windows/install.ps1，完成后点「重新检测」。'
    );
    return;
  }

  if (!status.accessibilityGranted) {
    setDotState('error');
    statusTitle.textContent = '缺少辅助功能权限';
    statusDetail.textContent = '本地助手已连接，但尚未获得操作浏览器界面的权限。';
    panelState.textContent = '侧边栏：无权限';
    showGuide(
      '开启权限步骤（macOS）',
      '打开「系统设置 → 隐私与安全性 → 辅助功能」，勾选 Google Chrome，然后点「重新检测」。',
      true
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

async function refreshStatus() {
  btnRefresh.disabled = true;
  setDotState('');
  statusTitle.textContent = '正在检测本地助手…';
  statusDetail.textContent = '连接中，请稍候';

  try {
    const status = await chrome.runtime.sendMessage({ type: 'POPUP_GET_STATUS' });
    renderStatus(status);
  } catch (err) {
    renderStatus({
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

btnRefresh.addEventListener('click', () => {
  void refreshStatus();
});

void refreshStatus();
