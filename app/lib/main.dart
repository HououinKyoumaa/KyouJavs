import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/jav_item.dart';
import 'screens/detail_sheet.dart';
import 'screens/player_screen.dart';
import 'services/api_service.dart';
import 'services/cast_service.dart';
import 'services/database_service.dart';
import 'services/update_service.dart';
import 'theme/app_colors.dart';
import 'widgets/common_widgets.dart';
import 'widgets/jav_card.dart';

const MethodChannel _privacyChannel = MethodChannel('com.kyouma.kyoucodej/privacy');
const MethodChannel _updaterChannel = MethodChannel('com.kyouma.kyoucodej/updater');

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: AppColors.bg,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const KyouCodeJApp());
}

class KyouCodeJApp extends StatelessWidget {
  const KyouCodeJApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KyouCodeJ',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'Outfit',
        scaffoldBackgroundColor: AppColors.bg,
        colorScheme: const ColorScheme.dark(
          primary: AppColors.pink,
          secondary: AppColors.orange,
          surface: AppColors.card,
        ),
        useMaterial3: true,
      ),
      home: const MainShell(),
    );
  }
}

class TopCategoryOption {
  final String key;
  final String label;
  final String path;
  final IconData icon;
  final bool isTagsMenu;

  const TopCategoryOption({
    required this.key,
    required this.label,
    required this.path,
    required this.icon,
    this.isTagsMenu = false,
  });
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  static const String _prefsLockKey = 'kyoucodej_lock_enabled_v1';
  static const String _prefsGridKey = 'kyoucodej_grid_view_v1';
  static const String _prefsPreferredServerKey = 'kyoucodej_pref_server_v1';
  static final RegExp _clipboardCodeRe = RegExp(r'\b([A-Za-z]{2,6}-[0-9]{2,5})\b');

  static const List<Map<String, String?>> _preferredServerOptions = [
    {'label': 'Preguntar siempre', 'code': null},
    {'label': 'Automático (Rápido)', 'code': 'AUTO'},
    {'label': 'STREAM SB', 'code': 'STREAM SB'},
    {'label': 'STREAM VO', 'code': 'STREAM VO'},
    {'label': 'STREAM LU', 'code': 'STREAM LU'},
    {'label': 'STREAM VI', 'code': 'STREAM VI'},
    {'label': 'STREAM DD', 'code': 'STREAM DD'},
    {'label': 'STREAM JK', 'code': 'STREAM JK'},
  ];

  static const List<TopCategoryOption> _homeCategories = [
    TopCategoryOption(
        key: 'recientes', label: 'RECIENTES', path: '/', icon: Icons.fiber_new_rounded),
    TopCategoryOption(
        key: 'subs',
        label: 'SUBS',
        path: '/category/english-subbed/',
        icon: Icons.subtitles_rounded),
    TopCategoryOption(
        key: 'jav', label: 'JAV', path: '/category/jav/', icon: Icons.movie_filter_rounded),
    TopCategoryOption(
        key: 'mr',
        label: 'MR (Uncensored)',
        path: '/category/decensored/',
        icon: Icons.hd_rounded),
    TopCategoryOption(
        key: 'amateur',
        label: 'AMATEUR',
        path: '/category/amateur/',
        icon: Icons.videocam_rounded),
    TopCategoryOption(
        key: 'iv', label: 'IV (Idol)', path: '/category/idol/', icon: Icons.star_rounded),
    TopCategoryOption(
        key: '4k', label: '4K', path: '/category/4k/', icon: Icons.four_k_rounded),
    TopCategoryOption(
        key: 'hot',
        label: 'HOT',
        path: '/most-watched-rank/',
        icon: Icons.local_fire_department_rounded),
    TopCategoryOption(
        key: 'tags',
        label: 'TAGS ▾',
        path: '/jav-tags-list/',
        icon: Icons.sell_rounded,
        isTagsMenu: true),
    TopCategoryOption(
        key: 'random', label: 'RANDOM', path: '/random/', icon: Icons.shuffle_rounded),
  ];

  int _currentIndex = 0; // 0: Inicio, 1: Buscar, 2: Mi lista, 3: Ajustes
  bool _isGridView = false;
  bool _navVisible = true;
  String? _preferredServer;

  // ScrollControllers for tap-active-tab scrollToTop!
  final ScrollController _homeScrollCtrl = ScrollController();
  final ScrollController _searchScrollCtrl = ScrollController();
  final ScrollController _listScrollCtrl = ScrollController();

  // Cache manager state
  int _cacheBytes = 0;
  bool _isClearingCache = false;

  // Local SQLite data
  final Map<String, JavItem> _savedMap = {};
  List<String> _searchHistory = [];

  // Security & Privacy
  bool _lockEnabled = false;
  bool _isLocked = false;
  bool _isAuthenticating = false;
  final LocalAuthentication _localAuth = LocalAuthentication();

  // GitHub OTA Update state
  String _installedVersion = UpdateService.currentAppVersion;
  UpdateInfo? _availableUpdate;
  bool _checkingUpdate = false;

  // Clipboard smart code suggestion
  String? _clipboardDetectedCode;
  String? _dismissedClipboardCode;

  // INICIO Tab state
  String _homeCategoryKey = 'recientes';
  String _homePath = '/';
  String _homeTitle = 'Más recientes';
  String _hotPeriod = 'today';
  int _homePage = 1;
  int _homeTotalPages = 1;
  List<JavItem> _homeItems = [];
  bool _isLoadingHome = false;
  String? _homeError;

  // BUSCAR Tab state
  final TextEditingController _searchController = TextEditingController();
  FilterLink? _activeSearchFilter;
  String? _activeSearchFilterType;
  List<JavItem> _searchResults = [];
  int _searchPage = 1;
  int _searchTotalPages = 1;
  bool _isSearching = false;
  bool _hasSearched = false;
  String? _searchError;

