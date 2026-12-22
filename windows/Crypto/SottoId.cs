using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Sotto.Crypto
{
    public sealed class DecodedSottoId
    {
        public string Kind;          // "direct", "bridge", "dht", "dual", "universal"
        public string Host;          // Direct IPv4/IPv6 OR Bridge host/IP OR DHT ext hint IPv4
        public int Port;             // TCP/UDP port (default 48291; Bridge default 48295)
        public string OneTimeToken;  // Full 32-char hex (128-bit) burn token or null
        public string PeerTag;       // 8-char hex tag for Bridge invites ("0x0B"/"0x0C")
        public string DhtHashHex;    // 40-char hex SHA-1 DHT rendezvous hash ("0x0D"/"0x0E")
        public string PubHex;        // 64-char hex X25519 pubKey for Universal multi-path invites ("0x0F")
        public string KeyHashHex;    // 16-char hex (8B) SHA-256("SOTTO-INV-KEY" || pub32) binding invite to identity key!
    }

    /// <summary>
    /// Compact Sotto Multi-Path Short Invite ID (SOT-... / legacy OBS-...):
    /// - Full 128-bit (16-byte) one-time burn token when flag 0x20 is set.
    /// - 64-bit (8-byte) public-key identity binding when flag 0x80 is set (or full 32B pubKey in 0x0F).
    /// - Crockford Base32 + CRC-8 checksum.
    /// </summary>
    public static class SottoId
    {
        public const int DefaultPort = 48291;
        public const int DefaultBridgePort = 48295;
        private const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
        private static readonly int[] DecodeMap = BuildDecodeMap();
        private static readonly byte[] TagInvKey = Encoding.UTF8.GetBytes("SOTTO-INV-KEY");

        private static int[] BuildDecodeMap()
        {
            int[] map = new int[128];
            for (int i = 0; i < 128; i++) map[i] = -1;
            for (int i = 0; i < Alphabet.Length; i++)
            {
                char c = Alphabet[i];
                map[c] = i;
                if (c >= 'A' && c <= 'Z') map[char.ToLowerInvariant(c)] = i;
            }
            map['O'] = map['o'] = 0;
            map['I'] = map['i'] = map['L'] = map['l'] = 1;
            return map;
        }

        public static byte[] ComputeKeyHash8(byte[] pub32)
        {
            if (pub32 == null || pub32.Length != 32) return null;
            byte[] h = AesGcmNative.Sha256(TagInvKey, pub32);
            byte[] out8 = new byte[8];
            Buffer.BlockCopy(h, 0, out8, 0, 8);
            return out8;
        }

        public static bool MatchesExpectedKey(byte[] peerPub32, string expectedPubHex, string expectedKeyHashHex)
        {
            if (peerPub32 == null || peerPub32.Length != 32) return false;
            if (!string.IsNullOrEmpty(expectedPubHex) && expectedPubHex.Length == 64)
            {
                byte[] exp = Pc3Engine.FromHex(expectedPubHex);
                if (!AesGcmNative.ConstantTimeEquals(peerPub32, exp)) return false;
            }
            if (!string.IsNullOrEmpty(expectedKeyHashHex) && expectedKeyHashHex.Length == 16)
            {
                byte[] got = ComputeKeyHash8(peerPub32);
                byte[] exp = Pc3Engine.FromHex(expectedKeyHashHex);
                if (!AesGcmNative.ConstantTimeEquals(got, exp)) return false;
            }
            return true;
        }

        private static byte Crc8(byte[] data, int len)
        {
            byte crc = 0;
            for (int i = 0; i < len; i++)
            {
                crc ^= data[i];
                for (int b = 0; b < 8; b++)
                    crc = (crc & 0x80) != 0 ? (byte)((crc << 1) ^ 0x07) : (byte)(crc << 1);
            }
            return crc;
        }

        private static string Base32Encode(byte[] data)
        {
            var sb = new StringBuilder((data.Length * 8 + 4) / 5);
            int buf = 0, bits = 0;
            for (int i = 0; i < data.Length; i++)
            {
                buf = (buf << 8) | data[i];
                bits += 8;
                while (bits >= 5)
                {
                    bits -= 5;
                    sb.Append(Alphabet[(buf >> bits) & 31]);
                }
            }
            if (bits > 0) sb.Append(Alphabet[(buf << (5 - bits)) & 31]);
            return sb.ToString();
        }

        private static byte[] Base32Decode(string s)
        {
            var outBytes = new List<byte>(s.Length * 5 / 8);
            int buf = 0, bits = 0;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if (ch == '-' || ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') continue;
                if (ch >= 128) return null;
                int v = DecodeMap[ch];
                if (v < 0) return null;
                buf = (buf << 5) | v;
                bits += 5;
                if (bits >= 8)
                {
                    bits -= 8;
                    outBytes.Add((byte)((buf >> bits) & 0xFF));
                }
            }
            return outBytes.ToArray();
        }

        private static string FormatId(byte[] pkt)
        {
            string raw = Base32Encode(pkt);
            var sb = new StringBuilder("SOT");
            for (int i = 0; i < raw.Length; i += 4)
            {
                sb.Append('-');
                sb.Append(raw.Substring(i, Math.Min(4, raw.Length - i)));
            }
            return sb.ToString();
        }

        public static string Encode(string host, int port, string oneTimeHex)
        {
            return Encode(host, port, oneTimeHex, null);
        }

        public static string Encode(string host, int port, string oneTimeHex, byte[] pub32)
        {
            string cleanHost = (host ?? "").Trim();
            if (cleanHost.StartsWith("[") && cleanHost.EndsWith("]"))
                cleanHost = cleanHost.Substring(1, cleanHost.Length - 2);
            IPAddress ip;
            if (!IPAddress.TryParse(cleanHost, out ip)) return null;

            byte[] ipBytes = ip.GetAddressBytes();
            byte flags = (ip.AddressFamily == AddressFamily.InterNetworkV6) ? (byte)0x06 : (byte)0x04;
            bool hasPort = (port > 0 && port != DefaultPort);
            if (hasPort) flags |= 0x10;

            byte[] otBytes = Parse16Bytes(oneTimeHex);
            if (otBytes != null) flags |= 0x20;
            byte[] kh = ComputeKeyHash8(pub32);
            if (kh != null) flags |= 0x80;

            int total = 1 + ipBytes.Length + (hasPort ? 2 : 0) + (otBytes != null ? 16 : 0) + (kh != null ? 8 : 0) + 1;
            byte[] pkt = new byte[total];
            int p = 0;
            pkt[p++] = flags;
            Buffer.BlockCopy(ipBytes, 0, pkt, p, ipBytes.Length); p += ipBytes.Length;
            if (hasPort) { pkt[p++] = (byte)((port >> 8) & 0xFF); pkt[p++] = (byte)(port & 0xFF); }
            if (otBytes != null) { Buffer.BlockCopy(otBytes, 0, pkt, p, 16); p += 16; }
            if (kh != null) { Buffer.BlockCopy(kh, 0, pkt, p, 8); p += 8; }
            pkt[p] = Crc8(pkt, p);
            return FormatId(pkt);
        }

        public static string EncodeBridge(string bridgeHost, int bridgePort, string peerTagHex, string oneTimeHex)
        {
            return EncodeBridge(bridgeHost, bridgePort, peerTagHex, oneTimeHex, null);
        }

        public static string EncodeBridge(string bridgeHost, int bridgePort, string peerTagHex, string oneTimeHex, byte[] pub32)
        {
            string h = (bridgeHost ?? "").Trim();
            if (h.Length == 0) return null;
            byte[] tagB = Parse4Bytes(peerTagHex);
            if (tagB == null) return null;
            if (bridgePort <= 0) bridgePort = DefaultBridgePort;
            byte[] otB = Parse16Bytes(oneTimeHex);
            byte[] kh = ComputeKeyHash8(pub32);

            IPAddress ip;
            if (IPAddress.TryParse(h, out ip) && ip.AddressFamily == AddressFamily.InterNetwork)
            {
                byte flags = 0x0B;
                if (otB != null) flags |= 0x20;
                if (kh != null) flags |= 0x80;
                byte[] ipB = ip.GetAddressBytes();
                byte[] pkt = new byte[1 + 4 + 2 + 4 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1];
                int p = 0;
                pkt[p++] = flags;
                Buffer.BlockCopy(ipB, 0, pkt, p, 4); p += 4;
                pkt[p++] = (byte)((bridgePort >> 8) & 0xFF);
                pkt[p++] = (byte)(bridgePort & 0xFF);
                Buffer.BlockCopy(tagB, 0, pkt, p, 4); p += 4;
                if (otB != null) { Buffer.BlockCopy(otB, 0, pkt, p, 16); p += 16; }
                if (kh != null) { Buffer.BlockCopy(kh, 0, pkt, p, 8); p += 8; }
                pkt[p] = Crc8(pkt, p);
                return FormatId(pkt);
            }
            else
            {
                byte[] hostB = Encoding.ASCII.GetBytes(h);
                if (hostB.Length > 60) return null;
                byte flags = 0x0C;
                if (otB != null) flags |= 0x20;
                if (kh != null) flags |= 0x80;
                byte[] pkt = new byte[1 + 1 + hostB.Length + 2 + 4 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1];
                int p = 0;
                pkt[p++] = flags;
                pkt[p++] = (byte)hostB.Length;
                Buffer.BlockCopy(hostB, 0, pkt, p, hostB.Length); p += hostB.Length;
                pkt[p++] = (byte)((bridgePort >> 8) & 0xFF);
                pkt[p++] = (byte)(bridgePort & 0xFF);
                Buffer.BlockCopy(tagB, 0, pkt, p, 4); p += 4;
                if (otB != null) { Buffer.BlockCopy(otB, 0, pkt, p, 16); p += 16; }
                if (kh != null) { Buffer.BlockCopy(kh, 0, pkt, p, 8); p += 8; }
                pkt[p] = Crc8(pkt, p);
                return FormatId(pkt);
            }
        }

        public static string EncodeDht(byte[] dhtHash20, string extIpv4Hint, int extPortHint, string oneTimeHex)
        {
            return EncodeDht(dhtHash20, extIpv4Hint, extPortHint, oneTimeHex, null);
        }

        public static string EncodeDht(byte[] dhtHash20, string extIpv4Hint, int extPortHint, string oneTimeHex, byte[] pub32)
        {
            if (dhtHash20 == null || dhtHash20.Length != 20) return null;
            byte flags = 0x0D;
            byte[] hintIp = null;
            IPAddress ip;
            if (!string.IsNullOrEmpty(extIpv4Hint) && IPAddress.TryParse(extIpv4Hint.Trim(), out ip) && ip.AddressFamily == AddressFamily.InterNetwork && extPortHint > 0)
            {
                hintIp = ip.GetAddressBytes();
                flags |= 0x10;
            }
            byte[] otB = Parse16Bytes(oneTimeHex);
            if (otB != null) flags |= 0x20;
            byte[] kh = ComputeKeyHash8(pub32);
            if (kh != null) flags |= 0x80;

            byte[] pkt = new byte[1 + 20 + (hintIp != null ? 6 : 0) + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1];
            int p = 0;
            pkt[p++] = flags;
            Buffer.BlockCopy(dhtHash20, 0, pkt, p, 20); p += 20;
            if (hintIp != null)
            {
                Buffer.BlockCopy(hintIp, 0, pkt, p, 4); p += 4;
                pkt[p++] = (byte)((extPortHint >> 8) & 0xFF);
                pkt[p++] = (byte)(extPortHint & 0xFF);
            }
            if (otB != null) { Buffer.BlockCopy(otB, 0, pkt, p, 16); p += 16; }
            if (kh != null) { Buffer.BlockCopy(kh, 0, pkt, p, 8); p += 8; }
            pkt[p] = Crc8(pkt, p);
            return FormatId(pkt);
        }

        public static string EncodeDualStack(string ipv6Host, int port, byte[] dhtHash20, string oneTimeHex)
        {
            return EncodeDualStack(ipv6Host, port, dhtHash20, oneTimeHex, null);
        }

        public static string EncodeDualStack(string ipv6Host, int port, byte[] dhtHash20, string oneTimeHex, byte[] pub32)
        {
            if (dhtHash20 == null || dhtHash20.Length != 20) return null;
            string cleanV6 = (ipv6Host ?? "").Trim().Trim('[', ']');
            int pct = cleanV6.IndexOf('%');
            if (pct > 0) cleanV6 = cleanV6.Substring(0, pct);
            IPAddress ip;
            if (!IPAddress.TryParse(cleanV6, out ip) || ip.AddressFamily != AddressFamily.InterNetworkV6) return null;
            byte[] ipB = ip.GetAddressBytes();
            if (ipB.Length != 16) return null;
            if (port <= 0) port = DefaultPort;

            byte flags = 0x0E;
            byte[] otB = Parse16Bytes(oneTimeHex);
            if (otB != null) flags |= 0x20;
            byte[] kh = ComputeKeyHash8(pub32);
            if (kh != null) flags |= 0x80;

            byte[] pkt = new byte[1 + 16 + 2 + 20 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1];
            int p = 0;
            pkt[p++] = flags;
            Buffer.BlockCopy(ipB, 0, pkt, p, 16); p += 16;
            pkt[p++] = (byte)((port >> 8) & 0xFF);
            pkt[p++] = (byte)(port & 0xFF);
            Buffer.BlockCopy(dhtHash20, 0, pkt, p, 20); p += 20;
            if (otB != null) { Buffer.BlockCopy(otB, 0, pkt, p, 16); p += 16; }
            if (kh != null) { Buffer.BlockCopy(kh, 0, pkt, p, 8); p += 8; }
            pkt[p] = Crc8(pkt, p);
            return FormatId(pkt);
        }

        public static string EncodeUniversal(byte[] pub32, string directHost, int port, string oneTimeHex)
        {
            if (pub32 == null || pub32.Length != 32) return null;
            byte flags = 0x0F;
            byte[] ipB = null;
            if (!string.IsNullOrWhiteSpace(directHost))
            {
                string clean = directHost.Trim().Trim('[', ']');
                int pct = clean.IndexOf('%');
                if (pct > 0) clean = clean.Substring(0, pct);
                IPAddress ip;
                if (IPAddress.TryParse(clean, out ip))
                {
                    if (ip.AddressFamily == AddressFamily.InterNetwork) { ipB = ip.GetAddressBytes(); flags |= 0x10; }
                    else if (ip.AddressFamily == AddressFamily.InterNetworkV6) { ipB = ip.GetAddressBytes(); flags |= 0x40; }
                }
            }
            if (port <= 0) port = DefaultPort;
            byte[] otB = Parse16Bytes(oneTimeHex);
            if (otB != null) flags |= 0x20;

            int ipExtra = ipB != null ? (ipB.Length + 2) : 0;
            byte[] pkt = new byte[1 + 32 + ipExtra + (otB != null ? 16 : 0) + 1];
            int p = 0;
            pkt[p++] = flags;
            Buffer.BlockCopy(pub32, 0, pkt, p, 32); p += 32;
            if (ipB != null)
            {
                Buffer.BlockCopy(ipB, 0, pkt, p, ipB.Length); p += ipB.Length;
                pkt[p++] = (byte)((port >> 8) & 0xFF);
                pkt[p++] = (byte)(port & 0xFF);
            }
            if (otB != null) { Buffer.BlockCopy(otB, 0, pkt, p, 16); p += 16; }
            pkt[p] = Crc8(pkt, p);
            return FormatId(pkt);
        }

        private static byte[] Parse4Bytes(string hex)
        {
            if (string.IsNullOrWhiteSpace(hex)) return null;
            byte[] parsed = Pc3Engine.FromHex(hex.Trim());
            if (parsed.Length < 4) return null;
            byte[] out4 = new byte[4];
            Buffer.BlockCopy(parsed, 0, out4, 0, 4);
            return out4;
        }

        private static byte[] Parse16Bytes(string hex)
        {
            if (string.IsNullOrWhiteSpace(hex)) return null;
            byte[] parsed = Pc3Engine.FromHex(hex.Trim());
            if (parsed.Length != 16) return null;
            return parsed;
        }

        public static bool LooksLike(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return false;
            string s = raw.Trim();
            if (s.StartsWith("sotto://", StringComparison.OrdinalIgnoreCase)) s = s.Substring(8).Trim();
            else if (s.StartsWith("obsidian://", StringComparison.OrdinalIgnoreCase)) s = s.Substring(11).Trim();
            return s.StartsWith("SOT-", StringComparison.OrdinalIgnoreCase) || s.StartsWith("OBS-", StringComparison.OrdinalIgnoreCase);
        }

        public static DecodedSottoId TryDecode(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return null;
            string s = raw.Trim();
            if (s.StartsWith("sotto://", StringComparison.OrdinalIgnoreCase)) s = s.Substring(8).Trim();
            else if (s.StartsWith("obsidian://", StringComparison.OrdinalIgnoreCase)) s = s.Substring(11).Trim();
            if (!s.StartsWith("SOT-", StringComparison.OrdinalIgnoreCase) && !s.StartsWith("OBS-", StringComparison.OrdinalIgnoreCase)) return null;
            byte[] pkt = Base32Decode(s.Substring(4));
            if (pkt == null || pkt.Length < 6) return null;
            if (Crc8(pkt, pkt.Length - 1) != pkt[pkt.Length - 1]) return null;

            byte flags = pkt[0];
            int ver = flags & 0x0F;
            bool hasFlag10 = (flags & 0x10) != 0;
            bool hasOt = (flags & 0x20) != 0;
            bool hasKh = (flags & 0x80) != 0;
            int otLen = hasOt ? 16 : 0;
            int khLen = hasKh ? 8 : 0;

            if (ver == 4 || ver == 6)
            {
                int ipLen = ver == 4 ? 4 : 16;
                int expected = 1 + ipLen + (hasFlag10 ? 2 : 0) + otLen + khLen + 1;
                if (pkt.Length != expected) return null;
                int p = 1;
                byte[] ipBytes = new byte[ipLen];
                Buffer.BlockCopy(pkt, p, ipBytes, 0, ipLen); p += ipLen;
                var ip = new IPAddress(ipBytes);
                string host = ver == 6 ? ("[" + ip.ToString() + "]") : ip.ToString();
                int port = DefaultPort;
                if (hasFlag10) { port = (pkt[p] << 8) | pkt[p + 1]; p += 2; }
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); p += 16; ot = Pc3Engine.ToHex(otB); }
                string kh = null;
                if (hasKh) { byte[] khB = new byte[8]; Buffer.BlockCopy(pkt, p, khB, 0, 8); kh = Pc3Engine.ToHex(khB); }
                return new DecodedSottoId { Kind = "direct", Host = host, Port = port, OneTimeToken = ot, KeyHashHex = kh };
            }
            if (ver == 0x0B)
            {
                int expected = 1 + 4 + 2 + 4 + otLen + khLen + 1;
                if (pkt.Length != expected) return null;
                byte[] ipB = new byte[4]; Buffer.BlockCopy(pkt, 1, ipB, 0, 4);
                int bPort = (pkt[5] << 8) | pkt[6];
                byte[] tagB = new byte[4]; Buffer.BlockCopy(pkt, 7, tagB, 0, 4);
                int p = 11;
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); p += 16; ot = Pc3Engine.ToHex(otB); }
                string kh = null;
                if (hasKh) { byte[] khB = new byte[8]; Buffer.BlockCopy(pkt, p, khB, 0, 8); kh = Pc3Engine.ToHex(khB); }
                return new DecodedSottoId { Kind = "bridge", Host = new IPAddress(ipB).ToString(), Port = bPort, PeerTag = Pc3Engine.ToHex(tagB), OneTimeToken = ot, KeyHashHex = kh };
            }
            if (ver == 0x0C)
            {
                if (pkt.Length < 10) return null;
                int hLen = pkt[1];
                int expected = 1 + 1 + hLen + 2 + 4 + otLen + khLen + 1;
                if (pkt.Length != expected) return null;
                string host = Encoding.ASCII.GetString(pkt, 2, hLen);
                int p = 2 + hLen;
                int bPort = (pkt[p] << 8) | pkt[p + 1]; p += 2;
                byte[] tagB = new byte[4]; Buffer.BlockCopy(pkt, p, tagB, 0, 4); p += 4;
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); p += 16; ot = Pc3Engine.ToHex(otB); }
                string kh = null;
                if (hasKh) { byte[] khB = new byte[8]; Buffer.BlockCopy(pkt, p, khB, 0, 8); kh = Pc3Engine.ToHex(khB); }
                return new DecodedSottoId { Kind = "bridge", Host = host, Port = bPort, PeerTag = Pc3Engine.ToHex(tagB), OneTimeToken = ot, KeyHashHex = kh };
            }
            if (ver == 0x0D)
            {
                int expected = 1 + 20 + (hasFlag10 ? 6 : 0) + otLen + khLen + 1;
                if (pkt.Length != expected) return null;
                byte[] h20 = new byte[20]; Buffer.BlockCopy(pkt, 1, h20, 0, 20);
                int p = 21;
                string hintHost = "";
                int hintPort = DefaultPort;
                if (hasFlag10)
                {
                    byte[] ipB = new byte[4]; Buffer.BlockCopy(pkt, p, ipB, 0, 4); p += 4;
                    hintHost = new IPAddress(ipB).ToString();
                    hintPort = (pkt[p] << 8) | pkt[p + 1]; p += 2;
                }
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); p += 16; ot = Pc3Engine.ToHex(otB); }
                string kh = null;
                if (hasKh) { byte[] khB = new byte[8]; Buffer.BlockCopy(pkt, p, khB, 0, 8); kh = Pc3Engine.ToHex(khB); }
                return new DecodedSottoId { Kind = "dht", DhtHashHex = Pc3Engine.ToHex(h20), Host = hintHost, Port = hintPort, OneTimeToken = ot, KeyHashHex = kh };
            }
            if (ver == 0x0E)
            {
                int expected = 1 + 16 + 2 + 20 + otLen + khLen + 1;
                if (pkt.Length != expected) return null;
                byte[] ipB = new byte[16]; Buffer.BlockCopy(pkt, 1, ipB, 0, 16);
                string host = "[" + new IPAddress(ipB).ToString() + "]";
                int port = (pkt[17] << 8) | pkt[18];
                byte[] h20 = new byte[20]; Buffer.BlockCopy(pkt, 19, h20, 0, 20);
                int p = 39;
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); p += 16; ot = Pc3Engine.ToHex(otB); }
                string kh = null;
                if (hasKh) { byte[] khB = new byte[8]; Buffer.BlockCopy(pkt, p, khB, 0, 8); kh = Pc3Engine.ToHex(khB); }
                return new DecodedSottoId { Kind = "dual", Host = host, Port = port, DhtHashHex = Pc3Engine.ToHex(h20), OneTimeToken = ot, KeyHashHex = kh };
            }
            if (ver == 0x0F)
            {
                bool hasV6 = (flags & 0x40) != 0;
                int ipLen = hasFlag10 ? 4 : (hasV6 ? 16 : 0);
                int expected = 1 + 32 + (ipLen > 0 ? ipLen + 2 : 0) + otLen + 1;
                if (pkt.Length != expected) return null;
                byte[] pubB = new byte[32]; Buffer.BlockCopy(pkt, 1, pubB, 0, 32);
                int p = 33;
                string host = "";
                int port = DefaultPort;
                if (ipLen > 0)
                {
                    byte[] ipB = new byte[ipLen]; Buffer.BlockCopy(pkt, p, ipB, 0, ipLen); p += ipLen;
                    var ip = new IPAddress(ipB);
                    host = ipLen == 16 ? ("[" + ip.ToString() + "]") : ip.ToString();
                    port = (pkt[p] << 8) | pkt[p + 1]; p += 2;
                }
                string ot = null;
                if (hasOt) { byte[] otB = new byte[16]; Buffer.BlockCopy(pkt, p, otB, 0, 16); ot = Pc3Engine.ToHex(otB); }
                return new DecodedSottoId { Kind = "universal", Host = host, Port = port, PubHex = Pc3Engine.ToHex(pubB), OneTimeToken = ot };
            }
            return null;
        }
    }
}
