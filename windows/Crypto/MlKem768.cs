using System;
using System.Security.Cryptography;

namespace Sotto.Crypto
{
    /// <summary>
    /// Pure-C# FIPS 202 (SHA3-256, SHA3-512, SHAKE128, SHAKE256) and
    /// NIST FIPS 203 ML-KEM-768 (Post-Quantum Key Encapsulation Mechanism, Category 3 / AES-192 equivalent).
    /// Zero external dependencies, C# 5 (.NET Framework 4.8) compatible, 100% byte-for-byte compatible with Android MlKem768.kt.
    /// </summary>
    public static class Sha3
    {
        private static readonly ulong[] RC = new ulong[]
        {
            0x0000000000000001UL, 0x0000000000008082UL, 0x800000000000808AUL, 0x8000000080008000UL,
            0x000000000000808BUL, 0x0000000080000001UL, 0x8000000080008081UL, 0x8000000000008009UL,
            0x000000000000008AUL, 0x0000000000000088UL, 0x0000000080008009UL, 0x000000008000000AUL,
            0x000000008000808BUL, 0x800000000000008BUL, 0x8000000000008089UL, 0x8000000000008003UL,
            0x8000000000008002UL, 0x8000000000000080UL, 0x000000000000800AUL, 0x800000008000000AUL,
            0x8000000080008081UL, 0x8000000000008080UL, 0x0000000080000001UL, 0x8000000080008008UL
        };

        private static readonly int[] ROTC = new int[]
        {
            1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
            27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44
        };

        private static readonly int[] PILN = new int[]
        {
            10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
            15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1
        };

        private static ulong Rol64(ulong x, int s)
        {
            return (x << s) | (x >> (64 - s));
        }

        internal static void KeccakF1600(ulong[] st)
        {
            ulong[] bc = new ulong[5];
            for (int r = 0; r < 24; r++)
            {
                // Theta
                for (int i = 0; i < 5; i++)
                    bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
                for (int i = 0; i < 5; i++)
                {
                    ulong t = bc[(i + 4) % 5] ^ Rol64(bc[(i + 1) % 5], 1);
                    for (int j = 0; j < 25; j += 5) st[j + i] ^= t;
                }
                // Rho & Pi
                ulong tmp = st[1];
                for (int i = 0; i < 24; i++)
                {
                    int j = PILN[i];
                    bc[0] = st[j];
                    st[j] = Rol64(tmp, ROTC[i]);
                    tmp = bc[0];
                }
                // Chi
                for (int j = 0; j < 25; j += 5)
                {
                    for (int i = 0; i < 5; i++) bc[i] = st[j + i];
                    for (int i = 0; i < 5; i++) st[j + i] ^= (~bc[(i + 1) % 5]) & bc[(i + 2) % 5];
                }
                // Iota
                st[0] ^= RC[r];
            }
        }

        private static void XorByte(ulong[] st, int byteIdx, byte b)
        {
            st[byteIdx >> 3] ^= ((ulong)b) << ((byteIdx & 7) << 3);
        }

        private static byte ReadByte(ulong[] st, int byteIdx)
        {
            return (byte)((st[byteIdx >> 3] >> ((byteIdx & 7) << 3)) & 0xFFUL);
        }

        private static byte[] Sponge(int rate, byte domainSep, byte[] input, int outLen)
        {
            ulong[] st = new ulong[25];
            int pos = 0;
            for (int i = 0; i < input.Length; i++)
            {
                XorByte(st, pos++, input[i]);
                if (pos == rate) { KeccakF1600(st); pos = 0; }
            }
            XorByte(st, pos, domainSep);
            XorByte(st, rate - 1, 0x80);
            KeccakF1600(st);

            byte[] output = new byte[outLen];
            int outPos = 0;
            while (outPos < outLen)
            {
                int chunk = Math.Min(rate, outLen - outPos);
                for (int i = 0; i < chunk; i++) output[outPos + i] = ReadByte(st, i);
                outPos += chunk;
                if (outPos < outLen) KeccakF1600(st);
            }
            return output;
        }

