import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../theme/app_colors.dart';

// ---------------------------------------------------------------------------
// Optimized Cached Network Image with Referer + Guru Proxy Fallback
// ---------------------------------------------------------------------------
class JavNetworkImage extends StatefulWidget {
  final String imageUrl;
  final BoxFit fit;

  const JavNetworkImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.cover,
  });

  @override
  State<JavNetworkImage> createState() => _JavNetworkImageState();
}

class _JavNetworkImageState extends State<JavNetworkImage> {
  bool _useProxy = false;

  @override
  void didUpdateWidget(covariant JavNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _useProxy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = _useProxy ? GuruApiService.proxyImageUrl(widget.imageUrl) : widget.imageUrl;
    return CachedNetworkImage(
      imageUrl: url,
      fit: widget.fit,
      fadeInDuration: const Duration(milliseconds: 220),
      httpHeaders: _useProxy
          ? null
          : const {
              'Referer': 'https://jav.guru/',
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 Chrome/126.0.0.0 Mobile Safari/537.36',
            },
      placeholder: (context, _) => const _ShimmerBox(),
      errorWidget: (context, _, _) {
        if (!_useProxy) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() => _useProxy = true);
          });
        }
        return Container(
          color: const Color(0xFF2A1E43),
          child: const Center(
            child: Icon(Icons.image_outlined, color: Colors.white38, size: 36),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Animated Shimmer Skeletons (List & 2-Column Grid)
// ---------------------------------------------------------------------------
class _ShimmerBox extends StatefulWidget {
  final BorderRadius? borderRadius;
  const _ShimmerBox({this.borderRadius});

  @override
  State<_ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<_ShimmerBox> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1250),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final slide = (_ctrl.value * 2.0) - 1.0;
        return Container(
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius,
            gradient: LinearGradient(
              begin: Alignment(slide - 1.0, -0.3),
              end: Alignment(slide + 1.0, 0.3),
              colors: const [
                Color(0xFF201734),
                Color(0xFF332554),
                Color(0xFF201734),
              ],
            ),
          ),
        );
      },
    );
  }
}

class ShimmerCardSkeleton extends StatelessWidget {
  final bool isGrid;
  const ShimmerCardSkeleton({super.key, this.isGrid = false});

