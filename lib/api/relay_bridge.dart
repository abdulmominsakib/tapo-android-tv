import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'tapo_cloud.dart';

/// Serves each camera's cloud relay as a plain MPEG-TS HTTP stream on the
/// loopback interface so the native player (ExoPlayer) can decode it.
///
/// Loopback is shared by every app on the device, so every URL carries a
/// random per-launch key and requests without it are rejected.
class RelayBridge {
  RelayBridge(this._resolve);

  /// Returns the cloud client, base URL and device for a camera id.
  final (TapoCloud, String, Map<String, dynamic>)? Function(String deviceId) _resolve;

  HttpServer? _server;

  /// Last relay failure per device id, shown when the player reports an error.
  final Map<String, String> lastErrors = {};
  final Map<String, Future<void>> _playbackDone = {};
  final String _key = List.generate(24, (_) => Random.secure().nextInt(36).toRadixString(36)).join();
  static final _spanPattern = RegExp(r'^(\d{1,12})-(\d{1,12})\.ts$');

  Future<void> start() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle, onError: (_) {});
    _server = server;
  }

  String urlFor(String deviceId) {
    final port = _server?.port ?? 0;
    return 'http://127.0.0.1:$port/camera/${Uri.encodeComponent(deviceId)}.ts'
        '?k=$_key&n=${DateTime.now().microsecondsSinceEpoch}';
  }

  String recordingUrlFor(String deviceId, int start, int end) {
    final port = _server?.port ?? 0;
    return 'http://127.0.0.1:$port/recording/${Uri.encodeComponent(deviceId)}/$start-$end.ts'
        '?k=$_key&n=${DateTime.now().microsecondsSinceEpoch}';
  }

  bool _sameKey(String? a) {
    if (a == null || a.length != _key.length) return false;
    var diff = 0;
    for (var i = 0; i < _key.length; i++) {
      diff |= a.codeUnitAt(i) ^ _key.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final segments = request.uri.pathSegments;
    if (!_sameKey(request.uri.queryParameters['k'])) {
      response.statusCode = HttpStatus.notFound;
      await response.close();
      return;
    }

    if (segments.length == 2 && segments[0] == 'camera' && segments[1].endsWith('.ts')) {
      final deviceId = segments[1].substring(0, segments[1].length - 3);
      final target = _resolve(deviceId);
      if (target == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final (client, baseUrl, device) = target;
      await _serveStream(
        response,
        deviceId,
        () => client.openVideoStream(baseUrl, device),
      );
      return;
    }

    if (segments.length == 3 && segments[0] == 'recording') {
      final match = _spanPattern.firstMatch(segments[2]);
      if (match == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final start = int.tryParse(match.group(1)!);
      final end = int.tryParse(match.group(2)!);
      if (start == null || end == null || end <= start || end - start > 86400) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final deviceId = segments[1];
      final target = _resolve(deviceId);
      if (target == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      final (client, baseUrl, device) = target;
      final prev = _playbackDone[deviceId];
      final done = Completer<void>();
      _playbackDone[deviceId] = done.future;
      try {
        if (prev != null) {
          await prev.timeout(const Duration(seconds: 3), onTimeout: () {});
        }
        await _serveStream(
          response,
          deviceId,
          () => client.openPlaybackStream(baseUrl, device, start, end),
        );
      } finally {
        if (identical(_playbackDone[deviceId], done.future)) {
          _playbackDone.remove(deviceId);
        }
        if (!done.isCompleted) done.complete();
      }
      return;
    }

    response.statusCode = HttpStatus.notFound;
    await response.close();
  }

  Future<void> _serveStream(
    HttpResponse response,
    String deviceId,
    Stream<Uint8List> Function() open,
  ) async {
    // Wait for the first video bytes before answering, so a relay failure
    // becomes an HTTP error with a readable reason instead of an empty file.
    final video = StreamIterator(open());
    try {
      if (!await video.moveNext()) throw TapoException('Camera sent no video');
    } catch (e) {
      lastErrors[deviceId] = e.toString();
      await video.cancel();
      response.statusCode = HttpStatus.badGateway;
      await response.close();
      return;
    }
    lastErrors.remove(deviceId);
    response.bufferOutput = false;
    response.headers.contentType = ContentType('video', 'mp2t');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    Stream<List<int>> rest() async* {
      yield video.current;
      while (await video.moveNext()) {
        yield video.current;
      }
    }

    try {
      await response.addStream(rest());
    } catch (e) {
      // Relay or player went away. The player view restarts the stream
      // while it is still on screen.
      lastErrors[deviceId] = e.toString();
    } finally {
      await video.cancel();
    }
    try {
      await response.close();
    } catch (_) {}
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}