        public static byte[] Sha3_256(params byte[][] parts)
        {
            return Sponge(136, 0x06, Concat(parts), 32);
        }

        public static byte[] Sha3_512(params byte[][] parts)
        {
            return Sponge(72, 0x06, Concat(parts), 64);
        }

        public static byte[] Shake128(byte[] input, int outLen)
        {
            return Sponge(168, 0x1F, input, outLen);
        }

        public static byte[] Shake256(byte[] input, int outLen)
        {
            return Sponge(136, 0x1F, input, outLen);
        }

        private static byte[] Concat(byte[][] parts)
        {
            int tot = 0;
            for (int i = 0; i < parts.Length; i++) if (parts[i] != null) tot += parts[i].Length;
            byte[] res = new byte[tot];
            int off = 0;
            for (int i = 0; i < parts.Length; i++)
            {
                if (parts[i] != null && parts[i].Length > 0)
                {
                    Buffer.BlockCopy(parts[i], 0, res, off, parts[i].Length);
                    off += parts[i].Length;
                }
            }
            return res;
        }

        internal sealed class Shake128Xof
        {
            private readonly ulong[] _st = new ulong[25];
            private int _pos;

            public Shake128Xof(byte[] input)
            {
                int pos = 0;
                for (int i = 0; i < input.Length; i++)
                {
                    XorByte(_st, pos++, input[i]);
                    if (pos == 168) { KeccakF1600(_st); pos = 0; }
                }
                XorByte(_st, pos, 0x1F);
                XorByte(_st, 167, 0x80);
                KeccakF1600(_st);
                _pos = 0;
            }

            public byte NextByte()
            {
                if (_pos == 168) { KeccakF1600(_st); _pos = 0; }
                return ReadByte(_st, _pos++);
            }
        }
    }

    /// <summary>
    /// NIST FIPS 203 ML-KEM-768 (k=3, n=256, q=3329, eta1=2, eta2=2, du=10, dv=4).
    /// Sizes: Seed=64B (d||z), EK=1184B, DK=2400B, CT=1088B, SS=32B.
    /// </summary>
    public static class MlKem768
    {
        public const int Q = 3329;
        public const int N = 256;
        public const int K = 3;
        public const int EkSize = 1184;
        public const int DkSize = 2400;
        public const int CtSize = 1088;
        public const int SsSize = 32;
        public const int SeedSize = 64;

        private static readonly int[] ZetaNtt = new int[128];
        private static readonly int[] GammaMul = new int[128];

        static MlKem768()
        {
            for (int i = 0; i < 128; i++)
            {
                int br = BitRev7(i);
                ZetaNtt[i] = ModPow(17, br, Q);
                GammaMul[i] = ModPow(17, 2 * br + 1, Q);
            }
        }

        private static int BitRev7(int x)
        {
            int r = 0;
            for (int i = 0; i < 7; i++) { r = (r << 1) | (x & 1); x >>= 1; }
            return r;
        }

        private static int ModPow(int b, int e, int m)
        {
            int r = 1;
            int a = b % m;
            while (e > 0)
            {
                if ((e & 1) != 0) r = (r * a) % m;
                a = (a * a) % m;
                e >>= 1;
            }
            return r;
        }

        private static int ModQ(int x)
        {
            int r = x % Q;
            return r < 0 ? r + Q : r;
        }

        private static int Compress(int x, int d)
        {
            long num = ((long)x << d) + 1664L;
            return (int)((num / Q) & ((1L << d) - 1L));
        }

        private static int Decompress(int y, int d)
        {
            return (y * Q + (1 << (d - 1))) >> d;
        }

