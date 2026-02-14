import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart';

import 'track_manager.dart';
import 'ble/ble_manager.dart';
import 'screens/ble_scan_screen.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Velo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2196F3),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2196F3),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const MapScreen(),
    );
  }
}

/// 地图瓦片配置
class TileConfig {
  static const String primaryTileUrl =
      'https://map.stzo.cn/voyager/{z}/{x}/{y}.png';
  static const String darkTileUrl = 'https://map.stzo.cn/dark/{z}/{x}/{y}.png';

  static const int maxCacheSizeMB = 500;
  static const int cacheTTLDays = 30;
}

/// ============================================================
/// 全局缓存管理器 (单例)
/// ============================================================
class TileCacheManager {
  static TileCacheManager? _instance;
  static TileCacheManager get instance => _instance ??= TileCacheManager._();

  TileCacheManager._();

  Directory? _cacheDir;
  http.Client _client = http.Client();
  bool _initialized = false;

  // 内存缓存
  final Map<String, Uint8List> _memoryCache = {};
  static const int _maxMemoryCacheItems = 200;

  // 请求去重（防止同时请求相同瓦片）
  final Map<String, Future<Uint8List?>> _pendingRequests = {};

  // 统计
  int hitMemory = 0;
  int hitFile = 0;
  int hitNetwork = 0;

  // 并发限制 (最多同时 10 个网络请求)
  static const int _maxConcurrentRequests = 10;
  int _activeRequests = 0;
  final List<Completer<void>> _requestQueue = [];

  // 请求代数 (用于取消过时请求)
  int _requestGeneration = 0;

  Future<void> init() async {
    if (_initialized) return;

    final appCacheDir = await getApplicationCacheDirectory();
    _cacheDir = Directory('${appCacheDir.path}/map_tiles');

    if (!await _cacheDir!.exists()) {
      await _cacheDir!.create(recursive: true);
    }

    _initialized = true;
    debugPrint('[Cache] 初始化完成: ${_cacheDir!.path}');
  }

  String _urlToKey(String url) {
    return md5.convert(utf8.encode(url)).toString();
  }

  File _getCacheFile(String url) {
    final key = _urlToKey(url);
    return File('${_cacheDir!.path}/$key.png');
  }

  /// 获取瓦片 (缓存优先，有请求去重)
  Future<Uint8List?> getTile(String url) async {
    if (!_initialized) await init();

    final key = _urlToKey(url);

    // 1. 内存缓存
    if (_memoryCache.containsKey(key)) {
      hitMemory++;
      debugPrint('[Cache] 内存命中: $key');
      return _memoryCache[key];
    }

    // 2. 文件缓存
    final cacheFile = _getCacheFile(url);
    if (await cacheFile.exists()) {
      try {
        final bytes = await cacheFile.readAsBytes();
        if (bytes.isNotEmpty) {
          _addToMemoryCache(key, bytes);
          hitFile++;
          debugPrint('[Cache] 文件命中: $key');
          return bytes;
        }
      } catch (e) {
        debugPrint('[Cache] 读取文件失败: $e');
      }
    }

    // 3. 请求去重：如果正在请求同一个 URL，等待结果
    if (_pendingRequests.containsKey(url)) {
      debugPrint('[Cache] 等待已有请求: $key');
      return _pendingRequests[url];
    }

    // 4. 网络请求 (带并发限制)
    final future = _fetchWithThrottle(url, key, cacheFile);
    _pendingRequests[url] = future;

    try {
      return await future;
    } finally {
      _pendingRequests.remove(url);
    }
  }

  Future<Uint8List?> _fetchFromNetwork(
      String url, String key, File cacheFile) async {
    try {
      debugPrint('[Cache] 网络请求: $key');
      final response =
          await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 8));

      if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
        final bytes = response.bodyBytes;

        // 保存到文件
        try {
          await cacheFile.writeAsBytes(bytes);
          debugPrint('[Cache] 已保存到文件: $key');
        } catch (e) {
          debugPrint('[Cache] 保存文件失败: $e');
        }

        // 保存到内存
        _addToMemoryCache(key, bytes);
        hitNetwork++;

        return bytes;
      }
    } catch (e) {
      debugPrint('[Cache] 网络请求失败: $e');
      // 网络错误时重建 HTTP Client (处理基站切换导致的半开连接)
      if (e is SocketException || e is http.ClientException) {
        _client.close();
        _client = http.Client();
        debugPrint('[Cache] 已重建 HTTP Client');
      }
    }

    return null;
  }

  Future<Uint8List?> _fetchWithThrottle(
      String url, String key, File cacheFile) async {
    // 记录发起请求时的代数
    final myGeneration = _requestGeneration;

    // 等待获取执行槽位
    if (_activeRequests >= _maxConcurrentRequests) {
      final completer = Completer<void>();
      _requestQueue.add(completer);
      await completer.future;
    }

    // 如果代数已更新 (发生了长距离跳转), 放弃此请求
    if (myGeneration != _requestGeneration) {
      debugPrint('[Cache] 跳过过时请求: $key');
      return null;
    }

    _activeRequests++;
    try {
      return await _fetchFromNetwork(url, key, cacheFile);
    } finally {
      _activeRequests--;
      // 释放下一个等待的请求
      if (_requestQueue.isNotEmpty) {
        _requestQueue.removeAt(0).complete();
      }
    }
  }

  /// 取消所有待处理的瓦片请求 (长距离跳转时调用)
  void cancelPendingRequests() {
    _requestGeneration++;
    // 释放所有等待中的请求 (让它们可以检查代数并退出)
    for (final completer in _requestQueue) {
      completer.complete();
    }
    _requestQueue.clear();
    _pendingRequests.clear();
    debugPrint('[Cache] 已取消待处理请求, 新代数: $_requestGeneration');
  }

  void _addToMemoryCache(String key, Uint8List bytes) {
    // 简单 LRU：超过限制时清除一半
    if (_memoryCache.length >= _maxMemoryCacheItems) {
      final keysToRemove =
          _memoryCache.keys.take(_maxMemoryCacheItems ~/ 2).toList();
      for (final k in keysToRemove) {
        _memoryCache.remove(k);
      }
    }
    _memoryCache[key] = bytes;
  }

  /// 强制刷新（清空内存缓存）
  void clearMemoryCache() {
    _memoryCache.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    hitMemory = 0;
    hitFile = 0;
    hitNetwork = 0;
    debugPrint('[Cache] 内存缓存已清空');
  }

  /// 清空所有缓存
  Future<void> clearAllCache() async {
    clearMemoryCache();

    if (_cacheDir != null && await _cacheDir!.exists()) {
      await for (var entity in _cacheDir!.list()) {
        if (entity is File) {
          await entity.delete();
        }
      }
    }
    debugPrint('[Cache] 全部缓存已清空');
  }

  /// 获取统计
  Future<Map<String, dynamic>> getStats() async {
    int fileCount = 0;
    int totalSize = 0;

    if (_cacheDir != null && await _cacheDir!.exists()) {
      await for (var entity in _cacheDir!.list()) {
        if (entity is File) {
          fileCount++;
          totalSize += await entity.length();
        }
      }
    }

    return {
      'memoryCount': _memoryCache.length,
      'fileCount': fileCount,
      'totalSizeMB': (totalSize / 1024 / 1024).toStringAsFixed(1),
      'hitMemory': hitMemory,
      'hitFile': hitFile,
      'hitNetwork': hitNetwork,
    };
  }
}