  @override
  Widget build(BuildContext context) {
    if (isGrid) {
      return Container(
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(18),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AspectRatio(aspectRatio: 16 / 11, child: _ShimmerBox()),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    height: 14,
                    width: double.infinity,
                    child: _ShimmerBox(borderRadius: BorderRadius.circular(6)),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 12,
                    width: 85,
                    child: _ShimmerBox(borderRadius: BorderRadius.circular(6)),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(24),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AspectRatio(aspectRatio: 16 / 10, child: _ShimmerBox()),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 16,
                  width: double.infinity,
                  child: _ShimmerBox(borderRadius: BorderRadius.circular(8)),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 14,
                  width: 180,
                  child: _ShimmerBox(borderRadius: BorderRadius.circular(7)),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    for (int i = 0; i < 3; i++) ...[
                      Expanded(
                        child: SizedBox(
                          height: 36,
                          child: _ShimmerBox(borderRadius: BorderRadius.circular(18)),
                        ),
                      ),
                      if (i < 2) const SizedBox(width: 8),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Gradient Text Widget
// ---------------------------------------------------------------------------
class GradientText extends StatelessWidget {
  final String text;
  final TextStyle style;
  final Gradient gradient;

  const GradientText(
    this.text, {
    super.key,
    required this.gradient,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => gradient.createShader(
        Rect.fromLTWH(0, 0, bounds.width, bounds.height),
      ),
      child: Text(text, style: style),
    );
  }
}

// ---------------------------------------------------------------------------
// 12-Scallop Wavy Starburst Badge Widget
// ---------------------------------------------------------------------------
class ScallopBadge extends StatelessWidget {
  final double size;
  final Color? color;
  final Gradient? gradient;
  final Widget child;

  const ScallopBadge({
    super.key,
    required this.size,
    this.color,
    this.gradient,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ScallopBadgePainter(color: color, gradient: gradient),
        child: Center(child: child),
      ),
    );
  }
}

class _ScallopBadgePainter extends CustomPainter {
  final Color? color;
  final Gradient? gradient;

  _ScallopBadgePainter({this.color, this.gradient});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height / 2;
    final baseR = size.width * 0.455;
    final amp = size.width * 0.038;
    const int lobes = 12;
    const int steps = 180;

    final path = Path();
    for (int i = 0; i <= steps; i++) {
      final theta = (i / steps) * 2 * math.pi;
      final r = baseR + amp * math.cos(lobes * theta);
      final x = cx + r * math.cos(theta);
      final y = cy + r * math.sin(theta);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    path.close();

    final paint = Paint()..style = PaintingStyle.fill;
    if (gradient != null) {
      paint.shader = gradient!.createShader(Offset.zero & size);
    } else {
      paint.color = color ?? AppColors.pink;
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ScallopBadgePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.gradient != gradient;
}

// ---------------------------------------------------------------------------
// Synthwave Sunset Hero Header Painter
// ---------------------------------------------------------------------------
class SynthwaveHeaderPainter extends CustomPainter {
  const SynthwaveHeaderPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFF4A1F6E),
          Color(0xFF2B1345),
          Color(0xFF110A1D),
        ],
        stops: [0.0, 0.65, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, bgPaint);

    final sunCenter = Offset(size.width * 0.78, size.height * 0.34);
    final sunRadius = size.width * 0.25;

    final glowPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFFFF7D54).withValues(alpha: 0.35),
          const Color(0xFFFF4F8B).withValues(alpha: 0.12),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: sunCenter, radius: sunRadius * 1.65));
    canvas.drawCircle(sunCenter, sunRadius * 1.65, glowPaint);

    canvas.save();
    final sunPath = Path()
      ..addOval(Rect.fromCircle(center: sunCenter, radius: sunRadius));
    canvas.clipPath(sunPath);

    final sunRect = Rect.fromCircle(center: sunCenter, radius: sunRadius);
    final sunPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFFFFC24B),
          Color(0xFFFF8853),
          Color(0xFFFF4D88),
        ],
      ).createShader(sunRect);
    canvas.drawCircle(sunCenter, sunRadius, sunPaint);

    final stripePaint = Paint()..color = const Color(0xFF281538);
    final stripeOffsets = [0.05, 0.23, 0.41, 0.59, 0.77];
    final stripeHeights = [0.04, 0.055, 0.075, 0.095, 0.115];
    for (int i = 0; i < stripeOffsets.length; i++) {
      final y = sunCenter.dy + sunRadius * stripeOffsets[i];
      final h = sunRadius * stripeHeights[i];
      canvas.drawRect(
        Rect.fromLTWH(sunCenter.dx - sunRadius, y, sunRadius * 2, h),
        stripePaint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ---------------------------------------------------------------------------
// Shared Pagination Bar
// ---------------------------------------------------------------------------
class PaginationBar extends StatelessWidget {
  final int currentPage;
  final int totalPages;
  final ValueChanged<int> onPageSelected;
  final VoidCallback onJumpTap;

  const PaginationBar({
    super.key,
    required this.currentPage,
    required this.totalPages,
    required this.onPageSelected,
    required this.onJumpTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          ElevatedButton.icon(
            onPressed: currentPage > 1 ? () => onPageSelected(currentPage - 1) : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.pinkBright,
              disabledBackgroundColor: Colors.white10,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
            icon: const Icon(Icons.chevron_left_rounded, size: 20),
            label: const Text('Anterior', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
          GestureDetector(
            onTap: onJumpTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.bg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.orange.withValues(alpha: 0.5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$currentPage / $totalPages',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 5),
                  const Icon(Icons.edit_location_alt_rounded,
                      size: 15, color: AppColors.orange),
                ],
              ),
            ),
          ),
          ElevatedButton.icon(
            onPressed: currentPage < totalPages ? () => onPageSelected(currentPage + 1) : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.pinkBright,
              disabledBackgroundColor: Colors.white10,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            ),
            icon: const Icon(Icons.chevron_right_rounded, size: 20),
            label: const Text('Siguiente', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ],
      ),
    );
  }
}
