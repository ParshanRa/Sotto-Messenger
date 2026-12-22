using System;
using System.Numerics;
using System.Security.Cryptography;

namespace Sotto.Crypto
{
    /// <summary>
    /// Constant-time radix-2^16 (TweetNaCl-style) RFC 7748 X25519 key agreement
    /// + XEd25519 proof-of-possession signatures over X25519 keys.
    /// Zero secret-dependent branches or BigInteger operations in X25519.ScalarMult.
    /// Note: Running on managed JIT (.NET Framework 4.8) cannot guarantee CPU-level
    /// microarchitectural constant-time execution without native C/Rust bindings.
    /// </summary>
    public static class X25519
    {
        private static readonly byte[] BasePoint = MakeBase();
        private static readonly long[] _121665 = Make121665();

        private static byte[] MakeBase()
        {
            byte[] b = new byte[32];
            b[0] = 9;
            return b;
        }

        private static long[] Make121665()
        {
            long[] r = new long[16];
            r[0] = 0xDB41;
            r[1] = 1;
            return r;
        }

        private static void Car25519(long[] o)
        {
            for (int i = 0; i < 16; i++)
            {
                o[i] += 1L << 16;
                long c = o[i] >> 16;
                o[(i + 1) * (i < 15 ? 1 : 0)] += c - 1 + 37 * (c - 1) * (i == 15 ? 1 : 0);
                o[i] -= c << 16;
            }
        }

        private static void Sel25519(long[] p, long[] q, int b)
        {
            long c = ~(b - 1);
            for (int i = 0; i < 16; i++)
            {
                long t = c & (p[i] ^ q[i]);
                p[i] ^= t;
                q[i] ^= t;
            }
        }

        private static void Pack25519(byte[] o, long[] n)
        {
            long[] m = new long[16];
            long[] t = new long[16];
            for (int i = 0; i < 16; i++) t[i] = n[i];
            Car25519(t);
            Car25519(t);
            Car25519(t);
            for (int j = 0; j < 2; j++)
            {
                m[0] = t[0] - 0xffed;
                for (int i = 1; i < 15; i++)
                {
                    m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1);
                    m[i - 1] &= 0xffff;
                }
                m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
                int b = (int)((m[15] >> 16) & 1);
                m[14] &= 0xffff;
                Sel25519(t, m, 1 - b);
            }
            for (int i = 0; i < 16; i++)
            {
                o[2 * i] = (byte)(t[i] & 0xff);
                o[2 * i + 1] = (byte)((t[i] >> 8) & 0xff);
            }
        }

        private static void Unpack25519(long[] o, byte[] n)
        {
            for (int i = 0; i < 16; i++)
                o[i] = n[2 * i] + ((long)n[2 * i + 1] << 8);
            o[15] &= 0x7fff;
        }

        private static void A(long[] o, long[] a, long[] b)
        {
            for (int i = 0; i < 16; i++) o[i] = a[i] + b[i];
        }

        private static void Z(long[] o, long[] a, long[] b)
        {
            for (int i = 0; i < 16; i++) o[i] = a[i] - b[i];
        }

        private static void M(long[] o, long[] a, long[] b)
        {
            long[] t = new long[31];
            for (int i = 0; i < 16; i++)
                for (int j = 0; j < 16; j++)
                    t[i + j] += a[i] * b[j];
            for (int i = 0; i < 15; i++)
                t[i] += 38 * t[i + 16];
            for (int i = 0; i < 16; i++) o[i] = t[i];
            Car25519(o);
            Car25519(o);
        }

        private static void S(long[] o, long[] a)
        {
            M(o, a, a);
        }

        private static void Inv25519(long[] o, long[] i)
        {
            long[] c = new long[16];
            for (int a = 0; a < 16; a++) c[a] = i[a];
            for (int a = 253; a >= 0; a--)
            {
                S(c, c);
                if (a != 2 && a != 4) M(c, c, i);
            }
            for (int a = 0; a < 16; a++) o[a] = c[a];
        }

