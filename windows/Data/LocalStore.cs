using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Web.Script.Serialization;
using Sotto.Crypto;

namespace Sotto.Data
{
    public sealed class ContactRecord
    {
        public string Id { get; set; }
        public string Name { get; set; }
        public string PubHex { get; set; }
        public int Port { get; set; }
        public List<string> Endpoints { get; set; }
        public bool Verified { get; set; }
        public bool KeyChangedWarning { get; set; }
        public bool Pinned { get; set; }
        public bool Muted { get; set; }
        public bool Favourite { get; set; }
        public bool Archived { get; set; }
        public string ChatType { get; set; } // "dm" | "group" | "channel"
        public bool IsSelf { get; set; }
        public long LastSeen { get; set; }
        public int Unread { get; set; }
        public string Bio { get; set; }
        public string AvatarB64 { get; set; }
        public Pc4SessionState Pc4 { get; set; }

        public ContactRecord()
        {
            Endpoints = new List<string>();
            Bio = "";
            AvatarB64 = "";
            ChatType = "dm";
            Pc4 = new Pc4SessionState();
        }
    }

    public sealed class MessageRecord
    {
        public string Id { get; set; }
        public string PeerId { get; set; }
        public bool FromMe { get; set; }
        public string Kind { get; set; }       // text, image, voice, file
        public string Body { get; set; }
        public string FileName { get; set; }
        public string Mime { get; set; }
        public string LocalPath { get; set; }
        public long FileSize { get; set; }
        public int DurationSec { get; set; }
        public string WireText { get; set; }   // Exact Persian Ghazal / Prose on the wire (for X-Ray!)
        public long Timestamp { get; set; }
        public bool Delivered { get; set; }
        public bool Acked { get; set; }
        public bool Read { get; set; }
        public bool RelayedToMesh { get; set; }
        public string Reaction { get; set; }
        public string ReplyToId { get; set; }
        public string ReplyToSender { get; set; }
        public string ReplyToBody { get; set; }
        public bool Starred { get; set; }
        public bool Pinned { get; set; }
        public bool Edited { get; set; }
        public bool Deleted { get; set; }
        public string IntroPubHex { get; set; }
        public string IntroName { get; set; }
        public int IntroPort { get; set; }
        public string IntroEndpoints { get; set; }
    }

    public sealed class BlindDropRecord
    {
        public string DropId { get; set; }
        public string TargetTag { get; set; }   // SHA256("OBS-DROP" || peerPub)[0..16] hex (blind!)
        public string WireText { get; set; }    // Pure PC3-encrypted Persian Ghazal/Prose
        public long ExpiresAt { get; set; }
    }

    public sealed class UserPrefs
    {
        public string Theme { get; set; }
        public string AccentHex { get; set; }
        public int FontSize { get; set; }
        public int BubbleRadius { get; set; }
        public bool CompactMode { get; set; }
        public bool EnterToSend { get; set; }
        public string LockPin { get; set; }
        public string LockAuxHex { get; set; } // Always 128 hex chars (64B): random noise when unset, or salt(16)+pbkdf2(32)+pad(16) when Wipe PIN set (plausible deniability!)
        public int SidebarWidth { get; set; }
        public int ListenPort { get; set; }
        public bool HomeNodeMode { get; set; }
        public bool FriendMeshEnabled { get; set; }
        public string BridgeHost { get; set; }
        public string BridgeSecret { get; set; }
        public string ManualPublicAddress { get; set; }
        public bool DhtEnabled { get; set; }
        public bool AllowPrivateTunnel { get; set; }
        public bool VolunteerRelayMode { get; set; }
        public bool BlindRelaysEnabled { get; set; }
        public string CustomRelays { get; set; }
        public string Bio { get; set; }
        public string AvatarB64 { get; set; }
        public bool ShakeToConnectEnabled { get; set; }
        public string Language { get; set; }

        public UserPrefs()
        {
            Theme = "sotto_light";
            AccentHex = "#1DAA61";
            FontSize = 14;
            BubbleRadius = 8;
            CompactMode = false;
            EnterToSend = true;
            LockPin = "";
            LockAuxHex = Pc3Engine.ToHex(AesGcmNative.RandomBytes(64));
            SidebarWidth = 380;
            ListenPort = 48291;
            HomeNodeMode = false;
            FriendMeshEnabled = true;
            BridgeHost = "";
            BridgeSecret = "";
            ManualPublicAddress = "";
            DhtEnabled = true;
            AllowPrivateTunnel = false;
            VolunteerRelayMode = false;
            BlindRelaysEnabled = true;
            CustomRelays = "";
            Bio = "در دسترس روی سوتو";
            AvatarB64 = "";
            ShakeToConnectEnabled = true;
            Language = "fa";
        }
    }

    internal sealed class VaultPayload
    {
        public string DisplayName { get; set; }
        public string PrivHex { get; set; }
        public string PubHex { get; set; }
        public string PqSeedHex { get; set; }
        public UserPrefs Prefs { get; set; }
        public List<ContactRecord> Contacts { get; set; }
        public List<MessageRecord> Messages { get; set; }
        public List<BlindDropRecord> BlindDrops { get; set; }
        public List<string> OneTimeTokens { get; set; }
        public List<string> PeerCache { get; set; }
        public List<string> SeenPc3Hashes { get; set; }
    }

    /// <summary>Encrypted local vault storing PC3 identity, verified contacts, multi-open message history, and media.</summary>
    public sealed class LocalStore
    {
        private readonly object _lock = new object();
        private readonly string _dir;
        private readonly string _mediaDir;
        private readonly string _vaultPath;
        private readonly string _keyPath;
        private readonly JavaScriptSerializer _json;
        private byte[] _vaultKey;

