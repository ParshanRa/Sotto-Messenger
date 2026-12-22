import 'dart:io';

class NetProbeResult {
  final List<String> lanIPv4;
  final List<String> tunnelIPv4;
  final List<String> globalIPv6;
  final bool upnpOk;
  final String upnpExternalIp;
  final bool cgnat;
  final String upnpNote;
  final int listenPort;
  final int elapsedMs;

  const NetProbeResult({
    this.lanIPv4 = const [],
    this.tunnelIPv4 = const [],
    this.globalIPv6 = const [],
    this.upnpOk = false,
    this.upnpExternalIp = '',
    this.cgnat = false,
    this.upnpNote = 'Checking...',
    this.listenPort = 48291,
    this.elapsedMs = 0,
  });

  List<String> allDirectEndpoints() {
    final out = <String>[...lanIPv4];
    for (final t in tunnelIPv4) {
      if (!out.contains(t)) out.add(t);
    }
    for (final v6 in globalIPv6) {
      out.add('[$v6]');
    }
    if (upnpOk && upnpExternalIp.isNotEmpty && !out.contains(upnpExternalIp)) {
      out.add(upnpExternalIp);
    }
    return out;
  }
}

/// Zero-intermediary direct network interface prober.
class DirectNet {
  static bool isPrivateOrCgnat(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return true;
    final a = int.tryParse(parts[0]) ?? 255;
    final b = int.tryParse(parts[1]) ?? 255;
    return a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254);
  }

  static bool _isVirtualNic(String name) {
    final n = name.toLowerCase();
    const bad = [
      'tun',
      'tap',
      'wg',
      'tailscale',
      'zerotier',
      'dummy',
      'lo',
      'teredo',
      'sit',
      'ip6tnl',
      'v4-rmnet',
      'clat',
      'ppp',
      'utun',
      'v2ray',
      'singbox',
      'docker',
      'br-',
      'veth',
    ];
    return bad.any(
      (b) =>
          n.startsWith(b) ||
          n.contains(' $b') ||
          n.contains('_$b') ||
          n.contains('-$b'),
    );
  }

  static bool _isTrueGlobalIPv6(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return false;
    final b = addr.rawAddress;
    if (b.length != 16) return false;
    if ((b[0] & 0xE0) != 0x20) return false; // 2000::/3
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) {
      return false; // Teredo
    }
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) {
      return false; // Docs
    }
    if (b[0] == 0x20 && b[1] == 0x02) return false; // 6to4
    return true;
  }

  static Future<List<String>> getLanIPv4() async {
    final wifi = <String>[];
    final other = <String>[];
    try {
      final nics = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final nic in nics) {
        if (_isVirtualNic(nic.name)) continue;
        final nm = nic.name.toLowerCase();
        final isWifiOrEth = nm.startsWith('wlan') ||
            nm.startsWith('eth') ||
            nm.startsWith('ap') ||
            nm.startsWith('en') ||
            nm.startsWith('wl');
        for (final addr in nic.addresses) {
          if (addr.isLoopback) continue;
          final s = addr.address;
          if (s.startsWith('169.254.') || s.startsWith('198.18.')) continue;
          if (isWifiOrEth) {
            if (!wifi.contains(s)) wifi.add(s);
          } else {
            if (!other.contains(s)) other.add(s);
          }
        }
      }
    } catch (_) {}
    wifi.addAll(other);
    return wifi;
  }

  static Future<List<String>> getPrivateTunnelIPv4() async {
    final out = <String>[];
    try {
      final nics = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final nic in nics) {
        final n = nic.name.toLowerCase();
        final isPriv = n.contains('tailscale') ||
            n.contains('wg') ||
            n.contains('wireguard') ||
            n.contains('zerotier') ||
            n.startsWith('tun');
        if (!isPriv) continue;
        for (final addr in nic.addresses) {
          if (addr.isLoopback) continue;
          final s = addr.address;
          final parts = s.split('.');
          final a = int.tryParse(parts.isNotEmpty ? parts[0] : '0') ?? 0;
          final b = int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0;
          if ((a == 100 && b >= 64 && b <= 127) ||
              n.contains('wg') ||
              n.contains('wireguard') ||
              n.contains('tailscale')) {
            if (!out.contains(s)) out.add(s);
          }
        }
      }
    } catch (_) {}
    return out;
  }

  static Future<List<InternetAddress>> getSubnetBroadcastAddresses() async {
    final out = <InternetAddress>[InternetAddress('255.255.255.255')];
    try {
      final lanIps = await getLanIPv4();
      for (final ip in lanIps) {
        final parts = ip.split('.');
        if (parts.length == 4) {
          final bcast = InternetAddress.tryParse(
            '${parts[0]}.${parts[1]}.${parts[2]}.255',
          );
          if (bcast != null && !out.any((a) => a.address == bcast.address)) {
            out.add(bcast);
          }
        }
      }
    } catch (_) {}
    return out;
  }

  static Future<NetProbeResult> probeAll(
    int port, {
    bool allowPrivateTunnel = false,
  }) async {
    final sw = Stopwatch()..start();
    final lan = await getLanIPv4();
    final tun = allowPrivateTunnel ? await getPrivateTunnelIPv4() : <String>[];
    final v6 = <String>[];
    try {
      final nics = await NetworkInterface.list(type: InternetAddressType.IPv6);
      for (final nic in nics) {
        if (_isVirtualNic(nic.name)) continue;
        for (final addr in nic.addresses) {
          if (_isTrueGlobalIPv6(addr)) {
            final s = addr.address.split('%').first;
            if (!v6.contains(s)) v6.add(s);
          }
        }
      }
    } catch (_) {}
    sw.stop();
    final note = v6.isNotEmpty
        ? 'Direct global IPv6 detected'
        : lan.isNotEmpty
            ? 'LAN ready (${lan.first}:$port) — blind relay & DHT fallbacks active'
            : 'No active LAN interface detected';
    return NetProbeResult(
      lanIPv4: lan,
      tunnelIPv4: tun,
      globalIPv6: v6,
      upnpOk: false,
      cgnat: lan.isNotEmpty && isPrivateOrCgnat(lan.first),
      upnpNote: note,
      listenPort: port,
      elapsedMs: sw.elapsedMilliseconds,
    );
  }
}
