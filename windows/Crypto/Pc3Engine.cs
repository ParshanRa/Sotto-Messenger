using System;
using System.Collections.Generic;
using System.Text;

namespace Sotto.Crypto
{
    public sealed class Identity
    {
        public byte[] PrivKey;
        public byte[] PubKey;
        public byte[] PqSeed;   // 64B ML-KEM-768 seed (d || z)
        public byte[] PqEk;     // 1184B ML-KEM-768 encapsulation (public) key
        public byte[] PqDk;     // 2400B ML-KEM-768 decapsulation (private) key
        public string DisplayName;

        public void EnsurePqKeys()
        {
            if (PqSeed == null || PqSeed.Length != MlKem768.SeedSize)
                PqSeed = MlKem768.GenerateSeed();
            if (PqEk == null || PqEk.Length != MlKem768.EkSize || PqDk == null || PqDk.Length != MlKem768.DkSize)
                MlKem768.KeyGenFromSeed(PqSeed, out PqEk, out PqDk);
        }
    }

    public sealed class ContactCard
    {
        public byte[] PubKey;
        public string DisplayName;
        public int Port;
        public List<string> Endpoints = new List<string>();
    }

    public sealed class SealedEnvelope
    {
        public string WireText;   // Pure Persian Ghazal or Prose (what ISP/network sees)
        public byte[] RawBytes;   // Raw encrypted envelope bytes before Persian cover
    }

    /// <summary>
    /// Obsidian PC3 Protocol Engine:
    /// - X25519 identity + ephemeral forward-secret message keys
    /// - HKDF-SHA256 root/message/call key derivation
    /// - AES-256-GCM authenticated encryption
    /// - Pure Persian Ghazal / Prose cover on the wire (zero plaintext metadata!)
    /// - Identical Safety Words and wire format across Windows (C#) and Android (Kotlin)
    /// </summary>
    public static class Pc3Engine
    {
        private const byte Magic = 0xC3;
        private const byte CardVersion = 0x02;
        private static readonly byte[] AdEnv = Encoding.UTF8.GetBytes("PC3-OBS-ENV");
        private static readonly byte[] AdCall = Encoding.UTF8.GetBytes("PC3-OBS-CALL");
        private static readonly byte[] InfoRoot = Encoding.UTF8.GetBytes("PC3 root");
        private static readonly byte[] InfoMsg = Encoding.UTF8.GetBytes("PC3 msg");
        private static readonly byte[] InfoCall = Encoding.UTF8.GetBytes("PC3 call");
        private static readonly byte[] TagSafety = Encoding.UTF8.GetBytes("PC3-safety");
        private static readonly byte[] TagCard = Encoding.UTF8.GetBytes("PC3-card");

        public static Identity CreateIdentity(string displayName)
        {
            byte[] priv, pub;
            X25519.GenerateKeyPair(out priv, out pub);
            var id = new Identity { PrivKey = priv, PubKey = pub, DisplayName = displayName ?? "کاربر آبسیدین" };
            id.EnsurePqKeys();
            return id;
        }

        public static string FingerprintHex(byte[] pubKey)
        {
            byte[] h = AesGcmNative.Sha256(TagCard, pubKey);
            var sb = new StringBuilder(16);
            for (int i = 0; i < 8; i++) sb.Append(h[i].ToString("x2"));
            return sb.ToString();
        }

        public static string ToHex(byte[] b)
        {
            if (b == null) return "";
            var sb = new StringBuilder(b.Length * 2);
            for (int i = 0; i < b.Length; i++) sb.Append(b[i].ToString("x2"));
            return sb.ToString();
        }

        public static byte[] FromHex(string s)
        {
            if (string.IsNullOrEmpty(s) || (s.Length & 1) == 1) return new byte[0];
            byte[] b = new byte[s.Length / 2];
            for (int i = 0; i < b.Length; i++) b[i] = Convert.ToByte(s.Substring(i * 2, 2), 16);
            return b;
        }