        private static void Ntt(int[] f)
        {
            int i = 1;
            for (int len = 128; len >= 2; len >>= 1)
            {
                for (int start = 0; start < 256; start += 2 * len)
                {
                    int zeta = ZetaNtt[i++];
                    for (int j = start; j < start + len; j++)
                    {
                        int t = (zeta * f[j + len]) % Q;
                        int a = f[j] - t;
                        f[j + len] = a < 0 ? a + Q : a;
                        int b = f[j] + t;
                        f[j] = b >= Q ? b - Q : b;
                    }
                }
            }
        }

        private static void InvNtt(int[] f)
        {
            int i = 127;
            for (int len = 2; len <= 128; len <<= 1)
            {
                for (int start = 0; start < 256; start += 2 * len)
                {
                    int zeta = ZetaNtt[i--];
                    for (int j = start; j < start + len; j++)
                    {
                        int t = f[j];
                        int s = t + f[j + len];
                        f[j] = s >= Q ? s - Q : s;
                        int diff = f[j + len] - t;
                        if (diff < 0) diff += Q;
                        f[j + len] = (zeta * diff) % Q;
                    }
                }
            }
            for (int j = 0; j < 256; j++) f[j] = (f[j] * 3303) % Q;
        }

        private static void MultiplyNttsAdd(int[] acc, int[] a, int[] b)
        {
            for (int i = 0; i < 128; i++)
            {
                int idx = 2 * i;
                int a0 = a[idx], a1 = a[idx + 1];
                int b0 = b[idx], b1 = b[idx + 1];
                int c0 = (a0 * b0 + ((a1 * b1) % Q) * GammaMul[i]) % Q;
                int c1 = (a0 * b1 + a1 * b0) % Q;
                int s0 = acc[idx] + c0;
                acc[idx] = s0 >= Q ? s0 - Q : s0;
                int s1 = acc[idx + 1] + c1;
                acc[idx + 1] = s1 >= Q ? s1 - Q : s1;
            }
        }

        private static void PolyAdd(int[] dst, int[] src)
        {
            for (int i = 0; i < 256; i++)
            {
                int s = dst[i] + src[i];
                dst[i] = s >= Q ? s - Q : s;
            }
        }

        private static void PolySub(int[] dst, int[] src)
        {
            for (int i = 0; i < 256; i++)
            {
                int d = dst[i] - src[i];
                dst[i] = d < 0 ? d + Q : d;
            }
        }

        private static int[] SampleNtt(byte[] rho, byte b1, byte b2)
        {
            byte[] seed = new byte[34];
            Buffer.BlockCopy(rho, 0, seed, 0, 32);
            seed[32] = b1;
            seed[33] = b2;
            var xof = new Sha3.Shake128Xof(seed);
            int[] a = new int[256];
            int j = 0;
            while (j < 256)
            {
                int c0 = xof.NextByte();
                int c1 = xof.NextByte();
                int c2 = xof.NextByte();
                int d1 = c0 | ((c1 & 0x0F) << 8);
                int d2 = (c1 >> 4) | (c2 << 4);
                if (d1 < Q) a[j++] = d1;
                if (d2 < Q && j < 256) a[j++] = d2;
            }
            return a;
        }

        private static int[] SamplePolyCbd2(byte[] sigma, byte nonce)
        {
            byte[] prfIn = new byte[33];
            Buffer.BlockCopy(sigma, 0, prfIn, 0, 32);
            prfIn[32] = nonce;
            byte[] b = Sha3.Shake256(prfIn, 128);
            int[] f = new int[256];
            for (int i = 0; i < 256; i++)
            {
                int bitPos = 4 * i;
                int byteVal = (b[bitPos >> 3] >> (bitPos & 7)) & 0x0F;
                int x = (byteVal & 1) + ((byteVal >> 1) & 1);
                int y = ((byteVal >> 2) & 1) + ((byteVal >> 3) & 1);
                int diff = x - y;
                f[i] = diff < 0 ? diff + Q : diff;
            }
            return f;
        }

