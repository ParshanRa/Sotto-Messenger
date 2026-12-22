using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using Sotto.Audio;
using Sotto.Crypto;
using Sotto.Data;
using Sotto.Net;

namespace Sotto.UI
{
    public static class Dialogs
    {
        private static Window CreateModal(Window owner, ThemePalette pal, string title, double w, double h, out StackPanel bodyOut)
        {
            var win = new Window
            {
                Title = title,
                Owner = owner,
                Width = w,
                Height = h,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                ResizeMode = ResizeMode.NoResize,
                WindowStyle = WindowStyle.None,
                AllowsTransparency = false,
                Background = pal.Elevated,
                Foreground = pal.Text,
                FlowDirection = L10n.IsEn ? FlowDirection.LeftToRight : FlowDirection.RightToLeft,
                FontFamily = ThemeManager.MainFont
            };
            UiKit.AttachModernChrome(win);
            win.SourceInitialized += (s, e) => ThemeManager.ApplyDarkTitleBar(win, pal.IsDark);
            win.KeyDown += (s, e) => { if (e.Key == Key.Escape) win.Close(); };

            var frame = new Border
            {
                BorderBrush = pal.Border,
                BorderThickness = new Thickness(1),
                Background = pal.Elevated
            };
            var dock = new DockPanel();

            var hdr = new Border
            {
                Height = 52,
                Background = pal.Header,
                BorderBrush = pal.BorderSoft,
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(14, 0, 18, 0)
            };
            var hDock = new DockPanel();
            var closeBtn = UiKit.MakeCircleIconButton(pal, "close", L10n.T("بستن", "Close"), 32, 13, false, (s, e) => win.Close());
            System.Windows.Shell.WindowChrome.SetIsHitTestVisibleInChrome(closeBtn, true);
            DockPanel.SetDock(closeBtn, Dock.Left);
            hDock.Children.Add(closeBtn);
            hDock.Children.Add(new TextBlock
            {
                Text = title,
                Foreground = pal.Text,
                FontSize = 15.5,
                FontWeight = FontWeights.Bold,
                VerticalAlignment = VerticalAlignment.Center
            });
            hdr.Child = hDock;
            DockPanel.SetDock(hdr, Dock.Top);
            dock.Children.Add(hdr);

            var scroll = UiKit.MakeSlimScrollViewer(pal);
            var body = new StackPanel { Margin = new Thickness(22, 18, 22, 22) };
            scroll.Content = body;
            dock.Children.Add(scroll);

            frame.Child = dock;
            win.Content = frame;
            win.Loaded += (s, e) => UiKit.AnimateBubblePop(body, new Point(0.5, 0.25), 14, 240);
            bodyOut = body;
            return win;
        }

        private static BitmapImage BytesToBitmap(byte[] png)
        {
            var bi = new BitmapImage();
            using (var ms = new MemoryStream(png))
            {
                bi.BeginInit();
                bi.CacheOption = BitmapCacheOption.OnLoad;
                bi.StreamSource = ms;
                bi.EndInit();
                bi.Freeze();
            }
            return bi;
        }