        private static int CompareBytes(byte[] a, byte[] b)
        {
            int n = Math.Min(a.Length, b.Length);
            for (int i = 0; i < n; i++)
            {
                if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
            }
            return a.Length.CompareTo(b.Length);
        }

        private static readonly string[] SafetyWords = new string[]
        {
            "آسمان","ستاره","مهتاب","خورشید","باران","نسیم","دریا","ساحل","جنگل","کوهستان",
            "چشمه","رودخانه","آبشار","دشت","صحرا","باغچه","شکوفه","لاله","نرگس","یاسمن",
            "سرو","صنوبر","چنار","بید","انار","بادام","پسته","زیتون","زعفران","گلاب",
            "پروانه","کبوتر","پرستو","بلبل","آهو","گوزن","عقاب","قو","ماهی","مرجان",
            "سپیده","سحرگاه","بامداد","نیمروز","عصر","غروب","شفق","شبنم","مه","ابری",
            "بهار","تابستان","پاییز","زمستان","فروردین","اردیبهشت","خرداد","تیر","مرداد","شهریور",
            "مهر","آبان","آذر","دی","بهمن","اسفند","شنبه","یکشنبه","دوشنبه","آدینه",
            "کوچه","خیابان","میدان","ایوان","حیاط","پنجره","دروازه","طاق","گنبد","مناره",
            "کاشی","فیروزه","لاجورد","زمرد","یاقوت","الماس","مروارید","عقیق","کهربا","صدف",
            "آینه","شمعدان","فانوس","چراغ","قالی","ابریشم","مخمل","حریر","دیبا","اطلس",
            "دفتر","قلم","مرکب","کاغذ","نامه","کتاب","دیوان","غزل","قصیده","رباعی",
            "ترانه","آواز","نغمه","ملودی","تار","سهتار","سنتور","کمانچه","نی","دف",
            "تنبک","عود","قانون","چنگ","رباب","آهنگ","ضرب","سکوت","پژواک","صدا",
            "لبخند","امید","آرامش","مهربانی","صداقت","وفاداری","شجاعت","حکمت","دانش","هنر",
            "خیال","رویا","خاطره","قصه","افسانه","حکایت","سفر","جاده","کاروان","منزل",
            "چای","قهوه","شربت","عسل","خرما","انجیر","توت","گیلاس","آلبالو","سیب",
            "گلابی","هلو","زردآلو","نارنگی","پرتقال","لیمو","خربزه","هندوانه","انگور","گردو",
            "فندق","دارچین","هل","میخک","نعناع","ریحان","آویشن","بابونه","بنفشه","نیلوفر",
            "ارکیده","مریم","شقایق","اقاقیا","نسترن","ارغوان","پونه","کاسنی","سوسن","سنبل",
            "سفید","نقره","طلا","آبی","سبز","سرخ","نارنجی","زرد","بنفش","نیلی",
            "روشن","شفاف","زلال","نرم","گرم","خنک","تازه","شیرین","خوشبو","دلنشین",
            "آرام","پایدار","ماندگار","استوار","بلند","عمیق","گسترده","سرسبز","خرم","آباد",
            "پاک","ساده","زیبا","نیکو","شایسته","بخشنده","صبور","دانا","بینا","بیدار",
            "هماهنگ","یکدل","همراه","همسفر","دوست","یار","رفیق","آشنا","میهمان","میزبان",
            "پگاه","طلوع","فروغ","تابش","درخشش","پرتو","سایه","نگاه","چشم","جان",
            "دل","روح","نفس","تپش","نبض","گرما"
        };

        /// <summary>4 deterministic Persian safety words identical on both peers' devices.</summary>
        public static string[] ComputeSafetyWords(byte[] pubA, byte[] pubB)
        {
            byte[] first = CompareBytes(pubA, pubB) <= 0 ? pubA : pubB;
            byte[] second = ReferenceEquals(first, pubA) ? pubB : pubA;
            byte[] hash = AesGcmNative.Sha256(TagSafety, first, second);
            string[] words = new string[4];
            for (int i = 0; i < 4; i++) words[i] = SafetyWords[hash[i]];
            return words;
        }