        private static byte[] ByteEncode(int[] f, int d)
        {
            byte[] outBytes = new byte[32 * d];
            int bitBuf = 0;
            int bitCnt = 0;
            int outPos = 0;
            int mask = (1 << d) - 1;
            for (int i = 0; i < 256; i++)
            {
                bitBuf |= (f[i] & mask) << bitCnt;
                bitCnt += d;
                while (bitCnt >= 8)
                {
                    outBytes[outPos++] = (byte)(bitBuf & 0xFF);
                    bitBuf >>= 8;
                    bitCnt -= 8;
                }
            }
            return outBytes;
        }

        private static int[] ByteDecode(byte[] data, int offset, int d, bool checkModQ)
        {
            int[] f = new int[256];
            int bitBuf = 0;
            int bitCnt = 0;
            int inPos = offset;
            int mask = (1 << d) - 1;
            for (int i = 0; i < 256; i++)
            {
                while (bitCnt < d)
                {
                    bitBuf |= ((int)data[inPos++]) << bitCnt;
                    bitCnt += 8;
                }
                int val = bitBuf & mask;
                bitBuf >>= d;
                bitCnt -= d;
                if (checkModQ && val >= Q) return null;
                f[i] = d == 12 ? (val % Q) : val;
            }
            return f;
        }

        private static void KPkeKeyGen(byte[] d32, out byte[] ekPke, out byte[] dkPke)
        {
            byte[] dWithK = new byte[33];
            Buffer.BlockCopy(d32, 0, dWithK, 0, 32);
            dWithK[32] = K; // FIPS 203 domain separation byte k=3!
            byte[] g = Sha3.Sha3_512(dWithK);
            byte[] rho = new byte[32];
            byte[] sigma = new byte[32];
            Buffer.BlockCopy(g, 0, rho, 0, 32);
            Buffer.BlockCopy(g, 32, sigma, 0, 32);

            int[][] sHat = new int[K][];
            int[][] eHat = new int[K][];
            byte n = 0;
            for (int i = 0; i < K; i++) { sHat[i] = SamplePolyCbd2(sigma, n++); Ntt(sHat[i]); }
            for (int i = 0; i < K; i++) { eHat[i] = SamplePolyCbd2(sigma, n++); Ntt(eHat[i]); }

            int[][] tHat = new int[K][];
            for (int i = 0; i < K; i++)
            {
                tHat[i] = new int[256];
                for (int j = 0; j < K; j++)
                {
                    int[] aij = SampleNtt(rho, (byte)j, (byte)i);
                    MultiplyNttsAdd(tHat[i], aij, sHat[j]);
                }
                PolyAdd(tHat[i], eHat[i]);
            }

            ekPke = new byte[EkSize];
            dkPke = new byte[384 * K];
            for (int i = 0; i < K; i++)
            {
                byte[] te = ByteEncode(tHat[i], 12);
                Buffer.BlockCopy(te, 0, ekPke, i * 384, 384);
                byte[] se = ByteEncode(sHat[i], 12);
                Buffer.BlockCopy(se, 0, dkPke, i * 384, 384);
            }
            Buffer.BlockCopy(rho, 0, ekPke, 384 * K, 32);
        }

