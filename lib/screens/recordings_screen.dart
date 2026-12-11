import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/tapo_cloud.dart';
import '../main.dart';
import '../player/live_player.dart';
import '../state/app_state.dart';
import '../ui/guide.dart';
import '../ui/theme.dart';
import '../ui/tv.dart';

final _nextClipKeys = {
  LogicalKeyboardKey.channelUp,
  LogicalKeyboardKey.pageUp,
  LogicalKeyboardKey.mediaTrackNext,
};
final _prevClipKeys = {
  LogicalKeyboardKey.channelDown,
  LogicalKeyboardKey.pageDown,
  LogicalKeyboardKey.mediaTrackPrevious,
};
final _playPauseKeys = {
  LogicalKeyboardKey.mediaPlayPause,
  LogicalKeyboardKey.mediaPause,
  LogicalKeyboardKey.mediaPlay,
};

/// Opens SD card recordings for [camera].
Future<void> openRecordings(BuildContext context, Camera camera) async {
  final previous = guideSection.value;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      transitionDuration: TopoMotion.navigation,
      pageBuilder: (_, _, _) => RecordingsScreen(camera: camera),
      transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
    ),
  );
  guideSection.value = previous;
}

DateTime _cameraLocal(int epochSeconds, Duration offset) =>
    DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true).add(offset);

String _two(int v) => v.toString().padLeft(2, '0');

String _hhmm(DateTime dt) => '${_two(dt.hour)}:${_two(dt.minute)}';

String _hhmmss(DateTime dt) => '${_two(dt.hour)}:${_two(dt.minute)}:${_two(dt.second)}';

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _formatDayLabel(String yyyymmdd, Duration offset) {
  if (yyyymmdd.length != 8) return yyyymmdd;
  final y = int.tryParse(yyyymmdd.substring(0, 4));
  final m = int.tryParse(yyyymmdd.substring(4, 6));
  final d = int.tryParse(yyyymmdd.substring(6, 8));
  if (y == null || m == null || d == null) return yyyymmdd;
  final date = DateTime.utc(y, m, d);
  final camNow = DateTime.now().toUtc().add(offset);
  final today = DateTime.utc(camNow.year, camNow.month, camNow.day);
  final diff = today.difference(date).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  return '${_weekdays[date.weekday - 1]} $d ${_months[m - 1]}';
}

String _formatShortDate(DateTime dt) => '${dt.day} ${_months[dt.month - 1]}';

String _formatDuration(int seconds) {
  if (seconds < 60) return '$seconds s';
  final mins = (seconds / 60).round();
  return '$mins min';
}

/// Day and clip browser for a camera's SD card recordings.
class RecordingsScreen extends StatefulWidget {
  const RecordingsScreen({super.key, required this.camera});
  final Camera camera;

  @override
  State<RecordingsScreen> createState() => _RecordingsScreenState();
}

class _RecordingsScreenState extends State<RecordingsScreen> {
  RecordingDays? _days;
  bool _loadingDays = true;
  String? _daysError;

  String? _selectedDate;
  final Map<String, List<RecordingClip>> _clipsCache = {};
  bool _loadingClips = false;
  String? _clipsError;

