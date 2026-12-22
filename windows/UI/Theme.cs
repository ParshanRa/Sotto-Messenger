using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;

namespace Sotto.UI
{
    public sealed class ThemePalette
    {
        public string Id;
        public string Title;
        public bool IsDark;
        public Color BgColor;
        public Color SideColor;
        public Color CardColor;
        public Color AccentColor;
        public SolidColorBrush Bg;              // Paper canvas (#FAF9F6 / #131210)
        public SolidColorBrush Rail;            // Nav Rail (#FAF9F6 / #131210)
        public SolidColorBrush Side;            // Sidebar surface (#FFFFFF / #171613)
        public SolidColorBrush Header;          // Header (#FFFFFF / #171613)
        public SolidColorBrush Elevated;        // Floating Popovers & Modals (#FFFFFF / #1B1A17)
        public SolidColorBrush Card;            // Search & Chip fill (#F1EEE7 / #22211D)
        public SolidColorBrush CardHover;       // Hover highlight (#F4F1EA / #201F1C)
        public SolidColorBrush ActiveRow;       // Selected chat row (#F4F1EA / #201F1C)
        public SolidColorBrush QuickCircle;     // Quick action circle (#F1EEE7 / #22211D)
        public SolidColorBrush InputBg;         // Composer surface (#FFFFFF / #1B1A17)
        public SolidColorBrush Border;          // Hairline divider (#E5E0D5 / #2C2A25)
        public SolidColorBrush BorderSoft;
        public SolidColorBrush ChipBorder;      // Filter chip hairline
        public SolidColorBrush Text;            // Primary ink (#171512 / #F0ECE2)
        public SolidColorBrush Muted;           // Secondary ink (#7C766B / #9B9588)
        public SolidColorBrush BubbleIn;        // Incoming bubble (#FFFFFF / #1E1D1A)
        public Brush BubbleOut;                 // Outgoing bubble (#171512 / #F0ECE2)
        public SolidColorBrush BubbleOutText;   // Outgoing bubble text (#FAF9F6 / #171512)
        public SolidColorBrush DatePillBg;      // System Date label bg
        public SolidColorBrush E2eePillBg;      // Subtle notice pill
        public SolidColorBrush E2eePillText;
        public SolidColorBrush XrayBg;
        public SolidColorBrush XrayBorder;
        public SolidColorBrush Accent;          // Single restrained accent (#1F4D3A / #8FB8A6)
        public SolidColorBrush OnAccent;        // Text/icon on accent (#FAF9F6 / #131210)
        public SolidColorBrush AccentHover;
        public SolidColorBrush AccentEmph;
        public SolidColorBrush AccentSoft;
        public SolidColorBrush Ok;
        public SolidColorBrush OkSoft;
        public SolidColorBrush BlueTick;
        public SolidColorBrush Danger;          // Muted editorial crimson (#9C3B32 / #D08A80)
        public SolidColorBrush DangerEmph;
        public SolidColorBrush DangerSoft;
        public Brush ChatCanvasBrush;           // Flat editorial paper (NO doodle wallpaper)
        public Brush AmbientBackdrop;
        public SolidColorBrush GlassPanel;
        public SolidColorBrush GlassHeader;
        public SolidColorBrush GlassBorder;
        public SolidColorBrush GlassBubbleIn;
        public string[] AvatarTones;            // 4 calm neutral tones
    }

    public static class ThemeManager
    {
        public static readonly string[] AccentHexes = new string[]
        {
            "#1F4D3A", "#2E5A74", "#6B4A2F", "#5A3A4A", "#171512"
        };

        private static FontFamily _mainFont;
        public static FontFamily MainFont
        {
            get
            {
                if (_mainFont == null) _mainFont = LoadEmbeddedVazirmatn();
                return _mainFont;
            }
        }