        public static byte[] ScalarMult(byte[] scalar, byte[] point)
        {
            if (scalar == null || scalar.Length != 32) throw new ArgumentException("scalar must be 32 bytes");
            if (point == null || point.Length != 32) throw new ArgumentException("point must be 32 bytes");

            byte[] z = new byte[32];
            Buffer.BlockCopy(scalar, 0, z, 0, 32);
            z[0] &= 248;
            z[31] &= 127;
            z[31] |= 64;

            long[] x = new long[80];
            long[] a = new long[16];
            long[] b = new long[16];
            long[] c = new long[16];
            long[] d = new long[16];
            long[] e = new long[16];
            long[] f = new long[16];

            Unpack25519(x, point);
            for (int i = 0; i < 16; i++)
            {
                b[i] = x[i];
                a[i] = 0;
                c[i] = 0;
                d[i] = 0;
            }
            a[0] = 1;
            d[0] = 1;

            for (int i = 254; i >= 0; i--)
            {
                int r = (z[i >> 3] >> (i & 7)) & 1;
                Sel25519(a, b, r);
                Sel25519(c, d, r);
                A(e, a, c);
                Z(a, a, c);
                A(c, b, d);
                Z(b, b, d);
                S(d, e);
                S(f, a);
                M(a, c, a);
                M(c, b, e);
                A(e, a, c);
                Z(a, a, c);
                S(b, a);
                Z(c, d, f);
                M(a, c, _121665);
                A(a, a, d);
                M(c, c, a);
                M(a, d, f);
                M(d, b, x);
                S(b, e);
                Sel25519(a, b, r);
                Sel25519(c, d, r);
            }

            Inv25519(c, c);
            M(a, a, c);
            byte[] q = new byte[32];
            Pack25519(q, a);
            return q;
        }

        public static void GenerateKeyPair(out byte[] priv, out byte[] pub)
        {
            priv = new byte[32];
            using (var rng = RandomNumberGenerator.Create())
            {
                rng.GetBytes(priv);
            }
            pub = ScalarMult(priv, BasePoint);
        }

        public static byte[] PublicFromPrivate(byte[] priv)
        {
            return ScalarMult(priv, BasePoint);
        }

        public static byte[] SharedSecret(byte[] priv, byte[] peerPub)
        {
            byte[] shared = ScalarMult(priv, peerPub);
            int acc = 0;
            for (int i = 0; i < shared.Length; i++) acc |= shared[i];
            if (acc == 0) throw new CryptographicException("Invalid X25519 public key");
            return shared;
        }

