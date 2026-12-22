using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Media;
using System.Runtime.InteropServices;
using System.Threading;

namespace Sotto.Audio
{
    /// <summary>
    /// Deadlock-free Win32 winmm.dll audio engine using CALLBACK_EVENT on dedicated background threads.
    /// StopCallAudio() returns in &lt;1ms on the UI thread (zero freeze on call hangup!).
    /// Supports voice notes (.wav), live PC3 encrypted voice calls, and Acoustic Crystal Chime I/O.
    /// </summary>
    public sealed class WinAudio : IDisposable
    {
        public const int SampleRate = 16000;
        private const int Channels = 1;
        private const int BitsPerSample = 16;
        private const int FrameBytes = 1280; // 40 ms @ 16kHz 16-bit mono
        private const int BufferCount = 4;
        private const int CALLBACK_EVENT = 0x00050000;
        private const uint WHDR_DONE = 0x00000001;

        [StructLayout(LayoutKind.Sequential)]
        private struct WAVEFORMATEX
        {
            public ushort wFormatTag;
            public ushort nChannels;
            public uint nSamplesPerSec;
            public uint nAvgBytesPerSec;
            public ushort nBlockAlign;
            public ushort wBitsPerSample;
            public ushort cbSize;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct WAVEHDR
        {
            public IntPtr lpData;
            public uint dwBufferLength;
            public uint dwBytesRecorded;
            public IntPtr dwUser;
            public uint dwFlags;
            public uint dwLoops;
            public IntPtr lpNext;
            public IntPtr reserved;
        }

