import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/action_item.dart';
import '../services/ai_task_refiner.dart';
import '../services/due_date_resolver.dart';
import '../services/local_task_parser.dart';
import '../services/notification_service.dart';
import '../services/task_repository.dart';
import '../services/voice_capture_service.dart';
import '../services/widget_sync_service.dart';

enum CapturePhase {
  idle,
  starting,
  listening,
  finalizing,
  processing,
  error,
}

class VoiceDropController extends ChangeNotifier {
  VoiceDropController({
    required this._repository,
    required this._voiceService,
    this._localParser = const LocalTaskParser(),
    this._dueDateResolver = const DueDateResolver(),
    this._notificationService,
    this._widgetSyncService,
    AiTaskRefiner? aiRefiner,
    this._segmentRestartDelay = const Duration(milliseconds: 140),
    this._finalizeGraceTimeout = const Duration(milliseconds: 850),
  }) : _aiRefiner = aiRefiner ?? AiTaskRefiner();

  final TaskRepository _repository;
  final VoiceCaptureService _voiceService;
  final LocalTaskParser _localParser;
  final DueDateResolver _dueDateResolver;
  final NotificationService? _notificationService;
  final WidgetSyncService? _widgetSyncService;
  final AiTaskRefiner _aiRefiner;
  final Duration _segmentRestartDelay;
  final Duration _finalizeGraceTimeout;

  List<ActionItem> _tasks = [];
  VoiceSettings _settings = const VoiceSettings();
  TaskFilter _filter = TaskFilter.all;

  CapturePhase _phase = CapturePhase.idle;
  int _activeSessionId = 0;
  int _callbackSessionId = 0;
  bool _holdPressed = false;
  bool _isAccessibleSession = false;
  DateTime? _sessionStartedAt;

  final List<String> _committedSegments = [];
  String _activeSegmentTranscript = '';
  double _soundLevel = 0.15;
  int _elapsedSeconds = 0;
  String? _bannerMessage;
  String? _captureErrorMessage;
  bool _isLoading = true;
  bool _showCompleted = true;

  Timer? _elapsedTimer;
  Timer? _segmentRestartTimer;
  Completer<void>? _finalizeCompleter;
  int _finalizeSessionId = -1;
  int _busyRetryCount = 0;
  int _emptySegmentCount = 0;
  bool _segmentActive = false;

  ActionItem? _recentlyDeleted;
  int? _recentlyDeletedIndex;

  List<ActionItem> get tasks => List.unmodifiable(_tasks);
  VoiceSettings get settings => _settings;
  TaskFilter get filter => _filter;
  CapturePhase get phase => _phase;
  String get liveTranscript => _phase == CapturePhase.processing
      ? _liveTranscriptSnapshot
      : _composeTranscript();
  double get soundLevel => _soundLevel;
  int get elapsedSeconds => _elapsedSeconds;
  String? get bannerMessage => _bannerMessage;
  String? get captureErrorMessage => _captureErrorMessage;
  bool get isLoading => _isLoading;
  bool get showCompleted => _showCompleted;
  bool get canUndoDelete => _recentlyDeleted != null;
  bool get isCaptureBusy =>
      _phase == CapturePhase.starting ||
      _phase == CapturePhase.listening ||
      _phase == CapturePhase.finalizing ||
      _phase == CapturePhase.processing;
  bool get isAccessibleCapture => _isAccessibleSession;

  int get pendingCount => _tasks.where((t) => !t.isDone).length;
  int get completedCount => _tasks.where((t) => t.isDone).length;
  int get urgentCount =>
      _tasks.where((t) => !t.isDone && t.priority == TaskPriority.high).length;

  List<ActionItem> get filteredPendingTasks {
    if (_filter == TaskFilter.done) return const [];
    return _tasks.where((t) {
      if (t.isDone) return false;
      return switch (_filter) {
        TaskFilter.all => true,
        TaskFilter.today => _isTodayItem(t),
        TaskFilter.urgent => t.priority == TaskPriority.high,
        TaskFilter.done => false,
      };
    }).toList();
  }

  List<ActionItem> get filteredCompletedTasks {
    if (_filter == TaskFilter.urgent) {
      return _tasks
          .where((t) => t.isDone && t.priority == TaskPriority.high)
          .toList();
    }
    if (_filter == TaskFilter.today) {
      return _tasks.where((t) => t.isDone && _isTodayItem(t)).toList();
    }
    return _tasks.where((t) => t.isDone).toList();
  }