        public Identity Me { get; private set; }
        public UserPrefs Prefs { get; private set; }
        public List<ContactRecord> Contacts { get; private set; }
        public List<MessageRecord> Messages { get; private set; }
        public List<BlindDropRecord> BlindDrops { get; private set; }
        public List<string> OneTimeTokens { get; private set; }
        public List<string> PeerCache { get; private set; }
        public List<string> SeenPc3Hashes { get; private set; }
        private readonly HashSet<string> _seenPc3Set = new HashSet<string>();
        public string MediaDir { get { return _mediaDir; } }
        public string DataDir { get { return _dir; } }

        public LocalStore(string customDir)
        {
            if (!string.IsNullOrWhiteSpace(customDir))
                _dir = customDir;
            else
            {
                string envDir = Environment.GetEnvironmentVariable("OBSIDIAN_DATA_DIR");
                _dir = !string.IsNullOrWhiteSpace(envDir)
                    ? envDir
                    : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "ObsidianMessenger");
            }
            Directory.CreateDirectory(_dir);
            _mediaDir = Path.Combine(_dir, "media");
            Directory.CreateDirectory(_mediaDir);
            _vaultPath = Path.Combine(_dir, "vault.pc3");
            _keyPath = Path.Combine(_dir, "vault.key");
            _json = new JavaScriptSerializer { MaxJsonLength = 64 * 1024 * 1024 };

            Prefs = new UserPrefs();
            Contacts = new List<ContactRecord>();
            Messages = new List<MessageRecord>();
            BlindDrops = new List<BlindDropRecord>();
            OneTimeTokens = new List<string>();
            PeerCache = new List<string>();
            SeenPc3Hashes = new List<string>();
            LoadOrInitKey();
            Load();
        }

        public string VaultKeyError { get; private set; }

        private static readonly byte[] DpapiMagic = new byte[] { 0x4F, 0x42, 0x44, 0x50 }; // "OBDP"

        private bool SaveKeyDpapi(byte[] rawKey)
        {
            try
            {
                byte[] prot = System.Security.Cryptography.ProtectedData.Protect(rawKey, null, System.Security.Cryptography.DataProtectionScope.CurrentUser);
                byte[] outBytes = new byte[4 + prot.Length];
                Buffer.BlockCopy(DpapiMagic, 0, outBytes, 0, 4);
                Buffer.BlockCopy(prot, 0, outBytes, 4, prot.Length);
                string tmp = _keyPath + ".tmp";
                File.WriteAllBytes(tmp, outBytes);
                try
                {
                    if (File.Exists(_keyPath)) File.Replace(tmp, _keyPath, null, true);
                    else File.Move(tmp, _keyPath);
                }
                catch
                {
                    if (File.Exists(_keyPath)) File.Delete(_keyPath);
                    File.Move(tmp, _keyPath);
                }
                return true;
            }
            catch (Exception ex)
            {
                // Fail-closed: NEVER fall back to writing a raw unprotected key on disk!
                VaultKeyError = "خطا در محافظت DPAPI از کلید خزانه: " + ex.Message;
                return false;
            }
        }

        private void LoadOrInitKey()
        {
            VaultKeyError = null;
            if (File.Exists(_keyPath))
            {
                byte[] k = File.ReadAllBytes(_keyPath);
                if (k.Length > 4 && k[0] == DpapiMagic[0] && k[1] == DpapiMagic[1] && k[2] == DpapiMagic[2] && k[3] == DpapiMagic[3])
                {
                    try
                    {
                        byte[] prot = new byte[k.Length - 4];
                        Buffer.BlockCopy(k, 4, prot, 0, prot.Length);
                        byte[] unprot = System.Security.Cryptography.ProtectedData.Unprotect(prot, null, System.Security.Cryptography.DataProtectionScope.CurrentUser);
                        if (unprot != null && unprot.Length == 32) { _vaultKey = unprot; return; }
                    }
                    catch { }
                    // Fail-closed: DO NOT overwrite existing vault or generate a new key!
                    _vaultKey = null;
                    VaultKeyError = "کلید رمزنگاری این دستگاه با خزانه هم‌خوانی ندارد؛ فایل‌های خزانه دست‌نخورده حفظ شدند.";
                    return;
                }
                if (k.Length == 32)
                {
                    // Seamless auto-migration from legacy raw vault.key to Windows DPAPI
                    if (SaveKeyDpapi(k)) { _vaultKey = k; return; }
                    _vaultKey = null;
                    return;
                }
                // Corrupt key file — fail-closed!
                _vaultKey = null;
                VaultKeyError = "فایل کلید خزانه خراب است؛ فایل‌های خزانه دست‌نخورده حفظ شدند.";
                return;
            }
            if (File.Exists(_vaultPath))
            {
                // Vault exists without key file — fail-closed so we NEVER overwrite user data!
                _vaultKey = null;
                VaultKeyError = "فایل کلید خزانه یافت نشد؛ خزانهٔ فعلی برای جلوگیری از حذف اطلاعات دست‌نخورده ماند.";
                return;
            }
            byte[] fresh = AesGcmNative.RandomBytes(32);
            if (SaveKeyDpapi(fresh)) _vaultKey = fresh;
            else _vaultKey = null;
        }

        public bool BackupAndResetCorruptVault()
        {
            lock (_lock)
            {
                try
                {
                    string stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
                    if (File.Exists(_vaultPath)) File.Move(_vaultPath, _vaultPath + ".bak-" + stamp);
                    if (File.Exists(_keyPath)) File.Move(_keyPath, _keyPath + ".bak-" + stamp);
                    VaultKeyError = null;
                    Me = null;
                    Contacts = new List<ContactRecord>();
                    Messages = new List<MessageRecord>();
                    BlindDrops = new List<BlindDropRecord>();
                    OneTimeTokens = new List<string>();
                    PeerCache = new List<string>();
                    SeenPc3Hashes = new List<string>();
                    _seenPc3Set.Clear();
                    byte[] fresh = AesGcmNative.RandomBytes(32);
                    if (!SaveKeyDpapi(fresh)) { _vaultKey = null; return false; }
                    _vaultKey = fresh;
                    return true;
                }
                catch (Exception ex)
                {
                    VaultKeyError = ex.Message;
                    return false;
                }
            }
        }

