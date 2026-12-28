import 'package:flutter/material.dart';
import '../models/jav_item.dart';
import '../theme/app_colors.dart';
import 'common_widgets.dart';

class JavCard extends StatelessWidget {
  final JavItem item;
  final bool isGrid;
  final String heroScope;
  final VoidCallback onTap;
  final void Function(WatchStatus newStatus, {bool? favorite}) onUpdateStatus;

  const JavCard({
    super.key,
    required this.item,
    required this.isGrid,
    required this.heroScope,
    required this.onTap,
    required this.onUpdateStatus,
  });

  @override
  Widget build(BuildContext context) {
    final imageUrl = item.bestImage;
    final heroTag = '${heroScope}_${item.code}_${item.postId}';

    if (isGrid) {
      return _buildGridCard(imageUrl, heroTag);
    }
    return _buildListCard(imageUrl, heroTag);
  }

  Widget _buildGridCard(String? imageUrl, String heroTag) {
    final progress = item.watchProgress;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: item.status != WatchStatus.none
                ? item.status.color.withValues(alpha: 0.7)
                : (item.isFavorite
                    ? AppColors.pink.withValues(alpha: 0.5)
                    : Colors.white.withValues(alpha: 0.06)),
            width: 1.2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                Hero(
                  tag: heroTag,
                  child: AspectRatio(
                    aspectRatio: 16 / 11,
                    child: imageUrl != null && imageUrl.isNotEmpty
                        ? JavNetworkImage(imageUrl: imageUrl)
                        : Container(
                            color: AppColors.cardElevated,
                            child: const Center(
                              child: Icon(Icons.movie_creation_outlined,
                                  size: 32, color: Colors.white38),
                            ),
                          ),
                  ),
                ),
                Positioned(
                  top: 7,
                  left: 7,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                    decoration: BoxDecoration(
                      gradient: AppColors.badgeGradient,
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 5, offset: Offset(0, 1)),
                      ],
                    ),
                    child: Text(
                      item.code,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 6,
                  right: 6,
                  child: GestureDetector(
                    onTap: () => onUpdateStatus(item.status, favorite: !item.isFavorite),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        shape: BoxShape.circle,
                      ),
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        child: Icon(
                          item.isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          key: ValueKey(item.isFavorite),
                          color: item.isFavorite ? AppColors.pinkBright : Colors.white,
                          size: 17,
                        ),
                      ),
                    ),
                  ),
                ),
                if (item.status != WatchStatus.none)
                  Positioned(
                    bottom: progress > 0.02 ? 7 : 6,
                    left: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: item.status.color.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        item.status.label,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                if (item.rating > 0)
                  Positioned(
                    bottom: progress > 0.02 ? 7 : 6,
                    right: 7,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star_rounded, size: 12, color: Colors.amber),
                          const SizedBox(width: 2),
                          Text(
                            '${item.rating}',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (progress > 0.02)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 3.5,
                      backgroundColor: Colors.black54,
                      color: AppColors.pinkBright,
                    ),
                  ),
              ],
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.cleanTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        height: 1.24,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        if (item.actress.isNotEmpty)
                          Expanded(
                            child: Text(
                              item.actress.first,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppColors.orange,
                              ),
                            ),
                          )
                        else if (item.date != null || item.releaseDate != null)
                          Expanded(
                            child: Text(
                              item.releaseDate ?? item.date ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                        if (item.notes.trim().isNotEmpty)
                          const Icon(Icons.sticky_note_2_rounded,
                              size: 13, color: AppColors.pink),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildListCard(String? imageUrl, String heroTag) {
    final progress = item.watchProgress;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(
            color: item.status != WatchStatus.none
                ? item.status.color.withValues(alpha: 0.65)
                : (item.isFavorite
                    ? AppColors.pink.withValues(alpha: 0.45)
                    : Colors.white.withValues(alpha: 0.05)),
            width: 1.2,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                Hero(
                  tag: heroTag,
                  child: AspectRatio(
                    aspectRatio: 16 / 10,
                    child: imageUrl != null && imageUrl.isNotEmpty
                        ? JavNetworkImage(imageUrl: imageUrl)
                        : Container(
                            color: AppColors.cardElevated,
                            child: const Center(
                              child: Icon(Icons.movie_creation_outlined,
                                  size: 48, color: Colors.white38),
                            ),
                          ),
                  ),
                ),
                Positioned(
                  top: 12,
                  left: 12,
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          gradient: AppColors.badgeGradient,
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: const [
                            BoxShadow(
                                color: Colors.black45, blurRadius: 8, offset: Offset(0, 2)),
                          ],
                        ),
                        child: Text(
                          item.code,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                      if (item.status != WatchStatus.none) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                          decoration: BoxDecoration(
                            color: item.status.color.withValues(alpha: 0.94),
                            borderRadius: BorderRadius.circular(12),
                            boxShadow: const [
                              BoxShadow(
                                  color: Colors.black45, blurRadius: 6, offset: Offset(0, 2)),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(item.status.icon, size: 13.5, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(
                                item.status.label,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Positioned(
                  top: 10,
                  right: 10,
                  child: GestureDetector(
                    onTap: () => onUpdateStatus(item.status, favorite: !item.isFavorite),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.55),
                        shape: BoxShape.circle,
                      ),
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 180),
                        child: Icon(
                          item.isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                          key: ValueKey(item.isFavorite),
                          color: item.isFavorite ? AppColors.pinkBright : Colors.white,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ),
                if (item.rating > 0)
                  Positioned(
                    bottom: progress > 0.02 ? 12 : 10,
                    left: 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (int s = 1; s <= 5; s++)
                            Icon(
                              s <= item.rating ? Icons.star_rounded : Icons.star_border_rounded,
                              size: 13.5,
                              color: s <= item.rating ? Colors.amber : Colors.white38,
                            ),
                        ],
                      ),
                    ),
                  ),
                if (item.releaseDate != null || item.date != null)
                  Positioned(
                    bottom: progress > 0.02 ? 12 : 10,
                    right: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        item.releaseDate ?? item.date ?? '',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                if (progress > 0.02)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: Colors.black54,
                      color: AppColors.pinkBright,
                    ),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.cleanTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.28,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (item.actress.isNotEmpty)
                        _buildMetaPill(Icons.person_rounded, item.actress.join(', '),
                            color: const Color(0xFF39285C)),
                      if (item.maker != null && item.maker!.isNotEmpty)
                        _buildMetaPill(Icons.business_rounded, item.maker!),
                      if (item.views != null)
                        _buildMetaPill(Icons.visibility_rounded, '${item.views}'),
                      for (final tag in item.tags.take(3))
                        _buildMetaPill(Icons.sell_rounded, tag),
                    ],
                  ),
                  if (item.notes.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppColors.bg.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.sticky_note_2_rounded,
                              size: 14, color: AppColors.pinkBright),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.notes.trim(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textSecondary,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _buildStatusBtn(WatchStatus.pendiente),
                      const SizedBox(width: 8),
                      _buildStatusBtn(WatchStatus.viendo),
                      const SizedBox(width: 8),
                      _buildStatusBtn(WatchStatus.visto),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetaPill(IconData icon, String text, {Color? color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color ?? AppColors.cardElevated,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: AppColors.orange),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBtn(WatchStatus target) {
    final bool active = item.status == target;
    return Expanded(
      child: GestureDetector(
        onTap: () => onUpdateStatus(active ? WatchStatus.none : target),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 36,
          decoration: BoxDecoration(
            color: active ? target.color : AppColors.cardElevated,
            borderRadius: BorderRadius.circular(18),
          ),
          alignment: Alignment.center,
          child: Text(
            target.label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: active ? Colors.white : AppColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
