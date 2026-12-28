import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import '../models/jav_item.dart';
import '../services/api_service.dart';
import '../theme/app_colors.dart';

const MethodChannel _mediaChannel = MethodChannel('com.kyouma.kyoucodej/media');

class CoverViewerScreen extends StatefulWidget {
  final JavItem item;
  final int initialIndex;
  final String? heroTag;

  const CoverViewerScreen({
    super.key,
    required this.item,
    this.initialIndex = 0,
    this.heroTag,
  });

  @override
  State<CoverViewerScreen> createState() => _CoverViewerScreenState();
}

class _CoverViewerScreenState extends State<CoverViewerScreen> {
  late final List<String> _images;
  late int _currentIndex;
  late final PageController _pageController;
  final Set<int> _proxyIndices = {};
  bool _isDownloading = false;

  @override
  void initState() {
    super.initState();
    final set = <String>{};
    final mainCover = widget.item.highResCoverUrl ?? widget.item.bestImage;
    if (mainCover != null && mainCover.isNotEmpty) set.add(mainCover);
    for (final s in widget.item.screenshots) {
      if (s.isNotEmpty) set.add(s);
    }
    _images = set.toList();
    _currentIndex = widget.initialIndex.clamp(0, (_images.length - 1).clamp(0, 999));
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _downloadCurrentImage() async {
    if (_isDownloading || _images.isEmpty) return;
    final rawUrl = _images[_currentIndex];
    setState(() => _isDownloading = true);

    try {
      Uint8List? bytes;
      try {
        final r = await http.get(
          Uri.parse(rawUrl),
          headers: const {
            'Referer': 'https://jav.guru/',
            'User-Agent':
                'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
          },
        ).timeout(const Duration(seconds: 18));
        if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) bytes = r.bodyBytes;
      } catch (_) {}

      if (bytes == null) {
        final proxyUrl = GuruApiService.proxyImageUrl(rawUrl);
        final r2 = await http.get(Uri.parse(proxyUrl)).timeout(const Duration(seconds: 20));
        if (r2.statusCode == 200 && r2.bodyBytes.isNotEmpty) bytes = r2.bodyBytes;
      }

      if (bytes == null) throw Exception('No se pudo descargar la imagen');

      final cleanCode = widget.item.code.replaceAll(RegExp(r'[^A-Za-z0-9\-_]'), '_');
      final suffix = _currentIndex == 0 ? 'cover' : 'shot_$_currentIndex';
      final filename = 'KyouCodeJ_${cleanCode}_$suffix.jpg';

      final savedLocation = await _mediaChannel.invokeMethod<String>('saveImageToGallery', {
        'bytes': bytes,
        'filename': filename,
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.statusVisto,
          behavior: SnackBarBehavior.floating,
          content: Text(
            'Guardada en: ${savedLocation ?? filename}',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
          content: Text('Error al guardar: $e'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: AppColors.bg,
        foregroundColor: Colors.white,
        title: SelectableText(
          _images.length > 1
              ? '${widget.item.code} • ${_currentIndex + 1}/${_images.length}'
              : '${widget.item.code} • Carátula HD',
          style: const TextStyle(
              fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white),
        ),
        actions: [
          IconButton(
            tooltip: 'Descargar imagen HD',
            onPressed: _isDownloading ? null : _downloadCurrentImage,
            icon: _isDownloading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.download_rounded),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _images.isEmpty
                ? const Center(
                    child: Icon(Icons.broken_image_outlined,
                        color: Colors.white38, size: 64),
                  )
                : PageView.builder(
                    controller: _pageController,
                    itemCount: _images.length,
                    onPageChanged: (i) => setState(() => _currentIndex = i),
                    itemBuilder: (context, idx) {
                      final useProxy = _proxyIndices.contains(idx);
                      final url = useProxy
                          ? GuruApiService.proxyImageUrl(_images[idx])
                          : _images[idx];
                      final imgWidget = InteractiveViewer(
                        minScale: 0.8,
                        maxScale: 5.0,
                        child: Center(
                          child: CachedNetworkImage(
                            imageUrl: url,
                            httpHeaders: useProxy
                                ? null
                                : const {
                                    'Referer': 'https://jav.guru/',
                                    'User-Agent':
                                        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
                                  },
                            fit: BoxFit.contain,
                            placeholder: (context, _) => const Center(
                              child: CircularProgressIndicator(color: AppColors.pinkBright),
                            ),
                            errorWidget: (context, _, _) {
                              if (!useProxy) {
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  if (mounted) setState(() => _proxyIndices.add(idx));
                                });
                              }
                              return const Icon(Icons.broken_image_outlined,
                                  color: Colors.white38, size: 64);
                            },
                          ),
                        ),
                      );
                      if (idx == 0 && widget.heroTag != null) {
                        return Hero(tag: widget.heroTag!, child: imgWidget);
                      }
                      return imgWidget;
                    },
                  ),
          ),
          Container(
            width: double.infinity,
            color: AppColors.bg,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
            child: SafeArea(
              top: false,
              child: SizedBox(
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: _isDownloading ? null : _downloadCurrentImage,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.pinkBright,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
                  ),
                  icon: _isDownloading
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child:
                              CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                        )
                      : const Icon(Icons.download_rounded),
                  label: Text(
                    _isDownloading ? 'Descargando imagen...' : 'Descargar carátula en HD',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
