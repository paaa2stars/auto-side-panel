using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Automation;
using System.Windows.Forms;
using Microsoft.Win32;

namespace AutoSidePanel
{
    public class ShortcutRule
    {
        public string key { get; set; }
        public int vk { get; set; }
        public bool ctrl { get; set; }
        public bool alt { get; set; }
        public bool shift { get; set; }
        public bool win { get; set; }

        public ShortcutRule()
        {
            key = "";
            vk = 0;
            ctrl = false;
            alt = false;
            shift = false;
            win = false;
        }

        public string DisplayText()
        {
            List<string> parts = new List<string>();
            if (ctrl) parts.Add("Ctrl");
            if (alt) parts.Add("Alt");
            if (shift) parts.Add("Shift");
            if (win) parts.Add("Win");
            if (!string.IsNullOrEmpty(key)) parts.Add(key);
            return string.Join(" + ", parts.ToArray());
        }
    }

    public class AppConfig
    {
        public bool enabled { get; set; }
        public Dictionary<string, ShortcutRule> shortcuts { get; set; }

        public AppConfig()
        {
            enabled = true;
            shortcuts = new Dictionary<string, ShortcutRule>(StringComparer.OrdinalIgnoreCase);
        }
    }

    internal class SidePanelInfo
    {
        public bool Open;
        public string Title;
        public AutomationElement CloseButton;
        public AutomationElement PanelContainer;

        public SidePanelInfo()
        {
            Open = false;
            Title = "";
        }
    }

    internal class BrowserWindowInfo
    {
        public IntPtr Hwnd;
        public string ProcessName;
        public bool IsContentFullscreen;
        public SidePanelInfo SidePanel;

        public BrowserWindowInfo()
        {
            ProcessName = "";
            SidePanel = new SidePanelInfo();
        }
    }

    internal static class NativeMethods
    {
        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MONITORINFO
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public InputUnion U;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion
        {
            [FieldOffset(0)] public KEYBDINPUT ki;
            [FieldOffset(0)] public MOUSEINPUT mi;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        public const uint INPUT_KEYBOARD = 1;
        public const uint KEYEVENTF_KEYUP = 0x0002;
        public const uint MONITOR_DEFAULTTONEAREST = 2;
        public const int DWMWA_CLOAKED = 14;
        public const int HWND_BROADCAST = 0xffff;

        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        public static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

        [DllImport("user32.dll")]
        public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO lpmi);

        [DllImport("user32.dll")]
        public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        public static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll", SetLastError = true)]
        public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern uint RegisterWindowMessage(string lpString);

        [DllImport("user32.dll")]
        public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("dwmapi.dll")]
        public static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

        [DllImport("user32.dll")]
        public static extern bool DestroyIcon(IntPtr handle);