        /// <summary>Self identity words (for user's own card screen).</summary>
        public static string[] ComputeOwnWords(byte[] myPub)
        {
            byte[] hash = AesGcmNative.Sha256(TagCard, myPub);
            string[] words = new string[4];
            for (int i = 0; i < 4; i++) words[i] = SafetyWords[hash[i]];
            return words;
        }

        /// <summary>Encodes user's PC3 identity + direct endpoints as a pure Persian Ghazal card.</summary>
        public static string ExportContactCard(Identity id, int port, IList<string> endpoints)
        {
            byte[] nameBytes = Encoding.UTF8.GetBytes((id.DisplayName ?? "").Trim());
            if (nameBytes.Length > 60)
            {
                byte[] cut = new byte[60];
                Buffer.BlockCopy(nameBytes, 0, cut, 0, 60);
                nameBytes = cut;
            }
            string epJoined = endpoints != null ? string.Join(",", endpoints) : "";
            byte[] epBytes = Encoding.UTF8.GetBytes(epJoined);
            if (epBytes.Length > 300)
            {
                byte[] cut = new byte[300];
                Buffer.BlockCopy(epBytes, 0, cut, 0, 300);
                epBytes = cut;
            }

            // Layout: [ver=2][pub 32][port 2 BE][nameLen 1][name][epLen 2 BE][ep][XEd25519 sig 64]
            int bodyLen = 1 + 32 + 2 + 1 + nameBytes.Length + 2 + epBytes.Length;
            byte[] raw = new byte[bodyLen + 64];
            int p = 0;
            raw[p++] = CardVersion;
            Buffer.BlockCopy(id.PubKey, 0, raw, p, 32); p += 32;
            raw[p++] = (byte)((port >> 8) & 255);
            raw[p++] = (byte)(port & 255);
            raw[p++] = (byte)nameBytes.Length;
            Buffer.BlockCopy(nameBytes, 0, raw, p, nameBytes.Length); p += nameBytes.Length;
            raw[p++] = (byte)((epBytes.Length >> 8) & 255);
            raw[p++] = (byte)(epBytes.Length & 255);
            Buffer.BlockCopy(epBytes, 0, raw, p, epBytes.Length); p += epBytes.Length;

            byte[] body = new byte[p];
            Buffer.BlockCopy(raw, 0, body, 0, p);
            byte[] sig = XEd25519.Sign(id.PrivKey, body);
            Buffer.BlockCopy(sig, 0, raw, p, 64);

            return WireCodec.Dress(raw);
        }

        public static ContactCard ImportContactCard(string poemText)
        {
            byte[] raw = WireCodec.Undress(poemText);
            if (raw == null || raw.Length < 102 || raw[0] != CardVersion)
                throw new FormatException("کارت معرفی امضاشده معتبر نیست");

            int bodyLen = raw.Length - 64;
            byte[] body = new byte[bodyLen];
            Buffer.BlockCopy(raw, 0, body, 0, bodyLen);
            byte[] sig = new byte[64];
            Buffer.BlockCopy(raw, bodyLen, sig, 0, 64);

            int p = 1;
            byte[] pub = new byte[32];
            Buffer.BlockCopy(raw, p, pub, 0, 32); p += 32;
            if (!XEd25519.Verify(pub, body, sig))
                throw new FormatException("امضای رمزنگاری کارت تماس نامعتبر است (احتمال جعل)");
            int port = (raw[p] << 8) | raw[p + 1]; p += 2;
            int nl = raw[p++];
            if (p + nl + 2 > bodyLen) throw new FormatException("ساختار کارت ناقص است");
            string name = Encoding.UTF8.GetString(raw, p, nl); p += nl;
            int el = (raw[p] << 8) | raw[p + 1]; p += 2;
            if (p + el > bodyLen) throw new FormatException("آدرس‌های کارت ناقص است");
            string eps = Encoding.UTF8.GetString(raw, p, el);

            var card = new ContactCard { PubKey = pub, DisplayName = name, Port = port };
            if (!string.IsNullOrWhiteSpace(eps))
            {
                string[] parts = eps.Split(',');
                for (int i = 0; i < parts.Length; i++)
                {
                    string ep = parts[i].Trim();
                    if (ep.Length > 0) card.Endpoints.Add(ep);
                }
            }
            return card;
        }

