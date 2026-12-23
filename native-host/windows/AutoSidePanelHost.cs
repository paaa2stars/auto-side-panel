using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Automation;

namespace AutoSidePanelHost
{
    internal sealed class WindowHint
    {
        public int windowId { get; set; }
        public string tabTitle { get; set; }
        public double left { get; set; }
        public double top { get; set; }
        public double width { get; set; }
        public double height { get; set; }
        public string state { get; set; }
    }

    internal sealed class SavedPanel
    {
        public bool isOpen { get; set; }
        public string title { get; set; }
        public string toolbarButtonName { get; set; }
        public string toolbarButtonDescription { get; set; }
        public bool? isPinned { get; set; }
        public string builtinKind { get; set; }
    }

    internal sealed class ShortcutSpec
    {
        public string code { get; set; }
        public bool meta { get; set; }
        public bool ctrl { get; set; }
        public bool alt { get; set; }
        public bool shift { get; set; }
        public string display { get; set; }
    }

    internal sealed class ShortcutRule
    {
        public string match { get; set; }
        public ShortcutSpec shortcut { get; set; }
    }

    internal sealed class IncomingMessage
    {
        public string requestId { get; set; }
        public string action { get; set; }
        public string sessionId { get; set; }
        public bool shouldReopen { get; set; }
        public SavedPanel savedPanel { get; set; }
        public ShortcutSpec shortcut { get; set; }
        public List<ShortcutRule> shortcutRules { get; set; }
        public WindowHint window { get; set; }
    }

    internal sealed class NodeSnapshot
    {
        public AutomationElement Element { get; set; }
        public ControlType ControlType { get; set; }
        public string Name { get; set; }
        public string HelpText { get; set; }
        public string ClassName { get; set; }
        public string AutomationId { get; set; }
        public Rect Bounds { get; set; }

        public string PrimaryLabel
        {
            get
            {
                if (!string.IsNullOrWhiteSpace(Name)) return Name.Trim();
                if (!string.IsNullOrWhiteSpace(HelpText)) return HelpText.Trim();
                return "";
            }
        }

        public string CombinedText
        {
            get
            {
                return string.Join(" | ", new[] { Name, HelpText, ClassName, AutomationId }
                    .Where(s => !string.IsNullOrWhiteSpace(s)));
            }
        }
    }

    internal sealed class DetectedPanel
    {
        public AutomationElement Container { get; set; }
        public AutomationElement ResizeHandle { get; set; }
        public AutomationElement CloseButton { get; set; }
        public SavedPanel Saved { get; set; }
    }

    internal sealed class NativeMessenger
    {
        private readonly Stream _stdin = Console.OpenStandardInput();
        private readonly Stream _stdout = Console.OpenStandardOutput();
        private readonly object _writeLock = new object();
        private readonly JavaScriptSerializer _serializer = new JavaScriptSerializer { MaxJsonLength = 10 * 1024 * 1024 };

        public IncomingMessage ReadMessage()
        {
            var lenBuf = new byte[4];
            if (!ReadExact(lenBuf, 4))
            {
                return null;
            }

            int length = BitConverter.ToInt32(lenBuf, 0);
            if (length <= 0 || length > 10 * 1024 * 1024)
            {
                return null;
            }

            var payload = new byte[length];
            if (!ReadExact(payload, length))
            {
                return null;
            }

            string json = Encoding.UTF8.GetString(payload);
            try
            {
                return _serializer.Deserialize<IncomingMessage>(json);
            }
            catch
            {
                return new IncomingMessage { action = "__invalid__" };
            }
        }

        public void SendObject(object obj)
        {
            string json = _serializer.Serialize(obj);
            byte[] data = Encoding.UTF8.GetBytes(json);
            byte[] header = BitConverter.GetBytes(data.Length);

            lock (_writeLock)
            {
                _stdout.Write(header, 0, 4);
                _stdout.Write(data, 0, data.Length);
                _stdout.Flush();
            }
        }

        private bool ReadExact(byte[] buffer, int count)
        {
            int offset = 0;
            while (offset < count)
            {
                int read = _stdin.Read(buffer, offset, count - offset);
                if (read <= 0)
                {
                    return false;
                }
                offset += read;
            }
            return true;
        }
    }

    internal static class ParentProcessHelper
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct PROCESS_BASIC_INFORMATION
        {
            public IntPtr Reserved1;
            public IntPtr PebBaseAddress;
            public IntPtr Reserved2_0;
            public IntPtr Reserved2_1;
            public IntPtr UniqueProcessId;
            public IntPtr InheritedFromUniqueProcessId;
        }

        [DllImport("ntdll.dll")]
        private static extern int NtQueryInformationProcess(
            IntPtr processHandle,
            int processInformationClass,
            ref PROCESS_BASIC_INFORMATION processInformation,
            int processInformationLength,
            out int returnLength);