        /// <summary>Verifies official RFC 7748 Section 5.2 &amp; 6.1 test vectors.</summary>
        public static bool VerifyRfc7748Vectors()
        {
            // RFC 7748 Section 5.2 vector 1
            byte[] s1 = Pc3Engine.FromHex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4");
            byte[] u1 = Pc3Engine.FromHex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c");
            string exp1 = "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552";
            if (Pc3Engine.ToHex(ScalarMult(s1, u1)) != exp1) return false;

            // RFC 7748 Section 6.1 Alice/Bob Diffie-Hellman
            byte[] aPriv = Pc3Engine.FromHex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a");
            byte[] aPubExp = Pc3Engine.FromHex("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a");
            byte[] bPriv = Pc3Engine.FromHex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb");
            byte[] bPubExp = Pc3Engine.FromHex("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f");
            string ssExp = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742";

            byte[] aPub = PublicFromPrivate(aPriv);
            byte[] bPub = PublicFromPrivate(bPriv);
            if (!AesGcmNative.ConstantTimeEquals(aPub, aPubExp)) return false;
            if (!AesGcmNative.ConstantTimeEquals(bPub, bPubExp)) return false;
            byte[] ssAB = SharedSecret(aPriv, bPub);
            byte[] ssBA = SharedSecret(bPriv, aPub);
            if (Pc3Engine.ToHex(ssAB) != ssExp || Pc3Engine.ToHex(ssBA) != ssExp) return false;

            // RFC 7748 Section 5.2 iterated test (1,000 iterations)
            byte[] k = new byte[32]; k[0] = 9;
            byte[] u = new byte[32]; u[0] = 9;
            for (int iter = 0; iter < 1000; iter++)
            {
                byte[] next = ScalarMult(k, u);
                u = k;
                k = next;
            }
            string exp1000 = "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51";
            return Pc3Engine.ToHex(k) == exp1000;
        }
    }

    /// <summary>
    /// XEd25519 (Signal-style) public-key signatures bound directly to existing X25519 identity keys.
    /// Used to cryptographically sign Contact Cards so forged cards cannot spoof identity or overwrite endpoints.
    /// </summary>
    public static class XEd25519
    {
        private static readonly BigInteger P = (BigInteger.One << 255) - 19;
        private static readonly BigInteger L = (BigInteger.One << 252) + BigInteger.Parse("27742317777372353535851937790883648493");
        private static readonly BigInteger D = Mod(new BigInteger(-121665) * ModInv(new BigInteger(121666)));
        private static readonly BigInteger SqrtM1 = BigInteger.ModPow(new BigInteger(2), (P - 1) / 4, P);
        private static readonly BigInteger By = Mod(new BigInteger(4) * ModInv(new BigInteger(5)));
        private static readonly BigInteger Bx = RecoverX(By, 0);
        private static readonly byte[] SigDomain = System.Text.Encoding.UTF8.GetBytes("SOTTO-XED25519-V1");

        private struct Pt { public BigInteger X, Y, Z, T; }

        private static BigInteger Mod(BigInteger a)
        {
            BigInteger r = a % P;
            return r.Sign < 0 ? r + P : r;
        }

        private static BigInteger ModL(BigInteger a)
        {
            BigInteger r = a % L;
            return r.Sign < 0 ? r + L : r;
        }

        private static BigInteger ModInv(BigInteger a)
        {
            return BigInteger.ModPow(Mod(a), P - 2, P);
        }

        private static BigInteger RecoverX(BigInteger y, int sign)
        {
            BigInteger y2 = Mod(y * y);
            BigInteger u = Mod(y2 - 1);
            BigInteger v = Mod(D * y2 + 1);
            BigInteger x2 = Mod(u * ModInv(v));
            BigInteger x = BigInteger.ModPow(x2, (P + 3) / 8, P);
            if (Mod(x * x - x2) != BigInteger.Zero) x = Mod(x * SqrtM1);
            if (Mod(x * x - x2) != BigInteger.Zero) return BigInteger.MinusOne;
            if (((x.IsEven ? 0 : 1) != (sign & 1))) x = Mod(P - x);
            return x;
        }

        private static Pt Neutral()
        {
            return new Pt { X = BigInteger.Zero, Y = BigInteger.One, Z = BigInteger.One, T = BigInteger.Zero };
        }

        private static Pt BasePt()
        {
            return new Pt { X = Bx, Y = By, Z = BigInteger.One, T = Mod(Bx * By) };
        }

        private static Pt Add(Pt p, Pt q)
        {
            BigInteger a = Mod((p.Y - p.X) * (q.Y - q.X));
            BigInteger b = Mod((p.Y + p.X) * (q.Y + q.X));
            BigInteger c = Mod(2 * p.T * q.T * D);
            BigInteger d = Mod(2 * p.Z * q.Z);
            BigInteger e = Mod(b - a);
            BigInteger f = Mod(d - c);
            BigInteger g = Mod(d + c);
            BigInteger h = Mod(b + a);
            return new Pt
            {
                X = Mod(e * f),
                Y = Mod(g * h),
                Z = Mod(f * g),
                T = Mod(e * h)
            };
        }

        private static Pt ScalarMul(Pt p, BigInteger s)
        {
            Pt r = Neutral();
            Pt cur = p;
            BigInteger k = ModL(s);
            while (k > BigInteger.Zero)
            {
                if (!k.IsEven) r = Add(r, cur);
                cur = Add(cur, cur);
                k >>= 1;
            }
            return r;
        }

        private static byte[] EncodePt(Pt p)
        {
            BigInteger zi = ModInv(p.Z);
            BigInteger x = Mod(p.X * zi);
            BigInteger y = Mod(p.Y * zi);
            byte[] out32 = BigToLe32(y);
            if (!x.IsEven) out32[31] |= 0x80;
            return out32;
        }

        private static bool DecodePt(byte[] b, out Pt pt)
        {
            pt = Neutral();
            if (b == null || b.Length != 32) return false;
            int sign = (b[31] >> 7) & 1;
            byte[] copy = new byte[32];
            Buffer.BlockCopy(b, 0, copy, 0, 32);
            copy[31] &= 0x7F;
            BigInteger y = LeToBig(copy);
            if (y >= P) return false;
            BigInteger x = RecoverX(y, sign);
            if (x == BigInteger.MinusOne) return false;
            pt = new Pt { X = x, Y = y, Z = BigInteger.One, T = Mod(x * y) };
            return true;
        }

        private static BigInteger LeToBig(byte[] u8)
        {
            byte[] copy = new byte[u8.Length + 1];
            Buffer.BlockCopy(u8, 0, copy, 0, u8.Length);
            return new BigInteger(copy);
        }

        private static byte[] BigToLe32(BigInteger n)
        {
            byte[] src = n.ToByteArray();
            byte[] dst = new byte[32];
            int count = Math.Min(32, src.Length);
            Buffer.BlockCopy(src, 0, dst, 0, count);
            return dst;
        }

        private static byte[] Sha512(params byte[][] parts)
        {
            int len = 0;
            for (int i = 0; i < parts.Length; i++) len += parts[i].Length;
            byte[] all = new byte[len];
            int p = 0;
            for (int i = 0; i < parts.Length; i++) { Buffer.BlockCopy(parts[i], 0, all, p, parts[i].Length); p += parts[i].Length; }
            using (var sha = SHA512.Create()) return sha.ComputeHash(all);
        }

        private static byte[] MontgomeryToEdwardsPub(byte[] x25519Pub)
        {
            byte[] uBytes = new byte[32];
            Buffer.BlockCopy(x25519Pub, 0, uBytes, 0, 32);
            uBytes[31] &= 0x7F;
            BigInteger u = Mod(LeToBig(uBytes));
            BigInteger y = Mod((u - 1) * ModInv(u + 1));
            byte[] aBytes = BigToLe32(y);
            aBytes[31] &= 0x7F; // sign bit forced 0
            return aBytes;
        }

        public static byte[] Sign(byte[] x25519Priv, byte[] msg)
        {
            byte[] clamped = new byte[32];
            Buffer.BlockCopy(x25519Priv, 0, clamped, 0, 32);
            clamped[0] &= 248;
            clamped[31] &= 127;
            clamped[31] |= 64;
            BigInteger a = ModL(LeToBig(clamped));
            Pt A = ScalarMul(BasePt(), a);
            byte[] aEnc = EncodePt(A);
            if ((aEnc[31] & 0x80) != 0)
            {
                a = ModL(L - a);
                aEnc[31] &= 0x7F;
            }
            byte[] rnd = AesGcmNative.RandomBytes(32);
            byte[] rHash = Sha512(SigDomain, BigToLe32(a), msg, rnd);
            BigInteger r = ModL(LeToBig(rHash));
            byte[] rEnc = EncodePt(ScalarMul(BasePt(), r));
            byte[] hHash = Sha512(SigDomain, rEnc, aEnc, msg);
            BigInteger h = ModL(LeToBig(hHash));
            BigInteger s = ModL(r + h * a);
            byte[] sig = new byte[64];
            Buffer.BlockCopy(rEnc, 0, sig, 0, 32);
            Buffer.BlockCopy(BigToLe32(s), 0, sig, 32, 32);
            return sig;
        }

        public static bool Verify(byte[] x25519Pub, byte[] msg, byte[] sig64)
        {
            if (x25519Pub == null || x25519Pub.Length != 32 || sig64 == null || sig64.Length != 64 || msg == null) return false;
            try
            {
                byte[] aEnc = MontgomeryToEdwardsPub(x25519Pub);
                Pt A;
                if (!DecodePt(aEnc, out A)) return false;
                byte[] rEnc = new byte[32];
                byte[] sBytes = new byte[32];
                Buffer.BlockCopy(sig64, 0, rEnc, 0, 32);
                Buffer.BlockCopy(sig64, 32, sBytes, 0, 32);
                Pt R;
                if (!DecodePt(rEnc, out R)) return false;
                BigInteger s = LeToBig(sBytes);
                if (s >= L) return false;
                byte[] hHash = Sha512(SigDomain, rEnc, aEnc, msg);
                BigInteger h = ModL(LeToBig(hHash));
                Pt lhs = ScalarMul(BasePt(), s);
                Pt rhs = Add(R, ScalarMul(A, h));
                return AesGcmNative.ConstantTimeEquals(EncodePt(lhs), EncodePt(rhs));
            }
            catch { return false; }
        }
    }
}