        private static byte[] DeriveRootKey(byte[] myPriv, byte[] myPub, byte[] peerPub)
        {
            byte[] dhStatic = X25519.SharedSecret(myPriv, peerPub);
            byte[] first = CompareBytes(myPub, peerPub) <= 0 ? myPub : peerPub;
            byte[] second = ReferenceEquals(first, myPub) ? peerPub : myPub;
            byte[] salt = AesGcmNative.Sha256(TagSafety, first, second);
            return AesGcmNative.HkdfSha256(dhStatic, salt, InfoRoot, 32);
        }

        /// <summary>
        /// Encrypts any UTF-8 JSON payload for a specific peer using PC3 (static mutual DH + fresh ephemeral X25519 + AES-256-GCM)
        /// and dresses the ciphertext as a Persian Ghazal (or Persian Prose for large files).
        /// </summary>
        public static SealedEnvelope SealForPeer(Identity me, byte[] peerPub, byte kind, byte[] plaintext)
        {
            byte[] rootKey = DeriveRootKey(me.PrivKey, me.PubKey, peerPub);
            byte[] ephPriv, ephPub;
            X25519.GenerateKeyPair(out ephPriv, out ephPub);
            byte[] dhEph = X25519.SharedSecret(ephPriv, peerPub);
            byte[] nonce = AesGcmNative.RandomBytes(12);

            byte[] ikm = new byte[64];
            Buffer.BlockCopy(dhEph, 0, ikm, 0, 32);
            Buffer.BlockCopy(rootKey, 0, ikm, 32, 32);
            byte[] msgKey = AesGcmNative.HkdfSha256(ikm, nonce, InfoMsg, 32);

            byte[] aad = new byte[AdEnv.Length + 1 + 32 + 32];
            int ap = 0;
            Buffer.BlockCopy(AdEnv, 0, aad, ap, AdEnv.Length); ap += AdEnv.Length;
            aad[ap++] = kind;
            Buffer.BlockCopy(me.PubKey, 0, aad, ap, 32); ap += 32;
            Buffer.BlockCopy(ephPub, 0, aad, ap, 32);

            byte[] ct = AesGcmNative.Seal(msgKey, nonce, plaintext, aad);

            // Envelope: [0xC3][kind][senderPub 32][ephPub 32][nonce 12][ct+tag]
            byte[] env = new byte[2 + 32 + 32 + 12 + ct.Length];
            int ep = 0;
            env[ep++] = Magic;
            env[ep++] = kind;
            Buffer.BlockCopy(me.PubKey, 0, env, ep, 32); ep += 32;
            Buffer.BlockCopy(ephPub, 0, env, ep, 32); ep += 32;
            Buffer.BlockCopy(nonce, 0, env, ep, 12); ep += 12;
            Buffer.BlockCopy(ct, 0, env, ep, ct.Length);

            string wire = (kind == 3 || env.Length > 4500) ? Pc4Engine.EncodeCompactLatin(env) : WireCodec.Dress(env);
            return new SealedEnvelope { RawBytes = env, WireText = wire };
        }

        /// <summary>Opens a Persian Ghazal/Prose or Compact Latin (~L4:) wire message addressed to `me`.</summary>
        public static bool OpenFromWire(Identity me, string wireText, out byte[] senderPub, out byte kind, out byte[] plaintext)
        {
            byte[] env = Pc4Engine.DecodeWireBytes(wireText);
            return OpenFromRawBytes(me, env, out senderPub, out kind, out plaintext);
        }