        /// <summary>
        /// Clean 3-tab 2026 WDS Add Contact Dialog (QR/Short ID, Nearby Wi-Fi, Acoustic Chime — NO Stego/Ghazal, ZERO jargon!).
        /// </summary>
        public static ContactRecord ShowConnectHub(Window owner, ThemePalette pal, LocalStore store, PeerNode node, WinAudio audio, string initialTab = "qr")
        {
            ContactRecord created = null;
            StackPanel sp;
            var win = CreateModal(owner, pal, L10n.T("افزودن مخاطب", "Add Contact"), 520, 535, out sp);

            bool oneTimeMode = false;
            bool lanOnlyMode = false;
            string activeTab = string.IsNullOrEmpty(initialTab) ? "qr" : initialTab;
            bool listeningAcoustic = false;
            var listenBuf = new MemoryStream();
            var listenLock = new object();

            win.Closed += (s, e) =>
            {
                if (listeningAcoustic) { listeningAcoustic = false; audio.StopAcousticListen(); }
            };

            var tabPillBar = new Border
            {
                Background = pal.Card,
                CornerRadius = new CornerRadius(22),
                Padding = new Thickness(4),
                Margin = new Thickness(0, 0, 0, 16)
            };
            var tabGrid = new Grid();
            tabGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tabGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tabGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            tabPillBar.Child = tabGrid;

            var contentHost = new StackPanel();
            var statusLbl = new TextBlock { Foreground = pal.Muted, FontSize = 12.5, Margin = new Thickness(0, 10, 0, 0), TextWrapping = TextWrapping.Wrap };

            Action<string> connectFromInvite = (rawInvite) =>
            {
                string trimmed = (rawInvite ?? "").Trim();
                if (trimmed.Length == 0)
                {
                    statusLbl.Foreground = pal.Danger;
                    statusLbl.Text = L10n.T("لطفاً شناسه یا نشانی مخاطب را وارد فرمایید.", "Please enter a contact ID or address.");
                    return;
                }
                statusLbl.Foreground = pal.Accent;
                statusLbl.Text = L10n.T("در حال برقراری اتصال...", "Connecting...");
                ThreadPool.QueueUserWorkItem(_ =>
                {
                    string err;
                    var res = node.ConnectByAddress(trimmed, out err);
                    win.Dispatcher.BeginInvoke(new Action(() =>
                    {
                        if (res != null) { created = res; win.Close(); }
                        else { statusLbl.Foreground = pal.Danger; statusLbl.Text = err; }
                    }));
                });
            };

            Action renderTab = null;
            Action renderTabBar = () =>
            {
                tabGrid.Children.Clear();
                string[][] tabs = new string[][]
                {
                    new[] { "qr", L10n.T("کد QR و شناسه", "QR & ID") },
                    new[] { "radar", L10n.T("اطراف من", "Nearby") },
                    new[] { "sound", L10n.T("نغمهٔ صوتی", "Sound Chime") }
                };
                for (int i = 0; i < tabs.Length; i++)
                {
                    string tid = tabs[i][0], tlbl = tabs[i][1];
                    bool active = activeTab == tid;
                    var btn = new Button
                    {
                        Content = tlbl,
                        FontFamily = ThemeManager.MainFont,
                        FontSize = 13,
                        FontWeight = active ? FontWeights.Bold : FontWeights.Medium,
                        Foreground = active ? Brushes.White : (Brush)pal.Muted,
                        Background = active ? (Brush)pal.Accent : Brushes.Transparent,
                        BorderThickness = new Thickness(0),
                        Height = 34,
                        Cursor = Cursors.Hand,
                        Template = UiKit.RoundedButtonTemplate(17)
                    };
                    btn.Click += (s, e) =>
                    {
                        if (listeningAcoustic) { listeningAcoustic = false; audio.StopAcousticListen(); }
                        activeTab = tid;
                        statusLbl.Text = "";
                        renderTab();
                    };
                    Grid.SetColumn(btn, i);
                    tabGrid.Children.Add(btn);
                }
            };

            renderTab = () =>
            {
                renderTabBar();
                contentHost.Children.Clear();

                if (activeTab == "qr")
                {
                    string inviteLink = node.CreateInviteLink(oneTimeMode, lanOnlyMode);
                    var topCard = new Border
                    {
                        Background = pal.Card,
                        BorderBrush = pal.Border,
                        BorderThickness = new Thickness(1),
                        CornerRadius = new CornerRadius(18),
                        Padding = new Thickness(16),
                        Margin = new Thickness(0, 0, 0, 16)
                    };
                    var row = new DockPanel();

                    try
                    {
                        byte[] qrPng = QrGen.RenderPng(inviteLink, 156);
                        var qrBox = new Border
                        {
                            Background = Brushes.White,
                            CornerRadius = new CornerRadius(14),
                            Padding = new Thickness(7),
                            Margin = new Thickness(16, 0, 0, 0),
                            VerticalAlignment = VerticalAlignment.Center
                        };
                        qrBox.Child = new Image { Source = BytesToBitmap(qrPng), Width = 134, Height = 134 };
                        DockPanel.SetDock(qrBox, Dock.Left);
                        row.Children.Add(qrBox);
                    }
                    catch { }

                    var right = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                    var modeRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
                    var mInet = UiKit.MakePillButton(pal, L10n.T("اینترنتی و خودکار", "Internet & Auto"), "network", !lanOnlyMode, (s, e) => { lanOnlyMode = false; renderTab(); }, 16);
                    mInet.Padding = new Thickness(11, 5, 11, 5);
                    mInet.Margin = new Thickness(0, 0, 6, 0);
                    var mLan = UiKit.MakePillButton(pal, L10n.T("شبکهٔ محلی", "Local Wi-Fi"), "wifi", lanOnlyMode, (s, e) => { lanOnlyMode = true; renderTab(); }, 16);
                    mLan.Padding = new Thickness(11, 5, 11, 5);
                    modeRow.Children.Add(mInet);
                    modeRow.Children.Add(mLan);
                    right.Children.Add(modeRow);

                    right.Children.Add(new TextBlock
                    {
                        Text = inviteLink,
                        Foreground = pal.Accent,
                        FontSize = 13.5,
                        FontWeight = FontWeights.Bold,
                        FlowDirection = FlowDirection.LeftToRight,
                        TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(0, 2, 0, 6)
                    });
                    right.Children.Add(UiKit.MakeToggleRow(pal, L10n.T("کد یک‌بارمصرف", "One-time code"), L10n.T("پس از یک اتصال منقضی شود", "Expires after a single connection"), oneTimeMode, v => { oneTimeMode = v; renderTab(); }));

                    var cpRow = new WrapPanel { Margin = new Thickness(0, 6, 0, 0) };
                    var cpBtn = UiKit.MakePillButton(pal, L10n.T("کپی شناسهٔ من", "Copy my ID"), "copy", true, (s, e) =>
                    {
                        try { Clipboard.SetText(inviteLink); statusLbl.Foreground = pal.Ok; statusLbl.Text = L10n.T("شناسهٔ دعوت کپی شد ✓", "Invite ID copied ✓"); } catch { }
                    }, 18);
                    cpBtn.Margin = new Thickness(0, 0, 6, 4);
                    var refBtn = UiKit.MakePillButton(pal, L10n.T("تازه‌سازی", "Refresh"), "refresh", false, (s, e) => renderTab(), 18);
                    refBtn.Margin = new Thickness(0, 0, 6, 4);
                    cpRow.Children.Add(cpBtn);
                    cpRow.Children.Add(refBtn);
                    right.Children.Add(cpRow);
                    row.Children.Add(right);
                    topCard.Child = row;
                    contentHost.Children.Add(topCard);

                    contentHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("شناسهٔ کوتاه مخاطب را وارد کنید:", "Enter contact's short ID:"),
                        Foreground = pal.Text,
                        FontSize = 13.5,
                        FontWeight = FontWeights.SemiBold,
                        Margin = new Thickness(0, 0, 0, 7)
                    });
                    TextBox addrBox;
                    var addrWrap = UiKit.MakeModernInput(pal, "OBS-...", false, out addrBox, 18);
                    addrBox.FlowDirection = FlowDirection.LeftToRight;
                    addrBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) connectFromInvite(addrBox.Text); };
                    contentHost.Children.Add(addrWrap);