        [DllImport("winmm.dll")] private static extern int waveInOpen(out IntPtr hWaveIn, int uDeviceID, ref WAVEFORMATEX lpFormat, IntPtr dwCallback, IntPtr dwInstance, int fdwOpen);
        [DllImport("winmm.dll")] private static extern int waveInPrepareHeader(IntPtr hWaveIn, IntPtr lpWaveInHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveInUnprepareHeader(IntPtr hWaveIn, IntPtr lpWaveInHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveInAddBuffer(IntPtr hWaveIn, IntPtr lpWaveInHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveInStart(IntPtr hWaveIn);
        [DllImport("winmm.dll")] private static extern int waveInReset(IntPtr hWaveIn);
        [DllImport("winmm.dll")] private static extern int waveInClose(IntPtr hWaveIn);

        [DllImport("winmm.dll")] private static extern int waveOutOpen(out IntPtr hWaveOut, int uDeviceID, ref WAVEFORMATEX lpFormat, IntPtr dwCallback, IntPtr dwInstance, int fdwOpen);
        [DllImport("winmm.dll")] private static extern int waveOutPrepareHeader(IntPtr hWaveOut, IntPtr lpWaveOutHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveOutUnprepareHeader(IntPtr hWaveOut, IntPtr lpWaveOutHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveOutWrite(IntPtr hWaveOut, IntPtr lpWaveOutHdr, int uSize);
        [DllImport("winmm.dll")] private static extern int waveOutReset(IntPtr hWaveOut);
        [DllImport("winmm.dll")] private static extern int waveOutClose(IntPtr hWaveOut);

        private readonly object _stateLock = new object();
        private volatile bool _muted;
        private CancellationTokenSource _inCts;
        private CancellationTokenSource _outCts;
        private AutoResetEvent _inEvent;
        private AutoResetEvent _outEvent;
        private Thread _inThread;
        private Thread _outThread;
        private ConcurrentQueue<byte[]> _outQueue = new ConcurrentQueue<byte[]>();

        private readonly object _recLock = new object();
        private MemoryStream _voiceBuffer;
        private Action<byte[]> _liveMicHandler;
        private SoundPlayer _player;

        public bool IsRecording { get { var c = _inCts; return c != null && !c.IsCancellationRequested; } }
        public bool IsMuted { get { return _muted; } set { _muted = value; } }

        private static WAVEFORMATEX MakeFormat()
        {
            return new WAVEFORMATEX
            {
                wFormatTag = 1,
                nChannels = Channels,
                nSamplesPerSec = SampleRate,
                wBitsPerSample = BitsPerSample,
                nBlockAlign = Channels * (BitsPerSample / 8),
                nAvgBytesPerSec = SampleRate * Channels * (BitsPerSample / 8),
                cbSize = 0
            };
        }

        public bool StartVoiceRecording()
        {
            StopCaptureAsync();
            lock (_recLock) { _voiceBuffer = new MemoryStream(); }
            _liveMicHandler = null;
            return StartMicThread(true);
        }

        public static byte[] WrapCompactVoiceWav(byte[] pcm16k16)
        {
            if (pcm16k16 == null || pcm16k16.Length < 4) return WrapWav(pcm16k16 ?? new byte[0]);
            int n8 = pcm16k16.Length / 4;
            byte[] pcm8 = new byte[n8];
            for (int i = 0; i < n8; i++)
            {
                int off = i * 4;
                short s1 = (short)(pcm16k16[off] | (pcm16k16[off + 1] << 8));
                short s2 = (short)(pcm16k16[off + 2] | (pcm16k16[off + 3] << 8));
                int avg = (s1 + s2) / 2;
                pcm8[i] = (byte)(((avg + 32768) >> 8) & 0xFF);
            }
            int sr = 8000;
            using (var ms = new MemoryStream(44 + pcm8.Length))
            using (var bw = new BinaryWriter(ms))
            {
                bw.Write(new char[] { 'R', 'I', 'F', 'F' });
                bw.Write(36 + pcm8.Length);
                bw.Write(new char[] { 'W', 'A', 'V', 'E', 'f', 'm', 't', ' ' });
                bw.Write(16);
                bw.Write((short)1);
                bw.Write((short)1);
                bw.Write(sr);
                bw.Write(sr);
                bw.Write((short)1);
                bw.Write((short)8);
                bw.Write(new char[] { 'd', 'a', 't', 'a' });
                bw.Write(pcm8.Length);
                bw.Write(pcm8);
                return ms.ToArray();
            }
        }

        public byte[] StopVoiceRecordingWav(out int durationSec)
        {
            StopCaptureSync(450);
            byte[] pcm;
            lock (_recLock)
            {
                pcm = _voiceBuffer != null ? _voiceBuffer.ToArray() : new byte[0];
                if (_voiceBuffer != null) { _voiceBuffer.Dispose(); _voiceBuffer = null; }
            }
            durationSec = Math.Max(1, pcm.Length / (SampleRate * 2));
            return WrapCompactVoiceWav(pcm);
        }

        /// <summary>Captures raw 16kHz 16-bit mono PCM for Acoustic Crystal Chime listening.</summary>
        public bool StartAcousticListen(Action<byte[]> onPcmChunk)
        {
            StopCaptureAsync();
            _liveMicHandler = onPcmChunk;
            _muted = false;
            return StartMicThread(false);
        }

        public void StopAcousticListen()
        {
            _liveMicHandler = null;
            StopCaptureAsync();
        }

        public bool StartCallAudio(Action<byte[]> onMicFrame)
        {
            StopCallAudio();
            _liveMicHandler = onMicFrame;
            _muted = false;
            StartOutThread();
            return StartMicThread(false);
        }

        /// <summary>Non-blocking teardown — returns to the UI thread in &lt;1ms; WinMM closes on worker threads.</summary>
        public void StopCallAudio()
        {
            _liveMicHandler = null;
            StopCaptureAsync();
            StopOutAsync();
        }

        public void PlayCallFrame(byte[] pcm)
        {
            var outCts = _outCts;
            if (outCts == null || outCts.IsCancellationRequested || pcm == null || pcm.Length == 0) return;
            // Cap queue depth to prevent unbounded latency buildup
            byte[] dropped;
            while (_outQueue.Count >= 10) _outQueue.TryDequeue(out dropped);
            _outQueue.Enqueue(pcm);
            var ev = _outEvent;
            if (ev != null) { try { ev.Set(); } catch { } }
        }

        private bool StartMicThread(bool waitForReady)
        {
            var ready = waitForReady ? new ManualResetEventSlim(false) : null;
            bool openedOk = !waitForReady;
            var cts = new CancellationTokenSource();
            var token = cts.Token;
            var ev = new AutoResetEvent(false);
            lock (_stateLock)
            {
                _inCts = cts;
                _inEvent = ev;
            }
            var t = new Thread(() =>
            {
                IntPtr hIn = IntPtr.Zero;
                var bufs = new List<IntPtr>();
                var hdrs = new List<IntPtr>();
                int sz = Marshal.SizeOf(typeof(WAVEHDR));
                try
                {
                    if (token.IsCancellationRequested) return;
                    var fmt = MakeFormat();
                    IntPtr evHandle = ev.SafeWaitHandle.DangerousGetHandle();
                    if (waveInOpen(out hIn, -1, ref fmt, evHandle, IntPtr.Zero, CALLBACK_EVENT) != 0)
                    {
                        hIn = IntPtr.Zero;
                        openedOk = false;
                        if (ready != null) ready.Set();
                        return;
                    }
                    for (int i = 0; i < BufferCount; i++)
                    {
                        IntPtr buf = Marshal.AllocHGlobal(FrameBytes);
                        var hdr = new WAVEHDR { lpData = buf, dwBufferLength = FrameBytes };
                        IntPtr hp = Marshal.AllocHGlobal(sz);
                        Marshal.StructureToPtr(hdr, hp, false);
                        waveInPrepareHeader(hIn, hp, sz);
                        waveInAddBuffer(hIn, hp, sz);
                        bufs.Add(buf);
                        hdrs.Add(hp);
                    }
                    openedOk = (waveInStart(hIn) == 0);
                    if (ready != null) ready.Set();
                    if (!openedOk) return;

                    while (!token.IsCancellationRequested)
                    {
                        ev.WaitOne(80);
                        if (token.IsCancellationRequested) break;
                        for (int i = 0; i < hdrs.Count; i++)
                        {
                            var hdr = (WAVEHDR)Marshal.PtrToStructure(hdrs[i], typeof(WAVEHDR));
                            if ((hdr.dwFlags & WHDR_DONE) == 0) continue;
                            int len = (int)hdr.dwBytesRecorded;
                            if (len > 0 && !_muted)
                            {
                                byte[] pcm = new byte[len];
                                Marshal.Copy(hdr.lpData, pcm, 0, len);
                                var cb = _liveMicHandler;
                                if (cb != null)
                                {
                                    try { cb(pcm); } catch { }
                                }
                                else
                                {
                                    lock (_recLock) { if (_voiceBuffer != null) _voiceBuffer.Write(pcm, 0, pcm.Length); }
                                }
                            }
                            if (!token.IsCancellationRequested)
                            {
                                hdr.dwBytesRecorded = 0;
                                hdr.dwFlags &= ~WHDR_DONE;
                                Marshal.StructureToPtr(hdr, hdrs[i], false);
                                waveInAddBuffer(hIn, hdrs[i], sz);
                            }
                        }
                    }
                }
                catch
                {
                    if (ready != null) { try { ready.Set(); } catch { } }
                }
                finally
                {
                    if (hIn != IntPtr.Zero)
                    {
                        try { waveInReset(hIn); } catch { }
                        for (int i = 0; i < hdrs.Count; i++)
                        {
                            try { waveInUnprepareHeader(hIn, hdrs[i], sz); } catch { }
                            try { Marshal.FreeHGlobal(hdrs[i]); } catch { }
                        }
                        for (int i = 0; i < bufs.Count; i++)
                        {
                            try { Marshal.FreeHGlobal(bufs[i]); } catch { }
                        }
                        try { waveInClose(hIn); } catch { }
                    }
                    try { ev.Dispose(); } catch { }
                    try { cts.Dispose(); } catch { }
                }
            }) { IsBackground = true, Name = "obs-winmm-in" };

            lock (_stateLock) { _inThread = t; }
            t.Start();
            if (ready != null)
            {
                ready.Wait(600);
                ready.Dispose();
            }
            return openedOk;
        }

        private void StartOutThread()
        {
            var cts = new CancellationTokenSource();
            var token = cts.Token;
            var ev = new AutoResetEvent(false);
            var queue = new ConcurrentQueue<byte[]>();
            _outQueue = queue;
            lock (_stateLock)
            {
                _outCts = cts;
                _outEvent = ev;
            }
            var t = new Thread(() =>
            {
                IntPtr hOut = IntPtr.Zero;
                var active = new List<KeyValuePair<IntPtr, IntPtr>>(); // hdrPtr, dataPtr
                int sz = Marshal.SizeOf(typeof(WAVEHDR));
                try
                {
                    if (token.IsCancellationRequested) return;
                    var fmt = MakeFormat();
                    IntPtr evHandle = ev.SafeWaitHandle.DangerousGetHandle();
                    if (waveOutOpen(out hOut, -1, ref fmt, evHandle, IntPtr.Zero, CALLBACK_EVENT) != 0)
                    {
                        hOut = IntPtr.Zero;
                        return;
                    }
                    while (!token.IsCancellationRequested)
                    {
                        // Reclaim completed playback buffers cleanly on this same thread
                        for (int i = active.Count - 1; i >= 0; i--)
                        {
                            var hdr = (WAVEHDR)Marshal.PtrToStructure(active[i].Key, typeof(WAVEHDR));
                            if ((hdr.dwFlags & WHDR_DONE) != 0)
                            {
                                waveOutUnprepareHeader(hOut, active[i].Key, sz);
                                Marshal.FreeHGlobal(active[i].Value);
                                Marshal.FreeHGlobal(active[i].Key);
                                active.RemoveAt(i);
                            }
                        }

                        byte[] pcm;
                        while (!token.IsCancellationRequested && queue.TryDequeue(out pcm))
                        {
                            IntPtr dataPtr = Marshal.AllocHGlobal(pcm.Length);
                            Marshal.Copy(pcm, 0, dataPtr, pcm.Length);
                            var hdr = new WAVEHDR { lpData = dataPtr, dwBufferLength = (uint)pcm.Length };
                            IntPtr hdrPtr = Marshal.AllocHGlobal(sz);
                            Marshal.StructureToPtr(hdr, hdrPtr, false);
                            if (waveOutPrepareHeader(hOut, hdrPtr, sz) == 0 && waveOutWrite(hOut, hdrPtr, sz) == 0)
                            {
                                active.Add(new KeyValuePair<IntPtr, IntPtr>(hdrPtr, dataPtr));
                            }
                            else
                            {
                                Marshal.FreeHGlobal(dataPtr);
                                Marshal.FreeHGlobal(hdrPtr);
                            }
                        }

                        ev.WaitOne(80);
                    }
                }
                catch { }
                finally
                {
                    if (hOut != IntPtr.Zero)
                    {
                        try { waveOutReset(hOut); } catch { }
                        for (int i = 0; i < active.Count; i++)
                        {
                            try { waveOutUnprepareHeader(hOut, active[i].Key, sz); } catch { }
                            try { Marshal.FreeHGlobal(active[i].Value); } catch { }
                            try { Marshal.FreeHGlobal(active[i].Key); } catch { }
                        }
                        try { waveOutClose(hOut); } catch { }
                    }
                    try { ev.Dispose(); } catch { }
                    try { cts.Dispose(); } catch { }
                }
            }) { IsBackground = true, Name = "obs-winmm-out" };

            lock (_stateLock) { _outThread = t; }
            t.Start();
        }

        private void StopCaptureAsync()
        {
            CancellationTokenSource cts;
            AutoResetEvent ev;
            lock (_stateLock)
            {
                cts = _inCts;
                _inCts = null;
                ev = _inEvent;
                _inEvent = null;
            }
            if (cts != null) { try { cts.Cancel(); } catch { } }
            if (ev != null) { try { ev.Set(); } catch { } }
        }

        private void StopCaptureSync(int timeoutMs)
        {
            CancellationTokenSource cts;
            Thread t;
            AutoResetEvent ev;
            lock (_stateLock)
            {
                cts = _inCts;
                _inCts = null;
                ev = _inEvent;
                _inEvent = null;
                t = _inThread;
                _inThread = null;
            }
            if (cts != null) { try { cts.Cancel(); } catch { } }
            if (ev != null) { try { ev.Set(); } catch { } }
            if (t != null && t.IsAlive) { try { t.Join(timeoutMs); } catch { } }
        }

        private void StopOutAsync()
        {
            CancellationTokenSource cts;
            AutoResetEvent ev;
            lock (_stateLock)
            {
                cts = _outCts;
                _outCts = null;
                ev = _outEvent;
                _outEvent = null;
            }
            if (cts != null) { try { cts.Cancel(); } catch { } }
            if (ev != null) { try { ev.Set(); } catch { } }
        }

        public void PlayWavFile(string path)
        {
            try
            {
                if (_player != null) { _player.Stop(); _player.Dispose(); }
                _player = new SoundPlayer(path);
                _player.Play();
            }
            catch { }
        }

        private int _playGen;

        public void StopWavPlayback()
        {
            Interlocked.Increment(ref _playGen);
            try { if (_player != null) { _player.Stop(); _player.Dispose(); _player = null; } } catch { }
        }

        public void PlayWavFileSeekable(string path, double startFraction, Action<double> onProgress, Action onDone)
        {
            StopWavPlayback();
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) { if (onDone != null) onDone(); return; }
            int myGen = Interlocked.Increment(ref _playGen);
            double clamped = Math.Max(0.0, Math.Min(0.96, startFraction));
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    byte[] wav = File.ReadAllBytes(path);
                    if (wav.Length < 44) { if (onDone != null) onDone(); return; }
                    int sr = BitConverter.ToInt32(wav, 24);
                    short bits = BitConverter.ToInt16(wav, 34);
                    if (sr < 4000 || sr > 48000) sr = SampleRate;
                    if (bits != 8 && bits != 16) bits = 16;
                    int bytesPerSample = bits / 8;
                    byte[] pcm = ExtractPcmFromWav(wav);
                    if (pcm.Length == 0) { if (onDone != null) onDone(); return; }
                    int startByte = (int)(pcm.Length * clamped);
                    if (bytesPerSample == 2) startByte = startByte & ~1;
                    if (startByte < 0) startByte = 0;
                    if (startByte >= pcm.Length - bytesPerSample) startByte = Math.Max(0, pcm.Length - bytesPerSample);
                    int remLen = pcm.Length - startByte;

                    byte[] slicedWav;
                    using (var ms = new MemoryStream(44 + remLen))
                    using (var bw = new BinaryWriter(ms))
                    {
                        bw.Write(new char[] { 'R', 'I', 'F', 'F' });
                        bw.Write(36 + remLen);
                        bw.Write(new char[] { 'W', 'A', 'V', 'E', 'f', 'm', 't', ' ' });
                        bw.Write(16);
                        bw.Write((short)1);
                        bw.Write((short)1);
                        bw.Write(sr);
                        bw.Write(sr * bytesPerSample);
                        bw.Write((short)bytesPerSample);
                        bw.Write(bits);
                        bw.Write(new char[] { 'd', 'a', 't', 'a' });
                        bw.Write(remLen);
                        bw.Write(pcm, startByte, remLen);
                        slicedWav = ms.ToArray();
                    }

                    long remMs = Math.Max(180L, (remLen * 1000L) / Math.Max(1, sr * bytesPerSample));
                    using (var playMs = new MemoryStream(slicedWav))
                    {
                        var sp = new SoundPlayer(playMs);
                        _player = sp;
                        sp.Play();
                        long t0 = Environment.TickCount;
                        while (Volatile.Read(ref _playGen) == myGen)
                        {
                            long el = (Environment.TickCount - t0) & 0x7FFFFFFF;
                            double localFrac = Math.Max(0.0, Math.Min(1.0, (double)el / remMs));
                            double totalFrac = Math.Max(0.0, Math.Min(1.0, clamped + (1.0 - clamped) * localFrac));
                            if (onProgress != null) onProgress(totalFrac);
                            if (el >= remMs + 80) break;
                            Thread.Sleep(45);
                        }
                        if (Volatile.Read(ref _playGen) == myGen)
                        {
                            try { sp.Stop(); sp.Dispose(); } catch { }
                            if (ReferenceEquals(_player, sp)) _player = null;
                            if (onDone != null) onDone();
                        }
                    }
                }
                catch
                {
                    if (Volatile.Read(ref _playGen) == myGen && onDone != null) onDone();
                }
            });
        }

        public void PlayWavBytes(byte[] wavBytes)
        {
            if (wavBytes == null || wavBytes.Length < 44) return;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                try
                {
                    using (var ms = new MemoryStream(wavBytes))
                    using (var sp = new SoundPlayer(ms))
                    {
                        sp.PlaySync();
                    }
                }
                catch { }
            });
        }

