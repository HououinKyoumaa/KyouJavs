import 'dart:convert';
import 'package:dlna_dart/dlna.dart';
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

class DlnaDevicesScreen extends StatefulWidget {
  final String videoUrl;
  final String title;

  const DlnaDevicesScreen({
    super.key,
    required this.videoUrl,
    required this.title,
  });

  @override
  State<DlnaDevicesScreen> createState() => _DlnaDevicesScreenState();
}

class _DlnaDevicesScreenState extends State<DlnaDevicesScreen> {
  final DLNAManager _manager = DLNAManager();
  Map<String, DLNADevice> _devices = {};
  bool _isSearching = true;
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _startSearch();
  }

  Future<void> _startSearch() async {
    setState(() => _isSearching = true);
    try {
      final m = await _manager.start();
      m.devices.stream.listen((deviceList) {
        if (!mounted) return;
        final filtered = <String, DLNADevice>{};
        for (final entry in deviceList.entries) {
          try {
            if (entry.value.controlURL('AVTransport').isNotEmpty) {
              filtered[entry.key] = entry.value;
            }
          } catch (_) {}
        }
        setState(() => _devices = filtered);
      });
    } catch (_) {}

    Future.delayed(const Duration(seconds: 12), () {
      if (mounted) setState(() => _isSearching = false);
    });
  }

  @override
  void dispose() {
    _manager.stop();
    super.dispose();
  }

  Future<void> _castToDevice(DLNADevice device) async {
    if (_isSending) return;
    setState(() => _isSending = true);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: AppColors.card,
        content: Text('Enviando video a ${device.info.friendlyName}...'),
      ),
    );

    final ok = await _sendPayload(device);
    if (!mounted) return;
    setState(() => _isSending = false);

    if (ok) {
      messenger.showSnackBar(
        SnackBar(
          backgroundColor: AppColors.statusVisto,
          content: Text('Transmitiendo en ${device.info.friendlyName}'),
        ),
      );
      Navigator.pop(context, true);
    } else {
      messenger.showSnackBar(
        const SnackBar(
          backgroundColor: Colors.redAccent,
          content: Text(
            'La TV rechazó el enlace. Prueba activar el Modo Proxy Pi antes de enviar a TV.',
          ),
        ),
      );
    }
  }

  Future<bool> _sendPayload(DLNADevice device) async {
    try {
      const stopBody = '''<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body><u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:Stop></s:Body>
</s:Envelope>''';
      try {
        await device.request('Stop', utf8.encode(stopBody));
      } catch (_) {}

      await _setUrl(device, widget.videoUrl, widget.title);
      await Future.delayed(const Duration(milliseconds: 1200));

      const playBody = '''<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body><u:Play xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play></s:Body>
</s:Envelope>''';
      try {
        await device.request('Play', utf8.encode(playBody));
      } catch (_) {}
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _setUrl(DLNADevice device, String url, String title) async {
    final isHls = url.contains('.m3u8');
    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll("'", '&apos;')
        .replaceAll('"', '&quot;');

    final encodedUrl = esc(url);
    final encodedTitle = esc(title);
    final protocolInfo = isHls
        ? 'http-get:*:application/vnd.apple.mpegurl:DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000'
        : 'http-get:*:video/mp4:DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';

    final metadata =
        '''<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/">
  <item id="1" parentID="0" restricted="0">
    <dc:title>$encodedTitle</dc:title>
    <upnp:class>object.item.videoItem</upnp:class>
    <res protocolInfo="$protocolInfo">$encodedUrl</res>
  </item>
</DIDL-Lite>''';

    final soapBody = '''<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body>
    <u:SetAVTransportURI xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
      <InstanceID>0</InstanceID>
      <CurrentURI>$encodedUrl</CurrentURI>
      <CurrentURIMetaData>${esc(metadata)}</CurrentURIMetaData>
    </u:SetAVTransportURI>
  </s:Body>
</s:Envelope>''';

    await device.request('SetAVTransportURI', utf8.encode(soapBody));
  }

  @override
  Widget build(BuildContext context) {
    final keys = _devices.keys.toList();
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: Colors.white,
        title: const Text(
          'Transmitir a Smart TV (DLNA)',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          if (_isSearching)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.pinkBright),
              ),
            )
          else
            IconButton(
              onPressed: _startSearch,
              icon: const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: keys.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cast_connected_rounded,
                        size: 56, color: AppColors.pinkBright),
                    const SizedBox(height: 16),
                    Text(
                      _isSearching
                          ? 'Buscando Smart TVs en tu Wi-Fi...'
                          : 'No se encontraron televisores DLNA en la red.\nAsegúrate de estar en el mismo Wi-Fi que tu TV.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textSecondary, fontSize: 15),
                    ),
                  ],
                ),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: keys.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, idx) {
                final k = keys[idx];
                final dev = _devices[k]!;
                return ListTile(
                  tileColor: AppColors.card,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  leading: const Icon(Icons.tv_rounded, color: AppColors.orange, size: 30),
                  title: Text(
                    dev.info.friendlyName,
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    k,
                    style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
                  ),
                  trailing: _isSending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: AppColors.pinkBright),
                        )
                      : const Icon(Icons.play_arrow_rounded, color: AppColors.pinkBright),
                  onTap: () => _castToDevice(dev),
                );
              },
            ),
    );
  }
}