        private static byte[] KPkeEncrypt(byte[] ekPke, byte[] m32, byte[] r32)
        {
            int[][] tHat = new int[K][];
            for (int i = 0; i < K; i++)
            {
                tHat[i] = ByteDecode(ekPke, i * 384, 12, true);
                if (tHat[i] == null) return null;
            }
            byte[] rho = new byte[32];
            Buffer.BlockCopy(ekPke, 384 * K, rho, 0, 32);

            int[][] yHat = new int[K][];
            int[][] e1 = new int[K][];
            byte n = 0;
            for (int i = 0; i < K; i++) { yHat[i] = SamplePolyCbd2(r32, n++); Ntt(yHat[i]); }
            for (int i = 0; i < K; i++) e1[i] = SamplePolyCbd2(r32, n++);
            int[] e2 = SamplePolyCbd2(r32, n);

            byte[] ct = new byte[CtSize];
            for (int i = 0; i < K; i++)
            {
                int[] u = new int[256];
                for (int j = 0; j < K; j++)
                {
                    // A^T[i][j] = A[j][i] = SampleNtt(rho, i, j)
                    int[] aji = SampleNtt(rho, (byte)i, (byte)j);
                    MultiplyNttsAdd(u, aji, yHat[j]);
                }
                InvNtt(u);
                PolyAdd(u, e1[i]);
                for (int c = 0; c < 256; c++) u[c] = Compress(u[c], 10);
                byte[] uEnc = ByteEncode(u, 10);
                Buffer.BlockCopy(uEnc, 0, ct, i * 320, 320);
            }

            int[] v = new int[256];
            for (int i = 0; i < K; i++) MultiplyNttsAdd(v, tHat[i], yHat[i]);
            InvNtt(v);
            PolyAdd(v, e2);
            int[] mu = ByteDecode(m32, 0, 1, false);
            for (int c = 0; c < 256; c++) mu[c] = Decompress(mu[c], 1);
            PolyAdd(v, mu);
            for (int c = 0; c < 256; c++) v[c] = Compress(v[c], 4);
            byte[] vEnc = ByteEncode(v, 4);
            Buffer.BlockCopy(vEnc, 0, ct, 960, 128);
            return ct;
        }

        private static byte[] KPkeDecrypt(byte[] dkPke, byte[] ct)
        {
            int[][] sHat = new int[K][];
            int[][] uHat = new int[K][];
            for (int i = 0; i < K; i++)
            {
                sHat[i] = ByteDecode(dkPke, i * 384, 12, false);
                uHat[i] = ByteDecode(ct, i * 320, 10, false);
                for (int c = 0; c < 256; c++) uHat[i][c] = Decompress(uHat[i][c], 10);
                Ntt(uHat[i]);
            }
            int[] v = ByteDecode(ct, 960, 4, false);
            for (int c = 0; c < 256; c++) v[c] = Decompress(v[c], 4);

            int[] su = new int[256];
            for (int i = 0; i < K; i++) MultiplyNttsAdd(su, sHat[i], uHat[i]);
            InvNtt(su);
            PolySub(v, su);
            for (int c = 0; c < 256; c++) v[c] = Compress(v[c], 1);
            return ByteEncode(v, 1);
        }

        /// <summary>Generates a random 64-byte ML-KEM-768 seed (d || z) and derives (ek 1184B, dk 2400B).</summary>
        public static byte[] GenerateSeed()
        {
            return AesGcmNative.RandomBytes(SeedSize);
        }

        /// <summary>Deterministically derives ML-KEM-768 (ek 1184B, dk 2400B) from a 64-byte seed (d[32] || z[32]).</summary>
        public static void KeyGenFromSeed(byte[] seed64, out byte[] ek, out byte[] dk)
        {
            if (seed64 == null || seed64.Length != SeedSize) throw new ArgumentException("ML-KEM-768 seed must be 64 bytes");
            byte[] d = new byte[32];
            byte[] z = new byte[32];
            Buffer.BlockCopy(seed64, 0, d, 0, 32);
            Buffer.BlockCopy(seed64, 32, z, 0, 32);

            byte[] ekPke, dkPke;
            KPkeKeyGen(d, out ekPke, out dkPke);
            byte[] hEk = Sha3.Sha3_256(ekPke);

            ek = ekPke;
            dk = new byte[DkSize];
            Buffer.BlockCopy(dkPke, 0, dk, 0, 1152);
            Buffer.BlockCopy(ekPke, 0, dk, 1152, 1184);
            Buffer.BlockCopy(hEk, 0, dk, 2336, 32);
            Buffer.BlockCopy(z, 0, dk, 2368, 32);
        }