        public static byte[] WrapWav(byte[] pcm)
        {
            using (var ms = new MemoryStream())
            using (var bw = new BinaryWriter(ms))
            {
                bw.Write(new char[] { 'R', 'I', 'F', 'F' });
                bw.Write(36 + pcm.Length);
                bw.Write(new char[] { 'W', 'A', 'V', 'E' });
                bw.Write(new char[] { 'f', 'm', 't', ' ' });
                bw.Write(16);
                bw.Write((short)1);
                bw.Write((short)Channels);
                bw.Write(SampleRate);
                bw.Write(SampleRate * Channels * (BitsPerSample / 8));
                bw.Write((short)(Channels * (BitsPerSample / 8)));
                bw.Write((short)BitsPerSample);
                bw.Write(new char[] { 'd', 'a', 't', 'a' });
                bw.Write(pcm.Length);
                bw.Write(pcm);
                return ms.ToArray();
            }
        }

        public static byte[] ExtractPcmFromWav(byte[] wav)
        {
            if (wav == null || wav.Length < 44) return new byte[0];
            // Locate "data" chunk cleanly
            int pos = 12;
            while (pos + 8 <= wav.Length)
            {
                string id = System.Text.Encoding.ASCII.GetString(wav, pos, 4);
                int len = BitConverter.ToInt32(wav, pos + 4);
                pos += 8;
                if (id == "data" && len > 0 && pos + len <= wav.Length)
                {
                    byte[] pcm = new byte[len];
                    Buffer.BlockCopy(wav, pos, pcm, 0, len);
                    return pcm;
                }
                pos += Math.Max(0, len);
            }
            return new byte[0];
        }

        public void Dispose()
        {
            StopCallAudio();
            if (_player != null) { try { _player.Stop(); _player.Dispose(); } catch { } _player = null; }
        }
    }
}