  // MI LISTA state (with internal search + actress/studio filter + rating sort)
  final TextEditingController _listSearchController = TextEditingController();
  String _selectedFilter = 'Todos';
  String _sortBy = 'recientes'; // recientes, rating, codigo, fecha

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initApp();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _homeScrollCtrl.dispose();
    _searchScrollCtrl.dispose();
    _listScrollCtrl.dispose();
    _searchController.dispose();
    _listSearchController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _lockEnabled) {
      setState(() => _isLocked = true);
    } else if (state == AppLifecycleState.resumed) {
      if (_lockEnabled && _isLocked) {
        _authenticateUser();
      } else {
        _checkClipboardForCode();
      }
    }
  }

  Future<void> _initApp() async {
    CastService.initialize();
    await _loadLocalState();
    _loadHomeFeed(page: 1);
    _checkClipboardForCode();
    _refreshCacheSize();
    _silentCheckForUpdate();
  }

  Future<void> _refreshCacheSize() async {
    try {
      final bytes = await _updaterChannel.invokeMethod<int>('getCacheSize');
      if (mounted && bytes != null) setState(() => _cacheBytes = bytes);
    } catch (_) {}
  }

  Future<void> _clearImageCache() async {
    setState(() => _isClearingCache = true);
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await GuruApiService.clearMemoryCache();
      await _updaterChannel.invokeMethod('clearCache');
      await _refreshCacheSize();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.cardElevated,
          behavior: SnackBarBehavior.floating,
          content: Text(
            'Caché de portadas limpiado correctamente.',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
          ),
        ),
      );
    } catch (_) {
    } finally {
      if (mounted) setState(() => _isClearingCache = false);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _setPreferredServer(String? code) async {
    final prefs = await SharedPreferences.getInstance();
    if (code == null) {
      await prefs.remove(_prefsPreferredServerKey);
    } else {
      await prefs.setString(_prefsPreferredServerKey, code);
    }
    if (mounted) setState(() => _preferredServer = code);
  }

  Future<void> _setSecureFlag(bool enabled) async {
    try {
      await _privacyChannel.invokeMethod('setSecureFlag', {'enabled': enabled});
    } catch (_) {}
  }

  Future<void> _loadLocalState() async {
    final prefs = await SharedPreferences.getInstance();
    final lock = prefs.getBool(_prefsLockKey) ?? false;
    final grid = prefs.getBool(_prefsGridKey) ?? false;
    final prefSrv = prefs.getString(_prefsPreferredServerKey);
    final version = await UpdateService.getAppVersion();

    Map<String, JavItem> loaded = {};
    List<String> history = [];
    try {
      loaded = await DatabaseService.loadAllSavedItems();
      history = await DatabaseService.getSearchHistory();
    } catch (_) {}

    await _setSecureFlag(lock);

    if (!mounted) return;
    setState(() {
      _installedVersion = version;
      _isGridView = grid;
      _preferredServer = prefSrv;
      _lockEnabled = lock;
      _isLocked = lock;
      _savedMap
        ..clear()
        ..addAll(loaded);
      _searchHistory = history;
      for (final it in _homeItems) {
        _syncItemState(it);
      }
    });

    if (lock) {
      _authenticateUser();
    }
  }

  Future<void> _toggleGridView() async {
    final next = !_isGridView;
    setState(() => _isGridView = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsGridKey, next);
  }

  Future<void> _checkClipboardForCode() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty || text.length > 60) return;
      final m = _clipboardCodeRe.firstMatch(text);
      if (m != null) {
        final code = m.group(1)!.toUpperCase();
        if (code != _dismissedClipboardCode && mounted) {
          setState(() => _clipboardDetectedCode = code);
        }
      }
    } catch (_) {}
  }

  // -------------------------------------------------------------------------
  // GitHub OTA Updater (HououinKyoumaa/KyouJavs)
  // -------------------------------------------------------------------------
  Future<void> _silentCheckForUpdate() async {
    try {
      final info = await UpdateService.checkForUpdate();
      if (!mounted) return;
      if (info != null) {
        setState(() => _availableUpdate = info);
        // Notify user automatically with an update dialog once unlocked
        if (!_isLocked) {
          _showUpdateDialog(info);
        }
      }
    } catch (_) {}
  }

  Future<void> _manualCheckForUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final info = await UpdateService.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _checkingUpdate = false;
        _availableUpdate = info;
      });
      if (info != null) {
        _showUpdateDialog(info);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppColors.cardElevated,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            content: Text(
              'Ya tienes la última versión instalada (v$_installedVersion).',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _checkingUpdate = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
          content: Text('No se pudo verificar actualizaciones: $e'),
        ),
      );
    }
  }

  void _showUpdateDialog(UpdateInfo info) {
    bool isDownloading = false;
    double progress = 0.0;
    String progressLabel = '';
    String? errorMsg;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (context, setDlgState) {
          return AlertDialog(
            backgroundColor: AppColors.card,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            title: Row(
              children: [
                const ScallopBadge(
                  size: 40,
                  gradient: AppColors.badgeGradient,
                  child: Icon(Icons.system_update_rounded, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Actualización disponible',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.w900, color: Colors.white),
                      ),
                      Text(
                        'v$_installedVersion → v${info.version}',
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: AppColors.orange),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 200),
                  child: SingleChildScrollView(
                    child: Text(
                      info.releaseNotes,
                      style: const TextStyle(
                          fontSize: 13.5, color: AppColors.textSecondary, height: 1.4),
                    ),
                  ),
                ),
                if (isDownloading) ...[
                  const SizedBox(height: 16),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: progress >= 0 ? progress : null,
                      minHeight: 8,
                      backgroundColor: AppColors.bg,
                      color: AppColors.pinkBright,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    progressLabel,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.orange),
                  ),
                ],
                if (errorMsg != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    errorMsg!,
                    style: const TextStyle(color: Colors.redAccent, fontSize: 12.5),
                  ),
                ],
              ],
            ),
            actions: [
              if (!isDownloading)
                TextButton(
                  onPressed: () => Navigator.pop(dlgCtx),
                  child: const Text('Más tarde',
                      style: TextStyle(color: AppColors.textSecondary)),
                ),
              ElevatedButton.icon(
                onPressed: isDownloading
                    ? null
                    : () async {
                        setDlgState(() {
                          isDownloading = true;
                          errorMsg = null;
                          progressLabel = 'Iniciando descarga desde GitHub...';
                        });
                        try {
                          await UpdateService.downloadAndInstall(
                            downloadUrl: info.downloadUrl,
                            version: info.version,
                            onProgress: (p, received, total) {
                              if (!context.mounted) return;
                              final recMb = (received / (1024 * 1024)).toStringAsFixed(1);
                              final totMb = total > 0
                                  ? (total / (1024 * 1024)).toStringAsFixed(1)
                                  : '?';
                              setDlgState(() {
                                progress = p;
                                progressLabel = p >= 0
                                    ? 'Descargando ${(p * 100).round()}% ($recMb / $totMb MB)'
                                    : 'Descargando $recMb MB...';
                              });
                            },
                          );
                          if (context.mounted) Navigator.pop(dlgCtx);
                        } catch (e) {
                          if (context.mounted) {
                            setDlgState(() {
                              isDownloading = false;
                              errorMsg = 'Error al descargar: $e';
                            });
                          }
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.pinkBright,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                ),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(
                  isDownloading ? 'Descargando...' : 'Actualizar ahora',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Biometric Lock + FLAG_SECURE
  // -------------------------------------------------------------------------
  Future<void> _authenticateUser() async {
    if (_isAuthenticating) return;
    setState(() => _isAuthenticating = true);
    try {
      final canCheck = await _localAuth.canCheckBiometrics;
      final isSupported = await _localAuth.isDeviceSupported();
      if (!canCheck && !isSupported) {
        if (mounted) {
          setState(() {
            _isLocked = false;
            _isAuthenticating = false;
          });
        }
        return;
      }

      final authenticated = await _localAuth.authenticate(
        localizedReason: 'Desbloquea KyouCodeJ para acceder a tu lista',
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false,
          useErrorDialogs: true,
        ),
      );
      if (mounted) {
        setState(() {
          _isLocked = !authenticated;
          _isAuthenticating = false;
        });
        if (authenticated && _availableUpdate != null) {
          _showUpdateDialog(_availableUpdate!);
        }
      }
    } catch (_) {
      if (mounted) setState(() => _isAuthenticating = false);
    }
  }

  Future<void> _toggleLock(bool enable) async {
    if (enable) {
      try {
        final isSupported = await _localAuth.isDeviceSupported();
        final canCheck = await _localAuth.canCheckBiometrics;
        if (isSupported || canCheck) {
          final ok = await _localAuth.authenticate(
            localizedReason: 'Confirma tu identidad para activar el bloqueo de KyouCodeJ',
            options: const AuthenticationOptions(
              stickyAuth: true,
              biometricOnly: false,
              useErrorDialogs: true,
            ),
          );
          if (!ok) return;
        }
      } catch (_) {}
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsLockKey, enable);
    await _setSecureFlag(enable);
    if (!mounted) return;
    setState(() {
      _lockEnabled = enable;
      _isLocked = false;
    });
  }

  // -------------------------------------------------------------------------
  // SQLite-backed State Mutations
  // -------------------------------------------------------------------------
  void _syncItemState(JavItem item) {
    final saved = _savedMap[item.code.toUpperCase()];
    if (saved != null) {
      item.copyUserStateFrom(saved);
    } else {
      item.status = WatchStatus.none;
      item.isFavorite = false;
      item.rating = 0;
      item.notes = '';
      item.lastPositionMs = 0;
      item.durationMs = 0;
    }
  }

  void _syncAcrossFeeds(JavItem source) {
    final key = source.code.toUpperCase();
    for (final res in _searchResults) {
      if (res.code.toUpperCase() == key) res.copyUserStateFrom(source);
    }
    for (final h in _homeItems) {
      if (h.code.toUpperCase() == key) h.copyUserStateFrom(source);
    }
  }

  void _updateItemStatus(JavItem item, WatchStatus newStatus, {bool? favorite}) {
    final key = item.code.toUpperCase();
    final existing = _savedMap[key];
    final updatedFav = favorite ?? (existing?.isFavorite ?? item.isFavorite);

    setState(() {
      item.status = newStatus;
      item.isFavorite = updatedFav;
      item.savedAt = DateTime.now().millisecondsSinceEpoch;
      if (item.hasUserData) {
        _savedMap[key] = item;
      } else {
        _savedMap.remove(key);
      }
      _syncAcrossFeeds(item);
    });
    DatabaseService.upsertItem(item);
  }

  void _updateItemMeta(JavItem item, {int? rating, String? notes}) {
    final key = item.code.toUpperCase();
    setState(() {
      if (rating != null) item.rating = rating;
      if (notes != null) item.notes = notes;
      item.savedAt = DateTime.now().millisecondsSinceEpoch;
      if (item.hasUserData) {
        _savedMap[key] = item;
      } else {
        _savedMap.remove(key);
      }
      _syncAcrossFeeds(item);
    });
    DatabaseService.upsertItem(item);
  }

  void _updatePlaybackProgress(
    JavItem item,
    int posMs,
    int durMs, {
    WatchStatus? autoStatus,
    String? serverName,
  }) {
    final key = item.code.toUpperCase();
    setState(() {
      item.lastPositionMs = posMs;
      item.durationMs = durMs;
      if (serverName != null && serverName.isNotEmpty) {
        item.lastServerName = serverName;
      }
      if (autoStatus != null) {
        item.status = autoStatus;
      }
      item.savedAt = DateTime.now().millisecondsSinceEpoch;
      if (item.hasUserData) {
        _savedMap[key] = item;
      }
      _syncAcrossFeeds(item);
    });
    DatabaseService.upsertItem(item);
  }

  List<JavItem> get _continueWatchingItems {
    final list = _savedMap.values
        .where((it) => it.lastPositionMs > 15000 && it.watchProgress < 0.93)
        .toList();
    list.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return list;
  }

  Future<void> _resumeDirectlyFromHome(JavItem item) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: AppColors.pinkBright),
      ),
    );
    try {
      if (!item.detailsLoaded || item.streams.isEmpty) {
        final det = await GuruApiService.fetchDetail(item.url);
        item.mergeDetails(det);
      }
      if (!mounted) return;
      Navigator.pop(context);
      if (item.streams.isEmpty) {
        _openItemDetail(item, heroScope: 'cw');
        return;
      }
      final idx = resolvePreferredServerIndex(
        item.streams,
        preferredServer: _preferredServer,
        lastServerName: item.lastServerName,
      );
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NativeVideoPlayerScreen(
            item: item,
            streams: item.streams,
            initialIndex: idx,
            onProgressUpdate: (posMs, durMs, {autoStatus, serverName}) =>
                _updatePlaybackProgress(
              item,
              posMs,
              durMs,
              autoStatus: autoStatus,
              serverName: serverName,
            ),
            onSelectRelated: (rel) => _openItemDetail(rel, heroScope: 'rel'),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        Navigator.pop(context);
        _openItemDetail(item, heroScope: 'cw');
      }
    }
  }

  void _openItemDetail(JavItem item, {String heroScope = 'item'}) {
    _syncItemState(item);
    showJavDetailSheet(
      rootContext: context,
      item: item,
      heroTag: '${heroScope}_${item.code}_${item.postId}',
      preferredServer: _preferredServer,
      onUpdateStatus: _updateItemStatus,
      onUpdateMeta: _updateItemMeta,
      onUpdateProgress: _updatePlaybackProgress,
      onApplyFilter: (link, label) => _applyFilterInSearch(link, typeLabel: label),
      onOpenRelated: (rel) => _openItemDetail(rel, heroScope: 'rel'),
    );
  }

  // -------------------------------------------------------------------------
  // Home Feed & Category Loader
  // -------------------------------------------------------------------------
  Future<void> _loadHomeFeed({int page = 1, bool forceRefresh = false}) async {
    setState(() {
      _isLoadingHome = true;
      _homeError = null;
      _homePage = page;
    });

    try {
      final res = await GuruApiService.browse(
        path: _homePath,
        page: page,
        period: _hotPeriod,
        forceRefresh: forceRefresh,
      );
      for (final it in res.results) {
        _syncItemState(it);
      }
      if (!mounted) return;
      setState(() {
        _homeItems = res.results;
        _homePage = res.page;
        _homeTotalPages = res.totalPages;
        if (res.title.isNotEmpty) _homeTitle = res.title;
        _isLoadingHome = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _homeError = 'No se pudo cargar el catálogo. Verifica tu conexión.';
        _isLoadingHome = false;
      });
    }
  }

  void _onSelectHomeCategory(TopCategoryOption opt) {
    if (opt.isTagsMenu) {
      _showTagsDirectorySheet();
      return;
    }
    setState(() {
      _homeCategoryKey = opt.key;
      _homePath = opt.path;
      _homeTitle = opt.label;
      _homePage = 1;
    });
    _loadHomeFeed(page: 1, forceRefresh: opt.key == 'random');
  }

  // -------------------------------------------------------------------------
  // Search & Filter Execution + Search History
  // -------------------------------------------------------------------------
  Future<void> _runSearch({int page = 1}) async {
    final q = _searchController.text.trim();
    if (q.isEmpty && _activeSearchFilter == null) return;
    FocusScope.of(context).unfocus();

    if (q.isNotEmpty && _activeSearchFilter == null) {
      await DatabaseService.addSearchQuery(q);
      final updatedHist = await DatabaseService.getSearchHistory();
      if (mounted) setState(() => _searchHistory = updatedHist);
    }

    setState(() {
      _isSearching = true;
      _hasSearched = true;
      _searchError = null;
      _searchPage = page;
    });

    try {
      final PaginatedResponse res;
      if (_activeSearchFilter != null) {
        res = await GuruApiService.browse(
          path: _activeSearchFilter!.path,
          page: page,
        );
      } else {
        res = await GuruApiService.search(q, page: page);
      }

      for (final item in res.results) {
        _syncItemState(item);
      }
      if (!mounted) return;
      setState(() {
        _searchResults = res.results;
        _searchPage = res.page;
        _searchTotalPages = res.totalPages;
        _isSearching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _searchError = 'No se pudo realizar la búsqueda. Verifica tu conexión.';
        _isSearching = false;
      });
    }
  }

  void _applyFilterInSearch(FilterLink link, {String typeLabel = 'Filtro'}) {
    setState(() {
      _currentIndex = 1;
      _navVisible = true;
      _activeSearchFilter = link;
      _activeSearchFilterType = typeLabel;
      _searchController.text = '';
      _searchPage = 1;
    });
    _runSearch(page: 1);
  }

  List<JavItem> get _filteredSavedItems {
    final q = _listSearchController.text.trim().toLowerCase();
    final all = _savedMap.values.toList();
    final filtered = all.where((item) {
      bool matchesTab;
      switch (_selectedFilter) {
        case 'Viendo':
          matchesTab = item.status == WatchStatus.viendo;
          break;
        case 'Pendiente':
          matchesTab = item.status == WatchStatus.pendiente;
          break;
        case 'Visto':
          matchesTab = item.status == WatchStatus.visto;
          break;
        case 'Favorito':
          matchesTab = item.isFavorite;
          break;
        case 'Todos':
        default:
          matchesTab = true;
      }
      if (!matchesTab) return false;
      if (q.isEmpty) return true;
      return item.code.toLowerCase().contains(q) ||
          item.title.toLowerCase().contains(q) ||
          item.actress.any((a) => a.toLowerCase().contains(q)) ||
          (item.maker?.toLowerCase().contains(q) ?? false) ||
          item.notes.toLowerCase().contains(q) ||
          item.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    switch (_sortBy) {
      case 'rating':
        filtered.sort((a, b) {
          final cmp = b.rating.compareTo(a.rating);
          return cmp != 0 ? cmp : b.savedAt.compareTo(a.savedAt);
        });
        break;
      case 'codigo':
        filtered.sort((a, b) => a.code.compareTo(b.code));
        break;
      case 'fecha':
        filtered.sort((a, b) => (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''));
        break;
      case 'recientes':
      default:
        filtered.sort((a, b) => b.savedAt.compareTo(a.savedAt));
        break;
    }
    return filtered;
  }

  bool _handleScrollNotification(UserScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification.direction == ScrollDirection.reverse && _navVisible) {
      setState(() => _navVisible = false);
    } else if (notification.direction == ScrollDirection.forward && !_navVisible) {
      setState(() => _navVisible = true);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (_lockEnabled && _isLocked) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const ScallopBadge(
                    size: 126,
                    gradient: AppColors.badgeGradient,
                    child: Icon(Icons.fingerprint_rounded, size: 58, color: Colors.white),
                  ),
                  const SizedBox(height: 28),
                  const GradientText(
                    'KyouCodeJ',
                    gradient: AppColors.heroTitleGradient,
                    style: TextStyle(
                      fontSize: 36,
                      fontWeight: FontWeight.w900,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Aplicación bloqueada',
                    style: TextStyle(
                        fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Usa tu huella, rostro, PIN o patrón para continuar.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton.icon(
                      onPressed: _authenticateUser,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.pink,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(26),
                        ),
                      ),
                      icon: const Icon(Icons.lock_open_rounded),
                      label: const Text(
                        'Desbloquear KyouCodeJ',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: NotificationListener<UserScrollNotification>(
        onNotification: _handleScrollNotification,
        child: Stack(
          children: [
            IndexedStack(
              index: _currentIndex,
              children: [
                _buildInicioTab(),
                _buildBuscarTab(),
                _buildMiListaTab(),
                _buildAjustesTab(),
              ],
            ),
            AnimatedPositioned(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              left: 16,
              right: 16,
              bottom: _navVisible ? 14 : -105,
              child: _buildBottomNavBar(),
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Shared Feed Sliver (List vs 2-Column Grid + Shimmer Loading Skeletons)
  // -------------------------------------------------------------------------
  Widget _buildFeedSliver({
    required List<JavItem> items,
    required bool isLoading,
    required String heroScope,
  }) {
    if (isLoading) {
      if (_isGridView) {
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 0.78,
            ),
            delegate: SliverChildBuilderDelegate(
              (_, _) => const ShimmerCardSkeleton(isGrid: true),
              childCount: 6,
            ),
          ),
        );
      }
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (_, _) => const Padding(
              padding: EdgeInsets.only(bottom: 16),
              child: ShimmerCardSkeleton(isGrid: false),
            ),
            childCount: 4,
          ),
        ),
      );
    }

    if (_isGridView) {
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        sliver: SliverGrid(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: 0.78,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = items[index];
              return JavCard(
                item: item,
                isGrid: true,
                heroScope: heroScope,
                onTap: () => _openItemDetail(item, heroScope: heroScope),
                onUpdateStatus: (st, {favorite}) =>
                    _updateItemStatus(item, st, favorite: favorite),
              );
            },
            childCount: items.length,
          ),
        ),
      );
    }

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      sliver: SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final item = items[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: JavCard(
                item: item,
                isGrid: false,
                heroScope: heroScope,
                onTap: () => _openItemDetail(item, heroScope: heroScope),
                onUpdateStatus: (st, {favorite}) =>
                    _updateItemStatus(item, st, favorite: favorite),
              ),
            );
          },
          childCount: items.length,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // TAB 0: INICIO
  // -------------------------------------------------------------------------
  Widget _buildInicioTab() {
    final continueList = _continueWatchingItems;
    return CustomScrollView(
      controller: _homeScrollCtrl,
      slivers: [
        SliverToBoxAdapter(
          child: Stack(
            children: [
              const SizedBox(
                height: 225,
                width: double.infinity,
                child: CustomPaint(painter: SynthwaveHeaderPainter()),
              ),
              SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'EXPLORA JAV.GURU EN',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.3,
                                    color: Color(0xFFD9CFE8),
                                  ),
                                ),
                                SizedBox(height: 2),
                                GradientText(
                                  'KyouCodeJ',
                                  gradient: AppColors.heroTitleGradient,
                                  style: TextStyle(
                                    fontSize: 38,
                                    height: 1.08,
                                    fontWeight: FontWeight.w900,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: _isGridView ? 'Vista Lista' : 'Vista Cuadrícula',
                            onPressed: _toggleGridView,
                            style: IconButton.styleFrom(
                              backgroundColor: AppColors.card.withValues(alpha: 0.85),
                            ),
                            icon: Icon(
                              _isGridView
                                  ? Icons.view_agenda_rounded
                                  : Icons.grid_view_rounded,
                              color: AppColors.orange,
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: 'Actualizar',
                            onPressed: () =>
                                _loadHomeFeed(page: _homePage, forceRefresh: true),
                            style: IconButton.styleFrom(
                              backgroundColor: AppColors.card.withValues(alpha: 0.85),
                            ),
                            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: _homeCategories.map((cat) {
                            final bool active = !cat.isTagsMenu && _homeCategoryKey == cat.key;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: GestureDetector(
                                onTap: () => _onSelectHomeCategory(cat),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
                                  decoration: BoxDecoration(
                                    gradient: active ? AppColors.badgeGradient : null,
                                    color: active
                                        ? null
                                        : (cat.isTagsMenu
                                            ? const Color(0xFF332255)
                                            : AppColors.card.withValues(alpha: 0.92)),
                                    borderRadius: BorderRadius.circular(22),
                                    border: Border.all(
                                      color: cat.isTagsMenu
                                          ? AppColors.orange.withValues(alpha: 0.65)
                                          : (active
                                              ? Colors.white24
                                              : Colors.white.withValues(alpha: 0.07)),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        cat.icon,
                                        size: 16,
                                        color: cat.isTagsMenu ? AppColors.orange : Colors.white,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        cat.label,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color:
                                              cat.isTagsMenu ? AppColors.orange : Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      if (_homeCategoryKey == 'hot') ...[
                        const SizedBox(height: 10),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final entry in const [
                                ('today', '🔥 Hoy'),
                                ('week', '📅 Semana'),
                                ('month', '📆 Mes'),
                                ('alltime', '🏆 Histórico'),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(
                                      entry.$2,
                                      style: const TextStyle(
                                          fontSize: 12.5, fontWeight: FontWeight.w800),
                                    ),
                                    selected: _hotPeriod == entry.$1,
                                    selectedColor: AppColors.pinkBright,
                                    backgroundColor: AppColors.card,
                                    onSelected: (_) {
                                      setState(() => _hotPeriod = entry.$1);
                                      _loadHomeFeed(page: 1);
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _homeTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                          if (_homeTotalPages > 1)
                            GestureDetector(
                              onTap: () => _showPageJumpDialog(
                                currentPage: _homePage,
                                totalPages: _homeTotalPages,
                                onJump: (p) => _loadHomeFeed(page: p),
                              ),
                              child: Container(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                decoration: BoxDecoration(
                                  color: AppColors.card,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  'Pág. $_homePage / $_homeTotalPages',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.orange,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (continueList.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 2, 18, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.play_circle_filled_rounded,
                          color: AppColors.pinkBright, size: 19),
                      SizedBox(width: 7),
                      Text(
                        'CONTINUAR VIENDO',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.8,
                          color: AppColors.orange,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 148,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: continueList.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (ctx, idx) {
                        final cw = continueList[idx];
                        return GestureDetector(
                          onTap: () => _resumeDirectlyFromHome(cw),
                          onLongPress: () => _openItemDetail(cw, heroScope: 'cw'),
                          child: Container(
                            width: 192,
                            decoration: BoxDecoration(
                              color: AppColors.card,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: AppColors.pink.withValues(alpha: 0.4),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Stack(
                                  children: [
                                    SizedBox(
                                      height: 102,
                                      width: double.infinity,
                                      child: cw.bestImage != null
                                          ? JavNetworkImage(imageUrl: cw.bestImage!)
                                          : Container(color: AppColors.cardElevated),
                                    ),
                                    Positioned.fill(
                                      child: Container(
                                        color: Colors.black.withValues(alpha: 0.22),
                                        child: const Center(
                                          child: Icon(Icons.play_circle_fill_rounded,
                                              size: 40, color: Colors.white),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: 6,
                                      left: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          gradient: AppColors.badgeGradient,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          cw.code,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w900,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: 4,
                                      right: 4,
                                      child: GestureDetector(
                                        onTap: () {
                                          setState(() {
                                            cw.lastPositionMs = 0;
                                            cw.durationMs = 0;
                                          });
                                          DatabaseService.upsertItem(cw);
                                        },
                                        child: Container(
                                          padding: const EdgeInsets.all(4),
                                          decoration: BoxDecoration(
                                            color: Colors.black.withValues(alpha: 0.65),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const Icon(Icons.close_rounded,
                                              size: 14, color: Colors.white70),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      bottom: 6,
                                      right: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.72),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          formatDurationMs(cw.lastPositionMs),
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: LinearProgressIndicator(
                                        value: cw.watchProgress,
                                        minHeight: 3.5,
                                        backgroundColor: Colors.black54,
                                        color: AppColors.pinkBright,
                                      ),
                                    ),
                                  ],
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 6),
                                    child: Text(
                                      cw.cleanTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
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
              ),
            ),
          ),
        if (_homeError != null && !_isLoadingHome)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 10, 32, 120),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const ScallopBadge(
                    size: 105,
                    gradient: AppColors.badgeGradient,
                    child: Icon(Icons.wifi_off_rounded, size: 42, color: Colors.white),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _homeError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 15.5, color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: () => _loadHomeFeed(page: _homePage, forceRefresh: true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.pink,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Reintentar'),
                  ),
                ],
              ),
            ),
          )
        else ...[
          _buildFeedSliver(
            items: _homeItems,
            isLoading: _isLoadingHome,
            heroScope: 'home',
          ),
          if (!_isLoadingHome && _homeTotalPages > 1)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 125),
                child: PaginationBar(
                  currentPage: _homePage,
                  totalPages: _homeTotalPages,
                  onPageSelected: (p) => _loadHomeFeed(page: p),
                  onJumpTap: () => _showPageJumpDialog(
                    currentPage: _homePage,
                    totalPages: _homeTotalPages,
                    onJump: (p) => _loadHomeFeed(page: p),
                  ),
                ),
              ),
            )
          else
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ],
    );
  }

  // -------------------------------------------------------------------------
  // TAGS Mini-Menu Bottom Sheet
  // -------------------------------------------------------------------------
  void _showTagsDirectorySheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) {
        String selectedTaxType = 'tags';
        String filterQuery = '';
        List<FilterLink> items = [];
        bool loading = true;
        bool initialized = false;

        const taxOptions = [
          ('tags', 'Por Tag', Icons.sell_rounded),
          ('actress', 'Por Actriz', Icons.face_retouching_natural_rounded),
          ('actor', 'Por Actor', Icons.person_rounded),
          ('label', 'Por Sello (Label)', Icons.confirmation_number_rounded),
          ('maker', 'Por Estudio (Maker)', Icons.business_rounded),
          ('series', 'Por Serie', Icons.collections_bookmark_rounded),
          ('full_tags', 'Todos los Tags', Icons.list_alt_rounded),
        ];

        return StatefulBuilder(
          builder: (context, setModalState) {
            Future<void> loadTaxonomy() async {
              setModalState(() => loading = true);
              try {
                final res = await GuruApiService.fetchTaxonomy(
                  type: selectedTaxType,
                  query: filterQuery,
                );
                setModalState(() {
                  items = res;
                  loading = false;
                });
              } catch (_) {
                setModalState(() {
                  items = [];
                  loading = false;
                });
              }
            }

            if (!initialized) {
              initialized = true;
              Future.microtask(loadTaxonomy);
            }

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.82,
              minChildSize: 0.5,
              maxChildSize: 0.94,
              builder: (context, scrollController) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                  child: Column(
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
                      const GradientText(
                        'Explorar Categorías y Tags',
                        gradient: AppColors.headerTitleGradient,
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: taxOptions.map((opt) {
                            final bool active = selectedTaxType == opt.$1;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                avatar: Icon(opt.$3, size: 16, color: Colors.white),
                                label: Text(
                                  opt.$2,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800, fontSize: 13),
                                ),
                                selected: active,
                                selectedColor: AppColors.pinkBright,
                                backgroundColor: AppColors.card,
                                onSelected: (_) {
                                  selectedTaxType = opt.$1;
                                  loadTaxonomy();
                                },
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        onChanged: (val) {
                          filterQuery = val;
                          loadTaxonomy();
                        },
                        style: const TextStyle(color: Colors.white),
                        decoration: InputDecoration(
                          filled: true,
                          fillColor: AppColors.card,
                          hintText: 'Filtrar por nombre...',
                          hintStyle: const TextStyle(color: AppColors.textMuted),
                          prefixIcon:
                              const Icon(Icons.search_rounded, color: AppColors.pinkBright),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(22),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: loading
                            ? const Center(
                                child: CircularProgressIndicator(color: AppColors.pinkBright),
                              )
                            : items.isEmpty
                                ? const Center(
                                    child: Text(
                                      'No se encontraron elementos.',
                                      style: TextStyle(color: AppColors.textSecondary),
                                    ),
                                  )
                                : ListView.separated(
                                    controller: scrollController,
                                    itemCount: items.length,
                                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                                    itemBuilder: (context, idx) {
                                      final entry = items[idx];
                                      return ListTile(
                                        tileColor: AppColors.card,
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(18),
                                        ),
                                        title: Text(
                                          entry.name,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        trailing: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (entry.count != null && entry.count!.isNotEmpty)
                                              Container(
                                                padding: const EdgeInsets.symmetric(
                                                    horizontal: 10, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: AppColors.bg,
                                                  borderRadius: BorderRadius.circular(12),
                                                ),
                                                child: Text(
                                                  entry.count!,
                                                  style: const TextStyle(
                                                    color: AppColors.orange,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                                ),
                                              ),
                                            const SizedBox(width: 6),
                                            const Icon(Icons.chevron_right_rounded,
                                                color: Colors.white54),
                                          ],
                                        ),
                                        onTap: () {
                                          Navigator.pop(context);
                                          _applyFilterInSearch(entry, typeLabel: 'Filtro');
                                        },
                                      );
                                    },
                                  ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  // -------------------------------------------------------------------------
  // TAB 1: BUSCAR (Smart Clipboard Detector + Search History + Filters + Pagination)
  // -------------------------------------------------------------------------
  Widget _buildBuscarTab() {
    return CustomScrollView(
      controller: _searchScrollCtrl,
      slivers: [
        SliverToBoxAdapter(
          child: Stack(
            children: [
              const SizedBox(
                height: 270,
                width: double.infinity,
                child: CustomPaint(painter: SynthwaveHeaderPainter()),
              ),
              SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'BIENVENIDO A',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 1.3,
                                    color: Color(0xFFD9CFE8),
                                  ),
                                ),
                                SizedBox(height: 2),
                                GradientText(
                                  'KyouCodeJ',
                                  gradient: AppColors.heroTitleGradient,
                                  style: TextStyle(
                                    fontSize: 44,
                                    height: 1.08,
                                    fontWeight: FontWeight.w900,
                                    fontStyle: FontStyle.italic,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_hasSearched)
                            IconButton(
                              tooltip: _isGridView ? 'Vista Lista' : 'Vista Cuadrícula',
                              onPressed: _toggleGridView,
                              style: IconButton.styleFrom(
                                backgroundColor: AppColors.card.withValues(alpha: 0.85),
                              ),
                              icon: Icon(
                                _isGridView
                                    ? Icons.view_agenda_rounded
                                    : Icons.grid_view_rounded,
                                color: AppColors.orange,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Busca por código y arma tu lista',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFFEBE4F7),
                        ),
                      ),
                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            child: Container(
                              height: 58,
                              decoration: BoxDecoration(
                                color: const Color(0xFF231938).withValues(alpha: 0.94),
                                borderRadius: BorderRadius.circular(29),
                              ),
                              padding: const EdgeInsets.symmetric(horizontal: 18),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.search_rounded,
                                    color: Color(0xFFD2C9E8),
                                    size: 24,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: TextField(
                                      controller: _searchController,
                                      textInputAction: TextInputAction.search,
                                      onSubmitted: (_) {
                                        setState(() {
                                          _activeSearchFilter = null;
                                          _activeSearchFilterType = null;
                                        });
                                        _runSearch(page: 1);
                                      },
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                      decoration: const InputDecoration(
                                        hintText: 'Ej. MIDE-707',
                                        hintStyle: TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFFB5ABC9),
                                        ),
                                        border: InputBorder.none,
                                        isDense: true,
                                      ),
                                    ),
                                  ),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _searchController,
                                    builder: (context, value, _) {
                                      if (value.text.isEmpty && _activeSearchFilter == null) {
                                        return const SizedBox.shrink();
                                      }
                                      return GestureDetector(
                                        onTap: () {
                                          _searchController.clear();
                                          setState(() {
                                            _activeSearchFilter = null;
                                            _activeSearchFilterType = null;
                                            _hasSearched = false;
                                            _searchResults = [];
                                            _searchError = null;
                                          });
                                        },
                                        child: const Icon(
                                          Icons.close_rounded,
                                          color: Color(0xFFB5ABC9),
                                          size: 20,
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          GestureDetector(
                            onTap: () {
                              if (_searchController.text.trim().isNotEmpty) {
                                setState(() {
                                  _activeSearchFilter = null;
                                  _activeSearchFilterType = null;
                                });
                              }
                              _runSearch(page: 1);
                            },
                            child: const ScallopBadge(
                              size: 58,
                              color: AppColors.pinkBright,
                              child: Icon(
                                Icons.search_rounded,
                                color: Color(0xFF1A0F2E),
                                size: 26,
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Smart Clipboard Code Detector Banner
                      if (_clipboardDetectedCode != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                          decoration: BoxDecoration(
                            color: AppColors.cardElevated,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: AppColors.orange.withValues(alpha: 0.7)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.content_paste_search_rounded,
                                  color: AppColors.orange, size: 19),
                              const SizedBox(width: 8),
                              Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    final code = _clipboardDetectedCode!;
                                    _searchController.text = code;
                                    setState(() {
                                      _activeSearchFilter = null;
                                      _activeSearchFilterType = null;
                                      _dismissedClipboardCode = code;
                                      _clipboardDetectedCode = null;
                                    });
                                    _runSearch(page: 1);
                                  },
                                  child: Text(
                                    'Buscar código copiado: $_clipboardDetectedCode',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                              ),
                              GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _dismissedClipboardCode = _clipboardDetectedCode;
                                    _clipboardDetectedCode = null;
                                  });
                                },
                                child: const Icon(Icons.close_rounded,
                                    color: Colors.white54, size: 18),
                              ),
                            ],
                          ),
                        ),
                      ],

                      // Active Filter Banner
                      if (_activeSearchFilter != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          decoration: BoxDecoration(
                            gradient: AppColors.badgeGradient,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.filter_alt_rounded,
                                  color: Colors.white, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${_activeSearchFilterType ?? "Filtro"}: ${_activeSearchFilter!.name}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _activeSearchFilter = null;
                                    _activeSearchFilterType = null;
                                    _hasSearched = false;
                                    _searchResults = [];
                                  });
                                },
                                child: const Icon(Icons.close_rounded,
                                    color: Colors.white, size: 20),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!_hasSearched && !_isSearching)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 6, 24, 120),
              child: Column(
                children: [
                  if (_searchHistory.isNotEmpty) ...[
                    Row(
                      children: [
                        const Text(
                          'BÚSQUEDAS RECIENTES',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.9,
                            color: AppColors.pink,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () async {
                            await DatabaseService.clearSearchHistory();
                            if (mounted) setState(() => _searchHistory = []);
                          },
                          child: const Text(
                            'Limpiar',
                            style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.textMuted,
                                fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _searchHistory.map((q) {
                          return InputChip(
                            backgroundColor: AppColors.card,
                            label: Text(
                              q,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13),
                            ),
                            avatar: const Icon(Icons.history_rounded,
                                size: 15, color: AppColors.orange),
                            deleteIcon: const Icon(Icons.close_rounded,
                                size: 15, color: Colors.white54),
                            onPressed: () {
                              _searchController.text = q;
                              setState(() {
                                _activeSearchFilter = null;
                                _activeSearchFilterType = null;
                              });
                              _runSearch(page: 1);
                            },
                            onDeleted: () async {
                              await DatabaseService.removeSearchQuery(q);
                              final hist = await DatabaseService.getSearchHistory();
                              if (mounted) setState(() => _searchHistory = hist);
                            },
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 22),
                  ],
                  const Spacer(),
                  const ScallopBadge(
                    size: 126,
                    gradient: AppColors.badgeGradient,
                    child: Icon(Icons.search_rounded, size: 50, color: Colors.white),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Busca tu primer código',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Escribe un código como MIDE-707 y\nguárdalo como Pendiente, Viendo, Visto o\nFavorito.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                ],
              ),
            ),
          )
        else if (_searchError != null && !_isSearching)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 10, 32, 120),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const ScallopBadge(
                    size: 110,
                    gradient: AppColors.badgeGradient,
                    child: Icon(Icons.wifi_off_rounded, size: 44, color: Colors.white),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    _searchError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    onPressed: () => _runSearch(page: _searchPage),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.pink,
                      foregroundColor: Colors.white,
                    ),
                    child: const Text('Reintentar'),
                  ),
                ],
              ),
            ),
          )
        else if (!_isSearching && _searchResults.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(32, 10, 32, 120),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ScallopBadge(
                    size: 118,
                    gradient: AppColors.badgeGradient,
                    child: Icon(Icons.search_off_rounded, size: 48, color: Colors.white),
                  ),
                  SizedBox(height: 22),
                  Text(
                    'No se encontraron resultados',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'Verifica el código e intenta de nuevo (ej. MIDE-707).',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 15, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
          )
        else ...[
          _buildFeedSliver(
            items: _searchResults,
            isLoading: _isSearching,
            heroScope: 'search',
          ),
          if (!_isSearching && _searchTotalPages > 1)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 125),
                child: PaginationBar(
                  currentPage: _searchPage,
                  totalPages: _searchTotalPages,
                  onPageSelected: (p) => _runSearch(page: p),
                  onJumpTap: () => _showPageJumpDialog(
                    currentPage: _searchPage,
                    totalPages: _searchTotalPages,
                    onJump: (p) => _runSearch(page: p),
                  ),
                ),
              ),
            )
          else
            const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ],
    );
  }

  void _showPageJumpDialog({
    required int currentPage,
    required int totalPages,
    required ValueChanged<int> onJump,
  }) {
    final controller = TextEditingController(text: '$currentPage');
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('Ir a la página', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: '1 - $totalPages',
            hintStyle: const TextStyle(color: AppColors.textMuted),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () {
              final val = int.tryParse(controller.text.trim());
              if (val != null && val >= 1 && val <= totalPages) {
                Navigator.pop(context);
                onJump(val);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.pinkBright,
              foregroundColor: Colors.white,
            ),
            child: const Text('Ir'),
          ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // TAB 2: MI LISTA (SQLite + Internal Search + Rating Sort + Grid/List Toggle)
  // -------------------------------------------------------------------------
  Widget _buildMiListaTab() {
    final totalSaved = _savedMap.length;
    final filtered = _filteredSavedItems;

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 16, 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const GradientText(
                        'Mi lista',
                        gradient: AppColors.headerTitleGradient,
                        style: TextStyle(
                          fontSize: 38,
                          fontWeight: FontWeight.w900,
                          fontStyle: FontStyle.italic,
                          height: 1.1,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '$totalSaved ${totalSaved == 1 ? 'título guardado' : 'títulos guardados'}',
                        style: const TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: _isGridView ? 'Vista Lista' : 'Vista Cuadrícula',
                  onPressed: _toggleGridView,
                  icon: Icon(
                    _isGridView ? Icons.view_agenda_rounded : Icons.grid_view_rounded,
                    color: AppColors.orange,
                    size: 25,
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (val) => setState(() => _sortBy = val),
                  color: AppColors.card,
                  icon: const Icon(Icons.sort_rounded, color: Colors.white, size: 28),
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'recientes',
                      child: Row(
                        children: [
                          Icon(Icons.access_time_rounded,
                              size: 18,
                              color:
                                  _sortBy == 'recientes' ? AppColors.pink : Colors.white70),
                          const SizedBox(width: 10),
                          const Text('Más recientes'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'rating',
                      child: Row(
                        children: [
                          Icon(Icons.star_rounded,
                              size: 18,
                              color: _sortBy == 'rating' ? Colors.amber : Colors.white70),
                          const SizedBox(width: 10),
                          const Text('Mejor calificados'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'codigo',
                      child: Row(
                        children: [
                          Icon(Icons.sort_by_alpha_rounded,
                              size: 18,
                              color: _sortBy == 'codigo' ? AppColors.pink : Colors.white70),
                          const SizedBox(width: 10),
                          const Text('Por código (A-Z)'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'fecha',
                      child: Row(
                        children: [
                          Icon(Icons.calendar_today_rounded,
                              size: 18,
                              color: _sortBy == 'fecha' ? AppColors.pink : Colors.white70),
                          const SizedBox(width: 10),
                          const Text('Fecha de lanzamiento'),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Internal search bar inside Mi lista (only shown when user has saved items)
          if (totalSaved > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 6),
              child: Container(
                height: 46,
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(23),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    const Icon(Icons.search_rounded, color: AppColors.textMuted, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _listSearchController,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(color: Colors.white, fontSize: 14.5),
                        decoration: const InputDecoration(
                          hintText: 'Filtrar en mi lista (código, actriz, nota...)',
                          hintStyle: TextStyle(color: AppColors.textMuted, fontSize: 14),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ),
                    ),
                    if (_listSearchController.text.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          _listSearchController.clear();
                          setState(() {});
                        },
                        child: const Icon(Icons.close_rounded,
                            color: AppColors.textMuted, size: 18),
                      ),
                  ],
                ),
              ),
            ),

          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Row(
              children: [
                _buildFilterChip('Todos', label: 'Todos'),
                const SizedBox(width: 10),
                _buildFilterChip('Viendo', label: 'Viendo'),
                const SizedBox(width: 10),
                _buildFilterChip('Pendiente', label: 'Pendiente'),
                const SizedBox(width: 10),
                _buildFilterChip('Visto', label: 'Visto'),
                const SizedBox(width: 10),
                _buildFilterChip('Favorito', label: 'Favorito', icon: Icons.favorite_rounded),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: filtered.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(32, 0, 32, 110),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const ScallopBadge(
                            size: 132,
                            gradient: AppColors.badgeGradient,
                            child: Icon(
                              Icons.video_library_rounded,
                              size: 50,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            totalSaved == 0 ? 'Tu lista está vacía' : 'Sin coincidencias',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            totalSaved == 0
                                ? 'Busca un código y márcalo como Pendiente,\nViendo, Visto o Favorito.'
                                : 'Prueba limpiando el filtro o buscando otro término.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 15.5,
                              height: 1.42,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : CustomScrollView(
                    controller: _listScrollCtrl,
                    slivers: [
                      _buildFeedSliver(
                        items: filtered,
                        isLoading: false,
                        heroScope: 'list',
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 120)),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(String key, {required String label, IconData? icon}) {
    final bool selected = _selectedFilter == key;
    return GestureDetector(
      onTap: () => setState(() => _selectedFilter = key),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
        decoration: BoxDecoration(
          color: selected ? AppColors.pinkBright : AppColors.card,
          borderRadius: BorderRadius.circular(26),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 17, color: Colors.white),
              const SizedBox(width: 7),
            ],
            Text(
              label,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // TAB 3: AJUSTES (Privacidad + Actualizaciones GitHub OTA + Acerca de)
  // -------------------------------------------------------------------------
  Widget _buildAjustesTab() {
    return SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 130),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const GradientText(
              'Ajustes',
              gradient: AppColors.headerTitleGradient,
              style: TextStyle(
                fontSize: 38,
                fontWeight: FontWeight.w900,
                fontStyle: FontStyle.italic,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 26),
            const Text(
              'PRIVACIDAD',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.pink,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Row(
                children: [
                  const ScallopBadge(
                    size: 52,
                    color: AppColors.amberBrown,
                    child: Icon(
                      Icons.fingerprint_rounded,
                      color: AppColors.amberIcon,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 16),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Bloquear KyouCodeJ',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Pide tu huella, rostro, PIN o patrón al abrir y oculta la app en recientes',
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.35,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Switch(
                    value: _lockEnabled,
                    onChanged: _toggleLock,
                    activeThumbColor: Colors.white,
                    activeTrackColor: AppColors.pink,
                    inactiveThumbColor: const Color(0xFF968CB2),
                    inactiveTrackColor: const Color(0xFF2B2142),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'REPRODUCCIÓN',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.pink,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Servidor preferido',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Elige un servidor por defecto para entrar directo al reproductor sin preguntar cada vez.',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: AppColors.textSecondary,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _preferredServerOptions.map((opt) {
                      final code = opt['code'];
                      final selected = _preferredServer == code;
                      return ChoiceChip(
                        label: Text(
                          opt['label']!,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: selected ? Colors.white : AppColors.textSecondary,
                          ),
                        ),
                        selected: selected,
                        selectedColor: AppColors.pinkBright,
                        backgroundColor: AppColors.cardElevated,
                        onSelected: (_) => _setPreferredServer(code),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'ALMACENAMIENTO',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.pink,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const ScallopBadge(
                        size: 48,
                        color: AppColors.cardElevated,
                        child: Icon(Icons.cleaning_services_rounded,
                            color: AppColors.orange, size: 23),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Caché e Historial',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            Text(
                              'Portadas en caché: ${_formatBytes(_cacheBytes)}',
                              style: const TextStyle(
                                  fontSize: 13.5, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isClearingCache ? null : _clearImageCache,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.cardElevated,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20)),
                          ),
                          icon: _isClearingCache
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.delete_sweep_rounded,
                                  size: 18, color: AppColors.orange),
                          label: const Text('Limpiar caché',
                              style: TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _continueWatchingItems.isEmpty
                              ? null
                              : () async {
                                  await DatabaseService.clearPlaybackHistory(
                                      _savedMap.values);
                                  if (!mounted) return;
                                  setState(() {});
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      backgroundColor: AppColors.cardElevated,
                                      behavior: SnackBarBehavior.floating,
                                      content: Text(
                                        'Historial de reproducción limpiado.',
                                        style: TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  );
                                },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF4C1D2D),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20)),
                          ),
                          icon: const Icon(Icons.history_toggle_off_rounded,
                              size: 18, color: AppColors.pinkBright),
                          label: const Text('Limpiar historial',
                              style: TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'ACTUALIZACIONES',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.pink,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      const ScallopBadge(
                        size: 52,
                        color: Color(0xFF2E2448),
                        child: Icon(
                          Icons.system_update_rounded,
                          color: Colors.white,
                          size: 25,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Versión instalada: $_installedVersion',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                            if (_availableUpdate != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  '¡Nueva versión v${_availableUpdate!.version} disponible!',
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.orange,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton.icon(
                      onPressed: _checkingUpdate ? null : _manualCheckForUpdate,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _availableUpdate != null
                            ? AppColors.pinkBright
                            : AppColors.amberBrown,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(27),
                        ),
                      ),
                      icon: _checkingUpdate
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.2, color: Colors.white),
                            )
                          : const Icon(Icons.system_update_rounded, size: 22),
                      label: Text(
                        _checkingUpdate
                            ? 'Buscando en GitHub...'
                            : (_availableUpdate != null
                                ? 'Actualizar a v${_availableUpdate!.version}'
                                : 'Buscar actualización'),
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),
            const Text(
              'ACERCA DE',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: AppColors.pink,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.card,
                borderRadius: BorderRadius.circular(26),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const GradientText(
                    'KyouCodeJ',
                    gradient: AppColors.headerTitleGradient,
                    style: TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Versión instalada: $_installedVersion',
                    style: const TextStyle(
                      fontSize: 16.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // BOTTOM FLOATING NAVIGATION BAR (Auto-hides on scroll + Update dot on Ajustes)
  // -------------------------------------------------------------------------
  Widget _buildBottomNavBar() {
    return Container(
      height: 78,
      decoration: BoxDecoration(
        color: AppColors.navBg.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(39),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 20,
            offset: Offset(0, 6),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          _buildNavItem(
            index: 0,
            label: 'Inicio',
            icon: Icons.home_outlined,
            activeIcon: Icons.home_rounded,
          ),
          _buildNavItem(
            index: 1,
            label: 'Buscar',
            icon: Icons.search_rounded,
            activeIcon: Icons.search_rounded,
          ),
          _buildNavItem(
            index: 2,
            label: 'Mi lista',
            icon: Icons.video_library_outlined,
            activeIcon: Icons.video_library_rounded,
          ),
          _buildNavItem(
            index: 3,
            label: 'Ajustes',
            icon: Icons.settings_outlined,
            activeIcon: Icons.settings_rounded,
            showDot: _availableUpdate != null,
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem({
    required int index,
    required String label,
    required IconData icon,
    required IconData activeIcon,
    bool showDot = false,
  }) {
    final bool selected = _currentIndex == index;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (_currentIndex == index) {
            final ctrl = index == 0
                ? _homeScrollCtrl
                : (index == 1 ? _searchScrollCtrl : (index == 2 ? _listScrollCtrl : null));
            if (ctrl != null && ctrl.hasClients) {
              ctrl.animateTo(
                0,
                duration: const Duration(milliseconds: 350),
                curve: Curves.easeOutCubic,
              );
            }
          } else {
            setState(() {
              _currentIndex = index;
              _navVisible = true;
            });
            if (index == 3) _refreshCacheSize();
          }
        },
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 58,
                  height: 34,
                  decoration: BoxDecoration(
                    color: selected ? AppColors.pinkBright : Colors.transparent,
                    borderRadius: BorderRadius.circular(17),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    selected ? activeIcon : icon,
                    size: 22,
                    color: selected ? const Color(0xFF1A0F2E) : Colors.white,
                  ),
                ),
                if (showDot)
                  Positioned(
                    right: 6,
                    top: 2,
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: const BoxDecoration(
                        color: AppColors.orange,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: selected ? AppColors.orange : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