                    var bRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 12, 0, 0) };
                    bRow.Children.Add(UiKit.MakePillButton(pal, L10n.T("اتصال و شروع گفتگو", "Connect & Start Chat"), "link", true, (s, e) => connectFromInvite(addrBox.Text), 20));
                    contentHost.Children.Add(bRow);
                }
                else if (activeTab == "radar")
                {
                    node.TriggerDiscoveryBurst();
                    var list = node.GetNearbyPeers();
                    contentHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("دستگاه‌های هم‌شبکه در وای‌فای", "Nearby devices on Wi-Fi"),
                        Foreground = pal.Text,
                        FontSize = 14.5,
                        FontWeight = FontWeights.Bold,
                        Margin = new Thickness(0, 0, 0, 6)
                    });
                    contentHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("دستگاه‌هایی که در همان شبکهٔ وای‌فای یا محلی فعال هستند به صورت خودکار نمایش داده می‌شوند:", "Devices active on the same Wi-Fi or local network appear automatically:"),
                        Foreground = pal.Muted,
                        FontSize = 12.5,
                        TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(0, 0, 0, 14)
                    });

                    if (list.Count == 0)
                    {
                        var empty = new Border
                        {
                            Background = pal.Card,
                            BorderBrush = pal.Border,
                            BorderThickness = new Thickness(1),
                            CornerRadius = new CornerRadius(18),
                            Padding = new Thickness(28),
                            Margin = new Thickness(0, 0, 0, 12)
                        };
                        var esp = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center };
                        esp.Children.Add(Icons.Svg("wifi", 34, pal.Accent));
                        esp.Children.Add(new TextBlock { Text = L10n.T("در حال جستجوی دستگاه‌های نزدیک...", "Searching for nearby devices..."), Foreground = pal.Muted, FontSize = 13, Margin = new Thickness(0, 10, 0, 0) });
                        empty.Child = esp;
                        contentHost.Children.Add(empty);
                    }
                    else
                    {
                        for (int i = 0; i < list.Count; i++)
                        {
                            DiscoveredPeer dp = list[i];
                            var item = new Border
                            {
                                Background = pal.Card,
                                BorderBrush = pal.Border,
                                BorderThickness = new Thickness(1),
                                CornerRadius = new CornerRadius(14),
                                Padding = new Thickness(14, 10, 14, 10),
                                Margin = new Thickness(0, 0, 0, 8),
                                Cursor = Cursors.Hand
                            };
                            var d = new DockPanel();
                            var sub = new TextBlock { Text = L10n.T("آمادهٔ اتصال", "Ready to connect"), Foreground = pal.Ok, FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
                            DockPanel.SetDock(sub, Dock.Left);
                            d.Children.Add(sub);
                            d.Children.Add(new TextBlock { Text = dp.Name, Foreground = pal.Text, FontSize = 14.5, FontWeight = FontWeights.SemiBold });
                            item.Child = d;
                            item.MouseEnter += (s, e) => item.Background = pal.CardHover;
                            item.MouseLeave += (s, e) => item.Background = pal.Card;
                            item.MouseLeftButtonUp += (s, e) =>
                            {
                                created = store.UpsertContact(Pc3Engine.FromHex(dp.PubHex), dp.Name, dp.Port, new List<string> { dp.Ip });
                                node.PingContactAsync(created);
                                win.Close();
                            };
                            contentHost.Children.Add(item);
                        }
                    }
                    contentHost.Children.Add(UiKit.MakePillButton(pal, L10n.T("جستجوی مجدد", "Search again"), "refresh", false, (s, e) => renderTab(), 18));
                }
                else
                {
                    contentHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("اتصال با نغمهٔ صوتی", "Connect via Sound Chime"),
                        Foreground = pal.Text,
                        FontSize = 14.5,
                        FontWeight = FontWeights.Bold,
                        Margin = new Thickness(0, 0, 0, 6)
                    });
                    contentHost.Children.Add(new TextBlock
                    {
                        Text = L10n.T("دو دستگاه را نزدیک یکدیگر قرار دهید؛ یکی نغمه را پخش کند و دیگری گوش دهد (یا فایل WAV نغمه را انتخاب کنید).", "Place both devices close together; one plays the chime and the other listens (or choose a WAV file)."),
                        Foreground = pal.Muted,
                        FontSize = 12.5,
                        TextWrapping = TextWrapping.Wrap,
                        LineHeight = 21,
                        Margin = new Thickness(0, 0, 0, 14)
                    });

                    var card = new Border
                    {
                        Background = pal.Card,
                        BorderBrush = pal.Border,
                        BorderThickness = new Thickness(1),
                        CornerRadius = new CornerRadius(18),
                        Padding = new Thickness(16)
                    };
                    var row = new WrapPanel();

                    var playBtn = UiKit.MakePillButton(pal, L10n.T("پخش نغمهٔ من", "Play my chime"), "play", true, (s, e) =>
                    {
                        string inv = node.CreateInviteLink(oneTimeMode);
                        byte[] wav = AcousticChime.EncodeToWav(inv);
                        audio.PlayWavBytes(wav);
                        statusLbl.Foreground = pal.Ok;
                        statusLbl.Text = L10n.T("در حال پخش نغمهٔ اتصال...", "Playing connection chime...");
                    }, 18);
                    playBtn.Margin = new Thickness(0, 0, 8, 8);

                    var listenBtn = UiKit.MakePillButton(pal, listeningAcoustic ? L10n.T("توقف شنیدن", "Stop listening") : L10n.T("شنیدن نغمه با میکروفون", "Listen with microphone"), "mic", false, (s, e) =>
                    {
                        if (!listeningAcoustic)
                        {
                            lock (listenLock) { listenBuf = new MemoryStream(); }
                            if (audio.StartAcousticListen(chunk =>
                            {
                                byte[] snap;
                                lock (listenLock)
                                {
                                    listenBuf.Write(chunk, 0, chunk.Length);
                                    if (listenBuf.Length < 48000) return;
                                    snap = listenBuf.ToArray();
                                    if (listenBuf.Length > 320000) listenBuf = new MemoryStream();
                                }
                                string found = AcousticChime.DecodeFromPcm(snap);
                                if (found != null)
                                {
                                    listeningAcoustic = false;
                                    audio.StopAcousticListen();
                                    win.Dispatcher.BeginInvoke(new Action(() =>
                                    {
                                        statusLbl.Foreground = pal.Ok;
                                        statusLbl.Text = L10n.T("نغمه دریافت شد؛ در حال اتصال...", "Chime detected; connecting...");
                                        connectFromInvite(found);
                                    }));
                                }
                            }))
                            {
                                listeningAcoustic = true;
                                statusLbl.Foreground = pal.Accent;
                                statusLbl.Text = L10n.T("در حال شنیدن نغمه...", "Listening for chime...");
                                renderTab();
                            }
                            else { statusLbl.Foreground = pal.Danger; statusLbl.Text = L10n.T("میکروفون در دسترس نیست.", "Microphone is unavailable."); }
                        }
                        else
                        {
                            listeningAcoustic = false;
                            audio.StopAcousticListen();
                            statusLbl.Text = "";
                            renderTab();
                        }
                    }, 18);
                    listenBtn.Margin = new Thickness(0, 0, 8, 8);

                    var saveWavBtn = UiKit.MakePillButton(pal, L10n.T("ذخیرهٔ فایل WAV", "Save WAV file"), "file", false, (s, e) =>
                    {
                        var sfd = new SaveFileDialog { Filter = "WAV Audio|*.wav", FileName = "sotto-invite.wav" };
                        if (sfd.ShowDialog(win) == true)
                        {
                            File.WriteAllBytes(sfd.FileName, AcousticChime.EncodeToWav(node.CreateInviteLink(oneTimeMode)));
                            statusLbl.Foreground = pal.Ok;
                            statusLbl.Text = L10n.T("فایل نغمه ذخیره شد ✓", "Chime WAV file saved ✓");
                        }
                    }, 18);
                    saveWavBtn.Margin = new Thickness(0, 0, 8, 8);

                    var openWavBtn = UiKit.MakePillButton(pal, L10n.T("خواندن فایل WAV", "Open WAV file"), "attach", false, (s, e) =>
                    {
                        var ofd = new OpenFileDialog { Filter = "WAV Audio|*.wav" };
                        if (ofd.ShowDialog(win) == true)
                        {
                            string found = AcousticChime.DecodeFromWav(File.ReadAllBytes(ofd.FileName));
                            if (found != null) connectFromInvite(found);
                            else { statusLbl.Foreground = pal.Danger; statusLbl.Text = L10n.T("نغمهٔ معتبری در این فایل یافت نشد.", "No valid chime found in this file."); }
                        }
                    }, 18);
                    openWavBtn.Margin = new Thickness(0, 0, 8, 8);

                    row.Children.Add(playBtn);
                    row.Children.Add(listenBtn);
                    row.Children.Add(saveWavBtn);
                    row.Children.Add(openWavBtn);
                    card.Child = row;
                    contentHost.Children.Add(card);
                }
            };

            sp.Children.Add(tabPillBar);
            sp.Children.Add(contentHost);
            sp.Children.Add(statusLbl);

            var radarAuto = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
            radarAuto.Tick += (s, e) => { if (activeTab == "radar") renderTab(); };
            radarAuto.Start();
            win.Closed += (s, e) => radarAuto.Stop();

            renderTab();
            win.ShowDialog();
            return created;
        }

        public static ContactRecord ShowForwardPicker(Window owner, ThemePalette pal, LocalStore store)
        {
            ContactRecord picked = null;
            StackPanel sp;
            var win = CreateModal(owner, pal, L10n.T("هدایت پیام به...", "Forward message to..."), 400, 440, out sp);
            sp.Children.Add(new TextBlock { Text = L10n.T("گفتگوی مقصد را انتخاب کنید:", "Choose a chat to forward to:"), Foreground = pal.Muted, FontSize = 13, Margin = new Thickness(0, 0, 0, 12) });
            for (int i = 0; i < store.Contacts.Count; i++)
            {
                ContactRecord c = store.Contacts[i];
                var row = new Border
                {
                    Background = Brushes.Transparent,
                    CornerRadius = new CornerRadius(12),
                    Padding = new Thickness(10, 8, 10, 8),
                    Margin = new Thickness(0, 0, 0, 4),
                    Cursor = Cursors.Hand
                };
                var dp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                dp.Children.Add(new Border
                {
                    Child = UiKit.MakeAvatar(pal, c.Id, c.Name, 40, c.IsSelf, false, pal.Elevated, c.IsSelf ? store.Prefs.AvatarB64 : c.AvatarB64),
                    Margin = new Thickness(0, 0, 12, 0)
                });
                dp.Children.Add(new TextBlock
                {
                    Text = c.IsSelf ? (c.Name + L10n.T(" (شما)", " (You)")) : c.Name,
                    Foreground = pal.Text,
                    FontSize = 14,
                    FontWeight = FontWeights.SemiBold,
                    VerticalAlignment = VerticalAlignment.Center
                });
                row.Child = dp;
                row.MouseEnter += (s, e) => row.Background = pal.CardHover;
                row.MouseLeave += (s, e) => row.Background = Brushes.Transparent;
                row.MouseLeftButtonUp += (s, e) => { picked = c; win.Close(); };
                sp.Children.Add(row);
            }
            win.ShowDialog();
            return picked;
        }

        public static void ShowStarredMessages(Window owner, ThemePalette pal, LocalStore store, Action<string> onJumpToPeer)
        {
            StackPanel sp;
            var win = CreateModal(owner, pal, L10n.T("پیام‌های ستاره‌دار", "Starred Messages"), 450, 500, out sp);
            var starred = new List<MessageRecord>();
            for (int i = store.Messages.Count - 1; i >= 0; i--)
                if (store.Messages[i].Starred && !store.Messages[i].Deleted) starred.Add(store.Messages[i]);

            if (starred.Count == 0)
            {
                sp.Children.Add(new TextBlock
                {
                    Text = L10n.T("هیچ پیام ستاره‌داری وجود ندارد.", "No starred messages yet."),
                    Foreground = pal.Muted,
                    FontSize = 14,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 56, 0, 0)
                });
            }
            else
            {
                for (int i = 0; i < starred.Count; i++)
                {
                    MessageRecord m = starred[i];
                    var c = store.FindContact(m.PeerId);
                    string cname = c != null ? c.Name : L10n.T("گفتگو", "Chat");
                    var card = new Border
                    {
                        Background = pal.Card,
                        BorderBrush = pal.Border,
                        BorderThickness = new Thickness(1),
                        CornerRadius = new CornerRadius(14),
                        Padding = new Thickness(14, 10, 14, 10),
                        Margin = new Thickness(0, 0, 0, 8),
                        Cursor = Cursors.Hand
                    };
                    var csp = new StackPanel();
                    var hdr = new DockPanel();
                    var dt = DateTimeOffset.FromUnixTimeSeconds(m.Timestamp).ToLocalTime().ToString("yyyy/MM/dd HH:mm");
                    var tm = new TextBlock { Text = dt, Foreground = pal.Muted, FontSize = 11 };
                    DockPanel.SetDock(tm, Dock.Left);
                    hdr.Children.Add(tm);
                    hdr.Children.Add(new TextBlock { Text = cname, Foreground = pal.Accent, FontSize = 12.5, FontWeight = FontWeights.Bold });
                    csp.Children.Add(hdr);
                    string preview = !string.IsNullOrEmpty(m.Body) ? m.Body : (m.Kind == "image" ? L10n.T("📷 تصویر", "📷 Photo") : m.Kind == "voice" ? L10n.T("🎤 پیام صوتی", "🎤 Voice message") : m.FileName ?? "");
                    csp.Children.Add(new TextBlock { Text = preview, Foreground = pal.Text, FontSize = 13.5, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 0) });
                    card.Child = csp;
                    string pid = m.PeerId;
                    card.MouseLeftButtonUp += (s, e) => { win.Close(); if (onJumpToPeer != null) onJumpToPeer(pid); };
                    sp.Children.Add(card);
                }
            }
            win.ShowDialog();
        }
    }
}
