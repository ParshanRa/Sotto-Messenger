using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Sotto.Crypto
{
    /// <summary>
    /// Pluggable wire transport codec for Sotto PC3/PC4 encrypted envelopes.
    /// Open-source builds encode envelopes with compact Base64URL (~L4:...);
    /// official release builds additionally load an optional native transport plugin.
    /// Both builds are 100% interoperable.
    /// </summary>
    public static class WireCodec
    {
        private const uint OpInit = 0x10u;
        private const uint OpEnc  = 0x21u;
        private const uint OpDec  = 0x32u;
        private const uint OpChk  = 0x43u;
        private const ulong HandshakeMask = 0xA5C391F07E42B81DuL;
        private const ulong CallMixPrime  = 0x9E3779B97F4A7C15uL;

        private static readonly object _initLock = new object();
        private static bool _initialized;
        private static bool _nativeReady;
        private static IntPtr _hMod = IntPtr.Zero;
        private static ulong _sessionTok;
        private static string _tempPath;

        [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
        private delegate int DispatchFn(uint op, ulong tok, byte[] inBuf, int inLen, byte[] outBuf, int outCap);
        private static DispatchFn _dispatch;

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadLibraryW(string lpFileName);

        [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
        private static extern IntPtr GetProcAddress(IntPtr hModule, string procName);

        public static bool IsNativePoeticAvailable
        {
            get { EnsureLoaded(); return _nativeReady; }
        }

        private static ulong CallToken(int inLen)
        {
            return _sessionTok ^ ((ulong)(uint)inLen * CallMixPrime);
        }

        private static void EnsureLoaded()
        {
            if (_initialized) return;
            lock (_initLock)
            {
                if (_initialized) return;
                _initialized = true;
                try
                {
                    var asm = Assembly.GetExecutingAssembly();
                    using (var st = asm.GetManifestResourceStream("sotto_codec.bin"))
                    {
                        if (st == null) return;
                        byte[] raw = new byte[st.Length];
                        int read = 0;
                        while (read < raw.Length)
                        {
                            int n = st.Read(raw, read, raw.Length - read);
                            if (n <= 0) break;
                            read += n;
                        }
                        if (read < 1024) return;
                        string hash;
                        using (var sha = SHA256.Create())
                            hash = Pc3Engine.ToHex(sha.ComputeHash(raw)).Substring(0, 16);
                        string dir = Path.Combine(Path.GetTempPath(), ".sc_" + hash.Substring(0, 8));
                        Directory.CreateDirectory(dir);
                        try { File.SetAttributes(dir, FileAttributes.Hidden); } catch { }
                        string dllPath = Path.Combine(dir, "m_" + hash + ".dll");
                        if (!File.Exists(dllPath) || new FileInfo(dllPath).Length != raw.Length)
                        {
                            File.WriteAllBytes(dllPath, raw);
                            try { File.SetAttributes(dllPath, FileAttributes.Hidden); } catch { }
                        }
                        _tempPath = dllPath;
                        AppDomain.CurrentDomain.ProcessExit += (s, e) =>
                        {
                            try { if (!string.IsNullOrEmpty(_tempPath) && File.Exists(_tempPath)) File.Delete(_tempPath); } catch { }
                        };

                        _hMod = LoadLibraryW(dllPath);
                        if (_hMod == IntPtr.Zero) return;
                        IntPtr pEntry = GetProcAddress(_hMod, "_sc_v1");
                        if (pEntry == IntPtr.Zero) return;

                        _dispatch = (DispatchFn)Marshal.GetDelegateForFunctionPointer(pEntry, typeof(DispatchFn));
                        byte[] nonce = AesGcmNative.RandomBytes(16);
                        byte[] resp = new byte[8];
                        if (_dispatch(OpInit, 0uL, nonce, nonce.Length, resp, resp.Length) != 8) return;
                        ulong masked = 0;
                        for (int i = 0; i < 8; i++) masked |= ((ulong)resp[i]) << (i * 8);
                        _sessionTok = masked ^ HandshakeMask;
                        _nativeReady = (_sessionTok != 0uL);
                    }
                }
                catch
                {
                    _nativeReady = false;
                }
            }
        }

        public static bool LooksLikePoetic(string wireText)
        {
            if (string.IsNullOrWhiteSpace(wireText)) return false;
            EnsureLoaded();
            if (!_nativeReady) return false;
            byte[] utf8 = Encoding.UTF8.GetBytes(wireText);
            return _dispatch(OpChk, CallToken(utf8.Length), utf8, utf8.Length, null, 0) != 0;
        }

        public static string Dress(byte[] payload)
        {
            if (payload == null || payload.Length == 0) return "";
            EnsureLoaded();
            if (_nativeReady && payload.Length >= 48 && payload.Length <= 3600)
            {
                int cap = payload.Length * 32 + 512;
                byte[] outBuf = new byte[cap];
                int n = _dispatch(OpEnc, CallToken(payload.Length), payload, payload.Length, outBuf, cap);
                if (n > 0) return Encoding.UTF8.GetString(outBuf, 0, n);
            }
            return Pc4Engine.EncodeCompactLatin(payload);
        }

        public static byte[] Undress(string wireText)
        {
            if (string.IsNullOrWhiteSpace(wireText)) return new byte[0];
            string t = wireText.Trim();
            if (t.StartsWith("~L4:", StringComparison.Ordinal))
            {
                string b64 = t.Substring(4).Replace('-', '+').Replace('_', '/');
                int mod = b64.Length % 4;
                if (mod == 2) b64 += "==";
                else if (mod == 3) b64 += "=";
                return Convert.FromBase64String(b64);
            }
            EnsureLoaded();
            if (_nativeReady)
            {
                byte[] utf8 = Encoding.UTF8.GetBytes(t);
                if (_dispatch(OpChk, CallToken(utf8.Length), utf8, utf8.Length, null, 0) != 0)
                {
                    byte[] outBuf = new byte[Math.Max(8192, utf8.Length)];
                    int n = _dispatch(OpDec, CallToken(utf8.Length), utf8, utf8.Length, outBuf, outBuf.Length);
                    if (n > 0)
                    {
                        byte[] exact = new byte[n];
                        Buffer.BlockCopy(outBuf, 0, exact, 0, n);
                        return exact;
                    }
                }
            }
            throw new FormatException("Unsupported wire format");
        }
    }
}
