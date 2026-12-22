using System;
using System.Collections.Generic;
using System.Text;

namespace Sotto.Crypto
{
    public sealed class Pc4DhEntry
    {
        public string Tag { get; set; }       // First 8 bytes of DhPub as 16 hex chars
        public string PrivHex { get; set; }   // 32B X25519 private key
        public string PubHex { get; set; }    // 32B X25519 public key
        public string BaseRkHex { get; set; } // 32B Root Key associated with this DH ratchet key
        public string PqSsHex { get; set; }   // 32B ML-KEM-768 shared secret active for this epoch
    }

    public sealed class Pc4RecvChain
    {
        public string PeerDhHex { get; set; } // 32B peer DH ratchet pubkey
        public string CkHex { get; set; }     // 32B current receiving chain key
        public int NextN { get; set; }        // Next expected message index
        public string RkHex { get; set; }     // 32B root key derived for this chain
        public string PqSsHex { get; set; }   // 32B ML-KEM-768 shared secret
        public Dictionary<string, string> Skipped { get; set; } // "n" -> msgKeyHex

        public Pc4RecvChain() { Skipped = new Dictionary<string, string>(); }
    }

    /// <summary>
    /// Persistent per-contact PC4 Post-Quantum Double Ratchet + Replay Guard state.
    /// Serialized cleanly inside the encrypted LocalStore vault.
    /// </summary>
    public sealed class Pc4SessionState
    {
        public string PeerPqEkHex { get; set; }       // 1184B ML-KEM-768 peer public key
        public string PqSecretHex { get; set; }       // 32B latest established ML-KEM-768 shared secret
        public uint PqEpoch { get; set; }             // Increments on each ML-KEM-768 re-encapsulation
        public string CallPqSecretHex { get; set; }   // 32B deterministic glare-free ML-KEM-768 secret for voice calls
        public uint CallPqEpoch { get; set; }         // Epoch for CallPqSecretHex
        public int MsgsSincePq { get; set; }          // Triggers fresh ML-KEM-768 re-encaps every 20 messages

        // Current sending chain
        public string SendDhPubHex { get; set; }      // 32B current sending DH pubkey
        public string SendRefTagHex { get; set; }     // 8B (16 hex) referenced peer DH pub prefix (or 16 zeros on PQ epoch reset)
        public string SendCkHex { get; set; }         // 32B current sending symmetric ratchet chain key
        public int SendN { get; set; }                // Next sending message counter

        // Latest authenticated peer DH state (for next DH Ratchet turn)
        public string ActivePeerDhHex { get; set; }
        public string ActiveRkHex { get; set; }
        public bool NeedDhRatchetOnSend { get; set; }
        public bool PeerConfirmedPc4 { get; set; }

        // Bounded rings for glare-free async multi-path delivery & out-of-order decryption
        public List<Pc4DhEntry> MyDhRing { get; set; }
        public List<Pc4RecvChain> RecvChains { get; set; }
        public List<string> SeenNonces { get; set; }  // Replay Guard (last 256 nonces)

        public Pc4SessionState()
        {
            PeerPqEkHex = "";
            PqSecretHex = "";
            CallPqSecretHex = "";
            SendDhPubHex = "";
            SendRefTagHex = "0000000000000000";
            SendCkHex = "";
            ActivePeerDhHex = "";
            ActiveRkHex = "";
            MyDhRing = new List<Pc4DhEntry>();
            RecvChains = new List<Pc4RecvChain>();
            SeenNonces = new List<string>();
        }

        public bool HasPeerPqEk { get { return !string.IsNullOrEmpty(PeerPqEkHex) && PeerPqEkHex.Length == MlKem768.EkSize * 2; } }
        public bool IsPostQuantumActive { get { return !string.IsNullOrEmpty(PqSecretHex) && PqSecretHex.Length == 64; } }
    }

    public sealed class Pc4OpenResult
    {
        public bool Ok;
        public bool UsedPc4;
        public bool IsReplay;
        public bool NeedPqSync;
        public byte[] SenderPub;
        public byte Kind;
        public byte[] Plaintext;
    }

    /// <summary>64-packet sliding-window replay guard for live encrypted voice call frames.</summary>
    public sealed class CallReplayGuard
    {
        private readonly object _lock = new object();
        private bool _init;
        private uint _maxSeq;
        private ulong _mask;