/// ============================================================
/// 使用全局缓存的瓦片提供者
/// ============================================================
class CachedTileProvider extends TileProvider {
  final int version;

  CachedTileProvider({this.version = 0});

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    return _CachedTileImage(url, version);
  }
}

class _CachedTileImage extends ImageProvider<_CachedTileImage> {
  final String url;
  final int version;

  const _CachedTileImage(this.url, this.version);

  @override
  Future<_CachedTileImage> obtainKey(ImageConfiguration configuration) {
    return Future.value(this);
  }

  @override
  ImageStreamCompleter loadImage(
      _CachedTileImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    // 最多重试2次（共3次尝试），应对网络波动
    for (int attempt = 0; attempt < 3; attempt++) {
      final bytes = await TileCacheManager.instance.getTile(url);
      if (bytes != null && bytes.isNotEmpty) {
        final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        return decode(buffer);
      }
      if (attempt < 2) {
        await Future.delayed(Duration(milliseconds: 500 * (attempt + 1)));
      }
    }
    throw Exception('无法加载瓦片: $url');
  }

  @override
  bool operator ==(Object other) {
    return other is _CachedTileImage &&
        other.url == url &&
        other.version == version;
  }

  @override
  int get hashCode => Object.hash(url, version);
}

/// ============================================================
/// 地图页面
/// ============================================================
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with TickerProviderStateMixin {
  final MapController _mapController = MapController();

  LatLng? _currentLocation;
  bool _isLoading = true;
  bool _cacheReady = false;
  String? _errorMessage;
  bool _isRefreshing = false;

  StreamSubscription<Position>? _positionStreamSubscription;
  double _currentSpeed = 0.0; // km/h

  // 轨迹记录
  bool _isRecording = false;
  TrackSession? _currentSession;
  final List<LatLng> _currentPath = [];

  // 轨迹回放
  TrackSession? _playbackTrack;
  int _playbackIndex = 0;
  bool _isPlaying = false;

  // 平滑回放相关
  AnimationController? _playbackController;
  LatLng? _playbackLocation;
  double _playbackSpeed = 1.0;

  void _toggleRecording() {
    setState(() {
      _isRecording = !_isRecording;
    });

    // Update PiP actions (fire and forget, no await)
    platform.invokeMethod(
        'updatePipActions', {'isRecording': _isRecording}).catchError((_) {});

    // NOTE: Don't call _updateFloatingData() here - the Service already
    // did an optimistic update. The next timer tick will sync the state.

    if (_isRecording) {
      _currentSession = TrackSession(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        startTime: DateTime.now().millisecondsSinceEpoch,
      );
      _currentPath.clear();
      if (_currentLocation != null) {
        _addTrackPoint(_currentLocation!, _currentSpeed);
      }
    } else {
      if (_currentSession != null) {
        _currentSession!.endTime = DateTime.now().millisecondsSinceEpoch;
        // Save asynchronously to avoid blocking
        final session = _currentSession!;
        _currentSession = null;
        Future.microtask(() async {
          await TrackManager.instance.saveTrack(session);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('轨迹已保存')),
            );
          }
        });
      }
    }
  }

  void _addTrackPoint(LatLng pos, double speed) {
    if (!_isRecording || _currentSession == null) return;

    final point = TrackPoint(
      lat: pos.latitude,
      lng: pos.longitude,
      speed: speed,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    _currentSession!.points.add(point);
    _currentPath.add(pos);

    // 更新距离 (简单计算)
    if (_currentSession!.points.length > 1) {
      final last = _currentSession!.points[_currentSession!.points.length - 2];
      final dist = const Distance().as(
        LengthUnit.Meter,
        LatLng(last.lat, last.lng),
        pos,
      );
      _currentSession!.distance += dist;
    }
  }

  void _enterPlaybackMode(TrackSession track) {
    setState(() {
      _playbackTrack = track;
      _playbackIndex = 0;
      _isPlaying = false;
      _playbackLocation = LatLng(track.points[0].lat, track.points[0].lng);
      _currentLocation = _playbackLocation; // 临时覆盖当前位置用于显示
      _currentSpeed = track.points[0].speed;
    });
    _smartMapMove(_playbackLocation!, 16);
  }

  void _exitPlaybackMode() {
    _stopPlayback();
    setState(() {
      _playbackTrack = null;
      _playbackLocation = null;
      _currentLocation = null; // 恢复
    });
    _startLocationStream(); // 重新开始定位
  }

  void _togglePlayback() {
    if (_isPlaying) {
      _pausePlayback();
    } else {
      _startPlayback();
    }
  }

  void _startPlayback() {
    if (_playbackTrack == null) return;

    // 如果已经在最后，重置
    if (_playbackIndex >= _playbackTrack!.points.length - 1) {
      if (!mounted) return;
      final startLoc =
          LatLng(_playbackTrack!.points[0].lat, _playbackTrack!.points[0].lng);
      setState(() {
        _playbackIndex = 0;
      });
      _playbackLocationNotifier.value = startLoc;
    }

    setState(() => _isPlaying = true);
    _animateToNextPoint();
  }

  void _animateToNextPoint() {
    if (!mounted || !_isPlaying || _playbackTrack == null) return;
    if (_playbackIndex >= _playbackTrack!.points.length - 1) {
      _pausePlayback();
      return;
    }

    final startPoint = _playbackTrack!.points[_playbackIndex];
    final endPoint = _playbackTrack!.points[_playbackIndex + 1];
    final startLatLng = LatLng(startPoint.lat, startPoint.lng);
    final endLatLng = LatLng(endPoint.lat, endPoint.lng);

    // 计算实际时间差
    final durationMs = endPoint.timestamp - startPoint.timestamp;
    // 限制最小和最大动画时间，避免过快或过慢（实际数据可能有异常）
    final safeDuration = durationMs.clamp(10, 5000).toDouble();

    // 根据倍速调整动画时长
    final animDuration =
        Duration(milliseconds: (safeDuration / _playbackSpeed).round());

    _playbackController?.dispose();
    _playbackController =
        AnimationController(vsync: this, duration: animDuration);

    _playbackController!.addListener(() {
      if (!mounted) return;
      final t = _playbackController!.value;

      // 插值计算当前位置
      final lat = startLatLng.latitude +
          (endLatLng.latitude - startLatLng.latitude) * t;
      final lng = startLatLng.longitude +
          (endLatLng.longitude - startLatLng.longitude) * t;

      final newLoc = LatLng(lat, lng);
      // Update notifiers instead of setState
      _playbackLocationNotifier.value = newLoc;
      _playbackSpeedNotifier.value =
          startPoint.speed + (endPoint.speed - startPoint.speed) * t;

      // 每 100ms 移动一次地图，避免过多的 map.move 调用
      final now = DateTime.now();
      if (_lastMapMoveTime == null ||
          now.difference(_lastMapMoveTime!).inMilliseconds >= 100) {
        _mapController.move(newLoc, _mapController.camera.zoom);
        _lastMapMoveTime = now;
      }
    });

    _playbackController!.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        if (!mounted) return;
        setState(() {
          _playbackIndex++;
        });
        _animateToNextPoint(); // 递归播放下一段
      }
    });

    _playbackController!.forward();
  }

  void _pausePlayback() {
    _playbackController?.stop();
    setState(() => _isPlaying = false);
  }

  void _stopPlayback() {
    _playbackController?.stop();
    _playbackController?.dispose();
    _playbackController = null;
    setState(() {
      _isPlaying = false;
      _playbackIndex = 0;
    });
  }

  void _setPlaybackSpeed(double speed) {
    setState(() => _playbackSpeed = speed);
    if (_isPlaying) {
      _pausePlayback();
      _startPlayback();
    }
  }

  Color _getColorBySpeed(double speed) {
    if (speed <= 0) return Colors.green;
    if (speed >= 60) return Colors.red;

    if (speed < 40) {
      // 0-40: Green -> Yellow
      return Color.lerp(Colors.green, Colors.yellow, speed / 40)!;
    } else {
      // 40-60: Yellow -> Red
      return Color.lerp(Colors.yellow, Colors.red, (speed - 40) / 20)!;
    }
  }

  // Gradient stops calculation removed - now using segment-based coloring

  int _tileVersion = 0;
  DateTime? _lastMapMoveTime;

  // Use ValueNotifier for high-frequency updates during playback to avoid setState
  final ValueNotifier<LatLng?> _playbackLocationNotifier = ValueNotifier(null);
  final ValueNotifier<double> _playbackSpeedNotifier = ValueNotifier(0.0);

  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  static const LatLng _defaultLocation = LatLng(39.9042, 116.4074);

  static const platform = MethodChannel('cn.stzo.velo/pip');

  @override
  void initState() {
    super.initState();
    _setupFloatingCallbacks();

    _pulseController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..repeat();

    _pulseAnimation = Tween<double>(begin: 0.4, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeOut),
    );

    _init();
  }

  Future<void> _init() async {
    // 初始化缓存管理器
    await TileCacheManager.instance.init();
    // Initialize BLE and auto-connect
    BleManager().init();

    setState(() {
      _cacheReady = true;
    });

    // 同时获取网络粗略位置(基站/WiFi) 和 GPS 精确位置
    _fetchQuickLocation(); // 非阻塞，快速返回近似位置
    _startLocationStream(); // GPS 精确定位
  }

  /// 通过基站/WiFi获取粗略位置，快速显示地图（比IP定位准确得多）
  /// 精度：基站定位 ~100m-2km，IP定位 ~5-50km
  Future<void> _fetchQuickLocation() async {
    try {
      // 先尝试获取系统缓存的上次已知位置（几乎瞬间返回）
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && _currentLocation == null && mounted) {
        final cachedLocation = LatLng(lastKnown.latitude, lastKnown.longitude);
        setState(() {
          _currentLocation = cachedLocation;
          _isLoading = false;
        });
        _mapController.move(cachedLocation, 14);
        print("[Location] Using cached last-known position");
        return; // 有缓存位置就够了，GPS会很快覆盖
      }

      // 无缓存位置时，请求低精度快速定位（基站/WiFi，不等GPS）
      final quickPos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.low, // 使用网络定位（基站+WiFi）
        timeLimit: const Duration(seconds: 5),
      );

      if (_currentLocation == null && mounted) {
        final networkLocation = LatLng(quickPos.latitude, quickPos.longitude);
        setState(() {
          _currentLocation = networkLocation;
          _isLoading = false;
        });
        _mapController.move(networkLocation, 14); // 比IP定位精确，可用更高缩放
        print("[Location] Using network location (cell/WiFi)");
      }
    } catch (e) {
      print("[Location] Quick location failed: $e, trying IP fallback");
      // 网络定位失败时回退到IP定位
      await _fetchIpLocationFallback();
    }
  }

  /// IP定位回退（仅在基站/WiFi定位失败时使用）
  Future<void> _fetchIpLocationFallback() async {
    try {
      final response = await http
          .get(
            Uri.parse('http://ip-api.com/json/?fields=status,lat,lon'),
          )
          .timeout(const Duration(seconds: 5));

      if (!mounted) return;
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['status'] == 'success') {
          final ipLat = (data['lat'] as num).toDouble();
          final ipLon = (data['lon'] as num).toDouble();
          final ipLocation = LatLng(ipLat, ipLon);

          // 只在 GPS 尚未定位时使用 IP 位置
          if (_currentLocation == null && mounted) {
            setState(() {
              _currentLocation = ipLocation;
              _isLoading = false;
            });
            _mapController.move(ipLocation, 12); // 低缩放级别，因为 IP 定位不精确
            print("[Location] Using IP fallback location");
          }
        }
      }
    } catch (_) {
      // IP 定位失败时静默忽略，等待 GPS
    }
  }

  // --- Floating Window Logic ---
  bool _isFloatingMode = false;
  Timer? _floatingUpdateTimer;

  void _setupFloatingCallbacks() {
    platform.setMethodCallHandler((call) async {
      if (call.method == 'onRecordToggle') {
        _toggleRecording();
      } else if (call.method == 'onExitFloating') {
        _disableFloatingWindow();
      }
    });
  }

  Future<void> _disableFloatingWindow() async {
    _floatingUpdateTimer?.cancel();
    _floatingUpdateTimer = null;
    setState(() {
      _isFloatingMode = false;
    });
  }

  Future<void> _enableFloatingWindow() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await platform.invokeMethod('enableFloating');
      setState(() {
        _isFloatingMode = true;
        _floatingUpdateTimer?.cancel();
        _floatingUpdateTimer =
            Timer.periodic(const Duration(seconds: 1), (timer) {
          _updateFloatingData();
        });
        // Send initial data immediately
        _updateFloatingData();
      });
      // platform.invokeMethod('moveTaskToBack');
    } on PlatformException catch (e) {
      if (e.code == "PERMISSION_NEEDED") {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('请授予悬浮窗权限以使用悬浮模式')));
        }
      } else {
        debugPrint("Failed to enable floating window: '${e.message}'.");
      }
    }
  }

  Future<void> _updateFloatingData() async {
    try {
      final bleManager = BleManager();
      final isBatteryConnected = bleManager.isConnected;
      await platform.invokeMethod('updateFloatingData', {
        "speed": _isPlaying ? _playbackSpeedNotifier.value : _currentSpeed,
        "battery": bleManager.lastBatteryLevel,
        "isRecording": _isRecording,
        "batteryConnected": isBatteryConnected,
      });
    } catch (e) {
      debugPrint("Update data failed: $e");
    }
  }

  @override
  void dispose() {
    _positionStreamSubscription?.cancel();
    _pulseController.dispose();
    _playbackController?.dispose();
    _floatingUpdateTimer?.cancel();
    _playbackLocationNotifier.dispose();
    _playbackSpeedNotifier.dispose();
    super.dispose();
  }

  /// 刷新地图
  Future<void> _refreshTiles() async {
    if (_isRefreshing) return;

    setState(() => _isRefreshing = true);

    TileCacheManager.instance.clearMemoryCache();

    setState(() {
      _tileVersion++;
      _isRefreshing = false;
    });

    // 重置地图到原始大小和朝向
    final center = _currentLocation ?? _defaultLocation;
    _mapController.moveAndRotate(center, 16, 0);

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('地图已刷新'), duration: Duration(seconds: 1)),
      );
    }
  }

  void _showCacheDialog() async {
    final stats = await TileCacheManager.instance.getStats();

    if (!mounted) return;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.storage, color: Colors.blue),
            SizedBox(width: 8),
            Text('缓存管理'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildStatRow('内存缓存', '${stats['memoryCount']} 个'),
            _buildStatRow('文件缓存', '${stats['fileCount']} 个'),
            _buildStatRow('磁盘占用', '${stats['totalSizeMB']} MB'),
            const Divider(),
            _buildStatRow('内存命中', '${stats['hitMemory']} 次', Colors.green),
            _buildStatRow('文件命中', '${stats['hitFile']} 次', Colors.blue),
            _buildStatRow('网络请求', '${stats['hitNetwork']} 次', Colors.orange),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await TileCacheManager.instance.clearAllCache();
              setState(() => _tileVersion++);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('缓存已清理')),
                );
              }
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('清理全部'),
          ),
        ],
      ),
    );
  }

  Widget _buildStatRow(String label, String value, [Color? valueColor]) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.grey)),
          Text(value,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: valueColor,
              )),
        ],
      ),
    );
  }

  Future<bool> _handleLocationPermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      setState(() {
        _errorMessage = '位置服务未启用';
        _isLoading = false;
      });
      return false;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        setState(() {
          _errorMessage = '位置权限被拒绝';
          _isLoading = false;
        });
        return false;
      }
    }

    if (permission == LocationPermission.deniedForever) {
      setState(() {
        _errorMessage = '位置权限被永久拒绝';
        _isLoading = false;
      });
      return false;
    }

    return true;
  }

  Future<void> _startLocationStream() async {
    // 取消旧的订阅，避免多个位置流并存
    _positionStreamSubscription?.cancel();
    _positionStreamSubscription = null;

    setState(() {
      // 仅在没有任何位置（包括 IP 位置）时才显示加载遮罩
      if (_currentLocation == null) {
        _isLoading = true;
      }
      _errorMessage = null;
    });

    if (!await _handleLocationPermission()) return;

    // 高频定位配置
    late LocationSettings locationSettings;

    if (defaultTargetPlatform == TargetPlatform.android) {
      locationSettings = AndroidSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
        intervalDuration: const Duration(milliseconds: 500),
        // 强制在前台活动时保持高频
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: "正在定位",
          notificationText: "Velo 正在后台运行",
          enableWakeLock: true,
        ),
      );
    } else {
      locationSettings = const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      );
    }

    try {
      // 先获取一次位置确保快速显示
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.bestForNavigation,
      );

      if (mounted) {
        setState(() {
          _currentLocation = LatLng(position.latitude, position.longitude);
          _currentSpeed = position.speed * 3.6;
          _isLoading = false;
        });

        // 初始定位: 直接跳转
        TileCacheManager.instance.cancelPendingRequests();
        _mapController.move(_currentLocation!, 16);
      }

      // 开启位置流监听
      _positionStreamSubscription = Geolocator.getPositionStream(
        locationSettings: locationSettings,
      ).listen(
        (Position position) {
          if (mounted) {
            // Block GPS updates during playback
            if (_playbackTrack != null || _isPlaying) return;

            setState(() {
              _currentLocation = LatLng(position.latitude, position.longitude);
              _currentSpeed = position.speed * 3.6; // m/s to km/h

              if (_isRecording) {
                _addTrackPoint(_currentLocation!, _currentSpeed);
              }

              // 高速运动时降低地图移动频率，减少瓦片请求风暴
              final now = DateTime.now();
              final minInterval = _currentSpeed > 80
                  ? 2000
                  : _currentSpeed > 40
                      ? 1000
                      : 500; // ms
              if (_lastMapMoveTime == null ||
                  now.difference(_lastMapMoveTime!).inMilliseconds >=
                      minInterval) {
                _mapController.move(
                    _currentLocation!, _mapController.camera.zoom);
                _lastMapMoveTime = now;
              }
            });
          }
        },
        onError: (e) {
          if (mounted) {
            setState(() {
              _errorMessage = '位置更新中断: $e';
            });
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = '获取位置失败: $e';
          _isLoading = false;
        });
      }
    }
  }

  /// 智能地图移动: 短距离动画, 长距离即时跳转
  void _smartMapMove(LatLng dest, double zoom) {
    // Only used for playback or manual "my location" button now
    // Since stream updates move map directly
    _mapController.move(dest, zoom);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    // 检测分屏/极简模式 (高度小于 500 视为分屏)
    final isMinimalMode = MediaQuery.of(context).size.height < 500;

    return Scaffold(
      body: Stack(
        children: [
          // 地图：只在缓存准备好后显示
          if (_cacheReady)
            RepaintBoundary(
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: _currentLocation ?? _defaultLocation,
                  initialZoom: 13,
                  minZoom: 3,
                  maxZoom: 18,
                  // Disable interaction during playback to enforce centering
                  interactionOptions: InteractionOptions(
                    flags:
                        _isPlaying ? InteractiveFlag.none : InteractiveFlag.all,
                  ),
                ),
                children: [
                  TileLayer(
                    key: ValueKey('tiles_$_tileVersion'),
                    urlTemplate: isDark
                        ? TileConfig.darkTileUrl
                        : TileConfig.primaryTileUrl,
                    userAgentPackageName: 'cn.stzo.velo',
                    maxZoom: 19,
                    tileProvider: CachedTileProvider(version: _tileVersion),
                    keepBuffer: 8,
                    // 错误瓦片自动清除，允许重新加载
                    evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
                  ),
                  PolylineLayer(
                    polylines: [
                      // Current recording track - use segments for accurate colors
                      if (_currentPath.isNotEmpty && _currentSession != null)
                        ...List.generate(
                          _currentPath.length > 1 ? _currentPath.length - 1 : 0,
                          (i) => Polyline(
                            points: [_currentPath[i], _currentPath[i + 1]],
                            strokeWidth: 4.0,
                            color: i < _currentSession!.points.length
                                ? _getColorBySpeed(
                                    _currentSession!.points[i].speed)
                                : Colors.green,
                          ),
                        ),
                      // Playback track - use segments for accurate colors
                      if (_playbackTrack != null)
                        ...List.generate(
                          _playbackTrack!.points.length > 1
                              ? _playbackTrack!.points.length - 1
                              : 0,
                          (i) => Polyline(
                            points: [
                              LatLng(_playbackTrack!.points[i].lat,
                                  _playbackTrack!.points[i].lng),
                              LatLng(_playbackTrack!.points[i + 1].lat,
                                  _playbackTrack!.points[i + 1].lng),
                            ],
                            strokeWidth: 4.0,
                            color: _getColorBySpeed(
                                _playbackTrack!.points[i].speed),
                          ),
                        ),
                    ],
                  ),
                  ValueListenableBuilder<LatLng?>(
                    valueListenable: _playbackLocationNotifier,
                    builder: (ctx, playbackLoc, child) {
                      final showLoc = playbackLoc ?? _currentLocation;
                      if (showLoc == null) return const SizedBox();

                      return MarkerLayer(
                        markers: [
                          Marker(
                            point: showLoc,
                            width: 120,
                            height: 120,
                            // Use Stack to ensure the Dot is always centered on the coordinate
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                _AnimatedLocationMarker(
                                    animation: _pulseAnimation),
                                if (isMinimalMode)
                                  const SizedBox(), // Speed display removed
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            )
          else
            const Center(child: CircularProgressIndicator()),

          // 顶部渐变 (极简模式隐藏)
          if (!isMinimalMode)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                height: 120,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      (isDark ? Colors.black : Colors.white).withAlpha(200),
                      (isDark ? Colors.black : Colors.white).withAlpha(0),
                    ],
                  ),
                ),
              ),
            ),

          // 顶部栏 - 电池 (极简模式)
          if (isMinimalMode)
            Positioned(
              top: 20,
              left: 20,
              right: 20,
              child: Center(
                child: StreamBuilder<BatteryData>(
                  stream: BleManager().batteryStream,
                  builder: (context, snapshot) {
                    if (!snapshot.hasData) return const SizedBox();
                    final data = snapshot.data!;
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 12),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.black.withAlpha(180)
                            : Colors.white.withAlpha(230),
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          BatteryIcon(percentage: data.soc, size: 40),
                          const SizedBox(width: 12),
                          Text(
                            '${data.soc}%',
                            style: TextStyle(
                              color: isDark ? Colors.white : Colors.black,
                              fontSize: 32,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            '${data.voltage.toStringAsFixed(1)}V',
                            style: TextStyle(
                              color: isDark ? Colors.white70 : Colors.black54,
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),

          // 顶部仪表盘 (非极简模式)
          if (!isMinimalMode)
            Positioned(
              top: MediaQuery.of(context).padding.top + 80,
              left: 20,
              right: 20,
              child: Center(
                child: RepaintBoundary(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(30),
                    child: BackdropFilter(
                      filter: ui.ImageFilter.blur(
                          sigmaX: 5, sigmaY: 5), // Reduced blur for clarity
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 16),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              isDark
                                  ? const Color(0xFF212121)
                                      .withValues(alpha: 0.15)
                                  : Colors.white.withValues(alpha: 0.15),
                              isDark
                                  ? Colors.black.withValues(alpha: 0.02)
                                  : Colors.white.withValues(alpha: 0.02),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(30),
                          border: Border.all(
                              color: Colors.white.withValues(
                                  alpha: isDark
                                      ? 0.3
                                      : 0.5), // Higher opacity for gloss
                              width: 0.8), // Slightly thicker for visibility
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.03),
                              blurRadius: 10,
                              spreadRadius: -2,
                            )
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // 速度
                            ValueListenableBuilder<double>(
                              valueListenable: _playbackSpeedNotifier,
                              builder: (ctx, playbackSpeed, child) {
                                final displaySpeed =
                                    _isPlaying ? playbackSpeed : _currentSpeed;
                                return Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    Text(
                                      displaySpeed.toStringAsFixed(1),
                                      style: TextStyle(
                                          fontSize: 64,
                                          fontWeight: FontWeight.w900,
                                          color: _getColorBySpeed(displaySpeed),
                                          height: 1.0,
                                          shadows: [
                                            Shadow(
                                              color: isDark
                                                  ? Colors.black.withValues(
                                                      alpha:
                                                          0.31) // previously 80/255
                                                  : Colors.white.withValues(
                                                      alpha:
                                                          0.47), // previously 120/255
                                              blurRadius: 12,
                                              offset: const Offset(0, 0),
                                            )
                                          ]),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'km/h',
                                      style: TextStyle(
                                        fontSize: 20,
                                        color: isDark
                                            ? Colors.white70
                                            : Colors.black54,
                                        fontWeight: FontWeight.bold,
                                        height: 1.0,
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 8),
                            // 电池
                            StreamBuilder<BatteryData>(
                              stream: BleManager().batteryStream,
                              builder: (context, snapshot) {
                                if (!snapshot.hasData) {
                                  return const SizedBox.shrink();
                                }
                                final data = snapshot.data!;
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? Colors.white.withValues(
                                            alpha: 0.06) // previously 15/255
                                        : Colors.black.withValues(
                                            alpha: 0.02), // previously 5/255
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                        color: isDark
                                            ? Colors.white.withValues(
                                                alpha:
                                                    0.04) // previously 10/255
                                            : Colors.black.withValues(
                                                alpha:
                                                    0.02), // previously 5/255
                                        width: 0.5),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      BatteryIcon(percentage: data.soc),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${data.soc}%  ${data.voltage.toStringAsFixed(1)}V',
                                        style: TextStyle(
                                            color: isDark
                                                ? Colors.white
                                                : Colors.black87,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // Top-left battery display removed per user request
          // 顶部栏 - 标题 (极简模式调整)
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 16,
            right: 16,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.start, // 正常模式靠左，极简模式为空
              children: [
                // 极简模式下，如果不显示左侧 "OSM 地图"，这里可以放空或者调整
                // 原布局：左侧是 OSM 地图 + 按钮。电池在下 (top+70)
                // 现布局：
                //   正常模式: 电池 top+70, 标题栏 top+10
                //   极简模式: 电池 top+10 (让出下方空间), 标题栏需要避让或者简化

                if (!isMinimalMode) ...[
                  _TopBarChip(
                    children: [
                      Icon(Icons.explore,
                          color: Theme.of(context).colorScheme.primary,
                          size: 22),
                      const SizedBox(width: 8),
                      const Text('OSM 地图',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600)),
                      const SizedBox(width: 8),
                      // ... 按钮 ...
                      GestureDetector(
                        onTap: _showCacheDialog,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color:
                                Theme.of(context).colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.storage,
                              size: 16,
                              color: Theme.of(context).colorScheme.primary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () {
                          Navigator.push(
                              context,
                              MaterialPageRoute(
                                  builder: (_) => const BleScanScreen()));
                        },
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color:
                                Theme.of(context).colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.bluetooth_searching,
                              size: 16,
                              color: Theme.of(context).colorScheme.primary),
                        ),
                      ),
                    ],
                  ),
                ] else ...[
                  // 极简模式：只显示必要的设置入口(蓝牙/缓存)，且放右边？
                  // 用户说"去除OSM地图等字样"，没说去除非核心按钮。
                  // 为了极简，我们把标题栏这块隐藏，或者只保留蓝牙图标？
                  // 电池放在 top+10 了，这里也是 top+10。会重叠。
                  // 策略：极简模式下，右上角只保留蓝牙连接入口？
                  // 实际上，电池在左上。标题栏也在左上... 原来是覆盖关系？
                  // 原代码: 标题 top+10, 电池 top+70.
                  // 极简: 电池 top+10. 标题栏... 冲突。
                  // 修复逻辑: 极简模式下，隐藏原来的标题栏_TopBarChip。仅在右上角提供一个菜单或蓝牙入口?
                  // 用户需求: "保留电池...开始结束按钮".
                  // 所以 top bar chip (OSM地图/缓存/蓝牙) 可以完全隐藏，或者移动到不冲突位置。
                  // 让我们隐藏它。如果需要蓝牙，可以通过右侧按钮区域加一个? 或者假设已连接。
                  // 暂时隐藏 TopBarChip。
                ]
              ],
            ),
          ),

          // 右侧按钮
          if (!_isFloatingMode)
            Positioned(
              right: 16,
              bottom: isMinimalMode ? 20 : 200, // 极简模式沉底，留点边距
              child: Column(
                children: [
                  if (!isMinimalMode && !_isFloatingMode) ...[
                    _ControlButton(
                      icon: Icons.picture_in_picture_alt,
                      onPressed: _enableFloatingWindow,
                      tooltip: '悬浮窗模式',
                    ),
                    const SizedBox(height: 8),
                    _ControlButton(
                      icon:
                          _isRefreshing ? Icons.hourglass_empty : Icons.refresh,
                      onPressed: _isRefreshing ? null : _refreshTiles,
                      tooltip: '刷新地图',
                    ),
                    const SizedBox(height: 8),
                    _ControlButton(
                        icon: Icons.add,
                        onPressed: () {
                          if (_mapController.camera.zoom < 18) {
                            _mapController.move(_mapController.camera.center,
                                _mapController.camera.zoom + 1);
                          }
                        }),
                    const SizedBox(height: 8),
                    _ControlButton(
                      icon: Icons.remove,
                      onPressed: () {
                        if (_mapController.camera.zoom > 3) {
                          _mapController.move(_mapController.camera.center,
                              _mapController.camera.zoom - 1);
                        }
                      },
                    ),
                    const SizedBox(height: 16),
                  ],

                  // 录制按钮 (始终保留)
                  _ControlButton(
                    icon: _isRecording ? Icons.stop : Icons.fiber_manual_record,
                    isPrimary: _isRecording,
                    onPressed: _toggleRecording,
                    tooltip: _isRecording ? '停止录制' : '开始录制',
                    color: _isRecording ? Colors.red : null,
                  ),

                  if (!isMinimalMode) ...[
                    const SizedBox(height: 8),
                    _ControlButton(
                      icon: Icons.history,
                      onPressed: () async {
                        final selectedTrack =
                            await Navigator.push<TrackSession>(
                          context,
                          MaterialPageRoute(
                              builder: (context) => const HistoryScreen()),
                        );
                        if (selectedTrack != null) {
                          _enterPlaybackMode(selectedTrack);
                        }
                      },
                      tooltip: '历史轨迹',
                    ),
                  ],

                  // 定位按钮 (始终保留，方便找回位置)
                  const SizedBox(height: 16),
                  _ControlButton(
                    icon: Icons.my_location,
                    isPrimary: true,
                    onPressed: () {
                      if (_currentLocation != null) {
                        _smartMapMove(_currentLocation!, 16);
                      } else {
                        _startLocationStream();
                      }
                    },
                  ),
                ],
              ),
            ),

          // 加载中
          if (_isLoading)
            Container(
              color: Colors.black38,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('正在获取位置...'),
                    ],
                  ),
                ),
              ),
            ),

          // 错误提示
          if (_errorMessage != null)
            Positioned(
              top: MediaQuery.of(context).padding.top +
                  (isMinimalMode ? 10 : 70),
              left: 16,
              right: 16,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(12),
                color: Colors.red.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: Colors.red.shade600),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(_errorMessage!,
                              style: TextStyle(color: Colors.red.shade700))),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () => setState(() => _errorMessage = null),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 位置卡片 (极简模式隐藏)
          if (!isMinimalMode && _currentLocation != null && !_isLoading)
            Positioned(
              bottom: 30,
              left: 16,
              right: 80,
              child: Material(
                elevation: 8,
                borderRadius: BorderRadius.circular(16),
                color: Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Theme.of(context)
                              .colorScheme
                              .primary
                              .withAlpha(30),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(Icons.location_on,
                            color: Theme.of(context).colorScheme.primary),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('当前位置',
                                style: TextStyle(fontWeight: FontWeight.w600)),
                            Text(
                              '${_currentLocation!.latitude.toStringAsFixed(6)}, ${_currentLocation!.longitude.toStringAsFixed(6)}',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey[600],
                                  fontFamily: 'monospace'),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.refresh,
                            color: Theme.of(context).colorScheme.primary),
                        onPressed: _startLocationStream,
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 回放控制面板
          if (_playbackTrack != null)
            Positioned(
              bottom: 30,
              left: 16,
              right: 16,
              child: Material(
                elevation: 8,
                borderRadius: BorderRadius.circular(16),
                color: Theme.of(context).colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.history, color: Colors.blue),
                          const SizedBox(width: 8),
                          Text(
                              '回放: ${_playbackTrack!.formattedDate} (${_playbackTrack!.formattedDuration})',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: _exitPlaybackMode,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          IconButton(
                            icon: Icon(_isPlaying
                                ? Icons.pause_circle_filled
                                : Icons.play_circle_filled),
                            iconSize: 48,
                            color: Colors.blue,
                            onPressed: _togglePlayback,
                          ),
                          Expanded(
                            child: Slider(
                              value: _playbackIndex.toDouble(),
                              min: 0,
                              max: (_playbackTrack!.points.isEmpty
                                      ? 0
                                      : _playbackTrack!.points.length - 1)
                                  .toDouble(),
                              onChanged: (val) {
                                setState(() {
                                  _playbackIndex = val.toInt();
                                  final p =
                                      _playbackTrack!.points[_playbackIndex];
                                  _playbackLocation = LatLng(p.lat, p.lng);
                                  _currentLocation = _playbackLocation;
                                  _currentSpeed = p.speed;
                                  _mapController.move(_playbackLocation!,
                                      _mapController.camera.zoom);
                                });
                              },
                            ),
                          ),
                          Text(
                            '${_playbackSpeed.toInt()}x',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          PopupMenuButton<double>(
                            icon: const Icon(Icons.speed),
                            onSelected: _setPlaybackSpeed,
                            itemBuilder: (context) => [
                              const PopupMenuItem(
                                  value: 1.0, child: Text('1x')),
                              const PopupMenuItem(
                                  value: 2.0, child: Text('2x')),
                              const PopupMenuItem(
                                  value: 5.0, child: Text('5x')),
                              const PopupMenuItem(
                                  value: 10.0, child: Text('10x')),
                              const PopupMenuItem(
                                  value: 32.0, child: Text('32x')),
                              const PopupMenuItem(
                                  value: 64.0, child: Text('64x')),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// 辅助组件
// ============================================================

class _TopBarChip extends StatelessWidget {
  final List<Widget> children;

  const _TopBarChip({required this.children});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [
          BoxShadow(color: Colors.black.withAlpha(25), blurRadius: 10)
        ],
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final String? tooltip;
  final Color? color;

  const _ControlButton(
      {required this.icon,
      this.onPressed,
      this.isPrimary = false,
      this.tooltip,
      this.color});

  @override
  Widget build(BuildContext context) {
    final button = Container(
      decoration: BoxDecoration(
        color: color ??
            (isPrimary
                ? Theme.of(context).colorScheme.primary
                : Theme.of(context).colorScheme.surface),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(color: Colors.black.withAlpha(25), blurRadius: 8)
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Icon(
              icon,
              size: 22,
              color: onPressed == null
                  ? Colors.grey
                  : isPrimary
                      ? Colors.white
                      : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ),
    );

    return tooltip != null ? Tooltip(message: tooltip!, child: button) : button;
  }
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<TrackSession> _tracks = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadTracks();
  }

  Future<void> _loadTracks() async {
    final tracks = await TrackManager.instance.loadAllTracks();
    if (mounted) {
      setState(() {
        _tracks = tracks;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('历史轨迹')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _tracks.isEmpty
              ? const Center(child: Text('暂无轨迹记录'))
              : ListView.builder(
                  itemCount: _tracks.length,
                  itemBuilder: (context, index) {
                    final track = _tracks[index];
                    return ListTile(
                      leading: const Icon(Icons.timeline),
                      title: Text(track.formattedDate),
                      subtitle: Text(
                          '时长: ${track.formattedDuration}  距离: ${(track.distance / 1000).toStringAsFixed(2)}km'),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () async {
                          await TrackManager.instance.deleteTrack(track);
                          _loadTracks();
                        },
                      ),
                      onTap: () {
                        Navigator.pop(context, track);
                      },
                    );
                  },
                ),
    );
  }
}

class _AnimatedLocationMarker extends StatelessWidget {
  final Animation<double> animation;
  const _AnimatedLocationMarker({required this.animation});

  @override
  Widget build(BuildContext context) {
    if (animation.status == AnimationStatus.dismissed) {
      return Container();
    }
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        return SizedBox(
          width: 80,
          height: 80,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 80 * animation.value,
                height: 80 * animation.value,
                decoration: BoxDecoration(
                  color: Colors.blue
                      .withAlpha((60 * (1 - animation.value)).toInt()),
                  shape: BoxShape.circle,
                ),
              ),
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: Colors.blue.withAlpha(40),
                      shape: BoxShape.circle)),
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(color: Colors.black.withAlpha(50), blurRadius: 8)
                  ],
                ),
              ),
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                      colors: [Color(0xFF42A5F5), Color(0xFF1976D2)]),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class BatteryIcon extends StatelessWidget {
  final int percentage;
  final double size;

  const BatteryIcon({super.key, required this.percentage, this.size = 24});

  @override
  Widget build(BuildContext context) {
    // Height is size, Width is roughly 2.0x size for battery aesthetic
    // Standardizing on a ratio.
    // If input size is '24' (height-ish), let's make width ~40.
    final double height = size * 0.5;
    final double width = size * 1.0;

    Color fillColor;
    if (percentage < 10) {
      fillColor = Colors.redAccent;
    } else if (percentage < 20) {
      fillColor = Colors.amber;
    } else {
      fillColor = const Color(0xFF00E676); // Bright green
    }

    return SizedBox(
      width: width + 4, // +4 for tip space
      height: height,
      child: Stack(
        children: [
          // Body
          Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              border: Border.all(color: Colors.grey, width: 2),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          // Fill
          Positioned(
            left: 2,
            top: 2,
            bottom: 2,
            width: (width - 4) * (percentage / 100.0).clamp(0.0, 1.0),
            child: Container(
              decoration: BoxDecoration(
                color: fillColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          // Tip
          Positioned(
            right: 0,
            top: height * 0.25,
            bottom: height * 0.25,
            child: Container(
              width: 3,
              decoration: BoxDecoration(
                color: Colors.grey,
                borderRadius: const BorderRadius.only(
                  topRight: Radius.circular(2),
                  bottomRight: Radius.circular(2),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