        private static bool ConstantTimeEquals(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int diff = 0;
            for (int i = 0; i < a.Length; i++) diff |= a[i] ^ b[i];
            return diff == 0;
        }

        public bool HasLockPin
        {
            get { return Prefs != null && !string.IsNullOrWhiteSpace(Prefs.LockPin); }
        }

        public void SetPin(string plainPin)
        {
            lock (_lock)
            {
                string trimmed = (plainPin ?? "").Trim();
                if (trimmed.Length == 0)
                {
                    Prefs.LockPin = "";
                    Prefs.LockAuxHex = Pc3Engine.ToHex(AesGcmNative.RandomBytes(64));
                }
                else
                {
                    byte[] salt = AesGcmNative.RandomBytes(16);
                    byte[] dk;
                    using (var kdf = new System.Security.Cryptography.Rfc2898DeriveBytes(trimmed, salt, 60000))
                        dk = kdf.GetBytes(32);
                    Prefs.LockPin = "pbkdf2$v1$" + Pc3Engine.ToHex(salt) + "$" + Pc3Engine.ToHex(dk);
                    if (string.IsNullOrEmpty(Prefs.LockAuxHex) || Prefs.LockAuxHex.Length != 128)
                        Prefs.LockAuxHex = Pc3Engine.ToHex(AesGcmNative.RandomBytes(64));
                }
                SaveLocked();
            }
        }

        public bool SetWipePin(string currentNormalPin, string newWipePin, out string error)
        {
            error = "";
            lock (_lock)
            {
                if (!HasLockPin) { error = "ابتدا باید رمز ورود اصلی را تنظیم کنید."; return false; }
                if (!VerifyPin(currentNormalPin)) { error = "رمز ورود اصلی اشتباه است."; return false; }
                string w = (newWipePin ?? "").Trim();
                if (w.Length < 4) { error = "رمز نابودی باید حداقل ۴ رقم/کاراکتر باشد."; return false; }
                if (VerifyPin(w)) { error = "رمز نابودی نمی‌تواند با رمز ورود اصلی یکسان باشد."; return false; }
                byte[] salt = AesGcmNative.RandomBytes(16);
                byte[] dk;
                using (var kdf = new System.Security.Cryptography.Rfc2898DeriveBytes(w, salt, 60000))
                    dk = kdf.GetBytes(32);
                byte[] pad = AesGcmNative.RandomBytes(16);
                byte[] blob = new byte[64];
                Buffer.BlockCopy(salt, 0, blob, 0, 16);
                Buffer.BlockCopy(dk, 0, blob, 16, 32);
                Buffer.BlockCopy(pad, 0, blob, 48, 16);
                Prefs.LockAuxHex = Pc3Engine.ToHex(blob);
                SaveLocked();
                return true;
            }
        }

        public bool ClearWipePin(string currentNormalPin, out string error)
        {
            error = "";
            lock (_lock)
            {
                if (!HasLockPin) { error = "رمز ورود اصلی تنظیم نشده است."; return false; }
                if (!VerifyPin(currentNormalPin)) { error = "رمز ورود اصلی اشتباه است."; return false; }
                // Overwrite with indistinguishable 64B random noise
                Prefs.LockAuxHex = Pc3Engine.ToHex(AesGcmNative.RandomBytes(64));
                SaveLocked();
                return true;
            }
        }

        /// <summary>Returns 1=NormalUnlock, 2=EmergencyWipe, 0=Invalid.</summary>
        public int CheckPinOrWipe(string candidate)
        {
            if (VerifyPin(candidate)) return 1;
            string aux = (Prefs != null && Prefs.LockAuxHex != null) ? Prefs.LockAuxHex.Trim() : "";
            string cand = (candidate ?? "").Trim();
            if (aux.Length == 128 && cand.Length > 0)
            {
                try
                {
                    byte[] raw = Pc3Engine.FromHex(aux);
                    if (raw.Length == 64)
                    {
                        byte[] salt = new byte[16];
                        byte[] expected = new byte[32];
                        Buffer.BlockCopy(raw, 0, salt, 0, 16);
                        Buffer.BlockCopy(raw, 16, expected, 0, 32);
                        byte[] actual;
                        using (var kdf = new System.Security.Cryptography.Rfc2898DeriveBytes(cand, salt, 60000))
                            actual = kdf.GetBytes(32);
                        if (ConstantTimeEquals(actual, expected)) return 2;
                    }
                }
                catch { }
            }
            return 0;
        }