        public void Reset()
        {
            lock (_lock) { _init = false; _maxSeq = 0; _mask = 0UL; }
        }

        public bool Accept(uint seq)
        {
            lock (_lock)
            {
                if (!_init) { _init = true; _maxSeq = seq; _mask = 1UL; return true; }
                if (seq > _maxSeq)
                {
                    uint diff = seq - _maxSeq;
                    _mask = diff >= 64 ? 1UL : ((_mask << (int)diff) | 1UL);
                    _maxSeq = seq;
                    return true;
                }
                uint delta = _maxSeq - seq;
                if (delta >= 64) return false;
                ulong bit = 1UL << (int)delta;
                if ((_mask & bit) != 0UL) return false;
                _mask |= bit;
                return true;
            }
        }
    }

    /// <summary>
    /// Obsidian PC4 Post-Quantum Hybrid Protocol Engine:
    /// - NIST FIPS 203 ML-KEM-768 + X25519 Hybrid Key Agreement (quantum-safe + classical-safe!)
    /// - Signal-style Double Ratchet (Symmetric KDF Chain Forward Secrecy + X25519 DH Ratchet Post-Compromise Security)
    /// - Apple PQ3-style Periodic ML-KEM-768 Re-Encapsulation (every 20 messages -> Post-Quantum PCS!)
    /// - Glare-free multi-chain state + Sliding-Window Replay Guard (100% safe across multi-path async transports!)
    /// - 100% byte-for-byte interoperable with Android Pc4Engine.kt.
    /// </summary>
    public static class Pc4Engine
    {
        public const byte MagicPc4 = 0xC4;
        public const byte FlagHasPqCt = 0x01;
        public const byte FlagHasRatchet = 0x02;
        public const int PqRekeyInterval = 20;
        private const int MaxSkip = 64;
        private const int MaxRing = 6;
        private const int MaxSeenNonces = 256;
        private const int HeaderBaseLen = 95; // 1+1+1+32+32+8+4+4+12

        private static readonly byte[] AdPc4Env = Encoding.UTF8.GetBytes("PC4-OBS-ENV");
        private static readonly byte[] TagEpoch = Encoding.UTF8.GetBytes("PC4-EPOCH-V1");
        private static readonly byte[] InfoEpochRk = Encoding.UTF8.GetBytes("PC4-EPOCH-RK");
        private static readonly byte[] InfoRkStep = Encoding.UTF8.GetBytes("PC4-RK-V1");
        private static readonly byte[] TagCall = Encoding.UTF8.GetBytes("PC4-CALL-V1");
        private static readonly byte[] InfoCall = Encoding.UTF8.GetBytes("PC4 call");
        private static readonly byte[] OneByte = new byte[] { 0x01 };
        private static readonly byte[] TwoByte = new byte[] { 0x02 };

        private static int CompareBytes(byte[] a, byte[] b)
        {
            int n = Math.Min(a.Length, b.Length);
            for (int i = 0; i < n; i++)
                if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
            return a.Length.CompareTo(b.Length);
        }

        private static byte[] Uint32Be(uint v)
        {
            return new byte[] { (byte)(v >> 24), (byte)(v >> 16), (byte)(v >> 8), (byte)(v & 255) };
        }

        private static uint ReadUint32Be(byte[] b, int off)
        {
            return ((uint)b[off] << 24) | ((uint)b[off + 1] << 16) | ((uint)b[off + 2] << 8) | b[off + 3];
        }

        private static byte[] Concat(params byte[][] parts)
        {
            int len = 0;
            for (int i = 0; i < parts.Length; i++) if (parts[i] != null) len += parts[i].Length;
            byte[] res = new byte[len];
            int p = 0;
            for (int i = 0; i < parts.Length; i++)
            {
                if (parts[i] != null && parts[i].Length > 0)
                {
                    Buffer.BlockCopy(parts[i], 0, res, p, parts[i].Length);
                    p += parts[i].Length;
                }
            }
            return res;
        }

        private static void KdfRoot(byte[] rk32, byte[] dhOut32, byte[] pqSs32, out byte[] nextRk, out byte[] nextCk)
        {
            byte[] ikm = (pqSs32 != null && pqSs32.Length == 32) ? Concat(dhOut32, pqSs32) : dhOut32;
            byte[] out64 = AesGcmNative.HkdfSha256(ikm, rk32, InfoRkStep, 64);
            nextRk = new byte[32];
            nextCk = new byte[32];
            Buffer.BlockCopy(out64, 0, nextRk, 0, 32);
            Buffer.BlockCopy(out64, 32, nextCk, 0, 32);
        }

