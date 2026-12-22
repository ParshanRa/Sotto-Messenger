using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;
using Sotto.Audio;
using Sotto.Crypto;
using Sotto.Data;
using Sotto.Net;

namespace Sotto.UI
{
    /// <summary>
    /// 2026 Sotto Design System (WDS) Desktop Window (C# 5 / .NET Framework 4.8):
    /// - 64px Left Nav Rail (#F7F5F3 / #1D1F1F) + Unified "You / Settings" Avatar Hub
    /// - 380px White/Dark Sidebar with solid #1DAA61 circular New Chat button, pill search, bordered filter chips, zero-divider 72px rows
    /// - Warm #F7F5F3 Empty Right Canvas with Hero Illustration Card + 4 Circular 56px Quick-Action Buttons
    /// - Custom Floating 16px-Radius WDS Right-Click Context Cards + Staggered Bubbly Emoji Reaction Capsule + Upward Colored-Icon Attach Popover
    /// - Floating Single-Pill Composer over #F5F1EB Sotto Doodle Wallpaper + Slide-in Contact Info Drawer
    /// </summary>
    public sealed class MainWindow : Window
    {
        private readonly LocalStore _store;
        private readonly PeerNode _node;
        private readonly WinAudio _audio;
        private ThemePalette _pal;

        private string _selectedPeerId;
        // Sidebar modes: "chats" | "new_chat" | "archived" | "calls" | "starred" | "settings_hub" | "settings_profile" | "settings_network" | "settings_privacy" | "settings_chats"
        private string _sidebarMode = "chats";
        private string _chatFilter = "all"; // "all" | "unread" | "fav" | "pinned"
        private string _searchFilter = "";
        private string _newChatSearch = "";
        private string _settingsSearch = "";
        private bool _inChatSearchOpen;
        private string _inChatSearchQuery = "";
        private MessageRecord _replyingTo;
        private MessageRecord _editingMsg;
        private DateTime _voiceRecStart;
        private DateTime _micMouseDownAt;
        private DispatcherTimer _voiceRecTimer;

        private System.Windows.Forms.NotifyIcon _trayIcon;
        private bool _allowRealClose;

        private string _callPeerId;
        private string _callPeerName;
        private string _callId;
        private bool _callActive;
        private DateTime _callStart;
        private DispatcherTimer _callTimer;

        private Grid _rootGrid;
        private Border _railHost;
        private Grid _sidebarHost;
        private StackPanel _contactsPanel;
        private StackPanel _nearbyPanel;
        private Border _nearbyCard;
        private Border _inChatSearchBar;
        private TextBox _inChatSearchBox;
        private Border _pinnedMsgBar;
        private TextBlock _pinnedMsgLbl;
        private Border _composerBanner;
        private TextBlock _composerBannerTitle;
        private TextBlock _composerBannerSub;
        private Border _voiceRecBar;
        private TextBlock _voiceRecTimerLbl;
        private Border _composerInputPill;
        private StackPanel _msgsPanel;
        private ScrollViewer _msgsScroll;
        private TextBox _inputBox;
        private Button _voiceBtn;
        private Button _sendBtn;
        private Button _attachBtn;
        private Button _emojiBtn;
        private Border _profileDrawer;
        private StackPanel _profileDrawerPanel;
        private bool _profileDrawerOpen;
        private int _lastRenderedCount;
        private Button _callBtn;
        private Button _chatMoreBtn;
        private TextBlock _hdrName;
        private TextBlock _hdrSub;
        private Grid _hdrAvatarHost;
        private Grid _chatArea;
        private Border _emptyDashboard;
        private Border _rightStageBorder;
        private Border _callOverlay;
        private TextBlock _callStatusLbl;
        private TextBlock _callNameLbl;
        private StackPanel _callButtons;
        private Border _lockOverlay;
        private Border _modalConfirmOverlay;
        private Border _onboardingOverlay;

        // Custom LTR Floating Popover Layer for WDS Right-Click Menus, Reaction Pill, and Upward Attach Popover!
        private Grid _popoverLayer;
        private Canvas _popoverCanvas;
        private readonly Dictionary<string, FrameworkElement> _msgElements = new Dictionary<string, FrameworkElement>();
        private string _lastScrollPeerId = "";

        private static bool HasRtlChars(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            for (int i = 0; i < s.Length; i++)
            {
                int c = s[i];
                if ((c >= 0x0590 && c <= 0x08FF) || (c >= 0xFB50 && c <= 0xFDFF) || (c >= 0xFE70 && c <= 0xFEFF))
                    return true;
            }
            return false;
        }

        public MainWindow(LocalStore store, PeerNode node, WinAudio audio)
        {
            _store = store;
            _node = node;
            _audio = audio;
            L10n.Lang = (_store.Prefs.Language == "en") ? "en" : "fa";
            _pal = ThemeManager.Get(_store.Prefs.Theme, _store.Prefs.AccentHex);

            Title = L10n.T("سوتو", "Sotto");
            Width = 1240;
            Height = 790;
            MinWidth = 900;
            MinHeight = 580;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            WindowStyle = WindowStyle.None;
            FlowDirection = L10n.IsEn ? FlowDirection.LeftToRight : FlowDirection.RightToLeft;
            FontFamily = ThemeManager.MainFont;

            UiKit.AttachModernChrome(this);
            SourceInitialized += (s, e) => ThemeManager.ApplyDarkTitleBar(this, _pal.IsDark);
            KeyDown += OnGlobalKeyDown;
            InitSystemTray();
            Closing += (s, e) =>
            {
                if (!_allowRealClose && _store.HasIdentity)
                {
                    e.Cancel = true;
                    MinimizeToTray();
                    return;
                }
                CleanupTray();
                _node.BroadcastPresence(false, 350);
                _audio.Dispose();
                _node.Dispose();
            };

            StateChanged += (s, e) =>
            {
                if (WindowState == WindowState.Minimized)
                {
                    _node.BackgroundMode = true;
                    _node.ActiveChatPeerId = null;
                    _node.BroadcastPresence(false, 250);
                }
                else if (IsVisible)
                {
                    _node.BackgroundMode = false;
                    _node.ActiveChatPeerId = _selectedPeerId;
                    _node.BroadcastPresence(true, 0);
                }
            };

            _node.OnMessageReceived += m => Dispatcher.BeginInvoke(new Action(() => HandleIncomingMessage(m)));
            _node.OnMessageUpdated += pid => Dispatcher.BeginInvoke(new Action(() => { if (pid == _selectedPeerId) RenderMessages(); RefreshSidebarContent(false); }));
            _node.OnContactAdded += c => Dispatcher.BeginInvoke(new Action(() =>
            {
                RefreshSidebarContent(false);
                if (!IsActive || !IsVisible || WindowState == WindowState.Minimized)
                {
                    string tTitle = L10n.T("مخاطب جدید", "New contact");
                    string tBody = L10n.T(c.Name + " به مخاطبین اضافه شد.", c.Name + " was added to your contacts.");
                    ShowDesktopToastNotification(c.Id, tTitle, tBody);
                    ShowTrayBalloon(tTitle, tBody);
                }
            }));
            _node.OnPeerDiscovered += dp => Dispatcher.BeginInvoke(new Action(RefreshNearby));
            _node.OnPeerStatusChanged += pid => Dispatcher.BeginInvoke(new Action(() => { RefreshSidebarContent(false); RefreshHeader(); RefreshNearby(); }));
            _node.OnCallSignal += ev => Dispatcher.BeginInvoke(new Action(() => HandleCallSignal(ev)));
            _node.OnCallAudioReceived += pcm => _audio.PlayCallFrame(pcm);

            _callTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
            _callTimer.Tick += (s, e) => UpdateCallTimer();

            _voiceRecTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(250) };
            _voiceRecTimer.Tick += (s, e) => UpdateVoiceRecTimer();

            var radarTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
            radarTimer.Tick += (s, e) =>
            {
                if (IsVisible && WindowState != WindowState.Minimized)
                {
                    RefreshNearby();
                    RefreshHeader();
                }
            };
            radarTimer.Start();

            BuildEntireUi();

            if (!string.IsNullOrEmpty(_store.VaultKeyError))
            {
                ShowVaultErrorOverlay();
            }
            else if (!_store.HasIdentity) ShowOnboarding();
            else
            {
                _node.Start(_store.Prefs.ListenPort, true);
                RefreshSidebarContent(false);
                if (!string.IsNullOrEmpty(_store.Prefs.LockPin)) ShowLockScreen();
            }
        }

        /* ==================== SYSTEM TRAY ==================== */

        private void InitSystemTray()
        {
            try
            {
                _trayIcon = new System.Windows.Forms.NotifyIcon();
                try { _trayIcon.Icon = System.Drawing.Icon.ExtractAssociatedIcon(Process.GetCurrentProcess().MainModule.FileName); }
                catch { _trayIcon.Icon = System.Drawing.SystemIcons.Application; }
                _trayIcon.Text = L10n.T("سوتو — فعال در پس‌زمینه", "Sotto — Active in background");
                _trayIcon.Visible = true;
                _trayIcon.DoubleClick += (s, e) => Dispatcher.BeginInvoke(new Action(RestoreFromTray));
                _trayIcon.BalloonTipClicked += (s, e) => Dispatcher.BeginInvoke(new Action(RestoreFromTray));

                var menu = new System.Windows.Forms.ContextMenu();
                menu.MenuItems.Add(L10n.T("باز کردن سوتو", "Open Sotto"), (s, e) => Dispatcher.BeginInvoke(new Action(RestoreFromTray)));
                menu.MenuItems.Add("-");
                menu.MenuItems.Add(L10n.T("خروج کامل", "Quit completely"), (s, e) => Dispatcher.BeginInvoke(new Action(() =>
                {
                    _allowRealClose = true;
                    Close();
                })));
                _trayIcon.ContextMenu = menu;
            }
            catch { }
        }

        private void MinimizeToTray()
        {
            _node.BackgroundMode = true;
            _node.ActiveChatPeerId = null;
            _node.BroadcastPresence(false);
            Hide();
            ShowTrayBalloon(L10n.T("سوتو در پس‌زمینه فعال است", "Sotto is running in background"), L10n.T("دریافت پیام‌ها و تماس‌ها ادامه دارد.", "Messages and calls will still arrive."));
        }

        private void RestoreFromTray()
        {
            _node.BackgroundMode = false;
            _node.BroadcastPresence(true);
            Show();
            WindowState = WindowState.Normal;
            Activate();
            Focus();
            if (!string.IsNullOrEmpty(_selectedPeerId))
            {
                _node.ActiveChatPeerId = _selectedPeerId;
                var c = _store.FindContact(_selectedPeerId);
                if (c != null && c.Unread > 0) { c.Unread = 0; _store.Save(); }
                _node.SendReadReceiptAsync(_selectedPeerId, true, null);
                RefreshSidebarContent(false);
            }
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
        private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

        private Window _activeToastWin;

        private void ShowDesktopToastNotification(string peerId, string title, string text)
        {
            try
            {
                try { System.Media.SystemSounds.Asterisk.Play(); } catch { }
                if (_activeToastWin != null)
                {
                    try { _activeToastWin.Close(); } catch { }
                    _activeToastWin = null;
                }

                var wa = SystemParameters.WorkArea;
                var toast = new Window
                {
                    Width = 352,
                    Height = 100,
                    Left = wa.Right - 364,
                    Top = wa.Bottom - 112,
                    WindowStartupLocation = WindowStartupLocation.Manual,
                    WindowStyle = WindowStyle.None,
                    AllowsTransparency = true,
                    Background = Brushes.Transparent,
                    Topmost = true,
                    ShowInTaskbar = false,
                    ShowActivated = false,
                    ResizeMode = ResizeMode.NoResize,
                    FlowDirection = L10n.IsEn ? FlowDirection.LeftToRight : FlowDirection.RightToLeft,
                    FontFamily = ThemeManager.MainFont
                };

                var card = new Border
                {
                    Background = _pal.Elevated,
                    BorderBrush = _pal.Accent,
                    BorderThickness = new Thickness(1.2),
                    CornerRadius = new CornerRadius(14),
                    Margin = new Thickness(8),
                    Padding = new Thickness(14, 10, 14, 10),
                    Cursor = Cursors.Hand,
                    Effect = UiKit.MenuShadow(true)
                };

                var row = new DockPanel { LastChildFill = true };
                var av = new Border
                {
                    Width = 42,
                    Height = 42,
                    CornerRadius = new CornerRadius(21),
                    Background = _pal.Accent,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = L10n.IsEn ? new Thickness(0, 0, 12, 0) : new Thickness(12, 0, 0, 0),
                    Child = Icons.Svg("chat", 20, Brushes.White)
                };
                DockPanel.SetDock(av, Dock.Left);
                row.Children.Add(av);

                var closeBtn = new TextBlock
                {
                    Text = "✕",
                    Foreground = _pal.Muted,
                    FontSize = 13,
                    VerticalAlignment = VerticalAlignment.Top,
                    Cursor = Cursors.Hand,
                    Margin = new Thickness(6, 0, 6, 0)
                };
                closeBtn.MouseLeftButtonUp += (s, e) => { e.Handled = true; try { toast.Close(); } catch { } };
                DockPanel.SetDock(closeBtn, Dock.Right);
                row.Children.Add(closeBtn);

                var txtSp = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                txtSp.Children.Add(new TextBlock
                {
                    Text = title ?? "Sotto",
                    Foreground = _pal.Text,
                    FontSize = 13.5,
                    FontWeight = FontWeights.Bold,
                    TextTrimming = TextTrimming.CharacterEllipsis
                });
                txtSp.Children.Add(new TextBlock
                {
                    Text = text ?? "",
                    Foreground = _pal.Muted,
                    FontSize = 12.5,
                    TextTrimming = TextTrimming.CharacterEllipsis,
                    Margin = new Thickness(0, 3, 0, 0)
                });
                row.Children.Add(txtSp);
                card.Child = row;
                toast.Content = card;

                card.MouseLeftButtonUp += (s, e) =>
                {
                    try { toast.Close(); } catch { }
                    RestoreFromTray();
                    if (!string.IsNullOrEmpty(peerId)) SelectContact(peerId);
                };

                var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(4.5) };
                timer.Tick += (s, e) =>
                {
                    timer.Stop();
                    try { toast.Close(); } catch { }
                };
                toast.Closed += (s, e) =>
                {
                    timer.Stop();
                    if (_activeToastWin == toast) _activeToastWin = null;
                };
                _activeToastWin = toast;
                toast.Show();
                try
                {
                    var hwnd = new System.Windows.Interop.WindowInteropHelper(toast).Handle;
                    if (hwnd != IntPtr.Zero)
                        SetWindowPos(hwnd, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0040);
                }
                catch { }
                timer.Start();
            }
            catch { }
        }

        private void ShowTrayBalloon(string title, string text)
        {
            try
            {
                if (_trayIcon != null)
                    _trayIcon.ShowBalloonTip(3500, title, text, System.Windows.Forms.ToolTipIcon.Info);
            }
            catch { }
        }

        private void CleanupTray()
        {
            try
            {
                if (_trayIcon != null)
                {
                    _trayIcon.Visible = false;
                    _trayIcon.Dispose();
                    _trayIcon = null;
                }
            }
            catch { }
        }

        /* ==================== GLOBAL KEYS & THEME ==================== */

        private void OnGlobalKeyDown(object sender, KeyEventArgs e)
        {
            if (Keyboard.Modifiers == ModifierKeys.Control && e.Key == Key.N)
            {
                e.Handled = true;
                SwitchSidebarMode("new_chat", true);
            }
            else if (Keyboard.Modifiers == ModifierKeys.Alt && e.SystemKey == Key.L)
            {
                e.Handled = true;
                ShowLockScreen();
            }
            else if (e.Key == Key.Escape)
            {
                if (_popoverLayer != null && _popoverLayer.Visibility == Visibility.Visible) ClosePopovers();
                else if (_modalConfirmOverlay != null && _modalConfirmOverlay.Visibility == Visibility.Visible) _modalConfirmOverlay.Visibility = Visibility.Collapsed;
                else if (_replyingTo != null || _editingMsg != null) ClearComposerMode();
                else if (_inChatSearchOpen) ToggleInChatSearch(false);
                else if (_profileDrawerOpen) { _profileDrawerOpen = false; _profileDrawer.Visibility = Visibility.Collapsed; }
                else if (_sidebarMode != "chats") SwitchSidebarMode("chats", true);
            }
        }

        private void RebuildTheme()
        {
            L10n.Lang = (_store.Prefs.Language == "en") ? "en" : "fa";
            FlowDirection = L10n.IsEn ? FlowDirection.LeftToRight : FlowDirection.RightToLeft;
            Title = L10n.T("سوتو", "Sotto");
            _pal = ThemeManager.Get(_store.Prefs.Theme, _store.Prefs.AccentHex);
            ThemeManager.ApplyDarkTitleBar(this, _pal.IsDark);
            BuildEntireUi();
            RefreshSidebarContent(false);
            RefreshNearby();
            if (!string.IsNullOrEmpty(_selectedPeerId)) SelectContact(_selectedPeerId);
        }

        /* ==================== ROOT SHELL (RAIL | SIDEBAR | STAGE | CONTACT INFO DRAWER) ==================== */