        private static readonly HashSet<string> BrowserProcessNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "chrome",
            "msedge",
            "brave",
            "chromium"
        };

        public static int? FindParentBrowserPid()
        {
            int currentPid = Process.GetCurrentProcess().Id;
            for (int depth = 0; depth < 8; depth++)
            {
                int parentPid = GetParentPid(currentPid);
                if (parentPid <= 0 || parentPid == currentPid)
                {
                    break;
                }
                try
                {
                    using (var proc = Process.GetProcessById(parentPid))
                    {
                        if (BrowserProcessNames.Contains(proc.ProcessName))
                        {
                            return proc.Id;
                        }
                    }
                }
                catch
                {
                    break;
                }
                currentPid = parentPid;
            }
            return null;
        }

        private static int GetParentPid(int pid)
        {
            try
            {
                using (var proc = Process.GetProcessById(pid))
                {
                    var pbi = new PROCESS_BASIC_INFORMATION();
                    int returnLength;
                    int status = NtQueryInformationProcess(
                        proc.Handle,
                        0,
                        ref pbi,
                        Marshal.SizeOf(pbi),
                        out returnLength);
                    if (status == 0)
                    {
                        return pbi.InheritedFromUniqueProcessId.ToInt32();
                    }
                }
            }
            catch
            {
                // Ignore access errors
            }
            return -1;
        }
    }

    internal static class WindowsInputHelper
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct INPUT
        {
            public uint type;
            public InputUnion u;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct InputUnion
        {
            [FieldOffset(0)] public KEYBDINPUT ki;
            [FieldOffset(0)] public MOUSEINPUT mi;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        private const uint INPUT_KEYBOARD = 1;
        private const uint KEYEVENTF_KEYUP = 0x0002;

        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        private static readonly Dictionary<string, ushort> CodeToVk = new Dictionary<string, ushort>(StringComparer.Ordinal)
        {
            { "KeyA", 0x41 }, { "KeyB", 0x42 }, { "KeyC", 0x43 }, { "KeyD", 0x44 }, { "KeyE", 0x45 },
            { "KeyF", 0x46 }, { "KeyG", 0x47 }, { "KeyH", 0x48 }, { "KeyI", 0x49 }, { "KeyJ", 0x4A },
            { "KeyK", 0x4B }, { "KeyL", 0x4C }, { "KeyM", 0x4D }, { "KeyN", 0x4E }, { "KeyO", 0x4F },
            { "KeyP", 0x50 }, { "KeyQ", 0x51 }, { "KeyR", 0x52 }, { "KeyS", 0x53 }, { "KeyT", 0x54 },
            { "KeyU", 0x55 }, { "KeyV", 0x56 }, { "KeyW", 0x57 }, { "KeyX", 0x58 }, { "KeyY", 0x59 },
            { "KeyZ", 0x5A },
            { "Digit0", 0x30 }, { "Digit1", 0x31 }, { "Digit2", 0x32 }, { "Digit3", 0x33 }, { "Digit4", 0x34 },
            { "Digit5", 0x35 }, { "Digit6", 0x36 }, { "Digit7", 0x37 }, { "Digit8", 0x38 }, { "Digit9", 0x39 },
            { "F1", 0x70 }, { "F2", 0x71 }, { "F3", 0x72 }, { "F4", 0x73 }, { "F5", 0x74 }, { "F6", 0x75 },
            { "F7", 0x76 }, { "F8", 0x77 }, { "F9", 0x78 }, { "F10", 0x79 }, { "F11", 0x7A }, { "F12", 0x7B },
            { "Space", 0x20 }, { "Enter", 0x0D }, { "Tab", 0x09 }, { "Escape", 0x1B }, { "Backspace", 0x08 },
            { "Minus", 0xBD }, { "Equal", 0xBB }, { "BracketLeft", 0xDB }, { "BracketRight", 0xDD },
            { "Backslash", 0xDC }, { "Semicolon", 0xBA }, { "Quote", 0xDE }, { "Comma", 0xBC },
            { "Period", 0xBE }, { "Slash", 0xBF }, { "Backquote", 0xC0 },
            { "ArrowLeft", 0x25 }, { "ArrowUp", 0x26 }, { "ArrowRight", 0x27 }, { "ArrowDown", 0x28 }
        };

        public static bool SendShortcut(ShortcutSpec shortcut, AutomationElement targetWindow)
        {
            if (shortcut == null || string.IsNullOrEmpty(shortcut.code)) return false;
            ushort vk;
            if (!CodeToVk.TryGetValue(shortcut.code, out vk)) return false;

            try
            {
                if (targetWindow != null)
                {
                    int hwnd = targetWindow.Current.NativeWindowHandle;
                    if (hwnd != 0)
                    {
                        SetForegroundWindow(new IntPtr(hwnd));
                    }
                }
            }
            catch
            {
                // Ignore focus error
            }

            var modifiers = new List<ushort>();
            if (shortcut.ctrl) modifiers.Add(0x11);  // VK_CONTROL
            if (shortcut.alt) modifiers.Add(0x12);   // VK_MENU
            if (shortcut.shift) modifiers.Add(0x10); // VK_SHIFT
            if (shortcut.meta) modifiers.Add(0x5B);  // VK_LWIN

            var inputs = new List<INPUT>();
            foreach (var mod in modifiers)
            {
                inputs.Add(MakeKey(mod, false));
            }
            inputs.Add(MakeKey(vk, false));
            inputs.Add(MakeKey(vk, true));
            for (int i = modifiers.Count - 1; i >= 0; i--)
            {
                inputs.Add(MakeKey(modifiers[i], true));
            }

            uint sent = SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf(typeof(INPUT)));
            return sent == inputs.Count;
        }

        private static INPUT MakeKey(ushort vk, bool keyUp)
        {
            return new INPUT
            {
                type = INPUT_KEYBOARD,
                u = new InputUnion
                {
                    ki = new KEYBDINPUT
                    {
                        wVk = vk,
                        wScan = 0,
                        dwFlags = keyUp ? KEYEVENTF_KEYUP : 0,
                        time = 0,
                        dwExtraInfo = IntPtr.Zero
                    }
                }
            };
        }
    }

    internal sealed class ChromeController
    {
        private static readonly string[] ResizeHandleKeywords =
        {
            "side panel resize handle",
            "侧边栏大小调整手柄",
            "側邊欄大小調整控點"
        };

        private static readonly string[] ClosePanelExactKeywords =
        {
            "close side panel",
            "hide side panel",
            "关闭侧边栏",
            "隐藏侧边栏",
            "關閉側邊欄",
            "隱藏側邊欄"
        };

        private static readonly string[] GenericCloseLabels =
        {
            "close",
            "关闭",
            "關閉"
        };

        private static readonly string[] PinLabels =
        {
            "pin",
            "pin to toolbar",
            "固定",
            "固定到工具栏",
            "固定到工具列"
        };

        private static readonly string[] UnpinLabels =
        {
            "unpin",
            "unpin from toolbar",
            "取消固定",
            "从工具栏取消固定",
            "取消固定到工具栏"
        };

        private static readonly string[] GenericOpenSidePanelLabels =
        {
            "show side panel",
            "open side panel",
            "显示侧边栏",
            "打开侧边栏",
            "顯示側邊欄",
            "開啟側邊欄"
        };

        private static readonly string[] ExtensionsButtonLabels =
        {
            "extensions",
            "extensions menu",
            "扩展程序",
            "扩展程序菜单",
            "擴充功能"
        };

        private static readonly string[] DevToolsKeywords =
        {
            "devtools",
            "developer tools",
            "开发者工具",
            "開發人員工具"
        };

        private static readonly HashSet<string> NavLabels = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "back", "forward", "reload", "home", "close", "minimize", "maximize", "restore",
            "chrome", "extensions", "profile", "more", "customize and control google chrome",
            "返回", "前进", "重新加载", "主页", "关闭", "最小化", "最大化", "还原",
            "扩展程序", "扩展程序菜单", "自定义及控制 google chrome"
        };

        public AutomationElement FindTargetWindow(WindowHint hint)
        {
            var chromeWindows = GetBrowserWindows();
            if (chromeWindows.Count == 0)
            {
                return null;
            }

            if (hint != null && !string.IsNullOrWhiteSpace(hint.tabTitle))
            {
                var matched = chromeWindows.FirstOrDefault(w =>
                {
                    string name = SafeString(() => w.Current.Name);
                    return !string.IsNullOrEmpty(name) &&
                           name.IndexOf(hint.tabTitle, StringComparison.OrdinalIgnoreCase) >= 0;
                });
                if (matched != null)
                {
                    return matched;
                }
            }

            if (hint != null && hint.width > 0 && hint.height > 0)
            {
                AutomationElement best = null;
                double bestScore = double.MaxValue;
                foreach (var win in chromeWindows)
                {
                    Rect r = SafeRect(() => win.Current.BoundingRectangle);
                    if (r.IsEmpty) continue;
                    double score = Math.Abs(r.Left - hint.left)
                                 + Math.Abs(r.Top - hint.top)
                                 + Math.Abs(r.Width - hint.width)
                                 + Math.Abs(r.Height - hint.height);
                    if (score < bestScore)
                    {
                        bestScore = score;
                        best = win;
                    }
                }
                if (best != null && bestScore < 260)
                {
                    return best;
                }
            }

            return chromeWindows[0];
        }

        private List<AutomationElement> GetBrowserWindows()
        {
            var result = new List<AutomationElement>();
            int? parentPid = ParentProcessHelper.FindParentBrowserPid();

            var children = AutomationElement.RootElement.FindAll(
                TreeScope.Children,
                new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Window));

            var fallback = new List<AutomationElement>();
            foreach (AutomationElement win in children)
            {
                int pid = SafeInt(() => win.Current.ProcessId);
                string cls = SafeString(() => win.Current.ClassName);
                if (!cls.StartsWith("Chrome_WidgetWin", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }

                Rect r = SafeRect(() => win.Current.BoundingRectangle);
                if (r.IsEmpty || r.Width < 200 || r.Height < 200)
                {
                    continue;
                }

                if (parentPid.HasValue && pid == parentPid.Value)
                {
                    result.Add(win);
                }
                else
                {
                    fallback.Add(win);
                }
            }

            return result.Count > 0 ? result : fallback;
        }

        private List<NodeSnapshot> CollectChromeNodes(AutomationElement root, int maxDepth = 12, int maxNodes = 1200)
        {
            var list = new List<NodeSnapshot>();
            var stack = new Stack<Tuple<AutomationElement, int>>();
            stack.Push(Tuple.Create(root, 0));

            var walker = TreeWalker.ControlViewWalker;

            while (stack.Count > 0 && list.Count < maxNodes)
            {
                var item = stack.Pop();
                var el = item.Item1;
                int depth = item.Item2;

                var snap = Snapshot(el);
                if (snap == null) continue;
                list.Add(snap);

                // Skip web document DOM and tab strips for fast traversal
                if (snap.ControlType == ControlType.Document || snap.ControlType == ControlType.Tab || depth >= maxDepth)
                {
                    continue;
                }

                var children = new List<AutomationElement>();
                try
                {
                    var child = walker.GetFirstChild(el);
                    while (child != null)
                    {
                        children.Add(child);
                        child = walker.GetNextSibling(child);
                    }
                }
                catch
                {
                    // Ignore transient UIA tree mutation errors
                }

                for (int i = children.Count - 1; i >= 0; i--)
                {
                    stack.Push(Tuple.Create(children[i], depth + 1));
                }
            }

            return list;
        }

        private static NodeSnapshot Snapshot(AutomationElement el)
        {
            try
            {
                return new NodeSnapshot
                {
                    Element = el,
                    ControlType = el.Current.ControlType,
                    Name = el.Current.Name ?? "",
                    HelpText = el.Current.HelpText ?? "",
                    ClassName = el.Current.ClassName ?? "",
                    AutomationId = el.Current.AutomationId ?? "",
                    Bounds = el.Current.BoundingRectangle
                };
            }
            catch
            {
                return null;
            }
        }

        public DetectedPanel InspectSidePanel(AutomationElement window)
        {
            var nodes = CollectChromeNodes(window, 12, 1400);
            Rect windowBounds = SafeRect(() => window.Current.BoundingRectangle);

            AutomationElement resizeHandle = null;
            AutomationElement explicitCloseBtn = null;
            AutomationElement sidePanelContainer = null;

            foreach (var info in nodes)
            {
                string lowerAll = info.CombinedText.ToLowerInvariant();
                if (IsDevToolsText(lowerAll)) continue;

                if (resizeHandle == null && ResizeHandleKeywords.Any(k => lowerAll.Contains(k)))
                {
                    resizeHandle = info.Element;
                }

                if (explicitCloseBtn == null && info.ControlType == ControlType.Button)
                {
                    string btnText = (info.Name + " " + info.HelpText).ToLowerInvariant();
                    if (ClosePanelExactKeywords.Any(k => btnText.Contains(k)))
                    {
                        explicitCloseBtn = info.Element;
                    }
                }

                if (sidePanelContainer == null &&
                    info.ControlType != ControlType.Button &&
                    info.ControlType != ControlType.MenuItem)
                {
                    string labelLower = Normalize(info.PrimaryLabel);
                    string clsLower = Normalize(info.ClassName);
                    string aidLower = Normalize(info.AutomationId);
                    bool isNamedSidePanel =
                        labelLower == "side panel" ||
                        labelLower == "侧边栏" ||
                        labelLower == "側邊欄" ||
                        clsLower.Contains("sidepanel") ||
                        aidLower.Contains("sidepanel") ||
                        aidLower.Contains("side_panel");

                    if (isNamedSidePanel)
                    {
                        if (info.Bounds.IsEmpty || (info.Bounds.Width >= 120 && info.Bounds.Height >= 120))
                        {
                            sidePanelContainer = info.Element;
                        }
                    }
                }
            }

            if (sidePanelContainer == null && (explicitCloseBtn != null || resizeHandle != null))
            {
                sidePanelContainer = FindEnclosingSidePanelContainer(explicitCloseBtn ?? resizeHandle, windowBounds);
            }

            bool isOpen = resizeHandle != null || explicitCloseBtn != null || sidePanelContainer != null;
            if (!isOpen)
            {
                return new DetectedPanel
                {
                    Saved = new SavedPanel { isOpen = false }
                };
            }

            string panelTitle = null;
            bool? isPinned = null;
            AutomationElement closeButton = explicitCloseBtn;

            if (sidePanelContainer != null)
            {
                var panelNodes = CollectChromeNodes(sidePanelContainer, 7, 240);
                Rect containerBounds = SafeRect(() => sidePanelContainer.Current.BoundingRectangle);
                var closeCandidates = new List<Tuple<NodeSnapshot, double>>();

                foreach (var info in panelNodes)
                {
                    string label = info.PrimaryLabel;
                    string lower = Normalize(label);

                    if (info.ControlType == ControlType.Button)
                    {
                        if (closeButton == null)
                        {
                            if (ClosePanelExactKeywords.Any(k => lower.Contains(k)))
                            {
                                closeButton = info.Element;
                            }
                            else if (GenericCloseLabels.Contains(lower))
                            {
                                if (containerBounds.IsEmpty || info.Bounds.IsEmpty ||
                                    Math.Abs(info.Bounds.Top - containerBounds.Top) < 90)
                                {
                                    closeCandidates.Add(Tuple.Create(info, info.Bounds.IsEmpty ? 0 : info.Bounds.Right));
                                }
                            }
                        }

                        if (UnpinLabels.Any(k => lower == k || lower.StartsWith(k)))
                        {
                            isPinned = true;
                        }
                        else if (PinLabels.Any(k => lower == k || lower.StartsWith(k)))
                        {
                            isPinned = false;
                        }
                    }

                    if (panelTitle == null &&
                        (info.ControlType == ControlType.Text || info.ControlType == ControlType.ComboBox))
                    {
                        if (!string.IsNullOrEmpty(label) && !IsGenericSidePanelLabel(lower))
                        {
                            if (containerBounds.IsEmpty || info.Bounds.IsEmpty ||
                                (info.Bounds.Top - containerBounds.Top) < 85)
                            {
                                panelTitle = label;
                            }
                        }
                    }
                }

                if (closeButton == null && closeCandidates.Count > 0)
                {
                    closeButton = closeCandidates.OrderByDescending(c => c.Item2).First().Item1.Element;
                }
            }

            var toolbarButtons = CollectToolbarButtons(window, nodes);
            var matchedToolbar = MatchToolbarButton(toolbarButtons, panelTitle);
            string effectiveTitle = !string.IsNullOrWhiteSpace(panelTitle)
                ? panelTitle
                : (matchedToolbar != null ? matchedToolbar.PrimaryLabel : null);

            return new DetectedPanel
            {
                Container = sidePanelContainer,
                ResizeHandle = resizeHandle,
                CloseButton = closeButton,
                Saved = new SavedPanel
                {
                    isOpen = true,
                    title = effectiveTitle,
                    toolbarButtonName = matchedToolbar != null ? matchedToolbar.PrimaryLabel : null,
                    toolbarButtonDescription = matchedToolbar != null ? matchedToolbar.HelpText : null,
                    isPinned = isPinned,
                    builtinKind = ClassifyBuiltinKind(effectiveTitle)
                }
            };
        }

        private AutomationElement FindEnclosingSidePanelContainer(AutomationElement anchor, Rect windowBounds)
        {
            var walker = TreeWalker.ControlViewWalker;
            AutomationElement current = anchor;
            AutomationElement best = null;
            double winW = windowBounds.IsEmpty ? 1920 : windowBounds.Width;

            for (int depth = 0; depth < 8 && current != null; depth++)
            {
                try
                {
                    if (current.Current.ControlType == ControlType.Window) break;
                    Rect r = current.Current.BoundingRectangle;
                    if (!r.IsEmpty && r.Width >= 180 && r.Width < winW * 0.75 && r.Height >= 200)
                    {
                        best = current;
                    }
                    current = walker.GetParent(current);
                }
                catch
                {
                    break;
                }
            }

            return best;
        }

        private List<NodeSnapshot> CollectToolbarButtons(AutomationElement window, List<NodeSnapshot> allNodes = null)
        {
            var nodes = allNodes ?? CollectChromeNodes(window, 10, 1000);
            var buttons = new List<NodeSnapshot>();

            foreach (var node in nodes)
            {
                if (node.ControlType == ControlType.ToolBar)
                {
                    var sub = CollectChromeNodes(node.Element, 6, 260);
                    foreach (var s in sub)
                    {
                        if (s.ControlType == ControlType.Button || s.ControlType == ControlType.MenuItem)
                        {
                            buttons.Add(s);
                        }
                    }
                }
            }

            if (buttons.Count > 0)
            {
                return buttons;
            }

            Rect winBounds = SafeRect(() => window.Current.BoundingRectangle);
            double winTop = winBounds.IsEmpty ? 0 : winBounds.Top;
            return nodes.Where(n =>
                n.ControlType == ControlType.Button &&
                !n.Bounds.IsEmpty &&
                (n.Bounds.Top - winTop) <= 130).ToList();
        }

        private static bool IsTransientCloseButton(NodeSnapshot btn)
        {
            string lower = Normalize(btn.PrimaryLabel);
            return ClosePanelExactKeywords.Any(k => lower.Contains(k)) || GenericCloseLabels.Contains(lower);
        }

        private NodeSnapshot MatchToolbarButton(List<NodeSnapshot> buttons, string panelTitle)
        {
            string normTitle = Normalize(panelTitle);
            var usable = buttons.Where(b => !IsNavigationButton(b) && !IsTransientCloseButton(b)).ToList();

            if (!string.IsNullOrEmpty(normTitle))
            {
                var pressedMatch = usable.FirstOrDefault(b => IsButtonPressed(b.Element) && ButtonMatchesTitle(b, normTitle));
                if (pressedMatch != null) return pressedMatch;

                var titleMatch = usable.FirstOrDefault(b => ButtonMatchesTitle(b, normTitle));
                if (titleMatch != null) return titleMatch;
            }

            var anyPressed = usable.FirstOrDefault(b => IsButtonPressed(b.Element));
            if (anyPressed != null) return anyPressed;

            return usable.FirstOrDefault(b =>
            {
                string text = (b.Name + " " + b.HelpText).ToLowerInvariant();
                return GenericOpenSidePanelLabels.Any(k => text.Contains(k));
            });
        }

        public ShortcutSpec FindMatchingShortcut(SavedPanel panel, List<ShortcutRule> rules)
        {
            if (panel == null || rules == null || rules.Count == 0) return null;
            var fields = new[] { panel.title, panel.toolbarButtonName, panel.toolbarButtonDescription }
                .Where(s => !string.IsNullOrWhiteSpace(s))
                .Select(Normalize)
                .ToList();
            if (fields.Count == 0) return null;

            foreach (var rule in rules)
            {
                if (rule == null || rule.shortcut == null || string.IsNullOrWhiteSpace(rule.match)) continue;
                string m = Normalize(rule.match);
                if (fields.Any(f => f == m || f.Contains(m) || m.Contains(f)))
                {
                    return rule.shortcut;
                }
            }
            return null;
        }

        public bool CloseSidePanel(AutomationElement window, DetectedPanel detected, ShortcutSpec shortcut = null)
        {
            if (shortcut != null && WindowsInputHelper.SendShortcut(shortcut, window))
            {
                if (WaitForSidePanelState(window, false, 240))
                {
                    return true;
                }
            }

            if (detected.CloseButton != null)
            {
                if (InvokeElement(detected.CloseButton) && WaitForSidePanelState(window, false, 500))
                {
                    return true;
                }
            }

            if (detected.Saved != null && !string.IsNullOrWhiteSpace(detected.Saved.toolbarButtonName))
            {
                var buttons = CollectToolbarButtons(window);
                var btn = FindBestRestoreToolbarButton(buttons, detected.Saved);
                if (btn != null && InvokeElement(btn.Element) && WaitForSidePanelState(window, false, 500))
                {
                    return true;
                }
            }

            return !InspectSidePanel(window).Saved.isOpen;
        }

        public Tuple<bool, string> ReopenSidePanel(WindowHint hint, SavedPanel savedPanel, ShortcutSpec shortcut = null)
        {
            var window = FindTargetWindow(hint);
            if (window == null)
            {
                return Tuple.Create(false, "window_not_found");
            }

            if (InspectSidePanel(window).Saved.isOpen)
            {
                return Tuple.Create(false, "already_open");
            }

            // Priority 1: Silent user-configured shortcut
            if (shortcut != null)
            {
                for (int attempt = 0; attempt < 3; attempt++)
                {
                    if (attempt > 0) Thread.Sleep(120);
                    var curWin = FindTargetWindow(hint) ?? window;
                    if (InspectSidePanel(curWin).Saved.isOpen)
                    {
                        return Tuple.Create(true, "reopened_via_shortcut");
                    }
                    if (WindowsInputHelper.SendShortcut(shortcut, curWin) &&
                        WaitForSidePanelState(curWin, true, 320))
                    {
                        return Tuple.Create(true, "reopened_via_shortcut");
                    }
                }
            }

            var currentWindow = window;
            var buttons = new List<NodeSnapshot>();
            for (int attempt = 0; attempt < 12; attempt++)
            {
                currentWindow = FindTargetWindow(hint) ?? window;
                if (InspectSidePanel(currentWindow).Saved.isOpen)
                {
                    return Tuple.Create(false, "already_open");
                }
                buttons = CollectToolbarButtons(currentWindow);
                if (buttons.Count > 0)
                {
                    break;
                }
                Thread.Sleep(50);
            }

            if (savedPanel != null)
            {
                var btn = FindBestRestoreToolbarButton(buttons, savedPanel);
                if (btn != null && InvokeElement(btn.Element))
                {
                    if (WaitForSidePanelState(currentWindow, true, 600))
                    {
                        return Tuple.Create(true, "reopened_via_toolbar");
                    }
                }
            }

            var targetWin = currentWindow;

            // Unpinned extension fallback via Extensions toolbar button
            if (savedPanel != null && !string.IsNullOrWhiteSpace(savedPanel.title))
            {
                if (ReopenViaExtensionsMenu(targetWin, savedPanel.title))
                {
                    if (WaitForSidePanelState(targetWin, true, 1000))
                    {
                        return Tuple.Create(true, "reopened_via_extensions_menu");
                    }
                }
            }

            // Generic "Show side panel" button fallback
            var finalButtons = CollectToolbarButtons(targetWin);
            var genericBtn = finalButtons.FirstOrDefault(b =>
            {
                string text = (b.Name + " " + b.HelpText).ToLowerInvariant();
                return GenericOpenSidePanelLabels.Any(k => text.Contains(k));
            });
            if (genericBtn != null && InvokeElement(genericBtn.Element))
            {
                if (WaitForSidePanelState(targetWin, true, 900))
                {
                    return Tuple.Create(true, "reopened_via_generic_button");
                }
            }

            return Tuple.Create(false, "restore_target_not_found");
        }

        private static List<string> ExtractTitleCandidates(string rawTitle)
        {
            var list = new List<string>();
            string full = Normalize(rawTitle);
            if (!string.IsNullOrEmpty(full)) list.Add(full);
            string[] seps = { ": ", "：", " - ", " — " };
            foreach (var sep in seps)
            {
                int idx = rawTitle.IndexOf(sep, StringComparison.Ordinal);
                if (idx >= 2)
                {
                    string prefix = Normalize(rawTitle.Substring(0, idx));
                    if (!string.IsNullOrEmpty(prefix) && !list.Contains(prefix))
                    {
                        list.Add(prefix);
                    }
                }
            }
            return list;
        }

        private bool ReopenViaExtensionsMenu(AutomationElement window, string extensionTitle)
        {
            var buttons = CollectToolbarButtons(window);
            var extBtn = buttons.FirstOrDefault(b =>
            {
                string text = (b.Name + " " + b.HelpText).ToLowerInvariant();
                return ExtensionsButtonLabels.Any(k => text.Contains(k));
            });
            if (extBtn == null || !InvokeElement(extBtn.Element))
            {
                return false;
            }

            Thread.Sleep(150);
            var candidates = ExtractTitleCandidates(extensionTitle);
            var nodes = CollectChromeNodes(window, 12, 2000);
            var match = nodes.FirstOrDefault(n =>
            {
                if (n.ControlType != ControlType.Button && n.ControlType != ControlType.MenuItem) return false;
                if (IsNavigationButton(n) || IsTransientCloseButton(n)) return false;
                string label = Normalize(n.PrimaryLabel);
                if (string.IsNullOrEmpty(label)) return false;
                return candidates.Any(c => label == c || label.Contains(c) || (label.Length >= 3 && c.Contains(label)));
            });

            if (match == null) return false;

            try
            {
                object scrollPattern;
                if (match.Element.TryGetCurrentPattern(ScrollItemPattern.Pattern, out scrollPattern))
                {
                    ((ScrollItemPattern)scrollPattern).ScrollIntoView();
                    Thread.Sleep(40);
                }
            }
            catch
            {
                // Ignore scroll errors
            }

            return InvokeElement(match.Element);
        }

        private NodeSnapshot FindBestRestoreToolbarButton(List<NodeSnapshot> buttons, SavedPanel saved)
        {
            if (!string.IsNullOrWhiteSpace(saved.toolbarButtonName))
            {
                string norm = Normalize(saved.toolbarButtonName);
                var exact = buttons.FirstOrDefault(b => !IsNavigationButton(b) && Normalize(b.PrimaryLabel) == norm);
                if (exact != null) return exact;
            }

            if (!string.IsNullOrWhiteSpace(saved.toolbarButtonDescription))
            {
                string norm = Normalize(saved.toolbarButtonDescription);
                var exactDesc = buttons.FirstOrDefault(b => !IsNavigationButton(b) && Normalize(b.HelpText) == norm);
                if (exactDesc != null) return exactDesc;
            }

            var candidates = new[] { saved.toolbarButtonName, saved.toolbarButtonDescription, saved.title }
                .Where(s => !string.IsNullOrWhiteSpace(s))
                .Select(Normalize)
                .Distinct()
                .ToList();

            return buttons.FirstOrDefault(b =>
            {
                if (IsNavigationButton(b)) return false;
                string f1 = Normalize(b.Name);
                string f2 = Normalize(b.HelpText);
                foreach (var c in candidates)
                {
                    if ((!string.IsNullOrEmpty(f1) && (f1 == c || f1.Contains(c) || c.Contains(f1))) ||
                        (!string.IsNullOrEmpty(f2) && (f2 == c || f2.Contains(c) || c.Contains(f2))))
                    {
                        return true;
                    }
                }
                return false;
            });
        }

        private bool WaitForSidePanelState(AutomationElement window, bool expectedOpen, int timeoutMs)
        {
            var sw = Stopwatch.StartNew();
            while (sw.ElapsedMilliseconds < timeoutMs)
            {
                if (InspectSidePanel(window).Saved.isOpen == expectedOpen)
                {
                    return true;
                }
                Thread.Sleep(80);
            }
            return InspectSidePanel(window).Saved.isOpen == expectedOpen;
        }

        private static bool InvokeElement(AutomationElement element)
        {
            try
            {
                object pattern;
                if (element.TryGetCurrentPattern(InvokePattern.Pattern, out pattern))
                {
                    ((InvokePattern)pattern).Invoke();
                    return true;
                }
                if (element.TryGetCurrentPattern(TogglePattern.Pattern, out pattern))
                {
                    ((TogglePattern)pattern).Toggle();
                    return true;
                }
                if (element.TryGetCurrentPattern(ExpandCollapsePattern.Pattern, out pattern))
                {
                    var ec = (ExpandCollapsePattern)pattern;
                    if (ec.Current.ExpandCollapseState == ExpandCollapseState.Collapsed)
                        ec.Expand();
                    else
                        ec.Collapse();
                    return true;
                }
            }
            catch
            {
                // Ignore invocation failures
            }
            return false;
        }

        private static bool IsButtonPressed(AutomationElement element)
        {
            try
            {
                object pattern;
                if (element.TryGetCurrentPattern(TogglePattern.Pattern, out pattern))
                {
                    return ((TogglePattern)pattern).Current.ToggleState == ToggleState.On;
                }
                if (element.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pattern))
                {
                    return ((SelectionItemPattern)pattern).Current.IsSelected;
                }
            }
            catch
            {
                // Ignore
            }
            return false;
        }

        private static bool ButtonMatchesTitle(NodeSnapshot btn, string normTitle)
        {
            if (IsNavigationButton(btn)) return false;
            var fields = new[] { Normalize(btn.Name), Normalize(btn.HelpText) }
                .Where(f => !string.IsNullOrEmpty(f));
            foreach (var f in fields)
            {
                if (f == normTitle || f.Contains(normTitle) || normTitle.Contains(f))
                {
                    return true;
                }
            }
            return false;
        }

        private static bool IsNavigationButton(NodeSnapshot btn)
        {
            return NavLabels.Contains(Normalize(btn.PrimaryLabel));
        }

        private static bool IsDevToolsText(string lower)
        {
            return DevToolsKeywords.Any(k => lower.Contains(k));
        }

        private static bool IsGenericSidePanelLabel(string lower)
        {
            return lower == "side panel" ||
                   lower == "侧边栏" ||
                   lower == "側邊欄" ||
                   GenericCloseLabels.Contains(lower) ||
                   ClosePanelExactKeywords.Contains(lower) ||
                   PinLabels.Contains(lower) ||
                   UnpinLabels.Contains(lower);
        }

        private static string ClassifyBuiltinKind(string title)
        {
            string lower = Normalize(title);
            if (string.IsNullOrEmpty(lower)) return null;
            if (lower.Contains("bookmark") || lower.Contains("书签") || lower.Contains("書籤")) return "bookmarks";
            if (lower.Contains("reading list") || lower.Contains("阅读清单") || lower.Contains("閱讀清單")) return "reading_list";
            if (lower.Contains("reading mode") || lower.Contains("阅读模式") || lower.Contains("閱讀模式")) return "reading_mode";
            if (lower.Contains("history") || lower.Contains("历史记录") || lower.Contains("歷史記錄")) return "history";
            if (lower.Contains("gemini")) return "gemini";
            if (lower.Contains("google lens") || lower.Contains("智能镜头")) return "lens";
            if (lower.Contains("google search") || lower.Contains("google 搜索")) return "google_search";
            return null;
        }

        private static string Normalize(string s)
        {
            return string.IsNullOrWhiteSpace(s) ? "" : s.Trim().ToLowerInvariant();
        }

        private static string SafeString(Func<string> getter)
        {
            try { return getter() ?? ""; } catch { return ""; }
        }

        private static int SafeInt(Func<int> getter)
        {
            try { return getter(); } catch { return -1; }
        }

        private static Rect SafeRect(Func<Rect> getter)
        {
            try { return getter(); } catch { return Rect.Empty; }
        }
    }

    internal sealed class SessionMonitor
    {
        private readonly ConcurrentDictionary<string, bool> _userToggled = new ConcurrentDictionary<string, bool>();
        private readonly ConcurrentDictionary<string, Timer> _timers = new ConcurrentDictionary<string, Timer>();

        public void Start(string sessionId, WindowHint hint, ChromeController controller, NativeMessenger messenger)
        {
            Stop(sessionId);
            _userToggled[sessionId] = false;

            Timer timer = null;
            timer = new Timer(_ =>
            {
                bool toggled;
                if (!_userToggled.TryGetValue(sessionId, out toggled) || toggled)
                {
                    StopTimerOnly(sessionId);
                    return;
                }

                var win = controller.FindTargetWindow(hint);
                if (win == null) return;

                var detected = controller.InspectSidePanel(win);
                if (detected.Saved != null && detected.Saved.isOpen)
                {
                    _userToggled[sessionId] = true;
                    StopTimerOnly(sessionId);
                    messenger.SendObject(new
                    {
                        @event = "user_toggled_during_fullscreen",
                        sessionId = sessionId,
                        windowId = hint != null ? hint.windowId : -1
                    });
                }
            }, null, 500, 250);

            _timers[sessionId] = timer;
        }

        public bool DidUserToggle(string sessionId)
        {
            bool toggled;
            return _userToggled.TryGetValue(sessionId, out toggled) && toggled;
        }

        public void Stop(string sessionId)
        {
            StopTimerOnly(sessionId);
            bool ignored;
            _userToggled.TryRemove(sessionId, out ignored);
        }

        private void StopTimerOnly(string sessionId)
        {
            Timer t;
            if (_timers.TryRemove(sessionId, out t) && t != null)
            {
                t.Dispose();
            }
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            var controller = new ChromeController();

            if (args.Length > 0 && args[0].StartsWith("--"))
            {
                return RunDiagnostic(args[0], controller);
            }

            var messenger = new NativeMessenger();
            var monitor = new SessionMonitor();

            IncomingMessage msg;
            while ((msg = messenger.ReadMessage()) != null)
            {
                string reqId = msg.requestId ?? "";
                switch (msg.action)
                {
                    case "ping":
                    {
                        var win = controller.FindTargetWindow(msg.window);
                        SavedPanel panel = win != null
                            ? controller.InspectSidePanel(win).Saved
                            : new SavedPanel { isOpen = false };

                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = true,
                            platform = "windows",
                            version = "1.0.0",
                            accessibilityGranted = true,
                            panel = panel
                        });
                        break;
                    }

                    case "enter_fullscreen":
                    {
                        var win = controller.FindTargetWindow(msg.window);
                        if (win == null)
                        {
                            messenger.SendObject(new
                            {
                                requestId = reqId,
                                ok = false,
                                platform = "windows",
                                accessibilityGranted = true,
                                wasOpen = false,
                                closed = false,
                                error = "window_not_found"
                            });
                            break;
                        }

                        var detected = controller.InspectSidePanel(win);
                        if (!detected.Saved.isOpen)
                        {
                            messenger.SendObject(new
                            {
                                requestId = reqId,
                                ok = true,
                                platform = "windows",
                                accessibilityGranted = true,
                                wasOpen = false,
                                closed = false
                            });
                            break;
                        }

                        var matchedShortcut = msg.shortcut ?? controller.FindMatchingShortcut(detected.Saved, msg.shortcutRules);
                        bool closed = controller.CloseSidePanel(win, detected, matchedShortcut);
                        if (closed && !string.IsNullOrEmpty(msg.sessionId))
                        {
                            monitor.Start(msg.sessionId, msg.window, controller, messenger);
                        }

                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = true,
                            platform = "windows",
                            accessibilityGranted = true,
                            wasOpen = true,
                            closed = closed,
                            savedPanel = detected.Saved
                        });
                        break;
                    }

                    case "exit_fullscreen":
                    {
                        string sessionId = msg.sessionId ?? "";
                        bool userToggled = !string.IsNullOrEmpty(sessionId) && monitor.DidUserToggle(sessionId);
                        if (!string.IsNullOrEmpty(sessionId))
                        {
                            monitor.Stop(sessionId);
                        }

                        if (userToggled)
                        {
                            messenger.SendObject(new
                            {
                                requestId = reqId,
                                ok = true,
                                platform = "windows",
                                accessibilityGranted = true,
                                reopened = false,
                                userToggledDuringFullscreen = true,
                                reason = "user_toggled"
                            });
                            break;
                        }

                        if (!msg.shouldReopen)
                        {
                            messenger.SendObject(new
                            {
                                requestId = reqId,
                                ok = true,
                                platform = "windows",
                                accessibilityGranted = true,
                                reopened = false,
                                reason = "skipped"
                            });
                            break;
                        }

                        var res = controller.ReopenSidePanel(msg.window, msg.savedPanel, msg.shortcut);
                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = true,
                            platform = "windows",
                            accessibilityGranted = true,
                            reopened = res.Item1,
                            userToggledDuringFullscreen = false,
                            reason = res.Item2
                        });
                        break;
                    }

                    case "request_permission":
                    {
                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = true,
                            platform = "windows",
                            accessibilityGranted = true
                        });
                        break;
                    }

                    case "stop_monitor":
                    {
                        if (!string.IsNullOrEmpty(msg.sessionId))
                        {
                            monitor.Stop(msg.sessionId);
                        }
                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = true,
                            platform = "windows",
                            accessibilityGranted = true
                        });
                        break;
                    }

                    default:
                    {
                        messenger.SendObject(new
                        {
                            requestId = reqId,
                            ok = false,
                            platform = "windows",
                            error = "unknown_action"
                        });
                        break;
                    }
                }
            }

            return 0;
        }

        private static int RunDiagnostic(string arg, ChromeController controller)
        {
            var win = controller.FindTargetWindow(null);
            if (win == null)
            {
                Console.Error.WriteLine("ERROR: No running Google Chrome window found.");
                return 1;
            }

            var detected = controller.InspectSidePanel(win);
            var serializer = new JavaScriptSerializer();

            if (arg == "--inspect")
            {
                Console.WriteLine(serializer.Serialize(detected.Saved));
                return 0;
            }
            if (arg == "--close")
            {
                bool closed = controller.CloseSidePanel(win, detected);
                Console.WriteLine("wasOpen=" + detected.Saved.isOpen + " closed=" + closed);
                return 0;
            }

            return 0;
        }
    }
}
