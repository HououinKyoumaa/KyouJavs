import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../utils/cast_proxy_server.dart';

class CastService {
  static const MethodChannel _channel = MethodChannel('com.kyouma.kyoucodej/cast_service');
  static bool _initialized = false;
  static bool _isCasting = false;

  static bool get isCasting => _isCasting;

  static void initialize() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onStopCastFromNotification') {
        await stopCast();
      }
    });
  }

  static Future<void> startCast({
    required String title,
    required String subtitle,
  }) async {
    initialize();
    try {
      await _channel.invokeMethod('startCastService', {
        'title': title,
        'subtitle': subtitle,
      });
      _isCasting = true;
    } catch (e) {
      debugPrint('CastService start error: $e');
    }
  }

  static Future<void> stopCast() async {
    _isCasting = false;
    try {
      await _channel.invokeMethod('stopCastService');
    } catch (_) {}

    try {
      await CastProxyServer().stop();
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final controlUrl = prefs.getString('kyoucodej_dlna_control_url');
      if (controlUrl != null && controlUrl.isNotEmpty) {
        const stopBody = '''<?xml version="1.0" encoding="utf-8" standalone="yes"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
  <s:Body><u:Stop xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><InstanceID>0</InstanceID></u:Stop></s:Body>
</s:Envelope>''';
        await http
            .post(
              Uri.parse(controlUrl),
              headers: const {
                'Content-Type': 'text/xml; charset="utf-8"',
                'SOAPAction': '"urn:schemas-upnp-org:service:AVTransport:1#Stop"',
              },
              body: utf8.encode(stopBody),
            )
            .timeout(const Duration(seconds: 3));
      }
    } catch (_) {}
  }
}