        private void BuildEntireUi()
        {
            Background = _pal.Bg;
            Foreground = _pal.Text;

            var outerFrame = new Border { BorderBrush = _pal.Border, BorderThickness = new Thickness(1), Background = _pal.Bg };
            _rootGrid = new Grid();

            var shell = new DockPanel();
            var titleBar = UiKit.BuildCustomTitleBar(this, _pal, L10n.T("سوتو", "Sotto"), true, null);
            DockPanel.SetDock(titleBar, Dock.Top);
            shell.Children.Add(titleBar);

            var mainCols = new Grid();
            mainCols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(64) });
            mainCols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(310, Math.Min(470, _store.Prefs.SidebarWidth))), MinWidth = 290, MaxWidth = 480 });
            mainCols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            mainCols.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            mainCols.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            _railHost = new Border
            {
                Background = _pal.Rail,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(0, 0, 0, 0)
            };
            RebuildRail();
            Grid.SetColumn(_railHost, 0);
            mainCols.Children.Add(_railHost);

            var sidebarBorder = new Border
            {
                Background = _pal.Side,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1, 0, 0, 0),
                ClipToBounds = true
            };
            _sidebarHost = new Grid();
            sidebarBorder.Child = _sidebarHost;
            Grid.SetColumn(sidebarBorder, 1);
            mainCols.Children.Add(sidebarBorder);

            var splitter = new GridSplitter
            {
                Width = 1,
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Background = _pal.Border,
                Cursor = Cursors.SizeWE
            };
            splitter.DragCompleted += (s, e) =>
            {
                _store.Prefs.SidebarWidth = (int)mainCols.ColumnDefinitions[1].ActualWidth;
                _store.Save();
            };
            Grid.SetColumn(splitter, 2);
            mainCols.Children.Add(splitter);

            _rightStageBorder = new Border
            {
                Background = _pal.Bg,
                ClipToBounds = true
            };
            var rightHost = new Grid();
            _chatArea = BuildChatArea();
            _emptyDashboard = BuildEmptyDashboard();
            rightHost.Children.Add(_chatArea);
            rightHost.Children.Add(_emptyDashboard);
            _rightStageBorder.Child = rightHost;
            Grid.SetColumn(_rightStageBorder, 3);
            mainCols.Children.Add(_rightStageBorder);

            // Exact 2026 WDS Contact Info Drawer (wa_07_contact_info.png — unified pure surface!)
            _profileDrawer = new Border
            {
                Width = 365,
                Background = _pal.Side,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(0, 0, 1, 0),
                Visibility = Visibility.Collapsed
            };
            var profScroll = UiKit.MakeSlimScrollViewer(_pal);
            _profileDrawerPanel = new StackPanel();
            profScroll.Content = _profileDrawerPanel;
            _profileDrawer.Child = profScroll;
            Grid.SetColumn(_profileDrawer, 4);
            mainCols.Children.Add(_profileDrawer);

            shell.Children.Add(mainCols);
            _rootGrid.Children.Add(shell);

            // Custom LTR Floating Popover Layer (Context Menus, Emoji Reaction Capsule, Attach Popover)
            _popoverLayer = new Grid
            {
                Background = Brushes.Transparent,
                Visibility = Visibility.Collapsed,
                FlowDirection = FlowDirection.LeftToRight
            };
            var backdrop = new Border { Background = Brushes.Transparent };
            backdrop.MouseLeftButtonDown += (s, e) => { e.Handled = true; ClosePopovers(); };
            backdrop.MouseRightButtonDown += (s, e) => { e.Handled = true; ClosePopovers(); };
            _popoverCanvas = new Canvas { FlowDirection = FlowDirection.LeftToRight };
            _popoverLayer.Children.Add(backdrop);
            _popoverLayer.Children.Add(_popoverCanvas);
            _rootGrid.Children.Add(_popoverLayer);

            _modalConfirmOverlay = new Border
            {
                Background = new SolidColorBrush(Color.FromArgb(115, 0, 0, 0)),
                Visibility = Visibility.Collapsed
            };
            _modalConfirmOverlay.MouseLeftButtonDown += (s, e) =>
            {
                if (ReferenceEquals(e.OriginalSource, _modalConfirmOverlay))
                    _modalConfirmOverlay.Visibility = Visibility.Collapsed;
            };

            _callOverlay = BuildCallOverlay();
            _lockOverlay = new Border { Background = new SolidColorBrush(Color.FromArgb(245, 16, 18, 18)), Visibility = Visibility.Collapsed };
            _onboardingOverlay = new Border { Visibility = Visibility.Collapsed };

            _rootGrid.Children.Add(_modalConfirmOverlay);
            _rootGrid.Children.Add(_callOverlay);
            _rootGrid.Children.Add(_lockOverlay);
            _rootGrid.Children.Add(_onboardingOverlay);

            outerFrame.Child = _rootGrid;
            Content = outerFrame;

            RefreshSidebarContent(false);
            UpdateStageVisibility();
        }

        /* ==================== CUSTOM FLOATING WDS POPOVER ENGINE ==================== */

        private void ClosePopovers()
        {
            if (_popoverCanvas != null) _popoverCanvas.Children.Clear();
            if (_popoverLayer != null) _popoverLayer.Visibility = Visibility.Collapsed;
        }

        private Point GetLtrPointInWindow(UIElement target, Point offset)
        {
            try
            {
                return target.TransformToAncestor(_rootGrid).Transform(offset);
            }
            catch
            {
                return Mouse.GetPosition(_popoverCanvas);
            }
        }

        private void ShowCustomPopoverAt(FrameworkElement card, double rawLtrX, double rawLtrY, bool anchorBottom, Point popOrigin)
        {
            ClosePopovers();
            _popoverLayer.Visibility = Visibility.Visible;
            card.FlowDirection = FlowDirection.RightToLeft;
            card.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            double cw = Math.Max(160, card.DesiredSize.Width);
            double ch = Math.Max(42, card.DesiredSize.Height);

            double winW = Math.Max(420, ActualWidth - 16);
            double winH = Math.Max(340, ActualHeight - 16);

            double x = rawLtrX;
            double y = anchorBottom ? (rawLtrY - ch) : rawLtrY;

            if (x + cw > winW - 12) x = winW - cw - 12;
            if (x < 12) x = 12;
            if (y + ch > winH - 12) y = Math.Max(12, rawLtrY - ch - 6);
            if (y < 42) y = 42;

            Canvas.SetLeft(card, x);
            Canvas.SetTop(card, y);
            _popoverCanvas.Children.Add(card);
            UiKit.AnimateBubblePop(card, popOrigin, anchorBottom ? 14 : -12, 235);
        }

        private Border MakeWdsPopoverCard(double minWidth)
        {
            return new Border
            {
                MinWidth = minWidth,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(4),
                Effect = UiKit.MenuShadow(_pal.IsDark)
            };
        }

        private Border MakeWdsDivider()
        {
            return new Border
            {
                Height = 1,
                Background = _pal.Border,
                Margin = new Thickness(8, 3, 8, 3)
            };
        }

        /* ==================== 2026 WDS 64PX LEFT NAV RAIL (wa_01_home.png) ==================== */

        private void RebuildRail()
        {
            if (_railHost == null) return;
            var dock = new DockPanel { LastChildFill = false, Margin = new Thickness(0, 10, 0, 12) };

            var top = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            bool isChatsGroup = _sidebarMode == "chats" || _sidebarMode == "new_chat" || _sidebarMode == "archived";
            bool isSettingsGroup = _sidebarMode.StartsWith("settings_");

            int totalUnread = 0;
            for (int i = 0; i < _store.Contacts.Count; i++)
                if (!_store.Contacts[i].Archived) totalUnread += _store.Contacts[i].Unread;

            top.Children.Add(MakeRailButton("chat", L10n.T("گفتگوها", "Chats"), isChatsGroup, totalUnread, () => SwitchSidebarMode("chats", true)));
            top.Children.Add(new Border { Height = 6 });
            top.Children.Add(MakeRailButton("phone", L10n.T("تماس‌ها", "Calls"), _sidebarMode == "calls", 0, () => SwitchSidebarMode("calls", true)));
            top.Children.Add(new Border { Height = 6 });
            top.Children.Add(MakeRailButton("contacts", L10n.T("مخاطبین", "Contacts"), false, _node.GetNearbyPeers().Count, () => SwitchSidebarMode("new_chat", true)));
            top.Children.Add(new Border { Height = 6 });
            top.Children.Add(MakeRailButton("starOutline", L10n.T("پیام‌های ستاره‌دار", "Starred Messages"), _sidebarMode == "starred", 0, () => SwitchSidebarMode("starred", true)));
            DockPanel.SetDock(top, Dock.Top);
            dock.Children.Add(top);

            var bot = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            bot.Children.Add(MakeRailButton("settings", L10n.T("تنظیمات", "Settings"), isSettingsGroup, 0, () => SwitchSidebarMode("settings_hub", true)));
            bot.Children.Add(new Border { Height = 10 });

            // Circular User Avatar at Bottom of Left Rail (exact match to wa_01_home.png & wa_08_settings.png!)
            string myId = _store.Me != null ? Pc3Engine.ToHex(_store.Me.PubKey) : "";
            var avRing = new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = isSettingsGroup ? (Brush)_pal.ActiveRow : Brushes.Transparent,
                BorderBrush = isSettingsGroup ? (Brush)_pal.Accent : Brushes.Transparent,
                BorderThickness = new Thickness(isSettingsGroup ? 2 : 0),
                Cursor = Cursors.Hand,
                ToolTip = L10n.T("پروفایل و تنظیمات شما", "Your Profile & Settings")
            };
            avRing.Child = UiKit.MakeAvatar(_pal, myId, _store.Me != null ? _store.Me.DisplayName : L10n.T("من", "Me"), 34, false, false, _pal.Rail, _store.Prefs.AvatarB64);
            UiKit.AttachPressBounce(avRing, 0.90);
            avRing.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("settings_hub", true);
            bot.Children.Add(avRing);

            DockPanel.SetDock(bot, Dock.Bottom);
            dock.Children.Add(bot);

            _railHost.Child = dock;
        }

        private UIElement MakeRailButton(string icon, string tooltip, bool active, int badge, Action onClick)
        {
            var host = new Grid { Width = 42, Height = 42 };
            Brush normalBg = active ? (Brush)_pal.ActiveRow : Brushes.Transparent;
            Brush fg = active ? (Brush)_pal.Text : _pal.Muted;

            var btn = new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = normalBg,
                Cursor = Cursors.Hand,
                ToolTip = tooltip
            };
            btn.Child = Icons.Svg(icon, 20, fg);
            btn.MouseEnter += (s, e) => { if (!active) btn.Background = _pal.CardHover; };
            btn.MouseLeave += (s, e) => { if (!active) btn.Background = Brushes.Transparent; };
            UiKit.AttachPressBounce(btn, 0.90);
            btn.MouseLeftButtonUp += (s, e) => { if (onClick != null) onClick(); };
            host.Children.Add(btn);

            if (badge > 0)
            {
                var b = new Border
                {
                    MinWidth = 18,
                    Height = 18,
                    CornerRadius = new CornerRadius(9),
                    Background = _pal.Accent,
                    Padding = new Thickness(4, 0, 4, 0),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Top
                };
                b.Child = new TextBlock
                {
                    Text = badge > 99 ? "99+" : badge.ToString(),
                    Foreground = Brushes.White,
                    FontSize = 10,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                host.Children.Add(b);
            }
            return host;
        }

        /* ==================== SIDEBAR MULTI-VIEW ENGINE ==================== */

        private void SwitchSidebarMode(string mode, bool animate)
        {
            _sidebarMode = mode;
            RebuildRail();
            RefreshSidebarContent(animate);
        }

        private void RefreshSidebarContent(bool animate)
        {
            if (_sidebarHost == null) return;
            RebuildRail();
            _sidebarHost.Children.Clear();

            FrameworkElement view;
            if (_sidebarMode == "new_chat") view = BuildSidebarNewChatView();
            else if (_sidebarMode == "archived") view = BuildSidebarArchivedView();
            else if (_sidebarMode == "calls") view = BuildSidebarCallsView();
            else if (_sidebarMode == "starred") view = BuildSidebarStarredView();
            else if (_sidebarMode == "settings_hub") view = BuildSidebarSettingsHubView();
            else if (_sidebarMode == "settings_profile") view = BuildSidebarEditProfileView();
            else if (_sidebarMode == "settings_network") view = BuildSidebarNetworkSettingsView();
            else if (_sidebarMode == "settings_privacy") view = BuildSidebarPrivacySettingsView();
            else if (_sidebarMode == "settings_chats") view = BuildSidebarChatsSettingsView();
            else if (_sidebarMode == "settings_about") view = BuildSidebarAboutView();
            else view = BuildSidebarChatsView();

            _sidebarHost.Children.Add(view);
            if (animate)
                UiKit.AnimateFadeSlide(view, _sidebarMode == "chats" ? 22 : -28, 0, 210);
        }

        /* ==================== SIDEBAR VIEW 1: MAIN CHATS LIST (wa_01_home.png & wa_02_chat_rc.png) ==================== */

        private FrameworkElement BuildSidebarChatsView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var top = new StackPanel();

            // 1. Editorial Header: OBSIDIAN · DIRECT eyebrow + calm title + quiet 1-line status + '+' New Chat button
            var hdrWrap = new StackPanel { Margin = new Thickness(18, 12, 18, 8) };
            var hdr = new DockPanel();
            var rightActions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };

            var newChatBtn = new Border
            {
                Width = 40,
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = _pal.Accent,
                Cursor = Cursors.Hand,
                ToolTip = L10n.T("گفتگوی جدید (Ctrl+N)", "New Chat (Ctrl+N)"),
                Margin = new Thickness(0, 0, 6, 0)
            };
            newChatBtn.Child = Icons.Svg("plus", 19, _pal.OnAccent);
            newChatBtn.MouseEnter += (s, e) => newChatBtn.Background = _pal.AccentHover;
            newChatBtn.MouseLeave += (s, e) => newChatBtn.Background = _pal.Accent;
            UiKit.AttachPressBounce(newChatBtn, 0.89);
            newChatBtn.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("new_chat", true);

            var moreBtn = UiKit.MakeCircleIconButton(_pal, "more", L10n.T("منو", "Menu"), 38, 19, false, null, _pal.Muted);
            moreBtn.Click += (s, e) => ShowSidebarOverflowMenu(moreBtn);

            rightActions.Children.Add(moreBtn);
            rightActions.Children.Add(newChatBtn);
            DockPanel.SetDock(rightActions, Dock.Right);
            hdr.Children.Add(rightActions);

            var titleStack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            titleStack.Children.Add(new TextBlock
            {
                Text = "S O T T O  ·  D I R E C T",
                FontSize = 9.2,
                FontWeight = FontWeights.SemiBold,
                Foreground = _pal.Muted,
                FlowDirection = FlowDirection.LeftToRight,
                HorizontalAlignment = HorizontalAlignment.Left
            });
            titleStack.Children.Add(new TextBlock
            {
                Text = L10n.T("پیام‌ها", "Messages"),
                FontSize = 21,
                FontWeight = FontWeights.Bold,
                Foreground = _pal.Text,
                Margin = new Thickness(0, 2, 0, 2)
            });
            bool connReady = _node != null && (_node.Relay.ConnectedCount > 0 || _node.IsBridgeConnected || _node.GetNearbyPeers().Count > 0);
            var stLine = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            stLine.Children.Add(new System.Windows.Shapes.Ellipse
            {
                Width = 6,
                Height = 6,
                Fill = connReady ? (Brush)_pal.Accent : _pal.Muted,
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            stLine.Children.Add(new TextBlock
            {
                Text = connReady
                    ? L10n.T("متصل مستقیم · بدون سرور", "Direct · Serverless")
                    : L10n.T("آمادهٔ اتصال مستقیم", "Ready for direct link"),
                FontSize = 11.2,
                Foreground = _pal.Muted,
                VerticalAlignment = VerticalAlignment.Center
            });
            titleStack.Children.Add(stLine);
            hdr.Children.Add(titleStack);
            hdrWrap.Children.Add(hdr);
            top.Children.Add(hdrWrap);

            // 2. 40px Soft Search Pill (CornerRadius = 20, zero border until focus!)
            var searchPill = new Border
            {
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = _pal.Card,
                BorderBrush = Brushes.Transparent,
                BorderThickness = new Thickness(1.3),
                Margin = new Thickness(16, 0, 16, 6),
                Padding = new Thickness(14, 0, 14, 0)
            };
            var sDock = new DockPanel();
            var sIco = new Border { Child = Icons.Svg("search", 16, _pal.Muted), Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(sIco, Dock.Left);
            sDock.Children.Add(sIco);

            var sGrid = new Grid { VerticalAlignment = VerticalAlignment.Center };
            var sPh = new TextBlock
            {
                Text = L10n.T("جست و جو", "Search"),
                Foreground = _pal.Muted,
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center,
                IsHitTestVisible = false,
                Visibility = string.IsNullOrEmpty(_searchFilter) ? Visibility.Visible : Visibility.Collapsed
            };
            var sBox = new TextBox
            {
                Text = _searchFilter,
                Background = Brushes.Transparent,
                Foreground = _pal.Text,
                CaretBrush = _pal.Accent,
                BorderThickness = new Thickness(0),
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center
            };
            sBox.GotFocus += (s, e) => { searchPill.Background = _pal.Elevated; searchPill.BorderBrush = _pal.Accent; };
            sBox.LostFocus += (s, e) => { searchPill.Background = _pal.Card; searchPill.BorderBrush = Brushes.Transparent; };
            sBox.TextChanged += (s, e) =>
            {
                _searchFilter = sBox.Text.Trim();
                sPh.Visibility = string.IsNullOrEmpty(sBox.Text) ? Visibility.Visible : Visibility.Collapsed;
                PopulateChatRowsList();
            };
            sGrid.Children.Add(sPh);
            sGrid.Children.Add(sBox);
            sDock.Children.Add(sGrid);
            searchPill.Child = sDock;
            top.Children.Add(searchPill);

            // 3. Filter Chips Row (All, Unread, Favourites, Pinned)
            var chipsRow = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(16, 2, 16, 6) };
            chipsRow.Children.Add(MakeWdsFilterChip(L10n.T("همه", "All"), "all"));
            chipsRow.Children.Add(MakeWdsFilterChip(L10n.T("خوانده‌نشده", "Unread"), "unread"));
            chipsRow.Children.Add(MakeWdsFilterChip(L10n.T("علاقه‌مندی‌ها", "Favourites"), "fav"));
            chipsRow.Children.Add(MakeWdsFilterChip(L10n.T("سنجاق‌شده", "Pinned"), "pinned"));
            top.Children.Add(chipsRow);

            // Nearby LAN Radar Banner
            _nearbyCard = new Border
            {
                Background = _pal.OkSoft,
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(12, 8, 12, 8),
                Margin = new Thickness(16, 0, 16, 6),
                Visibility = Visibility.Collapsed
            };
            _nearbyPanel = new StackPanel();
            _nearbyCard.Child = _nearbyPanel;
            top.Children.Add(_nearbyCard);
            RefreshNearby();

            DockPanel.SetDock(top, Dock.Top);
            dock.Children.Add(top);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            _contactsPanel = new StackPanel { Margin = new Thickness(0, 0, 0, 12) };
            scroll.Content = _contactsPanel;
            dock.Children.Add(scroll);

            PopulateChatRowsList();
            return dock;
        }

        private UIElement MakeWdsFilterChip(string label, string key)
        {
            bool active = _chatFilter == key;
            var pill = new Border
            {
                Height = 32,
                CornerRadius = new CornerRadius(16),
                Background = active ? (Brush)_pal.Text : Brushes.Transparent,
                BorderBrush = active ? (Brush)_pal.Text : (Brush)_pal.ChipBorder,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(12, 0, 12, 0),
                Margin = new Thickness(0, 0, 6, 5),
                Cursor = Cursors.Hand
            };
            pill.Child = new TextBlock
            {
                Text = label,
                Foreground = active ? (Brush)_pal.Bg : _pal.Muted,
                FontSize = 12.2,
                FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                VerticalAlignment = VerticalAlignment.Center
            };
            pill.MouseEnter += (s, e) => { if (!active) pill.Background = _pal.CardHover; };
            pill.MouseLeave += (s, e) => { if (!active) pill.Background = Brushes.Transparent; };
            UiKit.AttachPressBounce(pill, 0.93);
            pill.MouseLeftButtonUp += (s, e) =>
            {
                _chatFilter = key;
                RefreshSidebarContent(false);
            };
            return pill;
        }

        private void PopulateChatRowsList()
        {
            if (_contactsPanel == null) return;
            _contactsPanel.Children.Clear();
            string q = (_searchFilter ?? "").ToLowerInvariant();

            int archivedCount = 0;
            for (int i = 0; i < _store.Contacts.Count; i++)
                if (_store.Contacts[i].Archived && !_store.Contacts[i].IsSelf) archivedCount++;

            if (archivedCount > 0 && string.IsNullOrEmpty(q) && _chatFilter == "all")
            {
                var archRow = new Border
                {
                    Height = 48,
                    CornerRadius = new CornerRadius(12),
                    Margin = new Thickness(10, 0, 10, 2),
                    Padding = new Thickness(14, 0, 14, 0),
                    Background = Brushes.Transparent,
                    Cursor = Cursors.Hand
                };
                var ad = new DockPanel();
                var cnt = new TextBlock { Text = archivedCount.ToString(), Foreground = _pal.Accent, FontSize = 12.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
                DockPanel.SetDock(cnt, Dock.Right);
                ad.Children.Add(cnt);
                var al = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                al.Children.Add(new Border { Child = Icons.Svg("archive", 18, _pal.Muted), Margin = new Thickness(0, 0, 16, 0) });
                al.Children.Add(new TextBlock { Text = L10n.T("بایگانی‌شده", "Archived"), Foreground = _pal.Text, FontSize = 14.5, FontWeight = FontWeights.SemiBold });
                ad.Children.Add(al);
                archRow.Child = ad;
                archRow.MouseEnter += (s, e) => archRow.Background = _pal.CardHover;
                archRow.MouseLeave += (s, e) => archRow.Background = Brushes.Transparent;
                archRow.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("archived", true);
                _contactsPanel.Children.Add(archRow);
            }

            var ordered = new List<ContactRecord>(_store.Contacts);
            ordered.Sort((a, b) =>
            {
                if (a.Pinned != b.Pinned) return a.Pinned ? -1 : 1;
                if (a.IsSelf != b.IsSelf) return a.IsSelf ? -1 : 1;
                var la = _store.GetLastMessage(a.Id);
                var lb = _store.GetLastMessage(b.Id);
                long ta = la != null ? la.Timestamp : a.LastSeen;
                long tb = lb != null ? lb.Timestamp : b.LastSeen;
                return tb.CompareTo(ta);
            });

            int shown = 0;
            for (int i = 0; i < ordered.Count; i++)
            {
                ContactRecord c = ordered[i];
                if (c.Archived && !c.IsSelf) continue;
                if (q.Length > 0 && !c.Name.ToLowerInvariant().Contains(q)) continue;
                if (_chatFilter == "unread" && c.Unread <= 0) continue;
                if (_chatFilter == "fav" && !c.Favourite) continue;
                if (_chatFilter == "group" && c.ChatType != "group") continue;
                if (_chatFilter == "channel" && c.ChatType != "channel") continue;
                if (_chatFilter == "pinned" && !c.Pinned) continue;
                shown++;
                _contactsPanel.Children.Add(BuildWdsChatRow(c));
            }

            if (shown == 0)
            {
                var empty = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(20, 48, 20, 20) };
                empty.Children.Add(new TextBlock { Text = L10n.T("گفتگویی در این بخش نیست", "No chats here"), Foreground = _pal.Muted, FontSize = 14, HorizontalAlignment = HorizontalAlignment.Center });
                _contactsPanel.Children.Add(empty);
            }
        }

        private UIElement BuildWdsChatRow(ContactRecord c)
        {
            bool sel = c.Id == _selectedPeerId;
            bool online = !c.IsSelf && _node.IsPeerConnected(c.Id);
            bool typing = !c.IsSelf && _node.IsPeerTyping(c.Id);
            MessageRecord last = _store.GetLastMessage(c.Id);

            // Exact 2026 WDS 72px zero-divider row with rounded-12px active/hover pill!
            var card = new Border
            {
                Height = 72,
                Background = sel ? (Brush)_pal.ActiveRow : Brushes.Transparent,
                CornerRadius = new CornerRadius(12),
                Padding = new Thickness(12, 0, 12, 0),
                Margin = new Thickness(10, 1, 10, 1),
                Cursor = Cursors.Hand
            };

            var hoverChevron = new Border
            {
                Width = 22,
                Height = 20,
                CornerRadius = new CornerRadius(6),
                Background = Brushes.Transparent,
                Child = Icons.Svg("chevronDown", 15, _pal.Muted),
                Opacity = 0,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(4, 0, 0, 0)
            };

            card.MouseEnter += (s, e) =>
            {
                if (!sel) card.Background = _pal.CardHover;
                hoverChevron.Opacity = 1;
            };
            card.MouseLeave += (s, e) =>
            {
                if (!sel) card.Background = Brushes.Transparent;
                hoverChevron.Opacity = 0;
            };

            ContactRecord localC = c;
            card.MouseRightButtonUp += (s, e) =>
            {
                e.Handled = true;
                Point pt = Mouse.GetPosition(_popoverCanvas);
                ShowChatRowContextMenu(localC, pt.X, pt.Y);
            };
            hoverChevron.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                Point pt = GetLtrPointInWindow(hoverChevron, new Point(0, 22));
                ShowChatRowContextMenu(localC, pt.X, pt.Y);
            };

            var row = new DockPanel();
            string avB64 = c.IsSelf ? _store.Prefs.AvatarB64 : c.AvatarB64;
            var av = UiKit.MakeAvatar(_pal, c.Id, c.Name, 49, c.IsSelf, online, _pal.Side, avB64);
            var avWrap = new Border { Child = av, Margin = new Thickness(0, 0, 13, 0), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(avWrap, Dock.Left);
            row.Children.Add(avWrap);

            var info = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var topLine = new DockPanel();
            if (last != null)
            {
                string timeTxt = FormatChatListTime(last.Timestamp);
                var tm = new TextBlock
                {
                    Text = timeTxt,
                    Foreground = c.Unread > 0 ? (Brush)_pal.Accent : _pal.Muted,
                    FontWeight = c.Unread > 0 ? FontWeights.SemiBold : FontWeights.Normal,
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                    Margin = new Thickness(8, 0, 0, 0)
                };
                DockPanel.SetDock(tm, Dock.Right);
                topLine.Children.Add(tm);
            }
            string displayTitle = c.IsSelf ? ((_store.Me != null ? _store.Me.DisplayName : c.Name) + L10n.T(" (شما)", " (You)")) : c.Name;
            topLine.Children.Add(new TextBlock
            {
                Text = displayTitle,
                FontWeight = FontWeights.SemiBold,
                FontSize = 15,
                Foreground = _pal.Text,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            info.Children.Add(topLine);

            var botLine = new DockPanel { Margin = new Thickness(0, 3, 0, 0) };
            var trailing = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (c.Favourite)
                trailing.Children.Add(new Border { Child = Icons.Svg("heart", 13, _pal.Muted), Margin = new Thickness(4, 0, 0, 0) });
            if (c.Muted)
                trailing.Children.Add(new Border { Child = Icons.Svg("mute", 14, _pal.Muted), Margin = new Thickness(4, 0, 0, 0) });
            if (c.Pinned && !c.IsSelf)
                trailing.Children.Add(new Border { Child = Icons.Svg("pin", 14, _pal.Muted), Margin = new Thickness(4, 0, 0, 0) });
            if (c.Unread > 0)
            {
                var badge = new Border
                {
                    MinWidth = 20,
                    Height = 20,
                    Background = _pal.Accent,
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(6, 0, 6, 0),
                    Margin = new Thickness(4, 0, 0, 0)
                };
                badge.Child = new TextBlock
                {
                    Text = c.Unread.ToString(),
                    Foreground = Brushes.White,
                    FontSize = 11,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                };
                trailing.Children.Add(badge);
            }
            trailing.Children.Add(hoverChevron);
            DockPanel.SetDock(trailing, Dock.Right);
            botLine.Children.Add(trailing);

            var previewRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (!typing && last != null && last.FromMe && !last.Deleted)
            {
                string tickIc = (last.Read || last.Acked) ? "checkDouble" : (last.Delivered ? "check" : "clock");
                Brush tickBr = last.Read ? (Brush)_pal.BlueTick : _pal.Muted;
                previewRow.Children.Add(new Border { Child = Icons.Svg(tickIc, 15, tickBr), Margin = new Thickness(0, 0, 5, 0), VerticalAlignment = VerticalAlignment.Center });
            }

            string preview = typing
                ? L10n.T("در حال نوشتن...", "Typing...")
                : (last == null ? (c.IsSelf ? L10n.T("پیام به خودتان", "Message yourself") : L10n.T("برای شروع گفتگو کلیک کنید", "Click to start chatting"))
                    : (last.Deleted ? L10n.T("این پیام حذف شد", "This message was deleted")
                        : (last.Kind == "image" ? L10n.T("📷 تصویر", "📷 Photo") : last.Kind == "voice" ? L10n.T("🎤 پیام صوتی", "🎤 Voice message") : last.Kind == "file" ? ("📎 " + last.FileName) : last.Body)));
            previewRow.Children.Add(new TextBlock
            {
                Text = preview,
                FontSize = 13,
                Foreground = typing ? (Brush)_pal.Accent : _pal.Muted,
                FontWeight = typing ? FontWeights.SemiBold : FontWeights.Normal,
                TextTrimming = TextTrimming.CharacterEllipsis,
                MaxWidth = 235
            });
            botLine.Children.Add(previewRow);
            info.Children.Add(botLine);

            row.Children.Add(info);
            card.Child = row;

            string pid = c.Id;
            card.MouseLeftButtonUp += (s, e) => SelectContact(pid);
            return card;
        }

        /* ==================== EXACT 2026 WDS CHAT ROW RIGHT-CLICK MENU (wa_02_chat_rc.png) ==================== */

        private void ShowChatRowContextMenu(ContactRecord c, double ltrX, double ltrY)
        {
            if (c == null) return;
            var card = MakeWdsPopoverCard(198);
            var sp = new StackPanel();

            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "chat", L10n.T("ارسال پیام", "Message"), null, false, () =>
            {
                ClosePopovers();
                _sidebarMode = "chats";
                SelectContact(c.Id);
            }));
            if (!c.IsSelf && c.ChatType == "dm")
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "phone", L10n.T("تماس صوتی", "Voice call"), null, false, () =>
                {
                    ClosePopovers();
                    _sidebarMode = "chats";
                    SelectContact(c.Id);
                    StartOutgoingCall();
                }));
            }
            sp.Children.Add(MakeWdsDivider());

            if (!c.IsSelf)
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "archive", c.Archived ? L10n.T("خروج از بایگانی", "Unarchive chat") : L10n.T("بایگانی گفتگو", "Archive chat"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactArchived(c.Id);
                    RefreshSidebarContent(false);
                }));
            }
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "pin", c.Pinned ? L10n.T("برداشتن سنجاق", "Unpin chat") : L10n.T("سنجاق گفتگو", "Pin chat"), null, false, () =>
            {
                ClosePopovers();
                _store.ToggleContactPin(c.Id);
                RefreshSidebarContent(false);
            }));
            if (!c.IsSelf)
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "unread", c.Unread > 0 ? L10n.T("علامت به عنوان خوانده‌شده", "Mark as read") : L10n.T("علامت به عنوان خوانده‌نشده", "Mark as unread"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactUnread(c.Id);
                    RefreshSidebarContent(false);
                }));
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, c.Favourite ? "heart" : "heartOutline", c.Favourite ? L10n.T("حذف از علاقه‌مندی‌ها", "Remove from Favourites") : L10n.T("افزودن به علاقه‌مندی‌ها", "Add to Favourites"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactFavourite(c.Id);
                    RefreshSidebarContent(false);
                }));
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "mute", c.Muted ? L10n.T("فعال کردن اعلان‌ها", "Unmute notifications") : L10n.T("بی‌صدا کردن اعلان‌ها", "Mute notifications"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactMute(c.Id);
                    RefreshSidebarContent(false);
                }));
            }
            sp.Children.Add(MakeWdsDivider());
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "clearCircle", L10n.T("پاک کردن گفتگو", "Clear chat"), null, false, () =>
            {
                ClosePopovers();
                ShowWdsConfirmModal(L10n.T("پاک کردن این گفتگو؟", "Clear this chat?"), L10n.T("تمام پیام‌های گفتگو با «" + c.Name + "» پاک خواهد شد.", "All messages with \"" + c.Name + "\" will be cleared."), L10n.T("پاک کردن گفتگو", "Clear Chat"), true, () =>
                {
                    _store.ClearChatMessages(c.Id);
                    if (_selectedPeerId == c.Id) RenderMessages();
                    RefreshSidebarContent(false);
                });
            }));
            if (!c.IsSelf)
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "trash", L10n.T("حذف گفتگو", "Delete chat"), null, true, () =>
                {
                    ClosePopovers();
                    ConfirmAndDeleteContact(c);
                }));
            }

            card.Child = sp;
            ShowCustomPopoverAt(card, ltrX, ltrY, false, new Point(0.2, 0.0));
        }

        private void ShowSidebarOverflowMenu(UIElement target)
        {
            var card = MakeWdsPopoverCard(192);
            var sp = new StackPanel();
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "personAdd", L10n.T("مخاطب جدید", "New Contact"), null, false, () =>
            {
                ClosePopovers();
                OpenConnectHub("qr");
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "starOutline", L10n.T("پیام‌های ستاره‌دار", "Starred Messages"), null, false, () =>
            {
                ClosePopovers();
                SwitchSidebarMode("starred", true);
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "archive", L10n.T("گفتگوهای بایگانی‌شده", "Archived Chats"), null, false, () =>
            {
                ClosePopovers();
                SwitchSidebarMode("archived", true);
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "lock", L10n.T("قفل برنامه", "App Lock"), null, false, () =>
            {
                ClosePopovers();
                ShowLockScreen();
            }));
            sp.Children.Add(MakeWdsDivider());
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "settings", L10n.T("تنظیمات", "Settings"), null, false, () =>
            {
                ClosePopovers();
                SwitchSidebarMode("settings_hub", true);
            }));
            card.Child = sp;

            Point pt = GetLtrPointInWindow(target, new Point(0, 42));
            ShowCustomPopoverAt(card, pt.X, pt.Y, false, new Point(0.15, 0.0));
        }

        /* ==================== SIDEBAR VIEW 2: NEW CHAT / SELECT CONTACT (wa_03_new_chat.png) ==================== */

        private FrameworkElement BuildSidebarNewChatView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var top = new StackPanel();

            // Header: ← گفتگوی جدید
            top.Children.Add(BuildSidebarSubHeader(L10n.T("گفتگوی جدید", "New Chat"), () => SwitchSidebarMode("chats", true)));

            // Focused Green-Outlined Search Pill (wa_03_new_chat.png!)
            var searchPill = new Border
            {
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = _pal.Elevated,
                BorderBrush = _pal.Accent,
                BorderThickness = new Thickness(1.4),
                Margin = new Thickness(16, 4, 16, 10),
                Padding = new Thickness(14, 0, 14, 0)
            };
            var sDock = new DockPanel();
            var sIco = new Border { Child = Icons.Svg("search", 16, _pal.Muted), Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(sIco, Dock.Left);
            sDock.Children.Add(sIco);

            var listHost = new StackPanel { Margin = new Thickness(0, 0, 0, 16) };

            var sGrid = new Grid { VerticalAlignment = VerticalAlignment.Center };
            var sPh = new TextBlock
            {
                Text = L10n.T("جستجوی نام یا شناسهٔ مخاطب", "Search name or contact ID"),
                Foreground = _pal.Muted,
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center,
                IsHitTestVisible = false,
                Visibility = string.IsNullOrEmpty(_newChatSearch) ? Visibility.Visible : Visibility.Collapsed
            };
            var sBox = new TextBox
            {
                Text = _newChatSearch,
                Background = Brushes.Transparent,
                Foreground = _pal.Text,
                CaretBrush = _pal.Accent,
                BorderThickness = new Thickness(0),
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center
            };

            Action populate = () =>
            {
                listHost.Children.Clear();
                string q = (_newChatSearch ?? "").ToLowerInvariant();
                if (string.IsNullOrEmpty(q))
                {
                    // 48x48 Green Circle Action Rows (wa_03_new_chat.png!)
                    listHost.Children.Add(MakeGreenCircleActionRow("personAdd", L10n.T("مخاطب جدید", "New Contact"), () => OpenConnectHub("qr")));
                    listHost.Children.Add(MakeGreenCircleActionRow("wifi", L10n.T("دستگاه‌های نزدیک در وای‌فای", "Nearby Devices on Wi-Fi"), () => OpenConnectHub("radar")));
                    listHost.Children.Add(MakeGreenCircleActionRow("music", L10n.T("اتصال با نغمهٔ صوتی", "Connect via Sound Chime"), () => OpenConnectHub("sound")));
                }

                // Self Contact Row: "(شما) پیام به خودتان"
                ContactRecord selfC = null;
                for (int i = 0; i < _store.Contacts.Count; i++)
                    if (_store.Contacts[i].IsSelf) { selfC = _store.Contacts[i]; break; }

                if (selfC != null && string.IsNullOrEmpty(q))
                {
                    listHost.Children.Add(MakeContactPickerRow(
                        selfC,
                        (_store.Me != null ? _store.Me.DisplayName : selfC.Name) + L10n.T(" (شما)", " (You)"),
                        L10n.T("پیام به خودتان", "Message yourself"),
                        _store.Prefs.AvatarB64));
                }

                var peers = new List<ContactRecord>();
                int onlineCnt = 0;
                for (int i = 0; i < _store.Contacts.Count; i++)
                {
                    var c = _store.Contacts[i];
                    if (c.IsSelf || (c.ChatType != null && c.ChatType != "dm")) continue;
                    if (q.Length > 0 && !c.Name.ToLowerInvariant().Contains(q)) continue;
                    peers.Add(c);
                    if (_node.IsPeerConnected(c.Id)) onlineCnt++;
                }
                peers.Sort((a, b) =>
                {
                    bool oa = _node.IsPeerConnected(a.Id);
                    bool ob = _node.IsPeerConnected(b.Id);
                    if (oa != ob) return oa ? -1 : 1;
                    return string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase);
                });

                var secHdr = new DockPanel { Margin = new Thickness(20, 14, 20, 6) };
                if (onlineCnt > 0)
                {
                    var onPill = new Border
                    {
                        Background = _pal.OkSoft,
                        CornerRadius = new CornerRadius(10),
                        Padding = new Thickness(9, 2, 9, 2),
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    onPill.Child = new TextBlock { Text = onlineCnt + L10n.T(" آنلاین", " online"), Foreground = _pal.Ok, FontSize = 11.5, FontWeight = FontWeights.Bold };
                    DockPanel.SetDock(onPill, Dock.Right);
                    secHdr.Children.Add(onPill);
                }
                secHdr.Children.Add(new TextBlock
                {
                    Text = L10n.T("مخاطبین روی سوتو", "Contacts on Sotto"),
                    Foreground = _pal.Muted,
                    FontSize = 13,
                    FontWeight = FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Center
                });
                listHost.Children.Add(secHdr);

                if (peers.Count == 0)
                {
                    listHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("مخاطبی یافت نشد.", "No contacts found."),
                        Foreground = _pal.Muted,
                        FontSize = 13.5,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(0, 24, 0, 0)
                    });
                }
                else
                {
                    for (int i = 0; i < peers.Count; i++)
                    {
                        var c = peers[i];
                        bool online = _node.IsPeerConnected(c.Id);
                        string sub = online ? L10n.T("آنلاین", "Online") : FormatLastSeen(c.LastSeen);
                        listHost.Children.Add(MakeContactPickerRow(c, c.Name, sub, c.AvatarB64));
                    }
                }
            };

            sBox.TextChanged += (s, e) =>
            {
                _newChatSearch = sBox.Text.Trim();
                sPh.Visibility = string.IsNullOrEmpty(sBox.Text) ? Visibility.Visible : Visibility.Collapsed;
                populate();
            };
            sGrid.Children.Add(sPh);
            sGrid.Children.Add(sBox);
            sDock.Children.Add(sGrid);
            searchPill.Child = sDock;
            top.Children.Add(searchPill);

            DockPanel.SetDock(top, Dock.Top);
            dock.Children.Add(top);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            scroll.Content = listHost;
            dock.Children.Add(scroll);

            populate();
            return dock;
        }

        private UIElement MakeGreenCircleActionRow(string iconName, string title, Action onClick)
        {
            var row = new Border
            {
                Height = 64,
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(10, 1, 10, 1),
                Padding = new Thickness(12, 0, 12, 0),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand
            };
            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var badge = new Border
            {
                Width = 48,
                Height = 48,
                CornerRadius = new CornerRadius(24),
                Background = _pal.Accent,
                Margin = new Thickness(0, 0, 14, 0)
            };
            badge.Child = Icons.Svg(iconName, 22, Brushes.White);
            sp.Children.Add(badge);
            sp.Children.Add(new TextBlock
            {
                Text = title,
                Foreground = _pal.Text,
                FontSize = 15,
                FontWeight = FontWeights.Medium,
                VerticalAlignment = VerticalAlignment.Center
            });
            row.Child = sp;
            row.MouseEnter += (s, e) => row.Background = _pal.CardHover;
            row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
            row.MouseLeftButtonUp += (s, e) => { if (onClick != null) onClick(); };
            return row;
        }

        private UIElement MakeContactPickerRow(ContactRecord c, string title, string subtitle, string avB64)
        {
            bool online = !c.IsSelf && _node.IsPeerConnected(c.Id);
            var row = new Border
            {
                Height = 70,
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(10, 1, 10, 1),
                Padding = new Thickness(12, 0, 12, 0),
                Background = Brushes.Transparent,
                Cursor = Cursors.Hand
            };
            var dp = new DockPanel();
            var av = new Border
            {
                Child = UiKit.MakeAvatar(_pal, c.Id, c.Name, 49, c.IsSelf, online, _pal.Side, avB64),
                Margin = new Thickness(0, 0, 14, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            DockPanel.SetDock(av, Dock.Left);
            dp.Children.Add(av);

            var st = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            st.Children.Add(new TextBlock { Text = title, Foreground = _pal.Text, FontSize = 15, FontWeight = FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
            st.Children.Add(new TextBlock { Text = subtitle, Foreground = online ? (Brush)_pal.Ok : _pal.Muted, FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 2, 0, 0) });
            dp.Children.Add(st);

            row.Child = dp;
            row.MouseEnter += (s, e) => row.Background = _pal.CardHover;
            row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
            string pid = c.Id;
            ContactRecord localC = c;
            row.MouseLeftButtonUp += (s, e) =>
            {
                _sidebarMode = "chats";
                SelectContact(pid);
            };
            row.MouseRightButtonUp += (s, e) =>
            {
                e.Handled = true;
                var pt = e.GetPosition(_popoverCanvas);
                ShowChatRowContextMenu(localC, pt.X, pt.Y);
            };
            return row;
        }

        /* ==================== SIDEBAR VIEW 3: CALLS, ARCHIVED & STARRED (wa_10_calls.png) ==================== */

        private FrameworkElement BuildSidebarCallsView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = new DockPanel { Height = 60, Margin = new Thickness(18, 0, 20, 0) };
            hdr.Children.Add(new TextBlock { Text = L10n.T("تماس‌ها", "Calls"), FontSize = 21, FontWeight = FontWeights.Bold, Foreground = _pal.Text, VerticalAlignment = VerticalAlignment.Center });
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(0, 0, 0, 16) };
            sp.Children.Add(new TextBlock { Text = L10n.T("علاقه‌مندی‌ها", "Favorites"), Foreground = _pal.Text, FontSize = 14.5, FontWeight = FontWeights.Bold, Margin = new Thickness(20, 6, 20, 6) });
            sp.Children.Add(MakeGreenCircleActionRow("personAdd", L10n.T("افزودن مخاطب برای تماس", "Add Contact to Call"), () => OpenConnectHub("qr")));
            sp.Children.Add(new TextBlock { Text = L10n.T("مخاطبین آمادهٔ تماس صوتی", "Contacts Ready for Voice Call"), Foreground = _pal.Text, FontSize = 14.5, FontWeight = FontWeights.Bold, Margin = new Thickness(20, 14, 20, 6) });

            int cnt = 0;
            for (int i = 0; i < _store.Contacts.Count; i++)
            {
                ContactRecord c = _store.Contacts[i];
                if (c.IsSelf) continue;
                cnt++;
                bool online = _node.IsPeerConnected(c.Id);
                var row = new Border
                {
                    Height = 68,
                    CornerRadius = new CornerRadius(12),
                    Margin = new Thickness(10, 1, 10, 1),
                    Padding = new Thickness(12, 0, 12, 0),
                    Background = Brushes.Transparent,
                    Cursor = Cursors.Hand
                };
                var dp = new DockPanel();
                ContactRecord localC = c;
                var callBtn = UiKit.MakeCircleIconButton(_pal, "phone", L10n.T("شروع تماس صوتی", "Start Voice Call"), 38, 18, false, (s, e) =>
                {
                    SelectContact(localC.Id);
                    StartOutgoingCall();
                }, _pal.Accent);
                DockPanel.SetDock(callBtn, Dock.Right);
                dp.Children.Add(callBtn);

                var av = new Border { Child = UiKit.MakeAvatar(_pal, c.Id, c.Name, 46, false, online, _pal.Side, c.AvatarB64), Margin = new Thickness(0, 0, 13, 0), VerticalAlignment = VerticalAlignment.Center };
                DockPanel.SetDock(av, Dock.Left);
                dp.Children.Add(av);

                var st = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                st.Children.Add(new TextBlock { Text = c.Name, Foreground = _pal.Text, FontSize = 15, FontWeight = FontWeights.SemiBold });
                st.Children.Add(new TextBlock { Text = online ? L10n.T("آنلاین — تماس مستقیم", "Online — Direct call") : L10n.T("تماس صوتی امن", "Secure voice call"), Foreground = online ? (Brush)_pal.Ok : _pal.Muted, FontSize = 12.5 });
                dp.Children.Add(st);
                row.Child = dp;
                row.MouseEnter += (s, e) => row.Background = _pal.CardHover;
                row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
                row.MouseLeftButtonUp += (s, e) => SelectContact(localC.Id);
                sp.Children.Add(row);
            }
            if (cnt == 0)
                sp.Children.Add(new TextBlock { Text = L10n.T("هنوز مخاطبی برای تماس اضافه نشده است.", "No contacts added for calling yet."), Foreground = _pal.Muted, FontSize = 13.5, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 28, 0, 0) });

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarArchivedView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("گفتگوهای بایگانی‌شده", "Archived Chats"), () => SwitchSidebarMode("chats", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel();
            int cnt = 0;
            for (int i = 0; i < _store.Contacts.Count; i++)
            {
                var c = _store.Contacts[i];
                if (!c.Archived || c.IsSelf) continue;
                cnt++;
                sp.Children.Add(BuildWdsChatRow(c));
            }
            if (cnt == 0)
                sp.Children.Add(new TextBlock { Text = L10n.T("گفتگوی بایگانی‌شده‌ای وجود ندارد.", "No archived chats."), Foreground = _pal.Muted, FontSize = 13.5, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 48, 0, 0) });

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarStarredView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("پیام‌های ستاره‌دار", "Starred Messages"), () => SwitchSidebarMode("chats", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(14, 8, 14, 16) };
            int cnt = 0;
            for (int i = _store.Messages.Count - 1; i >= 0; i--)
            {
                var m = _store.Messages[i];
                if (!m.Starred || m.Deleted) continue;
                cnt++;
                var c = _store.FindContact(m.PeerId);
                string cname = c != null ? c.Name : L10n.T("گفتگو", "Chat");
                var card = new Border
                {
                    Background = _pal.Card,
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(14, 10, 14, 10),
                    Margin = new Thickness(0, 0, 0, 8),
                    Cursor = Cursors.Hand
                };
                var csp = new StackPanel();
                csp.Children.Add(new TextBlock { Text = cname, Foreground = _pal.Accent, FontSize = 12.5, FontWeight = FontWeights.Bold });
                string preview = !string.IsNullOrEmpty(m.Body) ? m.Body : (m.Kind == "image" ? L10n.T("📷 تصویر", "📷 Photo") : m.Kind == "voice" ? L10n.T("🎤 پیام صوتی", "🎤 Voice message") : m.FileName ?? "");
                csp.Children.Add(new TextBlock { Text = preview, Foreground = _pal.Text, FontSize = 13.5, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) });
                card.Child = csp;
                string pid = m.PeerId;
                card.MouseLeftButtonUp += (s, e) => { _sidebarMode = "chats"; SelectContact(pid); };
                sp.Children.Add(card);
            }
            if (cnt == 0)
                sp.Children.Add(new TextBlock { Text = L10n.T("هیچ پیام ستاره‌داری وجود ندارد.", "No starred messages."), Foreground = _pal.Muted, FontSize = 13.5, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 48, 0, 0) });

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        /* ==================== SIDEBAR VIEW 4: UNIFIED "YOU / SETTINGS" HUB & PROFILE (wa_08_settings.png & wa_09_profile.png) ==================== */

        private FrameworkElement BuildSidebarSettingsHubView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = new DockPanel { Height = 64, Margin = new Thickness(20, 0, 20, 0) };
            hdr.Children.Add(new TextBlock
            {
                Text = _store.Me != null ? _store.Me.DisplayName : L10n.T("تنظیمات", "Settings"),
                FontSize = 21,
                FontWeight = FontWeights.SemiBold,
                Foreground = _pal.Text,
                VerticalAlignment = VerticalAlignment.Center
            });
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(0, 0, 0, 20) };

            // Green-outlined Search Pill (wa_08_settings.png!)
            var searchPill = new Border
            {
                Height = 40,
                CornerRadius = new CornerRadius(20),
                Background = _pal.Elevated,
                BorderBrush = _pal.Accent,
                BorderThickness = new Thickness(1.4),
                Margin = new Thickness(16, 0, 16, 16),
                Padding = new Thickness(14, 0, 14, 0)
            };
            var sDock = new DockPanel();
            var sIco = new Border { Child = Icons.Svg("search", 16, _pal.Muted), Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(sIco, Dock.Left);
            sDock.Children.Add(sIco);
            var sGrid = new Grid { VerticalAlignment = VerticalAlignment.Center };
            var sPh = new TextBlock
            {
                Text = L10n.T("جستجو", "Search"),
                Foreground = _pal.Muted,
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center,
                IsHitTestVisible = false,
                Visibility = string.IsNullOrEmpty(_settingsSearch) ? Visibility.Visible : Visibility.Collapsed
            };
            var sBox = new TextBox
            {
                Text = _settingsSearch,
                Background = Brushes.Transparent,
                Foreground = _pal.Text,
                CaretBrush = _pal.Accent,
                BorderThickness = new Thickness(0),
                FontSize = 13.5,
                VerticalAlignment = VerticalAlignment.Center
            };
            var rowsHost = new StackPanel();
            Action populateRows = () =>
            {
                rowsHost.Children.Clear();
                string q = (_settingsSearch ?? "").ToLowerInvariant();
                bool netOk = _node.Relay.ConnectedCount > 0 || _node.IsBridgeConnected;
                Action<string, string, string, Action> addRow = (ic, title, sub, act) =>
                {
                    if (q.Length > 0 && !title.ToLowerInvariant().Contains(q) && !sub.ToLowerInvariant().Contains(q)) return;
                    var r = new Border
                    {
                        Height = 68,
                        CornerRadius = new CornerRadius(12),
                        Margin = new Thickness(10, 1, 10, 1),
                        Padding = new Thickness(14, 0, 14, 0),
                        Background = Brushes.Transparent,
                        Cursor = Cursors.Hand
                    };
                    var rdp = new DockPanel();
                    var ico = new Border { Child = Icons.Svg(ic, 21, _pal.Muted), Margin = new Thickness(0, 0, 18, 0), VerticalAlignment = VerticalAlignment.Center };
                    DockPanel.SetDock(ico, Dock.Left);
                    rdp.Children.Add(ico);
                    var st = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                    st.Children.Add(new TextBlock { Text = title, Foreground = _pal.Text, FontSize = 15, FontWeight = FontWeights.Medium });
                    st.Children.Add(new TextBlock { Text = sub, Foreground = _pal.Muted, FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(0, 2, 0, 0) });
                    rdp.Children.Add(st);
                    r.Child = rdp;
                    r.MouseEnter += (s2, e2) => r.Background = _pal.CardHover;
                    r.MouseLeave += (s2, e2) => r.Background = Brushes.Transparent;
                    r.MouseLeftButtonUp += (s2, e2) => act();
                    rowsHost.Children.Add(r);
                };

                addRow("person", L10n.T("پروفایل", "Profile"), L10n.T("نام، تصویر پروفایل، وضعیت و شناسهٔ دعوت", "Name, profile photo, status, and invite ID"), () => SwitchSidebarMode("settings_profile", true));
                addRow("key", L10n.T("حساب و اتصال", "Account & Connection"), netOk ? L10n.T("متصل — گرهٔ شخصی و مسیرهای ارتباطی", "Connected — personal bridge and routes") : L10n.T("تنظیمات اتصال مستقیم و گرهٔ شخصی", "Direct connection and personal bridge settings"), () => SwitchSidebarMode("settings_network", true));
                addRow("lock", L10n.T("حریم خصوصی", "Privacy"), L10n.T("قفل برنامه با رمز عبور و امنیت گفتگوها", "Passcode lock and chat privacy"), () => SwitchSidebarMode("settings_privacy", true));
                addRow("chatOutline", L10n.T("گفتگوها و زبان", "Chats & Language"), L10n.T("پوستهٔ " + L10n.ThemeTitle(_pal.Id) + "، زبان برنامه و چیدمان پیام‌ها", L10n.ThemeTitle(_pal.Id) + " theme, language, and message layout"), () => SwitchSidebarMode("settings_chats", true));
                addRow("starOutline", L10n.T("پیام‌های ستاره‌دار", "Starred Messages"), L10n.T("مشاهدهٔ پیام‌های نشان‌شده در گفتگوها", "View starred messages across chats"), () => SwitchSidebarMode("starred", true));
                addRow("info", L10n.T("دربارهٔ برنامه", "About App"), L10n.T("معرفی کوتاه، مخزن گیت‌هاب و حمایت", "Overview, GitHub repository, and support"), () => SwitchSidebarMode("settings_about", true));
            };
            sBox.TextChanged += (s, e) =>
            {
                _settingsSearch = sBox.Text.Trim();
                sPh.Visibility = string.IsNullOrEmpty(sBox.Text) ? Visibility.Visible : Visibility.Collapsed;
                populateRows();
            };
            sGrid.Children.Add(sPh);
            sGrid.Children.Add(sBox);
            sDock.Children.Add(sGrid);
            searchPill.Child = sDock;
            sp.Children.Add(searchPill);

            // Centered 120px Hero Avatar + Floating Thought Bubble Pill above it (wa_08_settings.png!)
            var hero = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 18) };
            var thoughtPill = new Border
            {
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(20),
                Padding = new Thickness(16, 7, 16, 7),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 0, 0, 6),
                Cursor = Cursors.Hand,
                Effect = UiKit.SoftShadow(10, _pal.IsDark ? 0.35 : 0.08)
            };
            thoughtPill.Child = new TextBlock
            {
                Text = string.IsNullOrWhiteSpace(_store.Prefs.Bio) ? L10n.T("یادداشت یا وضعیت کوتاه...", "Short status or bio...") : _store.Prefs.Bio,
                Foreground = _pal.Muted,
                FontSize = 12.5,
                MaxWidth = 210,
                TextTrimming = TextTrimming.CharacterEllipsis
            };
            thoughtPill.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("settings_profile", true);
            hero.Children.Add(thoughtPill);

            string myId = _store.Me != null ? Pc3Engine.ToHex(_store.Me.PubKey) : "";
            var avWrap = new Border { Cursor = Cursors.Hand, HorizontalAlignment = HorizontalAlignment.Center };
            avWrap.Child = UiKit.MakeAvatar(_pal, myId, _store.Me != null ? _store.Me.DisplayName : L10n.T("من", "Me"), 118, false, false, _pal.Side, _store.Prefs.AvatarB64);
            UiKit.AttachPressBounce(avWrap, 0.94);
            avWrap.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("settings_profile", true);
            hero.Children.Add(avWrap);
            sp.Children.Add(hero);

            populateRows();
            sp.Children.Add(rowsHost);
            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarEditProfileView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("ویرایش پروفایل", "Edit Profile"), () => SwitchSidebarMode("settings_hub", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(24, 16, 24, 24) };

            string myId = _store.Me != null ? Pc3Engine.ToHex(_store.Me.PubKey) : "";
            var avHost = new Grid { Width = 122, Height = 122, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 4, 0, 14), Cursor = Cursors.Hand };
            Action renderAv = () =>
            {
                avHost.Children.Clear();
                avHost.Children.Add(UiKit.MakeAvatar(_pal, myId, _store.Me != null ? _store.Me.DisplayName : L10n.T("من", "Me"), 120, false, false, _pal.Side, _store.Prefs.AvatarB64));
                var camBadge = new Border
                {
                    Width = 36,
                    Height = 36,
                    CornerRadius = new CornerRadius(18),
                    Background = _pal.Accent,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Effect = UiKit.SoftShadow(8, 0.25)
                };
                camBadge.Child = Icons.Svg("camera", 17, Brushes.White);
                avHost.Children.Add(camBadge);
            };
            renderAv();
            Action pickPhoto = () =>
            {
                var ofd = new OpenFileDialog { Title = L10n.T("انتخاب تصویر پروفایل", "Select Profile Photo"), Filter = "Images|*.jpg;*.jpeg;*.png;*.webp" };
                if (ofd.ShowDialog(this) == true)
                {
                    try
                    {
                        byte[] raw = File.ReadAllBytes(ofd.FileName);
                        byte[] small = PeerNode.CompressImageBytes(raw, 160, 9000);
                        _store.UpdateProfile(_store.Me != null ? _store.Me.DisplayName : "", null, Convert.ToBase64String(small));
                        _node.BroadcastProfileUpdate();
                        renderAv();
                        RebuildRail();
                    }
                    catch { }
                }
            };
            avHost.MouseLeftButtonUp += (s, e) => pickPhoto();
            sp.Children.Add(avHost);

            var changePhotoBtn = UiKit.MakePillButton(_pal, L10n.T("تغییر تصویر پروفایل", "Change Profile Photo"), "camera", false, (s, e) => pickPhoto(), 18);
            changePhotoBtn.HorizontalAlignment = HorizontalAlignment.Center;
            changePhotoBtn.Margin = new Thickness(0, 0, 0, 20);
            sp.Children.Add(changePhotoBtn);

            // About Section
            sp.Children.Add(new TextBlock { Text = L10n.T("درباره", "About"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 8) });
            TextBox bioBox;
            var bioWrap = UiKit.MakeModernInput(_pal, L10n.T("وضعیت یا یادداشت کوتاه...", "Add a short status..."), false, out bioBox, 16);
            bioBox.Text = _store.Prefs.Bio ?? "";
            sp.Children.Add(bioWrap);

            // Name Section
            sp.Children.Add(new TextBlock { Text = L10n.T("نام نمایشی", "Display Name"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 20, 0, 8) });
            TextBox nameBox;
            var nameWrap = UiKit.MakeModernInput(_pal, L10n.T("نام نمایشی شما", "Your display name"), false, out nameBox, 16);
            nameBox.Text = _store.Me != null ? (_store.Me.DisplayName ?? "") : "";
            sp.Children.Add(nameWrap);

            var savedNote = new TextBlock { Foreground = _pal.Ok, FontSize = 12, Margin = new Thickness(0, 8, 0, 0) };
            var saveBtn = UiKit.MakePillButton(_pal, L10n.T("ذخیرهٔ تغییرات", "Save Changes"), "check", true, (s, e) =>
            {
                _store.UpdateProfile(nameBox.Text.Trim(), bioBox.Text.Trim(), null);
                _node.BroadcastProfileUpdate();
                RebuildRail();
                savedNote.Text = L10n.T("تغییرات پروفایل با موفقیت ذخیره شد ✓", "Profile changes saved ✓");
            }, 20);
            saveBtn.Margin = new Thickness(0, 14, 0, 0);
            sp.Children.Add(saveBtn);
            sp.Children.Add(savedNote);

            // Direct Invite ID Section (matching Phone + Copy row in wa_09_profile.png!)
            sp.Children.Add(new TextBlock { Text = L10n.T("شناسهٔ دعوت مستقیم", "Direct Invite ID"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 24, 0, 8) });
            string myInvite = _node.CreateInviteLink(false, false);
            var idRow = new DockPanel();
            var copyBtn = UiKit.MakeCircleIconButton(_pal, "copy", L10n.T("کپی شناسه", "Copy ID"), 36, 17, false, (s, e) =>
            {
                try { Clipboard.SetText(myInvite); savedNote.Text = L10n.T("شناسهٔ دعوت کپی شد ✓", "Invite ID copied ✓"); } catch { }
            });
            var qrBtn = UiKit.MakeCircleIconButton(_pal, "qr", L10n.T("نمایش کد QR", "Show QR Code"), 36, 18, false, (s, e) => OpenConnectHub("qr"), _pal.Accent);
            DockPanel.SetDock(copyBtn, Dock.Right);
            DockPanel.SetDock(qrBtn, Dock.Right);
            idRow.Children.Add(copyBtn);
            idRow.Children.Add(qrBtn);
            idRow.Children.Add(new TextBlock
            {
                Text = myInvite,
                Foreground = _pal.Text,
                FontSize = 13,
                FlowDirection = FlowDirection.LeftToRight,
                VerticalAlignment = VerticalAlignment.Center,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
            sp.Children.Add(idRow);

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarChatsSettingsView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("گفتگوها و زبان", "Chats & Language"), () => SwitchSidebarMode("settings_hub", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(20, 16, 20, 24) };

            // Language Selector (Persian RTL / English LTR)
            sp.Children.Add(new TextBlock { Text = L10n.T("زبان برنامه", "App Language"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
            var langGrid = new Grid { Margin = new Thickness(0, 0, 0, 20) };
            langGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            langGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            string[][] langs = new string[][] { new[] { "fa", "فارسی" }, new[] { "en", "English" } };
            for (int li = 0; li < langs.Length; li++)
            {
                string lcode = langs[li][0], llbl = langs[li][1];
                bool lsel = (_store.Prefs.Language == "en" ? "en" : "fa") == lcode;
                var lbox = new Border
                {
                    Background = lsel ? (Brush)_pal.AccentSoft : _pal.Card,
                    BorderBrush = lsel ? (Brush)_pal.Accent : _pal.Border,
                    BorderThickness = new Thickness(lsel ? 2 : 1),
                    CornerRadius = new CornerRadius(14),
                    Padding = new Thickness(12),
                    Margin = new Thickness(li == 0 ? 0 : 5, 0, li == 0 ? 5 : 0, 0),
                    Cursor = Cursors.Hand
                };
                lbox.Child = new TextBlock
                {
                    Text = llbl,
                    Foreground = lsel ? (Brush)_pal.AccentEmph : _pal.Text,
                    FontSize = 14,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center
                };
                UiKit.AttachPressBounce(lbox, 0.95);
                lbox.MouseLeftButtonUp += (s, e) =>
                {
                    _store.Prefs.Language = lcode;
                    _store.Save();
                    RebuildTheme();
                };
                Grid.SetColumn(lbox, li);
                langGrid.Children.Add(lbox);
            }
            sp.Children.Add(langGrid);

            sp.Children.Add(new TextBlock { Text = L10n.T("انتخاب پوستهٔ گفتگو", "Chat Theme"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 12) });
            var themeGrid = new Grid { Margin = new Thickness(0, 0, 0, 20) };
            themeGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            themeGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            string[] ids = ThemeManager.AllThemeIds;
            int rows = (ids.Length + 1) / 2;
            for (int r = 0; r < rows; r++) themeGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            for (int i = 0; i < ids.Length; i++)
            {
                string tid = ids[i];
                ThemePalette tp = ThemeManager.Get(tid, _store.Prefs.AccentHex);
                bool sel = (_store.Prefs.Theme == tid) || (_store.Prefs.Theme != "auto" && _pal.Id == tp.Id && tid != "auto");
                int row = i / 2;
                int col = i % 2;

                var box = new Border
                {
                    Background = tp.Bg,
                    BorderBrush = sel ? (Brush)_pal.Accent : _pal.Border,
                    BorderThickness = new Thickness(sel ? 2.2 : 1),
                    CornerRadius = new CornerRadius(16),
                    Padding = new Thickness(11),
                    Margin = new Thickness(col == 0 ? 0 : 5, 0, col == 0 ? 5 : 0, 10),
                    Cursor = Cursors.Hand
                };
                var bSp = new StackPanel();
                // Mini bubble preview
                bSp.Children.Add(new Border
                {
                    Height = 12,
                    Width = 72,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Background = tp.BubbleOut,
                    CornerRadius = new CornerRadius(6),
                    Margin = new Thickness(0, 0, 0, 5)
                });
                bSp.Children.Add(new Border
                {
                    Height = 12,
                    Width = 58,
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Background = tp.BubbleIn,
                    CornerRadius = new CornerRadius(6),
                    Margin = new Thickness(0, 0, 0, 10)
                });
                var lblRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                lblRow.Children.Add(new Border
                {
                    Width = 10,
                    Height = 10,
                    CornerRadius = new CornerRadius(5),
                    Background = tp.Accent,
                    Margin = new Thickness(0, 0, 6, 0),
                    VerticalAlignment = VerticalAlignment.Center
                });
                lblRow.Children.Add(new TextBlock
                {
                    Text = L10n.ThemeTitle(tid),
                    Foreground = tp.Text,
                    FontSize = 12.5,
                    FontWeight = FontWeights.Bold,
                    VerticalAlignment = VerticalAlignment.Center
                });
                bSp.Children.Add(lblRow);
                box.Child = bSp;
                UiKit.AttachPressBounce(box, 0.95);
                box.MouseLeftButtonUp += (s, e) =>
                {
                    _store.Prefs.Theme = tid;
                    _store.Save();
                    RebuildTheme();
                };
                Grid.SetRow(box, row);
                Grid.SetColumn(box, col);
                themeGrid.Children.Add(box);
            }
            sp.Children.Add(themeGrid);

            // Editorial Accent Color Picker (wired directly to ThemeManager.Get!)
            sp.Children.Add(new TextBlock { Text = L10n.T("رنگ تأکیدی", "Accent Color"), Foreground = _pal.Muted, FontSize = 13, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 10) });
            var accRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 20) };
            string curAcc = string.IsNullOrWhiteSpace(_store.Prefs.AccentHex) ? "#1F4D3A" : _store.Prefs.AccentHex.Trim().ToUpperInvariant();
            for (int ai = 0; ai < ThemeManager.AccentHexes.Length; ai++)
            {
                string aHex = ThemeManager.AccentHexes[ai];
                bool aSel = curAcc == aHex.ToUpperInvariant();
                var outerRing = new Border
                {
                    Width = 38,
                    Height = 38,
                    CornerRadius = new CornerRadius(19),
                    BorderBrush = aSel ? (Brush)_pal.Text : Brushes.Transparent,
                    BorderThickness = new Thickness(2),
                    Padding = new Thickness(2.5),
                    Margin = new Thickness(0, 0, 10, 0),
                    Cursor = Cursors.Hand
                };
                outerRing.Child = new Border
                {
                    CornerRadius = new CornerRadius(15),
                    Background = ThemeManager.Brush(aHex)
                };
                UiKit.AttachPressBounce(outerRing, 0.90);
                outerRing.MouseLeftButtonUp += (s, e) =>
                {
                    _store.Prefs.AccentHex = aHex;
                    _store.Save();
                    RebuildTheme();
                };
                accRow.Children.Add(outerRing);
            }
            sp.Children.Add(accRow);

            sp.Children.Add(UiKit.MakeToggleRow(_pal, L10n.T("ارسال پیام با کلید Enter", "Press Enter to send"), L10n.T("در حالت غیرفعال با Ctrl+Enter ارسال می‌شود", "When disabled, press Ctrl+Enter to send"), _store.Prefs.EnterToSend, v =>
            {
                _store.Prefs.EnterToSend = v;
                _store.Save();
            }));
            sp.Children.Add(UiKit.MakeToggleRow(_pal, L10n.T("چیدمان فشردهٔ پیام‌ها", "Compact message layout"), L10n.T("فاصلهٔ کمتر میان حباب‌های گفتگو", "Reduce spacing between message bubbles"), _store.Prefs.CompactMode, v =>
            {
                _store.Prefs.CompactMode = v;
                _store.Save();
                RenderMessages();
            }));

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarPrivacySettingsView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("حریم خصوصی", "Privacy"), () => SwitchSidebarMode("settings_hub", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(20, 16, 20, 24) };

            sp.Children.Add(new TextBlock { Text = L10n.T("قفل برنامه (Alt+L)", "App Lock (Alt+L)"), Foreground = _pal.Text, FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 4) });
            sp.Children.Add(new TextBlock { Text = L10n.T("در صورت خالی بودن رمز، برنامه بدون قفل باز می‌شود.", "Leave empty to open without a lock."), Foreground = _pal.Muted, FontSize = 12.5, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12) });

            TextBox pinBox;
            var pinWrap = UiKit.MakeModernInput(_pal, _store.HasLockPin ? L10n.T("رمز جدید (خالی = حذف قفل)", "New passcode (empty = remove lock)") : L10n.T("رمز عبور ورود", "Passcode"), false, out pinBox, 16);
            pinBox.FlowDirection = FlowDirection.LeftToRight;
            sp.Children.Add(pinWrap);

            var note = new TextBlock { Foreground = _pal.Ok, FontSize = 12, Margin = new Thickness(0, 8, 0, 0) };
            var saveBtn = UiKit.MakePillButton(_pal, L10n.T("ذخیرهٔ رمز قفل", "Save Passcode"), "lock", true, (s, e) =>
            {
                _store.SetPin(pinBox.Text.Trim());
                pinBox.Text = "";
                note.Text = L10n.T("تنظیمات قفل ذخیره شد ✓", "Lock settings saved ✓");
            }, 20);
            saveBtn.Margin = new Thickness(0, 12, 0, 0);
            sp.Children.Add(saveBtn);
            sp.Children.Add(note);

            // Item 23: Emergency Wipe PIN (Duress Code) — plausible deniability storage
            sp.Children.Add(new Border { Height = 1, Background = _pal.Border, Margin = new Thickness(0, 18, 0, 14) });
            sp.Children.Add(new TextBlock { Text = L10n.T("رمز نابودی اضطراری", "Emergency Wipe Passcode"), Foreground = _pal.Danger, FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 4) });
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T("⚠️ هشدار برگشت‌ناپذیر: اگر در صفحه قفل به‌جای رمز اصلی این رمز را وارد کنید، کل گاوصندوق، کلیدها، مخاطبین، پیام‌ها و رسانه‌ها فوراً و بدون پیام تأیید برای همیشه پاک می‌شوند و برنامه مانند نصب تازه باز می‌شود.", "⚠️ Irreversible Warning: Entering this code on the lock screen immediately and permanently erases the vault, keys, contacts, messages, and media with no confirmation, resetting Sotto to a fresh install."),
                Foreground = _pal.Muted, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10)
            });

            TextBox curPinBox, wipePinBox;
            var curPinWrap = UiKit.MakeModernInput(_pal, L10n.T("رمز ورود اصلی فعلی (برای احراز هویت)", "Current normal passcode (required)"), false, out curPinBox, 16);
            curPinBox.FlowDirection = FlowDirection.LeftToRight;
            sp.Children.Add(curPinWrap);

            var wipePinWrap = UiKit.MakeModernInput(_pal, L10n.T("رمز نابودی جدید (حداقل ۴ کاراکتر، متفاوت از رمز اصلی)", "New wipe passcode (min 4 chars, must differ)"), false, out wipePinBox, 16);
            wipePinWrap.Margin = new Thickness(0, 8, 0, 0);
            wipePinBox.FlowDirection = FlowDirection.LeftToRight;
            sp.Children.Add(wipePinWrap);

            var wipeNote = new TextBlock { Foreground = _pal.Muted, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 0) };
            var wipeBtnRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 10, 0, 0) };
            var setWipeBtn = UiKit.MakePillButton(_pal, L10n.T("تنظیم / تغییر رمز نابودی", "Set / Change Wipe Code"), "shield", true, (s, e) =>
            {
                var confirm = MessageBox.Show(this, L10n.T("آیا مطمئن هستید؟ وارد کردن رمز نابودی در صفحه قفل تمام داده‌های شما را بدون بازگشت و بدون پیام تأیید پاک می‌کند.", "Are you sure? Entering the wipe code on the lock screen permanently destroys all data with no recovery."), "Sotto", MessageBoxButton.YesNo, MessageBoxImage.Warning);
                if (confirm != MessageBoxResult.Yes) return;
                string errW;
                if (_store.SetWipePin(curPinBox.Text, wipePinBox.Text, out errW))
                {
                    curPinBox.Text = ""; wipePinBox.Text = "";
                    wipeNote.Foreground = _pal.Ok;
                    wipeNote.Text = L10n.T("رمز نابودی با موفقیت ثبت شد ✓", "Emergency wipe passcode saved ✓");
                }
                else
                {
                    wipeNote.Foreground = _pal.Danger;
                    wipeNote.Text = errW;
                }
            }, 16);
            var delWipeBtn = UiKit.MakePillButton(_pal, L10n.T("حذف رمز نابودی", "Remove Wipe Code"), "trash", false, (s, e) =>
            {
                string errW;
                if (_store.ClearWipePin(curPinBox.Text, out errW))
                {
                    curPinBox.Text = ""; wipePinBox.Text = "";
                    wipeNote.Foreground = _pal.Ok;
                    wipeNote.Text = L10n.T("رمز نابودی غیرفعال و پاک‌سازی شد ✓", "Emergency wipe passcode removed ✓");
                }
                else
                {
                    wipeNote.Foreground = _pal.Danger;
                    wipeNote.Text = errW;
                }
            }, 16);
            delWipeBtn.Margin = new Thickness(8, 0, 0, 0);
            wipeBtnRow.Children.Add(setWipeBtn);
            wipeBtnRow.Children.Add(delWipeBtn);
            sp.Children.Add(wipeBtnRow);
            sp.Children.Add(wipeNote);

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarNetworkSettingsView()
        {
            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("حساب و اتصال", "Account & Connection"), () => SwitchSidebarMode("settings_hub", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(20, 16, 20, 24) };

            bool connected = _node.Relay.ConnectedCount > 0 || _node.IsBridgeConnected;
            var statusCard = new Border
            {
                Background = _pal.Card,
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(14),
                Margin = new Thickness(0, 0, 0, 16)
            };
            var sRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            sRow.Children.Add(new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(5), Background = connected ? (Brush)_pal.Ok : _pal.Muted, Margin = new Thickness(0, 0, 10, 0) });
            sRow.Children.Add(new TextBlock
            {
                Text = connected ? L10n.T("متصل و آمادهٔ تبادل پیام", "Connected and ready") : L10n.T("در حال برقراری اتصال...", "Connecting..."),
                Foreground = _pal.Text,
                FontSize = 13.5,
                FontWeight = FontWeights.SemiBold
            });
            statusCard.Child = sRow;
            sp.Children.Add(statusCard);

            sp.Children.Add(UiKit.MakeToggleRow(_pal, L10n.T("اتصال خودکار اینترنتی", "Auto Internet Relay"), L10n.T("ارتباط پایدار حتی در شبکه‌های محدود", "Stable connection even on restricted networks"), _store.Prefs.BlindRelaysEnabled, v =>
            {
                _store.Prefs.BlindRelaysEnabled = v;
                _store.Save();
                _node.ApplyNetworkPrefs();
            }));
            sp.Children.Add(UiKit.MakeToggleRow(_pal, L10n.T("جستجوی خودکار مخاطبین", "Auto Peer Discovery"), L10n.T("یافتن خودکار مسیر مستقیم به مخاطبین", "Automatically discover direct paths to contacts"), _store.Prefs.DhtEnabled, v =>
            {
                _store.Prefs.DhtEnabled = v;
                _store.Save();
                _node.ApplyNetworkPrefs();
            }));
            sp.Children.Add(UiKit.MakeToggleRow(_pal, L10n.T("نگهداری پیام‌ها برای دستگاه‌های خودم", "Keep Messages for My Devices"), L10n.T("نگهداری بسته‌ها هنگام آفلاین بودن گوشی", "Hold messages while your phone is offline"), _store.Prefs.HomeNodeMode, v =>
            {
                _store.Prefs.HomeNodeMode = v;
                _store.Save();
            }));

            sp.Children.Add(new TextBlock { Text = L10n.T("گرهٔ شخصی (اختیاری):", "Personal Node (optional):"), Foreground = _pal.Text, FontSize = 14, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 16, 0, 6) });
            TextBox bridgeBox;
            var bWrap = UiKit.MakeModernInput(_pal, "IP:Port", false, out bridgeBox, 16);
            bridgeBox.FlowDirection = FlowDirection.LeftToRight;
            bridgeBox.Text = _store.Prefs.BridgeHost ?? "";
            sp.Children.Add(bWrap);

            sp.Children.Add(new TextBlock { Text = L10n.T("کلید دسترسی (اختیاری):", "Access Key (optional):"), Foreground = _pal.Muted, FontSize = 12, Margin = new Thickness(0, 10, 0, 4) });
            TextBox secBox;
            var sWrap = UiKit.MakeModernInput(_pal, L10n.T("خالی = بدون کلید", "Empty = no key"), false, out secBox, 16);
            secBox.FlowDirection = FlowDirection.LeftToRight;
            secBox.Text = _store.Prefs.BridgeSecret ?? "";
            sp.Children.Add(sWrap);

            var note = new TextBlock { Foreground = _pal.Ok, FontSize = 12, Margin = new Thickness(0, 8, 0, 0) };
            var saveBtn = UiKit.MakePillButton(_pal, L10n.T("ذخیرهٔ تنظیمات اتصال", "Save Connection Settings"), "check", true, (s, e) =>
            {
                _store.Prefs.BridgeHost = bridgeBox.Text.Trim();
                _store.Prefs.BridgeSecret = secBox.Text.Trim();
                _store.Save();
                _node.ApplyNetworkPrefs();
                note.Text = L10n.T("تنظیمات اتصال ذخیره شد ✓", "Connection settings saved ✓");
            }, 20);
            saveBtn.Margin = new Thickness(0, 12, 0, 0);
            sp.Children.Add(saveBtn);
            sp.Children.Add(note);

            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private FrameworkElement BuildSidebarAboutView()
        {
            const string repoUrl = "https://github.com/ParshanRa/Sotto-Messenger";
            const string tonAddr = "UQCRbvpLHdzU-xRklhdr8LOozGod1-9svUFxP2TRK5rElRJN";

            var dock = new DockPanel { Background = _pal.Side };
            var hdr = BuildSidebarSubHeader(L10n.T("دربارهٔ برنامه", "About App"), () => SwitchSidebarMode("settings_hub", true));
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(_pal);
            var sp = new StackPanel { Margin = new Thickness(20, 14, 20, 24) };

            var logoWrap = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 16) };
            logoWrap.Children.Add(Icons.SottoMark(76, _pal.IsDark));
            logoWrap.Children.Add(new TextBlock
            {
                Text = L10n.T("سوتو", "Sotto Messenger"),
                Foreground = _pal.Text,
                FontSize = 20,
                FontWeight = FontWeights.Bold,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 12, 0, 2)
            });
            logoWrap.Children.Add(new TextBlock
            {
                Text = L10n.T("نسخهٔ 1.0.0", "Version 1.0.0"),
                Foreground = _pal.Muted,
                FontSize = 12,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            sp.Children.Add(logoWrap);

            sp.Children.Add(new TextBlock
            {
                Text = L10n.T(
                    "پیام‌رسان مستقیم، بدون سرور مرکزی و رمزنگاری‌شدهٔ سرتاسری برای ارسال امن پیام، تصویر، صدا و تماس.",
                    "Direct, serverless, end-to-end encrypted messenger for private messages, photos, voice notes, and calls."),
                Foreground = _pal.Muted,
                FontSize = 13,
                LineHeight = 21,
                TextAlignment = TextAlignment.Center,
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(4, 0, 4, 18)
            });

            var statusNote = new TextBlock { Foreground = _pal.Ok, FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 10, 0, 0) };

            var repoCard = new Border
            {
                Background = _pal.Card,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(14),
                Margin = new Thickness(0, 0, 0, 12)
            };
            var repoSp = new StackPanel();
            repoSp.Children.Add(new TextBlock { Text = L10n.T("مخزن گیت‌هاب", "GitHub Repository"), Foreground = _pal.Text, FontSize = 13.5, FontWeight = FontWeights.SemiBold });
            repoSp.Children.Add(new TextBlock { Text = repoUrl, Foreground = _pal.Accent, FontSize = 12, FlowDirection = FlowDirection.LeftToRight, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 10) });
            var repoBtnRow = new WrapPanel();
            var openRepoBtn = UiKit.MakePillButton(_pal, L10n.T("باز کردن در مرورگر", "Open in Browser"), "link", true, (s, e) =>
            {
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(repoUrl) { UseShellExecute = true }); } catch { }
            }, 16);
            openRepoBtn.Margin = new Thickness(0, 0, 6, 4);
            var copyRepoBtn = UiKit.MakePillButton(_pal, L10n.T("کپی لینک", "Copy Link"), "copy", false, (s, e) =>
            {
                try { Clipboard.SetText(repoUrl); statusNote.Text = L10n.T("لینک گیت‌هاب کپی شد ✓", "GitHub link copied ✓"); } catch { }
            }, 16);
            repoBtnRow.Children.Add(openRepoBtn);
            repoBtnRow.Children.Add(copyRepoBtn);
            repoSp.Children.Add(repoBtnRow);
            repoCard.Child = repoSp;
            sp.Children.Add(repoCard);

            var donCard = new Border
            {
                Background = _pal.Card,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(14),
                Margin = new Thickness(0, 0, 0, 12)
            };
            var donSp = new StackPanel();
            donSp.Children.Add(new TextBlock { Text = L10n.T("حمایت از توسعه (شبکهٔ TON)", "Support Development (TON Network)"), Foreground = _pal.Text, FontSize = 13.5, FontWeight = FontWeights.SemiBold });
            donSp.Children.Add(new TextBlock { Text = tonAddr, Foreground = _pal.Muted, FontSize = 11.5, FlowDirection = FlowDirection.LeftToRight, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 10) });
            var donBtnRow = new WrapPanel();
            var copyTonBtn = UiKit.MakePillButton(_pal, L10n.T("کپی آدرس ولت", "Copy Wallet Address"), "copy", true, (s, e) =>
            {
                try { Clipboard.SetText(tonAddr); statusNote.Text = L10n.T("آدرس ولت TON کپی شد ✓", "TON wallet address copied ✓"); } catch { }
            }, 16);
            copyTonBtn.Margin = new Thickness(0, 0, 6, 4);
            var openTonBtn = UiKit.MakePillButton(_pal, L10n.T("باز کردن کیف پول", "Open Wallet"), "link", false, (s, e) =>
            {
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ton://transfer/" + tonAddr) { UseShellExecute = true }); } catch { }
            }, 16);
            donBtnRow.Children.Add(copyTonBtn);
            donBtnRow.Children.Add(openTonBtn);
            donSp.Children.Add(donBtnRow);
            donCard.Child = donSp;
            sp.Children.Add(donCard);

            // In-App Update Card (GitHub Releases)
            var updCard = new Border
            {
                Background = _pal.Card,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(14),
                Padding = new Thickness(14)
            };
            var updSp = new StackPanel();
            updSp.Children.Add(new TextBlock { Text = L10n.T("به‌روزرسانی برنامه", "App Updates"), Foreground = _pal.Text, FontSize = 13.5, FontWeight = FontWeights.SemiBold });
            var updLbl = new TextBlock { Text = L10n.T("نسخهٔ فعلی: 1.0.0 — بررسی مستقیم از گیت‌هاب", "Current version: 1.0.0 — check directly from GitHub"), Foreground = _pal.Muted, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 10) };
            updSp.Children.Add(updLbl);
            var updBtnRow = new WrapPanel();
            string latestDownloadUrl = repoUrl + "/releases/latest";
            Button dlBtn = null;
            dlBtn = UiKit.MakePillButton(_pal, L10n.T("دانلود نسخهٔ جدید", "Download Update"), "link", true, (s, e) =>
            {
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(latestDownloadUrl) { UseShellExecute = true }); } catch { }
            }, 16);
            dlBtn.Visibility = Visibility.Collapsed;
            var checkUpdBtn = UiKit.MakePillButton(_pal, L10n.T("بررسی به‌روزرسانی", "Check for Updates"), "refresh", false, (s, e) =>
            {
                updLbl.Foreground = _pal.Muted;
                updLbl.Text = L10n.T("در حال بررسی گیت‌هاب...", "Checking GitHub...");
                dlBtn.Visibility = Visibility.Collapsed;
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    try
                    {
                        System.Net.ServicePointManager.SecurityProtocol = (System.Net.SecurityProtocolType)3072;
                        using (var wc = new System.Net.WebClient())
                        {
                            wc.Encoding = System.Text.Encoding.UTF8;
                            wc.Headers.Add("User-Agent", "Sotto-Messenger/1.0.0");
                            string json = wc.DownloadString("https://api.github.com/repos/ParshanRa/Sotto-Messenger/releases/latest");
                            var mTag = System.Text.RegularExpressions.Regex.Match(json, "\"tag_name\"\\s*:\\s*\"([^\"]+)\"");
                            string tag = mTag.Success ? mTag.Groups[1].Value.Trim() : "";
                            string cleanTag = tag.TrimStart('v', 'V');
                            bool newer = CompareSemver(cleanTag, "1.0.0") > 0;
                            string arch = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture == System.Runtime.InteropServices.Architecture.Arm64 ? "Sotto-win-arm64.exe" : "Sotto-win-x64.exe";
                            var mAsset = System.Text.RegularExpressions.Regex.Match(json, "\"browser_download_url\"\\s*:\\s*\"([^\"]*" + System.Text.RegularExpressions.Regex.Escape(arch) + ")\"");
                            string url = mAsset.Success ? mAsset.Groups[1].Value : (repoUrl + "/releases/latest");
                            Dispatcher.BeginInvoke(new Action(() =>
                            {
                                latestDownloadUrl = url;
                                if (newer)
                                {
                                    updLbl.Foreground = _pal.Ok;
                                    updLbl.Text = L10n.T("نسخهٔ جدید " + tag + " موجود است!", "New version " + tag + " is available!");
                                    dlBtn.Visibility = Visibility.Visible;
                                }
                                else
                                {
                                    updLbl.Foreground = _pal.Ok;
                                    updLbl.Text = L10n.T("برنامه به‌روز است (نسخهٔ 1.0.0) ✓", "You are on the latest version (v1.0.0) ✓");
                                }
                            }));
                        }
                    }
                    catch
                    {
                        Dispatcher.BeginInvoke(new Action(() =>
                        {
                            updLbl.Foreground = _pal.Danger;
                            updLbl.Text = L10n.T("خطا در اتصال به گیت‌هاب.", "Could not reach GitHub.");
                        }));
                    }
                });
            }, 16);
            checkUpdBtn.Margin = new Thickness(0, 0, 6, 4);
            updBtnRow.Children.Add(checkUpdBtn);
            updBtnRow.Children.Add(dlBtn);
            updSp.Children.Add(updBtnRow);
            updCard.Child = updSp;
            sp.Children.Add(updCard);

            sp.Children.Add(statusNote);
            scroll.Content = sp;
            dock.Children.Add(scroll);
            return dock;
        }

        private static int CompareSemver(string a, string b)
        {
            string[] pa = (a ?? "0").Split('.');
            string[] pb = (b ?? "0").Split('.');
            int n = Math.Max(pa.Length, pb.Length);
            for (int i = 0; i < n; i++)
            {
                int va = 0, vb = 0;
                if (i < pa.Length) int.TryParse(pa[i], out va);
                if (i < pb.Length) int.TryParse(pb[i], out vb);
                if (va != vb) return va > vb ? 1 : -1;
            }
            return 0;
        }

        private UIElement BuildSidebarSubHeader(string title, Action onBack)
        {
            var hdr = new DockPanel { Height = 64, Margin = new Thickness(12, 0, 16, 0) };
            // In RTL FlowDirection, Dock.Left = visual RIGHT (start), and arrowBack mirrors to point right!
            var backBtn = UiKit.MakeCircleIconButton(_pal, "arrowBack", L10n.T("بازگشت", "Back"), 40, 19, false, (s, e) => { if (onBack != null) onBack(); }, _pal.Text);
            backBtn.Margin = new Thickness(0, 0, 8, 0);
            DockPanel.SetDock(backBtn, Dock.Left);
            hdr.Children.Add(backBtn);
            hdr.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 16.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = _pal.Text,
                VerticalAlignment = VerticalAlignment.Center
            });
            return hdr;
        }

        /* ==================== EXACT 2026 WDS EMPTY RIGHT CANVAS (wa_01_home.png) ==================== */

        private Border BuildEmptyDashboard()
        {
            var outer = new Border { Background = _pal.Bg };
            var root = new Grid();

            var centerStack = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };

            // Rounded-24px White/Elevated Hero Card (wa_01_home.png!)
            var heroCard = new Border
            {
                Width = 370,
                Background = _pal.Elevated,
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(32, 30, 32, 28),
                HorizontalAlignment = HorizontalAlignment.Center,
                Effect = UiKit.SoftShadow(16, _pal.IsDark ? 0.30 : 0.05)
            };
            var hsp = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            hsp.Children.Add(Icons.SottoHeroIllustration(126, _pal));
            hsp.Children.Add(new TextBlock
            {
                Text = L10n.T("گفتگو و تماس صوتی مستقیم", "Direct Messaging & Voice Calls"),
                FontSize = 20,
                FontWeight = FontWeights.SemiBold,
                Foreground = _pal.Text,
                TextAlignment = TextAlignment.Center,
                Margin = new Thickness(0, 18, 0, 8)
            });
            hsp.Children.Add(new TextBlock
            {
                Text = L10n.T("پیام‌ها، تصاویر، صداها و تماس‌ها را بدون واسطه و با سرعت بالا ارسال و دریافت کنید.", "Send and receive messages, photos, voice notes, and calls directly with end-to-end encryption."),
                FontSize = 13,
                Foreground = _pal.Muted,
                TextWrapping = TextWrapping.Wrap,
                TextAlignment = TextAlignment.Center,
                LineHeight = 21,
                Margin = new Thickness(0, 0, 0, 18)
            });

            var ctaPill = new Border
            {
                Background = _pal.AccentSoft,
                CornerRadius = new CornerRadius(18),
                Padding = new Thickness(18, 7, 18, 7),
                HorizontalAlignment = HorizontalAlignment.Center,
                Cursor = Cursors.Hand
            };
            ctaPill.Child = new TextBlock
            {
                Text = L10n.T("شروع گفتگوی جدید", "Start New Chat"),
                Foreground = _pal.AccentEmph,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold
            };
            UiKit.AttachPressBounce(ctaPill, 0.93);
            ctaPill.MouseLeftButtonUp += (s, e) => SwitchSidebarMode("new_chat", true);
            hsp.Children.Add(ctaPill);
            heroCard.Child = hsp;
            centerStack.Children.Add(heroCard);

            // 4 Circular 56x56 Quick-Action Buttons Below Hero Card (exact match to wa_01_home.png!)
            var quickRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 24, 0, 0)
            };
            quickRow.Children.Add(MakeEmptyQuickCircle("file", L10n.T("ارسال فایل", "Send File"), () => SwitchSidebarMode("new_chat", true)));
            quickRow.Children.Add(MakeEmptyQuickCircle("personAdd", L10n.T("افزودن مخاطب", "Add Contact"), () => OpenConnectHub("qr")));
            quickRow.Children.Add(MakeEmptyQuickCircle("qr", L10n.T("شناسهٔ دعوت من", "My Invite ID"), () => OpenConnectHub("qr")));
            quickRow.Children.Add(MakeEmptyQuickCircle("phone", L10n.T("تماس جدید", "New Call"), () => SwitchSidebarMode("calls", true)));
            centerStack.Children.Add(quickRow);

            root.Children.Add(centerStack);

            // Subtle bottom E2EE lock line (wa_10_calls.png!)
            var bottomLock = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 22)
            };
            bottomLock.Children.Add(new Border { Child = Icons.Svg("lock", 13, _pal.Muted), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
            bottomLock.Children.Add(new TextBlock { Text = L10n.T("پیام‌ها و تماس‌های شخصی شما به‌صورت سرتاسری رمزنگاری شده‌اند", "Your personal messages and calls are end-to-end encrypted"), Foreground = _pal.Muted, FontSize = 12 });
            root.Children.Add(bottomLock);

            outer.Child = root;
            return outer;
        }

        private UIElement MakeEmptyQuickCircle(string iconName, string label, Action onClick)
        {
            var col = new StackPanel
            {
                Width = 86,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(6, 0, 6, 0),
                Cursor = Cursors.Hand
            };
            var circle = new Border
            {
                Width = 56,
                Height = 56,
                CornerRadius = new CornerRadius(28),
                Background = _pal.QuickCircle,
                HorizontalAlignment = HorizontalAlignment.Center
            };
            circle.Child = Icons.Svg(iconName, 21, _pal.Text);
            col.MouseEnter += (s, e) => circle.Background = _pal.CardHover;
            col.MouseLeave += (s, e) => circle.Background = _pal.QuickCircle;
            UiKit.AttachPressBounce(circle, 0.90);
            col.MouseLeftButtonUp += (s, e) => { if (onClick != null) onClick(); };
            col.Children.Add(circle);
            col.Children.Add(new TextBlock
            {
                Text = label,
                Foreground = _pal.Muted,
                FontSize = 12,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 8, 0, 0)
            });
            return col;
        }

        private void OpenConnectHub(string initialTab)
        {
            var c = Dialogs.ShowConnectHub(this, _pal, _store, _node, _audio, initialTab);
            if (c != null)
            {
                _sidebarMode = "chats";
                RefreshSidebarContent(false);
                SelectContact(c.Id);
            }
        }

        /* ==================== EXACT 2026 WDS CHAT VIEW & FLOATING COMPOSER (wa_04, wa_05, wa_06) ==================== */

        private Grid BuildChatArea()
        {
            var g = new Grid { Background = _pal.ChatCanvasBrush };
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(64) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            // 1. 64px White/Dark Chat Header with subtle bottom shadow (wa_04_chat_view.png!)
            var hdr = new Border
            {
                Background = _pal.Header,
                Padding = new Thickness(16, 0, 16, 0),
                Effect = UiKit.SoftShadow(6, _pal.IsDark ? 0.30 : 0.10)
            };
            Panel.SetZIndex(hdr, 5);
            var hDock = new DockPanel();

            var actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            _callBtn = UiKit.MakeCircleIconButton(_pal, "phone", L10n.T("تماس صوتی", "Voice Call"), 40, 19, false, (s, e) => StartOutgoingCall(), _pal.Text);
            _callBtn.Margin = new Thickness(4, 0, 0, 0);

            var searchChatBtn = UiKit.MakeCircleIconButton(_pal, "search", L10n.T("جستجو", "Search"), 40, 20, false, (s, e) => ToggleInChatSearch(!_inChatSearchOpen), _pal.Text);
            searchChatBtn.Margin = new Thickness(4, 0, 0, 0);

            _chatMoreBtn = UiKit.MakeCircleIconButton(_pal, "more", L10n.T("گزینه‌های گفتگو", "Chat Options"), 40, 20, false, null, _pal.Text);
            _chatMoreBtn.Margin = new Thickness(4, 0, 0, 0);
            _chatMoreBtn.Click += (s, e) => ShowChatHeaderOverflowMenu(_chatMoreBtn);

            actions.Children.Add(_callBtn);
            actions.Children.Add(searchChatBtn);
            actions.Children.Add(_chatMoreBtn);
            DockPanel.SetDock(actions, Dock.Right);
            hDock.Children.Add(actions);

            var peerRow = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = Cursors.Hand,
                ToolTip = L10n.T("مشاهدهٔ اطلاعات مخاطب", "View Contact Info")
            };
            peerRow.MouseLeftButtonUp += (s, e) => ToggleContactProfileDrawer();
            _hdrAvatarHost = new Grid { Width = 40, Height = 40, Margin = new Thickness(0, 0, 12, 0) };
            var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            _hdrName = new TextBlock { FontSize = 15.5, FontWeight = FontWeights.SemiBold, Foreground = _pal.Text };
            _hdrSub = new TextBlock { FontSize = 12.5, Foreground = _pal.Muted, Margin = new Thickness(0, 1, 0, 0) };
            titles.Children.Add(_hdrName);
            titles.Children.Add(_hdrSub);
            peerRow.Children.Add(_hdrAvatarHost);
            peerRow.Children.Add(titles);
            hDock.Children.Add(peerRow);

            hdr.Child = hDock;
            Grid.SetRow(hdr, 0);
            g.Children.Add(hdr);

            // 2. Pinned Message Bar
            _pinnedMsgBar = new Border
            {
                Background = _pal.Header,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(16, 7, 16, 7),
                Visibility = Visibility.Collapsed
            };
            var pinDock = new DockPanel();
            var unpinBtn = UiKit.MakeCircleIconButton(_pal, "close", L10n.T("برداشتن سنجاق", "Unpin"), 26, 12, false, (s, e) =>
            {
                var pm = GetPinnedMessageForCurrentChat();
                if (pm != null) { _store.ToggleMessagePin(pm.Id); RenderMessages(); }
            });
            DockPanel.SetDock(unpinBtn, Dock.Right);
            pinDock.Children.Add(unpinBtn);
            var pinLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            pinLeft.Children.Add(new Border { Child = Icons.Svg("pin", 14, _pal.Accent), Margin = new Thickness(0, 0, 8, 0) });
            _pinnedMsgLbl = new TextBlock { Foreground = _pal.Text, FontSize = 12.5, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 520 };
            pinLeft.Children.Add(_pinnedMsgLbl);
            pinDock.Children.Add(pinLeft);
            _pinnedMsgBar.Child = pinDock;
            Grid.SetRow(_pinnedMsgBar, 1);
            g.Children.Add(_pinnedMsgBar);

            // 3. In-Chat Search Bar
            _inChatSearchBar = new Border
            {
                Background = _pal.Header,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(16, 7, 16, 7),
                Visibility = Visibility.Collapsed
            };
            var csDock = new DockPanel();
            var csClose = UiKit.MakeCircleIconButton(_pal, "close", L10n.T("بستن جستجو", "Close Search"), 28, 13, false, (s, e) => ToggleInChatSearch(false));
            DockPanel.SetDock(csClose, Dock.Right);
            csDock.Children.Add(csClose);
            var csGrid = new Grid { Margin = new Thickness(8, 0, 8, 0) };
            var csPh = new TextBlock { Text = L10n.T("جستجو در پیام‌های این گفتگو...", "Search messages in this chat..."), Foreground = _pal.Muted, FontSize = 13, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
            _inChatSearchBox = new TextBox { Background = Brushes.Transparent, Foreground = _pal.Text, CaretBrush = _pal.Accent, BorderThickness = new Thickness(0), FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
            _inChatSearchBox.TextChanged += (s, e) =>
            {
                csPh.Visibility = string.IsNullOrEmpty(_inChatSearchBox.Text) ? Visibility.Visible : Visibility.Collapsed;
                _inChatSearchQuery = _inChatSearchBox.Text.Trim();
                RenderMessages();
            };
            csGrid.Children.Add(csPh);
            csGrid.Children.Add(_inChatSearchBox);
            csDock.Children.Add(csGrid);
            _inChatSearchBar.Child = csDock;
            Grid.SetRow(_inChatSearchBar, 2);
            g.Children.Add(_inChatSearchBar);

            // Reduce side padding slightly so narrow windows / open Contact Info drawer have generous room, and constrain bubble width cleanly via Grid!
            _msgsScroll = UiKit.MakeSlimScrollViewer(_pal);
            _msgsScroll.Padding = new Thickness(24, 12, 24, 8);
            _msgsPanel = new StackPanel();
            _msgsScroll.Content = _msgsPanel;
            Grid.SetRow(_msgsScroll, 3);
            g.Children.Add(_msgsScroll);

            // 5. EXACT 2026 WDS FLOATING SINGLE-PILL COMPOSER OVER DOODLE WALLPAPER (wa_04_chat_view.png — NO solid bottom bar!)
            var compOuter = new Border
            {
                Background = Brushes.Transparent,
                Padding = new Thickness(14, 2, 14, 12)
            };
            var compStack = new StackPanel();

            // Reply / Edit Floating Banner
            _composerBanner = new Border
            {
                Background = _pal.InputBg,
                BorderBrush = _pal.Accent,
                BorderThickness = new Thickness(0, 0, 4, 0),
                CornerRadius = new CornerRadius(16),
                Padding = new Thickness(12, 7, 14, 7),
                Margin = new Thickness(4, 0, 4, 6),
                Visibility = Visibility.Collapsed,
                Effect = UiKit.SoftShadow(10, _pal.IsDark ? 0.32 : 0.10)
            };
            var banDock = new DockPanel();
            var banClose = UiKit.MakeCircleIconButton(_pal, "close", L10n.T("لغو", "Cancel"), 26, 12, false, (s, e) => ClearComposerMode());
            DockPanel.SetDock(banClose, Dock.Right);
            banDock.Children.Add(banClose);
            var banText = new StackPanel();
            _composerBannerTitle = new TextBlock { Foreground = _pal.Accent, FontSize = 12, FontWeight = FontWeights.Bold };
            _composerBannerSub = new TextBlock { Foreground = _pal.Muted, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
            banText.Children.Add(_composerBannerTitle);
            banText.Children.Add(_composerBannerSub);
            banDock.Children.Add(banText);
            _composerBanner.Child = banDock;
            compStack.Children.Add(_composerBanner);

            // Voice Recording Floating Pill
            _voiceRecBar = new Border
            {
                MinHeight = 52,
                Background = _pal.InputBg,
                CornerRadius = new CornerRadius(26),
                Padding = new Thickness(12, 6, 14, 6),
                Visibility = Visibility.Collapsed,
                Effect = UiKit.SoftShadow(12, _pal.IsDark ? 0.35 : 0.12)
            };
            var recDock = new DockPanel();
            var sendRecBtn = UiKit.MakeCircleIconButton(_pal, "send", L10n.T("ارسال پیام صوتی", "Send Voice Message"), 40, 18, true, (s, e) => FinishVoiceRecordingUi());
            DockPanel.SetDock(sendRecBtn, Dock.Right);
            recDock.Children.Add(sendRecBtn);

            var cancelRecBtn = UiKit.MakeCircleIconButton(_pal, "trash", L10n.T("لغو ضبط", "Cancel Recording"), 40, 18, false, (s, e) => CancelVoiceRecordingUi(), _pal.Danger);
            cancelRecBtn.Margin = new Thickness(6, 0, 0, 0);
            DockPanel.SetDock(cancelRecBtn, Dock.Right);
            recDock.Children.Add(cancelRecBtn);

            var recInfo = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            recInfo.Children.Add(new Ellipse { Width = 10, Height = 10, Fill = _pal.Danger, Margin = new Thickness(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center });
            _voiceRecTimerLbl = new TextBlock { Text = "00:00", Foreground = _pal.Text, FontSize = 14.5, FontWeight = FontWeights.Bold, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            recInfo.Children.Add(_voiceRecTimerLbl);
            recInfo.Children.Add(new TextBlock { Text = L10n.T("در حال ضبط پیام صوتی...", "Recording voice message..."), Foreground = _pal.Muted, FontSize = 13, VerticalAlignment = VerticalAlignment.Center });
            recDock.Children.Add(recInfo);
            _voiceRecBar.Child = recDock;
            compStack.Children.Add(_voiceRecBar);

            // Single Floating White/Dark Pill (height 52px, radius 26px, shadow 0 1px 6px rgba(0,0,0,0.12)!)
            _composerInputPill = new Border
            {
                MinHeight = 52,
                Background = _pal.InputBg,
                CornerRadius = new CornerRadius(26),
                Padding = new Thickness(6, 5, 6, 5),
                Effect = UiKit.SoftShadow(12, _pal.IsDark ? 0.36 : 0.12)
            };
            var cDock = new DockPanel();

            // Visual Left end (Dock.Right in RTL!): Dynamic Mic / Green Send button!
            _sendBtn = UiKit.MakeCircleIconButton(_pal, "send", L10n.T("ارسال پیام", "Send Message"), 40, 18, true, (s, e) => SendCurrentText());
            _sendBtn.Visibility = Visibility.Collapsed;
            DockPanel.SetDock(_sendBtn, Dock.Right);
            cDock.Children.Add(_sendBtn);

            _voiceBtn = UiKit.MakeCircleIconButton(_pal, "mic", L10n.T("پیام صوتی (نگه دارید و رها کنید، یا کلیک کنید)", "Voice message (hold & release, or click)"), 40, 20, false, null, _pal.Text);
            _voiceBtn.PreviewMouseLeftButtonDown += (s, e) =>
            {
                _micMouseDownAt = DateTime.UtcNow;
                if (!_audio.IsRecording) StartVoiceRecordingUi();
            };
            _voiceBtn.PreviewMouseLeftButtonUp += (s, e) =>
            {
                if (_audio.IsRecording && (DateTime.UtcNow - _micMouseDownAt).TotalMilliseconds >= 350)
                    FinishVoiceRecordingUi();
            };
            DockPanel.SetDock(_voiceBtn, Dock.Right);
            cDock.Children.Add(_voiceBtn);

            // Visual Right start (Dock.Left in RTL!): Paperclip Attach + Smiley Emoji!
            _attachBtn = UiKit.MakeCircleIconButton(_pal, "attach", L10n.T("پیوست فایل، تصویر یا صدا", "Attach file, photo, or audio"), 40, 20, false, null, _pal.Text);
            _attachBtn.Click += (s, e) => ShowAttachPopover(_attachBtn);
            DockPanel.SetDock(_attachBtn, Dock.Left);
            cDock.Children.Add(_attachBtn);

            _emojiBtn = UiKit.MakeCircleIconButton(_pal, "smiley", L10n.T("افزودن ایموجی", "Add Emoji"), 40, 20, false, null, _pal.Text);
            _emojiBtn.Click += (s, e) => ShowComposerEmojiPopover(_emojiBtn);
            DockPanel.SetDock(_emojiBtn, Dock.Left);
            cDock.Children.Add(_emojiBtn);

            var inputGrid = new Grid { Margin = new Thickness(8, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center };
            var ph = new TextBlock { Text = L10n.T("نوشتن پیام", "Type a message"), Foreground = _pal.Muted, FontSize = 14.5, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
            _inputBox = new TextBox
            {
                AcceptsReturn = true,
                TextWrapping = TextWrapping.Wrap,
                MaxHeight = 120,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = Brushes.Transparent,
                Foreground = _pal.Text,
                CaretBrush = _pal.Accent,
                BorderThickness = new Thickness(0),
                FontSize = 14.5,
                VerticalAlignment = VerticalAlignment.Center
            };
            _inputBox.TextChanged += (s, e) =>
            {
                bool empty = string.IsNullOrWhiteSpace(_inputBox.Text);
                ph.Visibility = string.IsNullOrEmpty(_inputBox.Text) ? Visibility.Visible : Visibility.Collapsed;
                _sendBtn.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
                _voiceBtn.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
                if (!empty && !string.IsNullOrEmpty(_selectedPeerId))
                {
                    var cc = _store.FindContact(_selectedPeerId);
                    if (cc != null && !cc.IsSelf) _node.SendTypingPulse(cc);
                }
            };
            _inputBox.PreviewKeyDown += (s, e) =>
            {
                if (e.Key == Key.Enter)
                {
                    bool shift = (Keyboard.Modifiers & ModifierKeys.Shift) != 0;
                    bool ctrl = (Keyboard.Modifiers & ModifierKeys.Control) != 0;
                    if ((_store.Prefs.EnterToSend && !shift) || (!_store.Prefs.EnterToSend && ctrl))
                    {
                        e.Handled = true;
                        SendCurrentText();
                    }
                }
            };
            inputGrid.Children.Add(ph);
            inputGrid.Children.Add(_inputBox);
            cDock.Children.Add(inputGrid);

            _composerInputPill.Child = cDock;
            compStack.Children.Add(_composerInputPill);
            compOuter.Child = compStack;
            Grid.SetRow(compOuter, 4);
            g.Children.Add(compOuter);

            return g;
        }

        /* ==================== EXACT 2026 WDS ATTACH POPOVER (wa_06_attach.png) & HEADER MENU ==================== */

        private void ShowAttachPopover(UIElement target)
        {
            var card = MakeWdsPopoverCard(184);
            var sp = new StackPanel();
            // Items 18 & 19: Clean 4-item Attach Menu ONLY (Photo, Document, Music, Camera)
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "image", L10n.T("عکس", "Photo"), _pal.Text, false, () =>
            {
                ClosePopovers();
                PickAndSendFile("Images|*.png;*.jpg;*.jpeg;*.webp;*.gif");
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "file", L10n.T("سند", "Document"), _pal.Text, false, () =>
            {
                ClosePopovers();
                PickAndSendFile("All Files|*.*");
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "headphones", L10n.T("موسیقی", "Music"), _pal.Text, false, () =>
            {
                ClosePopovers();
                PickAndSendFile("Audio|*.wav;*.mp3;*.ogg;*.m4a|All Files|*.*");
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "camera", L10n.T("دوربین", "Camera"), _pal.Accent, false, () =>
            {
                ClosePopovers();
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("microsoft.windows.camera:") { UseShellExecute = true }); }
                catch { PickAndSendFile("Images|*.png;*.jpg;*.jpeg;*.webp"); }
            }));
            card.Child = sp;

            Point pt = GetLtrPointInWindow(target, new Point(0, -8));
            ShowCustomPopoverAt(card, pt.X - 140, pt.Y, true, new Point(0.8, 1.0));
        }

        private void ShowComposerEmojiPopover(UIElement target)
        {
            var card = new Border
            {
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(10, 6, 10, 6),
                Effect = UiKit.MenuShadow(_pal.IsDark)
            };
            var wp = new WrapPanel { MaxWidth = 290 };
            string[] emojis = new string[] { "😊", "😂", "❤️", "👍", "🙏", "😍", "🔥", "🎉", "👏", "😢", "😮", "✅", "🌹", "✨" };
            for (int i = 0; i < emojis.Length; i++)
            {
                string em = emojis[i];
                var b = new Border
                {
                    Width = 36,
                    Height = 36,
                    CornerRadius = new CornerRadius(18),
                    Background = Brushes.Transparent,
                    Cursor = Cursors.Hand
                };
                b.Child = new TextBlock { Text = em, FontSize = 19, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                b.MouseEnter += (s, e) => b.Background = _pal.CardHover;
                b.MouseLeave += (s, e) => b.Background = Brushes.Transparent;
                UiKit.AnimateStaggeredBubble(b, i * 16);
                b.MouseLeftButtonUp += (s, e) =>
                {
                    e.Handled = true;
                    if (_inputBox != null)
                    {
                        _inputBox.Text += em;
                        _inputBox.CaretIndex = _inputBox.Text.Length;
                        _inputBox.Focus();
                    }
                    ClosePopovers();
                };
                wp.Children.Add(b);
            }
            card.Child = wp;
            Point pt = GetLtrPointInWindow(target, new Point(0, -8));
            ShowCustomPopoverAt(card, pt.X - 220, pt.Y, true, new Point(0.8, 1.0));
        }

        private void ShowChatHeaderOverflowMenu(UIElement target)
        {
            var c = _store.FindContact(_selectedPeerId);
            if (c == null) return;

            var card = MakeWdsPopoverCard(198);
            var sp = new StackPanel();
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "info", L10n.T("اطلاعات مخاطب", "Contact Info"), null, false, () =>
            {
                ClosePopovers();
                if (!_profileDrawerOpen) ToggleContactProfileDrawer();
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "search", L10n.T("جست و جو", "Search"), null, false, () =>
            {
                ClosePopovers();
                ToggleInChatSearch(true);
            }));
            if (!c.IsSelf)
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "mute", c.Muted ? L10n.T("فعال کردن اعلان‌ها", "Unmute notifications") : L10n.T("بی‌صدا کردن اعلان‌ها", "Mute notifications"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactMute(c.Id);
                    RefreshSidebarContent(false);
                }));
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, c.Favourite ? "heart" : "heartOutline", c.Favourite ? L10n.T("حذف از علاقه‌مندی‌ها", "Remove from Favourites") : L10n.T("افزودن به علاقه‌مندی‌ها", "Add to Favourites"), null, false, () =>
                {
                    ClosePopovers();
                    _store.ToggleContactFavourite(c.Id);
                    RefreshSidebarContent(false);
                }));
            }
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "palette", L10n.T("پوستهٔ گفتگو", "Chat Theme"), null, false, () =>
            {
                ClosePopovers();
                SwitchSidebarMode("settings_chats", true);
            }));
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "close", L10n.T("بستن گفتگو", "Close chat"), null, false, () =>
            {
                ClosePopovers();
                _selectedPeerId = null;
                _node.ActiveChatPeerId = null;
                _profileDrawerOpen = false;
                if (_profileDrawer != null) _profileDrawer.Visibility = Visibility.Collapsed;
                UpdateStageVisibility();
                RefreshSidebarContent(false);
            }));
            sp.Children.Add(MakeWdsDivider());
            sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "clearCircle", L10n.T("پاک کردن گفتگو", "Clear chat"), null, false, () =>
            {
                ClosePopovers();
                ShowWdsConfirmModal(L10n.T("پاک کردن این گفتگو؟", "Clear this chat?"), L10n.T("تمام پیام‌های این گفتگو پاک خواهد شد.", "All messages in this chat will be cleared."), L10n.T("پاک کردن گفتگو", "Clear Chat"), true, () =>
                {
                    _store.ClearChatMessages(c.Id);
                    RenderMessages();
                    RefreshSidebarContent(false);
                });
            }));
            if (!c.IsSelf)
            {
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "trash", L10n.T("حذف گفتگو", "Delete chat"), null, true, () =>
                {
                    ClosePopovers();
                    ConfirmAndDeleteContact(c);
                }));
            }
            card.Child = sp;

            Point pt = GetLtrPointInWindow(target, new Point(0, 42));
            ShowCustomPopoverAt(card, pt.X, pt.Y, false, new Point(0.15, 0.0));
        }

        /* ==================== EXACT 2026 WDS CONTACT INFO DRAWER (wa_07_contact_info.png) ==================== */

        private void ToggleContactProfileDrawer()
        {
            var c = _store.FindContact(_selectedPeerId);
            if (c == null || _profileDrawer == null) return;
            _profileDrawerOpen = !_profileDrawerOpen;
            if (!_profileDrawerOpen) { _profileDrawer.Visibility = Visibility.Collapsed; return; }
            RenderContactProfileDrawer(c);
            _profileDrawer.Visibility = Visibility.Visible;
            UiKit.AnimateFadeSlide(_profileDrawer, -28, 0, 210);
        }

        private void RenderContactProfileDrawer(ContactRecord c)
        {
            if (_profileDrawerPanel == null || c == null) return;
            _profileDrawerPanel.Children.Clear();
            bool online = !c.IsSelf && _node.IsPeerConnected(c.Id);

            // Header: ✕ اطلاعات مخاطب
            var topBar = new DockPanel { Height = 64, Margin = new Thickness(12, 0, 16, 0) };
            var closeBtn = UiKit.MakeCircleIconButton(_pal, "close", L10n.T("بستن", "Close"), 40, 17, false, (s, e) =>
            {
                _profileDrawerOpen = false;
                _profileDrawer.Visibility = Visibility.Collapsed;
            }, _pal.Text);
            closeBtn.Margin = new Thickness(0, 0, 10, 0);
            DockPanel.SetDock(closeBtn, Dock.Left);
            topBar.Children.Add(closeBtn);
            topBar.Children.Add(new TextBlock
            {
                Text = L10n.T("اطلاعات مخاطب", "Contact Info"),
                Foreground = _pal.Text,
                FontSize = 16,
                FontWeight = FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center
            });
            _profileDrawerPanel.Children.Add(topBar);

            // Centered 120px Hero Avatar + 22px Name (wa_07_contact_info.png!)
            var hero = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(20, 8, 20, 20) };
            string avB64 = c.IsSelf ? _store.Prefs.AvatarB64 : c.AvatarB64;
            var av = UiKit.MakeAvatar(_pal, c.Id, c.Name, 120, c.IsSelf, online, _pal.Side, avB64);
            ((FrameworkElement)av).HorizontalAlignment = HorizontalAlignment.Center;
            if (!string.IsNullOrEmpty(avB64))
            {
                ((FrameworkElement)av).Cursor = Cursors.Hand;
                string capturedAv = avB64;
                ((FrameworkElement)av).MouseLeftButtonUp += (s, e) =>
                {
                    try { ShowFullImageViewer(Convert.FromBase64String(capturedAv), "sotto_avatar.jpg"); }
                    catch { }
                };
            }
            hero.Children.Add(av);
            hero.Children.Add(new TextBlock
            {
                Text = c.IsSelf ? ((_store.Me != null ? _store.Me.DisplayName : c.Name) + L10n.T(" (شما)", " (You)")) : c.Name,
                Foreground = _pal.Text,
                FontSize = 22,
                FontWeight = FontWeights.Normal,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 14, 0, 4)
            });
            hero.Children.Add(new TextBlock
            {
                Text = c.IsSelf ? L10n.T("پیام به خودتان", "Message yourself") : (c.ChatType == "group" ? L10n.T("گروه · پیش‌نمایش محلی", "Group · Local Preview") : (c.ChatType == "channel" ? L10n.T("کانال · پیش‌نمایش محلی", "Channel · Local Preview") : (online ? L10n.T("آنلاین", "Online") : FormatLastSeen(c.LastSeen)))),
                Foreground = online ? (Brush)_pal.Ok : _pal.Muted,
                FontSize = 13,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            _profileDrawerPanel.Children.Add(hero);

            _profileDrawerPanel.Children.Add(new Border { Height = 1, Background = _pal.Border, Margin = new Thickness(20, 0, 20, 8) });

            // Media, links and docs count + thumbnails
            var msgs = _store.GetMessages(c.Id);
            var imgs = new List<MessageRecord>();
            int mediaCount = 0;
            for (int i = msgs.Count - 1; i >= 0; i--)
            {
                if (!msgs[i].Deleted && (msgs[i].Kind == "image" || msgs[i].Kind == "file" || msgs[i].Kind == "voice")) mediaCount++;
                if (!msgs[i].Deleted && msgs[i].Kind == "image" && imgs.Count < 6 && !string.IsNullOrEmpty(msgs[i].LocalPath) && File.Exists(msgs[i].LocalPath))
                    imgs.Add(msgs[i]);
            }

            var medRow = new DockPanel { Height = 54, Margin = new Thickness(22, 0, 22, 0) };
            var cntTxt = new TextBlock { Text = mediaCount.ToString(), Foreground = _pal.Muted, FontSize = 13.5, VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(cntTxt, Dock.Right);
            medRow.Children.Add(cntTxt);
            var mLeft = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            mLeft.Children.Add(new Border { Child = Icons.Svg("image", 20, _pal.Muted), Margin = new Thickness(0, 0, 16, 0) });
            mLeft.Children.Add(new TextBlock { Text = L10n.T("رسانه، فایل‌ها و صداها", "Media, links, and docs"), Foreground = _pal.Text, FontSize = 14.5 });
            medRow.Children.Add(mLeft);
            _profileDrawerPanel.Children.Add(medRow);

            if (imgs.Count > 0)
            {
                var wp = new WrapPanel { Margin = new Thickness(20, 0, 20, 12) };
                for (int i = 0; i < imgs.Count; i++)
                {
                    string pth = imgs[i].LocalPath;
                    try
                    {
                        byte[] imgRaw = _store.ReadMediaBytes(pth);
                        if (imgRaw == null || imgRaw.Length == 0) continue;
                        var bi = new BitmapImage();
                        using (var ms = new MemoryStream(imgRaw))
                        {
                            bi.BeginInit(); bi.CacheOption = BitmapCacheOption.OnLoad; bi.DecodePixelWidth = 100; bi.StreamSource = ms; bi.EndInit();
                        }
                        var thumb = new Border { Width = 72, Height = 72, CornerRadius = new CornerRadius(8), ClipToBounds = true, Margin = new Thickness(3), Cursor = Cursors.Hand };
                        thumb.Child = new Image { Source = bi, Stretch = Stretch.UniformToFill };
                        thumb.MouseLeftButtonUp += (s, e) => OpenReceivedFileSafely(pth);
                        wp.Children.Add(thumb);
                    }
                    catch { }
                }
                _profileDrawerPanel.Children.Add(wp);
            }

            _profileDrawerPanel.Children.Add(new Border { Height = 1, Background = _pal.Border, Margin = new Thickness(20, 4, 20, 6) });

            // Clean WDS Contact Info Rows (wa_07_contact_info.png — ZERO technical jargon!)
            _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("starOutline", L10n.T("پیام‌های ستاره‌دار", "Starred messages"), null, false, () => SwitchSidebarMode("starred", true)));
            _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("palette", L10n.T("پوستهٔ گفتگو", "Chat theme"), L10n.ThemeTitle(_pal.Id), false, () => SwitchSidebarMode("settings_chats", true)));
            if (!c.IsSelf)
            {
                _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("mute", c.Muted ? L10n.T("اعلان‌ها بی‌صدا است", "Notifications muted") : L10n.T("بی‌صدا کردن اعلان‌ها", "Mute notifications"), null, false, () =>
                {
                    _store.ToggleContactMute(c.Id);
                    RenderContactProfileDrawer(c);
                    RefreshSidebarContent(false);
                }));
                _profileDrawerPanel.Children.Add(MakeContactInfoActionRow(c.Favourite ? "heart" : "heartOutline", c.Favourite ? L10n.T("حذف از علاقه‌مندی‌ها", "Remove from Favourites") : L10n.T("افزودن به علاقه‌مندی‌ها", "Add to Favourites"), null, false, () =>
                {
                    _store.ToggleContactFavourite(c.Id);
                    RenderContactProfileDrawer(c);
                    RefreshSidebarContent(false);
                }));
            }
            _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("lock", L10n.T("رمزنگاری", "Encryption"), L10n.T("پیام‌ها و تماس‌ها به‌صورت سرتاسری رمزنگاری شده‌اند.", "Messages and calls are end-to-end encrypted."), false, null));
            if (!c.IsSelf && c.ChatType == "dm" && _store.Me != null && !string.IsNullOrEmpty(c.PubHex) && c.PubHex.Length == 64)
            {
                try
                {
                    string sw = string.Join(" · ", Pc3Engine.ComputeSafetyWords(_store.Me.PubKey, Pc3Engine.FromHex(c.PubHex)));
                    if (c.KeyChangedWarning)
                        _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("shield", L10n.T("⚠️ کلید امنیتی مخاطب تغییر کرده است", "⚠️ Contact security key changed"), L10n.T("کلمات ایمنی را بررسی کرده و برای تأیید کلیک کنید", "Verify Safety Words and click to acknowledge"), true, () =>
                        {
                            _store.AcknowledgeKeyChange(c.Id);
                            RenderContactProfileDrawer(c);
                        }));
                    if (!string.IsNullOrEmpty(sw))
                        _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("shield", L10n.T("کلمات ایمنی (تطبیق هویت)", "Safety Words (Verify Identity)"), sw, false, () =>
                        {
                            try { Clipboard.SetText(sw); } catch { }
                        }));
                }
                catch { }
            }

            _profileDrawerPanel.Children.Add(new Border { Height = 1, Background = _pal.Border, Margin = new Thickness(20, 6, 20, 6) });

            // Red Danger Rows (#B80531 / #FA99A4 matching wa_07_contact_info.png!)
            _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("clearCircle", L10n.T("پاک کردن گفتگو", "Clear chat"), null, true, () =>
            {
                ShowWdsConfirmModal(L10n.T("پاک کردن این گفتگو؟", "Clear this chat?"), L10n.T("تمام پیام‌های این گفتگو پاک خواهد شد.", "All messages in this chat will be cleared."), L10n.T("پاک کردن گفتگو", "Clear Chat"), true, () =>
                {
                    _store.ClearChatMessages(c.Id);
                    RenderMessages();
                    RenderContactProfileDrawer(c);
                    RefreshSidebarContent(false);
                });
            }));
            if (!c.IsSelf)
            {
                _profileDrawerPanel.Children.Add(MakeContactInfoActionRow("trash", L10n.T("حذف گفتگو", "Delete chat"), null, true, () => ConfirmAndDeleteContact(c)));
            }
            _profileDrawerPanel.Children.Add(new Border { Height = 20 });
        }

        private UIElement MakeContactInfoActionRow(string iconName, string title, string subtitle, bool isDanger, Action onClick)
        {
            Brush fg = isDanger ? (Brush)_pal.DangerEmph : _pal.Text;
            Brush ic = isDanger ? (Brush)_pal.DangerEmph : _pal.Muted;
            var row = new Border
            {
                CornerRadius = new CornerRadius(12),
                Margin = new Thickness(10, 1, 10, 1),
                Padding = new Thickness(14, 13, 14, 13),
                Background = Brushes.Transparent,
                Cursor = onClick != null ? Cursors.Hand : Cursors.Arrow
            };
            var dp = new DockPanel();
            var ico = new Border { Child = Icons.Svg(iconName, 20, ic), Margin = new Thickness(0, 0, 16, 0), VerticalAlignment = VerticalAlignment.Center };
            DockPanel.SetDock(ico, Dock.Left);
            dp.Children.Add(ico);

            var st = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            st.Children.Add(new TextBlock { Text = title, Foreground = fg, FontSize = 14.5, FontWeight = isDanger ? FontWeights.Medium : FontWeights.Normal });
            if (!string.IsNullOrEmpty(subtitle))
                st.Children.Add(new TextBlock { Text = subtitle, Foreground = _pal.Muted, FontSize = 12, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 0) });
            dp.Children.Add(st);
            row.Child = dp;

            if (onClick != null)
            {
                row.MouseEnter += (s, e) => row.Background = isDanger ? (Brush)_pal.DangerSoft : _pal.CardHover;
                row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
                row.MouseLeftButtonUp += (s, e) => onClick();
            }
            return row;
        }

        /* ==================== MESSAGES STREAM, OUTWARD TAILS, HOVER SMILEY & DUAL-CARD RIGHT-CLICK MENU ==================== */

        private MessageRecord GetPinnedMessageForCurrentChat()
        {
            if (string.IsNullOrEmpty(_selectedPeerId)) return null;
            var msgs = _store.GetMessages(_selectedPeerId);
            for (int i = msgs.Count - 1; i >= 0; i--)
                if (msgs[i].Pinned && !msgs[i].Deleted) return msgs[i];
            return null;
        }

        private void RenderMessages()
        {
            if (_msgsPanel == null) return;
            bool chatChanged = _lastScrollPeerId != _selectedPeerId;
            bool wasNearBottom = chatChanged || _msgsScroll.ScrollableHeight <= 40 || (_msgsScroll.ScrollableHeight - _msgsScroll.VerticalOffset) < 120;
            double prevOffset = _msgsScroll.VerticalOffset;
            _lastScrollPeerId = _selectedPeerId ?? "";

            _msgsPanel.Children.Clear();
            _msgElements.Clear();
            if (string.IsNullOrEmpty(_selectedPeerId)) return;

            var pinned = GetPinnedMessageForCurrentChat();
            if (_pinnedMsgBar != null)
            {
                if (pinned != null)
                {
                    _pinnedMsgLbl.Text = string.IsNullOrEmpty(pinned.Body) ? L10n.T("پیام سنجاق‌شده", "Pinned message") : pinned.Body;
                    _pinnedMsgBar.Visibility = Visibility.Visible;
                }
                else _pinnedMsgBar.Visibility = Visibility.Collapsed;
            }

            // Top E2EE Notice Pill (wa_04_chat_view / WDS style — ZERO technical jargon!)
            var e2eePill = new Border
            {
                Background = _pal.E2eePillBg,
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(14, 6, 14, 6),
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, 4, 0, 10),
                Effect = UiKit.SoftShadow(3, 0.05)
            };
            var er = new StackPanel { Orientation = Orientation.Horizontal };
            er.Children.Add(new Border { Child = Icons.Svg("lock", 12, _pal.E2eePillText), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
            er.Children.Add(new TextBlock { Text = L10n.T("پیام‌ها و تماس‌ها به‌صورت سرتاسری رمزنگاری شده‌اند.", "Messages and calls are end-to-end encrypted."), Foreground = _pal.E2eePillText, FontSize = 11.5 });
            e2eePill.Child = er;
            _msgsPanel.Children.Add(e2eePill);

            var rawMsgs = _store.GetMessages(_selectedPeerId);
            var msgs = new List<MessageRecord>();
            for (int ri = 0; ri < rawMsgs.Count; ri++)
                if (!rawMsgs[ri].Deleted) msgs.Add(rawMsgs[ri]);
            string fq = (_inChatSearchQuery ?? "").ToLowerInvariant();
            string lastDay = "";
            for (int i = 0; i < msgs.Count; i++)
            {
                if (fq.Length > 0)
                {
                    string hay = ((msgs[i].Body ?? "") + " " + (msgs[i].FileName ?? "")).ToLowerInvariant();
                    if (!hay.Contains(fq)) continue;
                }
                var dt = DateTimeOffset.FromUnixTimeSeconds(msgs[i].Timestamp).ToLocalTime();
                string dayKey = dt.ToString("yyyy-MM-dd");
                bool newDay = dayKey != lastDay;
                if (newDay)
                {
                    lastDay = dayKey;
                    string label = dt.Date == DateTime.Today ? L10n.T("امروز", "Today") : (dt.Date == DateTime.Today.AddDays(-1) ? L10n.T("دیروز", "Yesterday") : dt.ToString("yyyy/MM/dd"));
                    var dayChip = new Border
                    {
                        Background = _pal.DatePillBg,
                        CornerRadius = new CornerRadius(6),
                        Padding = new Thickness(12, 4, 12, 4),
                        HorizontalAlignment = HorizontalAlignment.Center,
                        Margin = new Thickness(0, 8, 0, 8),
                        Effect = UiKit.SoftShadow(3, _pal.IsDark ? 0.25 : 0.08)
                    };
                    dayChip.Child = new TextBlock { Text = label, Foreground = _pal.Muted, FontSize = 11.5, FontWeight = FontWeights.Medium };
                    _msgsPanel.Children.Add(dayChip);
                }

                bool hasTail = newDay || i == 0 || msgs[i - 1].FromMe != msgs[i].FromMe;
                var rowEl = BuildMessageRow(msgs[i], hasTail);
                if (!string.IsNullOrEmpty(msgs[i].Id)) _msgElements[msgs[i].Id] = rowEl as FrameworkElement;
                _msgsPanel.Children.Add(rowEl);
                if (!chatChanged && i == msgs.Count - 1 && msgs.Count > _lastRenderedCount)
                {
                    UiKit.AnimateBubblePop(rowEl, new Point(msgs[i].FromMe ? 0.0 : 1.0, 0.2), 10, 220);
                }
            }
            bool lastIsMine = msgs.Count > 0 && msgs[msgs.Count - 1].FromMe;
            _lastRenderedCount = msgs.Count;
            if (wasNearBottom || lastIsMine)
                _msgsScroll.ScrollToEnd();
            else
                _msgsScroll.ScrollToVerticalOffset(prevOffset);
        }

        private UIElement MakeCancelableSpinner(double size, Brush color, string msgId)
        {
            var g = new Grid { Width = size, Height = size, Cursor = Cursors.Hand, ToolTip = L10n.T("کلیک برای لغو ارسال", "Click to cancel sending") };
            g.Children.Add(UiKit.MakeLoadingSpinner(size, color));
            g.Children.Add(new TextBlock
            {
                Text = "✕",
                Foreground = color,
                FontSize = Math.Max(9, size * 0.42),
                FontWeight = FontWeights.Bold,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            });
            g.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                _node.CancelPendingMessage(_selectedPeerId, msgId);
                RenderMessages();
                RefreshSidebarContent(false);
            };
            return g;
        }

        /// <summary>
        /// Exact 2026 WDS Dual-Card Message Right-Click Menu (`wa_05_msg_rc.png`):
        /// Top Capsule: Staggered Bubbly Emoji Reaction Pill (👍 ❤️ 😂 😮 😢 🙏 +)
        /// Bottom Card: 16px-Radius WDS Context Card (پاسخ، رونوشت، واکنش، هدایت، سنجاق، ستاره‌دار، ویرایش، حذف)
        /// </summary>
        private void ShowMessageRightClickMenu(MessageRecord m, double ltrX, double ltrY, bool reactionOnly)
        {
            var c = _store.FindContact(_selectedPeerId);
            if (m == null || c == null) return;

            var outer = new StackPanel
            {
                HorizontalAlignment = HorizontalAlignment.Left
            };

            // 1. Floating Emoji Reaction Capsule (👍 ❤️ 😂 😮 😢 🙏 +)
            if (!m.Deleted)
            {
                var extraRow = new Border
                {
                    Background = _pal.Elevated,
                    BorderBrush = _pal.Border,
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(22),
                    Padding = new Thickness(6, 4, 6, 4),
                    Margin = new Thickness(0, 0, 0, 6),
                    Visibility = Visibility.Collapsed,
                    Effect = UiKit.MenuShadow(_pal.IsDark)
                };
                var extraSp = new StackPanel { Orientation = Orientation.Horizontal };
                string[] moreEm = new string[] { "🔥", "🎉", "😍", "👏", "💯", "🤔", "🌹" };
                for (int i = 0; i < moreEm.Length; i++)
                {
                    string em = moreEm[i];
                    extraSp.Children.Add(MakeReactionEmojiBtn(m, c, em, i * 18));
                }
                extraRow.Child = extraSp;

                var pill = new Border
                {
                    Background = _pal.Elevated,
                    BorderBrush = _pal.Border,
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(22),
                    Padding = new Thickness(6, 4, 6, 4),
                    Margin = new Thickness(0, 0, 0, reactionOnly ? 0 : 7),
                    Effect = UiKit.MenuShadow(_pal.IsDark)
                };
                var pRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                string[] mainEm = new string[] { "👍", "❤️", "😂", "😮", "😢", "🙏" };
                for (int i = 0; i < mainEm.Length; i++)
                {
                    string em = mainEm[i];
                    pRow.Children.Add(MakeReactionEmojiBtn(m, c, em, i * 24));
                }

                // "+" button
                var plusBtn = new Border
                {
                    Width = 32,
                    Height = 32,
                    CornerRadius = new CornerRadius(16),
                    Background = Brushes.Transparent,
                    Cursor = Cursors.Hand
                };
                plusBtn.Child = Icons.Svg("plus", 17, _pal.Muted);
                plusBtn.MouseEnter += (s, e) => plusBtn.Background = _pal.CardHover;
                plusBtn.MouseLeave += (s, e) => plusBtn.Background = Brushes.Transparent;
                UiKit.AnimateStaggeredBubble(plusBtn, 6 * 24);
                plusBtn.MouseLeftButtonUp += (s, e) =>
                {
                    e.Handled = true;
                    extraRow.Visibility = extraRow.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
                    if (extraRow.Visibility == Visibility.Visible)
                        UiKit.AnimateBubblePop(extraRow, new Point(0.5, 1.0), 8, 200);
                };
                pRow.Children.Add(plusBtn);
                pill.Child = pRow;

                outer.Children.Add(extraRow);
                outer.Children.Add(pill);
            }

            // 2. 16px-Radius WDS Message Context Card (`wa_05_msg_rc.png`)
            if (!reactionOnly)
            {
                var card = MakeWdsPopoverCard(176);
                card.HorizontalAlignment = HorizontalAlignment.Right;
                var sp = new StackPanel();
                if (!m.Deleted)
                {
                    sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "reply", L10n.T("پاسخ", "Reply"), null, false, () =>
                    {
                        ClosePopovers();
                        BeginReply(m);
                    }));
                    if (!string.IsNullOrEmpty(m.Body))
                    {
                        sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "copy", L10n.T("رونوشت", "Copy"), null, false, () =>
                        {
                            ClosePopovers();
                            try { Clipboard.SetText(m.Body); } catch { }
                        }));
                    }
                    sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "smiley", L10n.T("واکنش", "React"), null, false, () =>
                    {
                        ClosePopovers();
                        ShowMessageRightClickMenu(m, ltrX, ltrY, true);
                    }));
                    sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "forward", L10n.T("هدایت", "Forward"), null, false, () =>
                    {
                        ClosePopovers();
                        ForwardMessage(m);
                    }));
                    sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "pin", m.Pinned ? L10n.T("برداشتن سنجاق", "Unpin") : L10n.T("سنجاق", "Pin"), null, false, () =>
                    {
                        ClosePopovers();
                        _store.ToggleMessagePin(m.Id);
                        RenderMessages();
                    }));
                    sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, m.Starred ? "star" : "starOutline", m.Starred ? L10n.T("حذف ستاره", "Unstar") : L10n.T("ستاره‌دار", "Star"), null, false, () =>
                    {
                        ClosePopovers();
                        _store.ToggleMessageStar(m.Id);
                        RenderMessages();
                    }));
                    if (m.FromMe && m.Kind == "text")
                    {
                        sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "edit", L10n.T("ویرایش", "Edit"), null, false, () =>
                        {
                            ClosePopovers();
                            BeginEdit(m);
                        }));
                    }
                    if (m.FromMe && !m.Delivered)
                    {
                        sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "close", L10n.T("لغو ارسال", "Cancel Sending"), null, true, () =>
                        {
                            ClosePopovers();
                            _node.CancelPendingMessage(_selectedPeerId, m.Id);
                            RenderMessages();
                            RefreshSidebarContent(false);
                        }));
                    }
                    sp.Children.Add(MakeWdsDivider());
                }
                sp.Children.Add(UiKit.MakeWdsMenuRow(_pal, "trash", L10n.T("حذف", "Delete"), null, true, () =>
                {
                    ClosePopovers();
                    ShowDeleteMessageModal(m, c);
                }));
                card.Child = sp;
                outer.Children.Add(card);
            }

            ShowCustomPopoverAt(outer, ltrX - 110, ltrY - 46, false, new Point(0.5, 0.15));
        }

        private UIElement MakeReactionEmojiBtn(MessageRecord m, ContactRecord c, string em, int delayMs)
        {
            bool picked = m.Reaction == em;
            var b = new Border
            {
                Width = 34,
                Height = 34,
                CornerRadius = new CornerRadius(17),
                Background = picked ? (Brush)_pal.AccentSoft : Brushes.Transparent,
                Margin = new Thickness(1, 0, 1, 0),
                Cursor = Cursors.Hand
            };
            b.Child = new TextBlock
            {
                Text = em,
                FontSize = 20,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            b.MouseEnter += (s, e) => { if (!picked) b.Background = _pal.CardHover; };
            b.MouseLeave += (s, e) => { if (!picked) b.Background = Brushes.Transparent; };
            UiKit.AnimateStaggeredBubble(b, delayMs);
            b.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                ClosePopovers();
                _node.SendReaction(c, m.Id, picked ? "" : em);
                RenderMessages();
            };
            return b;
        }

        private UIElement BuildMessageRow(MessageRecord m, bool hasTail)
        {
            // In RTL FlowDirection:
            // Outgoing (FromMe) aligns HorizontalAlignment.Left (= visual RIGHT side of screen? NO! Wait: in WPF RTL FlowDirection, HorizontalAlignment.Left IS visual RIGHT, and HorizontalAlignment.Right IS visual LEFT!!)
            // WAIT — look at lines 1428 & 1422 of the original MainWindow.cs:
            // In WPF FlowDirection.RightToLeft:
            //   HorizontalAlignment.Left  => visual RIGHT edge!
            //   HorizontalAlignment.Right => visual LEFT edge!
            //   CornerRadius(topLeft, topRight, bottomRight, bottomLeft) is ALSO mirrored horizontally in RTL (`topLeft` = visual top-right!).
            // Let's check `wa_04_chat_view.png` (and standard Persian/Sotto): outgoing messages (`FromMe`) sit on the RIGHT side of the chat (visual right = `HorizontalAlignment.Left` in RTL!), and incoming messages sit on the LEFT side (`HorizontalAlignment.Right` in RTL!).
            HorizontalAlignment sideAlign = L10n.IsEn
                ? (m.FromMe ? HorizontalAlignment.Right : HorizontalAlignment.Left)
                : (m.FromMe ? HorizontalAlignment.Left : HorizontalAlignment.Right);
            CornerRadius cr = !hasTail
                ? new CornerRadius(15)
                : (L10n.IsEn
                    ? (m.FromMe ? new CornerRadius(15, 4, 15, 15) : new CornerRadius(4, 15, 15, 15))
                    : (m.FromMe ? new CornerRadius(4, 15, 15, 15) : new CornerRadius(15, 4, 15, 15)));

            var rowHost = new Grid
            {
                Margin = new Thickness(0, _store.Prefs.CompactMode ? 1.5 : (hasTail ? 6 : 2.5), 0, _store.Prefs.CompactMode ? 1.5 : 2.5)
            };

            // Use a 3-column Grid instead of horizontal StackPanel so WPF constrains bubble width and wraps text cleanly at ANY window/drawer width!
            var alignGrid = new Grid
            {
                HorizontalAlignment = sideAlign,
                VerticalAlignment = VerticalAlignment.Center
            };
            alignGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            alignGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            alignGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            // External 26x26 White/Elevated Hover Smiley Button 6px outside bubble (wa_05_msg_rc.png!)
            var hoverSmiley = new Border
            {
                Width = 27,
                Height = 27,
                CornerRadius = new CornerRadius(13.5),
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                Child = Icons.Svg("smiley", 15, _pal.Muted),
                Margin = new Thickness(6, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Cursor = Cursors.Hand,
                Opacity = 0,
                ToolTip = L10n.T("واکنش", "React"),
                Effect = UiKit.SoftShadow(5, _pal.IsDark ? 0.30 : 0.12)
            };
            hoverSmiley.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                Point pt = GetLtrPointInWindow(hoverSmiley, new Point(13, 0));
                ShowMessageRightClickMenu(m, pt.X, pt.Y, true);
            };

            // Inside top corner Hover Chevron (`▾`)
            var hoverChevron = new Border
            {
                Width = 20,
                Height = 16,
                CornerRadius = new CornerRadius(4),
                Background = m.FromMe ? _pal.BubbleOut : _pal.BubbleIn,
                Child = Icons.Svg("chevronDown", 14, _pal.Muted),
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top,
                Margin = new Thickness(2, 2, 2, 0),
                Cursor = Cursors.Hand,
                Opacity = 0
            };
            hoverChevron.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                Point pt = GetLtrPointInWindow(hoverChevron, new Point(10, 18));
                ShowMessageRightClickMenu(m, pt.X, pt.Y, false);
            };

            var bubbleStack = new StackPanel();
            var tailAndBubble = new Grid { VerticalAlignment = VerticalAlignment.Top };
            tailAndBubble.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            tailAndBubble.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tailAndBubble.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            Brush bubbleBrush = m.FromMe ? _pal.BubbleOut : _pal.BubbleIn;
            var tailPoly = new Polygon
            {
                Width = 0,
                Height = 0,
                Visibility = Visibility.Collapsed
            };

            CornerRadius editorialCr = m.FromMe
                ? new CornerRadius(16, 16, 5, 16)
                : new CornerRadius(16, 16, 16, 5);

            var bubble = new Border
            {
                MaxWidth = 540,
                MinWidth = 96,
                Background = bubbleBrush,
                BorderBrush = m.FromMe ? Brushes.Transparent : (Brush)_pal.Border,
                BorderThickness = new Thickness(m.FromMe ? 0 : 1),
                CornerRadius = editorialCr,
                Padding = new Thickness(m.Kind == "image" && !m.Deleted ? 6 : 14, m.Kind == "image" && !m.Deleted ? 6 : 10, m.Kind == "image" && !m.Deleted ? 6 : 14, 9)
            };
            bubble.MouseRightButtonUp += (s, e) =>
            {
                e.Handled = true;
                Point pt = Mouse.GetPosition(_popoverCanvas);
                ShowMessageRightClickMenu(m, pt.X, pt.Y, false);
            };

            Brush fg = m.FromMe ? (Brush)_pal.BubbleOutText : _pal.Text;
            Brush metaFg = m.FromMe ? ThemeManager.Alpha(_pal.BubbleOutText.Color, 155) : _pal.Muted;

            var bubbleOverlayGrid = new Grid();
            var sp = new StackPanel();

            if (m.Deleted)
            {
                sp.Children.Add(new TextBlock
                {
                    Text = L10n.T("🚫 این پیام حذف شد", "🚫 This message was deleted"),
                    Foreground = metaFg,
                    FontSize = 13.5,
                    FontStyle = FontStyles.Italic
                });
            }
            else
            {
                if (!string.IsNullOrEmpty(m.ReplyToBody))
                {
                    var qBox = new Border
                    {
                        Background = ThemeManager.Alpha(Colors.Black, _pal.IsDark ? (byte)55 : (byte)16),
                        BorderBrush = _pal.Accent,
                        BorderThickness = new Thickness(0, 0, 3.5, 0),
                        CornerRadius = new CornerRadius(6),
                        Padding = new Thickness(8, 5, 10, 5),
                        Margin = new Thickness(0, 0, 0, 5),
                        Cursor = !string.IsNullOrEmpty(m.ReplyToId) ? Cursors.Hand : Cursors.Arrow
                    };
                    var qSp = new StackPanel();
                    if (!string.IsNullOrEmpty(m.ReplyToSender))
                        qSp.Children.Add(new TextBlock { Text = m.ReplyToSender, Foreground = _pal.Accent, FontSize = 11.5, FontWeight = FontWeights.Bold });
                    qSp.Children.Add(new TextBlock
                    {
                        Text = m.ReplyToBody,
                        Foreground = metaFg,
                        FontSize = 12,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        MaxHeight = 36,
                        FlowDirection = HasRtlChars(m.ReplyToBody) ? FlowDirection.RightToLeft : FlowDirection.LeftToRight
                    });
                    qBox.Child = qSp;
                    if (!string.IsNullOrEmpty(m.ReplyToId))
                    {
                        string targetId = m.ReplyToId;
                        qBox.MouseLeftButtonUp += (s, e) =>
                        {
                            e.Handled = true;
                            JumpAndHighlightMessage(targetId);
                        };
                    }
                    sp.Children.Add(qBox);
                }

                if (m.Kind == "image")
                {
                    try
                    {
                        byte[] imgRaw = (!string.IsNullOrEmpty(m.LocalPath) && File.Exists(m.LocalPath)) ? _store.ReadMediaBytes(m.LocalPath) : null;
                        if (imgRaw == null || imgRaw.Length == 0) throw new Exception("empty");
                        var bi = new BitmapImage();
                        using (var ms = new MemoryStream(imgRaw))
                        {
                            bi.BeginInit(); bi.CacheOption = BitmapCacheOption.OnLoad; bi.DecodePixelWidth = 420; bi.StreamSource = ms; bi.EndInit();
                        }
                        var imgGrid = new Grid();
                        var imgClip = new Border { CornerRadius = new CornerRadius(6), ClipToBounds = true, Cursor = Cursors.Hand };
                        imgClip.Child = new Image { Source = bi, MaxWidth = 330, MaxHeight = 270, Stretch = Stretch.UniformToFill };
                        string saveName = string.IsNullOrEmpty(m.FileName) ? "sotto_photo.jpg" : m.FileName;
                        imgClip.MouseLeftButtonUp += (s, e) => ShowFullImageViewer(imgRaw, saveName);
                        imgGrid.Children.Add(imgClip);
                        if (m.FromMe && !m.Delivered)
                        {
                            var spinBg = new Border { Width = 48, Height = 48, CornerRadius = new CornerRadius(24), Background = ThemeManager.Alpha(Colors.Black, 165), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                            spinBg.Child = MakeCancelableSpinner(32, Brushes.White, m.Id);
                            imgGrid.Children.Add(spinBg);
                        }
                        sp.Children.Add(imgGrid);
                    }
                    catch
                    {
                        var errBox = new Border
                        {
                            Background = ThemeManager.Alpha(Colors.Black, 30),
                            CornerRadius = new CornerRadius(6),
                            Padding = new Thickness(14, 18, 14, 18),
                            Child = new TextBlock { Text = L10n.T("خطا در بارگذاری تصویر", "Failed to load image"), Foreground = metaFg, FontSize = 12 }
                        };
                        sp.Children.Add(errBox);
                    }
                }
                else if (m.Kind == "voice" && !string.IsNullOrEmpty(m.LocalPath) && File.Exists(m.LocalPath))
                {
                    // Sotto-style centered, scrubbable/seekable voice player (strictly LTR!)
                    var vRow = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        VerticalAlignment = VerticalAlignment.Center,
                        FlowDirection = FlowDirection.LeftToRight,
                        MinWidth = 248
                    };
                    string localPath = m.LocalPath;
                    int totalDur = Math.Max(1, m.DurationSec);
                    Brush activeWaveBrush = m.Read ? (Brush)_pal.BlueTick : _pal.Accent;
                    Brush idleWaveBrush = metaFg;

                    var barRects = new List<Border>();
                    const int barCount = 28;
                    const double waveW = 176.0;
                    const double waveH = 28.0;
                    double slotW = waveW / barCount;

                    var waveCanvas = new Canvas
                    {
                        Width = waveW,
                        Height = waveH,
                        Background = Brushes.Transparent,
                        Cursor = Cursors.Hand,
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    int hash = m.Id != null ? m.Id.GetHashCode() : 17;
                    for (int bi = 0; bi < barCount; bi++)
                    {
                        double wave = Math.Sin((bi + 1) * 0.55) * 0.35 + 0.5;
                        double jitter = (((int)((uint)hash >> (bi % 20)) + bi * 11) & 0x07) / 14.0;
                        double norm = Math.Max(0.22, Math.Min(1.0, 0.22 + wave * 0.45 + jitter * 0.35));
                        double bh = Math.Max(4.0, (waveH - 6.0) * norm);
                        var bar = new Border
                        {
                            Width = 3.2,
                            Height = bh,
                            CornerRadius = new CornerRadius(1.6),
                            Background = idleWaveBrush,
                            Opacity = 0.42
                        };
                        Canvas.SetLeft(bar, bi * slotW + (slotW - 3.2) / 2.0);
                        Canvas.SetTop(bar, (waveH - bh) / 2.0);
                        waveCanvas.Children.Add(bar);
                        barRects.Add(bar);
                    }
                    var thumb = new Ellipse
                    {
                        Width = 11,
                        Height = 11,
                        Fill = activeWaveBrush,
                        IsHitTestVisible = false
                    };
                    Canvas.SetLeft(thumb, 0);
                    Canvas.SetTop(thumb, (waveH - 11.0) / 2.0);
                    waveCanvas.Children.Add(thumb);

                    var durLbl = new TextBlock
                    {
                        Text = (m.FromMe && !m.Delivered) ? L10n.T("در حال ارسال... (✕ لغو)", "Sending... (✕ Cancel)") : string.Format("{0}:{1:00}", totalDur / 60, totalDur % 60),
                        Foreground = metaFg,
                        FontSize = 11,
                        Margin = new Thickness(0, 1, 0, 0),
                        HorizontalAlignment = HorizontalAlignment.Left
                    };

                    bool isPlayingThis = false;
                    bool isDraggingWave = false;
                    double curFrac = 0.0;
                    Button playBtnRef = null;

                    Action<double> updateWaveVisual = frac =>
                    {
                        curFrac = Math.Max(0.0, Math.Min(1.0, frac));
                        for (int bi = 0; bi < barRects.Count; bi++)
                        {
                            bool filled = isPlayingThis && ((double)bi / barCount) <= curFrac;
                            barRects[bi].Background = filled ? activeWaveBrush : idleWaveBrush;
                            barRects[bi].Opacity = filled ? 0.95 : 0.42;
                        }
                        double tx = Math.Max(0.0, Math.Min(waveW - 11.0, curFrac * (waveW - 11.0)));
                        Canvas.SetLeft(thumb, tx);
                        int showSec = isPlayingThis ? Math.Max(0, Math.Min(totalDur, (int)Math.Round(totalDur * curFrac))) : totalDur;
                        if (!(m.FromMe && !m.Delivered))
                            durLbl.Text = string.Format("{0}:{1:00}", showSec / 60, showSec % 60);
                    };

                    Action<double> startPlayAt = frac =>
                    {
                        isPlayingThis = true;
                        if (playBtnRef != null) playBtnRef.Content = Icons.Svg("pause", 17, activeWaveBrush);
                        updateWaveVisual(frac);
                        string playPath = localPath.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)
                            ? (_store.MaterializeTempMedia(localPath, "voice.wav") ?? localPath)
                            : localPath;
                        _audio.PlayWavFileSeekable(playPath, frac,
                            p => Dispatcher.BeginInvoke(new Action(() => { if (!isDraggingWave && isPlayingThis) updateWaveVisual(p); })),
                            () => Dispatcher.BeginInvoke(new Action(() =>
                            {
                                isPlayingThis = false;
                                if (playBtnRef != null) playBtnRef.Content = Icons.Svg("play", 17, metaFg);
                                updateWaveVisual(0.0);
                            })));
                    };

                    waveCanvas.MouseLeftButtonDown += (s, e) =>
                    {
                        e.Handled = true;
                        isDraggingWave = true;
                        waveCanvas.CaptureMouse();
                        double f = Math.Max(0.0, Math.Min(0.96, e.GetPosition(waveCanvas).X / waveW));
                        isPlayingThis = true;
                        updateWaveVisual(f);
                    };
                    waveCanvas.MouseMove += (s, e) =>
                    {
                        if (!isDraggingWave) return;
                        double f = Math.Max(0.0, Math.Min(0.96, e.GetPosition(waveCanvas).X / waveW));
                        updateWaveVisual(f);
                    };
                    waveCanvas.MouseLeftButtonUp += (s, e) =>
                    {
                        if (!isDraggingWave) return;
                        e.Handled = true;
                        isDraggingWave = false;
                        waveCanvas.ReleaseMouseCapture();
                        double f = Math.Max(0.0, Math.Min(0.96, e.GetPosition(waveCanvas).X / waveW));
                        startPlayAt(f);
                    };

                    if (m.FromMe && !m.Delivered)
                    {
                        var spinWrap = new Border
                        {
                            Width = 38,
                            Height = 38,
                            CornerRadius = new CornerRadius(19),
                            Background = ThemeManager.Alpha(Colors.Black, 35),
                            VerticalAlignment = VerticalAlignment.Center
                        };
                        spinWrap.Child = MakeCancelableSpinner(26, _pal.Accent, m.Id);
                        vRow.Children.Add(spinWrap);
                    }
                    else
                    {
                        playBtnRef = UiKit.MakeCircleIconButton(_pal, "play", L10n.T("پخش / توقف", "Play / Pause"), 38, 17, false, (s, e) =>
                        {
                            if (isPlayingThis)
                            {
                                isPlayingThis = false;
                                _audio.StopWavPlayback();
                                playBtnRef.Content = Icons.Svg("play", 17, metaFg);
                                updateWaveVisual(0.0);
                            }
                            else
                            {
                                startPlayAt(0.0);
                            }
                        }, metaFg);
                        playBtnRef.FlowDirection = FlowDirection.LeftToRight;
                        playBtnRef.VerticalAlignment = VerticalAlignment.Center;
                        vRow.Children.Add(playBtnRef);
                    }

                    var waveAndDur = new StackPanel { Margin = new Thickness(8, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center };
                    waveAndDur.Children.Add(waveCanvas);
                    waveAndDur.Children.Add(durLbl);
                    vRow.Children.Add(waveAndDur);
                    sp.Children.Add(vRow);
                }
                else if (m.Kind == "file" && !string.IsNullOrEmpty(m.FileName))
                {
                    var fCard = new Border
                    {
                        Background = ThemeManager.Alpha(Colors.Black, _pal.IsDark ? (byte)45 : (byte)15),
                        CornerRadius = new CornerRadius(7),
                        Padding = new Thickness(10, 8, 10, 8),
                        Cursor = Cursors.Hand
                    };
                    var fr = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                    fr.Children.Add(new Border
                    {
                        Child = (m.FromMe && !m.Delivered) ? MakeCancelableSpinner(24, _pal.Accent, m.Id) : (UIElement)Icons.Svg("file", 21, _pal.Accent),
                        Margin = new Thickness(0, 0, 10, 0)
                    });
                    var fi = new StackPanel();
                    fi.Children.Add(new TextBlock { Text = m.FileName, Foreground = fg, FontSize = 13.5, FontWeight = FontWeights.Medium });
                    fi.Children.Add(new TextBlock { Text = FormatSize(m.FileSize), Foreground = metaFg, FontSize = 11 });
                    fr.Children.Add(fi);
                    fCard.Child = fr;
                    fCard.MouseLeftButtonUp += (s, e) => OpenReceivedFileSafely(m.LocalPath);
                    sp.Children.Add(fCard);
                }

                if (!string.IsNullOrEmpty(m.Body))
                {
                    sp.Children.Add(new TextBlock
                    {
                        Text = m.Body,
                        Foreground = fg,
                        FontSize = 15,
                        TextWrapping = TextWrapping.Wrap,
                        LineHeight = 23.5,
                        FlowDirection = HasRtlChars(m.Body) ? FlowDirection.RightToLeft : FlowDirection.LeftToRight,
                        Margin = new Thickness(m.Kind == "image" ? 6 : 0, m.Kind == "image" ? 6 : 0, m.Kind == "image" ? 6 : 0, 0)
                    });
                }
            }

            // Inline Timestamp + 4-stage Ticks (Clock -> 1 Grey -> 2 Grey -> 2 Blue on Read!)
            var metaRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 4, 0, 0) };
            if (m.Pinned && !m.Deleted)
                metaRow.Children.Add(new Border { Child = Icons.Svg("pin", 11, metaFg), Margin = new Thickness(0, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center });
            if (m.Starred && !m.Deleted)
                metaRow.Children.Add(new Border { Child = Icons.Svg("star", 11, metaFg), Margin = new Thickness(0, 0, 4, 0), VerticalAlignment = VerticalAlignment.Center });
            if (m.Edited && !m.Deleted)
                metaRow.Children.Add(new TextBlock { Text = L10n.T("ویرایش‌شده · ", "Edited · "), Foreground = metaFg, FontSize = 10.5, VerticalAlignment = VerticalAlignment.Center });

            var dt = DateTimeOffset.FromUnixTimeSeconds(m.Timestamp).ToLocalTime();
            metaRow.Children.Add(new TextBlock { Text = dt.ToString("HH:mm"), Foreground = metaFg, FontSize = 11, VerticalAlignment = VerticalAlignment.Center });

            if (m.FromMe && !m.Deleted)
            {
                string statusIcon = (m.Read || m.Acked) ? "checkDouble" : (m.Delivered ? "check" : "clock");
                Brush tickBrush = m.Read ? (Brush)_pal.BlueTick : metaFg;
                var stWrap = new Border
                {
                    Child = Icons.Svg(statusIcon, 15, tickBrush),
                    Margin = new Thickness(4, 0, 0, 0),
                    VerticalAlignment = VerticalAlignment.Center,
                    ToolTip = m.Read ? L10n.T("خوانده‌شده", "Read") : (m.Acked ? L10n.T("تحویل‌شده", "Delivered") : (m.Delivered ? L10n.T("ارسال‌شده", "Sent") : L10n.T("در حال ارسال... (کلیک برای لغو)", "Sending... (click to cancel)")))
                };
                if (!m.Delivered)
                {
                    stWrap.Cursor = Cursors.Hand;
                    stWrap.MouseLeftButtonUp += (s, e) =>
                    {
                        e.Handled = true;
                        _node.CancelPendingMessage(_selectedPeerId, m.Id);
                        RenderMessages();
                        RefreshSidebarContent(false);
                    };
                }
                metaRow.Children.Add(stWrap);
            }
            sp.Children.Add(metaRow);

            bubbleOverlayGrid.Children.Add(sp);
            if (!m.Deleted) bubbleOverlayGrid.Children.Add(hoverChevron);
            bubble.Child = bubbleOverlayGrid;

            bool tailOnStartCol = L10n.IsEn ? !m.FromMe : m.FromMe;
            if (hasTail && tailOnStartCol)
            {
                Grid.SetColumn(tailPoly, 0);
                tailAndBubble.Children.Add(tailPoly);
            }
            Grid.SetColumn(bubble, 1);
            tailAndBubble.Children.Add(bubble);
            if (hasTail && !tailOnStartCol)
            {
                Grid.SetColumn(tailPoly, 2);
                tailAndBubble.Children.Add(tailPoly);
            }

            bubbleStack.Children.Add(tailAndBubble);

            // Bubbly Floating Emoji Reaction Badge Under Bubble
            if (!string.IsNullOrEmpty(m.Reaction) && !m.Deleted)
            {
                var rPill = new Border
                {
                    Background = _pal.Elevated,
                    BorderBrush = _pal.Border,
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(12),
                    Padding = new Thickness(7, 2, 7, 2),
                    Margin = new Thickness(10, -5, 10, 0),
                    HorizontalAlignment = m.FromMe ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                    Cursor = Cursors.Hand,
                    ToolTip = L10n.T("کلیک برای حذف واکنش", "Click to remove reaction"),
                    Effect = UiKit.SoftShadow(4, 0.12),
                    RenderTransformOrigin = new Point(0.5, 0.5)
                };
                rPill.Child = new TextBlock { Text = m.Reaction, FontSize = 13 };
                var rst = new ScaleTransform(0.75, 0.75);
                rPill.RenderTransform = rst;
                var rEase = new System.Windows.Media.Animation.BackEase { Amplitude = 0.45, EasingMode = System.Windows.Media.Animation.EasingMode.EaseOut };
                rst.BeginAnimation(ScaleTransform.ScaleXProperty, new System.Windows.Media.Animation.DoubleAnimation(0.75, 1.0, TimeSpan.FromMilliseconds(220)) { EasingFunction = rEase });
                rst.BeginAnimation(ScaleTransform.ScaleYProperty, new System.Windows.Media.Animation.DoubleAnimation(0.75, 1.0, TimeSpan.FromMilliseconds(220)) { EasingFunction = rEase });
                rPill.MouseLeftButtonUp += (s, e) =>
                {
                    var cc = _store.FindContact(_selectedPeerId);
                    if (cc != null) _node.SendReaction(cc, m.Id, "");
                    RenderMessages();
                };
                bubbleStack.Children.Add(rPill);
            }

            if (m.FromMe)
            {
                Grid.SetColumn(bubbleStack, 1);
                alignGrid.Children.Add(bubbleStack);
                if (!m.Deleted) { Grid.SetColumn(hoverSmiley, 2); alignGrid.Children.Add(hoverSmiley); }
            }
            else
            {
                if (!m.Deleted) { Grid.SetColumn(hoverSmiley, 0); alignGrid.Children.Add(hoverSmiley); }
                Grid.SetColumn(bubbleStack, 1);
                alignGrid.Children.Add(bubbleStack);
            }

            rowHost.MouseEnter += (s, e) => { hoverSmiley.Opacity = 1; hoverChevron.Opacity = 1; };
            rowHost.MouseLeave += (s, e) => { hoverSmiley.Opacity = 0; hoverChevron.Opacity = 0; };
            rowHost.Children.Add(alignGrid);
            return rowHost;
        }

        /* ==================== WDS CONFIRM & DELETE MODALS (ZERO WIN32 MESSAGEBOX!) ==================== */

        private void ShowWdsConfirmModal(string title, string body, string confirmLabel, bool isDanger, Action onConfirm)
        {
            var card = new Border
            {
                Width = 390,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(26),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Effect = UiKit.MenuShadow(_pal.IsDark)
            };
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock { Text = title, Foreground = _pal.Text, FontSize = 18.5, FontWeight = FontWeights.Bold });
            sp.Children.Add(new TextBlock { Text = body, Foreground = _pal.Muted, FontSize = 13.5, TextWrapping = TextWrapping.Wrap, LineHeight = 22, Margin = new Thickness(0, 10, 0, 22) });

            var confirmBtn = UiKit.MakePillButton(_pal, confirmLabel, null, true, (s, e) =>
            {
                _modalConfirmOverlay.Visibility = Visibility.Collapsed;
                if (onConfirm != null) onConfirm();
            }, 22);
            if (isDanger)
            {
                confirmBtn.Background = _pal.Danger;
                confirmBtn.BorderBrush = _pal.Danger;
            }
            confirmBtn.Height = 42;
            sp.Children.Add(confirmBtn);

            var cancelBtn = UiKit.MakePillButton(_pal, L10n.T("انصراف", "Cancel"), null, false, (s, e) => _modalConfirmOverlay.Visibility = Visibility.Collapsed, 22);
            cancelBtn.Margin = new Thickness(0, 8, 0, 0);
            cancelBtn.Height = 40;
            sp.Children.Add(cancelBtn);

            card.Child = sp;
            _modalConfirmOverlay.Child = card;
            _modalConfirmOverlay.Visibility = Visibility.Visible;
            UiKit.AnimateBubblePop(card, new Point(0.5, 0.5), 16, 230);
        }

        private void ShowDeleteMessageModal(MessageRecord m, ContactRecord c)
        {
            var card = new Border
            {
                Width = 370,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(24),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Effect = UiKit.MenuShadow(_pal.IsDark)
            };
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock { Text = L10n.T("حذف پیام؟", "Delete message?"), Foreground = _pal.Text, FontSize = 18, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 14) });

            if (m.FromMe && !m.Deleted)
            {
                var delAll = UiKit.MakePillButton(_pal, L10n.T("حذف برای همه", "Delete for everyone"), null, true, (s, e) =>
                {
                    _modalConfirmOverlay.Visibility = Visibility.Collapsed;
                    if (c != null) _node.DeleteMessageForEveryone(c, m.Id);
                    RenderMessages();
                    RefreshSidebarContent(false);
                }, 22);
                delAll.Background = _pal.Danger;
                delAll.BorderBrush = _pal.Danger;
                delAll.Height = 42;
                delAll.Margin = new Thickness(0, 0, 0, 8);
                sp.Children.Add(delAll);
            }

            var delMe = UiKit.MakePillButton(_pal, L10n.T("حذف برای من", "Delete for me"), null, false, (s, e) =>
            {
                _modalConfirmOverlay.Visibility = Visibility.Collapsed;
                _store.RemoveMessage(m.Id);
                RenderMessages();
                RefreshSidebarContent(false);
            }, 22);
            delMe.Foreground = _pal.DangerEmph;
            delMe.Height = 42;
            delMe.Margin = new Thickness(0, 0, 0, 8);
            sp.Children.Add(delMe);

            var cancel = UiKit.MakePillButton(_pal, L10n.T("انصراف", "Cancel"), null, false, (s, e) => _modalConfirmOverlay.Visibility = Visibility.Collapsed, 22);
            cancel.Height = 40;
            sp.Children.Add(cancel);

            card.Child = sp;
            _modalConfirmOverlay.Child = card;
            _modalConfirmOverlay.Visibility = Visibility.Visible;
            UiKit.AnimateBubblePop(card, new Point(0.5, 0.5), 16, 230);
        }

        private void ConfirmAndDeleteContact(ContactRecord c)
        {
            if (c == null || c.IsSelf) return;
            ShowWdsConfirmModal(
                L10n.T("حذف گفتگو؟", "Delete chat?"),
                L10n.T("گفتگو و مخاطب «" + c.Name + "» از فهرست شما حذف شود؟", "Delete chat and contact \"" + c.Name + "\" from your list?"),
                L10n.T("حذف گفتگو", "Delete Chat"),
                true,
                () =>
                {
                    _node.DisconnectPeer(c.Id);
                    _store.DeleteContact(c.Id);
                    if (_selectedPeerId == c.Id)
                    {
                        _selectedPeerId = null;
                        _profileDrawerOpen = false;
                        if (_profileDrawer != null) _profileDrawer.Visibility = Visibility.Collapsed;
                        UpdateStageVisibility();
                    }
                    RefreshSidebarContent(false);
                });
        }

        /* ==================== ACTIONS, SEARCH, COMPOSER, VOICE & CALLS ==================== */

        private void ToggleInChatSearch(bool show)
        {
            _inChatSearchOpen = show;
            if (!show) { _inChatSearchQuery = ""; if (_inChatSearchBox != null) _inChatSearchBox.Clear(); }
            if (_inChatSearchBar != null) _inChatSearchBar.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
            if (show && _inChatSearchBox != null) _inChatSearchBox.Focus();
            RenderMessages();
        }

        private void UpdateStageVisibility()
        {
            bool hasChat = !string.IsNullOrEmpty(_selectedPeerId) && _store.FindContact(_selectedPeerId) != null;
            if (_chatArea != null) _chatArea.Visibility = hasChat ? Visibility.Visible : Visibility.Collapsed;
            if (_emptyDashboard != null) _emptyDashboard.Visibility = hasChat ? Visibility.Collapsed : Visibility.Visible;
            if (_rightStageBorder != null) _rightStageBorder.Background = hasChat ? _pal.ChatCanvasBrush : _pal.Bg;
        }

        private void RefreshNearby()
        {
            if (_nearbyPanel == null || _nearbyCard == null) return;
            var list = _node.GetNearbyPeers();
            _nearbyPanel.Children.Clear();
            if (list.Count == 0) { _nearbyCard.Visibility = Visibility.Collapsed; return; }
            _nearbyCard.Visibility = Visibility.Visible;

            var hdr = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 4) };
            hdr.Children.Add(new Border { Child = Icons.Svg("wifi", 15, _pal.AccentEmph), Margin = new Thickness(0, 0, 7, 0) });
            hdr.Children.Add(new TextBlock { Text = L10n.T(list.Count + " دستگاه نزدیک در وای‌فای پیدا شد:", list.Count + " nearby devices found on Wi-Fi:"), FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = _pal.AccentEmph });
            _nearbyPanel.Children.Add(hdr);

            for (int i = 0; i < list.Count; i++)
            {
                DiscoveredPeer dp = list[i];
                var row = new Border { CornerRadius = new CornerRadius(8), Padding = new Thickness(8, 4, 8, 4), Cursor = Cursors.Hand, Background = Brushes.Transparent };
                row.Child = new TextBlock { Text = L10n.T(dp.Name + " — کلیک برای شروع گفتگو", dp.Name + " — Click to start chat"), Foreground = _pal.AccentEmph, FontSize = 12.5, FontWeight = FontWeights.Bold };
                row.MouseEnter += (s, e) => row.Background = _pal.CardHover;
                row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
                row.MouseLeftButtonUp += (s, e) =>
                {
                    var c = _store.UpsertContact(Pc3Engine.FromHex(dp.PubHex), dp.Name, dp.Port, new List<string> { dp.Ip });
                    _node.PingContactAsync(c);
                    RefreshSidebarContent(false);
                    SelectContact(c.Id);
                };
                _nearbyPanel.Children.Add(row);
            }
        }

        private static string FormatLastSeen(long tsSec)
        {
            if (tsSec <= 0) return L10n.T("آخرین بازدید اخیراً", "Last seen recently");
            long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            long diff = Math.Max(0, nowSec - tsSec);
            if (diff < 60) return L10n.T("آخرین بازدید همین الان", "Last seen just now");
            if (diff < 3600)
            {
                long mins = diff / 60;
                return L10n.T("آخرین بازدید " + mins + " دقیقه پیش", "Last seen " + mins + " min ago");
            }
            var dt = DateTimeOffset.FromUnixTimeSeconds(tsSec).ToLocalTime();
            var now = DateTimeOffset.Now;
            if (dt.Date == now.Date) return L10n.T("آخرین بازدید امروز ساعت " + dt.ToString("HH:mm"), "Last seen today at " + dt.ToString("HH:mm"));
            if (dt.Date == now.Date.AddDays(-1)) return L10n.T("آخرین بازدید دیروز ساعت " + dt.ToString("HH:mm"), "Last seen yesterday at " + dt.ToString("HH:mm"));
            return L10n.T("آخرین بازدید " + dt.ToString("MM/dd"), "Last seen " + dt.ToString("MM/dd"));
        }

        private void PromptCreateGroupOrChannel(string chatType)
        {
            var dlg = new Window
            {
                Title = chatType == "channel" ? L10n.T("کانال جدید", "New Channel") : L10n.T("گروه جدید", "New Group"),
                Width = 360,
                Height = 205,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Owner = this,
                ResizeMode = ResizeMode.NoResize,
                FlowDirection = FlowDirection.RightToLeft,
                Background = _pal.Elevated,
                FontFamily = ThemeManager.MainFont
            };
            ThemeManager.ApplyDarkTitleBar(dlg, _pal.IsDark);
            var sp = new StackPanel { Margin = new Thickness(20) };
            sp.Children.Add(new TextBlock
            {
                Text = chatType == "channel" ? L10n.T("نام کانال جدید را وارد کنید:", "Enter the new channel name:") : L10n.T("نام گروه جدید را وارد کنید:", "Enter the new group name:"),
                Foreground = _pal.Text,
                FontSize = 14,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(0, 0, 0, 10)
            });
            TextBox nameBox;
            sp.Children.Add(UiKit.MakeModernInput(_pal, chatType == "channel" ? L10n.T("نام کانال...", "Channel name...") : L10n.T("نام گروه...", "Group name..."), false, out nameBox, 14));
            var btnRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 16, 0, 0) };
            var okBtn = UiKit.MakePillButton(_pal, L10n.T("ایجاد", "Create"), "check", true, (s, e) =>
            {
                var created = _store.CreateLocalGroupOrChannel(nameBox.Text, chatType);
                dlg.Close();
                _sidebarMode = "chats";
                SelectContact(created.Id);
            }, 18);
            var cancelBtn = UiKit.MakePillButton(_pal, L10n.T("انصراف", "Cancel"), null, false, (s, e) => dlg.Close(), 18);
            cancelBtn.Margin = new Thickness(0, 0, 8, 0);
            btnRow.Children.Add(cancelBtn);
            btnRow.Children.Add(okBtn);
            sp.Children.Add(btnRow);
            dlg.Content = sp;
            dlg.ShowDialog();
        }

        private void SelectContact(string peerId)
        {
            _selectedPeerId = peerId;
            _node.ActiveChatPeerId = peerId;
            _lastRenderedCount = 0;
            ClearComposerMode();
            if (_inChatSearchOpen) ToggleInChatSearch(false);
            var c = _store.FindContact(peerId);
            if (c != null && c.Unread > 0) { c.Unread = 0; _store.Save(); }
            if (!string.IsNullOrEmpty(peerId)) _node.SendReadReceiptAsync(peerId, true, null);
            UpdateStageVisibility();
            RefreshHeader();
            if (_sidebarMode == "chats") PopulateChatRowsList();
            else RefreshSidebarContent(false);
            RenderMessages();
            if (_inputBox != null) _inputBox.Focus();
        }

        private void RefreshHeader()
        {
            var c = _store.FindContact(_selectedPeerId);
            if (c == null || _hdrName == null) return;
            _hdrName.Text = c.IsSelf ? ((_store.Me != null ? _store.Me.DisplayName : c.Name) + L10n.T(" (شما)", " (You)")) : c.Name;
            bool online = !c.IsSelf && _node.IsPeerConnected(c.Id);
            bool typing = !c.IsSelf && _node.IsPeerTyping(c.Id);
            _hdrSub.Text = c.IsSelf ? L10n.T("پیام به خودتان", "Message yourself")
                : (c.ChatType == "group" ? L10n.T("گروه · پیش‌نمایش محلی", "Group · Local Preview")
                : (c.ChatType == "channel" ? L10n.T("کانال · پیش‌نمایش محلی", "Channel · Local Preview")
                : (typing ? L10n.T("در حال نوشتن...", "Typing...") : (online ? L10n.T("آنلاین", "Online") : FormatLastSeen(c.LastSeen)))));
            _hdrSub.Foreground = typing ? (Brush)_pal.Accent : (online ? (Brush)_pal.Ok : _pal.Muted);

            _hdrAvatarHost.Children.Clear();
            string avB64 = c.IsSelf ? _store.Prefs.AvatarB64 : c.AvatarB64;
            _hdrAvatarHost.Children.Add(UiKit.MakeAvatar(_pal, c.Id, c.Name, 40, c.IsSelf, online, _pal.Header, avB64));
            if (_profileDrawerOpen) RenderContactProfileDrawer(c);
            if (_callBtn != null) _callBtn.Visibility = c.IsSelf ? Visibility.Collapsed : Visibility.Visible;
        }

        private void ClearComposerMode()
        {
            _replyingTo = null;
            _editingMsg = null;
            if (_composerBanner != null) _composerBanner.Visibility = Visibility.Collapsed;
        }

        private void BeginReply(MessageRecord m)
        {
            _editingMsg = null;
            _replyingTo = m;
            var c = _store.FindContact(_selectedPeerId);
            if (_composerBanner != null)
            {
                _composerBannerTitle.Text = L10n.T("پاسخ به ", "Reply to ") + (m.FromMe ? L10n.T("خودتان", "yourself") : (c != null ? c.Name : L10n.T("مخاطب", "Contact")));
                _composerBannerSub.Text = !string.IsNullOrEmpty(m.Body) ? m.Body : (m.Kind == "image" ? L10n.T("📷 تصویر", "📷 Photo") : m.Kind == "voice" ? L10n.T("🎤 پیام صوتی", "🎤 Voice message") : m.FileName ?? "");
                _composerBanner.Visibility = Visibility.Visible;
                UiKit.AnimateFadeSlide(_composerBanner, 0, 8, 160);
            }
            if (_inputBox != null) _inputBox.Focus();
        }

        private void BeginEdit(MessageRecord m)
        {
            _replyingTo = null;
            _editingMsg = m;
            if (_composerBanner != null)
            {
                _composerBannerTitle.Text = L10n.T("ویرایش پیام", "Edit message");
                _composerBannerSub.Text = m.Body ?? "";
                _composerBanner.Visibility = Visibility.Visible;
                UiKit.AnimateFadeSlide(_composerBanner, 0, 8, 160);
            }
            if (_inputBox != null)
            {
                _inputBox.Text = m.Body ?? "";
                _inputBox.CaretIndex = _inputBox.Text.Length;
                _inputBox.Focus();
            }
        }

        private void ForwardMessage(MessageRecord m)
        {
            var target = Dialogs.ShowForwardPicker(this, _pal, _store);
            if (target == null) return;
            if ((m.Kind == "image" || m.Kind == "voice" || m.Kind == "file") && !string.IsNullOrEmpty(m.LocalPath) && File.Exists(m.LocalPath))
                _node.SendFileFast(target, m.LocalPath, m.Kind, m.Body ?? "", m.DurationSec);
            else if (!string.IsNullOrEmpty(m.Body))
                _node.SendTextFast(target, m.Body, null);
            SelectContact(target.Id);
        }

        private void SendCurrentText()
        {
            if (_inputBox == null) return;
            string txt = _inputBox.Text.Trim();
            if (txt.Length == 0 || string.IsNullOrEmpty(_selectedPeerId)) return;
            var contact = _store.FindContact(_selectedPeerId);
            if (contact == null) return;
            _inputBox.Clear();
            if (_editingMsg != null)
            {
                string eid = _editingMsg.Id;
                ClearComposerMode();
                _node.EditSentMessage(contact, eid, txt);
            }
            else
            {
                if (contact.KeyChangedWarning)
                {
                    MessageBox.Show(this, L10n.T("کلید امنیتی این مخاطب تغییر کرده است. ارسال پیام تا زمانی که در پروفایل مخاطب کلمات ایمنی را بررسی و تأیید نکنید، مسدود است.", "This contact's security key has changed. Sending is blocked until you verify Safety Words and acknowledge the change in Contact Info."), "Sotto", MessageBoxButton.OK, MessageBoxImage.Warning);
                    return;
                }
                var rep = _replyingTo;
                ClearComposerMode();
                _node.SendTextFast(contact, txt, rep);
            }
            RenderMessages();
            if (_sidebarMode == "chats") PopulateChatRowsList();
            RefreshHeader();
        }

        private void PickAndSendFile(string filter)
        {
            var contact = _store.FindContact(_selectedPeerId);
            if (contact == null) return;
            var ofd = new OpenFileDialog { Title = L10n.T("انتخاب فایل", "Choose File"), Filter = filter };
            if (ofd.ShowDialog(this) != true) return;
            string path = ofd.FileName;
            string ext = (System.IO.Path.GetExtension(path) ?? "").ToLowerInvariant();
            string kind = (ext == ".png" || ext == ".jpg" || ext == ".jpeg" || ext == ".webp" || ext == ".gif") ? "image" : "file";
            var rep = _replyingTo;
            ClearComposerMode();
            _node.SendFileFast(contact, path, kind, "", 0, rep);
            RenderMessages();
            if (_sidebarMode == "chats") PopulateChatRowsList();
        }

        private void JumpAndHighlightMessage(string msgId)
        {
            FrameworkElement el;
            if (!_msgElements.TryGetValue(msgId, out el) || el == null) return;
            el.BringIntoView();
            var b = el as Border;
            if (b != null)
            {
                var orig = b.Background;
                b.Background = ThemeManager.Alpha(Colors.DodgerBlue, 55);
                var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1400) };
                t.Tick += (s, e) => { t.Stop(); b.Background = orig; };
                t.Start();
            }
        }

        private void ShowFullImageViewer(byte[] rawBytes, string defaultName)
        {
            if (rawBytes == null || rawBytes.Length == 0) return;
            var bi = new BitmapImage();
            using (var ms = new MemoryStream(rawBytes))
            {
                bi.BeginInit(); bi.CacheOption = BitmapCacheOption.OnLoad; bi.StreamSource = ms; bi.EndInit();
            }
            var win = new Window
            {
                Title = L10n.T("نمایش تصویر", "Photo Viewer"),
                Width = 860,
                Height = 640,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Owner = this,
                Background = new SolidColorBrush(Color.FromRgb(12, 12, 14)),
                FlowDirection = L10n.IsEn ? FlowDirection.LeftToRight : FlowDirection.RightToLeft
            };
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            var bar = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(12, 10, 12, 8) };
            double zoom = 1.0;
            var img = new Image { Source = bi, Stretch = Stretch.Uniform, Margin = new Thickness(16), RenderTransformOrigin = new Point(0.5, 0.5) };
            var scale = new ScaleTransform(1.0, 1.0);
            img.RenderTransform = scale;

            var zOutBtn = new Button { Content = "−", Width = 36, Height = 32, Margin = new Thickness(4, 0, 4, 0), Background = _pal.Card, Foreground = _pal.Text, BorderBrush = _pal.Border, Cursor = Cursors.Hand };
            zOutBtn.Click += (s, e) => { zoom = Math.Max(0.5, zoom - 0.25); scale.ScaleX = zoom; scale.ScaleY = zoom; };
            var zInBtn = new Button { Content = "+", Width = 36, Height = 32, Margin = new Thickness(4, 0, 4, 0), Background = _pal.Card, Foreground = _pal.Text, BorderBrush = _pal.Border, Cursor = Cursors.Hand };
            zInBtn.Click += (s, e) => { zoom = Math.Min(3.0, zoom + 0.25); scale.ScaleX = zoom; scale.ScaleY = zoom; };
            var saveBtn = new Button { Content = L10n.T("ذخیره تصویر", "Save Photo"), Height = 32, Padding = new Thickness(14, 0, 14, 0), Margin = new Thickness(8, 0, 0, 0), Background = _pal.Accent, Foreground = Brushes.White, BorderThickness = new Thickness(0), Cursor = Cursors.Hand };
            saveBtn.Click += (s, e) =>
            {
                var sfd = new SaveFileDialog { FileName = defaultName, Filter = "JPEG Image|*.jpg|PNG Image|*.png|All Files|*.*" };
                if (sfd.ShowDialog(win) == true)
                {
                    File.WriteAllBytes(sfd.FileName, rawBytes);
                    MessageBox.Show(win, L10n.T("تصویر با موفقیت ذخیره شد.", "Photo saved successfully."), "Sotto", MessageBoxButton.OK, MessageBoxImage.Information);
                }
            };
            bar.Children.Add(zOutBtn);
            bar.Children.Add(zInBtn);
            bar.Children.Add(saveBtn);
            Grid.SetRow(bar, 0);
            root.Children.Add(bar);

            var sv = new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Content = img };
            Grid.SetRow(sv, 1);
            root.Children.Add(sv);
            win.Content = root;
            win.ShowDialog();
        }

        private void StartVoiceRecordingUi()
        {
            var contact = _store.FindContact(_selectedPeerId);
            if (contact == null) return;
            if (_audio.StartVoiceRecording())
            {
                _voiceRecStart = DateTime.UtcNow;
                if (_voiceRecTimerLbl != null) _voiceRecTimerLbl.Text = "00:00";
                if (_composerInputPill != null) _composerInputPill.Visibility = Visibility.Collapsed;
                if (_voiceRecBar != null)
                {
                    _voiceRecBar.Visibility = Visibility.Visible;
                    UiKit.AnimateBubblePop(_voiceRecBar, new Point(0.5, 0.5), 8, 200);
                }
                _voiceRecTimer.Start();
            }
        }

        private void UpdateVoiceRecTimer()
        {
            if (!_audio.IsRecording) { _voiceRecTimer.Stop(); return; }
            var ts = DateTime.UtcNow - _voiceRecStart;
            if (_voiceRecTimerLbl != null) _voiceRecTimerLbl.Text = string.Format("{0:00}:{1:00}", (int)ts.TotalMinutes, ts.Seconds);
        }

        private void CancelVoiceRecordingUi()
        {
            _voiceRecTimer.Stop();
            int dummy;
            if (_audio.IsRecording) _audio.StopVoiceRecordingWav(out dummy);
            if (_voiceRecBar != null) _voiceRecBar.Visibility = Visibility.Collapsed;
            if (_composerInputPill != null) _composerInputPill.Visibility = Visibility.Visible;
        }

        private void FinishVoiceRecordingUi()
        {
            _voiceRecTimer.Stop();
            var contact = _store.FindContact(_selectedPeerId);
            int dur = 0;
            byte[] wav = _audio.IsRecording ? _audio.StopVoiceRecordingWav(out dur) : new byte[0];
            if (_voiceRecBar != null) _voiceRecBar.Visibility = Visibility.Collapsed;
            if (_composerInputPill != null) _composerInputPill.Visibility = Visibility.Visible;
            if (contact != null && wav.Length > 44)
            {
                string tmpWav = _store.SaveMediaFile("voice.wav", wav);
                _node.SendFileFast(contact, tmpWav, "voice", "", Math.Max(1, dur));
                RenderMessages();
                if (_sidebarMode == "chats") PopulateChatRowsList();
            }
        }

        private void HandleIncomingMessage(MessageRecord m)
        {
            var sender = _store.FindContact(m.PeerId);
            if (m.PeerId == _selectedPeerId && IsVisible && WindowState != WindowState.Minimized)
            {
                if (sender != null && sender.Unread > 0) { sender.Unread = 0; _store.Save(); }
                RenderMessages();
            }
            else if (m.PeerId == _selectedPeerId)
            {
                RenderMessages();
            }
            RefreshSidebarContent(false);
            RefreshHeader();
            if ((!IsActive || !IsVisible || WindowState == WindowState.Minimized || m.PeerId != _selectedPeerId) && (sender == null || !sender.Muted))
            {
                string nm = sender != null ? sender.Name : L10n.T("پیام جدید", "New message");
                string body = m.Kind == "text" ? m.Body : (m.Kind == "voice" ? L10n.T("پیام صوتی", "Voice message") : m.Kind == "image" ? L10n.T("تصویر", "Photo") : L10n.T("فایل", "File"));
                ShowDesktopToastNotification(m.PeerId, nm, body);
                ShowTrayBalloon(nm, body);
            }
        }

        /* ==================== LOCK, ONBOARDING & CALL OVERLAY ==================== */

        private Border BuildCallOverlay()
        {
            var ov = new Border { Background = new SolidColorBrush(Color.FromArgb(228, 16, 18, 18)), Visibility = Visibility.Collapsed };
            var card = new Border
            {
                Width = 370,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(32),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Effect = UiKit.MenuShadow(true)
            };
            var sp = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };

            var shRow = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 18) };
            shRow.Children.Add(new Border { Child = Icons.Svg("lock", 13, _pal.Muted), Margin = new Thickness(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center });
            shRow.Children.Add(new TextBlock { Text = L10n.T("تماس امن مستقیم", "Direct Secure Call"), Foreground = _pal.Muted, FontSize = 12 });
            sp.Children.Add(shRow);

            var halo = new Border { Width = 88, Height = 88, CornerRadius = new CornerRadius(44), Background = _pal.AccentSoft, Padding = new Thickness(10), Margin = new Thickness(0, 0, 0, 16) };
            var core = new Border { CornerRadius = new CornerRadius(34), Background = _pal.Accent };
            core.Child = Icons.Svg("phone", 30, Brushes.White);
            halo.Child = core;
            sp.Children.Add(halo);

            _callNameLbl = new TextBlock { FontSize = 21, FontWeight = FontWeights.Bold, Foreground = _pal.Text, HorizontalAlignment = HorizontalAlignment.Center };
            _callStatusLbl = new TextBlock { FontSize = 13.5, Foreground = _pal.Muted, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 26) };
            sp.Children.Add(_callNameLbl);
            sp.Children.Add(_callStatusLbl);

            _callButtons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center };
            sp.Children.Add(_callButtons);
            card.Child = sp;
            ov.Child = card;
            return ov;
        }

        // Strict Allowlist: ONLY known safe media/document formats open directly; all others open in Explorer
        private static readonly HashSet<string> SafeDirectExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp",
            ".mp3", ".wav", ".m4a", ".ogg", ".flac",
            ".mp4", ".mkv", ".webm", ".mov",
            ".pdf", ".txt", ".csv"
        };

        private void OpenReceivedFileSafely(string localPath)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(localPath) || !File.Exists(localPath)) return;
                string logicalName = localPath.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)
                    ? localPath.Substring(0, localPath.Length - 5)
                    : localPath;
                string ext = System.IO.Path.GetExtension(logicalName) ?? "";
                if (!SafeDirectExtensions.Contains(ext))
                {
                    Process.Start("explorer.exe", "/select,\"" + localPath + "\"");
                    return;
                }
                string openTarget = localPath.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)
                    ? _store.MaterializeTempMedia(localPath, System.IO.Path.GetFileName(logicalName))
                    : localPath;
                if (!string.IsNullOrEmpty(openTarget) && File.Exists(openTarget))
                    Process.Start(new ProcessStartInfo(openTarget) { UseShellExecute = true });
            }
            catch { }
        }

        private void ShowVaultErrorOverlay()
        {
            _lockOverlay.Background = _pal.Bg;
            var card = new Border
            {
                Width = 420,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(18),
                Padding = new Thickness(28),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            };
            var sp = new StackPanel();
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T("خطا در باز کردن کلید خزانه", "Vault Key Error"),
                FontSize = 18,
                FontWeight = FontWeights.Bold,
                Foreground = _pal.Danger,
                Margin = new Thickness(0, 0, 0, 10)
            });
            sp.Children.Add(new TextBlock
            {
                Text = L10n.T(
                    "کلید رمزنگاری این دستگاه با خزانه هم‌خوانی ندارد. برای جلوگیری از از بین رفتن اطلاعات، هیچ فایلی تغییر یا بازنویسی نشد.",
                    "This device's key does not match the vault. No files were modified or overwritten."),
                FontSize = 13.5,
                Foreground = _pal.Text,
                TextWrapping = TextWrapping.Wrap,
                LineHeight = 22,
                Margin = new Thickness(0, 0, 0, 18)
            });
            var resetBtn = UiKit.MakePillButton(_pal, L10n.T("نگهداری بکاپ قدیمی و ساخت حساب جدید", "Backup old vault & start fresh"), "refresh", true, (s, e) =>
            {
                if (_store.BackupAndResetCorruptVault())
                {
                    _lockOverlay.Visibility = Visibility.Collapsed;
                    ShowOnboarding();
                }
            }, 20);
            resetBtn.Margin = new Thickness(0, 0, 0, 10);
            var exitBtn = UiKit.MakePillButton(_pal, L10n.T("بستن برنامه", "Exit"), "close", false, (s, e) =>
            {
                _allowRealClose = true;
                Close();
            }, 20);
            sp.Children.Add(resetBtn);
            sp.Children.Add(exitBtn);
            card.Child = sp;
            _lockOverlay.Child = card;
            _lockOverlay.Visibility = Visibility.Visible;
        }

        private int _pinFailCount;
        private DateTime _pinLockUntilUtc = DateTime.MinValue;

        private void ShowLockScreen()
        {
            var card = new Border
            {
                Width = 360,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(28),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Effect = UiKit.MenuShadow(true)
            };
            var sp = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
            var iconRing = new Border { Width = 60, Height = 60, CornerRadius = new CornerRadius(30), Background = _pal.AccentSoft, Margin = new Thickness(0, 0, 0, 14) };
            iconRing.Child = Icons.Svg("lock", 26, _pal.Accent);
            sp.Children.Add(iconRing);
            sp.Children.Add(new TextBlock { Text = L10n.T("سوتو قفل است", "Sotto is locked"), FontSize = 18.5, FontWeight = FontWeights.Bold, Foreground = _pal.Text, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 8) });

            bool hasPin = _store.HasLockPin;
            PasswordBox pb = null;
            var err = new TextBlock { Foreground = _pal.Danger, FontSize = 12, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 8, 0, 0) };
            if (hasPin)
            {
                sp.Children.Add(new TextBlock { Text = L10n.T("رمز عبور خود را وارد نمایید:", "Enter your passcode:"), Foreground = _pal.Muted, FontSize = 12.5, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 12) });
                var pbWrap = new Border { Background = _pal.Card, BorderBrush = _pal.Border, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(16), Padding = new Thickness(12, 8, 12, 8), Width = 240, Margin = new Thickness(0, 0, 0, 14) };
                pb = new PasswordBox { Background = Brushes.Transparent, Foreground = _pal.Text, CaretBrush = _pal.Accent, BorderThickness = new Thickness(0), FontSize = 14 };
                pbWrap.Child = pb;
                sp.Children.Add(pbWrap);
            }
            Action unlock = () =>
            {
                if (hasPin && pb != null)
                {
                    if (DateTime.UtcNow < _pinLockUntilUtc)
                    {
                        int rem = (int)Math.Ceiling((_pinLockUntilUtc - DateTime.UtcNow).TotalSeconds);
                        err.Text = L10n.T("لطفاً " + rem + " ثانیه صبر کنید", "Please wait " + rem + "s");
                        return;
                    }
                    int pinRes = _store.CheckPinOrWipe(pb.Password);
                    if (pinRes == 2)
                    {
                        // Item 23: Silent immediate emergency wipe — zero confirmation, zero trace!
                        pb.Clear();
                        _pinFailCount = 0;
                        _selectedPeerId = null;
                        _node.ActiveChatPeerId = null;
                        _store.ExecuteEmergencyWipe();
                        _lockOverlay.Visibility = Visibility.Collapsed;
                        PopulateChatRowsList();
                        ShowOnboarding();
                        return;
                    }
                    if (pinRes != 1)
                    {
                        _pinFailCount++;
                        if (_pinFailCount >= 5) { _pinLockUntilUtc = DateTime.UtcNow.AddSeconds(30); _pinFailCount = 0; }
                        err.Text = L10n.T("رمز عبور نادرست است", "Incorrect passcode");
                        pb.Clear();
                        return;
                    }
                    _pinFailCount = 0;
                }
                _lockOverlay.Visibility = Visibility.Collapsed;
            };
            if (pb != null) pb.KeyDown += (s, e) => { if (e.Key == Key.Enter) unlock(); };
            var uBtn = UiKit.MakePillButton(_pal, L10n.T("باز کردن قفل", "Unlock"), "lock", true, (s, e) => unlock(), 22);
            uBtn.Width = 240;
            sp.Children.Add(uBtn);
            sp.Children.Add(err);
            card.Child = sp;
            _lockOverlay.Child = card;
            _lockOverlay.Visibility = Visibility.Visible;
            UiKit.AnimateBubblePop(card, new Point(0.5, 0.5), 16, 230);
            if (pb != null) pb.Focus();
        }

        private void ShowOnboarding()
        {
            _onboardingOverlay.Background = _pal.Bg;
            var card = new Border
            {
                Width = 420,
                Background = _pal.Elevated,
                BorderBrush = _pal.Border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(24),
                Padding = new Thickness(34),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center,
                Effect = UiKit.MenuShadow(_pal.IsDark)
            };
            var sp = new StackPanel();
            var gemWrap = new Border { HorizontalAlignment = HorizontalAlignment.Center };
            gemWrap.Child = Icons.ObsidianGem(72);
            sp.Children.Add(gemWrap);
            sp.Children.Add(new TextBlock { Text = L10n.T("به سوتو خوش آمدید", "Welcome to Sotto"), FontSize = 22, FontWeight = FontWeights.Bold, Foreground = _pal.Text, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 16, 0, 8) });
            sp.Children.Add(new TextBlock { Text = L10n.T("برای شروع گفتگو، نام نمایشی خود را وارد فرمایید:", "Enter your display name to get started:"), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Foreground = _pal.Muted, FontSize = 13.5, LineHeight = 22, Margin = new Thickness(0, 0, 0, 20) });

            TextBox nameBox;
            var wrap = UiKit.MakeModernInput(_pal, L10n.T("نام نمایشی شما", "Your display name"), false, out nameBox, 18);
            nameBox.Text = Environment.UserName;
            wrap.Margin = new Thickness(0, 0, 0, 18);
            sp.Children.Add(wrap);

            Action go = () =>
            {
                _store.InitIdentity(nameBox.Text);
                _onboardingOverlay.Visibility = Visibility.Collapsed;
                _node.Start(_store.Prefs.ListenPort, true);
                RefreshSidebarContent(false);
            };
            nameBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) go(); };
            var startBtn = UiKit.MakePillButton(_pal, L10n.T("ادامه و شروع", "Continue"), "check", true, (s, e) => go(), 22);
            startBtn.Height = 44;
            sp.Children.Add(startBtn);

            card.Child = sp;
            _onboardingOverlay.Child = card;
            _onboardingOverlay.Visibility = Visibility.Visible;
            UiKit.AnimateBubblePop(card, new Point(0.5, 0.5), 18, 250);
            nameBox.Focus();
        }

        private void StartOutgoingCall()
        {
            var c = _store.FindContact(_selectedPeerId);
            if (c == null || c.IsSelf) return;
            _callPeerId = c.Id; _callPeerName = c.Name; _callId = Guid.NewGuid().ToString("N"); _callActive = false;
            ShowCallOverlay(c.Name, L10n.T("در حال زنگ خوردن...", "Ringing..."), false);
            ThreadPool.QueueUserWorkItem(_ =>
            {
                bool ok = _node.SendCallSignal(c, "ring", _callId);
                if (!ok)
                {
                    Dispatcher.BeginInvoke(new Action(() =>
                    {
                        EndCallUi();
                        ShowWdsConfirmModal(L10n.T("عدم برقراری تماس", "Call Unavailable"), L10n.T("امکان برقراری تماس مستقیم با مخاطب در این لحظه وجود ندارد.", "Unable to establish a direct call with this contact right now."), L10n.T("متوجه شدم", "OK"), false, null);
                    }));
                }
            });
        }

        private void HandleCallSignal(CallEventArgs ev)
        {
            if (ev.Action == "ring")
            {
                if (!IsVisible || WindowState == WindowState.Minimized) RestoreFromTray();
                _callPeerId = ev.PeerId; _callPeerName = ev.PeerName; _callId = ev.CallId; _callActive = false;
                ShowCallOverlay(ev.PeerName, L10n.T("تماس صوتی ورودی...", "Incoming voice call..."), true);
                if (!IsActive || !IsVisible || WindowState == WindowState.Minimized)
                {
                    ShowDesktopToastNotification(ev.PeerId, L10n.T("تماس صوتی ورودی", "Incoming voice call"), ev.PeerName);
                    ShowTrayBalloon(L10n.T("تماس صوتی ورودی", "Incoming voice call"), ev.PeerName);
                }
            }
            else if (ev.Action == "accept" && ev.CallId == _callId) BeginLiveCallAudio();
            else if (ev.Action == "reject" || ev.Action == "end") EndCallUi();
        }

        private void BeginLiveCallAudio()
        {
            var c = _store.FindContact(_callPeerId);
            if (c == null) { EndCallUi(); return; }
            _callActive = true; _callStart = DateTime.Now;
            _node.SetActiveCall(c.Id, _callId, Pc3Engine.FromHex(c.PubHex));
            _audio.StartCallAudio(pcm => _node.SendCallAudioPcm(pcm));
            ShowCallOverlay(_callPeerName, "00:00", false);
            _callTimer.Start();
        }

        private void UpdateCallTimer()
        {
            if (!_callActive) return;
            var ts = DateTime.Now - _callStart;
            _callStatusLbl.Text = string.Format("{0:00}:{1:00}", (int)ts.TotalMinutes, ts.Seconds);
        }

        private void ShowCallOverlay(string name, string status, bool incoming)
        {
            _callNameLbl.Text = name; _callStatusLbl.Text = status;
            _callButtons.Children.Clear();
            if (incoming)
            {
                var acc = UiKit.MakePillButton(_pal, L10n.T("پاسخ", "Answer"), "phone", true, (s, e) =>
                {
                    var c = _store.FindContact(_callPeerId);
                    string cidCopy = _callId;
                    BeginLiveCallAudio();
                    if (c != null) ThreadPool.QueueUserWorkItem(_ => _node.SendCallSignal(c, "accept", cidCopy));
                }, 22);
                acc.Background = _pal.Ok; acc.BorderBrush = _pal.Ok; acc.Margin = new Thickness(6);
                _callButtons.Children.Add(acc);
            }
            else if (_callActive)
            {
                var mute = UiKit.MakePillButton(_pal, _audio.IsMuted ? L10n.T("میکروفون بسته", "Unmute") : L10n.T("بی‌صدا", "Mute"), _audio.IsMuted ? "micOff" : "mic", false, (s, e) =>
                {
                    _audio.IsMuted = !_audio.IsMuted;
                    ShowCallOverlay(_callPeerName, _callStatusLbl.Text, false);
                }, 22);
                mute.Margin = new Thickness(6);
                _callButtons.Children.Add(mute);
            }
            var end = UiKit.MakePillButton(_pal, incoming ? L10n.T("رد تماس", "Decline") : L10n.T("قطع تماس", "End Call"), "phoneOff", true, (s, e) =>
            {
                var c = _store.FindContact(_callPeerId);
                string cidCopy = _callId;
                string actCopy = incoming ? "reject" : "end";
                EndCallUi();
                if (c != null) ThreadPool.QueueUserWorkItem(_ => _node.SendCallSignal(c, actCopy, cidCopy));
            }, 22);
            end.Background = _pal.Danger; end.BorderBrush = _pal.Danger; end.Margin = new Thickness(6);
            _callButtons.Children.Add(end);
            _callOverlay.Visibility = Visibility.Visible;
        }

        private void EndCallUi()
        {
            _callTimer.Stop(); _callActive = false;
            _audio.StopCallAudio(); _node.ClearActiveCall();
            _callOverlay.Visibility = Visibility.Collapsed;
        }

        private static string FormatChatListTime(long tsSec)
        {
            if (tsSec <= 0) return "";
            var dt = DateTimeOffset.FromUnixTimeSeconds(tsSec).ToLocalTime();
            if (dt.Date == DateTime.Today) return dt.ToString("HH:mm");
            if (dt.Date == DateTime.Today.AddDays(-1)) return L10n.T("دیروز", "Yesterday");
            return dt.ToString("MM/dd");
        }

        private static string FormatSize(long bytes)
        {
            if (bytes < 1024) return bytes + " B";
            if (bytes < 1024 * 1024) return (bytes / 1024.0).ToString("0.0") + " KB";
            return (bytes / (1024.0 * 1024.0)).ToString("0.0") + " MB";
        }
    }
}