        /// <summary>Validates an ML-KEM-768 encapsulation key (1184 bytes, all 12-bit coefficients < 3329).</summary>
        public static bool ValidateEk(byte[] ek)
        {
            if (ek == null || ek.Length != EkSize) return false;
            for (int i = 0; i < K; i++)
            {
                if (ByteDecode(ek, i * 384, 12, true) == null) return false;
            }
            return true;
        }

        /// <summary>ML-KEM-768.Encaps(ek) -> (sharedSecret 32B, ciphertext 1088B).</summary>
        public static bool Encaps(byte[] ek, out byte[] sharedSecret, out byte[] ciphertext)
        {
            byte[] m = AesGcmNative.RandomBytes(32);
            return EncapsDeterministic(ek, m, out sharedSecret, out ciphertext);
        }

        /// <summary>FIPS 203 Algorithm 17 ML-KEM.Encaps_internal(ek, m32) for deterministic testing and key encapsulation.</summary>
        public static bool EncapsDeterministic(byte[] ek, byte[] m32, out byte[] sharedSecret, out byte[] ciphertext)
        {
            sharedSecret = null;
            ciphertext = null;
            if (ek == null || ek.Length != EkSize || m32 == null || m32.Length != 32) return false;
            byte[] hEk = Sha3.Sha3_256(ek);
            byte[] kr = Sha3.Sha3_512(m32, hEk);
            byte[] k = new byte[32];
            byte[] r = new byte[32];
            Buffer.BlockCopy(kr, 0, k, 0, 32);
            Buffer.BlockCopy(kr, 32, r, 0, 32);

            byte[] ct = KPkeEncrypt(ek, m32, r);
            if (ct == null) return false;
            sharedSecret = k;
            ciphertext = ct;
            return true;
        }

        /// <summary>FIPS 203 Algorithm 18 ML-KEM.Decaps(dk, ct) -> 32-byte shared secret (constant-time implicit rejection).</summary>
        public static byte[] Decaps(byte[] dk, byte[] ct)
        {
            if (dk == null || dk.Length != DkSize || ct == null || ct.Length != CtSize)
                throw new ArgumentException("Invalid ML-KEM-768 dk or ct size");

            byte[] dkPke = new byte[1152];
            byte[] ekPke = new byte[1184];
            byte[] hEk = new byte[32];
            byte[] z = new byte[32];
            Buffer.BlockCopy(dk, 0, dkPke, 0, 1152);
            Buffer.BlockCopy(dk, 1152, ekPke, 0, 1184);
            Buffer.BlockCopy(dk, 2336, hEk, 0, 32);
            Buffer.BlockCopy(dk, 2368, z, 0, 32);

            byte[] mPrime = KPkeDecrypt(dkPke, ct);
            byte[] krPrime = Sha3.Sha3_512(mPrime, hEk);
            byte[] kPrime = new byte[32];
            byte[] rPrime = new byte[32];
            Buffer.BlockCopy(krPrime, 0, kPrime, 0, 32);
            Buffer.BlockCopy(krPrime, 32, rPrime, 0, 32);

            byte[] zc = new byte[32 + CtSize];
            Buffer.BlockCopy(z, 0, zc, 0, 32);
            Buffer.BlockCopy(ct, 0, zc, 32, CtSize);
            byte[] kBar = Sha3.Shake256(zc, 32);

            byte[] ctPrime = KPkeEncrypt(ekPke, mPrime, rPrime);
            int diff = ctPrime == null ? 1 : 0;
            if (ctPrime != null)
            {
                for (int i = 0; i < CtSize; i++) diff |= ct[i] ^ ctPrime[i];
            }
            // Constant-time select: mask = 0xFF if diff == 0 else 0x00
            int isZero = (int)((((uint)(diff | -diff)) >> 31) ^ 1u);
            byte mask = (byte)(0 - isZero);
            byte invMask = (byte)(~mask);

            byte[] outKey = new byte[32];
            for (int i = 0; i < 32; i++)
                outKey[i] = (byte)((kPrime[i] & mask) | (kBar[i] & invMask));
            return outKey;
        }
    }
}
