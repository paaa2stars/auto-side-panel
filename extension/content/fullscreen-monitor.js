(() => {
  'use strict';

  // Clean up any previous listener instance if re-injected after extension reload
  if (typeof window.__autoSidePanelCleanup === 'function') {
    try {
      window.__autoSidePanelCleanup();
    } catch {
      // Ignore cleanup errors from invalidated context
    }
  }

  const EXIT_DEBOUNCE_MS = 120;
  let isVideoFullscreen = false;
  let exitTimer = null;

  function getFullscreenElement() {
    return (
      document.fullscreenElement ||
      document.webkitFullscreenElement ||
      null
    );
  }

  function containsVideoElement(root) {
    if (!root || root.nodeType !== Node.ELEMENT_NODE) {
      return false;
    }
    if (root.tagName === 'VIDEO') {
      return true;
    }
    if (typeof root.querySelector === 'function' && root.querySelector('video')) {
      return true;
    }

    const stack = [root];
    let visited = 0;
    const MAX_NODES = 1500;

    while (stack.length > 0 && visited < MAX_NODES) {
      const node = stack.pop();
      visited++;

      if (node.shadowRoot) {
        if (node.shadowRoot.querySelector('video')) {
          return true;
        }
        const shadowChildren = node.shadowRoot.children;
        for (let i = 0; i < shadowChildren.length; i++) {
          stack.push(shadowChildren[i]);
        }
      }

      const children = node.children;
      if (children) {
        for (let i = 0; i < children.length; i++) {
          const child = children[i];
          if (child.tagName === 'VIDEO') {
            return true;
          }
          if (child.shadowRoot || child.childElementCount > 0) {
            stack.push(child);
          }
        }
      }
    }

    return false;
  }

  async function notifyBackground(type) {
    try {
      await chrome.runtime.sendMessage({
        type,
        timestamp: Date.now()
      });
    } catch {
      // Ignore transient errors when extension reloads or page unloads
    }
  }

  function handleEnterVideoFullscreen() {
    if (exitTimer !== null) {
      clearTimeout(exitTimer);
      exitTimer = null;
    }
    if (isVideoFullscreen) {
      return;
    }
    isVideoFullscreen = true;
    void notifyBackground('VIDEO_FULLSCREEN_ENTER');
  }

  function handleExitVideoFullscreen(immediate = false) {
    if (!isVideoFullscreen) {
      return;
    }
    if (immediate) {
      if (exitTimer !== null) {
        clearTimeout(exitTimer);
        exitTimer = null;
      }
      isVideoFullscreen = false;
      void notifyBackground('VIDEO_FULLSCREEN_EXIT');
      return;
    }

    if (exitTimer !== null) {
      clearTimeout(exitTimer);
    }
    exitTimer = setTimeout(() => {
      exitTimer = null;
      const fsEl = getFullscreenElement();
      if (fsEl && containsVideoElement(fsEl)) {
        return;
      }
      if (isVideoFullscreen) {
        isVideoFullscreen = false;
        void notifyBackground('VIDEO_FULLSCREEN_EXIT');
      }
    }, EXIT_DEBOUNCE_MS);
  }

  function onFullscreenChange() {
    const fsEl = getFullscreenElement();
    if (fsEl) {
      if (containsVideoElement(fsEl)) {
        handleEnterVideoFullscreen();
      }
    } else {
      handleExitVideoFullscreen(false);
    }
  }

  function onWebkitBeginFullscreen(event) {
    if (event.target && event.target.tagName === 'VIDEO') {
      handleEnterVideoFullscreen();
    }
  }

  function onWebkitEndFullscreen() {
    handleExitVideoFullscreen(false);
  }

  function onPageHide() {
    if (isVideoFullscreen) {
      handleExitVideoFullscreen(true);
    }
  }

  document.addEventListener('fullscreenchange', onFullscreenChange, true);
  document.addEventListener('webkitfullscreenchange', onFullscreenChange, true);
  document.addEventListener('webkitbeginfullscreen', onWebkitBeginFullscreen, true);
  document.addEventListener('webkitendfullscreen', onWebkitEndFullscreen, true);
  window.addEventListener('pagehide', onPageHide);

  window.__autoSidePanelCleanup = () => {
    if (exitTimer !== null) {
      clearTimeout(exitTimer);
      exitTimer = null;
    }
    document.removeEventListener('fullscreenchange', onFullscreenChange, true);
    document.removeEventListener('webkitfullscreenchange', onFullscreenChange, true);
    document.removeEventListener('webkitbeginfullscreen', onWebkitBeginFullscreen, true);
    document.removeEventListener('webkitendfullscreen', onWebkitEndFullscreen, true);
    window.removeEventListener('pagehide', onPageHide);
  };
})();
