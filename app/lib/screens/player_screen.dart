import 'dart:async';
import 'package:chewie/chewie.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/jav_item.dart';
import '../services/api_service.dart';
import '../theme/app_colors.dart';
import 'dlna_screen.dart';

const MethodChannel _mediaChannel = MethodChannel('com.kyouma.kyoucodej/media');
const MethodChannel _controlsChannel = MethodChannel('com.kyouma.kyoucodej/player_controls');
const MethodChannel _pipChannel = MethodChannel('com.kyouma.kyoucodej/pip');

class _CaptionCue {
  final Duration start;
  final Duration end;
  final String text;
  const _CaptionCue(this.start, this.end, this.text);
}

class NativeVideoPlayerScreen extends StatefulWidget {
  final JavItem item;
  final List<StreamOption> streams;
  final int initialIndex;
  final void Function(int positionMs, int durationMs, {WatchStatus? autoStatus})?
      onProgressUpdate;

  const NativeVideoPlayerScreen({
    super.key,
    required this.item,
    required this.streams,
    this.initialIndex = 0,
    this.onProgressUpdate,
  });

  @override
  State<NativeVideoPlayerScreen> createState() => _NativeVideoPlayerScreenState();
}

class _NativeVideoPlayerScreenState extends State<NativeVideoPlayerScreen> {
  late int _selectedIndex;
  VideoPlayerController? _videoController;
  ChewieController? _chewieController;
  Timer? _progressTimer;

  bool _isLoading = true;
  bool _isInPiP = false;
  bool _usingProxy = false;
  bool _autoFallbackEnabled = true;
  bool _markedWatching = false;
  bool _markedCompleted = false;

  String _statusText = 'Extrayendo enlace de reproducción (.m3u8 / .mp4)...';
  String? _errorText;

  // Resolved stream metadata
  String? _resolvedDirectUrl;
  String? _resolvedProxyUrl;
  Map<String, String> _resolvedHeaders = const {};
  List<StreamQuality> _qualities = [];
  String _selectedQualityLabel = 'Auto';
  List<SubtitleTrack> _subtitles = [];
  String? _selectedSubLabel;
  List<_CaptionCue> _parsedCues = [];
  String _activeCaption = '';

  // Server health/latency map (index -> status string)
  final Map<int, String> _serverBadges = {};
  final Set<int> _triedIndices = {};

  // Gesture HUD overlays (seek +/-10s, brightness, volume)
  String? _seekFeedbackText;
  Timer? _seekFeedbackTimer;
  double _brightness = 0.5;
  double _volume = 0.5;
  String? _hudLabel;
  double? _hudValue;
  IconData? _hudIcon;
  Timer? _hudTimer;

  @override
  void initState() {
    super.initState();
    _selectedIndex = widget.initialIndex;
    WakelockPlus.enable();
    _initNativeControls();
    _loadServer(_selectedIndex);
  }

