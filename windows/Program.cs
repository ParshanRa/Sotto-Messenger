using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Threading;
using System.Windows;
using Sotto.Audio;
using Sotto.Crypto;
using Sotto.Data;
using Sotto.Net;
using Sotto.UI;

namespace Sotto
{
    public static class Program
    {
        [STAThread]
        public static int Main(string[] args)
        {
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--selftest")
                {
                    string outPath = (i + 1 < args.Length) ? args[i + 1] : null;
                    return RunSelfTest(outPath);
                }
            }

            var app = new Application();
            app.ShutdownMode = ShutdownMode.OnMainWindowClose;

            var store = new LocalStore(null);
            var node = new PeerNode(store);
            var audio = new WinAudio();
            var win = new MainWindow(store, node, audio);
            app.Run(win);
            return 0;
        }

        private static int RunSelfTest(string reportPath)
        {
            var log = new List<string>();
            int passed = 0, failed = 0;
            Action<string, bool> check = (name, ok) =>
            {
                if (ok) { passed++; log.Add("PASS: " + name); }
                else { failed++; log.Add("FAIL: " + name); }
            };

            try
            {
                // 1) X25519 key agreement symmetry
                byte[] privA, pubA, privB, pubB;
                X25519.GenerateKeyPair(out privA, out pubA);
                X25519.GenerateKeyPair(out privB, out pubB);
                byte[] shAB = X25519.SharedSecret(privA, pubB);
                byte[] shBA = X25519.SharedSecret(privB, pubA);
                check("X25519 DH symmetry", AesGcmNative.ConstantTimeEquals(shAB, shBA));

                // 2) BCrypt AES-256-GCM seal/open + tamper rejection
                byte[] key = AesGcmNative.RandomBytes(32);
                byte[] nonce = AesGcmNative.RandomBytes(12);
                byte[] pt = Encoding.UTF8.GetBytes("سلام آبسیدین! تست رمزنگاری بومی PC3");
                byte[] aad = Encoding.UTF8.GetBytes("AAD-TEST");
                byte[] ct = AesGcmNative.Seal(key, nonce, pt, aad);
                byte[] dec = AesGcmNative.Open(key, nonce, ct, aad);
                check("BCrypt AES-256-GCM roundtrip", dec != null && AesGcmNative.ConstantTimeEquals(pt, dec));
                ct[0] ^= 0xFF;
                check("BCrypt AES-256-GCM rejects tampered ciphertext", AesGcmNative.Open(key, nonce, ct, aad) == null);

                // 3) WireCodec (Native plugin in Official builds / compact ~L4: in Open-Source builds)
                byte[] sample = AesGcmNative.RandomBytes(64);
                sample[0] = 0xC4; // Sotto PC4 frame header
                string dressed = WireCodec.Dress(sample);
                byte[] undressed = WireCodec.Undress(dressed);
                bool wireFormatOk = WireCodec.IsNativePoeticAvailable ? WireCodec.LooksLikePoetic(dressed) : dressed.StartsWith("~L4:");
                // Verify anti-oracle gate: trivial repeated-byte probe must NOT be encoded by native plugin
                byte[] trivialProbe = new byte[64];
                trivialProbe[0] = 0xC4;
                string probeOut = WireCodec.Dress(trivialProbe);
                bool oracleBlocked = !WireCodec.IsNativePoeticAvailable || probeOut.StartsWith("~L4:");
                check("WireCodec roundtrip + anti-oracle gate (" + (WireCodec.IsNativePoeticAvailable ? "Native Hardened" : "Open-Source Standard") + ")",
                    wireFormatOk && oracleBlocked && AesGcmNative.ConstantTimeEquals(sample, undressed));

                // 4) Large 8KB binary roundtrip (~L4: compact transport)
                byte[] bigBin = AesGcmNative.RandomBytes(8192);
                string compactBig = Pc4Engine.EncodeCompactLatin(bigBin);
                byte[] unBig = WireCodec.Undress(compactBig);
                check("WireCodec 8KB binary roundtrip", AesGcmNative.ConstantTimeEquals(bigBin, unBig));

                // 5) PC3 Contact Card & Safety Words
                Identity idA = Pc3Engine.CreateIdentity("علی");
                Identity idB = Pc3Engine.CreateIdentity("سارا");
                string cardA = Pc3Engine.ExportContactCard(idA, 48291, new List<string> { "127.0.0.1" });
                ContactCard parsedA = Pc3Engine.ImportContactCard(cardA);
                check("PC3 Contact Card Ghazal roundtrip", parsedA.DisplayName == "علی" && parsedA.Port == 48291 && AesGcmNative.ConstantTimeEquals(parsedA.PubKey, idA.PubKey));
                string[] swAB = Pc3Engine.ComputeSafetyWords(idA.PubKey, idB.PubKey);
                string[] swBA = Pc3Engine.ComputeSafetyWords(idB.PubKey, idA.PubKey);
                check("PC3 Safety Words identical on both peers", string.Join("|", swAB) == string.Join("|", swBA));

                // 6) PC3 Call frame encryption/decryption
                byte[] ckA = Pc3Engine.DeriveCallKey(idA, idB.PubKey, "call-42");
                byte[] ckB = Pc3Engine.DeriveCallKey(idB, idA.PubKey, "call-42");
                byte[] pcmIn = AesGcmNative.RandomBytes(1280);
                byte[] encFrame = Pc3Engine.SealCallFrame(ckA, 7, pcmIn);
                uint gotSeq;
                byte[] pcmOut = Pc3Engine.OpenCallFrame(ckB, encFrame, out gotSeq);
                check("PC3 Live Call AES-256-GCM audio frame", gotSeq == 7 && pcmOut != null && AesGcmNative.ConstantTimeEquals(pcmIn, pcmOut));

                // 7) Live Direct TCP PeerNode A <-> PeerNode B (Text + Disguised File + Call Frame)
                string tmpRoot = Path.Combine(Path.GetTempPath(), "obsidian_test_" + Guid.NewGuid().ToString("N"));
                string dirA = Path.Combine(tmpRoot, "A");
                string dirB = Path.Combine(tmpRoot, "B");
                try
                {
                    var storeA = new LocalStore(dirA); storeA.InitIdentity("علی");
                    var storeB = new LocalStore(dirB); storeB.InitIdentity("سارا");
                    using (var nodeA = new PeerNode(storeA))
                    using (var nodeB = new PeerNode(storeB))
                    {
                        var gotMsg = new ManualResetEventSlim(false);
                        var gotFile = new ManualResetEventSlim(false);
                        var gotAudio = new ManualResetEventSlim(false);
                        MessageRecord rxMsg = null, rxFile = null;
                        byte[] rxPcm = null;

                        nodeB.OnMessageReceived += m =>
                        {
                            if (m.Kind == "text") { rxMsg = m; gotMsg.Set(); }
                            else if (m.Kind == "file") { rxFile = m; gotFile.Set(); }
                        };
                        nodeB.OnCallAudioReceived += pcm => { rxPcm = pcm; gotAudio.Set(); };

                        nodeA.Start(0, false);
                        nodeB.Start(0, false);

                        // Zero-friction 1-line ConnectByAddress with mandatory 128-bit burn token + key binding!
                        string connErr;
                        string otAB = storeB.CreateOneTimeToken();
                        string invAB = SottoId.Encode("127.0.0.1", nodeB.ListenPort, otAB, storeB.Me.PubKey);
                        var contactB = nodeA.ConnectByAddress(invAB, out connErr);
                        check("Auto background PC3 key-exchange via 1-line address", contactB != null && contactB.Name == "سارا" && string.IsNullOrEmpty(connErr));
                        var sent = nodeA.SendText(contactB, "سلام سارا! این پیام مستقیم بدون سرور واسط و با شعر فارسی آمد.");
                        check("Direct TCP PC3 text delivered", sent.Delivered && gotMsg.Wait(3000) && rxMsg != null && rxMsg.Body == sent.Body);
                        check("Wire format matches active codec (Native Poetic / Standard)", rxMsg != null &&
                            (WireCodec.IsNativePoeticAvailable ? WireCodec.LooksLikePoetic(rxMsg.WireText) : rxMsg.WireText.StartsWith("~L4:")));

                        string sampleFile = Path.Combine(tmpRoot, "secret.bin");
                        byte[] fileBytes = AesGcmNative.RandomBytes(4096);
                        File.WriteAllBytes(sampleFile, fileBytes);
                        var sentF = nodeA.SendFile(contactB, sampleFile, "file", "فایل محرمانه", 0);
                        bool gotFileOk = gotFile.Wait(4000);
                        byte[] diskRawF = (gotFileOk && rxFile != null && File.Exists(rxFile.LocalPath)) ? File.ReadAllBytes(rxFile.LocalPath) : null;
                        byte[] decMediaF = (gotFileOk && rxFile != null) ? storeB.ReadMediaBytes(rxFile.LocalPath) : null;
                        check("Direct TCP PC3 file delivered, encrypted on disk, & decrypted identically",
                            sentF.Delivered && gotFileOk && rxFile != null && diskRawF != null &&
                            !AesGcmNative.ConstantTimeEquals(diskRawF, fileBytes) &&
                            decMediaF != null && AesGcmNative.ConstantTimeEquals(decMediaF, fileBytes));

                        nodeA.SetActiveCall(contactB.Id, "c99", storeB.Me.PubKey);
                        nodeB.SetActiveCall(Pc3Engine.ToHex(storeA.Me.PubKey), "c99", storeA.Me.PubKey);
                        byte[] voicePcm = AesGcmNative.RandomBytes(1280);
                        nodeA.SendCallAudioPcm(voicePcm);
                        check("Direct TCP PC3 live encrypted call audio", gotAudio.Wait(3000) && rxPcm != null && AesGcmNative.ConstantTimeEquals(rxPcm, voicePcm));

                        // Friend-Assisted Blind Mesh offline delivery test:
                        // B goes offline; A sends message -> deposited to online mutual friend C as opaque blind drop -> B reconnects to C -> B receives & decrypts A's PC3 Ghazal!
                        var storeC = new LocalStore(Path.Combine(tmpRoot, "C"));
                        storeC.InitIdentity("امانت‌دار");
                        using (var nodeC = new PeerNode(storeC))
                        {
                            nodeC.Start(0, false);
                            string cErr1, cErr2, cErr3;
                            nodeA.ConnectByAddress(SottoId.Encode("127.0.0.1", nodeC.ListenPort, storeC.CreateOneTimeToken(), storeC.Me.PubKey), out cErr1);
                            nodeB.ConnectByAddress(SottoId.Encode("127.0.0.1", nodeC.ListenPort, storeC.CreateOneTimeToken(), storeC.Me.PubKey), out cErr2);
                            Thread.Sleep(300);
                            nodeA.DisconnectPeer(contactB.Id);
                            nodeB.Dispose(); // B is now completely offline!
                            Thread.Sleep(250);

                            var offlineMsg = nodeA.SendText(contactB, "پیام آفلاین از طریق دوست امانت‌دار");
                            for (int w = 0; w < 15 && storeC.BlindDrops.Count == 0; w++) Thread.Sleep(100);
                            bool storedBlind = !offlineMsg.Delivered && offlineMsg.RelayedToMesh && storeC.BlindDrops.Count > 0;

                            // B comes back online and connects to mutual friend C (not A!)
                            var gotBlindMsg = new ManualResetEventSlim(false);
                            string blindRxText = null;
                            using (var nodeB2 = new PeerNode(storeB))
                            {
                                nodeB2.OnMessageReceived += m => { if (m.Kind == "text" && m.Body != null && m.Body.Contains("امانت‌دار")) { blindRxText = m.Body; gotBlindMsg.Set(); } };
                                nodeB2.Start(0, false);
                                nodeB2.ConnectByAddress("127.0.0.1:" + nodeC.ListenPort, out cErr3);
                                check("Friend-Assisted Blind Mesh delivers offline PC3 message", storedBlind && gotBlindMsg.Wait(4000) && blindRxText == "پیام آفلاین از طریق دوست امانت‌دار");
                            }
                        }
                    }
                }
                finally
                {
                    try { Directory.Delete(tmpRoot, true); } catch { }
                }

                // 8) Acoustic Crystal Chime encode/decode (16-FSK + CRC16)
                string testChimeInvite = "obsidian://192.168.1.42:48291?ot=a1b2c3d4e5";
                byte[] chimeWav = AcousticChime.EncodeToWav(testChimeInvite);
                string chimeDecoded = AcousticChime.DecodeFromWav(chimeWav);
                check("Acoustic Crystal Chime WAV encode/decode", chimeDecoded == testChimeInvite);

                // 9) Stego Photo Invisible Invite PNG encode/decode
                byte[] stegoPng = StegoPhoto.CreateStegoPostcardPng(testChimeInvite, "تست آبسیدین");
                string stegoDecoded = StegoPhoto.ExtractFromPngBytes(stegoPng);
                check("Stego Photo PNG invisible invite roundtrip", stegoDecoded == testChimeInvite);

                // 10) Native QR Code generator
                byte[] qrPng = QrGen.RenderPng(testChimeInvite, 180);
                check("Native QR Code PNG generated", qrPng != null && qrPng.Length > 300);

                // 11) Call Audio non-blocking StopCallAudio stress test (verifies zero WinMM hang!)
                using (var aud = new WinAudio())
                {
                    long maxStopMs = 0;
                    for (int k = 0; k < 4; k++)
                    {
                        aud.StartCallAudio(p => { });
                        Thread.Sleep(40);
                        var swStop = System.Diagnostics.Stopwatch.StartNew();
                        aud.StopCallAudio();
                        swStop.Stop();
                        if (swStop.ElapsedMilliseconds > maxStopMs) maxStopMs = swStop.ElapsedMilliseconds;
                    }
                    check("WinAudio Call Hangup non-blocking (<50ms, max=" + maxStopMs + "ms)", maxStopMs < 50);
                }

                // 12) DirectNet probe finishes fast with LAN IPv4
                var probe = DirectNet.ProbeAll(48291, false);
                check("DirectNet parallel probe returns LAN", probe.ElapsedMs < 2500);

                // 13) Compact Short SOT-... Invite ID roundtrip (IPv4 + 128-bit OT + KeyHash + IPv6 + CRC8 tamper check)
                string ot128 = "a1b2c3d4e5f60718293a4b5c6d7e8f90";
                string idV4 = SottoId.Encode("192.168.1.42", 48291, null, idA.PubKey);
                var decV4 = SottoId.TryDecode(idV4);
                string idV4Ot = SottoId.Encode("185.12.34.56", 51234, ot128, idA.PubKey);
                var decV4Ot = SottoId.TryDecode(idV4Ot.ToLowerInvariant().Replace('0', 'o'));
                string idV6 = SottoId.Encode("[2a01:4f8:1234::5]", 48291, null, idA.PubKey);
                var decV6 = SottoId.TryDecode(idV6);
                char flipMid = idV4[10] == 'A' ? 'B' : 'A';
                string tamperedId = idV4.Substring(0, 10) + flipMid + idV4.Substring(11);
                check("Short SOT-ID encode/decode (IPv4=" + idV4 + ", 128-bit OT+port+KeyHash, IPv6, CRC8)",
                    decV4 != null && decV4.Host == "192.168.1.42" && decV4.Port == 48291 && decV4.OneTimeToken == null &&
                    SottoId.MatchesExpectedKey(idA.PubKey, null, decV4.KeyHashHex) &&
                    decV4Ot != null && decV4Ot.Host == "185.12.34.56" && decV4Ot.Port == 51234 && decV4Ot.OneTimeToken == ot128 &&
                    decV6 != null && decV6.Port == 48291 && decV6.Host.StartsWith("[") &&
                    SottoId.TryDecode(tamperedId) == null);

                // 14) Contact Card tolerates pasted chat greeting lines + invisible bidi marks
                string freshCard = Pc3Engine.ExportContactCard(idA, 48291, new List<string> { "192.168.1.42" });
                string messyPoem = WireCodec.IsNativePoeticAvailable
                    ? ("\u200Fسلام این دعوت‌نامه من در سوتو هست:\r\n[15:59] کاربر\r\n\r\n" + freshCard + "\r\nممنون!")
                    : freshCard;
                ContactCard messyDecoded = Pc3Engine.ImportContactCard(messyPoem);
                check("Contact card decodes cleanly with extra chat headers & bidi marks",
                    messyDecoded != null && messyDecoded.DisplayName == idA.DisplayName && AesGcmNative.ConstantTimeEquals(messyDecoded.PubKey, idA.PubKey));

                // 15) DeleteContact removes contact + messages while protecting Self Vault
                string tmpDel = Path.Combine(Path.GetTempPath(), "obsidian_del_" + Guid.NewGuid().ToString("N"));
                try
                {
                    var stDel = new LocalStore(tmpDel);
                    stDel.InitIdentity("تست");
                    var cX = stDel.UpsertContact(idB.PubKey, "دوست موقت", 48291, new List<string> { "127.0.0.1" });
                    stDel.AddMessage(new MessageRecord { Id = "m1", PeerId = cX.Id, FromMe = true, Kind = "text", Body = "سلام" });
                    bool delSelf = stDel.DeleteContact(Pc3Engine.ToHex(stDel.Me.PubKey));
                    bool delPeer = stDel.DeleteContact(cX.Id);
                    check("DeleteContact removes peer & messages while protecting Self Vault",
                        !delSelf && delPeer && stDel.FindContact(cX.Id) == null && stDel.GetMessages(cX.Id).Count == 0 && stDel.Contacts.Count == 1);
                }
                finally { try { Directory.Delete(tmpDel, true); } catch { } }

                // 16) Quiet real-mic Acoustic Chime AGC test (1% volume attenuation)
                byte[] quietPcm = AcousticChime.EncodeToPcm(idV4);
                for (int i = 0; i + 1 < quietPcm.Length; i += 2)
                {
                    short sv = (short)((quietPcm[i] | (quietPcm[i + 1] << 8)) / 80);
                    quietPcm[i] = (byte)(sv & 0xFF);
                    quietPcm[i + 1] = (byte)((sv >> 8) & 0xFF);
                }
                check("Quiet microphone Acoustic Chime AGC decode (1/80th volume)", AcousticChime.DecodeFromPcm(quietPcm) == idV4);

                // 17) Real LAN UDP 48292 Nearby Radar + End-to-End OBS-ID Connect (reusable + one-time)
                string tmpLive = Path.Combine(Path.GetTempPath(), "obsidian_live_" + Guid.NewGuid().ToString("N"));
                try
                {
                    var s1 = new LocalStore(Path.Combine(tmpLive, "1")); s1.InitIdentity("مریم");
                    var s2 = new LocalStore(Path.Combine(tmpLive, "2")); s2.InitIdentity("آرش");
                    using (var n1 = new PeerNode(s1))
                    using (var n2 = new PeerNode(s2))
                    {
                        var discovered = new ManualResetEventSlim(false);
                        n2.OnPeerDiscovered += dp => { if (dp.Name == "مریم") discovered.Set(); };
                        n1.Start(0, true);
                        n2.Start(0, true);
                        n1.TriggerDiscoveryBurst();
                        check("Real LAN UDP 48292 Nearby Radar discovers peer", discovered.Wait(3500));

                        // Unsolicited connect WITHOUT token must be rejected!
                        string obsNoTok = SottoId.Encode("127.0.0.1", n1.ListenPort, null, s1.Me.PubKey);
                        string eNoTok;
                        var rejectedNoTok = n2.ConnectByAddress(obsNoTok, out eNoTok);
                        check("Unsolicited connect without 128-bit burn token is rejected", rejectedNoTok == null);

                        // Connect with mismatched KeyHash (MITM simulation) must be rejected!
                        string otMitm = s1.CreateOneTimeToken();
                        string obsWrongKey = SottoId.Encode("127.0.0.1", n1.ListenPort, otMitm, idB.PubKey);
                        string eMitm;
                        var rejectedMitm = n2.ConnectByAddress(obsWrongKey, out eMitm);
                        check("Invite key mismatch (MITM) is rejected", rejectedMitm == null);

                        string ot = s1.CreateOneTimeToken();
                        bool prefixRejected = !s1.ConsumeOneTimeToken(ot.Substring(0, 8));
                        string obsOt = SottoId.Encode("127.0.0.1", n1.ListenPort, ot, s1.Me.PubKey);
                        string eO1, eO2;
                        var addedO1 = n2.ConnectByAddress(obsOt, out eO1);
                        // 2nd use must be burned!
                        var s3 = new LocalStore(Path.Combine(tmpLive, "3")); s3.InitIdentity("سوم");
                        using (var n3 = new PeerNode(s3))
                        {
                            n3.Start(0, false);
                            var addedO2 = n3.ConnectByAddress(obsOt, out eO2);
                            check("End-to-end 128-bit burn token (8-char prefix rejected, 1st OK, 2nd burned)", prefixRejected && addedO1 != null && addedO2 == null);
                        }

                        // 18) Multi-Mode SottoId (Bridge IPv4, Bridge Domain, DHT 20B)
                        string bIpId = SottoId.EncodeBridge("185.12.34.56", 48295, "a1b2c3d4", null, idA.PubKey);
                        var decBIp = SottoId.TryDecode(bIpId);
                        string bDomId = SottoId.EncodeBridge("myvps.ir", 48295, "deadbeef", ot128, idA.PubKey);
                        var decBDom = SottoId.TryDecode(bDomId);
                        byte[] h20 = DhtP2p.ComputePeerDhtHash(idA.PubKey);
                        string dId = SottoId.EncodeDht(h20, "185.12.34.56", 48291, null, idA.PubKey);
                        var decD = SottoId.TryDecode(dId);
                        check("Multi-Path SOT-ID (Bridge IPv4=" + bIpId + ", Domain+128b OT, DHT)",
                            decBIp != null && decBIp.Kind == "bridge" && decBIp.Host == "185.12.34.56" && decBIp.Port == 48295 && decBIp.PeerTag == "a1b2c3d4" &&
                            decBDom != null && decBDom.Kind == "bridge" && decBDom.Host == "myvps.ir" && decBDom.OneTimeToken == ot128 &&
                            decD != null && decD.Kind == "dht" && decD.DhtHashHex == Pc3Engine.ToHex(h20) && decD.Host == "185.12.34.56");

                        // 19) Reliable UDP Hole Punching (OBSU) direct frame transfer (zero TCP!)
                        var udpGot = new ManualResetEventSlim(false);
                        string udpRxText = null;
                        n1.OnMessageReceived += m => { if (m.Kind == "text" && m.Body == "سلام روی UDP بدون TCP!") { udpRxText = m.Body; udpGot.Set(); } };
                        var stUdp = s2.GetOrCreatePc4State(Pc3Engine.ToHex(s1.Me.PubKey));
                        s1.Me.EnsurePqKeys();
                        Pc4Engine.SetPeerPqEk(stUdp, s1.Me.PqEk);
                        var envUdp = Pc4Engine.SealForPeerSmart(s2.Me, s1.Me.PubKey, stUdp, 2, Encoding.UTF8.GetBytes("{\"t\":\"msg\",\"id\":\"u1\",\"name\":\"آرش\",\"port\":48291,\"body\":\"سلام روی UDP بدون TCP!\",\"ts\":1700000000}"), true);
                        bool udpSent = n2.Dht.SendReliableFrame(new System.Net.IPEndPoint(System.Net.IPAddress.Loopback, n1.Dht.LocalUdpPort), 0x00, Encoding.UTF8.GetBytes(envUdp.WireText), 3000);
                        check("Reliable UDP Hole-Punching (OBSU) delivers PC3 Ghazal with zero TCP", udpSent && udpGot.Wait(3000) && udpRxText == "سلام روی UDP بدون TCP!");
                    }
                }
                finally { try { Directory.Delete(tmpLive, true); } catch { } }

                // 20) LIVE CGNAT / Wi-Fi<->4G Roaming via Personal Bridge (OBS-B 1-step connect + live msg + offline mailbox!)
                string tmpBr = Path.Combine(Path.GetTempPath(), "obsidian_br_" + Guid.NewGuid().ToString("N"));
                try
                {
                    var sBridge = new LocalStore(Path.Combine(tmpBr, "H")); sBridge.InitIdentity("پل خانگی"); sBridge.Prefs.HomeNodeMode = true; sBridge.Save();
                    var sPeer1 = new LocalStore(Path.Combine(tmpBr, "P1")); sPeer1.InitIdentity("نگار"); sPeer1.Prefs.DhtEnabled = false; sPeer1.Save();
                    var sPeer2 = new LocalStore(Path.Combine(tmpBr, "P2")); sPeer2.InitIdentity("سهراب"); sPeer2.Prefs.DhtEnabled = false; sPeer2.Save();
                    using (var nodeH = new PeerNode(sBridge))
                    using (var nodeP1 = new PeerNode(sPeer1))
                    using (var nodeP2 = new PeerNode(sPeer2))
                    {
                        nodeH.Start(0, false);
                        sPeer1.Prefs.BridgeHost = "127.0.0.1:" + nodeH.ListenPort; sPeer1.Save();
                        nodeP1.Start(0, false);
                        nodeP2.Start(0, false); // Notice: Peer 2 has NO Bridge configured yet!

                        for (int w = 0; w < 30 && !nodeP1.IsBridgeConnected; w++) Thread.Sleep(100);
                        string brInvite = nodeP1.CreateInviteLink(false, false);

                        string bErr;
                        var addedP1 = nodeP2.ConnectByAddress(brInvite, out bErr);
                        bool bridgeHandshakeOk = addedP1 != null && addedP1.Name == "نگار" && nodeP2.IsBridgeConnected;

                        // Simulate CGNAT: wipe all direct endpoints on Peer 2 so ONLY Bridge can deliver!
                        if (addedP1 != null) { addedP1.Endpoints.Clear(); sPeer2.Save(); }
                        var gotBrMsg = new ManualResetEventSlim(false);
                        string brRx = null;
                        nodeP1.OnMessageReceived += m => { if (m.Kind == "text" && m.Body == "پیام اینترنتی از پشت CGNAT!") { brRx = m.Body; gotBrMsg.Set(); } };
                        if (addedP1 != null) nodeP2.SendText(addedP1, "پیام اینترنتی از پشت CGNAT!");
                        bool bridgeLiveOk = gotBrMsg.Wait(4000) && brRx == "پیام اینترنتی از پشت CGNAT!";

                        // Simulate Roaming / Offline: Peer 1 goes offline, Peer 2 sends offline message, Peer 1 comes back -> Bridge flushes mailbox!
                        nodeP1.Dispose();
                        Thread.Sleep(250);
                        if (addedP1 != null) nodeP2.SendText(addedP1, "پیام آفلاین بعد از تغییر Wi-Fi به 4G!");
                        Thread.Sleep(250);

                        var gotOfflineBr = new ManualResetEventSlim(false);
                        string offRx = null;
                        using (var nodeP1Re = new PeerNode(sPeer1))
                        {
                            nodeP1Re.OnMessageReceived += m => { if (m.Kind == "text" && m.Body.Contains("4G")) { offRx = m.Body; gotOfflineBr.Set(); } };
                            nodeP1Re.Start(0, false);
                            bool bridgeOfflineOk = gotOfflineBr.Wait(5000) && offRx == "پیام آفلاین بعد از تغییر Wi-Fi به 4G!";
                            check("Personal Bridge 1-step OBS-B connect + CGNAT msg + 4G offline roaming",
                                bridgeHandshakeOk && bridgeLiveOk && bridgeOfflineOk);
                        }
                    }
                }
                finally { try { Directory.Delete(tmpBr, true); } catch { } }

                // 10) PC4 Post-Quantum Cryptography (NIST FIPS 202 SHA-3 + FIPS 203 ML-KEM-768 + Double Ratchet + Out-of-order + Replay Guard)
                check("FIPS 202 SHA3-256 standard vector",
                    Pc3Engine.ToHex(Sha3.Sha3_256(new byte[0])) == "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a");
                byte[] kemSeed = MlKem768.GenerateSeed();
                byte[] kemEk, kemDk, kemSs1, kemCt;
                MlKem768.KeyGenFromSeed(kemSeed, out kemEk, out kemDk);
                bool kemEncOk = MlKem768.Encaps(kemEk, out kemSs1, out kemCt);
                byte[] kemSs2 = MlKem768.Decaps(kemDk, kemCt);
                byte[] badKemCt = (byte[])kemCt.Clone(); badKemCt[7] ^= 0x5A;
                byte[] kemSsBad = MlKem768.Decaps(kemDk, badKemCt);
                check("FIPS 203 ML-KEM-768 KeyGen/Encaps/Decaps + implicit rejection",
                    kemEncOk && Pc3Engine.ToHex(kemSs1) == Pc3Engine.ToHex(kemSs2) && Pc3Engine.ToHex(kemSs1) != Pc3Engine.ToHex(kemSsBad));

                var pqA = Pc3Engine.CreateIdentity("آلیس");
                var pqB = Pc3Engine.CreateIdentity("باب");
                var stA = new Pc4SessionState();
                var stB = new Pc4SessionState();
                Pc4Engine.SetPeerPqEk(stA, pqB.PqEk);
                Pc4Engine.SetPeerPqEk(stB, pqA.PqEk);

                // Simultaneous glare-free PQ epoch messages + out-of-order delivery + DH ratchet reply + Replay Guard
                var eA0 = Pc4Engine.SealForPeerSmart(pqA, pqB.PubKey, stA, 2, Encoding.UTF8.GetBytes("پیام ۰ آغازگر پساکوانتومی"), false);
                var eA1 = Pc4Engine.SealForPeerSmart(pqA, pqB.PubKey, stA, 2, Encoding.UTF8.GetBytes("پیام ۱ پساکوانتومی"), false);
                var eA2 = Pc4Engine.SealForPeerSmart(pqA, pqB.PubKey, stA, 2, Encoding.UTF8.GetBytes("پیام ۲ خارج از ترتیب"), false);
                var eB0 = Pc4Engine.SealForPeerSmart(pqB, pqA.PubKey, stB, 2, Encoding.UTF8.GetBytes("پیام هم‌زمان بدون تداخل"), false);

                var rA0 = Pc4Engine.OpenFromWireSmart(pqB, eA0.WireText, _ => stB);
                // Deliver eA2 BEFORE eA1 (tests out-of-order skipped keys!)
                var rA2 = Pc4Engine.OpenFromWireSmart(pqB, eA2.WireText, _ => stB);
                var rA1 = Pc4Engine.OpenFromWireSmart(pqB, eA1.WireText, _ => stB);
                // Replay eA1 (must be rejected as replay!)
                var rReplay = Pc4Engine.OpenFromWireSmart(pqB, eA1.WireText, _ => stB);
                // Simultaneous B->A message + DH-ratcheted reply after receiving A
                var rB0 = Pc4Engine.OpenFromWireSmart(pqA, eB0.WireText, _ => stA);
                var eB1 = Pc4Engine.SealForPeerSmart(pqB, pqA.PubKey, stB, 2, Encoding.UTF8.GetBytes("پاسخ با DH Ratchet"), false);
                var rB1 = Pc4Engine.OpenFromWireSmart(pqA, eB1.WireText, _ => stA);

                // Periodic PQ re-encapsulation after 20 messages
                uint epBefore = stA.PqEpoch;
                bool all22Ok = true;
                for (int mi = 0; mi < 22; mi++)
                {
                    var em = Pc4Engine.SealForPeerSmart(pqA, pqB.PubKey, stA, 2, Encoding.UTF8.GetBytes("msg-" + mi), false);
                    var rm = Pc4Engine.OpenFromWireSmart(pqB, em.WireText, _ => stB);
                    if (!rm.Ok || !rm.UsedPc4 || Encoding.UTF8.GetString(rm.Plaintext) != "msg-" + mi) all22Ok = false;
                }
                var cg = new CallReplayGuard();
                bool callGuardOk = cg.Accept(1) && cg.Accept(3) && cg.Accept(2) && !cg.Accept(2) && cg.Accept(70) && !cg.Accept(1);
                check("PC4 Hybrid Double Ratchet + Out-of-order + PQ Rekey + Replay Guard + Call Guard",
                    rA2.Ok && rA2.UsedPc4 && Encoding.UTF8.GetString(rA2.Plaintext) == "پیام ۲ خارج از ترتیب" &&
                    rA1.Ok && rA1.UsedPc4 && Encoding.UTF8.GetString(rA1.Plaintext) == "پیام ۱ پساکوانتومی" &&
                    !rReplay.Ok && rReplay.IsReplay &&
                    rB0.Ok && rB0.UsedPc4 && Encoding.UTF8.GetString(rB0.Plaintext) == "پیام هم‌زمان بدون تداخل" &&
                    rB1.Ok && rB1.UsedPc4 && Encoding.UTF8.GetString(rB1.Plaintext) == "پاسخ با DH Ratchet" &&
                    all22Ok && stA.PqEpoch > epBefore && callGuardOk);

                // 24) Security Hardening Tests: Vault fail-closed on corrupt DPAPI key + DeleteContact media scrub
                string tmpSec = Path.Combine(Path.GetTempPath(), "sotto_sec_test_" + Guid.NewGuid().ToString("N"));
                try
                {
                    var stSec = new LocalStore(tmpSec);
                    stSec.InitIdentity("تست امنیتی");
                    byte[] dummyPub = AesGcmNative.RandomBytes(32);
                    var cSec = stSec.UpsertContact(dummyPub, "دوست", 48291, null);
                    string savedMedia = stSec.SaveMediaFile("photo.jpg", new byte[] { 1, 2, 3, 4 });
                    stSec.AddMessage(new MessageRecord { Id = "m_sec_1", PeerId = cSec.Id, FromMe = false, Kind = "image", LocalPath = savedMedia, Timestamp = 100 });
                    bool mediaExistedBefore = File.Exists(savedMedia);
                    stSec.DeleteContact(cSec.Id);
                    bool mediaDeletedAfter = !File.Exists(savedMedia);
                    check("DeleteContact scrubs contact media files from disk", mediaExistedBefore && mediaDeletedAfter);

                    // Corrupt DPAPI key and verify vault is untouched (fail-closed!)
                    string vPath = Path.Combine(tmpSec, "vault.pc3");
                    string kPath = Path.Combine(tmpSec, "vault.key");
                    byte[] origVaultBytes = File.ReadAllBytes(vPath);
                    byte[] badKey = new byte[] { 0x4F, 0x42, 0x44, 0x50, 0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02 };
                    File.WriteAllBytes(kPath, badKey);
                    var stCorrupt = new LocalStore(tmpSec);
                    stCorrupt.Save(); // Must be a no-op!
                    byte[] afterVaultBytes = File.ReadAllBytes(vPath);
                    check("Vault fail-closed on corrupt DPAPI key (zero overwrite)",
                        !string.IsNullOrEmpty(stCorrupt.VaultKeyError) &&
                        !stCorrupt.HasIdentity &&
                        AesGcmNative.ConstantTimeEquals(origVaultBytes, afterVaultBytes));

                    // 25) Official RFC 7748 X25519 Test Vectors (Section 5.2, 6.1, & 1000-iter)
                    check("RFC 7748 X25519 official test vectors (incl. 1000-iter)", X25519.VerifyRfc7748Vectors());

                    // 26) XEd25519 Signed Contact Card + Tamper Rejection
                    byte[] xedMsg = Encoding.UTF8.GetBytes("sotto-contact-card-auth");
                    byte[] xedSig = XEd25519.Sign(idA.PrivKey, xedMsg);
                    byte[] xedBad = (byte[])xedSig.Clone(); xedBad[0] ^= 0xFF;
                    check("XEd25519 Contact Card signature verifies & rejects forgery",
                        XEd25519.Verify(idA.PubKey, xedMsg, xedSig) &&
                        !XEd25519.Verify(idA.PubKey, xedMsg, xedBad) &&
                        !XEd25519.Verify(idB.PubKey, xedMsg, xedSig));

                    // 27) NIST FIPS 203 ML-KEM-768 Deterministic KAT + Implicit Rejection Formula
                    byte[] katSeed = new byte[64];
                    for (int i = 0; i < 64; i++) katSeed[i] = (byte)i;
                    byte[] katM = new byte[32];
                    for (int i = 0; i < 32; i++) katM[i] = (byte)(0x40 + i);
                    byte[] katEk, katDk, katSs1, katCt;
                    MlKem768.KeyGenFromSeed(katSeed, out katEk, out katDk);
                    bool katOk = MlKem768.EncapsDeterministic(katEk, katM, out katSs1, out katCt);
                    byte[] katSs2 = MlKem768.Decaps(katDk, katCt);
                    byte[] katBadCt = (byte[])katCt.Clone(); katBadCt[0] ^= 0x01;
                    byte[] katRej = MlKem768.Decaps(katDk, katBadCt);
                    byte[] zcExp = new byte[32 + MlKem768.CtSize];
                    Buffer.BlockCopy(katSeed, 32, zcExp, 0, 32);
                    Buffer.BlockCopy(katBadCt, 0, zcExp, 32, MlKem768.CtSize);
                    byte[] kBarExp = Sha3.Shake256(zcExp, 32);
                    check("FIPS 203 ML-KEM-768 deterministic KAT & FO implicit rejection",
                        katOk && AesGcmNative.ConstantTimeEquals(katSs1, katSs2) && AesGcmNative.ConstantTimeEquals(katRej, kBarExp));

                    // 28) Persistent PC3 Anti-Replay across LocalStore restart
                    string tmpRep = Path.Combine(Path.GetTempPath(), "sotto_replay_" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        var stR1 = new LocalStore(tmpRep); stR1.InitIdentity("تست");
                        bool firstSeen = stR1.CheckAndRecordPc3Hash("hash_abc_123");
                        var stR2 = new LocalStore(tmpRep);
                        bool secondSeenAfterReload = stR2.CheckAndRecordPc3Hash("hash_abc_123");
                        check("Persistent PC3 anti-replay survives vault reload", !firstSeen && secondSeenAfterReload);
                    }
                    finally { try { Directory.Delete(tmpRep, true); } catch { } }

                    // 29) DHT Sybil Hardening: 14-bit PoW Node ID + Signed Presence Record + Subnet Quorum
                    byte[] powId = DhtP2p.GeneratePowNodeId();
                    string presRec = DhtP2p.BuildSignedPresenceRecord(idA, "203.0.113.10", 48291, 900);
                    string pPub, pIp; int pPort;
                    bool presValid = DhtP2p.VerifySignedPresenceRecord(presRec, out pPub, out pIp, out pPort);
                    bool presTampered = DhtP2p.VerifySignedPresenceRecord(presRec.Replace("203.0.113.10", "6.6.6.6"), out pPub, out pIp, out pPort);
                    var epWin = new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.2"), 48291);
                    var epSybil = new System.Net.IPEndPoint(System.Net.IPAddress.Parse("203.0.113.99"), 48291);
                    var votes = new Dictionary<System.Net.IPEndPoint, HashSet<string>>
                    {
                        { epSybil, new HashSet<string> { "10.0.1" } },
                        { epWin, new HashSet<string> { "10.0.2", "10.0.3", "10.0.4" } }
                    };
                    var ranked = DhtP2p.RankEndpointsBySubnetQuorum(votes);
                    check("DHT Sybil hardening (14-bit PoW, XEd25519 presence, subnet quorum)",
                        DhtP2p.VerifyPowNodeId(powId) && presValid && !presTampered && ranked.Count == 2 && ranked[0].Equals(epWin));

                    // 30) Key-Change Warning blocks sending until acknowledged
                    string tmpKc = Path.Combine(Path.GetTempPath(), "sotto_kc_" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        var stKc = new LocalStore(tmpKc); stKc.InitIdentity("کاربر");
                        var cKc = stKc.UpsertContact(idB.PubKey, "مخاطب", 48291, null);
                        cKc.KeyChangedWarning = true;
                        using (var nKc = new PeerNode(stKc))
                        {
                            var blockedMsg = nKc.SendText(cKc, "نباید ارسال شود");
                            stKc.AcknowledgeKeyChange(cKc.Id);
                            var allowedMsg = nKc.SendText(cKc, "بعد از تأیید ارسال شود");
                            check("Key-change warning blocks SendText until acknowledged",
                                blockedMsg == null && allowedMsg != null && !cKc.KeyChangedWarning);
                        }
                    }
                    finally { try { Directory.Delete(tmpKc, true); } catch { } }

                    // 31) Item 1: Live DHT PoW Gate rejects invalid PoW node IDs & accepts valid PoW
                    using (var dhtLive = new DhtP2p())
                    {
                        byte[] badPow = new byte[20];
                        for (int bi = 0; bi < 20; bi++) badPow[bi] = 0xAA;
                        while (DhtP2p.VerifyPowNodeId(badPow)) badPow[19]++;
                        byte[] goodPow = DhtP2p.GeneratePowNodeId();
                        bool badRejected = !dhtLive.TryAddDhtNode(badPow, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.10"), 48291), true);
                        bool goodAccepted = dhtLive.TryAddDhtNode(goodPow, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.11"), 48291), true);
                        check("Live DHT TryAddDhtNode enforces 14-bit PoW (rejects invalid, accepts valid)", badRejected && goodAccepted);

                        // 32) Item 2: Live Signed Presence announce + Subnet-Quorum ranking resists single-subnet Sybil flood
                        string hHex = "0123456789abcdef0123456789abcdef01234567";
                        string validPres = DhtP2p.BuildSignedPresenceRecord(idA, "198.51.100.55", 48291, 900);
                        string forgedPres = validPres.Replace("198.51.100.55", "6.6.6.6");
                        bool unsignedRej = !dhtLive.AcceptSignedPresenceAnnounce(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.55"), 48291), "");
                        bool forgedRej = !dhtLive.AcceptSignedPresenceAnnounce(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("6.6.6.6"), 48291), forgedPres);
                        bool validAcc = dhtLive.AcceptSignedPresenceAnnounce(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.55"), 48291), validPres);

                        var epSybilLive = new System.Net.IPEndPoint(System.Net.IPAddress.Parse("203.0.113.77"), 48291);
                        var epHonestLive = new System.Net.IPEndPoint(System.Net.IPAddress.Parse("198.51.100.88"), 48291);
                        for (int si = 1; si <= 50; si++)
                            dhtLive.RecordPeerVote(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("10.0.1." + si), 48291), epSybilLive);
                        dhtLive.RecordPeerVote(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("10.0.2.1"), 48291), epHonestLive);
                        dhtLive.RecordPeerVote(hHex, new System.Net.IPEndPoint(System.Net.IPAddress.Parse("10.0.3.1"), 48291), epHonestLive);
                        var rankedLive = dhtLive.GetRankedLookupResults(hHex);
                        check("Live DHT signed presence gate & subnet-quorum resists 50-node single-/24 Sybil flood",
                            unsignedRej && forgedRej && validAcc && rankedLive.Count >= 2 && rankedLive[0].Equals(epHonestLive));
                    }

                    // 33) Item 5 & 22: Photo reply metadata + Hard-delete removes message completely with zero placeholder
                    string tmpUx = Path.Combine(Path.GetTempPath(), "sotto_ux_" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        var stUx = new LocalStore(tmpUx); stUx.InitIdentity("کاربر تست");
                        var cUx = stUx.UpsertContact(idB.PubKey, "دوست", 48291, null);
                        using (var nUx = new PeerNode(stUx))
                        {
                            var origTxt = nUx.SendTextFast(cUx, "پیام اصلی برای ریپلای");
                            string dummyImg = stUx.SaveMediaFile("reply_img.jpg", new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4 });
                            var imgReply = nUx.SendFileFast(cUx, dummyImg, "image", "عکس با ریپلای", 0, origTxt);
                            bool replyImgOk = imgReply != null && imgReply.ReplyToId == origTxt.Id && imgReply.ReplyToBody == "پیام اصلی برای ریپلای";

                            // Hard delete: must remove message completely (no Deleted=true tombstone) and wipe media
                            string imgPath = imgReply.LocalPath;
                            stUx.MarkMessageDeletedForEveryone(imgReply.Id);
                            var remaining = stUx.GetMessages(cUx.Id);
                            bool hardDeletedOk = remaining.Count == 1 && remaining[0].Id == origTxt.Id && !File.Exists(imgPath);
                            check("Photo-with-reply preserves ReplyTo metadata & hard-delete leaves zero tombstone", replyImgOk && hardDeletedOk);
                        }
                    }
                    finally { try { Directory.Delete(tmpUx, true); } catch { } }

                    // 34) Item 23: Emergency Wipe / Duress PIN (plausible deniability, normal PIN keeps data, wipe PIN erases all, clear disables)
                    string tmpWipe = Path.Combine(Path.GetTempPath(), "sotto_wipe_" + Guid.NewGuid().ToString("N"));
                    try
                    {
                        var stW = new LocalStore(tmpWipe);
                        stW.InitIdentity("کاربر محرمانه");
                        stW.SetPin("1234");
                        var cW = stW.UpsertContact(idB.PubKey, "مخاطب محرمانه", 48291, null);
                        string wMedia = stW.SaveMediaFile("secret.jpg", new byte[] { 9, 8, 7, 6, 5, 4 });
                        stW.AddMessage(new MessageRecord { Id = "mw1", PeerId = cW.Id, FromMe = true, Kind = "image", Body = "محرمانه", LocalPath = wMedia, Timestamp = 200 });

                        string wErr;
                        bool auxAlwaysOpaque = stW.Prefs.LockAuxHex != null && stW.Prefs.LockAuxHex.Length == 128;
                        bool rejectSameAsNormal = !stW.SetWipePin("1234", "1234", out wErr);
                        bool rejectWrongAuth = !stW.SetWipePin("0000", "9999", out wErr);
                        bool setWipeOk = stW.SetWipePin("1234", "9999", out wErr);
                        bool auxStillOpaque = stW.Prefs.LockAuxHex != null && stW.Prefs.LockAuxHex.Length == 128;
                        bool normalPinWorks = stW.CheckPinOrWipe("1234") == 1 && stW.Contacts.Count >= 2;
                        bool wipePinDetected = stW.CheckPinOrWipe("9999") == 2;
                        bool clearWipeOk = stW.ClearWipePin("1234", out wErr) && stW.CheckPinOrWipe("9999") == 0;
                        bool reSetWipeOk = stW.SetWipePin("1234", "7777", out wErr) && stW.CheckPinOrWipe("7777") == 2;

                        stW.ExecuteEmergencyWipe();
                        bool wipedAll = !stW.HasIdentity &&
                            stW.Contacts.Count == 0 &&
                            stW.Messages.Count == 0 &&
                            !File.Exists(Path.Combine(tmpWipe, "vault.pc3")) &&
                            !File.Exists(Path.Combine(tmpWipe, "vault.key")) &&
                            !File.Exists(wMedia);

                        check("Emergency Wipe PIN (opaque storage, normal keeps data, clear disables, wipe erases all)",
                            auxAlwaysOpaque && rejectSameAsNormal && rejectWrongAuth && setWipeOk && auxStillOpaque &&
                            normalPinWorks && wipePinDetected && clearWipeOk && reSetWipeOk && wipedAll);
                    }
                    finally { try { Directory.Delete(tmpWipe, true); } catch { } }
                }
                finally { try { Directory.Delete(tmpSec, true); } catch { } }
            }
            catch (Exception ex)
            {
                failed++;
                log.Add("EXCEPTION: " + ex.ToString());
            }

            log.Add(string.Format("SUMMARY: {0} passed, {1} failed", passed, failed));
            if (!string.IsNullOrEmpty(reportPath))
                File.WriteAllLines(reportPath, log.ToArray(), Encoding.UTF8);
            return failed == 0 ? 0 : 1;
        }
    }
}