        public static bool OpenFromRawBytes(Identity me, byte[] env, out byte[] senderPub, out byte kind, out byte[] plaintext)
        {
            senderPub = null;
            kind = 0;
            plaintext = null;
            try
            {
                if (env == null || env.Length < 2 + 32 + 32 + 12 + 16 || env[0] != Magic) return false;
                kind = env[1];
                senderPub = new byte[32];
                byte[] ephPub = new byte[32];
                byte[] nonce = new byte[12];
                Buffer.BlockCopy(env, 2, senderPub, 0, 32);
                Buffer.BlockCopy(env, 34, ephPub, 0, 32);
                Buffer.BlockCopy(env, 66, nonce, 0, 12);
                int ctLen = env.Length - 78;
                byte[] ct = new byte[ctLen];
                Buffer.BlockCopy(env, 78, ct, 0, ctLen);

                byte[] rootKey = DeriveRootKey(me.PrivKey, me.PubKey, senderPub);
                byte[] dhEph = X25519.SharedSecret(me.PrivKey, ephPub);
                byte[] ikm = new byte[64];
                Buffer.BlockCopy(dhEph, 0, ikm, 0, 32);
                Buffer.BlockCopy(rootKey, 0, ikm, 32, 32);
                byte[] msgKey = AesGcmNative.HkdfSha256(ikm, nonce, InfoMsg, 32);

                byte[] aad = new byte[AdEnv.Length + 1 + 32 + 32];
                int ap = 0;
                Buffer.BlockCopy(AdEnv, 0, aad, ap, AdEnv.Length); ap += AdEnv.Length;
                aad[ap++] = kind;
                Buffer.BlockCopy(senderPub, 0, aad, ap, 32); ap += 32;
                Buffer.BlockCopy(ephPub, 0, aad, ap, 32);

                plaintext = AesGcmNative.Open(msgKey, nonce, ct, aad);
                return plaintext != null;
            }
            catch
            {
                return false;
            }
        }

        /// <summary>Derives a 32-byte AES-256-GCM key for live encrypted voice calls between two peers.</summary>
        public static byte[] DeriveCallKey(Identity me, byte[] peerPub, string callId)
        {
            byte[] root = DeriveRootKey(me.PrivKey, me.PubKey, peerPub);
            byte[] salt = AesGcmNative.Sha256(Encoding.UTF8.GetBytes(callId ?? "call"));
            return AesGcmNative.HkdfSha256(root, salt, InfoCall, 32);
        }

        public static byte[] SealCallFrame(byte[] callKey, uint seq, byte[] pcm)
        {
            byte[] nonce = new byte[12];
            byte[] rnd = AesGcmNative.RandomBytes(8);
            Buffer.BlockCopy(rnd, 0, nonce, 0, 8);
            nonce[8] = (byte)(seq >> 24);
            nonce[9] = (byte)(seq >> 16);
            nonce[10] = (byte)(seq >> 8);
            nonce[11] = (byte)(seq & 255);

            byte[] aad = new byte[AdCall.Length + 4];
            Buffer.BlockCopy(AdCall, 0, aad, 0, AdCall.Length);
            Buffer.BlockCopy(nonce, 8, aad, AdCall.Length, 4);

            byte[] ct = AesGcmNative.Seal(callKey, nonce, pcm, aad);
            byte[] frame = new byte[12 + ct.Length];
            Buffer.BlockCopy(nonce, 0, frame, 0, 12);
            Buffer.BlockCopy(ct, 0, frame, 12, ct.Length);
            return frame;
        }

        public static byte[] OpenCallFrame(byte[] callKey, byte[] frame, out uint seq)
        {
            seq = 0;
            if (frame == null || frame.Length < 28) return null;
            byte[] nonce = new byte[12];
            Buffer.BlockCopy(frame, 0, nonce, 0, 12);
            seq = ((uint)nonce[8] << 24) | ((uint)nonce[9] << 16) | ((uint)nonce[10] << 8) | nonce[11];
            byte[] ct = new byte[frame.Length - 12];
            Buffer.BlockCopy(frame, 12, ct, 0, ct.Length);

            byte[] aad = new byte[AdCall.Length + 4];
            Buffer.BlockCopy(AdCall, 0, aad, 0, AdCall.Length);
            Buffer.BlockCopy(nonce, 8, aad, AdCall.Length, 4);
            return AesGcmNative.Open(callKey, nonce, ct, aad);
        }
    }
}