        private static void SecureWipePath(string path)
        {
            try
            {
                if (!File.Exists(path)) return;
                long len = new FileInfo(path).Length;
                if (len > 0 && len <= 128 * 1024 * 1024)
                {
                    using (var fs = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.None))
                    {
                        byte[] zeros = new byte[Math.Min(65536, (int)len)];
                        long rem = len;
                        while (rem > 0)
                        {
                            int chunk = (int)Math.Min(zeros.Length, rem);
                            fs.Write(zeros, 0, chunk);
                            rem -= chunk;
                        }
                        fs.Flush();
                    }
                }
                File.Delete(path);
            }
            catch { try { File.Delete(path); } catch { } }
        }

        /// <summary>Irreversibly wipes vault, keys, media, contacts, messages, temp files and resets to fresh install.</summary>
        public void ExecuteEmergencyWipe()
        {
            lock (_lock)
            {
                try
                {
                    if (Directory.Exists(_mediaDir))
                    {
                        foreach (string f in Directory.GetFiles(_mediaDir, "*", SearchOption.AllDirectories))
                            SecureWipePath(f);
                    }
                    if (Directory.Exists(_dir))
                    {
                        foreach (string f in Directory.GetFiles(_dir, "*", SearchOption.TopDirectoryOnly))
                            SecureWipePath(f);
                    }
                    string tmpView = Path.Combine(Path.GetTempPath(), "sotto_view");
                    if (Directory.Exists(tmpView))
                    {
                        foreach (string f in Directory.GetFiles(tmpView, "*", SearchOption.AllDirectories))
                            SecureWipePath(f);
                    }
                }
                catch { }

                Me = null;
                Prefs = new UserPrefs();
                Contacts = new List<ContactRecord>();
                Messages = new List<MessageRecord>();
                BlindDrops = new List<BlindDropRecord>();
                OneTimeTokens = new List<string>();
                PeerCache = new List<string>();
                SeenPc3Hashes = new List<string>();
                _seenPc3Set.Clear();
                VaultKeyError = null;
                _vaultKey = null;
                try { Directory.CreateDirectory(_dir); Directory.CreateDirectory(_mediaDir); } catch { }
            }
        }

        public bool VerifyPin(string candidate)
        {
            string stored = (Prefs != null && Prefs.LockPin != null) ? Prefs.LockPin.Trim() : "";
            if (stored.Length == 0) return true;
            string cand = (candidate ?? "").Trim();
            if (stored.StartsWith("pbkdf2$v1$", StringComparison.Ordinal))
            {
                string[] parts = stored.Split('$');
                if (parts.Length != 4) return false;
                try
                {
                    byte[] salt = Pc3Engine.FromHex(parts[2]);
                    byte[] expected = Pc3Engine.FromHex(parts[3]);
                    byte[] actual;
                    using (var kdf = new System.Security.Cryptography.Rfc2898DeriveBytes(cand, salt, 60000))
                        actual = kdf.GetBytes(expected.Length);
                    return ConstantTimeEquals(actual, expected);
                }
                catch { return false; }
            }
            // Legacy plaintext PIN check with immediate auto-migration to salted PBKDF2
            if (cand == stored)
            {
                SetPin(cand);
                return true;
            }
            return false;
        }

        private void TryDeleteMediaFileLocked(string localPath)
        {
            if (string.IsNullOrWhiteSpace(localPath)) return;
            try
            {
                string full = Path.GetFullPath(localPath);
                string mediaRoot = Path.GetFullPath(_mediaDir);
                if (!full.StartsWith(mediaRoot, StringComparison.OrdinalIgnoreCase)) return;
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (!string.IsNullOrEmpty(Messages[i].LocalPath) &&
                        string.Equals(Path.GetFullPath(Messages[i].LocalPath), full, StringComparison.OrdinalIgnoreCase))
                        return;
                }
                if (File.Exists(full))
                {
                    try
                    {
                        long len = new FileInfo(full).Length;
                        if (len > 0 && len <= 64 * 1024 * 1024)
                        {
                            using (var fs = new FileStream(full, FileMode.Open, FileAccess.Write, FileShare.None))
                            {
                                byte[] zeros = new byte[Math.Min(65536, (int)len)];
                                long rem = len;
                                while (rem > 0)
                                {
                                    int chunk = (int)Math.Min(zeros.Length, rem);
                                    fs.Write(zeros, 0, chunk);
                                    rem -= chunk;
                                }
                                fs.Flush();
                            }
                        }
                    }
                    catch { }
                    File.Delete(full);
                }
            }
            catch { }
        }

        public bool HasIdentity { get { return Me != null && Me.PrivKey != null && Me.PrivKey.Length == 32; } }

        public void InitIdentity(string displayName)
        {
            lock (_lock)
            {
                if (_vaultKey == null && string.IsNullOrEmpty(VaultKeyError)) LoadOrInitKey();
                Me = Pc3Engine.CreateIdentity(string.IsNullOrWhiteSpace(displayName) ? "کاربر سوتو" : displayName.Trim());
                EnsureSelfContact();
                SaveLocked();
            }
        }

        public void UpdateDisplayName(string newName)
        {
            lock (_lock)
            {
                if (Me == null) return;
                Me.DisplayName = newName.Trim();
                SaveLocked();
            }
        }

        public void EnsureSelfContact()
        {
            if (Me == null) return;
            string myId = Pc3Engine.ToHex(Me.PubKey);
            ContactRecord existing = null;
            for (int i = 0; i < Contacts.Count; i++)
            {
                if (Contacts[i].IsSelf || Contacts[i].Id == myId) { existing = Contacts[i]; break; }
            }
            if (existing == null)
            {
                Contacts.Insert(0, new ContactRecord
                {
                    Id = myId,
                    Name = "یادداشت‌های امن من",
                    PubHex = myId,
                    IsSelf = true,
                    Verified = true,
                    Pinned = true,
                    LastSeen = DateTimeOffset.UtcNow.ToUnixTimeSeconds()
                });
            }
        }

        public ContactRecord UpsertContact(byte[] pubKey, string name, int port, IList<string> endpoints)
        {
            lock (_lock)
            {
                string id = Pc3Engine.ToHex(pubKey);
                ContactRecord c = null;
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == id) { c = Contacts[i]; break; }
                }
                if (c == null)
                {
                    c = new ContactRecord
                    {
                        Id = id,
                        PubHex = id,
                        Name = string.IsNullOrWhiteSpace(name) ? ("مخاطب " + id.Substring(0, 6)) : name.Trim(),
                        Port = port > 0 ? port : 48291,
                        IsSelf = Me != null && id == Pc3Engine.ToHex(Me.PubKey)
                    };
                    Contacts.Add(c);
                }
                else
                {
                    if (!string.IsNullOrWhiteSpace(name) && !c.IsSelf) c.Name = name.Trim();
                    if (port > 0) c.Port = port;
                }
                if (endpoints != null)
                {
                    for (int i = 0; i < endpoints.Count; i++)
                    {
                        string ep = endpoints[i].Trim();
                        if (ep.Length > 0 && !c.Endpoints.Contains(ep)) c.Endpoints.Add(ep);
                    }
                }
                c.LastSeen = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                SaveLocked();
                return c;
            }
        }

        public bool DeleteContact(string peerId)
        {
            if (string.IsNullOrEmpty(peerId)) return false;
            lock (_lock)
            {
                ContactRecord target = null;
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId) { target = Contacts[i]; break; }
                }
                if (target == null || target.IsSelf) return false;
                Contacts.Remove(target);
                var oldPaths = new List<string>();
                for (int i = Messages.Count - 1; i >= 0; i--)
                {
                    if (Messages[i].PeerId == peerId)
                    {
                        if (!string.IsNullOrEmpty(Messages[i].LocalPath)) oldPaths.Add(Messages[i].LocalPath);
                        Messages.RemoveAt(i);
                    }
                }
                for (int i = 0; i < oldPaths.Count; i++) TryDeleteMediaFileLocked(oldPaths[i]);
                SaveLocked();
                return true;
            }
        }

        public ContactRecord FindContact(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                    if (Contacts[i].Id == peerId) return Contacts[i];
                return null;
            }
        }

        public Pc4SessionState GetOrCreatePc4State(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId)
                    {
                        if (Contacts[i].Pc4 == null) Contacts[i].Pc4 = new Pc4SessionState();
                        return Contacts[i].Pc4;
                    }
                }
                return null;
            }
        }

        public bool AddMessage(MessageRecord msg)
        {
            lock (_lock)
            {
                long lastTs = 0;
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msg.Id)
                    {
                        if (msg.Delivered && !Messages[i].Delivered) { Messages[i].Delivered = true; SaveLocked(); }
                        return false;
                    }
                    if (Messages[i].PeerId == msg.PeerId) lastTs = Messages[i].Timestamp;
                }
                if (!msg.FromMe && lastTs > 0 && msg.Timestamp <= lastTs)
                {
                    long nowSec = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    msg.Timestamp = Math.Max(nowSec, lastTs + 1);
                }
                Messages.Add(msg);
                SaveLocked();
                return true;
            }
        }

        public List<MessageRecord> GetMessages(string peerId)
        {
            lock (_lock)
            {
                var list = new List<MessageRecord>();
                for (int i = 0; i < Messages.Count; i++)
                    if (Messages[i].PeerId == peerId) list.Add(Messages[i]);
                return list;
            }
        }

        public List<string> GetRecentMessageIds(string peerId, int maxCount)
        {
            var msgs = GetMessages(peerId);
            var ids = new List<string>();
            int start = Math.Max(0, msgs.Count - maxCount);
            for (int i = start; i < msgs.Count; i++) ids.Add(msgs[i].Id);
            return ids;
        }

        public List<MessageRecord> GetSentMessagesMissingFrom(string peerId, HashSet<string> remoteIds, int maxCount)
        {
            var msgs = GetMessages(peerId);
            var missing = new List<MessageRecord>();
            int start = Math.Max(0, msgs.Count - 80);
            for (int i = start; i < msgs.Count && missing.Count < maxCount; i++)
            {
                var m = msgs[i];
                if (m.FromMe && !string.IsNullOrEmpty(m.WireText) && (remoteIds == null || !remoteIds.Contains(m.Id)))
                    missing.Add(m);
            }
            return missing;
        }

        public MessageRecord GetLastMessage(string peerId)
        {
            lock (_lock)
            {
                for (int i = Messages.Count - 1; i >= 0; i--)
                    if (Messages[i].PeerId == peerId) return Messages[i];
                return null;
            }
        }

        public List<MessageRecord> GetPendingOutbox(string peerId)
        {
            lock (_lock)
            {
                var list = new List<MessageRecord>();
                for (int i = 0; i < Messages.Count; i++)
                {
                    var m = Messages[i];
                    if (m.FromMe && !m.Delivered && (string.IsNullOrEmpty(peerId) || m.PeerId == peerId))
                        list.Add(m);
                }
                return list;
            }
        }

        public void UpdateProfile(string newName, string newBio, string newAvatarB64)
        {
            lock (_lock)
            {
                if (Me != null && !string.IsNullOrWhiteSpace(newName)) Me.DisplayName = newName.Trim();
                if (newBio != null) Prefs.Bio = newBio.Trim();
                if (newAvatarB64 != null) Prefs.AvatarB64 = newAvatarB64;
                SaveLocked();
            }
        }

        public void UpdateContactProfile(string peerId, string name, string bio, string avatarB64)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId)
                    {
                        var c = Contacts[i];
                        bool changed = false;
                        if (!string.IsNullOrWhiteSpace(name) && !c.IsSelf && c.Name != name.Trim()) { c.Name = name.Trim(); changed = true; }
                        if (bio != null && c.Bio != bio) { c.Bio = bio; changed = true; }
                        if (!string.IsNullOrEmpty(avatarB64) && c.AvatarB64 != avatarB64) { c.AvatarB64 = avatarB64; changed = true; }
                        if (changed) SaveLocked();
                        return;
                    }
                }
            }
        }

        public void MarkDelivered(string msgId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].Delivered = true; SaveLocked(); return; }
                }
            }
        }

        public void MarkAcked(string msgId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].Delivered = true; Messages[i].Acked = true; SaveLocked(); return; }
                }
            }
        }

        public void MarkRead(string msgId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId)
                    {
                        Messages[i].Delivered = true;
                        Messages[i].Acked = true;
                        Messages[i].Read = true;
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void MarkAllSentReadForPeer(string peerId)
        {
            lock (_lock)
            {
                bool changed = false;
                for (int i = 0; i < Messages.Count; i++)
                {
                    var m = Messages[i];
                    if (m.PeerId == peerId && m.FromMe && (!m.Delivered || !m.Acked || !m.Read))
                    {
                        m.Delivered = true;
                        m.Acked = true;
                        m.Read = true;
                        changed = true;
                    }
                }
                if (changed) SaveLocked();
            }
        }

        public void IncrementUnread(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId && !Contacts[i].IsSelf)
                    {
                        Contacts[i].Unread++;
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void UpdateContactLastSeen(string peerId, long tsSec)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId)
                    {
                        if (tsSec > Contacts[i].LastSeen)
                        {
                            Contacts[i].LastSeen = tsSec;
                            SaveLocked();
                        }
                        return;
                    }
                }
            }
        }

        public ContactRecord CreateLocalGroupOrChannel(string name, string type)
        {
            lock (_lock)
            {
                string cleanType = type == "channel" ? "channel" : "group";
                string rnd = Pc3Engine.ToHex(AesGcmNative.RandomBytes(32));
                var c = new ContactRecord
                {
                    Id = rnd,
                    Name = string.IsNullOrWhiteSpace(name) ? (cleanType == "channel" ? "کانال جدید" : "گروه جدید") : name.Trim(),
                    PubHex = rnd,
                    ChatType = cleanType,
                    LastSeen = DateTimeOffset.UtcNow.ToUnixTimeSeconds()
                };
                Contacts.Add(c);
                SaveLocked();
                return c;
            }
        }

        public bool RemoveMessage(string msgId)
        {
            lock (_lock)
            {
                for (int i = Messages.Count - 1; i >= 0; i--)
                {
                    if (Messages[i].Id == msgId)
                    {
                        string oldPath = Messages[i].LocalPath;
                        Messages.RemoveAt(i);
                        TryDeleteMediaFileLocked(oldPath);
                        SaveLocked();
                        return true;
                    }
                }
                return false;
            }
        }

        public void SetMessageReaction(string msgId, string emoji)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].Reaction = emoji ?? ""; SaveLocked(); return; }
                }
            }
        }

        public void EditMessageBody(string msgId, string newBody)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].Body = newBody ?? ""; Messages[i].WireText = ""; Messages[i].Edited = true; SaveLocked(); return; }
                }
            }
        }

        public void MarkMessageDeletedForEveryone(string msgId)
        {
            lock (_lock)
            {
                for (int i = Messages.Count - 1; i >= 0; i--)
                {
                    if (Messages[i].Id == msgId)
                    {
                        string oldPath = Messages[i].LocalPath;
                        Messages.RemoveAt(i);
                        TryDeleteMediaFileLocked(oldPath);
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void ToggleMessageStar(string msgId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].Starred = !Messages[i].Starred; SaveLocked(); return; }
                }
            }
        }

        public void ToggleMessagePin(string msgId)
        {
            lock (_lock)
            {
                int idx = -1;
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { idx = i; break; }
                }
                if (idx < 0) return;
                string peer = Messages[idx].PeerId;
                bool next = !Messages[idx].Pinned;
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].PeerId == peer) Messages[i].Pinned = false;
                }
                Messages[idx].Pinned = next;
                SaveLocked();
            }
        }

        public void ToggleContactPin(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                    if (Contacts[i].Id == peerId) { Contacts[i].Pinned = !Contacts[i].Pinned; SaveLocked(); return; }
            }
        }

        public void ToggleContactMute(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                    if (Contacts[i].Id == peerId) { Contacts[i].Muted = !Contacts[i].Muted; SaveLocked(); return; }
            }
        }

        public void ToggleContactFavourite(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                    if (Contacts[i].Id == peerId) { Contacts[i].Favourite = !Contacts[i].Favourite; SaveLocked(); return; }
            }
        }

        public void ToggleContactArchived(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId)
                    {
                        Contacts[i].Archived = !Contacts[i].Archived;
                        if (Contacts[i].Archived) Contacts[i].Pinned = false;
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void ToggleContactUnread(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId)
                    {
                        Contacts[i].Unread = Contacts[i].Unread > 0 ? 0 : 1;
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void ClearChatMessages(string peerId)
        {
            lock (_lock)
            {
                var toDelete = new List<string>();
                for (int i = Messages.Count - 1; i >= 0; i--)
                {
                    if (Messages[i].PeerId == peerId)
                    {
                        if (!string.IsNullOrEmpty(Messages[i].LocalPath)) toDelete.Add(Messages[i].LocalPath);
                        Messages.RemoveAt(i);
                    }
                }
                for (int i = 0; i < toDelete.Count; i++) TryDeleteMediaFileLocked(toDelete[i]);
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId) Contacts[i].Unread = 0;
                }
                SaveLocked();
            }
        }

        public void MarkRelayed(string msgId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Messages.Count; i++)
                {
                    if (Messages[i].Id == msgId) { Messages[i].RelayedToMesh = true; SaveLocked(); return; }
                }
            }
        }

        public string CreateOneTimeToken()
        {
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                long exp = now + 86400L; // 24-hour expiry
                string tok = Pc3Engine.ToHex(AesGcmNative.RandomBytes(16)); // 128-bit burn token
                PruneExpiredTokensLocked(now);
                OneTimeTokens.Add(tok + ":" + exp);
                while (OneTimeTokens.Count > 20) OneTimeTokens.RemoveAt(0);
                SaveLocked();
                return tok;
            }
        }

        private void PruneExpiredTokensLocked(long nowSec)
        {
            for (int i = OneTimeTokens.Count - 1; i >= 0; i--)
            {
                string entry = OneTimeTokens[i];
                int sep = entry.IndexOf(':');
                if (sep > 0)
                {
                    long exp;
                    if (long.TryParse(entry.Substring(sep + 1), out exp) && exp < nowSec)
                        OneTimeTokens.RemoveAt(i);
                }
            }
        }

        public bool ConsumeOneTimeToken(string tok)
        {
            if (string.IsNullOrWhiteSpace(tok)) return false;
            string clean = tok.Trim().ToLowerInvariant();
            // Strict full 128-bit (32 hex chars) burn token required — no 8-char prefix accepted!
            if (clean.Length != 32) return false;
            byte[] cleanBytes = Encoding.ASCII.GetBytes(clean);
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                PruneExpiredTokensLocked(now);
                for (int i = 0; i < OneTimeTokens.Count; i++)
                {
                    string entry = OneTimeTokens[i];
                    int sep = entry.IndexOf(':');
                    string rawTok = (sep > 0 ? entry.Substring(0, sep) : entry).ToLowerInvariant();
                    if (rawTok.Length == 32 && ConstantTimeEquals(Encoding.ASCII.GetBytes(rawTok), cleanBytes))
                    {
                        OneTimeTokens.RemoveAt(i);
                        SaveLocked();
                        return true;
                    }
                }
                return false;
            }
        }

        public bool CheckAndRecordPc3Hash(string hash)
        {
            if (string.IsNullOrEmpty(hash)) return false;
            lock (_lock)
            {
                if (_seenPc3Set.Contains(hash)) return true;
                _seenPc3Set.Add(hash);
                SeenPc3Hashes.Add(hash);
                while (SeenPc3Hashes.Count > 2000)
                {
                    string oldest = SeenPc3Hashes[0];
                    SeenPc3Hashes.RemoveAt(0);
                    _seenPc3Set.Remove(oldest);
                }
                SaveLocked();
                return false;
            }
        }

        public void AcknowledgeKeyChange(string peerId)
        {
            lock (_lock)
            {
                for (int i = 0; i < Contacts.Count; i++)
                {
                    if (Contacts[i].Id == peerId && Contacts[i].KeyChangedWarning)
                    {
                        Contacts[i].KeyChangedWarning = false;
                        SaveLocked();
                        return;
                    }
                }
            }
        }

        public void AddBlindDrop(BlindDropRecord drop)
        {
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                for (int i = BlindDrops.Count - 1; i >= 0; i--)
                    if (BlindDrops[i].ExpiresAt < now) BlindDrops.RemoveAt(i);
                for (int i = 0; i < BlindDrops.Count; i++)
                    if (BlindDrops[i].DropId == drop.DropId) return;
                if (BlindDrops.Count >= 200) BlindDrops.RemoveAt(0);
                BlindDrops.Add(drop);
                SaveLocked();
            }
        }

        public List<BlindDropRecord> TakeBlindDropsForTag(string targetTag)
        {
            lock (_lock)
            {
                long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                var found = new List<BlindDropRecord>();
                for (int i = BlindDrops.Count - 1; i >= 0; i--)
                {
                    if (BlindDrops[i].ExpiresAt < now) { BlindDrops.RemoveAt(i); continue; }
                    if (BlindDrops[i].TargetTag == targetTag)
                    {
                        found.Add(BlindDrops[i]);
                        BlindDrops.RemoveAt(i);
                    }
                }
                if (found.Count > 0) SaveLocked();
                found.Reverse();
                return found;
            }
        }

        private static readonly byte[] MediaMagic = new byte[] { 0x53, 0x45, 0x4E, 0x43 }; // "SENC"
        private static readonly byte[] MediaSalt = Encoding.UTF8.GetBytes("SOTTO-MEDIA-V1");
        private static readonly byte[] MediaInfo = Encoding.UTF8.GetBytes("file-enc");

        private byte[] DeriveMediaKey()
        {
            if (_vaultKey == null || _vaultKey.Length != 32) return null;
            return AesGcmNative.HkdfSha256(_vaultKey, MediaSalt, MediaInfo, 32);
        }

        public string SaveMediaFile(string fileName, byte[] data)
        {
            string safe = Path.GetFileName(fileName ?? "file.bin");
            char[] bad = Path.GetInvalidFileNameChars();
            for (int i = 0; i < bad.Length; i++) safe = safe.Replace(bad[i], '_');
            string uniq = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds().ToString() + "_" + safe + ".senc";
            string full = Path.Combine(_mediaDir, uniq);
            byte[] mk = DeriveMediaKey();
            if (mk != null)
            {
                byte[] nonce = AesGcmNative.RandomBytes(12);
                byte[] ct = AesGcmNative.Seal(mk, nonce, data ?? new byte[0], MediaSalt);
                byte[] blob = new byte[4 + 12 + ct.Length];
                Buffer.BlockCopy(MediaMagic, 0, blob, 0, 4);
                Buffer.BlockCopy(nonce, 0, blob, 4, 12);
                Buffer.BlockCopy(ct, 0, blob, 16, ct.Length);
                File.WriteAllBytes(full, blob);
                return full;
            }
            File.WriteAllBytes(full, data ?? new byte[0]);
            return full;
        }

        public byte[] ReadMediaBytes(string localPath)
        {
            if (string.IsNullOrWhiteSpace(localPath) || !File.Exists(localPath)) return null;
            byte[] raw = File.ReadAllBytes(localPath);
            if (raw.Length >= 32 && raw[0] == MediaMagic[0] && raw[1] == MediaMagic[1] && raw[2] == MediaMagic[2] && raw[3] == MediaMagic[3])
            {
                byte[] mk = DeriveMediaKey();
                if (mk == null) return null;
                byte[] nonce = new byte[12];
                byte[] ct = new byte[raw.Length - 16];
                Buffer.BlockCopy(raw, 4, nonce, 0, 12);
                Buffer.BlockCopy(raw, 16, ct, 0, ct.Length);
                return AesGcmNative.Open(mk, nonce, ct, MediaSalt);
            }
            return raw;
        }

        public string MaterializeTempMedia(string localPath, string originalFileName)
        {
            byte[] pt = ReadMediaBytes(localPath);
            if (pt == null) return null;
            string tmpDir = Path.Combine(Path.GetTempPath(), "sotto_view");
            Directory.CreateDirectory(tmpDir);
            string safe = Path.GetFileName(string.IsNullOrWhiteSpace(originalFileName) ? Path.GetFileName(localPath) : originalFileName);
            if (safe.EndsWith(".senc", StringComparison.OrdinalIgnoreCase)) safe = safe.Substring(0, safe.Length - 5);
            char[] bad = Path.GetInvalidFileNameChars();
            for (int i = 0; i < bad.Length; i++) safe = safe.Replace(bad[i], '_');
            string outPath = Path.Combine(tmpDir, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds().ToString() + "_" + safe);
            File.WriteAllBytes(outPath, pt);
            return outPath;
        }

        public void Save()
        {
            lock (_lock) { SaveLocked(); }
        }

        private void SaveLocked()
        {
            // Fail-closed: NEVER overwrite vault if key unwrap/wrap failed
            if (!string.IsNullOrEmpty(VaultKeyError) || _vaultKey == null || _vaultKey.Length != 32) return;
            var vp = new VaultPayload
            {
                DisplayName = Me != null ? Me.DisplayName : "",
                PrivHex = Me != null ? Pc3Engine.ToHex(Me.PrivKey) : "",
                PubHex = Me != null ? Pc3Engine.ToHex(Me.PubKey) : "",
                PqSeedHex = (Me != null && Me.PqSeed != null) ? Pc3Engine.ToHex(Me.PqSeed) : "",
                Prefs = Prefs,
                Contacts = Contacts,
                Messages = Messages,
                BlindDrops = BlindDrops,
                OneTimeTokens = OneTimeTokens,
                PeerCache = PeerCache,
                SeenPc3Hashes = SeenPc3Hashes
            };
            byte[] pt = Encoding.UTF8.GetBytes(_json.Serialize(vp));
            byte[] nonce = AesGcmNative.RandomBytes(12);
            byte[] aad = Encoding.UTF8.GetBytes("OBSIDIAN-VAULT-V1");
            byte[] ct = AesGcmNative.Seal(_vaultKey, nonce, pt, aad);
            byte[] blob = new byte[12 + ct.Length];
            Buffer.BlockCopy(nonce, 0, blob, 0, 12);
            Buffer.BlockCopy(ct, 0, blob, 12, ct.Length);

            string tmp = _vaultPath + ".tmp";
            File.WriteAllBytes(tmp, blob);
            try
            {
                if (File.Exists(_vaultPath)) File.Replace(tmp, _vaultPath, null, true);
                else File.Move(tmp, _vaultPath);
            }
            catch
            {
                if (File.Exists(_vaultPath)) File.Delete(_vaultPath);
                File.Move(tmp, _vaultPath);
            }
        }

        private void Load()
        {
            if (!string.IsNullOrEmpty(VaultKeyError) || _vaultKey == null || _vaultKey.Length != 32) return;
            if (!File.Exists(_vaultPath)) return;
            try
            {
                byte[] blob = File.ReadAllBytes(_vaultPath);
                if (blob.Length < 28) return;
                byte[] nonce = new byte[12];
                byte[] ct = new byte[blob.Length - 12];
                Buffer.BlockCopy(blob, 0, nonce, 0, 12);
                Buffer.BlockCopy(blob, 12, ct, 0, ct.Length);
                byte[] pt = AesGcmNative.Open(_vaultKey, nonce, ct, Encoding.UTF8.GetBytes("OBSIDIAN-VAULT-V1"));
                if (pt == null)
                {
                    VaultKeyError = "رمزگشایی خزانه ناموفق بود؛ کلید خزانه با فایل vault.pc3 هم‌خوانی ندارد. فایل‌های خزانه دست‌نخورده حفظ شدند.";
                    return;
                }
                var vp = _json.Deserialize<VaultPayload>(Encoding.UTF8.GetString(pt));
                if (vp == null) return;
                if (!string.IsNullOrEmpty(vp.PrivHex) && !string.IsNullOrEmpty(vp.PubHex))
                {
                    Me = new Identity
                    {
                        DisplayName = vp.DisplayName ?? "کاربر سوتو",
                        PrivKey = Pc3Engine.FromHex(vp.PrivHex),
                        PubKey = Pc3Engine.FromHex(vp.PubHex),
                        PqSeed = !string.IsNullOrEmpty(vp.PqSeedHex) ? Pc3Engine.FromHex(vp.PqSeedHex) : null
                    };
                    bool upgradedPq = Me.PqSeed == null || Me.PqSeed.Length != MlKem768.SeedSize;
                    Me.EnsurePqKeys();
                    if (upgradedPq) SaveLocked();
                }
                if (vp.Prefs != null)
                {
                    Prefs = vp.Prefs;
                    if (!string.IsNullOrEmpty(Prefs.Bio) && (Prefs.Bio.Contains("آبسیدین") || Prefs.Bio.Contains("Obsidian")))
                    {
                        Prefs.Bio = Prefs.Bio.Replace("آبسیدین", "سوتو").Replace("Obsidian", "Sotto");
                    }
                }
                if (vp.Contacts != null)
                {
                    Contacts = vp.Contacts;
                    for (int i = 0; i < Contacts.Count; i++)
                        if (Contacts[i].Pc4 == null) Contacts[i].Pc4 = new Pc4SessionState();
                }
                if (vp.Messages != null) Messages = vp.Messages;
                if (vp.BlindDrops != null) BlindDrops = vp.BlindDrops;
                if (vp.OneTimeTokens != null) OneTimeTokens = vp.OneTimeTokens;
                if (vp.PeerCache != null) PeerCache = vp.PeerCache;
                if (vp.SeenPc3Hashes != null)
                {
                    SeenPc3Hashes = vp.SeenPc3Hashes;
                    _seenPc3Set.Clear();
                    for (int i = 0; i < SeenPc3Hashes.Count; i++) _seenPc3Set.Add(SeenPc3Hashes[i]);
                }
                EnsureSelfContact();
            }
            catch { }
        }
    }
}