        private static FontFamily LoadEmbeddedVazirmatn()
        {
            try
            {
                string dir = Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                    "ObsidianMessenger", "fonts");
                Directory.CreateDirectory(dir);
                var asm = Assembly.GetExecutingAssembly();
                string[] names = new string[] { "Vazirmatn-Regular.ttf", "Vazirmatn-Medium.ttf", "Vazirmatn-Bold.ttf" };
                bool any = false;
                for (int i = 0; i < names.Length; i++)
                {
                    string target = Path.Combine(dir, names[i]);
                    if (!File.Exists(target) || new FileInfo(target).Length < 10000)
                    {
                        using (Stream s = asm.GetManifestResourceStream(names[i]))
                        {
                            if (s != null)
                            {
                                using (FileStream fs = File.Create(target)) s.CopyTo(fs);
                                any = true;
                            }
                        }
                    }
                    else any = true;
                }
                if (any)
                {
                    string uriDir = new Uri(dir.TrimEnd('\\') + "\\").AbsoluteUri;
                    return new FontFamily(new Uri(uriDir), "./#Vazirmatn");
                }
            }
            catch { }
            return new FontFamily("Segoe UI, Tahoma");
        }

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        public static void ApplyDarkTitleBar(Window w, bool dark)
        {
            try
            {
                IntPtr hwnd = new WindowInteropHelper(w).Handle;
                if (hwnd == IntPtr.Zero) return;
                int v = dark ? 1 : 0;
                DwmSetWindowAttribute(hwnd, 20, ref v, sizeof(int));
                DwmSetWindowAttribute(hwnd, 19, ref v, sizeof(int));
                int corner = 2;
                DwmSetWindowAttribute(hwnd, 33, ref corner, sizeof(int));
            }
            catch { }
        }

        public static Color ParseColor(string hex, Color fallback)
        {
            try { return (Color)ColorConverter.ConvertFromString(hex); }
            catch { return fallback; }
        }

        public static Color Darken(Color c, double factor)
        {
            return Color.FromArgb(c.A, (byte)(c.R * factor), (byte)(c.G * factor), (byte)(c.B * factor));
        }

        public static Color Lighten(Color c, double factor)
        {
            return Color.FromArgb(
                c.A,
                (byte)Math.Min(255, c.R + (255 - c.R) * factor),
                (byte)Math.Min(255, c.G + (255 - c.G) * factor),
                (byte)Math.Min(255, c.B + (255 - c.B) * factor));
        }

        public static SolidColorBrush Brush(string hex)
        {
            var b = new SolidColorBrush(ParseColor(hex, Color.FromRgb(31, 77, 58)));
            b.Freeze();
            return b;
        }

        public static SolidColorBrush Brush(Color c)
        {
            var b = new SolidColorBrush(c);
            b.Freeze();
            return b;
        }

        public static SolidColorBrush Alpha(Color c, byte a)
        {
            var b = new SolidColorBrush(Color.FromArgb(a, c.R, c.G, c.B));
            b.Freeze();
            return b;
        }

        private static double RelativeLuminance(Color c)
        {
            return (0.299 * c.R + 0.587 * c.G + 0.114 * c.B) / 255.0;
        }

        private static bool IsEditorialAccent(string hex)
        {
            if (string.IsNullOrWhiteSpace(hex)) return false;
            string up = hex.Trim().ToUpperInvariant();
            for (int i = 0; i < AccentHexes.Length; i++)
                if (AccentHexes[i].ToUpperInvariant() == up) return true;
            return false;
        }

        private static Color ResolveAccent(string accentHex, Color defaultAccent, bool isDark)
        {
            if (!IsEditorialAccent(accentHex)) return defaultAccent;
            Color chosen = ParseColor(accentHex, defaultAccent);
            if (!isDark) return chosen;
            // On dark surfaces, lift deep editorial accents so contrast stays crisp
            string up = accentHex.Trim().ToUpperInvariant();
            if (up == "#1F4D3A") return ParseColor("#8FB8A6", defaultAccent);
            if (up == "#2E5A74") return ParseColor("#9DB8D2", defaultAccent);
            if (up == "#6B4A2F") return ParseColor("#C9A688", defaultAccent);
            if (up == "#5A3A4A") return ParseColor("#C4A1B3", defaultAccent);
            if (up == "#171512") return ParseColor("#E2DDD3", defaultAccent);
            return RelativeLuminance(chosen) < 0.45 ? Lighten(chosen, 0.48) : chosen;
        }

        public static SolidColorBrush AvatarBrush(ThemePalette pal, string key, bool isSelf)
        {
            if (isSelf) return pal.Accent;
            string[] tones = (pal != null && pal.AvatarTones != null && pal.AvatarTones.Length > 0)
                ? pal.AvatarTones
                : new[] { "#E9E3D6", "#DEE4DC", "#E7DDD6", "#DCE0E6" };
            int h = 0;
            if (!string.IsNullOrEmpty(key))
                for (int i = 0; i < key.Length; i++) h = (h * 31 + key[i]) & 0x7FFFFFFF;
            return Brush(tones[h % tones.Length]);
        }

