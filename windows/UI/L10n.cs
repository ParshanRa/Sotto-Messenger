using System;

namespace Sotto.UI
{
    public static class L10n
    {
        public static string Lang = "fa";

        public static bool IsEn
        {
            get { return Lang == "en"; }
        }

        public static string T(string fa, string en)
        {
            return Lang == "en" ? en : fa;
        }

        public static string ThemeTitle(string themeId)
        {
            if (themeId == "auto" || themeId == "system")
                return T("خودکار (سیستم)", "Auto (System)");
            if (themeId == "light" || themeId == "sotto_light" || themeId == "paper")
                return T("روشن", "Light");
            if (themeId == "midnight" || themeId == "telegram_night")
                return T("آبی شب", "Midnight");
            if (themeId == "sky" || themeId == "ocean_glass" || themeId == "telegram_day")
                return T("آسمانی", "Sky");
            return T("تیره", "Dark");
        }
    }
}