  @override
  void initState() {
    super.initState();
    guideSection.value = GuideSection.recordings;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadDays());
  }

  AppState get _app => AppScope.read(context);

  Future<void> _loadDays() async {
    setState(() {
      _loadingDays = true;
      _daysError = null;
    });
    try {
      final days = await _app.recordingDays(widget.camera);
      if (!mounted) return;
      setState(() {
        _days = days;
        _loadingDays = false;
      });
      if (days.sdAvailable && days.dates.isNotEmpty) {
        unawaited(_selectDate(days.dates.first));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDays = false;
        _daysError = e.toString();
      });
    }
  }

  Future<void> _selectDate(String date) async {
    if (_selectedDate == date && (_clipsCache.containsKey(date) || _loadingClips)) return;
    setState(() {
      _selectedDate = date;
      _clipsError = null;
      _loadingClips = !_clipsCache.containsKey(date);
    });
    if (_clipsCache.containsKey(date)) return;
    try {
      final clips = await _app.recordingsForDay(widget.camera, date);
      if (!mounted) return;
      setState(() {
        _clipsCache[date] = clips;
        if (_selectedDate == date) _loadingClips = false;
      });
    } catch (e) {
      if (!mounted) return;
      if (_selectedDate == date) {
        setState(() {
          _loadingClips = false;
          _clipsError = e.toString();
        });
      }
    }
  }

  Future<void> _openClip(List<RecordingClip> clips, int index) async {
    final days = _days;
    if (days == null) return;
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: TopoMotion.navigation,
        pageBuilder: (_, _, _) => RecordingPlayerScreen(
          camera: widget.camera,
          clips: clips,
          index: index,
          utcOffset: days.utcOffset,
        ),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final camera = widget.camera;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: tvSafePadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  TvButton(
                    label: 'Back',
                    icon: Icons.arrow_back_rounded,
                    style: TvButtonStyle.secondary,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: TopoSpace.xl),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Recordings · ${camera.name}', style: TopoText.headline, overflow: TextOverflow.ellipsis),
                        if (_days != null) Text('Camera time: ${_days!.timezone}', style: TopoText.caption),
                      ],
                    ),
                  ),
                  TvButton(
                    label: 'Refresh',
                    icon: Icons.refresh_rounded,
                    style: TvButtonStyle.secondary,
                    onPressed: () {
                      _clipsCache.clear();
                      _selectedDate = null;
                      _loadDays();
                    },
                  ),
                ],
              ),
              const SizedBox(height: TopoSpace.x2),
              Expanded(child: _buildBody()),
              const SizedBox(height: TopoSpace.md),
              HintBar([
                (const KeyCap('', icon: Icons.open_with_rounded), 'Browse days & clips'),
                (const KeyCap('OK'), 'Play clip'),
                (const KeyCap('', icon: Icons.arrow_back_rounded), 'Back'),
                (const KeyCap('', icon: Icons.menu_rounded), 'Remote guide'),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loadingDays) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 3, color: TopoColors.primaryAction),
            SizedBox(height: TopoSpace.lg),
            Text('Checking SD card recordings…', style: TopoText.body),
          ],
        ),
      );
    }
    if (_daysError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline_rounded, size: 48, color: TopoColors.error),
            const SizedBox(height: TopoSpace.lg),
            Text(_daysError!, style: TopoText.body, textAlign: TextAlign.center),
            const SizedBox(height: TopoSpace.xl),
            TvButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              style: TvButtonStyle.primary,
              autofocus: true,
              onPressed: _loadDays,
            ),
          ],
        ),
      );
    }
    final days = _days!;
    if (!days.sdAvailable) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sd_card_alert_rounded, size: 54, color: TopoColors.muted),
            SizedBox(height: TopoSpace.lg),
            Text('No SD card found in this camera', style: TopoText.title),
          ],
        ),
      );
    }
    if (days.dates.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.video_library_outlined, size: 54, color: TopoColors.muted),
            SizedBox(height: TopoSpace.lg),
            Text('No recordings in the last 31 days', style: TopoText.title),
          ],
        ),
      );
    }

    final selectedDate = _selectedDate ?? days.dates.first;
    final clips = _clipsCache[selectedDate];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 260,
          child: FocusTraversalGroup(
            child: ListView.separated(
              padding: const EdgeInsets.all(10),
              itemCount: days.dates.length,
              separatorBuilder: (_, _) => const SizedBox(height: TopoSpace.md),
              itemBuilder: (context, i) {
                final date = days.dates[i];
                final label = _formatDayLabel(date, days.utcOffset);
                final isSelected = date == selectedDate;
                return TvTile(
                  title: label,
                  subtitle: label == 'Today' || label == 'Yesterday' ? date : null,
                  icon: Icons.calendar_today_rounded,
                  selected: isSelected,
                  autofocus: i == 0,
                  onFocusChange: (focused) {
                    if (focused) unawaited(_selectDate(date));
                  },
                  onSelect: () => unawaited(_selectDate(date)),
                );
              },
            ),
          ),
        ),
        const SizedBox(width: TopoSpace.x2),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: TopoColors.surface.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(TopoRadius.xl),
            ),
            child: _buildClipsPane(selectedDate, clips, days.utcOffset),
          ),
        ),
      ],
    );
  }

  Widget _buildClipsPane(String date, List<RecordingClip>? clips, Duration offset) {
    if (_loadingClips) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 3, color: TopoColors.primaryAction),
            SizedBox(height: TopoSpace.lg),
            Text('Loading clips…', style: TopoText.body),
          ],
        ),
      );
    }
    if (_clipsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(TopoSpace.x2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 42, color: TopoColors.error),
              const SizedBox(height: TopoSpace.md),
              Text(_clipsError!, style: TopoText.body, textAlign: TextAlign.center),
              const SizedBox(height: TopoSpace.lg),
              TvButton(
                label: 'Retry',
                icon: Icons.refresh_rounded,
                onPressed: () {
                  _clipsCache.remove(date);
                  unawaited(_selectDate(date));
                },
              ),
            ],
          ),
        ),
      );
    }
    if (clips == null || clips.isEmpty) {
      return const Center(child: Text('No clips found on this day', style: TopoText.title));
    }
    return FocusTraversalGroup(
      child: ListView.builder(
        padding: const EdgeInsets.all(14),
        itemCount: clips.length,
        itemBuilder: (context, i) {
          final clip = clips[i];
          final startDt = _cameraLocal(clip.start, offset);
          final endDt = _cameraLocal(clip.end, offset);
          final kind = clip.type == 1 ? 'Continuous' : 'Motion';
          return Padding(
            padding: const EdgeInsets.only(bottom: TopoSpace.md),
            child: TvTile(
              title: '${_hhmm(startDt)} – ${_hhmm(endDt)}',
              subtitle: '$kind · ${_formatDuration(clip.duration)}',
              icon: clip.type == 1 ? Icons.videocam_rounded : Icons.directions_run_rounded,
              onSelect: () => unawaited(_openClip(clips, i)),
            ),
          );
        },
      ),
    );
  }
}

