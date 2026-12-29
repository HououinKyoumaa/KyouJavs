import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../models/jav_item.dart';
import '../services/api_service.dart';
import '../theme/app_colors.dart';
import '../widgets/common_widgets.dart';
import 'dlna_screen.dart';

const MethodChannel _mediaChannel = MethodChannel('com.kyouma.kyoucodej/media');
const MethodChannel _controlsChannel = MethodChannel('com.kyouma.kyoucodej/player_controls');
const MethodChannel _pipChannel = MethodChannel('com.kyouma.kyoucodej/pip');

enum _GestureMode { none, brightness, volume, pinch }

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
  final String? localFilePath;
  final void Function(
    int positionMs,
    int durationMs, {
    WatchStatus? autoStatus,
    String? serverName,
  })? onProgressUpdate;
  final void Function(JavItem relatedItem)? onSelectRelated;

  const NativeVideoPlayerScreen({
    super.key,
    required this.item,
    this.streams = const [],
    this.initialIndex = 0,
    this.localFilePath,
    this.onProgressUpdate,
    this.onSelectRelated,
  });

  @override
  State<NativeVideoPlayerScreen> createState() => _NativeVideoPlayerScreenState();
}

class _NativeVideoPlayerScreenState extends State<NativeVideoPlayerScreen>
    with WidgetsBindingObserver {
  static bool _globalPrefersProxy = false;

  bool get _isOffline =>
      widget.localFilePath != null && widget.localFilePath!.isNotEmpty;

  VideoPlayerController? _controller;
  late int _currentServerIndex;
  bool _isLoading = true;
  String _statusMessage = 'Iniciando reproducción...';
  String? _errorMessage;

  // Controls & Display state
  bool _showControls = true;
  Timer? _hideControlsTimer;
  bool _isLocked = false;
  bool _isInPiPMode = false;
  bool _usingProxy = false;
  double _playbackSpeed = 1.0;
  bool _isTemp2x = false;
  BoxFit _videoFit = BoxFit.contain;

  // Slider & Progress
  bool _isDraggingSlider = false;
  double _sliderValue = 0.0;
  Timer? _progressSaveTimer;
  Timer? _bufferingWatchdog;
  Duration? _pendingResumePosition;
  bool _markedWatching = false;
  bool _markedCompleted = false;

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
  final Map<int, String> _serverBadges = {};
  final Set<int> _triedIndices = {};

  // Gestures HUD state (KyouPelis-grade!)
  _GestureMode _gestureMode = _GestureMode.none;
  Offset _gestureStartPos = Offset.zero;
  double _brightnessLevel = 0.5;
  double _volumeLevel = 0.5;
  double _gestureStartValue = 0.5;
  bool _pinchAppliedInGesture = false;

  // Cumulative Double-Tap Seek HUD (+10s, +20s, +30s...)
  TapDownDetails? _lastDoubleTapDown;
  int _doubleTapAccumulatedSeconds = 0;
  bool _doubleTapIsForward = true;
  bool _showDoubleTapHud = false;
  Timer? _doubleTapHudTimer;

  // Transient feedback toast (fit / speed)
  String? _feedbackToast;
  Timer? _feedbackToastTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WakelockPlus.enable();

    _currentServerIndex = widget.initialIndex.clamp(
      0,
      widget.streams.isEmpty ? 0 : widget.streams.length - 1,
    );

    if (widget.item.lastPositionMs > 12000 &&
        (widget.item.durationMs == 0 ||
            widget.item.lastPositionMs < widget.item.durationMs - 15000)) {
      _pendingResumePosition = Duration(milliseconds: widget.item.lastPositionMs);
    }

    _pipChannel.setMethodCallHandler((call) async {
      if (call.method == 'onPiPModeChanged' && mounted) {
        final inPip = call.arguments == true;
        setState(() {
          _isInPiPMode = inPip;
          if (inPip) _showControls = false;
        });
      }
    });

    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);

    if (_isOffline) {
      _startOfflinePlayback();
    } else {
      _startAutoHopper();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _saveProgress();
      if (!_isInPiPMode && _controller != null && _controller!.value.isPlaying) {
        _controller!.pause();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (mounted) {
        setState(() => _isInPiPMode = false);
      }
    }
  }

  @override
  void dispose() {
    _saveProgress();
    WidgetsBinding.instance.removeObserver(this);
    _pipChannel.setMethodCallHandler(null);
    _controlsChannel.invokeMethod('resetBrightness').catchError((_) {});
    WakelockPlus.disable();
    _hideControlsTimer?.cancel();
    _progressSaveTimer?.cancel();
    _bufferingWatchdog?.cancel();
    _doubleTapHudTimer?.cancel();
    _feedbackToastTimer?.cancel();

    _controller?.removeListener(_videoListener);
    _controller?.pause();
    _controller?.dispose();
    _controller = null;

    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _showTransientFeedback(String text) {
    _feedbackToastTimer?.cancel();
    setState(() => _feedbackToast = text);
    _feedbackToastTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _feedbackToast = null);
    });
  }

  void _videoListener() {
    if (!mounted || _controller == null || !_controller!.value.isInitialized) return;

    if (_controller!.value.hasError) {
      _bufferingWatchdog?.cancel();
      _bufferingWatchdog = null;
      if (_isOffline) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'Error al reproducir el archivo descargado.';
        });
        return;
      }
      _serverBadges[_currentServerIndex] = '✗';
      final next = _nextUntriedIndex(_currentServerIndex);
      if (next != null) {
        _attemptServer(next, useProxy: _globalPrefersProxy, triedAlternate: false);
      }
      return;
    }

    final pos = _controller!.value.position;

    if (!_isDraggingSlider) {
      setState(() => _sliderValue = pos.inSeconds.toDouble());
    }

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

    // Periodic progress persistence every 8 seconds
    if (_progressSaveTimer == null || !_progressSaveTimer!.isActive) {
      _progressSaveTimer = Timer(const Duration(seconds: 8), _saveProgress);
    }

    // Buffering watchdog (45s stalled at 0s -> failover automatically!)
    if (!_isOffline && _controller!.value.isBuffering && pos == Duration.zero) {
      _bufferingWatchdog ??= Timer(const Duration(seconds: 45), () {
        if (!mounted || _controller == null) return;
        if (_controller!.value.isBuffering && _controller!.value.position == Duration.zero) {
          final next = _nextUntriedIndex(_currentServerIndex);
          if (next != null) {
            _attemptServer(next, useProxy: _globalPrefersProxy, triedAlternate: false);
          }
        }
      });
    } else {
      _bufferingWatchdog?.cancel();
      _bufferingWatchdog = null;
    }
  }

  void _saveProgress() {
    final vc = _controller;
    if (vc == null || !vc.value.isInitialized) return;
    final posMs = vc.value.position.inMilliseconds;
    final durMs = vc.value.duration.inMilliseconds;
    if (durMs <= 0) return;

    final ratio = posMs / durMs;
    WatchStatus? autoStatus;
    if (!_markedCompleted && ratio >= 0.90) {
      _markedCompleted = true;
      autoStatus = WatchStatus.visto;
    } else if (!_markedWatching &&
        posMs > 8000 &&
        widget.item.status != WatchStatus.visto) {
      _markedWatching = true;
      autoStatus = WatchStatus.viendo;
    }

    final srvName = (!_isOffline &&
            widget.streams.isNotEmpty &&
            _currentServerIndex < widget.streams.length)
        ? widget.streams[_currentServerIndex].name
        : null;

    widget.item.lastPositionMs = posMs;
    widget.item.durationMs = durMs;
    if (srvName != null) widget.item.lastServerName = srvName;

    widget.onProgressUpdate?.call(
      posMs,
      durMs,
      autoStatus: autoStatus,
      serverName: srvName,
    );
  }

  Future<void> _startOfflinePlayback() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _statusMessage = 'Abriendo descarga offline...';
    });

    try {
      final f = File(widget.localFilePath!);
      if (!await f.exists()) {
        throw Exception('El archivo descargado ya no existe en el almacenamiento.');
      }

      if (_controller != null) {
        _controller!.removeListener(_videoListener);
        await _controller!.pause();
        await _controller!.dispose();
        _controller = null;
      }

      final newController = VideoPlayerController.file(
        f,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
      );
      await newController.initialize().timeout(const Duration(seconds: 15));

      if (!mounted) {
        newController.dispose();
        return;
      }

      _controller = newController;
      _controller!.addListener(_videoListener);
      await _controller!.setPlaybackSpeed(_playbackSpeed);
      await _controller!.play();

      final seekTo = _pendingResumePosition;
      if (seekTo != null &&
          seekTo > Duration.zero &&
          seekTo < _controller!.value.duration) {
        await _controller!.seekTo(seekTo);
      }
      _pendingResumePosition = null;

      if (!mounted) return;
      setState(() => _isLoading = false);
      _startHideTimer();
      _saveProgress();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _startAutoHopper() {
    if (widget.streams.isEmpty) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'No hay servidores disponibles para este título.';
      });
      return;
    }
    _triedIndices.clear();
    _attemptServer(_currentServerIndex, useProxy: _globalPrefersProxy, triedAlternate: false);
  }

  int? _nextUntriedIndex(int from) {
    for (int offset = 1; offset < widget.streams.length; offset++) {
      final candidate = (from + offset) % widget.streams.length;
      if (!_triedIndices.contains(candidate)) return candidate;
    }
    return null;
  }

  Future<void> _attemptServer(
    int index, {
    bool useProxy = false,
    bool triedAlternate = false,
    String? overrideUrl,
    String? overrideQualityLabel,
  }) async {
    if (!mounted) return;
    _bufferingWatchdog?.cancel();
    _bufferingWatchdog = null;

    if (index < 0 || index >= widget.streams.length) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'No se pudo reproducir en ningún servidor disponible.';
      });
      return;
    }

    final server = widget.streams[index];
    _triedIndices.add(index);

    if (_controller != null) {
      if (_controller!.value.isInitialized && _controller!.value.position.inSeconds > 5) {
        _pendingResumePosition = _controller!.value.position;
      }
      _controller!.removeListener(_videoListener);
      await _controller!.pause();
      await _controller!.dispose();
      _controller = null;
    }

    setState(() {
      _isLoading = true;
      _currentServerIndex = index;
      _usingProxy = useProxy;
      _errorMessage = null;
      if (overrideQualityLabel != null) {
        _selectedQualityLabel = overrideQualityLabel;
      } else if (overrideUrl == null) {
        _selectedQualityLabel = 'Auto';
      }
      _statusMessage = useProxy
          ? 'Conectando a ${server.name} [Proxy Raspberry Pi]...'
          : 'Extrayendo stream directo de ${server.name}...';
    });

    try {
      if (overrideUrl == null && (!triedAlternate || _resolvedDirectUrl == null)) {
        final resolved = await GuruApiService.resolveStream(
          iframeUrl: server.iframeUrl,
          postUrl: widget.item.url,
        );
        if (resolved['ok'] != true || resolved['stream_url'] == null) {
          _serverBadges[index] = '✗';
          throw Exception(resolved['error'] ?? 'No se pudo resolver ${server.name}');
        }

        final latency = resolved['latency_ms'];
        _serverBadges[index] = latency is int ? '✓ ${latency}ms' : '✓';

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
          ((useProxy && _resolvedProxyUrl != null && _resolvedProxyUrl!.isNotEmpty)
              ? _resolvedProxyUrl!
              : (_resolvedDirectUrl ?? ''));

      if (targetUrl.isEmpty) {
        throw Exception('URL de stream vacía');
      }

      if (!mounted) return;
      setState(() => _statusMessage = 'Cargando video en ${server.name}...');

      final isHls = targetUrl.contains('.m3u8') || targetUrl.contains('/stream/m3u8');
      final newController = VideoPlayerController.networkUrl(
        Uri.parse(targetUrl),
        formatHint: isHls ? VideoFormat.hls : VideoFormat.other,
        videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        httpHeaders: useProxy ? const {} : _resolvedHeaders,
      );

      await newController.initialize().timeout(const Duration(seconds: 26));

      if (!mounted) {
        newController.dispose();
        return;
      }

      if (useProxy) _globalPrefersProxy = true;

      _controller = newController;
      _controller!.addListener(_videoListener);
      await _controller!.setPlaybackSpeed(_playbackSpeed);
      await _controller!.play();

      final seekTo = _pendingResumePosition;
      if (seekTo != null &&
          seekTo > Duration.zero &&
          seekTo < _controller!.value.duration) {
        await _controller!.seekTo(seekTo);
      }
      _pendingResumePosition = null;

      if (!mounted) return;
      setState(() => _isLoading = false);
      _startHideTimer();
      _saveProgress();

      if (_subtitles.isNotEmpty && _selectedSubLabel == null) {
        _loadSubtitle(_subtitles.first);
      }
    } catch (e) {
      if (!mounted) return;
      // 1. Try alternate Direct <-> Proxy on same server first
      if (!triedAlternate && overrideUrl == null) {
        if (!useProxy && _resolvedProxyUrl != null && _resolvedProxyUrl!.isNotEmpty) {
          _attemptServer(index, useProxy: true, triedAlternate: true);
          return;
        } else if (useProxy && _resolvedDirectUrl != null && _resolvedDirectUrl!.isNotEmpty) {
          _attemptServer(index, useProxy: false, triedAlternate: true);
          return;
        }
      }

      _serverBadges[index] = '✗';

      // 2. Auto-hop to next untried server!
      if (overrideUrl == null) {
        final next = _nextUntriedIndex(index);
        if (next != null) {
          _resolvedDirectUrl = null;
          _attemptServer(next, useProxy: _globalPrefersProxy, triedAlternate: false);
          return;
        }
      }

      setState(() {
        _isLoading = false;
        _errorMessage =
            'No se pudo reproducir desde ${server.name}.\nPrueba seleccionar otro servidor o alternar Directo/Proxy.';
      });
    }
  }

  // ---- SUBTITLES PARSER ----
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
          final txt =
              lines.sublist(i + 1).join('\n').replaceAll(RegExp(r'<[^>]+>'), '').trim();
          if (txt.isNotEmpty) cues.add(_CaptionCue(start, end, txt));
          break;
        }
      }
    }
    return cues;
  }

  // ---- CONTROLS & UI TOGGLES ----
  void _startHideTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showControls = false);
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) _startHideTimer();
  }

  void _toggleLock() {
    setState(() {
      _isLocked = !_isLocked;
      _showControls = !_isLocked;
    });
    if (!_isLocked) _startHideTimer();
  }

  void _changeSpeed() {
    setState(() {
      if (_playbackSpeed == 1.0) {
        _playbackSpeed = 1.25;
      } else if (_playbackSpeed == 1.25) {
        _playbackSpeed = 1.5;
      } else if (_playbackSpeed == 1.5) {
        _playbackSpeed = 2.0;
      } else {
        _playbackSpeed = 1.0;
      }
      _controller?.setPlaybackSpeed(_playbackSpeed);
    });
    _showTransientFeedback('Velocidad: ${_playbackSpeed}x');
    _startHideTimer();
  }

  void _toggleFit() {
    setState(() {
      if (_videoFit == BoxFit.contain) {
        _videoFit = BoxFit.cover;
        _showTransientFeedback('Ajuste: Pantalla completa');
      } else if (_videoFit == BoxFit.cover) {
        _videoFit = BoxFit.fill;
        _showTransientFeedback('Ajuste: Estirado');
      } else {
        _videoFit = BoxFit.contain;
        _showTransientFeedback('Ajuste: Original');
      }
    });
    _startHideTimer();
  }

  IconData _getFitIcon() {
    if (_videoFit == BoxFit.contain) return Icons.aspect_ratio_rounded;
    if (_videoFit == BoxFit.cover) return Icons.crop_free_rounded;
    return Icons.settings_overscan_rounded;
  }

  void _toggleOrientation() {
    final orientation = MediaQuery.of(context).orientation;
    if (orientation == Orientation.landscape) {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    } else {
      SystemChrome.setPreferredOrientations(const [DeviceOrientation.landscapeLeft]);
    }
    _startHideTimer();
  }

  Future<void> _enterPiPMode() async {
    try {
      setState(() {
        _showControls = false;
        _isInPiPMode = true;
      });
      final ok = await _pipChannel.invokeMethod<bool>('enterPiP');
      if (ok != true && mounted) {
        setState(() => _isInPiPMode = false);
        _showTransientFeedback('PiP no soportado en este dispositivo');
      }
    } catch (_) {
      if (mounted) setState(() => _isInPiPMode = false);
    }
  }

  // ---- GESTURE HANDLERS (KyouPelis-grade) ----
  void _handleDoubleTap() {
    if (_isLocked || _isLoading || _controller == null || !_controller!.value.isInitialized) {
      return;
    }
    final details = _lastDoubleTapDown;
    if (details == null) return;
    final width = MediaQuery.of(context).size.width;
    final dx = details.localPosition.dx;

    if (dx < width * 0.38) {
      final target = _controller!.value.position - const Duration(seconds: 10);
      _controller!.seekTo(target < Duration.zero ? Duration.zero : target);
      _triggerDoubleTapHud(isForward: false);
    } else if (dx > width * 0.62) {
      final dur = _controller!.value.duration;
      final target = _controller!.value.position + const Duration(seconds: 10);
      _controller!.seekTo(target > dur ? dur : target);
      _triggerDoubleTapHud(isForward: true);
    } else {
      setState(() {
        _controller!.value.isPlaying ? _controller!.pause() : _controller!.play();
      });
    }
  }

  void _triggerDoubleTapHud({required bool isForward}) {
    _doubleTapHudTimer?.cancel();
    setState(() {
      if (_showDoubleTapHud && _doubleTapIsForward == isForward) {
        _doubleTapAccumulatedSeconds += 10;
      } else {
        _doubleTapIsForward = isForward;
        _doubleTapAccumulatedSeconds = 10;
        _showDoubleTapHud = true;
      }
    });
    _doubleTapHudTimer = Timer(const Duration(milliseconds: 750), () {
      if (mounted) {
        setState(() {
          _showDoubleTapHud = false;
          _doubleTapAccumulatedSeconds = 0;
        });
      }
    });
  }

  void _handleLongPressStart(LongPressStartDetails details) {
    if (_isLocked || _isLoading || _controller == null || !_controller!.value.isInitialized) {
      return;
    }
    if (!_controller!.value.isPlaying) return;
    setState(() => _isTemp2x = true);
    _controller!.setPlaybackSpeed(2.0);
  }

  void _handleLongPressEnd(LongPressEndDetails details) {
    if (!_isTemp2x) return;
    setState(() => _isTemp2x = false);
    _controller?.setPlaybackSpeed(_playbackSpeed);
  }

  Future<void> _handleScaleStart(ScaleStartDetails details) async {
    if (_isLocked || _isLoading) return;
    _gestureMode = _GestureMode.none;
    _gestureStartPos = details.localFocalPoint;
    _pinchAppliedInGesture = false;

    if (details.pointerCount >= 2) {
      _gestureMode = _GestureMode.pinch;
      return;
    }

    final width = MediaQuery.of(context).size.width;
    if (_gestureStartPos.dx < width / 2) {
      try {
        final b = await _controlsChannel.invokeMethod<double>('getBrightness');
        if (b != null) _brightnessLevel = b.clamp(0.01, 1.0);
      } catch (_) {}
      _gestureStartValue = _brightnessLevel;
    } else {
      try {
        final v = await _controlsChannel.invokeMethod<double>('getVolume');
        if (v != null) _volumeLevel = v.clamp(0.0, 1.0);
      } catch (_) {}
      _gestureStartValue = _volumeLevel;
    }
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    if (_isLocked || _isLoading) return;

    if (details.pointerCount >= 2) {
      _gestureMode = _GestureMode.pinch;
      if (!_pinchAppliedInGesture) {
        if (details.scale > 1.22 && _videoFit != BoxFit.cover) {
          _pinchAppliedInGesture = true;
          setState(() => _videoFit = BoxFit.cover);
          _showTransientFeedback('Ajuste: Pantalla completa');
        } else if (details.scale < 0.82 && _videoFit != BoxFit.contain) {
          _pinchAppliedInGesture = true;
          setState(() => _videoFit = BoxFit.contain);
          _showTransientFeedback('Ajuste: Original');
        }
      }
      return;
    }

    final delta = details.localFocalPoint - _gestureStartPos;
    if (_gestureMode == _GestureMode.none) {
      if (delta.dy.abs() > 14 && delta.dy.abs() > delta.dx.abs() * 1.3) {
        final width = MediaQuery.of(context).size.width;
        setState(() {
          _gestureMode = _gestureStartPos.dx < width / 2
              ? _GestureMode.brightness
              : _GestureMode.volume;
        });
      }
      return;
    }

    final height = MediaQuery.of(context).size.height;
    final sensitivity = (height * 0.65).clamp(160.0, 400.0);
    final change = -delta.dy / sensitivity;

    if (_gestureMode == _GestureMode.brightness) {
      final newVal = (_gestureStartValue + change).clamp(0.01, 1.0);
      setState(() => _brightnessLevel = newVal);
      _controlsChannel.invokeMethod('setBrightness', {'value': newVal}).catchError((_) {});
    } else if (_gestureMode == _GestureMode.volume) {
      final newVal = (_gestureStartValue + change).clamp(0.0, 1.0);
      setState(() => _volumeLevel = newVal);
      _controlsChannel.invokeMethod('setVolume', {'value': newVal}).catchError((_) {});
    }
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    if (_gestureMode != _GestureMode.none) {
      setState(() => _gestureMode = _GestureMode.none);
    }
  }

  // ---- UNIFIED CAST & EXTERNAL PLAYER MENU ----
  void _showCastMenu() {
    final directUrl = _resolvedDirectUrl ?? _resolvedProxyUrl;
    if (directUrl == null || directUrl.isEmpty) {
      _showTransientFeedback('Espera a que cargue el stream para transmitir');
      return;
    }
    _hideControlsTimer?.cancel();

    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Transmitir a TV / Reproductor Externo',
                style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w900),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.tv_rounded, color: AppColors.pinkBright),
              title: const Text('Smart TV (DLNA + Proxy Local)',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              subtitle: const Text(
                'Envía directo a Samsung / LG con servicio en 2do plano',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => DlnaDevicesScreen(
                      videoUrl: directUrl,
                      title: '[${widget.item.code}] ${widget.item.cleanTitle}',
                      referer: _resolvedHeaders['Referer'] ?? 'https://jav.guru/',
                      userAgent: _resolvedHeaders['User-Agent'],
                    ),
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.rocket_launch_rounded, color: AppColors.orange),
              title: const Text('Web Video Caster',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              subtitle: const Text(
                'Chromecast, Fire TV, Roku o Smart TV mediante WVC',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await _mediaChannel.invokeMethod('openWebVideoCaster', {
                  'url': _usingProxy ? (_resolvedProxyUrl ?? directUrl) : directUrl,
                  'title': '[${widget.item.code}] ${widget.item.cleanTitle}',
                }).catchError((_) {});
              },
            ),
            ListTile(
              leading: const Icon(Icons.play_circle_outline_rounded, color: Colors.lightBlueAccent),
              title: const Text('Reproductor Externo (VLC / MX Player)',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              subtitle: const Text(
                'Abrir stream con cabeceras en una app externa',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              onTap: () async {
                Navigator.pop(ctx);
                await _mediaChannel.invokeMethod('openExternalPlayer', {
                  'url': _usingProxy ? (_resolvedProxyUrl ?? directUrl) : directUrl,
                  'title': '[${widget.item.code}] ${widget.item.cleanTitle}',
                  'referer': _resolvedHeaders['Referer'] ?? 'https://jav.guru/',
                  'userAgent': _resolvedHeaders['User-Agent'] ?? 'Mozilla/5.0',
                }).catchError((_) {});
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded, color: AppColors.textSecondary),
              title: const Text('Copiar enlace .m3u8 / .mp4',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: directUrl));
                _showTransientFeedback('Enlace M3U8/MP4 copiado');
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ).whenComplete(() {
      if (mounted) _startHideTimer();
    });
  }

  // ---- SERVERS, QUALITY & SUBTITLES MODAL ----
  void _showServersAndQualityModal() {
    _hideControlsTimer?.cancel();
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.dns_rounded, color: AppColors.pinkBright, size: 22),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Servidores, Calidad y Subtítulos',
                        style: TextStyle(
                            color: Colors.white, fontSize: 16.5, fontWeight: FontWeight.w900),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _attemptServer(
                          _currentServerIndex,
                          useProxy: !_usingProxy,
                          triedAlternate: true,
                        );
                      },
                      icon: Icon(Icons.swap_horiz_rounded,
                          size: 18, color: _usingProxy ? AppColors.orange : Colors.white70),
                      label: Text(
                        _usingProxy ? 'Modo Directo' : 'Modo Proxy Pi',
                        style: TextStyle(
                          color: _usingProxy ? AppColors.orange : Colors.white70,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Qualities
                if (_qualities.isNotEmpty) ...[
                  const Text(
                    'CALIDAD HLS',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.orange,
                        letterSpacing: 0.8),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Auto', style: TextStyle(fontWeight: FontWeight.w800)),
                        selected: _selectedQualityLabel == 'Auto',
                        selectedColor: AppColors.pinkBright,
                        backgroundColor: AppColors.card,
                        onSelected: (_) {
                          Navigator.pop(ctx);
                          final u = _usingProxy ? _resolvedProxyUrl : _resolvedDirectUrl;
                          if (u != null) {
                            _attemptServer(
                              _currentServerIndex,
                              useProxy: _usingProxy,
                              triedAlternate: true,
                              overrideUrl: u,
                              overrideQualityLabel: 'Auto',
                            );
                          }
                        },
                      ),
                      for (final q in _qualities)
                        ChoiceChip(
                          label:
                              Text(q.label, style: const TextStyle(fontWeight: FontWeight.w800)),
                          selected: _selectedQualityLabel == q.label,
                          selectedColor: AppColors.pinkBright,
                          backgroundColor: AppColors.card,
                          onSelected: (_) {
                            Navigator.pop(ctx);
                            final target =
                                (_usingProxy && q.proxyUrl != null) ? q.proxyUrl! : q.url;
                            _attemptServer(
                              _currentServerIndex,
                              useProxy: _usingProxy,
                              triedAlternate: true,
                              overrideUrl: target,
                              overrideQualityLabel: q.label,
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Subtitles
                if (_subtitles.isNotEmpty) ...[
                  const Text(
                    'SUBTÍTULOS',
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.orange,
                        letterSpacing: 0.8),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Desactivados',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                        selected: _selectedSubLabel == null,
                        selectedColor: AppColors.pinkBright,
                        backgroundColor: AppColors.card,
                        onSelected: (_) {
                          Navigator.pop(ctx);
                          _loadSubtitle(null);
                        },
                      ),
                      for (final sub in _subtitles)
                        ChoiceChip(
                          label: Text(sub.label,
                              style: const TextStyle(fontWeight: FontWeight.w800)),
                          selected: _selectedSubLabel == sub.label,
                          selectedColor: AppColors.pinkBright,
                          backgroundColor: AppColors.card,
                          onSelected: (_) {
                            Navigator.pop(ctx);
                            _loadSubtitle(sub);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],

                // Servers List
                const Text(
                  'SERVIDORES DE STREAMING',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.pink,
                      letterSpacing: 0.8),
                ),
                const SizedBox(height: 8),
                ...List.generate(widget.streams.length, (idx) {
                  final s = widget.streams[idx];
                  final selected = idx == _currentServerIndex;
                  final badge = _serverBadges[idx];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      tileColor: selected ? AppColors.cardElevated : AppColors.card,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: selected ? AppColors.pinkBright : Colors.white10,
                        ),
                      ),
                      leading: Icon(
                        selected ? Icons.check_circle_rounded : Icons.dns_outlined,
                        color: selected ? AppColors.pinkBright : Colors.white70,
                      ),
                      title: Text(
                        badge != null ? '${s.name}  ($badge)' : s.name,
                        style: TextStyle(
                          color: selected ? AppColors.pinkBright : Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      trailing: selected
                          ? const Text(
                              'ACTIVO',
                              style: TextStyle(
                                  color: AppColors.orange,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900),
                            )
                          : const Icon(Icons.play_arrow_rounded, color: Colors.white60),
                      onTap: () {
                        Navigator.pop(ctx);
                        _resolvedDirectUrl = null;
                        _triedIndices.remove(idx);
                        _attemptServer(idx, useProxy: _globalPrefersProxy, triedAlternate: false);
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      if (mounted) _startHideTimer();
    });
  }

  // ---- RELATED TITLES MODAL INSIDE PLAYER ----
  void _showRelatedModal() {
    if (widget.item.related.isEmpty || widget.onSelectRelated == null) return;
    _hideControlsTimer?.cancel();
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.bg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                child: Row(
                  children: [
                    const Icon(Icons.video_library_rounded,
                        color: AppColors.pinkBright, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        widget.item.actress.isNotEmpty
                            ? 'Más de ${widget.item.actress.first}'
                            : 'Títulos Relacionados',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white70),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                  itemCount: widget.item.related.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (c, idx) {
                    final rel = widget.item.related[idx];
                    return ListTile(
                      tileColor: AppColors.card,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 74,
                          height: 48,
                          child: rel.bestImage != null
                              ? JavNetworkImage(imageUrl: rel.bestImage!)
                              : Container(color: AppColors.cardElevated),
                        ),
                      ),
                      title: Text(
                        rel.code,
                        style: const TextStyle(
                            color: AppColors.pinkBright,
                            fontWeight: FontWeight.w900,
                            fontSize: 13),
                      ),
                      subtitle: Text(
                        rel.cleanTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 12.5),
                      ),
                      trailing: const Icon(Icons.play_arrow_rounded, color: AppColors.orange),
                      onTap: () {
                        Navigator.pop(ctx);
                        _saveProgress();
                        Navigator.pop(context);
                        widget.onSelectRelated!(rel);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      if (mounted) _startHideTimer();
    });
  }

  String _formatDuration(Duration duration) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = two(duration.inHours);
    final m = two(duration.inMinutes.remainder(60));
    final s = two(duration.inSeconds.remainder(60));
    return duration.inHours > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final isInitialized = _controller != null && _controller!.value.isInitialized;
    final isMidBuffering =
        !_isLoading && _errorMessage == null && isInitialized && _controller!.value.isBuffering;
    final totalDur = isInitialized ? _controller!.value.duration : Duration.zero;
    final maxDuration = totalDur.inSeconds.toDouble();
    final safeSliderValue = _sliderValue.clamp(0.0, maxDuration > 0 ? maxDuration : 0.0);
    final activeSrvName =
        (widget.streams.isNotEmpty && _currentServerIndex < widget.streams.length)
            ? widget.streams[_currentServerIndex].name
            : 'Servidores';

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        _saveProgress();
        _controller?.pause();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: (d) => _lastDoubleTapDown = d,
          onDoubleTap: _handleDoubleTap,
          onLongPressStart: _handleLongPressStart,
          onLongPressEnd: _handleLongPressEnd,
          onScaleStart: _handleScaleStart,
          onScaleUpdate: _handleScaleUpdate,
          onScaleEnd: _handleScaleEnd,
          child: Stack(
            children: [
              // 1. Fullscreen Video Surface with FittedBox (Original / Cover / Fill)
              Center(
                child: isInitialized
                    ? SizedBox.expand(
                        child: FittedBox(
                          fit: _videoFit,
                          child: SizedBox(
                            width: _controller!.value.size.width,
                            height: _controller!.value.size.height,
                            child: VideoPlayer(_controller!),
                          ),
                        ),
                      )
                    : Container(color: Colors.black),
              ),

              // 1a. Subtitles overlay
              if (_activeCaption.isNotEmpty && !_isInPiPMode)
                Positioned(
                  bottom: _showControls ? 105 : 28,
                  left: 24,
                  right: 24,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.74),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _activeCaption,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

              // 1b. Mid-playback buffering spinner
              if (isMidBuffering && !_isInPiPMode)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.62),
                      shape: BoxShape.circle,
                    ),
                    child: const SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(
                        color: AppColors.pinkBright,
                        strokeWidth: 3.2,
                      ),
                    ),
                  ),
                ),

              // 1c. Cumulative Double-Tap Seek HUD (-10s / +10s / +20s...)
              if (_showDoubleTapHud && !_isInPiPMode)
                Align(
                  alignment: _doubleTapIsForward
                      ? const Alignment(0.62, 0.0)
                      : const Alignment(-0.62, 0.0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(color: AppColors.pinkBright.withValues(alpha: 0.7)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _doubleTapIsForward
                              ? Icons.fast_forward_rounded
                              : Icons.fast_rewind_rounded,
                          color: AppColors.orange,
                          size: 26,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${_doubleTapIsForward ? '+' : '-'}${_doubleTapAccumulatedSeconds}s',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 1d. Long-press Temporary 2.0x Pill
              if (_isTemp2x && !_isInPiPMode)
                Positioned(
                  top: 24,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: AppColors.pinkBright, width: 1.3),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.fast_forward_rounded,
                              color: AppColors.pinkBright, size: 18),
                          SizedBox(width: 6),
                          Text(
                            '2.0x',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 1e. Brightness / Volume Swipe HUD
              if ((_gestureMode == _GestureMode.brightness ||
                      _gestureMode == _GestureMode.volume) &&
                  !_isInPiPMode)
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: AppColors.pink.withValues(alpha: 0.5)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _gestureMode == _GestureMode.brightness
                              ? Icons.brightness_6_rounded
                              : (_volumeLevel <= 0.01
                                  ? Icons.volume_off_rounded
                                  : Icons.volume_up_rounded),
                          color: AppColors.orange,
                          size: 24,
                        ),
                        const SizedBox(width: 12),
                        SizedBox(
                          width: 120,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: _gestureMode == _GestureMode.brightness
                                  ? _brightnessLevel
                                  : _volumeLevel,
                              backgroundColor: Colors.white24,
                              valueColor:
                                  const AlwaysStoppedAnimation(AppColors.pinkBright),
                              minHeight: 6,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 38,
                          child: Text(
                            '${((_gestureMode == _GestureMode.brightness ? _brightnessLevel : _volumeLevel) * 100).round()}%',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 1f. Transient Toast (Fit / Speed)
              if (_feedbackToast != null && !_isInPiPMode)
                Positioned(
                  top: 24,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: Text(
                        _feedbackToast!,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),

              // 2. Loading Overlay (with immediate Skip Server / Choose Server buttons!)
              if (_isLoading)
                Container(
                  color: Colors.black87,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(color: AppColors.pinkBright),
                          const SizedBox(height: 18),
                          Text(
                            _statusMessage,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 16),
                          if (widget.streams.length > 1) ...[
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: AppColors.pink),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20)),
                              ),
                              icon: const Icon(Icons.skip_next_rounded, size: 18),
                              label: const Text('Saltar al siguiente servidor',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                              onPressed: () {
                                _resolvedDirectUrl = null;
                                final next =
                                    (_currentServerIndex + 1) % widget.streams.length;
                                _triedIndices.remove(next);
                                _attemptServer(next,
                                    useProxy: _globalPrefersProxy, triedAlternate: false);
                              },
                            ),
                            const SizedBox(height: 6),
                            TextButton.icon(
                              style:
                                  TextButton.styleFrom(foregroundColor: AppColors.orange),
                              icon: const Icon(Icons.dns_rounded, size: 16),
                              label: const Text('Elegir otro servidor',
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                              onPressed: _showServersAndQualityModal,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),

              // 2b. Error Overlay
              if (!_isLoading && _errorMessage != null)
                Container(
                  color: Colors.black87,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              color: AppColors.pinkBright, size: 54),
                          const SizedBox(height: 14),
                          Text(
                            _errorMessage!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white, fontSize: 15),
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 12,
                            runSpacing: 10,
                            alignment: WrapAlignment.center,
                            children: [
                              ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.pinkBright,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(20)),
                                ),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Reintentar'),
                                onPressed: _isOffline ? _startOfflinePlayback : _startAutoHopper,
                              ),
                              if (!_isOffline)
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(color: AppColors.orange),
                                    shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(20)),
                                  ),
                                  icon: const Icon(Icons.dns_rounded),
                                  label: const Text('Elegir servidor'),
                                  onPressed: _showServersAndQualityModal,
                                ),
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Salir',
                                    style: TextStyle(color: Colors.white70)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 3. Screen Locked Pill + Unlock button
              if (_isLocked && _showControls && !_isInPiPMode)
                Positioned(
                  top: 22,
                  left: 22,
                  child: GestureDetector(
                    onTap: _toggleLock,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.78),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: AppColors.pinkBright),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.lock_rounded, color: AppColors.pinkBright, size: 20),
                          SizedBox(width: 8),
                          Text(
                            'Pantalla bloqueada • Toca para desbloquear',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // 4. Main Fullscreen Controls HUD
              if (!_isLocked && !_isLoading && _errorMessage == null && !_isInPiPMode)
                AnimatedOpacity(
                  opacity: _showControls ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 240),
                  child: IgnorePointer(
                    ignoring: !_showControls,
                    child: Container(
                      color: Colors.black.withValues(alpha: 0.52),
                      child: Stack(
                        children: [
                          // Top Bar
                          Positioned(
                            top: 14,
                            left: 12,
                            right: 12,
                            child: Row(
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.arrow_back_rounded,
                                      color: Colors.white),
                                  onPressed: () {
                                    _saveProgress();
                                    Navigator.pop(context);
                                  },
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.item.code,
                                        style: const TextStyle(
                                          color: AppColors.pinkBright,
                                          fontSize: 15,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      Text(
                                        widget.item.cleanTitle,
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                if (_isOffline)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF14532D).withValues(alpha: 0.9),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                          color: Colors.greenAccent.withValues(alpha: 0.6)),
                                    ),
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.offline_pin_rounded,
                                            color: Colors.greenAccent, size: 15),
                                        SizedBox(width: 5),
                                        Text(
                                          'OFFLINE',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 11,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  IconButton(
                                    icon: const Icon(Icons.cast_rounded, color: Colors.white),
                                    tooltip: 'Transmitir / Externo',
                                    onPressed: _showCastMenu,
                                  ),
                              ],
                            ),
                          ),

                          // Giant Floating Timestamp while dragging slider
                          if (_isDraggingSlider)
                            Align(
                              alignment: Alignment.center,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 78),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 18, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: Colors.black87,
                                    borderRadius: BorderRadius.circular(20),
                                    border:
                                        Border.all(color: AppColors.pinkBright, width: 1.5),
                                  ),
                                  child: Text(
                                    _formatDuration(
                                        Duration(seconds: safeSliderValue.toInt())),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 22,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ),
                            ),

                          // Center Big Controls (-10s | Play/Pause | +10s)
                          Center(
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                IconButton(
                                  iconSize: 48,
                                  icon: const Icon(Icons.replay_10_rounded,
                                      color: Colors.white),
                                  onPressed: () {
                                    if (_controller != null) {
                                      final t = _controller!.value.position -
                                          const Duration(seconds: 10);
                                      _controller!
                                          .seekTo(t < Duration.zero ? Duration.zero : t);
                                      _startHideTimer();
                                    }
                                  },
                                ),
                                const SizedBox(width: 34),
                                IconButton(
                                  iconSize: 74,
                                  icon: Icon(
                                    (_controller != null && _controller!.value.isPlaying)
                                        ? Icons.pause_circle_filled_rounded
                                        : Icons.play_circle_fill_rounded,
                                    color: Colors.white,
                                  ),
                                  onPressed: () {
                                    if (_controller != null) {
                                      setState(() {
                                        _controller!.value.isPlaying
                                            ? _controller!.pause()
                                            : _controller!.play();
                                      });
                                      _startHideTimer();
                                    }
                                  },
                                ),
                                const SizedBox(width: 34),
                                IconButton(
                                  iconSize: 48,
                                  icon: const Icon(Icons.forward_10_rounded,
                                      color: Colors.white),
                                  onPressed: () {
                                    if (_controller != null) {
                                      final dur = _controller!.value.duration;
                                      final t = _controller!.value.position +
                                          const Duration(seconds: 10);
                                      _controller!.seekTo(t > dur ? dur : t);
                                      _startHideTimer();
                                    }
                                  },
                                ),
                              ],
                            ),
                          ),

                          // Bottom Timeline + Action Bar
                          Positioned(
                            bottom: 10,
                            left: 12,
                            right: 12,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Text(
                                      _formatDuration(_isDraggingSlider
                                          ? Duration(seconds: safeSliderValue.toInt())
                                          : (_controller?.value.position ?? Duration.zero)),
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700),
                                    ),
                                    Expanded(
                                      child: SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          trackHeight: 3.6,
                                          thumbShape: const RoundSliderThumbShape(
                                              enabledThumbRadius: 7.5),
                                          overlayShape: const RoundSliderOverlayShape(
                                              overlayRadius: 18.0),
                                        ),
                                        child: Slider(
                                          activeColor: AppColors.pinkBright,
                                          thumbColor: AppColors.orange,
                                          inactiveColor: Colors.white30,
                                          value: safeSliderValue,
                                          min: 0,
                                          max: maxDuration > 0 ? maxDuration : 1.0,
                                          onChangeStart: (_) {
                                            setState(() => _isDraggingSlider = true);
                                            _hideControlsTimer?.cancel();
                                          },
                                          onChanged: (val) =>
                                              setState(() => _sliderValue = val),
                                          onChangeEnd: (val) {
                                            _controller
                                                ?.seekTo(Duration(seconds: val.toInt()));
                                            setState(() => _isDraggingSlider = false);
                                            _startHideTimer();
                                          },
                                        ),
                                      ),
                                    ),
                                    Text(
                                      _formatDuration(
                                          _controller?.value.duration ?? Duration.zero),
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w700),
                                    ),
                                  ],
                                ),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    // Left controls: Lock, Rotate, Speed
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          icon: const Icon(Icons.lock_open_rounded,
                                              color: Colors.white),
                                          tooltip: 'Bloquear pantalla',
                                          onPressed: _toggleLock,
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.screen_rotation_rounded,
                                              color: Colors.white),
                                          tooltip: 'Rotar pantalla',
                                          onPressed: _toggleOrientation,
                                        ),
                                        TextButton(
                                          onPressed: _changeSpeed,
                                          child: Text(
                                            '${_playbackSpeed}x',
                                            style: const TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 14),
                                          ),
                                        ),
                                      ],
                                    ),

                                    // Right controls: Related, Servers/Quality/Subs, PiP, Aspect Fit
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (widget.item.related.isNotEmpty &&
                                            widget.onSelectRelated != null) ...[
                                          InkWell(
                                            onTap: _showRelatedModal,
                                            borderRadius: BorderRadius.circular(16),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 10, vertical: 6),
                                              decoration: BoxDecoration(
                                                color: Colors.white12,
                                                borderRadius: BorderRadius.circular(16),
                                              ),
                                              child: const Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(Icons.video_library_rounded,
                                                      color: AppColors.orange, size: 16),
                                                  SizedBox(width: 5),
                                                  Text(
                                                    'Relacionados',
                                                    style: TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w700),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                        ],
                                        if (!_isOffline) ...[
                                          InkWell(
                                            onTap: _showServersAndQualityModal,
                                            borderRadius: BorderRadius.circular(16),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 10, vertical: 6),
                                              decoration: BoxDecoration(
                                                color: Colors.white12,
                                                borderRadius: BorderRadius.circular(16),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  const Icon(Icons.dns_rounded,
                                                      color: AppColors.pinkBright, size: 16),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    '$activeSrvName • $_selectedQualityLabel',
                                                    style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 12,
                                                        fontWeight: FontWeight.w800),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                        ],
                                        IconButton(
                                          icon: const Icon(
                                              Icons.picture_in_picture_alt_rounded,
                                              color: Colors.white),
                                          tooltip: 'Picture in Picture',
                                          onPressed: _enterPiPMode,
                                        ),
                                        IconButton(
                                          icon: Icon(_getFitIcon(), color: Colors.white),
                                          tooltip: 'Ajustar aspecto',
                                          onPressed: _toggleFit,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