        public static bool IsWindowCloaked(IntPtr hwnd)
        {
            try
            {
                int cloaked = 0;
                int hr = DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, out cloaked, Marshal.SizeOf(typeof(int)));
                return hr == 0 && cloaked != 0;
            }
            catch
            {
                return false;
            }
        }
    }

    internal static class ConfigStore
    {
        private static readonly object SyncLock = new object();
        private const string RunRegPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunValueName = "AutoSidePanel";

        public static string ConfigDir
        {
            get
            {
                string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                return Path.Combine(localAppData, "AutoSidePanel");
            }
        }

        public static string ConfigPath
        {
            get { return Path.Combine(ConfigDir, "config.json"); }
        }

        public static AppConfig Load()
        {
            lock (SyncLock)
            {
                try
                {
                    if (File.Exists(ConfigPath))
                    {
                        string json = File.ReadAllText(ConfigPath, Encoding.UTF8);
                        JavaScriptSerializer ser = new JavaScriptSerializer();
                        AppConfig cfg = ser.Deserialize<AppConfig>(json);
                        if (cfg != null)
                        {
                            if (cfg.shortcuts == null)
                            {
                                cfg.shortcuts = new Dictionary<string, ShortcutRule>(StringComparer.OrdinalIgnoreCase);
                            }
                            else
                            {
                                Dictionary<string, ShortcutRule> normalized = new Dictionary<string, ShortcutRule>(StringComparer.OrdinalIgnoreCase);
                                foreach (KeyValuePair<string, ShortcutRule> kv in cfg.shortcuts)
                                {
                                    if (!string.IsNullOrEmpty(kv.Key) && kv.Value != null)
                                    {
                                        normalized[kv.Key.Trim()] = kv.Value;
                                    }
                                }
                                cfg.shortcuts = normalized;
                            }
                            return cfg;
                        }
                    }
                }
                catch
                {
                }
                return new AppConfig();
            }
        }

        public static void Save(AppConfig config)
        {
            lock (SyncLock)
            {
                try
                {
                    Directory.CreateDirectory(ConfigDir);
                    JavaScriptSerializer ser = new JavaScriptSerializer();
                    string json = ser.Serialize(config);
                    File.WriteAllText(ConfigPath, json, Encoding.UTF8);
                }
                catch
                {
                }
            }
        }

        public static bool IsLaunchAtLoginEnabled()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(RunRegPath, false))
                {
                    if (key == null) return false;
                    object val = key.GetValue(RunValueName);
                    return val != null && !string.IsNullOrEmpty(val.ToString());
                }
            }
            catch
            {
                return false;
            }
        }

        public static void SetLaunchAtLogin(bool enable)
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(RunRegPath, true))
                {
                    if (key == null) return;
                    if (enable)
                    {
                        string exePath = Process.GetCurrentProcess().MainModule.FileName;
                        key.SetValue(RunValueName, "\"" + exePath + "\"");
                    }
                    else
                    {
                        key.DeleteValue(RunValueName, false);
                    }
                }
            }
            catch
            {
            }
        }
    }

    internal static class BrowserController
    {
        private static readonly HashSet<string> SupportedProcesses = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "chrome",
            "msedge",
            "brave"
        };

        private static readonly string[] SidePanelHandleKeywords = new string[]
        {
            "侧边栏大小调整",
            "side panel resize",
            "resize side panel"
        };

        private static readonly string[] CloseSidePanelKeywords = new string[]
        {
            "关闭侧边栏",
            "close side panel",
            "关闭边栏",
            "close sidebar"
        };

        private static readonly string[] PinKeywords = new string[]
        {
            "固定到工具栏",
            "取消固定",
            "pin to toolbar",
            "unpin"
        };

        private static readonly string[] ShowSidePanelKeywords = new string[]
        {
            "显示侧边栏",
            "打开侧边栏",
            "show side panel",
            "open side panel",
            "侧边栏",
            "side panel"
        };

        private static readonly string[] ExtensionsButtonKeywords = new string[]
        {
            "扩展程序",
            "extensions"
        };

        public static List<BrowserWindowInfo> EnumerateBrowserWindows()
        {
            List<BrowserWindowInfo> results = new List<BrowserWindowInfo>();
            Dictionary<uint, string> procCache = new Dictionary<uint, string>();

            NativeMethods.EnumWindows(delegate (IntPtr hwnd, IntPtr lParam)
            {
                if (!NativeMethods.IsWindowVisible(hwnd) || NativeMethods.IsIconic(hwnd) || NativeMethods.IsWindowCloaked(hwnd))
                {
                    return true;
                }

                StringBuilder cls = new StringBuilder(64);
                NativeMethods.GetClassName(hwnd, cls, cls.Capacity);
                if (!cls.ToString().StartsWith("Chrome_WidgetWin_", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }

                uint pid;
                NativeMethods.GetWindowThreadProcessId(hwnd, out pid);
                string procName;
                if (!procCache.TryGetValue(pid, out procName))
                {
                    try
                    {
                        using (Process p = Process.GetProcessById((int)pid))
                        {
                            procName = p.ProcessName;
                        }
                    }
                    catch
                    {
                        procName = "";
                    }
                    procCache[pid] = procName;
                }

                if (!SupportedProcesses.Contains(procName))
                {
                    return true;
                }

                NativeMethods.RECT rect;
                if (!NativeMethods.GetWindowRect(hwnd, out rect))
                {
                    return true;
                }
                int width = rect.Right - rect.Left;
                int height = rect.Bottom - rect.Top;
                if (width < 300 || height < 200)
                {
                    return true;
                }

                BrowserWindowInfo info = InspectWindow(hwnd, procName, rect);
                if (info != null)
                {
                    results.Add(info);
                }
                return true;
            }, IntPtr.Zero);

            return results;
        }

        public static BrowserWindowInfo InspectWindow(IntPtr hwnd, string procName, NativeMethods.RECT rect)
        {
            try
            {
                AutomationElement root = AutomationElement.FromHandle(hwnd);
                if (root == null) return null;

                BrowserWindowInfo info = new BrowserWindowInfo();
                info.Hwnd = hwnd;
                info.ProcessName = procName;
                info.IsContentFullscreen = DetectContentFullscreen(hwnd, rect, root);
                info.SidePanel = DetectSidePanel(root);
                return info;
            }
            catch
            {
                return null;
            }
        }

        private static bool DetectContentFullscreen(IntPtr hwnd, NativeMethods.RECT rect, AutomationElement root)
        {
            IntPtr mon = NativeMethods.MonitorFromWindow(hwnd, NativeMethods.MONITOR_DEFAULTTONEAREST);
            if (mon == IntPtr.Zero) return false;

            NativeMethods.MONITORINFO mi = new NativeMethods.MONITORINFO();
            mi.cbSize = Marshal.SizeOf(typeof(NativeMethods.MONITORINFO));
            if (!NativeMethods.GetMonitorInfo(mon, ref mi)) return false;

            bool coversMonitor =
                rect.Left <= mi.rcMonitor.Left + 2 &&
                rect.Top <= mi.rcMonitor.Top + 2 &&
                rect.Right >= mi.rcMonitor.Right - 2 &&
                rect.Bottom >= mi.rcMonitor.Bottom - 2;

            if (!coversMonitor) return false;

            // Distinguish normal maximized window (or fullscreen with visible Chrome toolbar)
            // from content fullscreen where Chrome hides its top toolbar.
            bool hasVisibleToolbar = false;
            int visited = 0;
            WalkChromeUi(root, 400, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.ToolBar)
                {
                    System.Windows.Rect br = SafeBoundingRect(el);
                    if (!br.IsEmpty && br.Height > 12 && br.Width > 100 && br.Top >= mi.rcMonitor.Top - 4)
                    {
                        hasVisibleToolbar = true;
                        return false;
                    }
                }
                return true;
            });

            return !hasVisibleToolbar;
        }

        public static SidePanelInfo DetectSidePanel(AutomationElement root)
        {
            SidePanelInfo info = new SidePanelInfo();
            AutomationElement resizeHandle = null;
            AutomationElement closeBtn = null;
            AutomationElement pinBtn = null;

            int visited = 0;
            WalkChromeUi(root, 900, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                string name = SafeName(el);
                if (string.IsNullOrEmpty(name)) return true;
                string lower = name.ToLowerInvariant();

                if (resizeHandle == null && (ct == ControlType.Slider || ct == ControlType.Thumb || ct == ControlType.Custom))
                {
                    if (ContainsAny(lower, SidePanelHandleKeywords))
                    {
                        resizeHandle = el;
                    }
                }

                if (closeBtn == null && ct == ControlType.Button)
                {
                    if (ContainsAny(lower, CloseSidePanelKeywords))
                    {
                        closeBtn = el;
                    }
                }

                if (pinBtn == null && (ct == ControlType.Button || ct == ControlType.CheckBox))
                {
                    if (ContainsAny(lower, PinKeywords))
                    {
                        pinBtn = el;
                    }
                }

                if (resizeHandle != null && closeBtn != null)
                {
                    return false;
                }
                return true;
            });

            if (resizeHandle == null && closeBtn == null)
            {
                return info;
            }

            info.Open = true;
            info.CloseButton = closeBtn;

            AutomationElement anchor = closeBtn != null ? closeBtn : (pinBtn != null ? pinBtn : resizeHandle);
            if (anchor != null)
            {
                info.Title = FindSidePanelTitle(anchor);
            }
            return info;
        }

        private static string FindSidePanelTitle(AutomationElement anchor)
        {
            try
            {
                TreeWalker walker = TreeWalker.ControlViewWalker;
                AutomationElement current = anchor;
                for (int depth = 0; depth < 4 && current != null; depth++)
                {
                    AutomationElement parent = walker.GetParent(current);
                    if (parent == null) break;

                    string found = FindTitleInSubtree(parent, 60);
                    if (!string.IsNullOrEmpty(found))
                    {
                        return found;
                    }
                    current = parent;
                }
            }
            catch
            {
            }
            return "";
        }

        private static string FindTitleInSubtree(AutomationElement container, int maxNodes)
        {
            string title = "";
            int visited = 0;
            WalkChromeUi(container, maxNodes, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Text || ct == ControlType.ComboBox)
                {
                    string text = SafeName(el).Trim();
                    if (!string.IsNullOrEmpty(text) && !IsIgnoredHeaderText(text))
                    {
                        title = text;
                        return false;
                    }
                }
                return true;
            });
            return title;
        }

        private static bool IsIgnoredHeaderText(string text)
        {
            string lower = text.ToLowerInvariant();
            if (ContainsAny(lower, CloseSidePanelKeywords)) return true;
            if (ContainsAny(lower, PinKeywords)) return true;
            if (ContainsAny(lower, SidePanelHandleKeywords)) return true;
            if (lower == "关闭" || lower == "close" || lower == "更多选项" || lower == "more options") return true;
            return false;
        }

        public static bool CloseSidePanel(IntPtr hwnd, string panelTitle, ShortcutRule shortcut)
        {
            try
            {
                AutomationElement root = AutomationElement.FromHandle(hwnd);
                if (root == null) return false;

                // 1. Prefer silent shortcut if configured
                if (shortcut != null && shortcut.vk > 0)
                {
                    if (SendShortcutToWindow(hwnd, shortcut))
                    {
                        if (WaitForSidePanelState(root, false, 350))
                        {
                            return true;
                        }
                    }
                }

                // 2. Fallback: invoke the side panel close button
                SidePanelInfo current = DetectSidePanel(root);
                if (!current.Open) return true;
                if (current.CloseButton != null && TryInvoke(current.CloseButton))
                {
                    return WaitForSidePanelState(root, false, 400);
                }
            }
            catch
            {
            }
            return false;
        }

        public static bool ReopenSidePanel(IntPtr hwnd, string panelTitle, ShortcutRule shortcut)
        {
            try
            {
                AutomationElement root = AutomationElement.FromHandle(hwnd);
                if (root == null) return false;

                SidePanelInfo existing = DetectSidePanel(root);
                if (existing.Open) return true;

                // 1. Prefer silent shortcut if configured
                if (shortcut != null && shortcut.vk > 0)
                {
                    if (SendShortcutToWindow(hwnd, shortcut))
                    {
                        if (WaitForSidePanelState(root, true, 450))
                        {
                            return true;
                        }
                    }
                }

                // 2. Try pinned toolbar button matching title
                if (!string.IsNullOrEmpty(panelTitle))
                {
                    AutomationElement toolbarBtn = FindToolbarButtonForTitle(root, panelTitle);
                    if (toolbarBtn != null && TryInvoke(toolbarBtn))
                    {
                        if (WaitForSidePanelState(root, true, 500))
                        {
                            return true;
                        }
                    }

                    // 3. Try Extensions menu with scroll-into-view + prefix matching
                    if (TryOpenViaExtensionsMenu(root, panelTitle))
                    {
                        if (WaitForSidePanelState(root, true, 600))
                        {
                            return true;
                        }
                    }
                }

                // 4. Generic "Show side panel" button fallback
                AutomationElement genericBtn = FindGenericSidePanelButton(root);
                if (genericBtn != null && TryInvoke(genericBtn))
                {
                    return WaitForSidePanelState(root, true, 500);
                }
            }
            catch
            {
            }
            return false;
        }

        private static AutomationElement FindToolbarButtonForTitle(AutomationElement root, string panelTitle)
        {
            AutomationElement found = null;
            int visited = 0;
            WalkChromeUi(root, 600, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.ToolBar)
                {
                    AutomationElement match = FindMatchingButtonInContainer(el, panelTitle, 250);
                    if (match != null)
                    {
                        found = match;
                        return false;
                    }
                }
                return true;
            });
            return found;
        }

        private static AutomationElement FindMatchingButtonInContainer(AutomationElement container, string targetTitle, int maxNodes)
        {
            AutomationElement best = null;
            int visited = 0;
            WalkChromeUi(container, maxNodes, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Button || ct == ControlType.MenuItem || ct == ControlType.SplitButton || ct == ControlType.CheckBox)
                {
                    string name = SafeName(el);
                    if (string.IsNullOrEmpty(name)) return true;
                    string lower = name.ToLowerInvariant();
                    if (ContainsAny(lower, CloseSidePanelKeywords)) return true;

                    if (TitlesMatch(name, targetTitle))
                    {
                        best = el;
                        return false;
                    }
                }
                return true;
            });
            return best;
        }

        private static bool TryOpenViaExtensionsMenu(AutomationElement root, string panelTitle)
        {
            AutomationElement extBtn = null;
            int visited = 0;
            WalkChromeUi(root, 600, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Button || ct == ControlType.MenuItem)
                {
                    string name = SafeName(el).ToLowerInvariant();
                    if (!string.IsNullOrEmpty(name) && ContainsAny(name, ExtensionsButtonKeywords))
                    {
                        extBtn = el;
                        return false;
                    }
                }
                return true;
            });

            if (extBtn == null || !TryInvoke(extBtn)) return false;

            Thread.Sleep(220);

            AutomationElement targetItem = null;
            int menuVisited = 0;
            WalkChromeUi(root, 2000, ref menuVisited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Button || ct == ControlType.MenuItem || ct == ControlType.ListItem)
                {
                    string name = SafeName(el);
                    if (!string.IsNullOrEmpty(name) && !ContainsAny(name.ToLowerInvariant(), CloseSidePanelKeywords))
                    {
                        if (TitlesMatch(name, panelTitle))
                        {
                            targetItem = el;
                            return false;
                        }
                    }
                }
                return true;
            });

            if (targetItem != null)
            {
                TryScrollIntoView(targetItem);
                Thread.Sleep(60);
                return TryInvoke(targetItem);
            }

            // Close the extensions popup if nothing matched
            try { TryInvoke(extBtn); } catch { }
            return false;
        }

        private static AutomationElement FindGenericSidePanelButton(AutomationElement root)
        {
            AutomationElement btn = null;
            int visited = 0;
            WalkChromeUi(root, 500, ref visited, delegate (AutomationElement el)
            {
                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Button || ct == ControlType.CheckBox)
                {
                    string lower = SafeName(el).ToLowerInvariant();
                    if (!string.IsNullOrEmpty(lower) &&
                        !ContainsAny(lower, CloseSidePanelKeywords) &&
                        ContainsAny(lower, ShowSidePanelKeywords))
                    {
                        btn = el;
                        return false;
                    }
                }
                return true;
            });
            return btn;
        }

        public static bool TitlesMatch(string candidateRaw, string targetRaw)
        {
            if (string.IsNullOrEmpty(candidateRaw) || string.IsNullOrEmpty(targetRaw)) return false;

            string candidateFirst = FirstLine(candidateRaw).Trim();
            string targetFirst = FirstLine(targetRaw).Trim();
            if (string.IsNullOrEmpty(candidateFirst) || string.IsNullOrEmpty(targetFirst)) return false;

            if (string.Equals(candidateFirst, targetFirst, StringComparison.OrdinalIgnoreCase)) return true;

            string candCore = ExtractCoreTitle(candidateFirst);
            string targCore = ExtractCoreTitle(targetFirst);

            if (!string.IsNullOrEmpty(candCore) && !string.IsNullOrEmpty(targCore))
            {
                if (string.Equals(candCore, targCore, StringComparison.OrdinalIgnoreCase)) return true;
                if (candCore.Length >= 3 && targCore.IndexOf(candCore, StringComparison.OrdinalIgnoreCase) >= 0) return true;
                if (targCore.Length >= 3 && candCore.IndexOf(targCore, StringComparison.OrdinalIgnoreCase) >= 0) return true;
            }
            return false;
        }

        private static string FirstLine(string s)
        {
            int idx = s.IndexOfAny(new char[] { '\r', '\n' });
            return idx >= 0 ? s.Substring(0, idx) : s;
        }

        private static string ExtractCoreTitle(string s)
        {
            string[] seps = new string[] { ": ", "：", " - ", " — ", " | " };
            string result = s;
            foreach (string sep in seps)
            {
                int idx = result.IndexOf(sep, StringComparison.Ordinal);
                if (idx > 0)
                {
                    result = result.Substring(0, idx);
                }
            }
            return result.Trim();
        }

        public static ShortcutRule FindMatchingShortcut(AppConfig config, string panelTitle)
        {
            if (config == null || config.shortcuts == null || string.IsNullOrEmpty(panelTitle)) return null;

            ShortcutRule exact;
            if (config.shortcuts.TryGetValue(panelTitle.Trim(), out exact))
            {
                return exact;
            }

            foreach (KeyValuePair<string, ShortcutRule> kv in config.shortcuts)
            {
                if (TitlesMatch(kv.Key, panelTitle))
                {
                    return kv.Value;
                }
            }
            return null;
        }

        private static bool SendShortcutToWindow(IntPtr hwnd, ShortcutRule rule)
        {
            try
            {
                if (NativeMethods.GetForegroundWindow() != hwnd)
                {
                    NativeMethods.SetForegroundWindow(hwnd);
                    Thread.Sleep(50);
                }

                List<ushort> mods = new List<ushort>();
                if (rule.ctrl) mods.Add(0x11);  // VK_CONTROL
                if (rule.alt) mods.Add(0x12);   // VK_MENU
                if (rule.shift) mods.Add(0x10); // VK_SHIFT
                if (rule.win) mods.Add(0x5B);   // VK_LWIN

                List<NativeMethods.INPUT> inputs = new List<NativeMethods.INPUT>();
                foreach (ushort m in mods)
                {
                    inputs.Add(MakeKeyInput(m, false));
                }
                inputs.Add(MakeKeyInput((ushort)rule.vk, false));
                inputs.Add(MakeKeyInput((ushort)rule.vk, true));
                for (int i = mods.Count - 1; i >= 0; i--)
                {
                    inputs.Add(MakeKeyInput(mods[i], true));
                }

                uint sent = NativeMethods.SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf(typeof(NativeMethods.INPUT)));
                return sent == inputs.Count;
            }
            catch
            {
                return false;
            }
        }

        private static NativeMethods.INPUT MakeKeyInput(ushort vk, bool keyUp)
        {
            NativeMethods.INPUT inp = new NativeMethods.INPUT();
            inp.type = NativeMethods.INPUT_KEYBOARD;
            inp.U.ki.wVk = vk;
            inp.U.ki.wScan = 0;
            inp.U.ki.dwFlags = keyUp ? NativeMethods.KEYEVENTF_KEYUP : 0;
            inp.U.ki.time = 0;
            inp.U.ki.dwExtraInfo = IntPtr.Zero;
            return inp;
        }

        private static bool WaitForSidePanelState(AutomationElement root, bool expectedOpen, int timeoutMs)
        {
            Stopwatch sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                Thread.Sleep(70);
                SidePanelInfo state = DetectSidePanel(root);
                if (state.Open == expectedOpen) return true;
            }
            return false;
        }

        private static void TryScrollIntoView(AutomationElement el)
        {
            try
            {
                object patObj;
                if (el.TryGetCurrentPattern(ScrollItemPattern.Pattern, out patObj))
                {
                    ScrollItemPattern sip = patObj as ScrollItemPattern;
                    if (sip != null) sip.ScrollIntoView();
                }
            }
            catch
            {
            }
        }

        private static bool TryInvoke(AutomationElement el)
        {
            try
            {
                object patObj;
                if (el.TryGetCurrentPattern(InvokePattern.Pattern, out patObj))
                {
                    InvokePattern ip = patObj as InvokePattern;
                    if (ip != null)
                    {
                        ip.Invoke();
                        return true;
                    }
                }
                if (el.TryGetCurrentPattern(TogglePattern.Pattern, out patObj))
                {
                    TogglePattern tp = patObj as TogglePattern;
                    if (tp != null)
                    {
                        tp.Toggle();
                        return true;
                    }
                }
                if (el.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out patObj))
                {
                    ExpandCollapsePattern ep = patObj as ExpandCollapsePattern;
                    if (ep != null)
                    {
                        ep.Expand();
                        return true;
                    }
                }
            }
            catch
            {
            }
            return false;
        }

        private static void WalkChromeUi(AutomationElement root, int maxNodes, ref int visited, Func<AutomationElement, bool> visitor)
        {
            if (root == null) return;
            Queue<AutomationElement> queue = new Queue<AutomationElement>();
            queue.Enqueue(root);
            TreeWalker walker = TreeWalker.ControlViewWalker;

            while (queue.Count > 0 && visited < maxNodes)
            {
                AutomationElement el = queue.Dequeue();
                visited++;

                if (!visitor(el)) return;

                ControlType ct = SafeControlType(el);
                if (ct == ControlType.Document || ct == ControlType.Tab || ct == ControlType.TabItem)
                {
                    continue;
                }

                try
                {
                    AutomationElement child = walker.GetFirstChild(el);
                    while (child != null && visited + queue.Count < maxNodes)
                    {
                        queue.Enqueue(child);
                        child = walker.GetNextSibling(child);
                    }
                }
                catch
                {
                }
            }
        }

        private static ControlType SafeControlType(AutomationElement el)
        {
            try { return el.Current.ControlType; }
            catch { return null; }
        }

        private static string SafeName(AutomationElement el)
        {
            try
            {
                string n = el.Current.Name;
                return n == null ? "" : n;
            }
            catch
            {
                return "";
            }
        }

        private static System.Windows.Rect SafeBoundingRect(AutomationElement el)
        {
            try { return el.Current.BoundingRectangle; }
            catch { return System.Windows.Rect.Empty; }
        }

        private static bool ContainsAny(string haystackLower, string[] keywords)
        {
            foreach (string kw in keywords)
            {
                if (haystackLower.IndexOf(kw, StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    return true;
                }
            }
            return false;
        }
    }

    internal class WindowMonitorState
    {
        public bool WasFullscreen;
        public bool ClosedByUs;
        public string SavedPanelTitle;
        public bool UserIntervened;
        public DateTime IgnoreUntilUtc;
        public bool LastPanelOpenDuringFs;

        public WindowMonitorState()
        {
            SavedPanelTitle = "";
            IgnoreUntilUtc = DateTime.MinValue;
        }
    }

    internal class FullscreenMonitorEngine : IDisposable
    {
        private readonly Dictionary<IntPtr, WindowMonitorState> _states = new Dictionary<IntPtr, WindowMonitorState>();
        private readonly object _lock = new object();
        private AppConfig _config;
        private Thread _thread;
        private volatile bool _running;

        public FullscreenMonitorEngine(AppConfig initialConfig)
        {
            _config = initialConfig;
        }

        public void UpdateConfig(AppConfig config)
        {
            lock (_lock)
            {
                _config = config;
            }
        }

        public void Start()
        {
            if (_running) return;
            _running = true;
            _thread = new Thread(PollLoop);
            _thread.IsBackground = true;
            _thread.SetApartmentState(ApartmentState.MTA);
            _thread.Start();
        }

        public void Stop()
        {
            _running = false;
            if (_thread != null && _thread.IsAlive)
            {
                _thread.Join(800);
            }
        }

        public void Dispose()
        {
            Stop();
        }

        private void PollLoop()
        {
            while (_running)
            {
                try
                {
                    AppConfig cfg;
                    lock (_lock)
                    {
                        cfg = _config;
                    }

                    if (cfg != null && cfg.enabled)
                    {
                        Tick(cfg);
                    }
                }
                catch
                {
                }
                Thread.Sleep(200);
            }
        }

        private void Tick(AppConfig cfg)
        {
            List<BrowserWindowInfo> windows = BrowserController.EnumerateBrowserWindows();
            HashSet<IntPtr> alive = new HashSet<IntPtr>();

            foreach (BrowserWindowInfo win in windows)
            {
                alive.Add(win.Hwnd);

                WindowMonitorState st;
                if (!_states.TryGetValue(win.Hwnd, out st))
                {
                    st = new WindowMonitorState();
                    _states[win.Hwnd] = st;
                }

                bool nowFs = win.IsContentFullscreen;
                bool panelOpen = win.SidePanel.Open;

                if (nowFs && !st.WasFullscreen)
                {
                    // Just entered content fullscreen
                    st.WasFullscreen = true;
                    st.UserIntervened = false;
                    st.ClosedByUs = false;
                    st.SavedPanelTitle = "";

                    if (panelOpen)
                    {
                        st.SavedPanelTitle = win.SidePanel.Title;
                        ShortcutRule rule = BrowserController.FindMatchingShortcut(cfg, st.SavedPanelTitle);
                        if (BrowserController.CloseSidePanel(win.Hwnd, st.SavedPanelTitle, rule))
                        {
                            st.ClosedByUs = true;
                            st.IgnoreUntilUtc = DateTime.UtcNow.AddMilliseconds(600);
                            st.LastPanelOpenDuringFs = false;
                        }
                    }
                    else
                    {
                        st.LastPanelOpenDuringFs = false;
                    }
                }
                else if (nowFs && st.WasFullscreen)
                {
                    // Staying in fullscreen: detect manual user toggle after grace period
                    if (st.ClosedByUs && !st.UserIntervened && DateTime.UtcNow >= st.IgnoreUntilUtc)
                    {
                        if (panelOpen != st.LastPanelOpenDuringFs)
                        {
                            st.UserIntervened = true;
                        }
                    }
                    st.LastPanelOpenDuringFs = panelOpen;
                }
                else if (!nowFs && st.WasFullscreen)
                {
                    // Just exited content fullscreen
                    st.WasFullscreen = false;
                    bool shouldRestore = st.ClosedByUs && !st.UserIntervened && !panelOpen;
                    string titleToRestore = st.SavedPanelTitle;

                    st.ClosedByUs = false;
                    st.UserIntervened = false;
                    st.SavedPanelTitle = "";

                    if (shouldRestore)
                    {
                        Thread.Sleep(180);
                        ShortcutRule rule = BrowserController.FindMatchingShortcut(cfg, titleToRestore);
                        BrowserController.ReopenSidePanel(win.Hwnd, titleToRestore, rule);
                    }
                }
            }

            // Cleanup closed windows
            List<IntPtr> stale = new List<IntPtr>();
            foreach (IntPtr key in _states.Keys)
            {
                if (!alive.Contains(key)) stale.Add(key);
            }
            foreach (IntPtr key in stale)
            {
                _states.Remove(key);
            }
        }
    }

    internal static class IconFactory
    {
        public static Icon CreateTrayIcon()
        {
            using (Bitmap bmp = new Bitmap(32, 32))
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);

                using (GraphicsPath bg = RoundedRect(new Rectangle(1, 1, 30, 30), 7))
                using (LinearGradientBrush brush = new LinearGradientBrush(
                    new Point(0, 0), new Point(32, 32),
                    Color.FromArgb(64, 114, 245),
                    Color.FromArgb(52, 84, 209)))
                {
                    g.FillPath(brush, bg);
                }

                using (Pen borderPen = new Pen(Color.White, 2.2f))
                using (GraphicsPath frame = RoundedRect(new Rectangle(6, 7, 20, 18), 3))
                {
                    g.DrawPath(borderPen, frame);
                }

                // Side panel bar on the right
                using (SolidBrush panelBrush = new SolidBrush(Color.FromArgb(220, 255, 255, 255)))
                {
                    g.FillRectangle(panelBrush, 19, 8, 6, 16);
                }

                // Play triangle on the left
                Point[] tri = new Point[]
                {
                    new Point(10, 12),
                    new Point(10, 20),
                    new Point(16, 16)
                };
                using (SolidBrush playBrush = new SolidBrush(Color.White))
                {
                    g.FillPolygon(playBrush, tri);
                }

                IntPtr hIcon = bmp.GetHicon();
                try
                {
                    Icon tmp = Icon.FromHandle(hIcon);
                    return (Icon)tmp.Clone();
                }
                finally
                {
                    NativeMethods.DestroyIcon(hIcon);
                }
            }
        }

        private static GraphicsPath RoundedRect(Rectangle bounds, int radius)
        {
            int d = radius * 2;
            GraphicsPath path = new GraphicsPath();
            path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
            path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
            path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }
    }

    internal class SettingsForm : Form
    {
        private readonly Action<AppConfig> _onConfigChanged;
        private AppConfig _config;
        private ShortcutRule _pendingShortcut;

        private CheckBox _enabledToggle;
        private Label _statusSubtitle;
        private TextBox _panelNameBox;
        private TextBox _shortcutBox;
        private Button _detectBtn;
        private Button _saveRuleBtn;
        private ListView _rulesList;
        private Button _deleteRuleBtn;
        private CheckBox _loginToggle;
        private Label _feedbackLabel;

        public SettingsForm(AppConfig config, Action<AppConfig> onConfigChanged)
        {
            _config = config;
            _onConfigChanged = onConfigChanged;
            _pendingShortcut = null;

            Text = "Auto Side Panel";
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = true;
            StartPosition = FormStartPosition.CenterScreen;
            ClientSize = new Size(460, 520);
            BackColor = Color.FromArgb(248, 249, 252);
            Font = new Font("Segoe UI", 9.5f);
            Icon = IconFactory.CreateTrayIcon();

            BuildUi();
            SyncFromConfig();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                return;
            }
            base.OnFormClosing(e);
        }

        private void BuildUi()
        {
            // Header card
            Panel header = new Panel();
            header.Location = new Point(16, 14);
            header.Size = new Size(428, 66);
            header.BackColor = Color.White;
            header.BorderStyle = BorderStyle.FixedSingle;

            Label titleLbl = new Label();
            titleLbl.Text = "Auto Side Panel";
            titleLbl.Font = new Font("Segoe UI Semibold", 13f);
            titleLbl.ForeColor = Color.FromArgb(24, 28, 36);
            titleLbl.Location = new Point(14, 10);
            titleLbl.AutoSize = true;

            _statusSubtitle = new Label();
            _statusSubtitle.Location = new Point(14, 37);
            _statusSubtitle.Size = new Size(270, 20);
            _statusSubtitle.ForeColor = Color.FromArgb(95, 105, 120);

            _enabledToggle = new CheckBox();
            _enabledToggle.Text = "启用自动收起";
            _enabledToggle.Location = new Point(304, 21);
            _enabledToggle.AutoSize = true;
            _enabledToggle.CheckedChanged += delegate
            {
                _config.enabled = _enabledToggle.Checked;
                ConfigStore.Save(_config);
                _onConfigChanged(_config);
                UpdateStatusText();
            };

            header.Controls.Add(titleLbl);
            header.Controls.Add(_statusSubtitle);
            header.Controls.Add(_enabledToggle);
            Controls.Add(header);

            // Shortcut section
            GroupBox scGroup = new GroupBox();
            scGroup.Text = "侧边栏快捷键（优先无感开关）";
            scGroup.Location = new Point(16, 92);
            scGroup.Size = new Size(428, 292);
            scGroup.BackColor = Color.White;

            Label nameLbl = new Label();
            nameLbl.Text = "侧边栏名称";
            nameLbl.Location = new Point(14, 28);
            nameLbl.AutoSize = true;
            nameLbl.ForeColor = Color.FromArgb(70, 80, 95);

            _panelNameBox = new TextBox();
            _panelNameBox.Location = new Point(14, 50);
            _panelNameBox.Size = new Size(268, 26);

            _detectBtn = new Button();
            _detectBtn.Text = "读取当前侧边栏";
            _detectBtn.Location = new Point(290, 48);
            _detectBtn.Size = new Size(124, 28);
            _detectBtn.Click += OnDetectCurrentSidePanel;

            Label keyLbl = new Label();
            keyLbl.Text = "快捷键（点击下方输入框后直接按下组合键，Esc 清除）";
            keyLbl.Location = new Point(14, 86);
            keyLbl.AutoSize = true;
            keyLbl.ForeColor = Color.FromArgb(70, 80, 95);

            _shortcutBox = new TextBox();
            _shortcutBox.Location = new Point(14, 108);
            _shortcutBox.Size = new Size(310, 26);
            _shortcutBox.ReadOnly = true;
            _shortcutBox.BackColor = Color.FromArgb(245, 247, 252);
            _shortcutBox.Text = "点击此处后直接按下快捷键…";
            _shortcutBox.ForeColor = Color.Gray;
            _shortcutBox.Enter += delegate
            {
                if (_pendingShortcut == null)
                {
                    _shortcutBox.Text = "请按下组合键…";
                    _shortcutBox.ForeColor = Color.FromArgb(40, 90, 220);
                }
            };
            _shortcutBox.Leave += delegate
            {
                if (_pendingShortcut == null)
                {
                    _shortcutBox.Text = "点击此处后直接按下快捷键…";
                    _shortcutBox.ForeColor = Color.Gray;
                }
            };
            _shortcutBox.KeyDown += OnShortcutKeyDown;

            _saveRuleBtn = new Button();
            _saveRuleBtn.Text = "保存";
            _saveRuleBtn.Location = new Point(332, 106);
            _saveRuleBtn.Size = new Size(82, 28);
            _saveRuleBtn.Click += OnSaveRule;

            _feedbackLabel = new Label();
            _feedbackLabel.Location = new Point(14, 140);
            _feedbackLabel.Size = new Size(400, 18);
            _feedbackLabel.ForeColor = Color.FromArgb(40, 110, 210);
            _feedbackLabel.Text = "";

            _rulesList = new ListView();
            _rulesList.Location = new Point(14, 162);
            _rulesList.Size = new Size(400, 88);
            _rulesList.View = View.Details;
            _rulesList.FullRowSelect = true;
            _rulesList.GridLines = true;
            _rulesList.HeaderStyle = ColumnHeaderStyle.Nonclickable;
            _rulesList.Columns.Add("侧边栏", 230);
            _rulesList.Columns.Add("快捷键", 145);

            _deleteRuleBtn = new Button();
            _deleteRuleBtn.Text = "删除选中";
            _deleteRuleBtn.Location = new Point(332, 256);
            _deleteRuleBtn.Size = new Size(82, 26);
            _deleteRuleBtn.Click += OnDeleteRule;

            scGroup.Controls.Add(nameLbl);
            scGroup.Controls.Add(_panelNameBox);
            scGroup.Controls.Add(_detectBtn);
            scGroup.Controls.Add(keyLbl);
            scGroup.Controls.Add(_shortcutBox);
            scGroup.Controls.Add(_saveRuleBtn);
            scGroup.Controls.Add(_feedbackLabel);
            scGroup.Controls.Add(_rulesList);
            scGroup.Controls.Add(_deleteRuleBtn);
            Controls.Add(scGroup);

            // Concise limitation/priority note
            Panel notePanel = new Panel();
            notePanel.Location = new Point(16, 396);
            notePanel.Size = new Size(428, 66);
            notePanel.BackColor = Color.FromArgb(241, 245, 254);
            notePanel.BorderStyle = BorderStyle.FixedSingle;

            Label noteLbl = new Label();
            noteLbl.Location = new Point(10, 8);
            noteLbl.Size = new Size(408, 50);
            noteLbl.ForeColor = Color.FromArgb(55, 68, 92);
            noteLbl.Font = new Font("Segoe UI", 8.5f);
            noteLbl.Text = "切换顺序：优先使用上方配置的快捷键（无感）；未配置时依次尝试已固定在工具栏的按钮和扩展程序菜单。如果扩展藏在菜单较深位置，建议配置快捷键或将其固定到工具栏。";
            notePanel.Controls.Add(noteLbl);
            Controls.Add(notePanel);

            // Footer
            _loginToggle = new CheckBox();
            _loginToggle.Text = "开机自动启动";
            _loginToggle.Location = new Point(18, 478);
            _loginToggle.AutoSize = true;
            _loginToggle.Checked = ConfigStore.IsLaunchAtLoginEnabled();
            _loginToggle.CheckedChanged += delegate
            {
                ConfigStore.SetLaunchAtLogin(_loginToggle.Checked);
            };
            Controls.Add(_loginToggle);

            Label verLbl = new Label();
            verLbl.Text = "v2.0.0 · 纯本地运行";
            verLbl.ForeColor = Color.Gray;
            verLbl.Location = new Point(316, 480);
            verLbl.Size = new Size(128, 20);
            verLbl.TextAlign = ContentAlignment.MiddleRight;
            Controls.Add(verLbl);
        }

        public void RefreshFromExternalConfig(AppConfig config)
        {
            _config = config;
            SyncFromConfig();
        }

        private void SyncFromConfig()
        {
            _enabledToggle.Checked = _config.enabled;
            UpdateStatusText();
            RefreshRulesList();
        }

        private void UpdateStatusText()
        {
            _statusSubtitle.Text = _config.enabled
                ? "正在监听浏览器全屏状态"
                : "已暂停自动收起侧边栏";
        }

        private void RefreshRulesList()
        {
            _rulesList.Items.Clear();
            foreach (KeyValuePair<string, ShortcutRule> kv in _config.shortcuts)
            {
                ListViewItem item = new ListViewItem(kv.Key);
                item.SubItems.Add(kv.Value.DisplayText());
                _rulesList.Items.Add(item);
            }
        }

        private void OnDetectCurrentSidePanel(object sender, EventArgs e)
        {
            _feedbackLabel.Text = "正在读取浏览器侧边栏…";
            Application.DoEvents();

            List<BrowserWindowInfo> wins = BrowserController.EnumerateBrowserWindows();
            foreach (BrowserWindowInfo w in wins)
            {
                if (w.SidePanel.Open && !string.IsNullOrEmpty(w.SidePanel.Title))
                {
                    _panelNameBox.Text = w.SidePanel.Title;
                    _feedbackLabel.Text = "已识别当前侧边栏：" + w.SidePanel.Title;
                    return;
                }
            }
            _feedbackLabel.Text = "未检测到已打开的浏览器侧边栏，请先打开侧边栏后重试。";
        }

        private void OnShortcutKeyDown(object sender, KeyEventArgs e)
        {
            e.SuppressKeyPress = true;
            e.Handled = true;

            if (e.KeyCode == Keys.Escape)
            {
                _pendingShortcut = null;
                _shortcutBox.Text = "点击此处后直接按下快捷键…";
                _shortcutBox.ForeColor = Color.Gray;
                return;
            }

            if (e.KeyCode == Keys.ControlKey || e.KeyCode == Keys.ShiftKey ||
                e.KeyCode == Keys.Menu || e.KeyCode == Keys.LWin || e.KeyCode == Keys.RWin)
            {
                return;
            }

            bool hasMod = e.Control || e.Alt || e.Shift;
            if (!hasMod && (e.KeyCode < Keys.F1 || e.KeyCode > Keys.F12))
            {
                _feedbackLabel.Text = "请包含至少一个修饰键（Ctrl / Alt / Shift），或使用功能键。";
                return;
            }

            ShortcutRule rule = new ShortcutRule();
            rule.ctrl = e.Control;
            rule.alt = e.Alt;
            rule.shift = e.Shift;
            rule.win = false;
            rule.vk = (int)e.KeyCode;
            rule.key = FormatKeyName(e.KeyCode);

            _pendingShortcut = rule;
            _shortcutBox.Text = rule.DisplayText();
            _shortcutBox.ForeColor = Color.FromArgb(24, 28, 36);
            _feedbackLabel.Text = "";
        }

        private static string FormatKeyName(Keys code)
        {
            if (code >= Keys.D0 && code <= Keys.D9)
            {
                return ((char)('0' + (code - Keys.D0))).ToString();
            }
            return code.ToString();
        }

        private void OnSaveRule(object sender, EventArgs e)
        {
            string name = _panelNameBox.Text.Trim();
            if (string.IsNullOrEmpty(name))
            {
                _feedbackLabel.Text = "请先填写或读取侧边栏名称。";
                return;
            }
            if (_pendingShortcut == null || _pendingShortcut.vk <= 0)
            {
                _feedbackLabel.Text = "请先录制快捷键。";
                return;
            }

            _config.shortcuts[name] = _pendingShortcut;
            ConfigStore.Save(_config);
            _onConfigChanged(_config);
            RefreshRulesList();

            _panelNameBox.Text = "";
            _pendingShortcut = null;
            _shortcutBox.Text = "点击此处后直接按下快捷键…";
            _shortcutBox.ForeColor = Color.Gray;
            _feedbackLabel.Text = "已保存快捷键规则：" + name;
        }

        private void OnDeleteRule(object sender, EventArgs e)
        {
            if (_rulesList.SelectedItems.Count == 0) return;
            string name = _rulesList.SelectedItems[0].Text;
            if (_config.shortcuts.Remove(name))
            {
                ConfigStore.Save(_config);
                _onConfigChanged(_config);
                RefreshRulesList();
                _feedbackLabel.Text = "已删除：" + name;
            }
        }
    }

    internal class TrayAppContext : ApplicationContext
    {
        private readonly NotifyIcon _trayIcon;
        private readonly ToolStripMenuItem _statusItem;
        private readonly ToolStripMenuItem _toggleItem;
        private readonly FullscreenMonitorEngine _engine;
        private readonly HiddenMessageWindow _msgWindow;
        private AppConfig _config;
        private SettingsForm _settingsForm;

        public TrayAppContext(uint showMessageId)
        {
            _config = ConfigStore.Load();
            _engine = new FullscreenMonitorEngine(_config);

            _statusItem = new ToolStripMenuItem();
            _statusItem.Enabled = false;

            _toggleItem = new ToolStripMenuItem("启用自动收起");
            _toggleItem.Click += delegate
            {
                _config.enabled = !_config.enabled;
                ConfigStore.Save(_config);
                OnConfigChanged(_config);
                if (_settingsForm != null && !_settingsForm.IsDisposed)
                {
                    _settingsForm.RefreshFromExternalConfig(_config);
                }
            };

            ToolStripMenuItem openItem = new ToolStripMenuItem("打开设置…");
            openItem.Font = new Font(openItem.Font, FontStyle.Bold);
            openItem.Click += delegate { ShowSettings(); };

            ToolStripMenuItem quitItem = new ToolStripMenuItem("退出");
            quitItem.Click += delegate { ExitApp(); };

            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Items.Add(_statusItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(_toggleItem);
            menu.Items.Add(openItem);
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add(quitItem);

            _trayIcon = new NotifyIcon();
            _trayIcon.Icon = IconFactory.CreateTrayIcon();
            _trayIcon.Text = "Auto Side Panel";
            _trayIcon.ContextMenuStrip = menu;
            _trayIcon.Visible = true;
            _trayIcon.DoubleClick += delegate { ShowSettings(); };

            _msgWindow = new HiddenMessageWindow(showMessageId, ShowSettings);

            UpdateMenuState();
            _engine.Start();
            ShowSettings();
        }

        private void OnConfigChanged(AppConfig cfg)
        {
            _config = cfg;
            _engine.UpdateConfig(cfg);
            UpdateMenuState();
        }

        private void UpdateMenuState()
        {
            _toggleItem.Checked = _config.enabled;
            _statusItem.Text = _config.enabled ? "运行中 · 自动收起已开启" : "已暂停";
        }

        private void ShowSettings()
        {
            if (_settingsForm == null || _settingsForm.IsDisposed)
            {
                _settingsForm = new SettingsForm(_config, OnConfigChanged);
            }
            if (!_settingsForm.Visible)
            {
                _settingsForm.Show();
            }
            if (_settingsForm.WindowState == FormWindowState.Minimized)
            {
                _settingsForm.WindowState = FormWindowState.Normal;
            }
            _settingsForm.Activate();
        }

        private void ExitApp()
        {
            _engine.Stop();
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
            _msgWindow.DestroyHandle();
            if (_settingsForm != null && !_settingsForm.IsDisposed)
            {
                _settingsForm.Dispose();
            }
            ExitThread();
        }
    }

    internal class HiddenMessageWindow : NativeWindow
    {
        private readonly uint _showMsg;
        private readonly Action _onShow;

        public HiddenMessageWindow(uint showMsg, Action onShow)
        {
            _showMsg = showMsg;
            _onShow = onShow;
            CreateHandle(new CreateParams());
        }

        protected override void WndProc(ref Message m)
        {
            if ((uint)m.Msg == _showMsg && _showMsg != 0)
            {
                _onShow();
                return;
            }
            base.WndProc(ref m);
        }
    }

    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            NativeMethods.SetProcessDPIAware();

            if (args != null && args.Length > 0 && string.Equals(args[0], "--inspect", StringComparison.OrdinalIgnoreCase))
            {
                RunInspect();
                return;
            }

            uint showMsg = NativeMethods.RegisterWindowMessage("AutoSidePanel_ShowSettings");
            bool createdNew;
            using (Mutex mutex = new Mutex(true, @"Global\AutoSidePanelApp", out createdNew))
            {
                if (!createdNew)
                {
                    NativeMethods.PostMessage((IntPtr)NativeMethods.HWND_BROADCAST, showMsg, IntPtr.Zero, IntPtr.Zero);
                    return;
                }

                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new TrayAppContext(showMsg));
            }
        }

        private static void RunInspect()
        {
            List<BrowserWindowInfo> wins = BrowserController.EnumerateBrowserWindows();
            List<object> list = new List<object>();
            foreach (BrowserWindowInfo w in wins)
            {
                Dictionary<string, object> item = new Dictionary<string, object>();
                item["hwnd"] = w.Hwnd.ToInt64();
                item["process"] = w.ProcessName;
                item["isContentFullscreen"] = w.IsContentFullscreen;
                item["sidePanelOpen"] = w.SidePanel.Open;
                item["sidePanelTitle"] = w.SidePanel.Title;
                list.Add(item);
            }
            JavaScriptSerializer ser = new JavaScriptSerializer();
            Console.WriteLine(ser.Serialize(list));
        }
    }
}