enum _RecState { connecting, playing, retrying, failed, finished, paused }

/// Full-screen SD card recording player with ±30 s seek, pause/resume and clip switching.
class RecordingPlayerScreen extends StatefulWidget {
  const RecordingPlayerScreen({
    super.key,
    required this.camera,
    required this.clips,
    required this.index,
    required this.utcOffset,
  });

  final Camera camera;
  final List<RecordingClip> clips;
  final int index;
  final Duration utcOffset;

  @override
  State<RecordingPlayerScreen> createState() => _RecordingPlayerScreenState();
}

class _RecordingPlayerScreenState extends State<RecordingPlayerScreen> {
  final _rootFocus = FocusNode(debugLabel: 'rec-root');
  final _pauseFocus = FocusNode(debugLabel: 'rec-pause');

  late int _index = widget.index.clamp(0, widget.clips.length - 1);
  late int _streamStart = widget.clips[_index].start;
  int _posMs = 0;
  int? _session;
  int _sessions = 0;
  double _aspect = 16 / 9;
  _RecState _state = _RecState.connecting;
  String? _error;
  int _failures = 0;

  bool _hud = false;
  bool _showTopBar = true;
  Timer? _hudTimer;
  Timer? _topBarTimer;
  Timer? _giveUpTimer;
  Timer? _retryTimer;
  Timer? _seekTimer;
  int? _seekTarget;
  bool _disposed = false;

  static const _giveUpAfter = Duration(seconds: 30);