  bool _isTodayItem(ActionItem item) {
    final due = item.dueLabel?.toLowerCase() ?? '';
    if (due.contains('today') ||
        due.contains('tonight') ||
        due.contains('this morning') ||
        due.contains('this afternoon') ||
        due.contains('this evening')) {
      return true;
    }
    final now = DateTime.now();
    return item.createdAt.year == now.year &&
        item.createdAt.month == now.month &&
        item.createdAt.day == now.day &&
        due.isEmpty;
  }

  Future<void> init() async {
    _isLoading = true;
    notifyListeners();

    final loadedTasks = await _repository.loadTasks();
    _tasks = [
      for (final task in loadedTasks)
        if (!task.isDone && task.dueLabel != null && task.scheduledAt == null)
          task.copyWith(scheduledAt: _dueDateResolver.resolve(task.dueLabel))
        else
          task,
    ];
    _settings = await _repository.loadSettings();
    await _notificationService?.initialize();
    Uri? pendingLaunchUri;
    await _widgetSyncService?.initialize(
      onWidgetLaunch: (uri) {
        if (_isLoading) {
          pendingLaunchUri = uri;
        } else {
          _handleWidgetUri(uri);
        }
      },
    );
    await _widgetSyncService?.syncTasks(_tasks);
    _isLoading = false;
    notifyListeners();

    if (pendingLaunchUri != null) {
      _handleWidgetUri(pendingLaunchUri!);
    }
  }

  void _handleWidgetUri(Uri uri) {
    if (uri.scheme == 'voicedrop' && uri.host == 'capture') {
      Future.microtask(startAccessibleCapture);
    }
  }

  void setFilter(TaskFilter filter) {
    if (_filter == filter) return;
    _triggerSelectionHaptic();
    _filter = filter;
    notifyListeners();
  }

  void toggleShowCompleted() {
    _triggerSelectionHaptic();
    _showCompleted = !_showCompleted;
    notifyListeners();
  }

  void clearBanner() {
    if (_bannerMessage == null) return;
    _bannerMessage = null;
    notifyListeners();
  }

  void dismissCaptureError() {
    if (_phase == CapturePhase.error) {
      _phase = CapturePhase.idle;
    }
    _captureErrorMessage = null;
    notifyListeners();
  }

  /// Begins a genuine hold-to-speak capture session on pointer down.
  Future<void> startHoldCapture() => _beginCapture(accessibleMode: false);

  /// Accessibility / keyboard / widget-launch entry point when physical hold is
  /// unavailable.
  Future<void> startAccessibleCapture() async {
    if (_phase == CapturePhase.listening && _isAccessibleSession) {
      await finishCapture();
      return;
    }
    await _beginCapture(accessibleMode: true);
  }

  Future<void> toggleAccessibleCapture() async {
    if (_phase == CapturePhase.listening || _phase == CapturePhase.starting) {
      await finishCapture();
    } else {
      await startAccessibleCapture();
    }
  }

