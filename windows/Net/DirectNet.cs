using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace Sotto.Net
{
    public sealed class NetProbeResult
    {
        public List<string> LanIPv4 = new List<string>();
        public List<string> TunnelIPv4 = new List<string>();
        public List<string> GlobalIPv6 = new List<string>();
        public bool UpnpOk;
        public string UpnpExternalIp = "";
        public bool CgnatDetected;
        public string UpnpNote = "در حال بررسی...";
        public int ListenPort;
        public long ElapsedMs;

        public List<string> AllDirectEndpoints()
        {
            var list = new List<string>();
            for (int i = 0; i < LanIPv4.Count; i++) list.Add(LanIPv4[i]);
            for (int i = 0; i < TunnelIPv4.Count; i++) if (!list.Contains(TunnelIPv4[i])) list.Add(TunnelIPv4[i]);
            for (int i = 0; i < GlobalIPv6.Count; i++) list.Add("[" + GlobalIPv6[i] + "]");
            if (UpnpOk && !string.IsNullOrEmpty(UpnpExternalIp) && !list.Contains(UpnpExternalIp))
                list.Add(UpnpExternalIp);
            return list;
        }
    }

    /// <summary>
    /// All 4 zero-intermediary direct connectivity methods running in parallel:
    /// 1) LAN IPv4 + automatic UDP LAN discovery
    /// 2) Global IPv6 dual-stack direct reachability
    /// 3) Automatic UPnP IGD + NAT-PMP router port mapping (with CGNAT detection)
    /// 4) Direct Peer-to-Peer multi-path connection via Persian PC3 Invite Card (zero STUN/TURN)
    /// </summary>
    public static class DirectNet
    {
        private static string _mappedControlUrl;
        private static string _mappedServiceType;
        private static int _mappedPort;

        public static bool IsPrivateOrCgnatIPv4(string ipStr)
        {
            IPAddress ip;
            if (!IPAddress.TryParse(ipStr, out ip) || ip.AddressFamily != AddressFamily.InterNetwork) return true;
            byte[] b = ip.GetAddressBytes();
            if (b[0] == 10 || b[0] == 127) return true;
            if (b[0] == 172 && b[1] >= 16 && b[1] <= 31) return true;
            if (b[0] == 192 && b[1] == 168) return true;
            if (b[0] == 100 && b[1] >= 64 && b[1] <= 127) return true; // RFC 6598 CGNAT
            if (b[0] == 169 && b[1] == 254) return true;
            return false;
        }

        /// <summary>Returns (localIp, subnetBroadcastIp) pairs for every active physical IPv4 interface.</summary>
        public static List<KeyValuePair<IPAddress, IPAddress>> GetBroadcastTargets()
        {
            var res = new List<KeyValuePair<IPAddress, IPAddress>>();
            try
            {
                NetworkInterface[] nics = NetworkInterface.GetAllNetworkInterfaces();
                for (int i = 0; i < nics.Length; i++)
                {
                    var nic = nics[i];
                    if (nic.OperationalStatus != OperationalStatus.Up || IsVirtualAdapter(nic)) continue;
                    foreach (UnicastIPAddressInformation ua in nic.GetIPProperties().UnicastAddresses)
                    {
                        if (ua.Address.AddressFamily != AddressFamily.InterNetwork || IPAddress.IsLoopback(ua.Address)) continue;
                        byte[] ipB = ua.Address.GetAddressBytes();
                        if (ipB[0] == 169 && ipB[1] == 254) continue;
                        IPAddress bcast = IPAddress.Broadcast;
                        if (ua.IPv4Mask != null)
                        {
                            byte[] maskB = ua.IPv4Mask.GetAddressBytes();
                            if (maskB.Length == 4)
                            {
                                byte[] bc = new byte[4];
                                for (int k = 0; k < 4; k++) bc[k] = (byte)(ipB[k] | (~maskB[k] & 0xFF));
                                bcast = new IPAddress(bc);
                            }
                        }
                        res.Add(new KeyValuePair<IPAddress, IPAddress>(ua.Address, bcast));
                    }
                }
            }
            catch { }
            return res;
        }

        private static bool IsVirtualAdapter(NetworkInterface nic)
        {
            if (nic == null) return true;
            if (nic.NetworkInterfaceType == NetworkInterfaceType.Loopback ||
                nic.NetworkInterfaceType == NetworkInterfaceType.Tunnel) return true;
            string n = ((nic.Name ?? "") + " " + (nic.Description ?? "")).ToLowerInvariant();
            string[] bad = new string[] { "teredo", "isatap", "6to4", "vmware", "virtualbox", "vethernet", "hyper-v", "wsl", "docker", "tailscale", "zerotier", "wintun", "wireguard", "openvpn", "tap-windows", "npcap", "bluetooth" };
            for (int i = 0; i < bad.Length; i++) if (n.Contains(bad[i])) return true;
            return false;
        }

        public static bool IsGlobalIPv6(IPAddress ip)
        {
            if (ip == null || ip.AddressFamily != AddressFamily.InterNetworkV6) return false;
            if (ip.IsIPv6LinkLocal || ip.IsIPv6Multicast || ip.IsIPv6SiteLocal || ip.IsIPv6Teredo || IPAddress.IsLoopback(ip)) return false;
            byte[] b = ip.GetAddressBytes();
            if ((b[0] & 0xE0) != 0x20) return false; // Must be 2000::/3 Global Unicast
            // Exclude Teredo (2001:0000::/32), ORCHID (2001:0020::/28), Docs (2001:0db8::/32), 6to4 (2002::/16)
            if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) return false;
            if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && (b[3] & 0xF0) == 0x20) return false;
            if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) return false;
            if (b[0] == 0x20 && b[1] == 0x02) return false;
            return true;
        }

        /// <summary>Zero-packet OS routing table check for real active IPv4 / IPv6 default route.</summary>
        private static string DetectKernelRoutedIp(AddressFamily family, string targetIp)
        {
            try
            {
                using (var s = new Socket(family, SocketType.Dgram, ProtocolType.Udp))
                {
                    s.Connect(IPAddress.Parse(targetIp), 53);
                    var ep = s.LocalEndPoint as IPEndPoint;
                    if (ep == null) return null;
                    if (family == AddressFamily.InterNetworkV6 && !IsGlobalIPv6(ep.Address)) return null;
                    if (family == AddressFamily.InterNetwork && IPAddress.IsLoopback(ep.Address)) return null;
                    string str = ep.Address.ToString();
                    int pct = str.IndexOf('%');
                    if (pct > 0) str = str.Substring(0, pct);
                    return str;
                }
            }
            catch { return null; }
        }

        private static bool IsPrivateTunnelAdapter(NetworkInterface nic)
        {
            if (nic == null) return false;
            string n = ((nic.Name ?? "") + " " + (nic.Description ?? "")).ToLowerInvariant();
            return n.Contains("tailscale") || n.Contains("wireguard") || n.Contains("zerotier");
        }

        public static NetProbeResult ProbeAll(int listenPort, bool tryUpnp)
        {
            return ProbeAll(listenPort, tryUpnp, false);
        }

        public static NetProbeResult ProbeAll(int listenPort, bool tryUpnp, bool allowPrivateTunnel)
        {
            var sw = System.Diagnostics.Stopwatch.StartNew();
            var res = new NetProbeResult { ListenPort = listenPort };

            // 1 & 2: Gather real Primary LAN IPv4, optional Private Tunnel IPv4, and verified routable Global IPv6 in parallel with UPnP/NAT-PMP
            var tLocal = new Thread(() =>
            {
                try
                {
                    var physicalV4 = new List<string>();
                    var validPhysicalV6 = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

                    NetworkInterface[] nics = NetworkInterface.GetAllNetworkInterfaces();
                    for (int i = 0; i < nics.Length; i++)
                    {
                        var nic = nics[i];
                        if (nic.OperationalStatus != OperationalStatus.Up) continue;
                        if (allowPrivateTunnel && IsPrivateTunnelAdapter(nic))
                        {
                            foreach (UnicastIPAddressInformation ua in nic.GetIPProperties().UnicastAddresses)
                            {
                                if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address))
                                {
                                    string ts = ua.Address.ToString();
                                    if (!ts.StartsWith("169.254.") && !res.TunnelIPv4.Contains(ts)) res.TunnelIPv4.Add(ts);
                                }
                            }
                            continue;
                        }
                        if (IsVirtualAdapter(nic)) continue;
                        var props = nic.GetIPProperties();
                        bool hasV4Gateway = false;
                        bool hasV6Gateway = false;
                        foreach (GatewayIPAddressInformation gw in props.GatewayAddresses)
                        {
                            if (gw.Address == null) continue;
                            if (gw.Address.AddressFamily == AddressFamily.InterNetwork) hasV4Gateway = true;
                            if (gw.Address.AddressFamily == AddressFamily.InterNetworkV6) hasV6Gateway = true;
                        }
                        foreach (UnicastIPAddressInformation ua in props.UnicastAddresses)
                        {
                            if (ua.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(ua.Address))
                            {
                                string s = ua.Address.ToString();
                                if (!s.StartsWith("169.254.") && !s.StartsWith("100.64.") && !s.StartsWith("198.18."))
                                {
                                    if (hasV4Gateway)
                                    {
                                        if (!physicalV4.Contains(s)) physicalV4.Insert(0, s);
                                    }
                                    else if (!physicalV4.Contains(s))
                                    {
                                        physicalV4.Add(s);
                                    }
                                }
                            }
                            else if (hasV6Gateway && IsGlobalIPv6(ua.Address))
                            {
                                string s = ua.Address.ToString();
                                int pct = s.IndexOf('%');
                                if (pct > 0) s = s.Substring(0, pct);
                                validPhysicalV6.Add(s);
                            }
                        }
                    }

                    // Only prioritize OS-routed IPv4 if it belongs to a REAL physical NIC (never VPN/tun/Tailscale!)
                    string routedV4 = DetectKernelRoutedIp(AddressFamily.InterNetwork, "1.1.1.1");
                    if (!string.IsNullOrEmpty(routedV4) && physicalV4.Contains(routedV4))
                        res.LanIPv4.Add(routedV4);
                    for (int i = 0; i < physicalV4.Count; i++)
                        if (!res.LanIPv4.Contains(physicalV4[i])) res.LanIPv4.Add(physicalV4[i]);

                    // ONLY report Global IPv6 when OS has BOTH an IPv6 default route AND a real physical non-Teredo IPv6 with gateway!
                    string routedV6 = DetectKernelRoutedIp(AddressFamily.InterNetworkV6, "2001:4860:4860::8888");
                    if (!string.IsNullOrEmpty(routedV6) && validPhysicalV6.Contains(routedV6))
                    {
                        res.GlobalIPv6.Add(routedV6);
                    }
                }
                catch { }
            });
            tLocal.IsBackground = true;
            tLocal.Start();

            Thread tUpnp = null;
            if (tryUpnp)
            {
                tUpnp = new Thread(() => ProbeUpnpAndNatPmp(listenPort, res));
                tUpnp.IsBackground = true;
                tUpnp.Start();
            }
            else
            {
                res.UpnpNote = "غیرفعال در حالت محلی";
            }

            tLocal.Join(1200);
            if (tUpnp != null) tUpnp.Join(2400);

            sw.Stop();
            res.ElapsedMs = sw.ElapsedMilliseconds;
            return res;
        }

        private static void ProbeUpnpAndNatPmp(int port, NetProbeResult res)
        {
            try
            {
                if (TryUpnpIgd(port, res)) return;
                if (TryNatPmp(port, res)) return;
                if (string.IsNullOrEmpty(res.UpnpNote) || res.UpnpNote == "در حال بررسی...")
                    res.UpnpNote = "روتر از UPnP/NAT-PMP پشتیبانی نکرد (LAN و IPv6 و P2P فعالند)";
            }
            catch
            {
                res.UpnpNote = "UPnP در این شبکه در دسترس نیست";
            }
        }

        private static bool TryUpnpIgd(int port, NetProbeResult res)
        {
            string location = null;
            using (var udp = new UdpClient())
            {
                udp.Client.ReceiveTimeout = 1000;
                string[] targets = new string[]
                {
                    "urn:schemas-upnp-org:device:InternetGatewayDevice:1",
                    "urn:schemas-upnp-org:service:WANIPConnection:1"
                };
                var mcast = new IPEndPoint(IPAddress.Parse("239.255.255.250"), 1900);
                for (int t = 0; t < targets.Length && location == null; t++)
                {
                    string req = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: " + targets[t] + "\r\n\r\n";
                    byte[] data = Encoding.ASCII.GetBytes(req);
                    try { udp.Send(data, data.Length, mcast); } catch { continue; }
                    try
                    {
                        var remote = new IPEndPoint(IPAddress.Any, 0);
                        byte[] resp = udp.Receive(ref remote);
                        string txt = Encoding.ASCII.GetString(resp);
                        Match m = Regex.Match(txt, @"LOCATION:\s*(\S+)", RegexOptions.IgnoreCase);
                        if (m.Success) location = m.Groups[1].Value.Trim();
                    }
                    catch { }
                }
            }
            if (string.IsNullOrEmpty(location)) return false;

            string xml;
            try
            {
                var wr = (HttpWebRequest)WebRequest.Create(location);
                wr.Timeout = 1200;
                wr.Proxy = null;
                using (var r = wr.GetResponse())
                using (var sr = new StreamReader(r.GetResponseStream(), Encoding.UTF8))
                    xml = sr.ReadToEnd();
            }
            catch { return false; }

            Match sm = Regex.Match(xml, @"<serviceType>\s*(urn:schemas-upnp-org:service:WAN(?:IP|PPP)Connection:\d+)\s*</serviceType>.*?<controlURL>\s*([^<\s]+)\s*</controlURL>", RegexOptions.Singleline | RegexOptions.IgnoreCase);
            if (!sm.Success) return false;
            string serviceType = sm.Groups[1].Value.Trim();
            string controlUrl = new Uri(new Uri(location), sm.Groups[2].Value.Trim()).ToString();

            string localIp = GetPrimaryLanIp();
            if (string.IsNullOrEmpty(localIp)) return false;

            string mapBody = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
                "<u:AddPortMapping xmlns:u=\"" + serviceType + "\"><NewRemoteHost></NewRemoteHost><NewExternalPort>" + port + "</NewExternalPort>" +
                "<NewProtocol>TCP</NewProtocol><NewInternalPort>" + port + "</NewInternalPort><NewInternalClient>" + localIp + "</NewInternalClient>" +
                "<NewEnabled>1</NewEnabled><NewPortMappingDescription>ObsidianPC3</NewPortMappingDescription><NewLeaseDuration>3600</NewLeaseDuration>" +
                "</u:AddPortMapping></s:Body></s:Envelope>";
            if (!SoapCall(controlUrl, serviceType, "AddPortMapping", mapBody, out xml)) return false;

            _mappedControlUrl = controlUrl;
            _mappedServiceType = serviceType;
            _mappedPort = port;

            string ipBody = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
                "<u:GetExternalIPAddress xmlns:u=\"" + serviceType + "\"/></s:Body></s:Envelope>";
            string ipResp;
            if (SoapCall(controlUrl, serviceType, "GetExternalIPAddress", ipBody, out ipResp))
            {
                Match ipm = Regex.Match(ipResp, @"<NewExternalIPAddress>\s*([^<\s]+)\s*</NewExternalIPAddress>", RegexOptions.IgnoreCase);
                if (ipm.Success)
                {
                    string extIp = ipm.Groups[1].Value.Trim();
                    res.UpnpExternalIp = extIp;
                    if (IsPrivateOrCgnatIPv4(extIp))
                    {
                        res.CgnatDetected = true;
                        res.UpnpOk = false;
                        res.UpnpNote = "پورت روتر باز شد اما اینترنت پشت CGNAT است (" + extIp + ")";
                    }
                    else
                    {
                        res.UpnpOk = true;
                        res.UpnpNote = "پورت عمومی " + port + " با UPnP باز شد (" + extIp + ")";
                    }
                    return true;
                }
            }
            res.UpnpOk = true;
            res.UpnpNote = "پورت " + port + " روی روتر با UPnP باز شد";
            return true;
        }

        private static bool TryNatPmp(int port, NetProbeResult res)
        {
            IPAddress gw = GetDefaultGateway();
            if (gw == null) return false;
            try
            {
                using (var udp = new UdpClient())
                {
                    udp.Client.ReceiveTimeout = 800;
                    var ep = new IPEndPoint(gw, 5351);
                    byte[] reqIp = new byte[] { 0, 0 };
                    udp.Send(reqIp, reqIp.Length, ep);
                    var rEp = new IPEndPoint(IPAddress.Any, 0);
                    byte[] respIp = udp.Receive(ref rEp);
                    if (respIp.Length < 12 || respIp[1] != 128) return false;
                    int code = (respIp[2] << 8) | respIp[3];
                    if (code != 0) return false;
                    string extIp = string.Format("{0}.{1}.{2}.{3}", respIp[8], respIp[9], respIp[10], respIp[11]);

                    byte[] reqMap = new byte[12];
                    reqMap[0] = 0; reqMap[1] = 2; // TCP
                    reqMap[4] = (byte)(port >> 8); reqMap[5] = (byte)(port & 255);
                    reqMap[6] = (byte)(port >> 8); reqMap[7] = (byte)(port & 255);
                    reqMap[10] = 0x0E; reqMap[11] = 0x10; // 3600s
                    udp.Send(reqMap, reqMap.Length, ep);
                    byte[] respMap = udp.Receive(ref rEp);
                    if (respMap.Length < 16 || respMap[1] != 130) return false;

                    res.UpnpExternalIp = extIp;
                    if (IsPrivateOrCgnatIPv4(extIp))
                    {
                        res.CgnatDetected = true;
                        res.UpnpOk = false;
                        res.UpnpNote = "NAT-PMP پاسخ داد اما اینترنت پشت CGNAT است (" + extIp + ")";
                    }
                    else
                    {
                        res.UpnpOk = true;
                        res.UpnpNote = "پورت عمومی " + port + " با NAT-PMP باز شد (" + extIp + ")";
                    }
                    return true;
                }
            }
            catch { return false; }
        }

        private static bool SoapCall(string url, string serviceType, string action, string body, out string responseText)
        {
            responseText = "";
            try
            {
                byte[] bytes = Encoding.UTF8.GetBytes(body);
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.Timeout = 1200;
                req.Proxy = null;
                req.ContentType = "text/xml; charset=\"utf-8\"";
                req.Headers.Add("SOAPACTION", "\"" + serviceType + "#" + action + "\"");
                req.ContentLength = bytes.Length;
                using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
                using (var resp = req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                    responseText = sr.ReadToEnd();
                return true;
            }
            catch { return false; }
        }

        public static void Cleanup()
        {
            if (string.IsNullOrEmpty(_mappedControlUrl) || string.IsNullOrEmpty(_mappedServiceType) || _mappedPort <= 0) return;
            try
            {
                string body = "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body>" +
                    "<u:DeletePortMapping xmlns:u=\"" + _mappedServiceType + "\"><NewRemoteHost></NewRemoteHost><NewExternalPort>" + _mappedPort + "</NewExternalPort><NewProtocol>TCP</NewProtocol></u:DeletePortMapping></s:Body></s:Envelope>";
                string dummy;
                SoapCall(_mappedControlUrl, _mappedServiceType, "DeletePortMapping", body, out dummy);
            }
            catch { }
        }

        private static string GetPrimaryLanIp()
        {
            try
            {
                using (var s = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
                {
                    s.Connect("192.0.2.1", 80);
                    var ep = s.LocalEndPoint as IPEndPoint;
                    if (ep != null) return ep.Address.ToString();
                }
            }
            catch { }
            return "";
        }

        private static IPAddress GetDefaultGateway()
        {
            try
            {
                foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (nic.OperationalStatus != OperationalStatus.Up) continue;
                    foreach (var gw in nic.GetIPProperties().GatewayAddresses)
                    {
                        if (gw.Address != null && gw.Address.AddressFamily == AddressFamily.InterNetwork)
                            return gw.Address;
                    }
                }
            }
            catch { }
            return null;
        }
    }
}
