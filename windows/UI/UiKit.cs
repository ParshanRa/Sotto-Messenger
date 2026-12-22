using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Shell;

namespace Sotto.UI
{
    /// <summary>
    /// 2026 Sotto Design System (WDS) custom WPF primitives & bubbly spring animations (C# 5).
    /// </summary>
    public static class UiKit
    {
        public static DropShadowEffect SoftShadow(double blur, double opacity)
        {
            return new DropShadowEffect
            {
                Color = Colors.Black,
                BlurRadius = blur,
                ShadowDepth = 3,
                Direction = 270,
                Opacity = opacity
            };
        }

        public static DropShadowEffect MenuShadow(bool isDark)
        {
            return new DropShadowEffect
            {
                Color = Colors.Black,
                BlurRadius = 22,
                ShadowDepth = 6,
                Direction = 270,
                Opacity = isDark ? 0.46 : 0.16
            };
        }

        /// <summary>Bubbly spring pop-in ("حالت حبابی باز شدن") for menus, popovers, modals, and message bubbles.</summary>
        public static void AnimateBubblePop(UIElement el, Point origin, double offsetY, int ms)
        {
            if (el == null) return;
            el.RenderTransformOrigin = origin;
            var st = new ScaleTransform(0.76, 0.76);
            var tt = new TranslateTransform(0, offsetY);
            var tg = new TransformGroup();
            tg.Children.Add(st);
            tg.Children.Add(tt);
            el.RenderTransform = tg;
            el.Opacity = 0;

            var dur = TimeSpan.FromMilliseconds(ms);
            var fadeDur = TimeSpan.FromMilliseconds(Math.Max(110, (int)(ms * 0.55)));
            var backEase = new BackEase { Amplitude = 0.34, EasingMode = EasingMode.EaseOut };
            var cubicEase = new CubicEase { EasingMode = EasingMode.EaseOut };

            el.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, fadeDur) { EasingFunction = cubicEase });
            st.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.76, 1.0, dur) { EasingFunction = backEase });
            st.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.76, 1.0, dur) { EasingFunction = backEase });
            if (Math.Abs(offsetY) > 0.1)
                tt.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(offsetY, 0, dur) { EasingFunction = cubicEase });
        }

        /// <summary>Staggered bubbly bounce for individual emojis inside the floating reaction capsule.</summary>
        public static void AnimateStaggeredBubble(UIElement el, int delayMs)
        {
            if (el == null) return;
            el.RenderTransformOrigin = new Point(0.5, 0.5);
            var st = new ScaleTransform(0.20, 0.20);
            el.RenderTransform = st;
            el.Opacity = 0;

            var begin = TimeSpan.FromMilliseconds(delayMs);
            var dur = TimeSpan.FromMilliseconds(250);
            var fadeDur = TimeSpan.FromMilliseconds(120);
            var backEase = new BackEase { Amplitude = 0.46, EasingMode = EasingMode.EaseOut };

            el.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, fadeDur) { BeginTime = begin });
            st.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.20, 1.0, dur) { BeginTime = begin, EasingFunction = backEase });
            st.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.20, 1.0, dur) { BeginTime = begin, EasingFunction = backEase });
        }

        /// <summary>Tactile press-down & bouncy spring release on buttons, chips, and circular actions.</summary>
        public static void AttachPressBounce(FrameworkElement el, double pressedScale)
        {
            if (el == null) return;
            el.RenderTransformOrigin = new Point(0.5, 0.5);
            var st = new ScaleTransform(1.0, 1.0);
            el.RenderTransform = st;
            el.PreviewMouseLeftButtonDown += (s, e) =>
            {
                var down = new DoubleAnimation(pressedScale, TimeSpan.FromMilliseconds(85));
                st.BeginAnimation(ScaleTransform.ScaleXProperty, down);
                st.BeginAnimation(ScaleTransform.ScaleYProperty, down);
            };
            MouseButtonEventHandler release = (s, e) =>
            {
                var up = new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(210))
                {
                    EasingFunction = new BackEase { Amplitude = 0.40, EasingMode = EasingMode.EaseOut }
                };
                st.BeginAnimation(ScaleTransform.ScaleXProperty, up);
                st.BeginAnimation(ScaleTransform.ScaleYProperty, up);
            };
            el.PreviewMouseLeftButtonUp += release;
            el.MouseLeave += (s, e) =>
            {
                var up = new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(160));
                st.BeginAnimation(ScaleTransform.ScaleXProperty, up);
                st.BeginAnimation(ScaleTransform.ScaleYProperty, up);
            };
        }

        public static void AnimateFadeSlide(UIElement el, double fromX, double fromY, int ms)
        {
            if (el == null) return;
            var tt = new TranslateTransform(fromX, fromY);
            el.RenderTransform = tt;
            el.Opacity = 0;
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            var dur = TimeSpan.FromMilliseconds(ms);
            el.BeginAnimation(UIElement.OpacityProperty, new DoubleAnimation(0, 1, dur) { EasingFunction = ease });
            if (Math.Abs(fromX) > 0.1) tt.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(fromX, 0, dur) { EasingFunction = ease });
            if (Math.Abs(fromY) > 0.1) tt.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(fromY, 0, dur) { EasingFunction = ease });
        }

        /// <summary>Exact 2026 WDS 36px-height, 12px-radius floating menu item with hover highlight & destructive red mode.</summary>
        public static Border MakeWdsMenuRow(ThemePalette pal, string iconName, string label, Brush customIconBrush, bool isDanger, Action onClick)
        {
            Brush normalFg = isDanger ? (Brush)pal.DangerEmph : pal.Text;
            Brush normalIc = customIconBrush ?? (isDanger ? (Brush)pal.DangerEmph : pal.Muted);
            Brush hoverBg = isDanger ? (Brush)pal.DangerSoft : pal.CardHover;

            var row = new Border
            {
                Height = 36,
                CornerRadius = new CornerRadius(12),
                Background = Brushes.Transparent,
                Padding = new Thickness(12, 0, 12, 0),
                Margin = new Thickness(0, 1, 0, 1),
                Cursor = Cursors.Hand
            };

            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            var iconHost = new Border
            {
                Width = 20,
                Height = 20,
                Child = Icons.Svg(iconName, 17, normalIc),
                Margin = new Thickness(0, 0, 12, 0),
                VerticalAlignment = VerticalAlignment.Center
            };
            var lbl = new TextBlock
            {
                Text = label,
                Foreground = normalFg,
                FontFamily = ThemeManager.MainFont,
                FontSize = 13.5,
                FontWeight = FontWeights.Normal,
                VerticalAlignment = VerticalAlignment.Center
            };
            sp.Children.Add(iconHost);
            sp.Children.Add(lbl);
            row.Child = sp;

            row.MouseEnter += (s, e) =>
            {
                row.Background = hoverBg;
                if (customIconBrush == null && !isDanger)
                    iconHost.Child = Icons.Svg(iconName, 17, pal.Text);
            };
            row.MouseLeave += (s, e) =>
            {
                row.Background = Brushes.Transparent;
                if (customIconBrush == null && !isDanger)
                    iconHost.Child = Icons.Svg(iconName, 17, normalIc);
            };
            row.MouseLeftButtonUp += (s, e) =>
            {
                e.Handled = true;
                if (onClick != null) onClick();
            };
            return row;
        }

        public static ControlTemplate RoundedButtonTemplate(double radius)
        {
            var tpl = new ControlTemplate(typeof(Button));
            var bd = new FrameworkElementFactory(typeof(Border));
            bd.Name = "bd";
            bd.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            bd.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            bd.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            bd.SetValue(Border.CornerRadiusProperty, new CornerRadius(radius));
            bd.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, new TemplateBindingExtension(Control.HorizontalContentAlignmentProperty));
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, new TemplateBindingExtension(Control.VerticalContentAlignmentProperty));
            bd.AppendChild(cp);
            tpl.VisualTree = bd;
            return tpl;
        }

        public static Button MakePillButton(ThemePalette pal, string text, string iconName, bool primary, RoutedEventHandler onClick, double radius = 20)
        {
            Brush normalBg = primary ? (Brush)pal.Accent : pal.Card;
            Brush hoverBg = primary ? (Brush)pal.AccentHover : pal.CardHover;
            Brush fg = primary ? (Brush)pal.OnAccent : (Brush)pal.Text;

            var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            if (!string.IsNullOrEmpty(iconName))
            {
                var ic = Icons.Svg(iconName, 15, fg);
                var wrap = new Border { Child = ic, Margin = new Thickness(0, 0, text.Length > 0 ? 7 : 0, 0), VerticalAlignment = VerticalAlignment.Center };
                sp.Children.Add(wrap);
            }
            if (!string.IsNullOrEmpty(text))
            {
                sp.Children.Add(new TextBlock
                {
                    Text = text,
                    Foreground = fg,
                    FontFamily = ThemeManager.MainFont,
                    FontSize = 13,
                    FontWeight = FontWeights.Medium,
                    VerticalAlignment = VerticalAlignment.Center
                });
            }

            var b = new Button
            {
                Content = sp,
                Template = RoundedButtonTemplate(radius),
                Background = normalBg,
                Foreground = fg,
                BorderBrush = primary ? (Brush)pal.Accent : pal.Border,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(15, 8, 15, 8),
                Cursor = Cursors.Hand,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                VerticalContentAlignment = VerticalAlignment.Center
            };
            b.MouseEnter += (s, e) => b.Background = hoverBg;
            b.MouseLeave += (s, e) => b.Background = normalBg;
            AttachPressBounce(b, 0.95);
            if (onClick != null) b.Click += onClick;
            return b;
        }

        public static Button MakeCircleIconButton(ThemePalette pal, string iconName, string tooltip, double size, double iconSize, bool accentFill, RoutedEventHandler onClick, Brush customFg = null)
        {
            Brush normalBg = accentFill ? (Brush)pal.Accent : Brushes.Transparent;
            Brush hoverBg = accentFill ? (Brush)pal.AccentHover : pal.CardHover;
            Brush fg = customFg ?? (accentFill ? (Brush)pal.OnAccent : (Brush)pal.Muted);

            var b = new Button
            {
                Content = Icons.Svg(iconName, iconSize, fg),
                ToolTip = tooltip,
                Width = size,
                Height = size,
                Template = RoundedButtonTemplate(size / 2.0),
                Background = normalBg,
                BorderThickness = new Thickness(0),
                Padding = new Thickness(0),
                Cursor = Cursors.Hand,
                HorizontalContentAlignment = HorizontalAlignment.Center,
                VerticalContentAlignment = VerticalAlignment.Center
            };
            b.MouseEnter += (s, e) =>
            {
                b.Background = hoverBg;
                if (!accentFill && customFg == null) b.Content = Icons.Svg(iconName, iconSize, pal.Text);
            };
            b.MouseLeave += (s, e) =>
            {
                b.Background = normalBg;
                if (!accentFill && customFg == null) b.Content = Icons.Svg(iconName, iconSize, fg);
            };
            AttachPressBounce(b, 0.91);
            if (onClick != null) b.Click += onClick;
            return b;
        }

        public static Border MakeModernInput(ThemePalette pal, string placeholder, bool multiline, out TextBox tb, double radius = 18)
        {
            var grid = new Grid();
            var ph = new TextBlock
            {
                Text = placeholder,
                Foreground = pal.Muted,
                FontFamily = ThemeManager.MainFont,
                FontSize = 13.5,
                VerticalAlignment = multiline ? VerticalAlignment.Top : VerticalAlignment.Center,
                Margin = new Thickness(2, multiline ? 2 : 0, 2, 0),
                IsHitTestVisible = false
            };

            var box = new TextBox
            {
                AcceptsReturn = multiline,
                TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap,
                MaxHeight = multiline ? 115 : 32,
                VerticalScrollBarVisibility = multiline ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled,
                Background = Brushes.Transparent,
                Foreground = pal.Text,
                CaretBrush = pal.Accent,
                BorderThickness = new Thickness(0),
                FontFamily = ThemeManager.MainFont,
                FontSize = 13.5,
                VerticalContentAlignment = multiline ? VerticalAlignment.Top : VerticalAlignment.Center
            };
            box.TextChanged += (s, e) => ph.Visibility = string.IsNullOrEmpty(box.Text) ? Visibility.Visible : Visibility.Collapsed;

            var wrap = new Border
            {
                Background = pal.Card,
                BorderBrush = pal.Border,
                BorderThickness = new Thickness(1.2),
                CornerRadius = new CornerRadius(radius),
                Padding = new Thickness(13, multiline ? 8 : 7, 13, multiline ? 8 : 7)
            };
            box.GotFocus += (s, e) => { wrap.BorderBrush = pal.Accent; wrap.Background = pal.Elevated; };
            box.LostFocus += (s, e) => { wrap.BorderBrush = pal.Border; wrap.Background = pal.Card; };

            grid.Children.Add(ph);
            grid.Children.Add(box);
            wrap.Child = grid;
            tb = box;
            return wrap;
        }

        public static UIElement MakeToggleRow(ThemePalette pal, string title, string subtitle, bool initial, Action<bool> onChanged)
        {
            bool state = initial;
            var row = new DockPanel { Margin = new Thickness(0, 7, 0, 7), Cursor = Cursors.Hand };

            var pill = new Border
            {
                Width = 44, Height = 24, CornerRadius = new CornerRadius(12),
                Background = state ? (Brush)pal.Accent : pal.ChipBorder,
                Padding = new Thickness(3),
                VerticalAlignment = VerticalAlignment.Center
            };
            var knob = new Border
            {
                Width = 18, Height = 18, CornerRadius = new CornerRadius(9),
                Background = Brushes.White,
                HorizontalAlignment = state ? HorizontalAlignment.Left : HorizontalAlignment.Right
            };
            pill.Child = knob;
            DockPanel.SetDock(pill, Dock.Right);
            row.Children.Add(pill);

            var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
            labels.Children.Add(new TextBlock { Text = title, Foreground = pal.Text, FontSize = 14, FontWeight = FontWeights.Medium, FontFamily = ThemeManager.MainFont });
            if (!string.IsNullOrEmpty(subtitle))
                labels.Children.Add(new TextBlock { Text = subtitle, Foreground = pal.Muted, FontSize = 12, FontFamily = ThemeManager.MainFont, TextWrapping = TextWrapping.Wrap });
            row.Children.Add(labels);

            row.MouseLeftButtonUp += (s, e) =>
            {
                state = !state;
                pill.Background = state ? (Brush)pal.Accent : pal.ChipBorder;
                knob.HorizontalAlignment = state ? HorizontalAlignment.Left : HorizontalAlignment.Right;
                if (onChanged != null) onChanged(state);
            };
            return row;
        }

        public static UIElement MakeAvatar(ThemePalette pal, string key, string name, double size, bool isSelf, bool isOnline, Brush ringBg, string avatarB64 = null)
        {
            var g = new Grid { Width = size, Height = size };
            Brush fill = ThemeManager.AvatarBrush(pal, key, isSelf);
            bool hasPhoto = false;
            if (!string.IsNullOrEmpty(avatarB64))
            {
                try
                {
                    byte[] raw = Convert.FromBase64String(avatarB64);
                    var bi = new BitmapImage();
                    bi.BeginInit();
                    bi.CacheOption = BitmapCacheOption.OnLoad;
                    bi.StreamSource = new MemoryStream(raw);
                    bi.EndInit();
                    bi.Freeze();
                    fill = new ImageBrush(bi) { Stretch = Stretch.UniformToFill };
                    hasPhoto = true;
                }
                catch { }
            }
            var circle = new Border
            {
                Width = size, Height = size,
                CornerRadius = new CornerRadius(size / 2.0),
                Background = fill
            };
            if (!hasPhoto)
            {
                if (isSelf)
                {
                    circle.Child = Icons.Svg("bookmark", size * 0.46, pal.OnAccent);
                }
                else
                {
                    string initial = string.IsNullOrWhiteSpace(name) ? L10n.T("؟", "?") : name.Trim().Substring(0, 1).ToUpperInvariant();
                    circle.Child = new TextBlock
                    {
                        Text = initial,
                        Foreground = pal.Text,
                        FontFamily = ThemeManager.MainFont,
                        FontSize = size * 0.38,
                        FontWeight = FontWeights.SemiBold,
                        HorizontalAlignment = HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center
                    };
                }
            }
            g.Children.Add(circle);

            if (isOnline && !isSelf)
            {
                double dotSz = Math.Max(11, size * 0.25);
                var dot = new Border
                {
                    Width = dotSz, Height = dotSz,
                    CornerRadius = new CornerRadius(dotSz / 2.0),
                    Background = pal.Ok,
                    BorderBrush = ringBg,
                    BorderThickness = new Thickness(2),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Bottom
                };
                g.Children.Add(dot);
            }
            return g;
        }

        public static UIElement MakeLoadingSpinner(double size, Brush stroke)
        {
            var p = new System.Windows.Shapes.Path
            {
                Width = size, Height = size, Stretch = Stretch.Uniform,
                Stroke = stroke, StrokeThickness = 2.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
                Data = Geometry.Parse("M 12,2 A 10,10 0 1 1 2,12"),
                RenderTransformOrigin = new Point(0.5, 0.5)
            };
            var rt = new RotateTransform(0);
            p.RenderTransform = rt;
            var anim = new DoubleAnimation(0, 360, TimeSpan.FromMilliseconds(850))
            {
                RepeatBehavior = RepeatBehavior.Forever
            };
            rt.BeginAnimation(RotateTransform.AngleProperty, anim);
            return p;
        }

        public static ScrollViewer MakeSlimScrollViewer(ThemePalette pal)
        {
            var sv = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                PanningMode = PanningMode.VerticalOnly
            };
            sv.Resources.Add(typeof(ScrollBar), BuildSlimScrollBarStyle(pal));
            return sv;
        }

        private static Style BuildSlimScrollBarStyle(ThemePalette pal)
        {
            string thumbHex = pal.IsDark ? "#38FFFFFF" : "#28000000";
            string xaml = "<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='ScrollBar'>" +
                "<Setter Property='Width' Value='6'/>" +
                "<Setter Property='MinWidth' Value='6'/>" +
                "<Setter Property='Background' Value='Transparent'/>" +
                "<Setter Property='Template'><Setter.Value><ControlTemplate TargetType='ScrollBar'>" +
                "<Grid Background='Transparent'><Track Name='PART_Track' IsDirectionReversed='True'>" +
                "<Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType='Thumb'>" +
                "<Border Background='" + thumbHex + "' CornerRadius='3' Margin='1,2,1,2'/>" +
                "</ControlTemplate></Thumb.Template></Thumb></Track.Thumb>" +
                "</Track></Grid></ControlTemplate></Setter.Value></Setter></Style>";
            return (Style)System.Windows.Markup.XamlReader.Parse(xaml);
        }

        public static void AttachModernChrome(Window w)
        {
            var chrome = new WindowChrome
            {
                CaptionHeight = 34,
                CornerRadius = new CornerRadius(0),
                GlassFrameThickness = new Thickness(1),
                ResizeBorderThickness = new Thickness(5),
                UseAeroCaptionButtons = false
            };
            WindowChrome.SetWindowChrome(w, chrome);
        }

        public static Border BuildCustomTitleBar(Window w, ThemePalette pal, string statusText, bool statusOk, Action onNetClick)
        {
            var bar = new Border
            {
                Height = 34,
                Background = pal.Rail,
                BorderBrush = pal.BorderSoft,
                BorderThickness = new Thickness(0, 0, 0, 1),
                Padding = new Thickness(12, 0, 6, 0),
                FlowDirection = FlowDirection.LeftToRight
            };
            var dock = new DockPanel();

            var ctrls = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            WindowChrome.SetIsHitTestVisibleInChrome(ctrls, true);

            var minBtn = MakeCircleIconButton(pal, "min", L10n.T("کوچک کردن", "Minimize"), 28, 12, false, (s, e) => w.WindowState = WindowState.Minimized);
            var maxBtn = MakeCircleIconButton(pal, "max", L10n.T("بزرگنمایی", "Maximize"), 28, 11, false, (s, e) =>
            {
                w.WindowState = w.WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
            });
            var closeBtn = MakeCircleIconButton(pal, "close", L10n.T("بستن", "Close"), 28, 12, false, (s, e) => w.Close());
            closeBtn.MouseEnter += (s, e) => { closeBtn.Background = pal.Danger; closeBtn.Content = Icons.Svg("close", 12, Brushes.White); };
            closeBtn.MouseLeave += (s, e) => { closeBtn.Background = Brushes.Transparent; closeBtn.Content = Icons.Svg("close", 12, pal.Muted); };

            ctrls.Children.Add(minBtn);
            ctrls.Children.Add(maxBtn);
            ctrls.Children.Add(closeBtn);
            DockPanel.SetDock(ctrls, Dock.Right);
            dock.Children.Add(ctrls);

            var brandRow = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
            brandRow.Children.Add(Icons.ObsidianGem(18));
            brandRow.Children.Add(new TextBlock
            {
                Text = L10n.T("سوتو", "Sotto"),
                Foreground = pal.Text,
                FontFamily = ThemeManager.MainFont,
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Margin = new Thickness(8, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            dock.Children.Add(brandRow);

            bar.Child = dock;
            return bar;
        }
    }
}