  Future<void> _beginCapture({required bool accessibleMode}) async {
    if (_phase == CapturePhase.starting ||
        _phase == CapturePhase.listening ||
        _phase == CapturePhase.finalizing ||
        _phase == CapturePhase.processing) {
      return;
    }

    final sessionId = ++_activeSessionId;
    _callbackSessionId = sessionId;
    _holdPressed = true;
    _isAccessibleSession = accessibleMode;
    _sessionStartedAt = DateTime.now();
    _bannerMessage = null;
    _captureErrorMessage = null;
    _committedSegments.clear();
    _activeSegmentTranscript = '';
    _soundLevel = 0.16;
    _elapsedSeconds = 0;
    _busyRetryCount = 0;
    _emptySegmentCount = 0;
    _segmentActive = false;
    _segmentRestartTimer?.cancel();
    _segmentRestartTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;

    _phase = CapturePhase.starting;
    notifyListeners();

    final initResult = await _voiceService.initialize(
      onError: _handleSpeechError,
      onStatus: _handleSpeechStatus,
    );

    if (sessionId != _activeSessionId) {
      return;
    }

    if (!initResult.ready) {
      _holdPressed = false;
      _isAccessibleSession = false;
      _phase = CapturePhase.error;
      _captureErrorMessage = initResult.error?.userMessage ??
          'Microphone speech recognition is unavailable here — use Quick Type instead.';
      notifyListeners();
      return;
    }

    if (!_holdPressed) {
      // User released or cancelled while initialize() was in flight.
      _isAccessibleSession = false;
      _phase = CapturePhase.idle;
      notifyListeners();
      return;
    }

    _triggerHeavyHaptic();
    _phase = CapturePhase.listening;
    notifyListeners();

    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (sessionId != _activeSessionId || _phase != CapturePhase.listening) {
        timer.cancel();
        return;
      }
      _elapsedSeconds += 1;
      notifyListeners();
    });

    await _startRecognizerSegment(sessionId);
  }

  Future<void> _startRecognizerSegment(int sessionId) async {
    if (sessionId != _activeSessionId ||
        _phase != CapturePhase.listening ||
        !_holdPressed) {
      return;
    }

    _activeSegmentTranscript = '';
    final started = await _voiceService.startListening(
      onResult: (words, isFinal) => _handleSegmentResult(sessionId, words, isFinal),
      onSoundLevel: (level) => _handleSoundLevel(sessionId, level),
    );

    if (sessionId != _activeSessionId) {
      if (started) {
        await _voiceService.cancelListening();
      }
      return;
    }

    _segmentActive = started;

    if (!started) {
      if (_phase == CapturePhase.listening) {
        await _handleTerminalErrorDuringCapture(
          sessionId,
          const VoiceCaptureError(code: 'listen_failed', permanent: true),
        );
      }
      return;
    }

    if (!_holdPressed && _phase == CapturePhase.listening) {
      // Released while startListening() was awaiting platform channel.
      await finishCapture();
    }
  }

  /// Stops active capture on release, waits briefly for any trailing final
  /// recognition result, and processes the combined transcript once.
  Future<void> finishCapture() async {
    _holdPressed = false;
    _segmentRestartTimer?.cancel();
    _segmentRestartTimer = null;

    if (_phase == CapturePhase.starting) {
      // Released before recognizer initialized/started.
      _activeSessionId++;
      _isAccessibleSession = false;
      _phase = CapturePhase.idle;
      notifyListeners();
      await _voiceService.cancelListening();
      return;
    }

    if (_phase != CapturePhase.listening) {
      return;
    }

    final sessionId = _activeSessionId;
    final heldDuration = _sessionStartedAt == null
        ? Duration.zero
        : DateTime.now().difference(_sessionStartedAt!);

    _phase = CapturePhase.finalizing;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _triggerMediumHaptic();
    notifyListeners();

    final shouldAwaitFinal = _segmentActive || _voiceService.isListening;
    if (shouldAwaitFinal) {
      final completer = Completer<void>();
      _finalizeCompleter = completer;
      _finalizeSessionId = sessionId;

      await _voiceService.stopListening();

      if (sessionId != _activeSessionId) return;

      if (!completer.isCompleted) {
        await completer.future.timeout(
          _finalizeGraceTimeout,
          onTimeout: () {},
        );
      }
      if (_finalizeSessionId == sessionId) {
        _finalizeCompleter = null;
        _finalizeSessionId = -1;
      }
    } else {
      await _voiceService.stopListening();
    }

    if (sessionId != _activeSessionId) {
      return;
    }

    _commitActiveSegment();
    final transcript = _composeTranscript();
    _committedSegments.clear();
    _activeSegmentTranscript = '';
    _segmentActive = false;
    _isAccessibleSession = false;

    if (transcript.isEmpty) {
      if (heldDuration.inMilliseconds < 320) {
        _phase = CapturePhase.idle;
        _bannerMessage = 'Hold the mic button while speaking, then release.';
      } else {
        _phase = CapturePhase.error;
        _captureErrorMessage =
            'No speech detected. Hold to speak or use Quick Type.';
      }
      _elapsedSeconds = 0;
      notifyListeners();
      return;
    }

    await _processTranscript(transcript, sessionId: sessionId);
  }

  /// Cancels capture immediately and discards any buffered transcript.
  Future<void> cancelCapture() async {
    _holdPressed = false;
    _isAccessibleSession = false;
    _activeSessionId++;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _segmentRestartTimer?.cancel();
    _segmentRestartTimer = null;
    _completeFinalizeIfActive();
    _committedSegments.clear();
    _activeSegmentTranscript = '';
    _segmentActive = false;
    _soundLevel = 0.15;
    _elapsedSeconds = 0;
    _captureErrorMessage = null;
    _phase = CapturePhase.idle;
    notifyListeners();
    await _voiceService.cancelListening();
  }

  /// Ensures backgrounding the app never leaves the microphone hot.
  Future<void> handleAppBackgrounded() async {
    if (_phase == CapturePhase.starting) {
      await cancelCapture();
    } else if (_phase == CapturePhase.listening) {
      if (liveTranscript.isNotEmpty) {
        await finishCapture();
      } else {
        await cancelCapture();
      }
    }
  }

  void _handleSegmentResult(int sessionId, String words, bool isFinal) {
    if (sessionId != _activeSessionId) return;
    if (_phase != CapturePhase.listening && _phase != CapturePhase.finalizing) {
      return;
    }

    _activeSegmentTranscript = words;
    if (words.trim().isNotEmpty) {
      _emptySegmentCount = 0;
      _busyRetryCount = 0;
    }
    notifyListeners();

    if (isFinal) {
      _commitActiveSegment();
      _segmentActive = false;
      if (_phase == CapturePhase.finalizing) {
        _completeFinalizeIfSession(sessionId);
      } else if (_phase == CapturePhase.listening && _holdPressed) {
        _scheduleSegmentRestart(sessionId);
      }
    }
  }

  void _handleSoundLevel(int sessionId, double level) {
    if (sessionId != _activeSessionId || _phase != CapturePhase.listening) {
      return;
    }
    _soundLevel = level;
    notifyListeners();
  }

  void _handleSpeechError(VoiceCaptureError error) {
    final sessionId = _callbackSessionId;
    if (sessionId != _activeSessionId) return;

    if (_phase == CapturePhase.finalizing) {
      _segmentActive = false;
      _completeFinalizeIfSession(sessionId);
      return;
    }

    if (_phase != CapturePhase.listening) return;

    if (error.isTimeoutOrNoMatch && _holdPressed) {
      final hadWords = _activeSegmentTranscript.trim().isNotEmpty;
      _commitActiveSegment();
      _segmentActive = false;
      if (hadWords) {
        _emptySegmentCount = 0;
      } else {
        _emptySegmentCount += 1;
      }
      if (_emptySegmentCount <= 5) {
        _scheduleSegmentRestart(sessionId);
        return;
      }
    }

    if (error.isBusy && _holdPressed && _busyRetryCount < 3) {
      _busyRetryCount += 1;
      _segmentActive = false;
      _scheduleSegmentRestart(
        sessionId,
        delay: Duration(milliseconds: 220 * _busyRetryCount),
      );
      return;
    }

    _handleTerminalErrorDuringCapture(sessionId, error);
  }

  Future<void> _handleTerminalErrorDuringCapture(
    int sessionId,
    VoiceCaptureError error,
  ) async {
    if (sessionId != _activeSessionId) return;
    _holdPressed = false;
    _isAccessibleSession = false;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _segmentRestartTimer?.cancel();
    _segmentRestartTimer = null;
    _segmentActive = false;

    _commitActiveSegment();
    final preserved = _composeTranscript();
    _committedSegments.clear();
    _activeSegmentTranscript = '';

    await _voiceService.cancelListening();
    if (sessionId != _activeSessionId) return;

    if (preserved.isNotEmpty) {
      await _processTranscript(
        preserved,
        sessionId: sessionId,
        trailingNotice:
            'Capture stopped early (${error.code}); saved what you spoke.',
      );
      return;
    }

    _phase = CapturePhase.error;
    _captureErrorMessage = error.userMessage;
    _elapsedSeconds = 0;
    notifyListeners();
  }

  void _handleSpeechStatus(String status) {
    final sessionId = _callbackSessionId;
    if (sessionId != _activeSessionId) return;

    if (status != 'done' && status != 'notListening') return;

    _segmentActive = false;
    if (_phase == CapturePhase.finalizing) {
      _completeFinalizeIfSession(sessionId);
      return;
    }

    if (_phase == CapturePhase.listening && _holdPressed) {
      _commitActiveSegment();
      _scheduleSegmentRestart(sessionId);
    }
  }

  void _scheduleSegmentRestart(int sessionId, {Duration? delay}) {
    if (sessionId != _activeSessionId ||
        _phase != CapturePhase.listening ||
        !_holdPressed) {
      return;
    }
    if (_segmentRestartTimer?.isActive == true) return;
    _segmentRestartTimer = Timer(delay ?? _segmentRestartDelay, () {
      if (sessionId == _activeSessionId &&
          _phase == CapturePhase.listening &&
          _holdPressed) {
        _startRecognizerSegment(sessionId);
      }
    });
  }

  void _commitActiveSegment() {
    final segment = _activeSegmentTranscript.trim();
    _activeSegmentTranscript = '';
    if (segment.isEmpty) return;
    if (_committedSegments.isNotEmpty && _committedSegments.last == segment) {
      return;
    }
    _committedSegments.add(segment);
  }

  String _composeTranscript() {
    final active = _activeSegmentTranscript.trim();
    if (_committedSegments.isEmpty) return active;
    if (active.isEmpty) return _committedSegments.join(' ');
    if (_committedSegments.last == active) {
      return _committedSegments.join(' ');
    }
    return '${_committedSegments.join(' ')} $active';
  }

  void _completeFinalizeIfSession(int sessionId) {
    if (_finalizeSessionId == sessionId) {
      _completeFinalizeIfActive();
    }
  }

  void _completeFinalizeIfActive() {
    final completer = _finalizeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _finalizeCompleter = null;
    _finalizeSessionId = -1;
  }

  Future<int> submitTranscript(String transcript) async {
    return _processTranscript(transcript);
  }

  Future<int> loadSampleVoiceDump() async {
    const sample =
        'Uh remind me to call Maya tomorrow at 3pm, also pick up coffee beans and oat milk today, and urgent fix the billing webhook before 6pm';
    return _processTranscript(sample);
  }

  Future<int> _processTranscript(
    String rawTranscript, {
    int? sessionId,
    String? trailingNotice,
  }) async {
    final trimmed = rawTranscript.trim();
    if (trimmed.isEmpty) {
      _phase = CapturePhase.idle;
      notifyListeners();
      return 0;
    }

    _phase = CapturePhase.processing;
    _liveTranscriptSnapshot = trimmed;
    notifyListeners();

    List<ActionItem> parsed = const [];
    String? notice = trailingNotice;

    if (_settings.aiEnabled && _settings.hasApiKey) {
      try {
        final key = await _repository.loadApiKey(_settings.provider);
        if (key != null && key.trim().isNotEmpty) {
          parsed = await _aiRefiner.refine(
            transcript: trimmed,
            provider: _settings.provider,
            apiKey: key,
          );
        }
      } catch (e) {
        notice = 'AI cleanup fell back to offline parser ($e).';
      }
    }

    if (sessionId != null && sessionId != _activeSessionId) {
      return 0;
    }

    if (parsed.isEmpty) {
      parsed = _localParser.parse(trimmed);
    } else {
      parsed = [
        for (final item in parsed)
          item.copyWith(
            scheduledAt: _dueDateResolver.resolve(item.dueLabel),
          ),
      ];
    }

    if (parsed.isEmpty) {
      _phase = CapturePhase.error;
      _liveTranscriptSnapshot = '';
      _captureErrorMessage = 'Could not extract an action from that clip.';
      notifyListeners();
      return 0;
    }

    _tasks = [...parsed, ..._tasks];
    await _repository.saveTasks(_tasks);
    await _syncSideEffectsForAdded(parsed);

    if (sessionId != null && sessionId != _activeSessionId) {
      return 0;
    }

    _phase = CapturePhase.idle;
    _liveTranscriptSnapshot = '';
    _elapsedSeconds = 0;
    _bannerMessage = notice;
    _triggerSuccessHaptic();
    notifyListeners();
    return parsed.length;
  }

  // Preserves transcript text during processing after buffers are cleared.
  String _liveTranscriptSnapshot = '';

  String get processingTranscript => _liveTranscriptSnapshot;

  Future<void> _syncSideEffectsForAdded(List<ActionItem> added) async {
    await _widgetSyncService?.syncTasks(_tasks);
    if (!_settings.notificationsEnabled) return;
    final hasReminders = added.any((t) => t.scheduledAt != null);
    if (hasReminders) {
      final granted = await _notificationService?.requestPermission() ?? true;
      if (granted) {
        for (final item in added) {
          await _notificationService?.scheduleForTask(item);
        }
      }
    }
  }

  Future<void> toggleTaskDone(String id) async {
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx == -1) return;

    _triggerSelectionHaptic();
    final current = _tasks[idx];
    final nextDone = !current.isDone;
    final updated = current.copyWith(
      isDone: nextDone,
      completedAt: nextDone ? DateTime.now() : null,
      clearCompletedAt: !nextDone,
    );
    _tasks = List<ActionItem>.from(_tasks)..[idx] = updated;
    await _repository.saveTasks(_tasks);
    await _widgetSyncService?.syncTasks(_tasks);
    if (nextDone) {
      await _notificationService?.cancelForTask(id);
    } else if (_settings.notificationsEnabled) {
      await _notificationService?.scheduleForTask(updated);
    }
    notifyListeners();
  }

  Future<void> updateTask(ActionItem updated) async {
    final idx = _tasks.indexWhere((t) => t.id == updated.id);
    if (idx == -1) return;
    final resolvedSchedule = _dueDateResolver.resolve(updated.dueLabel);
    final normalized = updated.copyWith(
      scheduledAt: resolvedSchedule,
      clearScheduledAt: resolvedSchedule == null,
    );
    _tasks = List<ActionItem>.from(_tasks)..[idx] = normalized;
    await _repository.saveTasks(_tasks);
    await _widgetSyncService?.syncTasks(_tasks);
    if (_settings.notificationsEnabled) {
      await _notificationService?.scheduleForTask(normalized);
    }
    notifyListeners();
  }

  Future<ActionItem?> deleteTask(String id) async {
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx == -1) return null;

    _triggerMediumHaptic();
    final removed = _tasks[idx];
    _recentlyDeleted = removed;
    _recentlyDeletedIndex = idx;
    _tasks = List<ActionItem>.from(_tasks)..removeAt(idx);
    await _repository.saveTasks(_tasks);
    await _widgetSyncService?.syncTasks(_tasks);
    await _notificationService?.cancelForTask(id);
    notifyListeners();
    return removed;
  }

  Future<void> undoDelete() async {
    final item = _recentlyDeleted;
    final idx = _recentlyDeletedIndex;
    if (item == null) return;

    final insertAt = (idx ?? 0).clamp(0, _tasks.length);
    _tasks = List<ActionItem>.from(_tasks)..insert(insertAt, item);
    _recentlyDeleted = null;
    _recentlyDeletedIndex = null;
    await _repository.saveTasks(_tasks);
    await _widgetSyncService?.syncTasks(_tasks);
    if (_settings.notificationsEnabled) {
      await _notificationService?.scheduleForTask(item);
    }
    notifyListeners();
  }

  Future<void> clearCompleted() async {
    _triggerMediumHaptic();
    final completedIds = _tasks.where((t) => t.isDone).map((t) => t.id).toList();
    _tasks = _tasks.where((t) => !t.isDone).toList();
    await _repository.saveTasks(_tasks);
    await _widgetSyncService?.syncTasks(_tasks);
    for (final id in completedIds) {
      await _notificationService?.cancelForTask(id);
    }
    notifyListeners();
  }

  Future<void> updateSettings({
    bool? aiEnabled,
    AiProvider? provider,
    bool? hapticsEnabled,
    bool? notificationsEnabled,
    String? newApiKey,
    bool clearApiKey = false,
  }) async {
    final targetProvider = provider ?? _settings.provider;
    if (clearApiKey) {
      await _repository.deleteApiKey(targetProvider);
    } else if (newApiKey != null && newApiKey.trim().isNotEmpty) {
      await _repository.saveApiKey(targetProvider, newApiKey.trim());
    }

    final storedKey = await _repository.loadApiKey(targetProvider);
    final hasKey = storedKey != null && storedKey.trim().isNotEmpty;

    _settings = _settings.copyWith(
      aiEnabled: aiEnabled,
      provider: targetProvider,
      hapticsEnabled: hapticsEnabled,
      notificationsEnabled: notificationsEnabled,
      hasApiKey: hasKey,
    );
    await _repository.saveSettings(_settings);
    if (notificationsEnabled != null) {
      if (notificationsEnabled) {
        await _notificationService?.requestPermission();
      }
      await _notificationService?.syncAll(
        _tasks,
        enabled: _settings.notificationsEnabled,
      );
    }
    notifyListeners();
  }

  Future<void> sendTestNotification() async {
    await _notificationService?.sendImmediateTest();
  }

  Future<String?> loadCurrentProviderApiKey() =>
      _repository.loadApiKey(_settings.provider);

  void _triggerSelectionHaptic() {
    if (_settings.hapticsEnabled) HapticFeedback.selectionClick();
  }

  void _triggerMediumHaptic() {
    if (_settings.hapticsEnabled) HapticFeedback.mediumImpact();
  }

  void _triggerHeavyHaptic() {
    if (_settings.hapticsEnabled) HapticFeedback.heavyImpact();
  }

  void _triggerSuccessHaptic() {
    if (_settings.hapticsEnabled) HapticFeedback.lightImpact();
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _segmentRestartTimer?.cancel();
    _completeFinalizeIfActive();
    _widgetSyncService?.dispose();
    _aiRefiner.dispose();
    super.dispose();
  }
}