        public static Brush AvatarGradient(string key, bool isSelf, Color accent)
        {
            if (isSelf) return Brush(accent);
            string[] tones = new[] { "#E9E3D6", "#DEE4DC", "#E7DDD6", "#DCE0E6" };
            int h = 0;
            if (!string.IsNullOrEmpty(key))
                for (int i = 0; i < key.Length; i++) h = (h * 31 + key[i]) & 0x7FFFFFFF;
            return Brush(tones[h % tones.Length]);
        }

        public static readonly string[] AllThemeIds = new string[]
        {
            "auto", "light", "dark", "midnight", "sky"
        };

        public static bool IsSystemDarkMode()
        {
            try
            {
                using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                {
                    if (key != null)
                    {
                        object v = key.GetValue("AppsUseLightTheme");
                        if (v is int) return ((int)v) == 0;
                    }
                }
            }
            catch { }
            return false;
        }

        public static ThemePalette Get(string themeId, string accentHex)
        {
            if (themeId == "auto" || themeId == "system")
            {
                return Get(IsSystemDarkMode() ? "dark" : "light", accentHex);
            }
            if (themeId == "dark" || themeId == "sotto_dark" || themeId == "obsidian" || themeId == "amoled" || themeId == "midnight_emerald")
            {
                Color acc = ResolveAccent(accentHex, ParseColor("#8FB8A6", Color.FromRgb(143, 184, 166)), true);
                Color paper = ParseColor("#131210", Colors.Black);
                Color surface = ParseColor("#1B1A17", paper);
                Color frame = ParseColor("#171613", paper);
                Color onAcc = RelativeLuminance(acc) > 0.5 ? ParseColor("#131210", Colors.Black) : ParseColor("#FAF9F6", Colors.White);
                return new ThemePalette
                {
                    Id = "dark",
                    Title = "تیره",
                    IsDark = true,
                    BgColor = paper,
                    SideColor = frame,
                    CardColor = ParseColor("#22211D", surface),
                    AccentColor = acc,
                    Bg = Brush(paper),
                    Rail = Brush(frame),
                    Side = Brush(frame),
                    Header = Brush(frame),
                    Elevated = Brush(surface),
                    Card = Brush("#22211D"),
                    CardHover = Brush("#201F1C"),
                    ActiveRow = Brush("#22211D"),
                    QuickCircle = Brush("#22211D"),
                    InputBg = Brush(surface),
                    Border = Brush("#2C2A25"),
                    BorderSoft = Brush("#24221E"),
                    ChipBorder = Brush("#2C2A25"),
                    Text = Brush("#F0ECE2"),
                    Muted = Brush("#9B9588"),
                    BubbleIn = Brush("#1E1D1A"),
                    BubbleOut = Brush("#F0ECE2"),
                    BubbleOutText = Brush("#171512"),
                    DatePillBg = Brush(paper),
                    E2eePillBg = Brush("#1B1A17"),
                    E2eePillText = Brush("#9B9588"),
                    XrayBg = Brush("#1B1A17"),
                    XrayBorder = Brush("#2C2A25"),
                    Accent = Brush(acc),
                    OnAccent = Brush(onAcc),
                    AccentHover = Brush(Lighten(acc, 0.12)),
                    AccentEmph = Brush(acc),
                    AccentSoft = Alpha(acc, 36),
                    Ok = Brush(acc),
                    OkSoft = Alpha(acc, 36),
                    BlueTick = Brush(acc),
                    Danger = Brush("#D08A80"),
                    DangerEmph = Brush("#D08A80"),
                    DangerSoft = Alpha(ParseColor("#D08A80", Colors.IndianRed), 32),
                    ChatCanvasBrush = Brush(paper),
                    AmbientBackdrop = Brush(paper),
                    GlassPanel = Brush(surface),
                    GlassHeader = Brush(frame),
                    GlassBorder = Brush("#2C2A25"),
                    GlassBubbleIn = Brush("#1E1D1A"),
                    AvatarTones = new[] { "#33302A", "#2C332C", "#342E2A", "#2B2F36" }
                };
            }

            if (themeId == "midnight" || themeId == "telegram_night")
            {
                Color acc = ResolveAccent(accentHex, ParseColor("#9DB8D2", Color.FromRgb(157, 184, 210)), true);
                Color paper = ParseColor("#10141B", Colors.Black);
                Color surface = ParseColor("#161C26", paper);
                Color frame = ParseColor("#121822", paper);
                Color onAcc = RelativeLuminance(acc) > 0.5 ? ParseColor("#10141B", Colors.Black) : ParseColor("#FAF9F6", Colors.White);
                return new ThemePalette
                {
                    Id = "midnight",
                    Title = "آبی شب",
                    IsDark = true,
                    BgColor = paper,
                    SideColor = frame,
                    CardColor = ParseColor("#1B2331", surface),
                    AccentColor = acc,
                    Bg = Brush(paper),
                    Rail = Brush(frame),
                    Side = Brush(frame),
                    Header = Brush(frame),
                    Elevated = Brush(surface),
                    Card = Brush("#1B2331"),
                    CardHover = Brush("#1A222F"),
                    ActiveRow = Brush("#1B2331"),
                    QuickCircle = Brush("#1B2331"),
                    InputBg = Brush(surface),
                    Border = Brush("#242E3D"),
                    BorderSoft = Brush("#1E2735"),
                    ChipBorder = Brush("#242E3D"),
                    Text = Brush("#E8ECF2"),
                    Muted = Brush("#8E99A8"),
                    BubbleIn = Brush("#18202D"),
                    BubbleOut = Brush("#E8ECF2"),
                    BubbleOutText = Brush("#141A24"),
                    DatePillBg = Brush(paper),
                    E2eePillBg = Brush(surface),
                    E2eePillText = Brush("#8E99A8"),
                    XrayBg = Brush(surface),
                    XrayBorder = Brush("#242E3D"),
                    Accent = Brush(acc),
                    OnAccent = Brush(onAcc),
                    AccentHover = Brush(Lighten(acc, 0.12)),
                    AccentEmph = Brush(acc),
                    AccentSoft = Alpha(acc, 36),
                    Ok = Brush(acc),
                    OkSoft = Alpha(acc, 36),
                    BlueTick = Brush(acc),
                    Danger = Brush("#D08A80"),
                    DangerEmph = Brush("#D08A80"),
                    DangerSoft = Alpha(ParseColor("#D08A80", Colors.IndianRed), 32),
                    ChatCanvasBrush = Brush(paper),
                    AmbientBackdrop = Brush(paper),
                    GlassPanel = Brush(surface),
                    GlassHeader = Brush(frame),
                    GlassBorder = Brush("#242E3D"),
                    GlassBubbleIn = Brush("#18202D"),
                    AvatarTones = new[] { "#26303F", "#24352E", "#352C2A", "#2B3448" }
                };
            }

            if (themeId == "sky" || themeId == "telegram_day")
            {
                Color acc = ResolveAccent(accentHex, ParseColor("#2E5A74", Color.FromRgb(46, 90, 116)), false);
                Color paper = ParseColor("#F4F7F8", Colors.White);
                Color onAcc = RelativeLuminance(acc) > 0.55 ? ParseColor("#16202A", Colors.Black) : ParseColor("#F4F7F8", Colors.White);
                return new ThemePalette
                {
                    Id = "sky",
                    Title = "آسمانی",
                    IsDark = false,
                    BgColor = paper,
                    SideColor = Colors.White,
                    CardColor = ParseColor("#E9EFF2", paper),
                    AccentColor = acc,
                    Bg = Brush(paper),
                    Rail = Brush("#FFFFFF"),
                    Side = Brush("#FFFFFF"),
                    Header = Brush("#FFFFFF"),
                    Elevated = Brush("#FFFFFF"),
                    Card = Brush("#E9EFF2"),
                    CardHover = Brush("#EDF2F4"),
                    ActiveRow = Brush("#EDF2F4"),
                    QuickCircle = Brush("#E9EFF2"),
                    InputBg = Brush("#FFFFFF"),
                    Border = Brush("#DCE5EA"),
                    BorderSoft = Brush("#E6EDF1"),
                    ChipBorder = Brush("#DCE5EA"),
                    Text = Brush("#16202A"),
                    Muted = Brush("#6E7E8C"),
                    BubbleIn = Brush("#FFFFFF"),
                    BubbleOut = Brush("#16202A"),
                    BubbleOutText = Brush("#F4F7F8"),
                    DatePillBg = Brush(paper),
                    E2eePillBg = Brush("#E9EFF2"),
                    E2eePillText = Brush("#6E7E8C"),
                    XrayBg = Brush("#E9EFF2"),
                    XrayBorder = Brush("#DCE5EA"),
                    Accent = Brush(acc),
                    OnAccent = Brush(onAcc),
                    AccentHover = Brush(Darken(acc, 0.88)),
                    AccentEmph = Brush(acc),
                    AccentSoft = Alpha(acc, 28),
                    Ok = Brush(acc),
                    OkSoft = Alpha(acc, 28),
                    BlueTick = Brush(acc),
                    Danger = Brush("#9C3B32"),
                    DangerEmph = Brush("#9C3B32"),
                    DangerSoft = Alpha(ParseColor("#9C3B32", Colors.Crimson), 24),
                    ChatCanvasBrush = Brush(paper),
                    AmbientBackdrop = Brush(paper),
                    GlassPanel = Brush("#FFFFFF"),
                    GlassHeader = Brush("#FFFFFF"),
                    GlassBorder = Brush("#DCE5EA"),
                    GlassBubbleIn = Brush("#FFFFFF"),
                    AvatarTones = new[] { "#E3E9EC", "#DEE8E2", "#EAE2DA", "#DCE4EE" }
                };
            }

            // Default: Editorial Light (Ivory Paper #FAF9F6 + Ink #171512 + Bottle Green #1F4D3A)
            Color accLight = ResolveAccent(accentHex, ParseColor("#1F4D3A", Color.FromRgb(31, 77, 58)), false);
            Color lightPaper = ParseColor("#FAF9F6", Colors.White);
            Color onAccLight = RelativeLuminance(accLight) > 0.55 ? ParseColor("#171512", Colors.Black) : ParseColor("#FAF9F6", Colors.White);
            return new ThemePalette
            {
                Id = "light",
                Title = "روشن",
                IsDark = false,
                BgColor = lightPaper,
                SideColor = Colors.White,
                CardColor = ParseColor("#F1EEE7", lightPaper),
                AccentColor = accLight,
                Bg = Brush(lightPaper),
                Rail = Brush("#FFFFFF"),
                Side = Brush("#FFFFFF"),
                Header = Brush("#FFFFFF"),
                Elevated = Brush("#FFFFFF"),
                Card = Brush("#F1EEE7"),
                CardHover = Brush("#F4F1EA"),
                ActiveRow = Brush("#F4F1EA"),
                QuickCircle = Brush("#F1EEE7"),
                InputBg = Brush("#FFFFFF"),
                Border = Brush("#E5E0D5"),
                BorderSoft = Brush("#ECE7DD"),
                ChipBorder = Brush("#E5E0D5"),
                Text = Brush("#171512"),
                Muted = Brush("#7C766B"),
                BubbleIn = Brush("#FFFFFF"),
                BubbleOut = Brush("#171512"),
                BubbleOutText = Brush("#FAF9F6"),
                DatePillBg = Brush(lightPaper),
                E2eePillBg = Brush("#F1EEE7"),
                E2eePillText = Brush("#7C766B"),
                XrayBg = Brush("#F1EEE7"),
                XrayBorder = Brush("#E5E0D5"),
                Accent = Brush(accLight),
                OnAccent = Brush(onAccLight),
                AccentHover = Brush(Darken(accLight, 0.88)),
                AccentEmph = Brush(accLight),
                AccentSoft = Alpha(accLight, 26),
                Ok = Brush(accLight),
                OkSoft = Alpha(accLight, 26),
                BlueTick = Brush(accLight),
                Danger = Brush("#9C3B32"),
                DangerEmph = Brush("#9C3B32"),
                DangerSoft = Alpha(ParseColor("#9C3B32", Colors.Crimson), 24),
                ChatCanvasBrush = Brush(lightPaper),
                AmbientBackdrop = Brush(lightPaper),
                GlassPanel = Brush("#FFFFFF"),
                GlassHeader = Brush("#FFFFFF"),
                GlassBorder = Brush("#E5E0D5"),
                GlassBubbleIn = Brush("#FFFFFF"),
                AvatarTones = new[] { "#E9E3D6", "#DEE4DC", "#E7DDD6", "#DCE0E6" }
            };
        }

        public static string NextTheme(string cur)
        {
            return (cur == "dark" || cur == "sotto_dark" || cur == "midnight") ? "light" : "dark";
        }
    }
}