        private static void KdfChain(byte[] ck32, out byte[] nextCk, out byte[] msgKey)
        {
            msgKey = AesGcmNative.HmacSha256(ck32, OneByte);
            nextCk = AesGcmNative.HmacSha256(ck32, TwoByte);
        }

        private static byte[] DeriveEpochSeed(byte[] myPub, byte[] peerPub, byte[] dhStatic, byte[] dhEph, byte[] pqSs, uint pqEpoch)
        {
            byte[] first = CompareBytes(myPub, peerPub) <= 0 ? myPub : peerPub;
            byte[] second = ReferenceEquals(first, myPub) ? peerPub : myPub;
            byte[] salt = Sha3.Sha3_256(TagEpoch, first, second, Uint32Be(pqEpoch));
            byte[] ikm = Concat(dhStatic, dhEph, pqSs);
            return AesGcmNative.HkdfSha256(ikm, salt, InfoEpochRk, 32);
        }

        public static bool SetPeerPqEk(Pc4SessionState state, byte[] peerPqEk)
        {
            if (state == null || !MlKem768.ValidateEk(peerPqEk)) return false;
            string hex = Pc3Engine.ToHex(peerPqEk);
            if (string.Equals(state.PeerPqEkHex, hex, StringComparison.OrdinalIgnoreCase)) return false;
            state.PeerPqEkHex = hex;
            // Peer rotated or first provided PQ key -> force fresh PQ epoch on next send
            state.SendDhPubHex = "";
            state.SendCkHex = "";
            return true;
        }

        public static string PqKeyFingerprint(byte[] pqEk)
        {
            if (pqEk == null || pqEk.Length != MlKem768.EkSize) return "";
            byte[] h = Sha3.Sha3_256(pqEk);
            return Pc3Engine.ToHex(h).Substring(0, 12).ToUpperInvariant();
        }

