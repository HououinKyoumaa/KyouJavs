import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/jav_item.dart';
import '../services/api_service.dart';
import '../services/database_service.dart';
import '../services/download_manager.dart';
import '../theme/app_colors.dart';
import '../widgets/common_widgets.dart';
import 'cover_viewer_screen.dart';
import 'player_screen.dart';

String formatDurationMs(int ms) {
  final d = Duration(milliseconds: ms);
  final hours = d.inHours;
  final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mins:$secs';
  return '$mins:$secs';
}

int resolvePreferredServerIndex(
  List<StreamOption> streams, {
  String? preferredServer,
  String? lastServerName,
}) {
  if (streams.isEmpty) return 0;
  if (lastServerName != null && lastServerName.isNotEmpty) {
    final idx = streams.indexWhere(
      (s) => s.name.trim().toUpperCase() == lastServerName.trim().toUpperCase(),
    );
    if (idx >= 0) return idx;
  }
  if (preferredServer != null && preferredServer.isNotEmpty && preferredServer != 'AUTO') {
    final idx = streams.indexWhere(
      (s) => s.name.trim().toUpperCase().contains(preferredServer.trim().toUpperCase()),
    );
    if (idx >= 0) return idx;
  }
  return 0;
}

void showJavDetailSheet({
  required BuildContext rootContext,
  required JavItem item,
  required String heroTag,
  String? preferredServer,
  required Set<String> followedPaths,
  required Future<void> Function(FilterLink link, String type) onToggleFollow,
  required List<CustomListModel> customLists,
  required Map<int, Set<String>> customListMemberships,
  required Future<void> Function(int listId, JavItem item, bool include) onToggleCustomList,
  required Future<CustomListModel?> Function(String name) onCreateCustomList,
  required void Function(JavItem item, WatchStatus newStatus, {bool? favorite}) onUpdateStatus,
  required void Function(JavItem item, {int? rating, String? notes}) onUpdateMeta,
  required void Function(
    JavItem item,
    int posMs,
    int durMs, {
    WatchStatus? autoStatus,
    String? serverName,
  }) onUpdateProgress,
  required void Function(FilterLink link, String typeLabel) onApplyFilter,
  required void Function(JavItem relatedItem) onOpenRelated,
}) {
  bool isFetchingDetail = !item.detailsLoaded;

  showModalBottomSheet(
    context: rootContext,
    isScrollControlled: true,
    backgroundColor: AppColors.bg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (modalContext) {
      bool startedFetch = false;
      bool startedPreResolve = false;

      return StatefulBuilder(
        builder: (context, setModalState) {
          void triggerBackgroundPreResolve() {
            if (startedPreResolve || item.streams.isEmpty) return;
            startedPreResolve = true;
            final idx = resolvePreferredServerIndex(
              item.streams,
              preferredServer: preferredServer,
              lastServerName: item.lastServerName,
            );
            final target = item.streams[idx];
            GuruApiService.preResolveStream(
              iframeUrl: target.iframeUrl,
              postUrl: item.url,
            );
            // Poll once shortly to light up the "Listo" badge when pre-resolution finishes
            Future.delayed(const Duration(seconds: 3), () {
              if (context.mounted) setModalState(() {});
            });
            Future.delayed(const Duration(seconds: 7), () {
              if (context.mounted) setModalState(() {});
            });
          }

          if (!startedFetch && !item.detailsLoaded && item.url.isNotEmpty) {
            startedFetch = true;
            GuruApiService.fetchDetail(item.url).then((detailItem) {
              item.mergeDetails(detailItem);
              if (context.mounted) {
                setModalState(() => isFetchingDetail = false);
              }
              triggerBackgroundPreResolve();
            }).catchError((_) {
              if (context.mounted) {
                setModalState(() => isFetchingDetail = false);
              }
            });
          } else if (item.detailsLoaded && item.streams.isNotEmpty) {
            triggerBackgroundPreResolve();
          }

          void copyText(String val, String label) {
            Clipboard.setData(ClipboardData(text: val));
            ScaffoldMessenger.of(rootContext).showSnackBar(
              SnackBar(
                backgroundColor: AppColors.card,
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
                content: Text(
                  '$label copiado: $val',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                ),
              ),
            );
          }

          void launchOfflinePlayer(String localFilePath) {
            Navigator.push(
              rootContext,
              MaterialPageRoute(
                builder: (_) => NativeVideoPlayerScreen(
                  item: item,
                  localFilePath: localFilePath,
                  onProgressUpdate: (posMs, durMs, {autoStatus, serverName}) {
                    onUpdateProgress(
                      item,
                      posMs,
                      durMs,
                      autoStatus: autoStatus,
                      serverName: serverName,
                    );
                    if (context.mounted) setModalState(() {});
                  },
                  onSelectRelated: (rel) {
                    if (modalContext.mounted) Navigator.pop(modalContext);
                    onOpenRelated(rel);
                  },
                ),
              ),
            );
          }

          void openDownloadServerPicker() {
            if (item.streams.isEmpty) {
              ScaffoldMessenger.of(rootContext).showSnackBar(
                const SnackBar(
                  backgroundColor: AppColors.card,
                  behavior: SnackBarBehavior.floating,
                  content: Text('No hay servidores disponibles para descargar.'),
                ),
              );
              return;
            }
            if (item.streams.length == 1) {
              DownloadManager.instance.startDownload(
                item: item,
                streamOption: item.streams.first,
              );
              return;
            }
            final prefIdx = resolvePreferredServerIndex(
              item.streams,
              preferredServer: preferredServer,
              lastServerName: item.lastServerName,
            );
            showModalBottomSheet(
              context: rootContext,
              backgroundColor: AppColors.bg,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
              ),
              builder: (dlCtx) => SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 44,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            const Icon(Icons.download_for_offline_rounded,
                                color: AppColors.orange, size: 26),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Descargar Offline • ${item.code}',
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Elige el servidor desde el cual descargar el video al almacenamiento privado de KyouCodeJ:',
                          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                        ),
                        const SizedBox(height: 14),
                        ...List.generate(item.streams.length, (idx) {
                          final st = item.streams[idx];
                          final isPre = GuruApiService.isStreamPreResolved(st.iframeUrl);
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 9),
                            child: ListTile(
                              tileColor: AppColors.card,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16),
                                side: BorderSide(
                                  color: idx == prefIdx
                                      ? AppColors.orange.withValues(alpha: 0.65)
                                      : Colors.white10,
                                ),
                              ),
                              leading: const Icon(Icons.download_rounded,
                                  color: AppColors.orange),
                              title: Text(
                                st.name,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              subtitle: Text(
                                isPre
                                    ? '⚡ Pre-resuelto • Descarga rápida'
                                    : (idx == prefIdx
                                        ? 'Servidor recomendado'
                                        : 'Opción ${idx + 1}'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isPre
                                      ? Colors.greenAccent
                                      : AppColors.textSecondary,
                                ),
                              ),
                              trailing: const Icon(Icons.arrow_forward_ios_rounded,
                                  size: 15, color: Colors.white54),
                              onTap: () {
                                Navigator.pop(dlCtx);
                                DownloadManager.instance.startDownload(
                                  item: item,
                                  streamOption: st,
                                );
                              },
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }

          void openCollectionsPicker() {
            showModalBottomSheet(
              context: rootContext,
              backgroundColor: AppColors.bg,
              isScrollControlled: true,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
              ),
              builder: (colCtx) => StatefulBuilder(
                builder: (cCtx, setColState) {
                  final codeKey = item.code.toUpperCase();
                  return SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Center(
                            child: Container(
                              width: 44,
                              height: 5,
                              decoration: BoxDecoration(
                                color: Colors.white24,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              const Icon(Icons.collections_bookmark_rounded,
                                  color: AppColors.pinkBright, size: 24),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Colecciones • ${item.code}',
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: () {
                                  final nameCtrl = TextEditingController();
                                  showDialog(
                                    context: cCtx,
                                    builder: (dCtx) => AlertDialog(
                                      backgroundColor: AppColors.card,
                                      title: const Text('Nueva colección',
                                          style: TextStyle(color: Colors.white)),
                                      content: TextField(
                                        controller: nameCtrl,
                                        autofocus: true,
                                        style: const TextStyle(color: Colors.white),
                                        decoration: const InputDecoration(
                                          hintText: 'Ej. Favoritas 2026, Mejores 4K...',
                                          hintStyle:
                                              TextStyle(color: AppColors.textMuted),
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(dCtx),
                                          child: const Text('Cancelar'),
                                        ),
                                        ElevatedButton(
                                          onPressed: () async {
                                            final name = nameCtrl.text.trim();
                                            if (name.isEmpty) return;
                                            Navigator.pop(dCtx);
                                            final created =
                                                await onCreateCustomList(name);
                                            if (created != null) {
                                              await onToggleCustomList(
                                                  created.id, item, true);
                                              if (cCtx.mounted) setColState(() {});
                                              if (context.mounted) setModalState(() {});
                                            }
                                          },
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: AppColors.pinkBright,
                                            foregroundColor: Colors.white,
                                          ),
                                          child: const Text('Crear y agregar'),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.add_rounded,
                                    color: AppColors.orange, size: 18),
                                label: const Text(
                                  'Nueva',
                                  style: TextStyle(
                                      color: AppColors.orange,
                                      fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (customLists.isEmpty)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(18),
                              decoration: BoxDecoration(
                                color: AppColors.card,
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: const Text(
                                'Aún no tienes listas personalizadas.\nToca "+ Nueva" para crear tu primera colección.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: AppColors.textSecondary, fontSize: 13.5),
                              ),
                            )
                          else
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: MediaQuery.of(cCtx).size.height * 0.45,
                              ),
                              child: ListView.separated(
                                shrinkWrap: true,
                                itemCount: customLists.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 8),
                                itemBuilder: (_, idx) {
                                  final list = customLists[idx];
                                  final members =
                                      customListMemberships[list.id] ?? <String>{};
                                  final checked = members.contains(codeKey);
                                  return CheckboxListTile(
                                    value: checked,
                                    activeColor: AppColors.pinkBright,
                                    tileColor: AppColors.card,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(16),
                                      side: BorderSide(
                                        color: checked
                                            ? AppColors.pinkBright.withValues(alpha: 0.6)
                                            : Colors.white10,
                                      ),
                                    ),
                                    title: Text(
                                      list.name,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    subtitle: Text(
                                      '${members.length} ${members.length == 1 ? 'título' : 'títulos'}',
                                      style: const TextStyle(
                                          fontSize: 12, color: AppColors.textSecondary),
                                    ),
                                    onChanged: (val) async {
                                      await onToggleCustomList(
                                          list.id, item, val == true);
                                      if (cCtx.mounted) setColState(() {});
                                      if (context.mounted) setModalState(() {});
                                    },
                                  );
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            );
          }

          void launchPlayerAt(int index) {
            Navigator.push(
              rootContext,
              MaterialPageRoute(
                builder: (_) => NativeVideoPlayerScreen(
                  item: item,
                  streams: item.streams,
                  initialIndex: index,
                  onProgressUpdate: (posMs, durMs, {autoStatus, serverName}) {
                    onUpdateProgress(
                      item,
                      posMs,
                      durMs,
                      autoStatus: autoStatus,
                      serverName: serverName,
                    );
                    if (context.mounted) setModalState(() {});
                  },
                  onSelectRelated: (rel) {
                    if (modalContext.mounted) Navigator.pop(modalContext);
                    onOpenRelated(rel);
                  },
                ),
              ),
            );
          }

          void openPlayOptions() {
            showModalBottomSheet(
              context: rootContext,
              backgroundColor: AppColors.bg,
              isScrollControlled: true,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              builder: (sheetCtx) => SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 44,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            const Icon(Icons.play_circle_fill_rounded,
                                color: AppColors.pinkBright, size: 28),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Opciones de reproducción • ${item.code}',
                                style: const TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Selecciona un servidor para extraer el stream (.m3u8 / .mp4) y abrir el reproductor nativo (con auto-cambio si alguno falla):',
                          style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
                        ),
                        const SizedBox(height: 16),
                        if (item.streams.isEmpty)
                          // Personal Rating (1-5 stars) & Personal Note card
                  Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: AppColors.card,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: const Row(
                              children: [
                                Icon(Icons.info_outline_rounded, color: AppColors.orange),
                                SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'No se detectaron servidores de streaming en esta ficha.',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          ...List.generate(item.streams.length, (idx) {
                            final st = item.streams[idx];
                            final isPre = GuruApiService.isStreamPreResolved(st.iframeUrl);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: ListTile(
                                tileColor: AppColors.card,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(18),
                                  side: BorderSide(
                                    color: isPre
                                        ? Colors.greenAccent.withValues(alpha: 0.65)
                                        : (idx == 0
                                            ? AppColors.pinkBright.withValues(alpha: 0.6)
                                            : Colors.white10),
                                  ),
                                ),
                                leading: const ScallopBadge(
                                  size: 42,
                                  gradient: AppColors.badgeGradient,
                                  child: Icon(Icons.play_arrow_rounded,
                                      color: Colors.white, size: 24),
                                ),
                                title: Text(
                                  st.name,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                subtitle: Text(
                                  isPre
                                      ? '⚡ Pre-resuelto en 2do plano • Inicio instantáneo'
                                      : (idx == 0
                                          ? 'Reproductor directo + PiP + DLNA • Recomendado'
                                          : 'Reproductor directo (.m3u8 / .mp4) • Opción ${idx + 1}'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: isPre
                                          ? Colors.greenAccent
                                          : AppColors.textSecondary),
                                ),
                                trailing: const Icon(Icons.arrow_forward_ios_rounded,
                                    size: 16, color: AppColors.orange),
                                onTap: () {
                                  Navigator.pop(sheetCtx);
                                  launchPlayerAt(idx);
                                },
                              ),
                            );
                          }),
                        if (item.externalLinks.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          const Text(
                            'ENLACES EXTERNOS / DESCARGA',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.8,
                              color: AppColors.orange,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: item.externalLinks.map((ext) {
                              return ActionChip(
                                backgroundColor: AppColors.card,
                                side: BorderSide(color: AppColors.orange.withValues(alpha: 0.5)),
                                avatar: const Icon(Icons.open_in_new_rounded,
                                    size: 16, color: AppColors.orange),
                                label: Text(
                                  ext.name,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                onPressed: () async {
                                  final uri = Uri.tryParse(ext.url);
                                  if (uri != null) {
                                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                                  }
                                },
                              );
                            }).toList(),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          }

          void openNotesEditor() {
            final ctrl = TextEditingController(text: item.notes);
            showDialog(
              context: context,
              builder: (dlgCtx) => AlertDialog(
                backgroundColor: AppColors.card,
                title: const Text('Nota personal', style: TextStyle(color: Colors.white)),
                content: TextField(
                  controller: ctrl,
                  maxLines: 4,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'Ej. Escena favorita en 42:10, muy buena calidad...',
                    hintStyle: TextStyle(color: AppColors.textMuted),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dlgCtx),
                    child: const Text('Cancelar'),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      Navigator.pop(dlgCtx);
                      onUpdateMeta(item, notes: ctrl.text.trim());
                      setModalState(() {});
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.pinkBright,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Guardar nota'),
                  ),
                ],
              ),
            );
          }

          void onTapFilterLink(FilterLink link, String typeLabel) {
            Navigator.pop(modalContext);
            onApplyFilter(link, typeLabel);
          }

          final coverImg = item.highResCoverUrl ?? item.bestImage;
          final progress = item.watchProgress;

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.90,
            minChildSize: 0.55,
            maxChildSize: 0.96,
            builder: (context, scrollController) {
              return ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
                children: [
                  Center(
                    child: Container(
                      width: 44,
                      height: 5,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Cover Image with Hero animation
                  if (coverImg != null && coverImg.isNotEmpty)
                    GestureDetector(
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CoverViewerScreen(
                              item: item,
                              initialIndex: 0,
                              heroTag: heroTag,
                            ),
                          ),
                        );
                      },
                      child: Stack(
                        children: [
                          Hero(
                            tag: heroTag,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(20),
                              child: AspectRatio(
                                aspectRatio: 16 / 10,
                                child: JavNetworkImage(imageUrl: coverImg),
                              ),
                            ),
                          ),
                          Positioned(
                            bottom: 10,
                            right: 10,
                            child: Container(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.72),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.zoom_in_rounded,
                                      color: AppColors.orange, size: 18),
                                  SizedBox(width: 5),
                                  Text(
                                    'Ver / Descargar Carátula HD',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Additional Screenshots Gallery Strip
                  if (item.screenshots.length > 1) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 68,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: item.screenshots.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (ctx, idx) {
                          return GestureDetector(
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CoverViewerScreen(
                                    item: item,
                                    initialIndex: idx,
                                  ),
                                ),
                              );
                            },
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: AspectRatio(
                                aspectRatio: 16 / 10,
                                child: JavNetworkImage(imageUrl: item.screenshots[idx]),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],

                  const SizedBox(height: 16),

                  // Code + Copy Title
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () => copyText(item.code, 'Código'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                          decoration: BoxDecoration(
                            gradient: AppColors.badgeGradient,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                item.code,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 6),
                              const Icon(Icons.copy_rounded, size: 14, color: Colors.white),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: () => copyText(item.cleanTitle, 'Título'),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.textSecondary,
                          backgroundColor: AppColors.card,
                        ),
                        icon: const Icon(Icons.copy_all_rounded, size: 16),
                        label: const Text(
                          'Copiar título',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const Spacer(),
                      if (isFetchingDetail)
                        const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: AppColors.pinkBright,
                          ),
                        ),
                    ],
                  ),

                  const SizedBox(height: 12),

                  SelectableText(
                    item.cleanTitle,
                    style: const TextStyle(
                      fontSize: 18.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.32,
                    ),
                  ),

                  if (progress > 0.02) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(Icons.history_rounded,
                            size: 16, color: AppColors.orange),
                        const SizedBox(width: 6),
                        Text(
                          'Visto hasta ${formatDurationMs(item.lastPositionMs)} / ${formatDurationMs(item.durationMs)} (${(progress * 100).round()}%)',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.orange,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 5,
                        backgroundColor: AppColors.card,
                        color: AppColors.pinkBright,
                      ),
                    ),
                  ],

                  const SizedBox(height: 16),

                  // BIG REPRODUCIR BUTTON + Quick Server Picker Icon
                  Builder(builder: (_) {
                    final prefIdx = resolvePreferredServerIndex(
                      item.streams,
                      preferredServer: preferredServer,
                      lastServerName: item.lastServerName,
                    );
                    final isPreReady = item.streams.isNotEmpty &&
                        GuruApiService.isStreamPreResolved(
                            item.streams[prefIdx].iframeUrl);
                    return Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 54,
                            child: ElevatedButton.icon(
                              onPressed: isFetchingDetail
                                  ? null
                                  : () {
                                      if (preferredServer != null &&
                                          item.streams.isNotEmpty) {
                                        launchPlayerAt(prefIdx);
                                      } else {
                                        openPlayOptions();
                                      }
                                    },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.pinkBright,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(27),
                                ),
                                elevation: 4,
                              ),
                              icon: Icon(
                                isPreReady
                                    ? Icons.bolt_rounded
                                    : Icons.play_arrow_rounded,
                                size: 26,
                              ),
                              label: Text(
                                isFetchingDetail
                                    ? 'Cargando servidores...'
                                    : (progress > 0.02 && progress < 0.92
                                        ? 'Continuar (${formatDurationMs(item.lastPositionMs)})'
                                        : (isPreReady
                                            ? 'Reproducir ⚡ Listo'
                                            : 'Reproducir (${item.streams.length} serv.)')),
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          height: 54,
                          width: 54,
                          child: ElevatedButton(
                            onPressed: isFetchingDetail ? null : openPlayOptions,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.cardElevated,
                              foregroundColor: AppColors.orange,
                              padding: EdgeInsets.zero,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(27),
                                side: BorderSide(
                                  color: AppColors.orange.withValues(alpha: 0.45),
                                ),
                              ),
                            ),
                            child: const Icon(Icons.dns_rounded, size: 23),
                          ),
                        ),
                      ],
                    );
                  }),

                  const SizedBox(height: 10),

                  // OFFLINE DOWNLOAD ROW (DownloadManager)
                  ListenableBuilder(
                    listenable: DownloadManager.instance,
                    builder: (_, _) {
                      final dl = DownloadManager.instance.getByCode(item.code);
                      final isDone = DownloadManager.instance.isDownloaded(item.code);
                      if (isDone && dl != null) {
                        final sizeMb =
                            (dl.bytesDownloaded / (1024 * 1024)).toStringAsFixed(0);
                        return Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 48,
                                child: ElevatedButton.icon(
                                  onPressed: () => launchOfflinePlayer(dl.filePath),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF14532D),
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(24),
                                      side: BorderSide(
                                        color:
                                            Colors.greenAccent.withValues(alpha: 0.55),
                                      ),
                                    ),
                                  ),
                                  icon: const Icon(Icons.offline_pin_rounded,
                                      color: Colors.greenAccent, size: 21),
                                  label: Text(
                                    'Reproducir Offline ($sizeMb MB)',
                                    style: const TextStyle(
                                        fontSize: 14, fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              height: 48,
                              width: 48,
                              child: IconButton(
                                tooltip: 'Eliminar descarga',
                                style: IconButton.styleFrom(
                                  backgroundColor: const Color(0xFF4C1D2D),
                                  foregroundColor: Colors.redAccent,
                                ),
                                icon: const Icon(Icons.delete_outline_rounded, size: 21),
                                onPressed: () =>
                                    DownloadManager.instance.deleteDownload(item.code),
                              ),
                            ),
                          ],
                        );
                      }
                      if (dl != null && dl.isDownloading) {
                        final pct = (dl.progress * 100).round();
                        final mb =
                            (dl.bytesDownloaded / (1024 * 1024)).toStringAsFixed(1);
                        return Container(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                                color: AppColors.orange.withValues(alpha: 0.5)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Descargando offline ($pct%) • $mb MB',
                                      style: const TextStyle(
                                        color: AppColors.orange,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                        value: dl.progress > 0 ? dl.progress : null,
                                        minHeight: 5,
                                        backgroundColor: AppColors.bg,
                                        color: AppColors.orange,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              IconButton(
                                tooltip: 'Cancelar descarga',
                                icon: const Icon(Icons.close_rounded,
                                    color: Colors.redAccent),
                                onPressed: () =>
                                    DownloadManager.instance.cancelDownload(item.code),
                              ),
                            ],
                          ),
                        );
                      }

                      final failedMsg =
                          (dl != null && dl.status == 'failed') ? dl.errorMessage : null;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: double.infinity,
                            height: 46,
                            child: OutlinedButton.icon(
                              onPressed:
                                  isFetchingDetail ? null : openDownloadServerPicker,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: BorderSide(
                                  color: AppColors.orange.withValues(alpha: 0.55),
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(23),
                                ),
                              ),
                              icon: const Icon(Icons.download_for_offline_rounded,
                                  color: AppColors.orange, size: 20),
                              label: Text(
                                failedMsg != null
                                    ? 'Reintentar descarga offline'
                                    : 'Descargar para ver sin internet',
                                style: const TextStyle(
                                    fontSize: 13.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ),
                          if (failedMsg != null && failedMsg.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4, left: 6),
                              child: Text(
                                failedMsg,
                                style: const TextStyle(
                                    color: Colors.redAccent, fontSize: 11.5),
                              ),
                            ),
                        ],
                      );
                    },
                  ),

                  const SizedBox(height: 14),

                  // Status buttons
                  Row(
                    children: [
                      for (final st in [
                        WatchStatus.pendiente,
                        WatchStatus.viendo,
                        WatchStatus.visto
                      ])
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: ElevatedButton(
                              onPressed: () {
                                onUpdateStatus(
                                  item,
                                  item.status == st ? WatchStatus.none : st,
                                );
                                setModalState(() {});
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor:
                                    item.status == st ? st.color : AppColors.card,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(18),
                                ),
                              ),
                              child: Text(
                                st.label,
                                style: const TextStyle(
                                    fontSize: 13.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),

                  const SizedBox(height: 10),

                  // Custom Collections Button
                  Builder(builder: (_) {
                    final codeKey = item.code.toUpperCase();
                    final inCount = customLists
                        .where((l) =>
                            (customListMemberships[l.id] ?? const <String>{})
                                .contains(codeKey))
                        .length;
                    return SizedBox(
                      width: double.infinity,
                      height: 44,
                      child: ElevatedButton.icon(
                        onPressed: openCollectionsPicker,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: inCount > 0
                              ? const Color(0xFF332255)
                              : AppColors.card,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                            side: BorderSide(
                              color: inCount > 0
                                  ? AppColors.pinkBright.withValues(alpha: 0.6)
                                  : Colors.white10,
                            ),
                          ),
                        ),
                        icon: Icon(
                          inCount > 0
                              ? Icons.bookmark_added_rounded
                              : Icons.bookmark_add_outlined,
                          size: 19,
                          color: inCount > 0 ? AppColors.orange : Colors.white70,
                        ),
                        label: Text(
                          inCount > 0
                              ? 'En $inCount ${inCount == 1 ? 'colección' : 'colecciones'} • Editar'
                              : 'Agregar a colección personalizada',
                          style: const TextStyle(
                              fontSize: 13.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    );
                  }),

                  const SizedBox(height: 16),
                  // Personal Rating (1-5 stars) & Personal Note card
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              'Tu calificación:',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: AppColors.textSecondary,
                              ),
                            ),
                            const Spacer(),
                            for (int s = 1; s <= 5; s++)
                              GestureDetector(
                                onTap: () {
                                  final newRating = item.rating == s ? 0 : s;
                                  onUpdateMeta(item, rating: newRating);
                                  setModalState(() {});
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 2),
                                  child: Icon(
                                    s <= item.rating
                                        ? Icons.star_rounded
                                        : Icons.star_border_rounded,
                                    size: 28,
                                    color: s <= item.rating ? Colors.amber : Colors.white30,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const Divider(color: Colors.white12, height: 22),
                        InkWell(
                          onTap: openNotesEditor,
                          borderRadius: BorderRadius.circular(12),
                          child: Row(
                            children: [
                              const Icon(Icons.sticky_note_2_rounded,
                                  color: AppColors.orange, size: 20),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  item.notes.trim().isEmpty
                                      ? 'Agregar una nota personal...'
                                      : item.notes.trim(),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: item.notes.trim().isEmpty
                                        ? AppColors.textMuted
                                        : Colors.white,
                                    fontWeight: item.notes.trim().isEmpty
                                        ? FontWeight.w500
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Icon(Icons.edit_rounded,
                                  size: 18, color: AppColors.pinkBright),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // Metadata Info Card with Clickable Filter Links
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildSelectableRow('Código', item.code, copyText),
                        if (item.releaseDate != null || item.date != null)
                          _buildSelectableRow(
                              'Estreno', item.releaseDate ?? item.date ?? '', copyText),
                        if (item.views != null)
                          _buildSelectableRow('Vistas', '${item.views}', copyText),
                        _buildFilterableRow(
                          label: 'Categoría',
                          links: item.filterLinks['category'],
                          fallbackText: item.category,
                          onTapLink: (l) => onTapFilterLink(l, 'Categoría'),
                          onLongPress: (v) => copyText(v, 'Categoría'),
                        ),
                        _buildFilterableRow(
                          label: 'Director',
                          links: item.filterLinks['director'],
                          fallbackText: item.director,
                          onTapLink: (l) => onTapFilterLink(l, 'Director'),
                          onLongPress: (v) => copyText(v, 'Director'),
                        ),
                        _buildFilterableRow(
                          label: 'Studio',
                          links: item.filterLinks['studio'],
                          fallbackText: item.maker,
                          onTapLink: (l) => onTapFilterLink(l, 'Studio'),
                          onLongPress: (v) => copyText(v, 'Studio'),
                          followType: 'studio',
                          followedPaths: followedPaths,
                          onToggleFollow: (fl) async {
                            await onToggleFollow(fl, 'studio');
                            if (context.mounted) setModalState(() {});
                          },
                        ),
                        _buildFilterableRow(
                          label: 'Label',
                          links: item.filterLinks['label'],
                          fallbackText: item.label,
                          onTapLink: (l) => onTapFilterLink(l, 'Label'),
                          onLongPress: (v) => copyText(v, 'Label'),
                        ),
                        _buildFilterableRow(
                          label: 'Serie',
                          links: item.filterLinks['series'],
                          fallbackText: item.series,
                          onTapLink: (l) => onTapFilterLink(l, 'Serie'),
                          onLongPress: (v) => copyText(v, 'Serie'),
                        ),
                        _buildFilterableRow(
                          label: 'Actriz',
                          links: item.filterLinks['actress'],
                          fallbackText:
                              item.actress.isNotEmpty ? item.actress.join(', ') : null,
                          onTapLink: (l) => onTapFilterLink(l, 'Actriz'),
                          onLongPress: (v) => copyText(v, 'Actriz'),
                          followType: 'actress',
                          followedPaths: followedPaths,
                          onToggleFollow: (fl) async {
                            await onToggleFollow(fl, 'actress');
                            if (context.mounted) setModalState(() {});
                          },
                        ),
                        _buildFilterableRow(
                          label: 'Actor',
                          links: item.filterLinks['actor'],
                          fallbackText: item.actor,
                          onTapLink: (l) => onTapFilterLink(l, 'Actor'),
                          onLongPress: (v) => copyText(v, 'Actor'),
                        ),
                      ],
                    ),
                  ),

                  // Clickable Tags
                  if ((item.filterLinks['tags']?.isNotEmpty ?? false) ||
                      item.tags.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    const Text(
                      'TAGS (TOCA UNO PARA FILTRAR)',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.pink,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: (item.filterLinks['tags']?.isNotEmpty ?? false)
                          ? item.filterLinks['tags']!.map((fl) {
                              return ActionChip(
                                backgroundColor: AppColors.card,
                                side: BorderSide(
                                    color: AppColors.pink.withValues(alpha: 0.45)),
                                avatar: const Icon(Icons.sell_rounded,
                                    size: 14, color: AppColors.orange),
                                label: Text(
                                  fl.name,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                                onPressed: () => onTapFilterLink(fl, 'Tag'),
                              );
                            }).toList()
                          : item.tags.map((t) {
                              final slug = t
                                  .toLowerCase()
                                  .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
                                  .replaceAll(RegExp(r'^-|-$'), '');
                              final fl = FilterLink(
                                name: t,
                                url: 'https://jav.guru/tag/$slug/',
                                path: '/tag/$slug/',
                              );
                              return ActionChip(
                                backgroundColor: AppColors.card,
                                side: BorderSide(
                                    color: AppColors.pink.withValues(alpha: 0.45)),
                                avatar: const Icon(Icons.sell_rounded,
                                    size: 14, color: AppColors.orange),
                                label: Text(
                                  t,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                                onPressed: () => onTapFilterLink(fl, 'Tag'),
                              );
                            }).toList(),
                    ),
                  ],

                  // "Más de esta actriz / Relacionados" horizontal carousel
                  if (item.related.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    Text(
                      item.actress.isNotEmpty
                          ? 'MÁS DE ${item.actress.first.toUpperCase()}'
                          : 'TÍTULOS RELACIONADOS',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.orange,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 170,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: item.related.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 10),
                        itemBuilder: (ctx, idx) {
                          final rel = item.related[idx];
                          return GestureDetector(
                            onTap: () {
                              Navigator.pop(modalContext);
                              onOpenRelated(rel);
                            },
                            child: Container(
                              width: 155,
                              decoration: BoxDecoration(
                                color: AppColors.card,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Stack(
                                    children: [
                                      AspectRatio(
                                        aspectRatio: 16 / 10,
                                        child: rel.bestImage != null
                                            ? JavNetworkImage(imageUrl: rel.bestImage!)
                                            : Container(color: AppColors.cardElevated),
                                      ),
                                      Positioned(
                                        top: 6,
                                        left: 6,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 7, vertical: 3),
                                          decoration: BoxDecoration(
                                            gradient: AppColors.badgeGradient,
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Text(
                                            rel.code,
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w900,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: Text(
                                      rel.cleanTitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],

                  const SizedBox(height: 22),

                  // Bottom Favorite + Open Ficha buttons
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        onUpdateStatus(item, item.status, favorite: !item.isFavorite);
                        setModalState(() {});
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: item.isFavorite
                            ? const Color(0xFF991B1B)
                            : const Color(0xFF2E2249),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(25),
                          side: BorderSide(
                            color: item.isFavorite ? Colors.redAccent : AppColors.pink,
                          ),
                        ),
                      ),
                      icon: Icon(
                        item.isFavorite
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        color: item.isFavorite ? Colors.redAccent : AppColors.pinkBright,
                      ),
                      label: Text(
                        item.isFavorite ? 'Eliminar de favoritos' : 'Agregar a favoritos',
                        style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),

                  if (item.url.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          final uri = Uri.tryParse(item.url);
                          if (uri != null) {
                            await launchUrl(uri, mode: LaunchMode.externalApplication);
                          }
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: AppColors.pink, width: 1.4),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(25),
                          ),
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 20),
                        label: const Text(
                          'Abrir ficha',
                          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ],
                ],
              );
            },
          );
        },
      );
    },
  );
}

Widget _buildSelectableRow(
  String label,
  String value,
  void Function(String, String) onCopy,
) {
  if (value.trim().isEmpty) return const SizedBox.shrink();
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 86,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.textMuted,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: const TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        InkWell(
          onTap: () => onCopy(value, label),
          borderRadius: BorderRadius.circular(8),
          child: const Padding(
            padding: EdgeInsets.all(4),
            child: Icon(Icons.copy_rounded, size: 15, color: Colors.white38),
          ),
        ),
      ],
    ),
  );
}

Widget _buildFilterableRow({
  required String label,
  required List<FilterLink>? links,
  required String? fallbackText,
  required ValueChanged<FilterLink> onTapLink,
  required ValueChanged<String> onLongPress,
  String? followType,
  Set<String>? followedPaths,
  Future<void> Function(FilterLink link)? onToggleFollow,
}) {
  final hasLinks = links != null && links.isNotEmpty;
  final hasFallback = fallbackText != null && fallbackText.trim().isNotEmpty;
  if (!hasLinks && !hasFallback) return const SizedBox.shrink();

  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: SizedBox(
            width: 86,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textMuted,
              ),
            ),
          ),
        ),
        Expanded(
          child: hasLinks
              ? Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: links.map((fl) {
                    final isFollowing = followType != null &&
                        followedPaths != null &&
                        followedPaths.contains(fl.path);
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => onTapLink(fl),
                          onLongPress: () => onLongPress(fl.name),
                          borderRadius: BorderRadius.circular(12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFF31224F),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: AppColors.pink.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    fl.name,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(Icons.search_rounded,
                                    size: 13, color: AppColors.orange),
                              ],
                            ),
                          ),
                        ),
                        if (followType != null && onToggleFollow != null) ...[
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: () => onToggleFollow(fl),
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 5),
                              decoration: BoxDecoration(
                                color: isFollowing
                                    ? AppColors.pinkBright
                                    : AppColors.cardElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isFollowing
                                      ? AppColors.pinkBright
                                      : Colors.white24,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    isFollowing
                                        ? Icons.notifications_active_rounded
                                        : Icons.person_add_alt_1_rounded,
                                    size: 13,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    isFollowing ? 'Siguiendo' : 'Seguir',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  }).toList(),
                )
              : SelectableText(
                  fallbackText!,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
        ),
      ],
    ),
  );
}