  RecordingClip get _clip => widget.clips[_index];

  int get _currentAbs => (_streamStart + (_posMs ~/ 1000)).clamp(_clip.start, _clip.end);

  @override
  void initState() {
    super.initState();
    guideSection.value = GuideSection.recordings;
    _flashTopBar();
    _startStream();
    WidgetsBinding.instance.addPostFrameCallback((_) => _rootFocus.requestFocus());
  }

  @override
  void dispose() {
    _disposed = true;
    _hudTimer?.cancel();
    _topBarTimer?.cancel();
    _giveUpTimer?.cancel();
    _retryTimer?.cancel();
    _seekTimer?.cancel();
    _rootFocus.dispose();
    _pauseFocus.dispose();
    super.dispose();
  }

  AppState get _app => AppScope.read(context);

  void _flashTopBar() {
    setState(() => _showTopBar = true);
    _topBarTimer?.cancel();
    _topBarTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showTopBar = false);
    });
  }

  void _showHud() {
    if (!_hud) {
      setState(() => _hud = true);
      WidgetsBinding.instance.addPostFrameCallback((_) => _pauseFocus.requestFocus());
    }
    _bumpHud();
  }

  void _bumpHud() {
    _hudTimer?.cancel();
    _hudTimer = Timer(const Duration(seconds: 8), _hideHud);
  }

  void _hideHud() {
    _hudTimer?.cancel();
    if (!mounted || !_hud) return;
    setState(() => _hud = false);
    _rootFocus.requestFocus();
  }

  void _startStream({int? at}) {
    _giveUpTimer?.cancel();
    _retryTimer?.cancel();
    final clip = _clip;
    final start = (at ?? _streamStart).clamp(clip.start, max(clip.start, clip.end - 2)).toInt();
    setState(() {
      _streamStart = start;
      _posMs = 0;
      _error = null;
      _state = _RecState.connecting;
      _session = ++_sessions;
    });
    _giveUpTimer = Timer(_giveUpAfter, () {
      if (!mounted || _disposed) return;
      if (_state == _RecState.connecting || _state == _RecState.retrying) {
        _giveUp('The camera did not send this recording in time');
      }
    });
  }

  void _giveUp(String message) {
    _giveUpTimer?.cancel();
    _retryTimer?.cancel();
    setState(() {
      _session = null;
      _state = _RecState.failed;
      _error = message;
    });
  }

  void _onEvent(Map<String, dynamic> event) {
    if (_disposed || !mounted) return;
    switch (event['state']) {
      case 'firstFrame':
        _giveUpTimer?.cancel();
        _failures = 0;
        setState(() {
          _state = _RecState.playing;
          _error = null;
        });
      case 'size':
        final w = (event['width'] as num).toDouble();
        final h = (event['height'] as num).toDouble();
        if (w > 0 && h > 0 && mounted) setState(() => _aspect = w / h);
      case 'position':
        final ms = (event['ms'] as num?)?.toInt() ?? 0;
        if (ms >= 0) setState(() => _posMs = ms);
      case 'ended':
        _giveUpTimer?.cancel();
        if (_index + 1 < widget.clips.length) {
          _switchClip(_index + 1);
        } else {
          setState(() {
            _session = null;
            _state = _RecState.finished;
          });
        }
      case 'error':
        final relayError = _app.relay.lastErrors[widget.camera.deviceId];
        _onFailure(relayError ?? '${event['message'] ?? 'Playback interrupted'}');
    }
  }

  void _onFailure(String message) {
    _giveUpTimer?.cancel();
    final resumeAt = _currentAbs;
    _failures++;
    if (_failures > 3) {
      _giveUp(message);
      return;
    }
    final backoff = Duration(seconds: 2 * _failures);
    setState(() {
      _session = null;
      _streamStart = resumeAt;
      _posMs = 0;
      _state = _RecState.retrying;
      _error = message;
    });
    _retryTimer?.cancel();
    _retryTimer = Timer(backoff, () {
      if (!_disposed && mounted) _startStream(at: resumeAt);
    });
  }

  void _switchClip(int targetIndex) {
    if (targetIndex < 0 || targetIndex >= widget.clips.length) return;
    _seekTimer?.cancel();
    _seekTarget = null;
    _failures = 0;
    setState(() {
      _index = targetIndex;
      _streamStart = widget.clips[targetIndex].start;
      _posMs = 0;
    });
    _flashTopBar();
    _startStream(at: widget.clips[targetIndex].start);
  }

  void _nudgeSeek(int deltaSeconds) {
    final clip = _clip;
    final maxStart = max(clip.start, clip.end - 2);
    final base = _seekTarget ?? _currentAbs;
    final next = (base + deltaSeconds).clamp(clip.start, maxStart);
    setState(() {
      _seekTarget = next;
      _showTopBar = true;
    });
    _topBarTimer?.cancel();
    _seekTimer?.cancel();
    _seekTimer = Timer(const Duration(milliseconds: 600), () {
      if (!mounted || _disposed) return;
      final target = _seekTarget;
      _seekTarget = null;
      if (target == null) return;
      _failures = 0;
      _flashTopBar();
      _startStream(at: target);
    });
  }

  void _togglePause() {
    if (_state == _RecState.paused) {
      _failures = 0;
      _startStream(at: _streamStart);
    } else if (_state == _RecState.finished) {
      _failures = 0;
      _startStream(at: _clip.start);
    } else {
      _giveUpTimer?.cancel();
      _retryTimer?.cancel();
      _seekTimer?.cancel();
      _seekTarget = null;
      final resumeAt = _currentAbs;
      setState(() {
        _streamStart = resumeAt;
        _posMs = 0;
        _session = null;
        _state = _RecState.paused;
      });
    }
    _flashTopBar();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isDown = event is KeyDownEvent;

    if (_nextClipKeys.contains(key)) {
      if (isDown && _index + 1 < widget.clips.length) _switchClip(_index + 1);
      return KeyEventResult.handled;
    }
    if (_prevClipKeys.contains(key)) {
      if (isDown && _index > 0) _switchClip(_index - 1);
      return KeyEventResult.handled;
    }
    if (_playPauseKeys.contains(key)) {
      if (isDown) _togglePause();
      return KeyEventResult.handled;
    }

    if (_hud) {
      _bumpHud();
      return KeyEventResult.ignored;
    }

    if (selectKeys.contains(key)) {
      if (isDown) {
        if (_state == _RecState.failed) {
          _failures = 0;
          _startStream(at: _streamStart);
        } else if (_state == _RecState.finished) {
          _failures = 0;
          _startStream(at: _clip.start);
        } else {
          _showHud();
        }
      }
      return KeyEventResult.handled;
    }
    if (isDown && key == LogicalKeyboardKey.arrowLeft) {
      _nudgeSeek(-30);
      return KeyEventResult.handled;
    }
    if (isDown && key == LogicalKeyboardKey.arrowRight) {
      _nudgeSeek(30);
      return KeyEventResult.handled;
    }
    if (isDown && (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown)) {
      _showHud();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final clip = _clip;
    final displayAbs = _seekTarget ?? _currentAbs;
    final displayDt = _cameraLocal(displayAbs, widget.utcOffset);
    final progress = clip.duration > 0 ? ((displayAbs - clip.start) / clip.duration).clamp(0.0, 1.0) : 0.0;
    final active = _session != null &&
        app.foreground &&
        (_state == _RecState.connecting || _state == _RecState.playing);

    return PopScope(
      canPop: !_hud,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _hideHud();
      },
      child: Scaffold(
        backgroundColor: TopoColors.media,
        body: Focus(
          focusNode: _rootFocus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (active)
                Center(
                  child: AspectRatio(
                    aspectRatio: _aspect,
                    child: NativeVideo(
                      key: ValueKey(_session),
                      url: app.recordingUrl(widget.camera, _streamStart, clip.end),
                      snapshotPath: null,
                      onEvent: _onEvent,
                      audio: true,
                      mode: 'recording',
                    ),
                  ),
                ),
              if (_state != _RecState.playing) _statusOverlay(),
              // Top bar
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: (_hud || _showTopBar || _seekTarget != null) ? 1 : 0,
                    duration: const Duration(milliseconds: 220),
                    child: _RecordingTopBar(
                      camera: widget.camera,
                      dateLabel: _formatShortDate(displayDt),
                      timeLabel: _hhmmss(displayDt),
                      seeking: _seekTarget != null,
                      index: _index,
                      count: widget.clips.length,
                    ),
                  ),
                ),
              ),
              // Bottom HUD
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ExcludeFocus(
                  excluding: !_hud,
                  child: AnimatedSlide(
                    offset: _hud ? Offset.zero : const Offset(0, 0.4),
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: _hud ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: _RecordingHud(
                        pauseFocus: _pauseFocus,
                        paused: _state == _RecState.paused,
                        hasPrev: _index > 0,
                        hasNext: _index + 1 < widget.clips.length,
                        progress: progress,
                        startLabel: _hhmmss(_cameraLocal(clip.start, widget.utcOffset)),
                        currentLabel: _hhmmss(displayDt),
                        endLabel: _hhmmss(_cameraLocal(clip.end, widget.utcOffset)),
                        onPrevClip: () => _switchClip(_index - 1),
                        onBack30: () => _nudgeSeek(-30),
                        onPausePlay: _togglePause,
                        onForward30: () => _nudgeSeek(30),
                        onNextClip: () => _switchClip(_index + 1),
                      ),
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

  Widget _statusOverlay() {
    if (_state == _RecState.paused) {
      return Container(
        color: TopoColors.media.withValues(alpha: 0.72),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.pause_circle_outline_rounded, size: 64, color: TopoColors.onMedia),
            const SizedBox(height: 12),
            const Text('Paused', style: TextStyle(color: TopoColors.onMedia, fontSize: 24, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            const Text('Press OK or Play to resume', style: TextStyle(color: Color(0xFFC9D3DC), fontSize: 16)),
          ],
        ),
      );
    }
    if (_state == _RecState.finished) {
      return Container(
        color: TopoColors.media.withValues(alpha: 0.9),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.check_circle_outline_rounded, size: 58, color: TopoColors.onMedia),
            const SizedBox(height: 16),
            const Text(
              "End of this day's recordings",
              style: TextStyle(color: TopoColors.onMedia, fontSize: 24, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TvButton(
                  label: 'Replay',
                  icon: Icons.replay_rounded,
                  onMedia: true,
                  style: TvButtonStyle.primary,
                  autofocus: true,
                  onPressed: () {
                    _failures = 0;
                    _startStream(at: _clip.start);
                  },
                ),
                const SizedBox(width: 14),
                TvButton(
                  label: 'Back',
                  icon: Icons.arrow_back_rounded,
                  onMedia: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ],
        ),
      );
    }
    final failed = _state == _RecState.failed;
    final text = switch (_state) {
      _RecState.connecting => 'Asking the camera for the recording…',
      _RecState.retrying => 'Reconnecting…',
      _RecState.failed => 'Could not play this recording',
      _ => '',
    };
    const soft = Color(0xFFC9D3DC);
    return Container(
      color: TopoColors.media.withValues(alpha: 0.85),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (failed)
            const Icon(Icons.videocam_off_rounded, color: soft, size: 48)
          else
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(strokeWidth: 3, color: TopoColors.onMedia),
            ),
          const SizedBox(height: 16),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(color: TopoColors.onMedia, fontSize: 22, fontWeight: FontWeight.w600),
          ),
          if (_error != null && _state != _RecState.connecting) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: soft, fontSize: 16),
              ),
            ),
          ],
          if (failed) ...[
            const SizedBox(height: 18),
            TvButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              onMedia: true,
              style: TvButtonStyle.primary,
              onPressed: () {
                _failures = 0;
                _startStream(at: _streamStart);
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _RecordingTopBar extends StatelessWidget {
  const _RecordingTopBar({
    required this.camera,
    required this.dateLabel,
    required this.timeLabel,
    required this.seeking,
    required this.index,
    required this.count,
  });

  final Camera camera;
  final String dateLabel;
  final String timeLabel;
  final bool seeking;
  final int index;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(48, 24, 48, 40),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xE6101820), Color(0x00101820)],
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(color: TopoColors.primaryAction, borderRadius: BorderRadius.circular(6)),
            child: const Row(
              children: [
                Icon(Icons.sd_card_rounded, size: 12, color: Colors.white),
                SizedBox(width: 5),
                Text(
                  'RECORDING',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12, letterSpacing: 0.8),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    camera.name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  seeking ? '$dateLabel · Jump to $timeLabel' : '$dateLabel · $timeLabel',
                  style: TextStyle(
                    color: seeking ? Colors.white : Colors.white70,
                    fontSize: 16,
                    fontWeight: seeking ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
            child: Text(
              'Clip ${index + 1} of $count',
              style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _RecordingHud extends StatelessWidget {
  const _RecordingHud({
    required this.pauseFocus,
    required this.paused,
    required this.hasPrev,
    required this.hasNext,
    required this.progress,
    required this.startLabel,
    required this.currentLabel,
    required this.endLabel,
    required this.onPrevClip,
    required this.onBack30,
    required this.onPausePlay,
    required this.onForward30,
    required this.onNextClip,
  });

  final FocusNode pauseFocus;
  final bool paused;
  final bool hasPrev;
  final bool hasNext;
  final double progress;
  final String startLabel;
  final String currentLabel;
  final String endLabel;
  final VoidCallback onPrevClip;
  final VoidCallback onBack30;
  final VoidCallback onPausePlay;
  final VoidCallback onForward30;
  final VoidCallback onNextClip;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(48, 56, 48, 28),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xF2101820), Color(0x00101820)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(startLabel, style: const TextStyle(color: Colors.white70, fontSize: 13)),
              const SizedBox(width: 12),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    backgroundColor: Colors.white24,
                    valueColor: const AlwaysStoppedAnimation<Color>(TopoColors.primary),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text('$currentLabel / $endLabel', style: const TextStyle(color: Colors.white70, fontSize: 13)),
            ],
          ),
          const SizedBox(height: 16),
          FocusTraversalGroup(
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                TvButton(
                  label: 'Previous clip',
                  icon: Icons.skip_previous_rounded,
                  onMedia: true,
                  onPressed: hasPrev ? onPrevClip : null,
                ),
                TvButton(
                  label: '−30 s',
                  icon: Icons.replay_30_rounded,
                  onMedia: true,
                  onPressed: onBack30,
                ),
                TvButton(
                  label: paused ? 'Play' : 'Pause',
                  icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  onMedia: true,
                  focusNode: pauseFocus,
                  style: TvButtonStyle.primary,
                  onPressed: onPausePlay,
                ),
                TvButton(
                  label: '+30 s',
                  icon: Icons.forward_30_rounded,
                  onMedia: true,
                  onPressed: onForward30,
                ),
                TvButton(
                  label: 'Next clip',
                  icon: Icons.skip_next_rounded,
                  onMedia: true,
                  onPressed: hasNext ? onNextClip : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          HintBar(onMedia: true, [
            (const KeyCap('', icon: Icons.swap_horiz_rounded, onMedia: true), 'Jump 30 s when hidden'),
            (const KeyCap('CH ±', onMedia: true), 'Switch clip'),
            (const KeyCap('', icon: Icons.arrow_back_rounded, onMedia: true), 'Hide controls'),
          ]),
        ],
      ),
    );
  }
}