        /// <summary>
        /// Smart sealer: uses full Post-Quantum PC4 (ML-KEM-768 + X25519 + Double Ratchet) whenever
        /// peer's ML-KEM-768 public key is known; gracefully falls back to PC3 only for cold bootstrap handshakes.
        /// </summary>
        public static SealedEnvelope SealForPeerSmart(Identity me, byte[] peerPub, Pc4SessionState state, byte kind, byte[] plaintext, bool forcePqRekey)
        {
            if (state == null || !state.HasPeerPqEk)
                return Pc3Engine.SealForPeer(me, peerPub, kind, plaintext);

            me.EnsurePqKeys();
            lock (state)
            {
                bool needPqEpoch = forcePqRekey ||
                    string.IsNullOrEmpty(state.SendDhPubHex) ||
                    string.IsNullOrEmpty(state.SendCkHex) ||
                    !state.IsPostQuantumActive ||
                    state.MsgsSincePq >= PqRekeyInterval;

                byte flags = FlagHasRatchet;
                byte[] pqCt = null;
                byte[] dhPub;
                byte[] refTag8;
                uint epoch;
                int msgNum;
                byte[] msgKey;

                if (needPqEpoch)
                {
                    byte[] peerEk = Pc3Engine.FromHex(state.PeerPqEkHex);
                    byte[] pqSs;
                    if (!MlKem768.Encaps(peerEk, out pqSs, out pqCt))
                        return Pc3Engine.SealForPeer(me, peerPub, kind, plaintext);

                    flags |= FlagHasPqCt;
                    state.PqEpoch = state.PqEpoch + 1u;
                    epoch = state.PqEpoch;
                    state.PqSecretHex = Pc3Engine.ToHex(pqSs);
                    UpdateCallPqSecret(state, epoch, pqSs, me.PubKey, peerPub);
                    state.MsgsSincePq = 0;

                    byte[] newDhPriv, newDhPub;
                    X25519.GenerateKeyPair(out newDhPriv, out newDhPub);
                    byte[] dhStatic = X25519.SharedSecret(me.PrivKey, peerPub);
                    byte[] dhEph = X25519.SharedSecret(newDhPriv, peerPub);
                    byte[] epochSeed = DeriveEpochSeed(me.PubKey, peerPub, dhStatic, dhEph, pqSs, epoch);
                    byte[] newRk, sendCk;
                    KdfRoot(epochSeed, dhEph, pqSs, out newRk, out sendCk);

                    AddMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs);
                    state.SendDhPubHex = Pc3Engine.ToHex(newDhPub);
                    state.SendRefTagHex = "0000000000000000";
                    state.NeedDhRatchetOnSend = false;

                    byte[] nextCk;
                    KdfChain(sendCk, out nextCk, out msgKey);
                    state.SendCkHex = Pc3Engine.ToHex(nextCk);
                    msgNum = 0;
                    state.SendN = 1;
                    state.MsgsSincePq = 1;
                    dhPub = newDhPub;
                    refTag8 = new byte[8];
                }
                else if (state.NeedDhRatchetOnSend && !string.IsNullOrEmpty(state.ActivePeerDhHex) &&
                         state.ActivePeerDhHex.Length == 64 && !string.IsNullOrEmpty(state.ActiveRkHex) && state.ActiveRkHex.Length == 64)
                {
                    // DH Ratchet step (Post-Compromise Security on every reply turn!)
                    byte[] peerDh = Pc3Engine.FromHex(state.ActivePeerDhHex);
                    byte[] baseRk = Pc3Engine.FromHex(state.ActiveRkHex);
                    byte[] pqSs = Pc3Engine.FromHex(state.PqSecretHex);
                    byte[] newDhPriv, newDhPub;
                    X25519.GenerateKeyPair(out newDhPriv, out newDhPub);
                    byte[] dhOut = X25519.SharedSecret(newDhPriv, peerDh);
                    byte[] newRk, sendCk;
                    KdfRoot(baseRk, dhOut, pqSs, out newRk, out sendCk);

                    AddMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs);
                    state.SendDhPubHex = Pc3Engine.ToHex(newDhPub);
                    refTag8 = new byte[8];
                    Buffer.BlockCopy(peerDh, 0, refTag8, 0, 8);
                    state.SendRefTagHex = Pc3Engine.ToHex(refTag8);
                    state.NeedDhRatchetOnSend = false;

                    byte[] nextCk;
                    KdfChain(sendCk, out nextCk, out msgKey);
                    state.SendCkHex = Pc3Engine.ToHex(nextCk);
                    msgNum = 0;
                    state.SendN = 1;
                    state.MsgsSincePq++;
                    dhPub = newDhPub;
                    epoch = state.PqEpoch;
                }
                else
                {
                    // Symmetric KDF Chain step (Forward Secrecy on every message!)
                    byte[] curCk = Pc3Engine.FromHex(state.SendCkHex);
                    byte[] nextCk;
                    KdfChain(curCk, out nextCk, out msgKey);
                    state.SendCkHex = Pc3Engine.ToHex(nextCk);
                    msgNum = state.SendN;
                    state.SendN = msgNum + 1;
                    state.MsgsSincePq++;
                    dhPub = Pc3Engine.FromHex(state.SendDhPubHex);
                    refTag8 = Pc3Engine.FromHex(state.SendRefTagHex);
                    if (refTag8.Length != 8) refTag8 = new byte[8];
                    epoch = state.PqEpoch;
                }

                byte[] nonce = AesGcmNative.RandomBytes(12);
                int hdrLen = HeaderBaseLen + (pqCt != null ? MlKem768.CtSize : 0);
                byte[] header = new byte[hdrLen];
                int p = 0;
                header[p++] = MagicPc4;
                header[p++] = flags;
                header[p++] = kind;
                Buffer.BlockCopy(me.PubKey, 0, header, p, 32); p += 32;
                Buffer.BlockCopy(dhPub, 0, header, p, 32); p += 32;
                Buffer.BlockCopy(refTag8, 0, header, p, 8); p += 8;
                byte[] epBe = Uint32Be(epoch);
                Buffer.BlockCopy(epBe, 0, header, p, 4); p += 4;
                byte[] mnBe = Uint32Be((uint)msgNum);
                Buffer.BlockCopy(mnBe, 0, header, p, 4); p += 4;
                Buffer.BlockCopy(nonce, 0, header, p, 12); p += 12;
                if (pqCt != null) { Buffer.BlockCopy(pqCt, 0, header, p, MlKem768.CtSize); p += MlKem768.CtSize; }

