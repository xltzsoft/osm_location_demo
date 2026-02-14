import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// 轨迹点数据模型
class TrackPoint {
  final double lat;
  final double lng;
  final double speed; // km/h
  final int timestamp; // millisecondsSinceEpoch

  TrackPoint({
    required this.lat,
    required this.lng,
    required this.speed,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'lat': lat,
        'lng': lng,
        's': double.parse(speed.toStringAsFixed(1)),
        't': timestamp,
      };

  factory TrackPoint.fromJson(Map<String, dynamic> json) => TrackPoint(
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        speed: (json['s'] as num).toDouble(),
        timestamp: json['t'],
      );
}

/// 轨迹会话模型
class TrackSession {
  final String id;
  final int startTime;
  int? endTime;
  double distance; // meters
  final List<TrackPoint> points;

  TrackSession({
    required this.id,
    required this.startTime,
    this.endTime,
    this.distance = 0,
    List<TrackPoint>? points,
  }) : points = points ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'startTime': startTime,
        'endTime': endTime,
        'distance': distance,
        'points': points.map((p) => p.toJson()).toList(),
      };

  factory TrackSession.fromJson(Map<String, dynamic> json) => TrackSession(
        id: json['id'],
        startTime: json['startTime'],
        endTime: json['endTime'],
        distance: (json['distance'] as num?)?.toDouble() ?? 0,
        points: (json['points'] as List)
            .map((e) => TrackPoint.fromJson(e))
            .toList(),
      );

  String get formattedDate {
    final date = DateTime.fromMillisecondsSinceEpoch(startTime);
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  String get formattedDuration {
    final end = endTime ?? DateTime.now().millisecondsSinceEpoch;
    final duration = Duration(milliseconds: end - startTime);
    final h = duration.inHours;
    final m = duration.inMinutes.remainder(60);
    final s = duration.inSeconds.remainder(60);
    return '${h > 0 ? '$h小时' : ''}$m分$s秒';
  }
}

/// 轨迹管理器
class TrackManager {
  static TrackManager? _instance;
  static TrackManager get instance => _instance ??= TrackManager._();

  TrackManager._();

  Directory? _trackDir;

  Future<void> init() async {
    final appDir = await getApplicationDocumentsDirectory();
    _trackDir = Directory('${appDir.path}/tracks');
    if (!await _trackDir!.exists()) {
      await _trackDir!.create(recursive: true);
    }
  }

  /// 保存轨迹
  Future<void> saveTrack(TrackSession session) async {
    if (_trackDir == null) await init();

    // 如果点太少，不保存
    if (session.points.length < 2) return;

    final file = File('${_trackDir!.path}/track_${session.startTime}.json');
    await file.writeAsString(jsonEncode(session.toJson()));
    debugPrint('[Track] 轨迹已保存: ${file.path}');
  }

  /// 加载所有历史轨迹
  Future<List<TrackSession>> loadAllTracks() async {
    if (_trackDir == null) await init();

    final List<TrackSession> tracks = [];
    try {
      final List<FileSystemEntity> files = _trackDir!.listSync();
      // 按时间倒序
      files.sort((a, b) => b.path.compareTo(a.path));

      for (var file in files) {
        if (file is File && file.path.endsWith('.json')) {
          try {
            final content = await file.readAsString();
            tracks.add(TrackSession.fromJson(jsonDecode(content)));
          } catch (e) {
            debugPrint('[Track] 解析失败: ${file.path}, $e');
          }
        }
      }
    } catch (e) {
      debugPrint('[Track] 加载列表失败: $e');
    }
    return tracks;
  }

  /// 删除轨迹
  Future<void> deleteTrack(TrackSession session) async {
    if (_trackDir == null) await init();
    final file = File('${_trackDir!.path}/track_${session.startTime}.json');
    if (await file.exists()) {
      await file.delete();
    }
  }
}
