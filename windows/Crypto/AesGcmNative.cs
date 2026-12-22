using System;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Sotto.Crypto
{
    /// <summary>Native Windows CNG (bcrypt.dll) AES-256-GCM + SHA-256 + HMAC-SHA256 + HKDF-SHA256.</summary>
    public static class AesGcmNative
    {
        private const string BCRYPT_AES_ALGORITHM = "AES";
        private const string BCRYPT_CHAINING_MODE = "ChainingMode";
        private const string BCRYPT_CHAIN_MODE_GCM = "ChainingModeGCM";
        private const uint BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION = 1;

        [StructLayout(LayoutKind.Sequential)]
        private struct BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO
        {
            public int cbSize;
            public uint dwInfoVersion;
            public IntPtr pbNonce;
            public int cbNonce;
            public IntPtr pbAuthData;
            public int cbAuthData;
            public IntPtr pbTag;
            public int cbTag;
            public IntPtr pbMacContext;
            public int cbMacContext;
            public int cbAAD;
            public long cbData;
            public uint dwFlags;
        }

        [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
        private static extern int BCryptOpenAlgorithmProvider(out IntPtr phAlgorithm, string pszAlgId, string pszImplementation, uint dwFlags);

        [DllImport("bcrypt.dll")]
        private static extern int BCryptCloseAlgorithmProvider(IntPtr hAlgorithm, uint dwFlags);

        [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
        private static extern int BCryptSetProperty(IntPtr hObject, string pszProperty, byte[] pbInput, int cbInput, uint dwFlags);

        [DllImport("bcrypt.dll")]
        private static extern int BCryptGenerateSymmetricKey(IntPtr hAlgorithm, out IntPtr phKey, IntPtr pbKeyObject, int cbKeyObject, byte[] pbSecret, int cbSecret, uint dwFlags);

        [DllImport("bcrypt.dll")]
        private static extern int BCryptDestroyKey(IntPtr hKey);

        [DllImport("bcrypt.dll")]
        private static extern int BCryptEncrypt(
            IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo,
            byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

        [DllImport("bcrypt.dll")]
        private static extern int BCryptDecrypt(
            IntPtr hKey, byte[] pbInput, int cbInput, ref BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO pPaddingInfo,
            byte[] pbIV, int cbIV, byte[] pbOutput, int cbOutput, out int pcbResult, uint dwFlags);

        public static byte[] RandomBytes(int count)
        {
            byte[] b = new byte[count];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(b);
            return b;
        }

        public static byte[] Sha256(params byte[][] parts)
        {
            using (var sha = SHA256.Create())
            {
                for (int i = 0; i < parts.Length; i++)
                {
                    if (parts[i] != null && parts[i].Length > 0)
                        sha.TransformBlock(parts[i], 0, parts[i].Length, null, 0);
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return sha.Hash;
            }
        }

        public static byte[] HmacSha256(byte[] key, byte[] data)
        {
            using (var h = new HMACSHA256(key)) return h.ComputeHash(data);
        }

        public static byte[] HkdfSha256(byte[] ikm, byte[] salt, byte[] info, int outLen)
        {
            if (salt == null || salt.Length == 0) salt = new byte[32];
            if (info == null) info = new byte[0];
            byte[] prk = HmacSha256(salt, ikm);
            byte[] result = new byte[outLen];
            byte[] prev = new byte[0];
            int offset = 0;
            byte counter = 1;
            while (offset < outLen)
            {
                byte[] input = new byte[prev.Length + info.Length + 1];
                Buffer.BlockCopy(prev, 0, input, 0, prev.Length);
                Buffer.BlockCopy(info, 0, input, prev.Length, info.Length);
                input[input.Length - 1] = counter++;
                prev = HmacSha256(prk, input);
                int take = Math.Min(prev.Length, outLen - offset);
                Buffer.BlockCopy(prev, 0, result, offset, take);
                offset += take;
            }
            return result;
        }

        public static bool ConstantTimeEquals(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int diff = 0;
            for (int i = 0; i < a.Length; i++) diff |= a[i] ^ b[i];
            return diff == 0;
        }

        /// <summary>Returns ciphertext || 16-byte GCM tag (same layout as WebCrypto & Java AES/GCM/NoPadding).</summary>
        public static byte[] Seal(byte[] key, byte[] nonce, byte[] plaintext, byte[] aad)
        {
            if (key == null || key.Length != 32) throw new ArgumentException("AES-256 key must be 32 bytes");
            if (nonce == null || nonce.Length != 12) throw new ArgumentException("GCM nonce must be 12 bytes");
            if (plaintext == null) plaintext = new byte[0];
            if (aad == null) aad = new byte[0];

            IntPtr hAlg = IntPtr.Zero;
            IntPtr hKey = IntPtr.Zero;
            GCHandle hNonce = default(GCHandle);
            GCHandle hTag = default(GCHandle);
            GCHandle hAad = default(GCHandle);
            try
            {
                int st = BCryptOpenAlgorithmProvider(out hAlg, BCRYPT_AES_ALGORITHM, null, 0);
                if (st != 0) throw new CryptographicException("BCryptOpenAlgorithmProvider failed: " + st);

                byte[] mode = Encoding.Unicode.GetBytes(BCRYPT_CHAIN_MODE_GCM + "\0");
                st = BCryptSetProperty(hAlg, BCRYPT_CHAINING_MODE, mode, mode.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptSetProperty GCM failed: " + st);

                st = BCryptGenerateSymmetricKey(hAlg, out hKey, IntPtr.Zero, 0, key, key.Length, 0);
                if (st != 0) throw new CryptographicException("BCryptGenerateSymmetricKey failed: " + st);

                byte[] tag = new byte[16];
                hNonce = GCHandle.Alloc(nonce, GCHandleType.Pinned);
                hTag = GCHandle.Alloc(tag, GCHandleType.Pinned);
                if (aad.Length > 0) hAad = GCHandle.Alloc(aad, GCHandleType.Pinned);

                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO();
                info.cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO));
                info.dwInfoVersion = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION;
                info.pbNonce = hNonce.AddrOfPinnedObject();
                info.cbNonce = nonce.Length;
                info.pbTag = hTag.AddrOfPinnedObject();
                info.cbTag = tag.Length;
                if (aad.Length > 0)
                {
                    info.pbAuthData = hAad.AddrOfPinnedObject();
                    info.cbAuthData = aad.Length;
                }

                byte[] ct = new byte[plaintext.Length];
                int written;
                st = BCryptEncrypt(hKey, plaintext, plaintext.Length, ref info, null, 0, ct, ct.Length, out written, 0);
                if (st != 0) throw new CryptographicException("BCryptEncrypt GCM failed: " + st);

                byte[] outBuf = new byte[written + 16];
                Buffer.BlockCopy(ct, 0, outBuf, 0, written);
                Buffer.BlockCopy(tag, 0, outBuf, written, 16);
                return outBuf;
            }
            finally
            {
                if (hAad.IsAllocated) hAad.Free();
                if (hTag.IsAllocated) hTag.Free();
                if (hNonce.IsAllocated) hNonce.Free();
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }

        /// <summary>Decrypts ciphertext || 16-byte GCM tag; returns null if tag verification fails.</summary>
        public static byte[] Open(byte[] key, byte[] nonce, byte[] ctWithTag, byte[] aad)
        {
            if (key == null || key.Length != 32 || nonce == null || nonce.Length != 12) return null;
            if (ctWithTag == null || ctWithTag.Length < 16) return null;
            if (aad == null) aad = new byte[0];

            int ctLen = ctWithTag.Length - 16;
            byte[] ct = new byte[ctLen];
            byte[] tag = new byte[16];
            Buffer.BlockCopy(ctWithTag, 0, ct, 0, ctLen);
            Buffer.BlockCopy(ctWithTag, ctLen, tag, 0, 16);

            IntPtr hAlg = IntPtr.Zero;
            IntPtr hKey = IntPtr.Zero;
            GCHandle hNonce = default(GCHandle);
            GCHandle hTag = default(GCHandle);
            GCHandle hAad = default(GCHandle);
            try
            {
                if (BCryptOpenAlgorithmProvider(out hAlg, BCRYPT_AES_ALGORITHM, null, 0) != 0) return null;
                byte[] mode = Encoding.Unicode.GetBytes(BCRYPT_CHAIN_MODE_GCM + "\0");
                if (BCryptSetProperty(hAlg, BCRYPT_CHAINING_MODE, mode, mode.Length, 0) != 0) return null;
                if (BCryptGenerateSymmetricKey(hAlg, out hKey, IntPtr.Zero, 0, key, key.Length, 0) != 0) return null;

                hNonce = GCHandle.Alloc(nonce, GCHandleType.Pinned);
                hTag = GCHandle.Alloc(tag, GCHandleType.Pinned);
                if (aad.Length > 0) hAad = GCHandle.Alloc(aad, GCHandleType.Pinned);

                var info = new BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO();
                info.cbSize = Marshal.SizeOf(typeof(BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO));
                info.dwInfoVersion = BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO_VERSION;
                info.pbNonce = hNonce.AddrOfPinnedObject();
                info.cbNonce = nonce.Length;
                info.pbTag = hTag.AddrOfPinnedObject();
                info.cbTag = tag.Length;
                if (aad.Length > 0)
                {
                    info.pbAuthData = hAad.AddrOfPinnedObject();
                    info.cbAuthData = aad.Length;
                }

                byte[] pt = new byte[ctLen];
                int written;
                int st = BCryptDecrypt(hKey, ct, ctLen, ref info, null, 0, pt, pt.Length, out written, 0);
                if (st != 0) return null;
                if (written == pt.Length) return pt;
                byte[] trimmed = new byte[written];
                Buffer.BlockCopy(pt, 0, trimmed, 0, written);
                return trimmed;
            }
            catch
            {
                return null;
            }
            finally
            {
                if (hAad.IsAllocated) hAad.Free();
                if (hTag.IsAllocated) hTag.Free();
                if (hNonce.IsAllocated) hNonce.Free();
                if (hKey != IntPtr.Zero) BCryptDestroyKey(hKey);
                if (hAlg != IntPtr.Zero) BCryptCloseAlgorithmProvider(hAlg, 0);
            }
        }
    }
}