  Future<void> _initNativeControls() async {
    _pipChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPiPModeChanged' && mounted) {
        setState(() => _isInPiP = call.arguments == true);
      }
    });
    try {
      final b = await _controlsChannel.invokeMethod<double>('getBrightness');
      final v = await _controlsChannel.invokeMethod<double>('getVolume');
      if (mounted) {
        _brightness = b ?? 0.5;
        _volume = v ?? 0.5;
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _saveCurrentProgress();
    _progressTimer?.cancel();
    _seekFeedbackTimer?.cancel();
    _hudTimer?.cancel();
    _pipChannel.setMethodCallHandler(null);
    _controlsChannel.invokeMethod('resetBrightness').catchError((_) {});
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    WakelockPlus.disable();
    _disposeControllers();
    super.dispose();
  }

  void _disposeControllers() {
    _videoController?.removeListener(_onVideoTick);
    _chewieController?.dispose();
    _chewieController = null;
    _videoController?.dispose();
    _videoController = null;
  }

  void _onVideoTick() {
    final vc = _videoController;
    if (vc == null || !vc.value.isInitialized) return;
    final pos = vc.value.position;

    // Update subtitle caption
    if (_parsedCues.isNotEmpty) {
      String match = '';
      for (final cue in _parsedCues) {
        if (pos >= cue.start && pos <= cue.end) {
          match = cue.text;
          break;
        }
      }
      if (match != _activeCaption && mounted) {
        setState(() => _activeCaption = match);
      }
    }
  }

  void _startProgressTracker() {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _saveCurrentProgress();
    });
  }

  void _saveCurrentProgress() {
    final vc = _videoController;
    if (vc == null || !vc.value.isInitialized) return;
    final posMs = vc.value.position.inMilliseconds;
    final durMs = vc.value.duration.inMilliseconds;
    if (durMs <= 0) return;

    final ratio = posMs / durMs;
    WatchStatus? autoStatus;
    if (!_markedCompleted && ratio >= 0.90) {
      _markedCompleted = true;
      autoStatus = WatchStatus.visto;
    } else if (!_markedWatching && posMs > 8000 && widget.item.status != WatchStatus.visto) {
      _markedWatching = true;
      autoStatus = WatchStatus.viendo;
    }

    widget.item.lastPositionMs = posMs;
    widget.item.durationMs = durMs;
    widget.onProgressUpdate?.call(posMs, durMs, autoStatus: autoStatus);
  }

  Future<void> _loadServer(
    int index, {
    bool forceProxy = false,
    String? overrideUrl,
    String? overrideQualityLabel,
    Duration? seekTo,
  }) async {
    if (index < 0 || index >= widget.streams.length) return;
    final streamOpt = widget.streams[index];
    _triedIndices.add(index);

    final resumePosition = seekTo ??
        (widget.item.lastPositionMs > 15000 &&
                (widget.item.durationMs == 0 ||
                    widget.item.lastPositionMs < widget.item.durationMs - 15000)
            ? Duration(milliseconds: widget.item.lastPositionMs)
            : Duration.zero);

    setState(() {
      _selectedIndex = index;
      _isLoading = true;
      _errorText = null;
      _usingProxy = forceProxy;
      if (overrideQualityLabel != null) {
        _selectedQualityLabel = overrideQualityLabel;
      } else if (overrideUrl == null) {
        _selectedQualityLabel = 'Auto';
      }
      _statusText = forceProxy
          ? 'Conectando mediante Proxy Raspberry Pi (${streamOpt.name})...'
          : 'Extrayendo stream directo de ${streamOpt.name}...';
    });

    _disposeControllers();

    try {
      if (overrideUrl == null && (!forceProxy || _resolvedDirectUrl == null)) {
        final resolved = await GuruApiService.resolveStream(
          iframeUrl: streamOpt.iframeUrl,
          postUrl: widget.item.url,
        );
        if (resolved['ok'] != true || resolved['stream_url'] == null) {
          _serverBadges[index] = '✗';
          throw Exception(
              resolved['error'] ?? 'No se pudo extraer el video de ${streamOpt.name}');
        }

        final latency = resolved['latency_ms'];
        if (latency is int) {
          _serverBadges[index] = '✓ ${latency}ms';
        } else {
          _serverBadges[index] = '✓';
        }

        _resolvedDirectUrl = resolved['stream_url']?.toString();
        _resolvedProxyUrl = resolved['full_proxy_url']?.toString();

        final rawHeaders = resolved['headers'];
        if (rawHeaders is Map) {
          _resolvedHeaders =
              rawHeaders.map((k, v) => MapEntry(k.toString(), v.toString()));
        } else {
          _resolvedHeaders = const {
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/126.0.0.0 Safari/537.36',
            'Referer': 'https://jav.guru/',
          };
        }

        _qualities = (resolved['qualities'] as List<dynamic>? ?? [])
            .whereType<Map>()
            .map((m) => StreamQuality.fromJson(Map<String, dynamic>.from(m)))
            .toList();

        _subtitles = (resolved['subtitles'] as List<dynamic>? ?? [])
            .whereType<Map>()
            .map((m) => SubtitleTrack.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        _parsedCues = [];
        _selectedSubLabel = null;
        _activeCaption = '';
      }

      final targetUrl = overrideUrl ??
          ((forceProxy && _resolvedProxyUrl != null)
              ? _resolvedProxyUrl!
              : _resolvedDirectUrl!);

      if (!mounted) return;
      setState(() => _statusText = 'Iniciando reproductor (${streamOpt.name})...');

      final vController = VideoPlayerController.networkUrl(
        Uri.parse(targetUrl),
        httpHeaders: forceProxy ? const {} : _resolvedHeaders,
      );

      await vController.initialize().timeout(const Duration(seconds: 22));
      if (resumePosition > Duration.zero && resumePosition < vController.value.duration) {
        await vController.seekTo(resumePosition);
      }

      vController.addListener(_onVideoTick);

      final cController = ChewieController(
        videoPlayerController: vController,
        autoPlay: true,
        looping: false,
        allowFullScreen: true,
        allowMuting: true,
        allowPlaybackSpeedChanging: true,
        deviceOrientationsOnEnterFullScreen: const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ],
        deviceOrientationsAfterFullScreen: const [
          DeviceOrientation.portraitUp,
        ],
        playbackSpeeds: const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0],
        materialProgressColors: ChewieProgressColors(
          playedColor: AppColors.pinkBright,
          handleColor: AppColors.orange,
          backgroundColor: Colors.white24,
          bufferedColor: Colors.white54,
        ),
      );

      if (!mounted) {
        cController.dispose();
        vController.dispose();
        return;
      }

      setState(() {
        _videoController = vController;
        _chewieController = cController;
        _isLoading = false;
      });

      _startProgressTracker();

      // Auto-load first subtitle if available
      if (_subtitles.isNotEmpty && _selectedSubLabel == null) {
        _loadSubtitle(_subtitles.first);
      }
    } catch (e) {
      // 1. Try Raspberry Pi proxy on same server first
      if (!forceProxy && _resolvedProxyUrl != null && overrideUrl == null) {
        await _loadServer(index, forceProxy: true, seekTo: seekTo);
        return;
      }

      _serverBadges[index] = '✗';

      // 2. Smart Auto-Fallback to next untried server!
      if (_autoFallbackEnabled && overrideUrl == null) {
        final nextIdx = _findNextUntriedServer(index);
        if (nextIdx != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: AppColors.card,
              duration: const Duration(seconds: 2),
              content: Text(
                '${streamOpt.name} falló. Probando automáticamente ${widget.streams[nextIdx].name}...',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
              ),
            ),
          );
          _resolvedDirectUrl = null;
          await _loadServer(nextIdx, seekTo: seekTo);
          return;
        }
      }

      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorText =
            'El servidor ${streamOpt.name} no respondió o bloqueó la conexión.\nSelecciona otro servidor arriba o prueba el modo Proxy.';
      });
    }
  }

  int? _findNextUntriedServer(int fromIndex) {
    for (int offset = 1; offset < widget.streams.length; offset++) {
      final candidate = (fromIndex + offset) % widget.streams.length;
      if (!_triedIndices.contains(candidate)) return candidate;
    }
    return null;
  }

  Future<void> _loadSubtitle(SubtitleTrack? track) async {
    if (track == null) {
      setState(() {
        _selectedSubLabel = null;
        _parsedCues = [];
        _activeCaption = '';
      });
      return;
    }
    try {
      final url = track.proxyUrl ?? track.url;
      final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200) {
        final cues = _parseVttOrSrt(r.body);
        if (mounted) {
          setState(() {
            _selectedSubLabel = track.label;
            _parsedCues = cues;
          });
        }
      }
    } catch (_) {}
  }

  List<_CaptionCue> _parseVttOrSrt(String raw) {
    final cues = <_CaptionCue>[];
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final blocks = normalized.split('\n\n');
    final timeRe = RegExp(
        r'(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[.,](\d{3})');

    for (final block in blocks) {
      final lines = block.trim().split('\n');
      for (int i = 0; i < lines.length; i++) {
        final m = timeRe.firstMatch(lines[i]);
        if (m != null) {
          final start = Duration(
            hours: int.tryParse(m.group(1) ?? '0') ?? 0,
            minutes: int.parse(m.group(2)!),
            seconds: int.parse(m.group(3)!),
            milliseconds: int.parse(m.group(4)!),
          );
          final end = Duration(
            hours: int.tryParse(m.group(5) ?? '0') ?? 0,
            minutes: int.parse(m.group(6)!),
            seconds: int.parse(m.group(7)!),
            milliseconds: int.parse(m.group(8)!),
          );
          final txt = lines
              .sublist(i + 1)
              .join('\n')
              .replaceAll(RegExp(r'<[^>]+>'), '')
              .trim();
          if (txt.isNotEmpty) {
            cues.add(_CaptionCue(start, end, txt));
          }
          break;
        }
      }
    }
    return cues;
  }

  void _seekRelative(int seconds) {
    final vc = _videoController;
    if (vc == null || !vc.value.isInitialized) return;
    final dur = vc.value.duration;
    var target = vc.value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > dur) target = dur;
    vc.seekTo(target);

    _seekFeedbackTimer?.cancel();
    setState(() {
      _seekFeedbackText = seconds > 0 ? '+${seconds}s ⏩' : '⏪ ${seconds}s';
    });
    _seekFeedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _seekFeedbackText = null);
    });
  }

  void _handleVerticalDrag(DragUpdateDetails details, double boxWidth) {
    final dy = details.delta.dy;
    final isLeft = details.localPosition.dx < boxWidth / 2;
    final delta = -dy / 220.0;

    if (isLeft) {
      _brightness = (_brightness + delta).clamp(0.02, 1.0);
      _controlsChannel.invokeMethod('setBrightness', {'value': _brightness}).catchError((_) {});
      _showHud('Brillo', _brightness, Icons.brightness_6_rounded);
    } else {
      _volume = (_volume + delta).clamp(0.0, 1.0);
      _controlsChannel.invokeMethod('setVolume', {'value': _volume}).catchError((_) {});
      _showHud('Volumen', _volume,
          _volume <= 0.01 ? Icons.volume_off_rounded : Icons.volume_up_rounded);
    }
  }

  void _showHud(String label, double value, IconData icon) {
    _hudTimer?.cancel();
    setState(() {
      _hudLabel = label;
      _hudValue = value;
      _hudIcon = icon;
    });
    _hudTimer = Timer(const Duration(milliseconds: 850), () {
      if (mounted) {
        setState(() {
          _hudLabel = null;
          _hudValue = null;
        });
      }
    });
  }

  Future<void> _enterPiP() async {
    try {
      await _pipChannel.invokeMethod('enterPiP');
    } catch (_) {}
  }

  void _openQualityPicker() {
    final currentPos = _videoController?.value.position ?? Duration.zero;
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Calidad de Video',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white),
              ),
              const SizedBox(height: 12),
              ListTile(
                tileColor: _selectedQualityLabel == 'Auto'
                    ? AppColors.pinkBright.withValues(alpha: 0.25)
                    : AppColors.card,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                title: const Text('Automática (Adaptativa)',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                trailing: _selectedQualityLabel == 'Auto'
                    ? const Icon(Icons.check_circle_rounded, color: AppColors.pinkBright)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  final url = _usingProxy ? _resolvedProxyUrl : _resolvedDirectUrl;
                  if (url != null) {
                    _loadServer(
                      _selectedIndex,
                      forceProxy: _usingProxy,
                      overrideUrl: url,
                      overrideQualityLabel: 'Auto',
                      seekTo: currentPos,
                    );
                  }
                },
              ),
              for (final q in _qualities) ...[
                const SizedBox(height: 8),
                ListTile(
                  tileColor: _selectedQualityLabel == q.label
                      ? AppColors.pinkBright.withValues(alpha: 0.25)
                      : AppColors.card,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  title: Text(q.label,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  trailing: _selectedQualityLabel == q.label
                      ? const Icon(Icons.check_circle_rounded, color: AppColors.pinkBright)
                      : null,
                  onTap: () {
                    Navigator.pop(ctx);
                    final target = (_usingProxy && q.proxyUrl != null) ? q.proxyUrl! : q.url;
                    _loadServer(
                      _selectedIndex,
                      forceProxy: _usingProxy,
                      overrideUrl: target,
                      overrideQualityLabel: q.label,
                      seekTo: currentPos,
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _openSubtitlePicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Subtítulos',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white),
              ),
              const SizedBox(height: 12),
              ListTile(
                tileColor: _selectedSubLabel == null
                    ? AppColors.pinkBright.withValues(alpha: 0.25)
                    : AppColors.card,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                title: const Text('Desactivados',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                onTap: () {
                  Navigator.pop(ctx);
                  _loadSubtitle(null);
                },
              ),
              for (final sub in _subtitles) ...[
                const SizedBox(height: 8),
                ListTile(
                  tileColor: _selectedSubLabel == sub.label
                      ? AppColors.pinkBright.withValues(alpha: 0.25)
                      : AppColors.card,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  title: Text(sub.label,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                  onTap: () {
                    Navigator.pop(ctx);
                    _loadSubtitle(sub);
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openDlnaCast() async {
    final castUrl = _resolvedProxyUrl ?? _resolvedDirectUrl;
    if (castUrl == null || castUrl.isEmpty) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DlnaDevicesScreen(
          videoUrl: castUrl,
          title: '[${widget.item.code}] ${widget.item.cleanTitle}',
        ),
      ),
    );
  }

  Future<void> _openInExternalPlayer() async {
    final url = _usingProxy ? (_resolvedProxyUrl ?? _resolvedDirectUrl) : _resolvedDirectUrl;
    if (url == null || url.isEmpty) return;
    try {
      await _mediaChannel.invokeMethod('openExternalPlayer', {
        'url': url,
        'title': '[${widget.item.code}] ${widget.item.cleanTitle}',
        'referer': _resolvedHeaders['Referer'] ?? 'https://jav.guru/',
        'userAgent': _resolvedHeaders['User-Agent'] ?? 'Mozilla/5.0',
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No se encontró un reproductor externo instalado.')),
      );
    }
  }

  void _copyStreamLink() {
    final url = _resolvedDirectUrl;
    if (url == null || url.isEmpty) return;
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        backgroundColor: AppColors.card,
        behavior: SnackBarBehavior.floating,
        content: Text(
          'Enlace .m3u8 / .mp4 copiado al portapapeles',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentServer = widget.streams[_selectedIndex];

    // Minimal clean video-only layout while in Android Picture-in-Picture mode
    if (_isInPiP) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: _videoController != null && _videoController!.value.isInitialized
              ? AspectRatio(
                  aspectRatio: _videoController!.value.aspectRatio,
                  child: VideoPlayer(_videoController!),
                )
              : const CircularProgressIndicator(color: AppColors.pinkBright),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.item.code,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w900,
                color: AppColors.pinkBright,
              ),
            ),
            Text(
              '${currentServer.name} • $_selectedQualityLabel${_usingProxy ? " (Proxy)" : ""}',
              style: const TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
            ),
          ],
        ),
        actions: [
          if (_resolvedDirectUrl != null) ...[
            if (_qualities.isNotEmpty)
              IconButton(
                tooltip: 'Calidad ($_selectedQualityLabel)',
                onPressed: _openQualityPicker,
                icon: const Icon(Icons.high_quality_rounded, color: AppColors.orange),
              ),
            if (_subtitles.isNotEmpty)
              IconButton(
                tooltip: 'Subtítulos',
                onPressed: _openSubtitlePicker,
                icon: Icon(
                  Icons.subtitles_rounded,
                  color: _selectedSubLabel != null ? AppColors.pinkBright : Colors.white,
                ),
              ),
            IconButton(
              tooltip: 'Ventana flotante (PiP)',
              onPressed: _enterPiP,
              icon: const Icon(Icons.picture_in_picture_alt_rounded),
            ),
            IconButton(
              tooltip: 'Enviar a TV (DLNA)',
              onPressed: _openDlnaCast,
              icon: const Icon(Icons.cast_rounded),
            ),
            IconButton(
              tooltip: _usingProxy ? 'Usar CDN Directo' : 'Usar Proxy Raspberry',
              onPressed: () {
                final pos = _videoController?.value.position ?? Duration.zero;
                _loadServer(_selectedIndex, forceProxy: !_usingProxy, seekTo: pos);
              },
              icon: Icon(
                Icons.swap_horiz_rounded,
                color: _usingProxy ? AppColors.orange : Colors.white,
              ),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          // Server selector bar with live latency/status badges
          Container(
            width: double.infinity,
            color: AppColors.bg,
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(widget.streams.length, (i) {
                  final s = widget.streams[i];
                  final active = i == _selectedIndex;
                  final badge = _serverBadges[i];
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(
                        badge != null ? '${s.name} ($badge)' : s.name,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: active ? Colors.white : AppColors.textSecondary,
                        ),
                      ),
                      selected: active,
                      selectedColor: AppColors.pinkBright,
                      backgroundColor: AppColors.card,
                      onSelected: (_) {
                        if (i != _selectedIndex) {
                          _autoFallbackEnabled = false;
                          final pos = _videoController?.value.position ?? Duration.zero;
                          _resolvedDirectUrl = null;
                          _loadServer(i, seekTo: pos);
                        }
                      },
                    ),
                  );
                }),
              ),
            ),
          ),

          // Video Viewport with Gesture Controls (Double-tap seek + Brightness/Volume drag)
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onDoubleTapDown: (details) {
                    if (details.localPosition.dx < constraints.maxWidth / 2) {
                      _seekRelative(-10);
                    } else {
                      _seekRelative(10);
                    }
                  },
                  onVerticalDragUpdate: (details) =>
                      _handleVerticalDrag(details, constraints.maxWidth),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (_isLoading)
                        Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(color: AppColors.pinkBright),
                              const SizedBox(height: 18),
                              Text(
                                _statusText,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        )
                      else if (_errorText != null)
                        Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.error_outline_rounded,
                                  color: AppColors.pinkBright, size: 54),
                              const SizedBox(height: 14),
                              Text(
                                _errorText!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 14.5, height: 1.4),
                              ),
                              const SizedBox(height: 18),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                alignment: WrapAlignment.center,
                                children: [
                                  ElevatedButton.icon(
                                    onPressed: () =>
                                        _loadServer(_selectedIndex, forceProxy: !_usingProxy),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: AppColors.pinkBright,
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: const Icon(Icons.refresh_rounded),
                                    label: Text(
                                        _usingProxy ? 'Probar Directo' : 'Probar Proxy Pi'),
                                  ),
                                  if (_selectedIndex + 1 < widget.streams.length)
                                    ElevatedButton.icon(
                                      onPressed: () {
                                        _resolvedDirectUrl = null;
                                        _loadServer(_selectedIndex + 1);
                                      },
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppColors.card,
                                        foregroundColor: Colors.white,
                                      ),
                                      icon: const Icon(Icons.skip_next_rounded),
                                      label: Text(
                                          'Probar ${widget.streams[_selectedIndex + 1].name}'),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        )
                      else if (_chewieController != null)
                        Chewie(controller: _chewieController!),

                      // Subtitle overlay
                      if (_activeCaption.isNotEmpty)
                        Positioned(
                          bottom: 54,
                          left: 20,
                          right: 20,
                          child: IgnorePointer(
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  _activeCaption,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                      // Double-tap seek feedback pill
                      if (_seekFeedbackText != null)
                        IgnorePointer(
                          child: Container(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Text(
                              _seekFeedbackText!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),

                      // Brightness / Volume vertical drag HUD
                      if (_hudLabel != null && _hudValue != null)
                        IgnorePointer(
                          child: Container(
                            width: 155,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.78),
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(_hudIcon, color: AppColors.orange, size: 28),
                                const SizedBox(height: 6),
                                Text(
                                  '$_hudLabel ${(_hudValue! * 100).round()}%',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                LinearProgressIndicator(
                                  value: _hudValue,
                                  backgroundColor: Colors.white24,
                                  color: AppColors.pinkBright,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),

          // Bottom Controls & Info Bar
          Container(
            width: double.infinity,
            color: AppColors.bg,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Tip: Doble toque izq/der (±10s) • Desliza izq (brillo) / der (volumen)',
                  style: TextStyle(fontSize: 11, color: AppColors.textMuted),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  '[${widget.item.code}] ${widget.item.cleanTitle}',
                  maxLines: 2,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                if (_resolvedDirectUrl != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _openInExternalPlayer,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: AppColors.pink),
                          ),
                          icon: const Icon(Icons.play_circle_outline_rounded, size: 17),
                          label: const Text(
                            'Reproductor externo',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _copyStreamLink,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.orange,
                          side: const BorderSide(color: AppColors.orange),
                        ),
                        icon: const Icon(Icons.link_rounded, size: 17),
                        label: const Text(
                          'Copiar M3U8',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