                byte[] aad = Concat(AdPc4Env, header);
                byte[] ct = AesGcmNative.Seal(msgKey, nonce, plaintext, aad);
                byte[] env = Concat(header, ct);
                // Compact Latin Base64URL (~L4:) for media (kind==3) or huge envelopes (>4500B -> 5x smaller than PersianProse!), Persian Ghazal for text!
                string wire = (kind == 3 || env.Length > 4500) ? EncodeCompactLatin(env) : WireCodec.Dress(env);
                return new SealedEnvelope { RawBytes = env, WireText = wire };
            }
        }

        public static string EncodeCompactLatin(byte[] env)
        {
            return "~L4:" + Convert.ToBase64String(env).Replace('+', '-').Replace('/', '_').TrimEnd('=');
        }

        public static byte[] DecodeWireBytes(string wireText)
        {
            if (string.IsNullOrEmpty(wireText)) return null;
            string t = wireText.Trim();
            if (t.StartsWith("~L4:"))
            {
                string b64 = t.Substring(4).Replace('-', '+').Replace('_', '/');
                int mod = b64.Length % 4;
                if (mod == 2) b64 += "==";
                else if (mod == 3) b64 += "=";
                try { return Convert.FromBase64String(b64); } catch { return null; }
            }
            return WireCodec.Undress(t);
        }

        /// <summary>
        /// Opens either a PC4 (0xC4 Post-Quantum Double Ratchet) or PC3 (0xC3 bootstrap) Persian wire message.
        /// Verifies AES-256-GCM tag BEFORE committing any ratchet state or replay nonce!
        /// </summary>
        public static Pc4OpenResult OpenFromWireSmart(Identity me, string wireText, Func<string, Pc4SessionState> getStateForSender)
        {
            var res = new Pc4OpenResult();
            try
            {
                byte[] env = DecodeWireBytes(wireText);
                if (env == null || env.Length < 4) return res;

                if (env[0] == 0xC3)
                {
                    byte[] sp; byte k; byte[] pt;
                    if (Pc3Engine.OpenFromRawBytes(me, env, out sp, out k, out pt))
                    {
                        res.Ok = true; res.UsedPc4 = false; res.SenderPub = sp; res.Kind = k; res.Plaintext = pt;
                    }
                    return res;
                }

                if (env[0] != MagicPc4 || env.Length < HeaderBaseLen + 16) return res;
                me.EnsurePqKeys();

                byte flags = env[1];
                byte kind = env[2];
                bool hasPqCt = (flags & FlagHasPqCt) != 0;
                int hdrLen = HeaderBaseLen + (hasPqCt ? MlKem768.CtSize : 0);
                if (env.Length < hdrLen + 16) return res;

                byte[] senderPub = new byte[32];
                byte[] dhPub = new byte[32];
                byte[] refTag8 = new byte[8];
                byte[] nonce = new byte[12];
                Buffer.BlockCopy(env, 3, senderPub, 0, 32);
                Buffer.BlockCopy(env, 35, dhPub, 0, 32);
                Buffer.BlockCopy(env, 67, refTag8, 0, 8);
                uint pqEpoch = ReadUint32Be(env, 75);
                int msgNum = (int)ReadUint32Be(env, 79);
                Buffer.BlockCopy(env, 83, nonce, 0, 12);
                byte[] pqCt = null;
                if (hasPqCt)
                {
                    pqCt = new byte[MlKem768.CtSize];
                    Buffer.BlockCopy(env, HeaderBaseLen, pqCt, 0, MlKem768.CtSize);
                }

                byte[] header = new byte[hdrLen];
                Buffer.BlockCopy(env, 0, header, 0, hdrLen);
                byte[] ct = new byte[env.Length - hdrLen];
                Buffer.BlockCopy(env, hdrLen, ct, 0, ct.Length);

                string sid = Pc3Engine.ToHex(senderPub);
                Pc4SessionState state = getStateForSender != null ? getStateForSender(sid) : new Pc4SessionState();
                if (state == null) state = new Pc4SessionState();

                string dhPubHex = Pc3Engine.ToHex(dhPub);
                string refTagHex = Pc3Engine.ToHex(refTag8);
                string nonceHex = Pc3Engine.ToHex(nonce);

                lock (state)
                {
                    // 1) Sliding Replay Guard check
                    if (state.SeenNonces != null && state.SeenNonces.Contains(nonceHex))
                    {
                        res.IsReplay = true;
                        res.SenderPub = senderPub;
                        return res;
                    }

                    // 2) Derive candidate receiving chain & message key WITHOUT mutating committed state yet
                    Pc4RecvChain existingChain = FindRecvChain(state, dhPubHex);
                    byte[] candCk = null;
                    int candNextN = 0;
                    byte[] candRk = null;
                    byte[] candPqSs = null;
                    Dictionary<string, string> candSkipped = null;
                    bool usedSkipped = false;
                    byte[] msgKey = null;

                    if (existingChain != null)
                    {
                        candCk = Pc3Engine.FromHex(existingChain.CkHex);
                        candNextN = existingChain.NextN;
                        candRk = Pc3Engine.FromHex(existingChain.RkHex);
                        candPqSs = Pc3Engine.FromHex(existingChain.PqSsHex);
                        candSkipped = new Dictionary<string, string>(existingChain.Skipped);

                        string keyN = msgNum.ToString();
                        string skippedHex;
                        if (candSkipped.TryGetValue(keyN, out skippedHex))
                        {
                            msgKey = Pc3Engine.FromHex(skippedHex);
                            candSkipped.Remove(keyN);
                            usedSkipped = true;
                        }
                    }
                    else if (hasPqCt)
                    {
                        candPqSs = MlKem768.Decaps(me.PqDk, pqCt);
                        byte[] dhStatic = X25519.SharedSecret(me.PrivKey, senderPub);
                        byte[] dhEph = X25519.SharedSecret(me.PrivKey, dhPub);
                        byte[] epochSeed = DeriveEpochSeed(me.PubKey, senderPub, dhStatic, dhEph, candPqSs, pqEpoch);
                        KdfRoot(epochSeed, dhEph, candPqSs, out candRk, out candCk);
                        candNextN = 0;
                        candSkipped = new Dictionary<string, string>();
                    }
                    else
                    {
                        Pc4DhEntry myDh = FindMyDhEntry(state, refTagHex);
                        if (myDh == null)
                        {
                            res.NeedPqSync = true;
                            res.SenderPub = senderPub;
                            return res;
                        }
                        byte[] myDhPriv = Pc3Engine.FromHex(myDh.PrivHex);
                        byte[] baseRk = Pc3Engine.FromHex(myDh.BaseRkHex);
                        candPqSs = Pc3Engine.FromHex(myDh.PqSsHex);
                        byte[] dhOut = X25519.SharedSecret(myDhPriv, dhPub);
                        KdfRoot(baseRk, dhOut, candPqSs, out candRk, out candCk);
                        candNextN = 0;
                        candSkipped = new Dictionary<string, string>();
                    }

                    if (!usedSkipped)
                    {
                        if (msgNum < candNextN || msgNum - candNextN > MaxSkip)
                        {
                            res.NeedPqSync = true;
                            res.SenderPub = senderPub;
                            return res;
                        }
                        while (candNextN < msgNum)
                        {
                            byte[] nxt, skipMk;
                            KdfChain(candCk, out nxt, out skipMk);
                            candCk = nxt;
                            candSkipped[candNextN.ToString()] = Pc3Engine.ToHex(skipMk);
                            candNextN++;
                        }
                        byte[] finalNextCk;
                        KdfChain(candCk, out finalNextCk, out msgKey);
                        candCk = finalNextCk;
                        candNextN = msgNum + 1;
                    }

                    // 3) Authenticate & decrypt with AES-256-GCM BEFORE committing any state!
                    byte[] aad = Concat(AdPc4Env, header);
                    byte[] pt = AesGcmNative.Open(msgKey, nonce, ct, aad);
                    if (pt == null) return res;

                    // 4) Commit verified ratchet state + replay nonce
                    if (existingChain == null)
                    {
                        existingChain = new Pc4RecvChain { PeerDhHex = dhPubHex };
                        state.RecvChains.Add(existingChain);
                        while (state.RecvChains.Count > MaxRing) state.RecvChains.RemoveAt(0);
                    }
                    existingChain.CkHex = Pc3Engine.ToHex(candCk);
                    existingChain.NextN = candNextN;
                    existingChain.RkHex = Pc3Engine.ToHex(candRk);
                    existingChain.PqSsHex = Pc3Engine.ToHex(candPqSs);
                    existingChain.Skipped = candSkipped;

                    if (candPqSs != null && candPqSs.Length == 32)
                    {
                        state.PqSecretHex = Pc3Engine.ToHex(candPqSs);
                        if (pqEpoch > state.PqEpoch) state.PqEpoch = pqEpoch;
                        UpdateCallPqSecret(state, pqEpoch, candPqSs, senderPub, me.PubKey);
                    }
                    state.ActivePeerDhHex = dhPubHex;
                    state.ActiveRkHex = Pc3Engine.ToHex(candRk);
                    state.NeedDhRatchetOnSend = true;
                    state.PeerConfirmedPc4 = true;

                    state.SeenNonces.Add(nonceHex);
                    while (state.SeenNonces.Count > MaxSeenNonces) state.SeenNonces.RemoveAt(0);

                    res.Ok = true;
                    res.UsedPc4 = true;
                    res.SenderPub = senderPub;
                    res.Kind = kind;
                    res.Plaintext = pt;
                    return res;
                }
            }
            catch
            {
                return res;
            }
        }

        private static void UpdateCallPqSecret(Pc4SessionState state, uint epoch, byte[] pqSs, byte[] encapsPub, byte[] otherPub)
        {
            if (state == null || pqSs == null || pqSs.Length != 32) return;
            if (string.IsNullOrEmpty(state.CallPqSecretHex) || epoch > state.CallPqEpoch ||
                (epoch == state.CallPqEpoch && CompareBytes(encapsPub, otherPub) < 0))
            {
                state.CallPqSecretHex = Pc3Engine.ToHex(pqSs);
                state.CallPqEpoch = epoch;
            }
        }

        /// <summary>Derives a Post-Quantum Hybrid call key when PC4 PQ secret is active, otherwise falls back to PC3.</summary>
        public static byte[] DeriveCallKeySmart(Identity me, byte[] peerPub, Pc4SessionState state, string callId)
        {
            if (state == null || !state.IsPostQuantumActive)
                return Pc3Engine.DeriveCallKey(me, peerPub, callId);
            string secHex = (!string.IsNullOrEmpty(state.CallPqSecretHex) && state.CallPqSecretHex.Length == 64)
                ? state.CallPqSecretHex : state.PqSecretHex;
            byte[] dhStatic = X25519.SharedSecret(me.PrivKey, peerPub);
            byte[] pqSs = Pc3Engine.FromHex(secHex);
            byte[] salt = Sha3.Sha3_256(TagCall, Encoding.UTF8.GetBytes(callId ?? "call"));
            return AesGcmNative.HkdfSha256(Concat(dhStatic, pqSs), salt, InfoCall, 32);
        }

        private static void AddMyDhEntry(Pc4SessionState state, byte[] priv, byte[] pub, byte[] rk, byte[] pqSs)
        {
            byte[] tag8 = new byte[8];
            Buffer.BlockCopy(pub, 0, tag8, 0, 8);
            state.MyDhRing.Add(new Pc4DhEntry
            {
                Tag = Pc3Engine.ToHex(tag8),
                PrivHex = Pc3Engine.ToHex(priv),
                PubHex = Pc3Engine.ToHex(pub),
                BaseRkHex = Pc3Engine.ToHex(rk),
                PqSsHex = Pc3Engine.ToHex(pqSs)
            });
            while (state.MyDhRing.Count > MaxRing) state.MyDhRing.RemoveAt(0);
        }

        private static Pc4DhEntry FindMyDhEntry(Pc4SessionState state, string refTagHex)
        {
            for (int i = state.MyDhRing.Count - 1; i >= 0; i--)
                if (string.Equals(state.MyDhRing[i].Tag, refTagHex, StringComparison.OrdinalIgnoreCase))
                    return state.MyDhRing[i];
            return null;
        }

        private static Pc4RecvChain FindRecvChain(Pc4SessionState state, string dhPubHex)
        {
            for (int i = state.RecvChains.Count - 1; i >= 0; i--)
                if (string.Equals(state.RecvChains[i].PeerDhHex, dhPubHex, StringComparison.OrdinalIgnoreCase))
                    return state.RecvChains[i];
            return null;
        }
    }
}
