import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:voicedrop/models/action_item.dart';
import 'package:voicedrop/services/task_repository.dart';
import 'package:voicedrop/services/voice_capture_service.dart';
import 'package:voicedrop/state/voicedrop_controller.dart';

class _MemoryRepo implements TaskRepository {
  List<ActionItem> tasks = [];
  VoiceSettings settings = const VoiceSettings();
  int saveCalls = 0;

  @override
  Future<void> deleteApiKey(AiProvider provider) async {}

  @override
  Future<String?> loadApiKey(AiProvider provider) async => null;

  @override
  Future<VoiceSettings> loadSettings() async => settings;

  @override
  Future<List<ActionItem>> loadTasks() async => List.of(tasks);

  @override
  Future<void> saveApiKey(AiProvider provider, String apiKey) async {}

  @override
  Future<void> saveSettings(VoiceSettings next) async => settings = next;

  @override
  Future<void> saveTasks(List<ActionItem> next) async {
    saveCalls += 1;
    tasks = List.of(next);
  }
}

class _ControllableVoiceService implements VoiceCaptureService {
  Completer<VoiceInitResult>? pendingInit;
  VoiceInitResult nextInitResult = const VoiceInitResult.ready();
  bool nextStartResult = true;

  bool _listening = false;
  int initializeCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  void Function(VoiceCaptureError error)? _onError;
  void Function(String status)? _onStatus;
  final List<void Function(String words, bool isFinal)> resultHandlers = [];
  final List<void Function(double level)> soundHandlers = [];

  @override
  bool get isListening => _listening;

  @override
  Future<VoiceInitResult> initialize({
    required void Function(VoiceCaptureError error) onError,
    required void Function(String status) onStatus,
  }) async {
    initializeCalls += 1;
    _onError = onError;
    _onStatus = onStatus;
    if (pendingInit != null) {
      return pendingInit!.future;
    }
    return nextInitResult;
  }

  @override
  Future<bool> startListening({
    required void Function(String words, bool isFinal) onResult,
    required void Function(double normalizedLevel) onSoundLevel,
  }) async {
    startCalls += 1;
    resultHandlers.add(onResult);
    soundHandlers.add(onSoundLevel);
    _listening = nextStartResult;
    return nextStartResult;
  }

  void emitSegmentWords(int segmentIndex, String words, {bool isFinal = false}) {
    resultHandlers[segmentIndex](words, isFinal);
  }

  void emitLatestWords(String words, {bool isFinal = false}) {
    resultHandlers.last(words, isFinal);
  }

  void emitError(VoiceCaptureError error) {
    _onError?.call(error);
  }

  void emitStatus(String status) {
    _onStatus?.call(status);
  }

  @override
  Future<void> stopListening() async {
    stopCalls += 1;
    _listening = false;
  }

  @override
  Future<void> cancelListening() async {
    cancelCalls += 1;
    _listening = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Rapid press and release during initialization aborts cleanly', () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    voice.pendingInit = Completer<VoiceInitResult>();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    final startFuture = controller.startHoldCapture();
    expect(controller.phase, CapturePhase.starting);

    await controller.finishCapture();
    expect(controller.phase, CapturePhase.idle);

    // Complete delayed init after user already released.
    voice.pendingInit!.complete(const VoiceInitResult.ready());
    await startFuture;

    expect(controller.phase, CapturePhase.idle);
    expect(voice.startCalls, 0);
    expect(repo.tasks, isEmpty);
  });

  test('Capture stays active past 10s and stitches multiple recognizer segments',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      segmentRestartDelay: const Duration(milliseconds: 20),
      finalizeGraceTimeout: const Duration(milliseconds: 30),
    );
    await controller.init();

    await controller.startHoldCapture();
    expect(controller.phase, CapturePhase.listening);
    expect(voice.startCalls, 1);

    // First utterance segment ends early (e.g. Android SpeechRecognizer pause/final).
    voice.emitLatestWords('Call Maya tomorrow at 3pm', isFinal: true);
    expect(controller.phase, CapturePhase.listening);

    // Wait past segment restart delay -> second segment starts automatically.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(voice.startCalls, 2);
    expect(controller.phase, CapturePhase.listening);

    // Verify no arbitrary 10-second cutoff when held > 10s.
    voice.emitError(const VoiceCaptureError(code: 'error_speech_timeout'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(voice.startCalls, 3);
    expect(controller.phase, CapturePhase.listening);

    voice.emitLatestWords('and buy coffee beans today');
    expect(
      controller.liveTranscript,
      'Call Maya tomorrow at 3pm and buy coffee beans today',
    );

    await controller.finishCapture();
    expect(controller.phase, CapturePhase.idle);
    expect(repo.saveCalls, 1);
    expect(
      controller.tasks.map((t) => t.title),
      containsAll(['Call Maya', 'Buy coffee beans']),
    );
  });

  test('Release waits in finalizing state for trailing final recognition result',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 250),
    );
    await controller.init();

    await controller.startHoldCapture();
    voice.emitLatestWords('Remind me to pay');

    final finishFuture = controller.finishCapture();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.phase, CapturePhase.finalizing);

    // Platform emits trailing words cleanly before timeout expires.
    voice.emitLatestWords('Remind me to pay electric bill tonight', isFinal: true);
    await finishFuture;

    expect(controller.phase, CapturePhase.idle);
    expect(controller.tasks.single.title, 'Pay electric bill');
  });

  test('Duplicate final callbacks and repeated stops only process once',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 40),
    );
    await controller.init();

    await controller.startHoldCapture();
    voice.emitLatestWords('Water the plants tonight');

    final firstStop = controller.finishCapture();
    final secondStop = controller.finishCapture();
    voice.emitLatestWords('Water the plants tonight', isFinal: true);
    voice.emitLatestWords('Water the plants tonight', isFinal: true);
    voice.emitStatus('done');
    await Future.wait([firstStop, secondStop]);

    expect(repo.saveCalls, 1);
    expect(controller.tasks, hasLength(1));
  });

  test('Stale callbacks from cancelled session cannot affect newer session',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 30),
    );
    await controller.init();

    // Session 1 starts then cancels.
    await controller.startHoldCapture();
    expect(voice.startCalls, 1);
    voice.emitSegmentWords(0, 'Old discarded thought');
    await controller.cancelCapture();
    expect(controller.liveTranscript, '');
    expect(controller.phase, CapturePhase.idle);

    // Session 2 starts.
    await controller.startHoldCapture();
    expect(voice.startCalls, 2);

    // Session 1 fires stale late callback + error -> must be ignored!
    voice.emitSegmentWords(0, 'Stale zombie words', isFinal: true);
    voice.emitError(const VoiceCaptureError(code: 'error_audio_error'));
    expect(controller.phase, CapturePhase.listening);
    expect(controller.liveTranscript, '');

    // Session 2 captures genuine words and finishes cleanly.
    voice.emitSegmentWords(1, 'Fresh task today');
    await controller.finishCapture();
    expect(controller.tasks.single.title, 'Fresh task');
    expect(controller.tasks.single.dueLabel, 'Today');
  });

  test('Empty prolonged hold enters error state; brief tap returns to idle',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 20),
    );
    await controller.init();

    // Quick accidental tap (<320ms) returns gently to idle.
    await controller.startHoldCapture();
    await controller.finishCapture();
    expect(controller.phase, CapturePhase.idle);
    expect(controller.bannerMessage, contains('Hold the mic button'));

    // Held silently >= 350ms -> explicit error state.
    await controller.startHoldCapture();
    await Future<void>.delayed(const Duration(milliseconds: 360));
    await controller.finishCapture();
    expect(controller.phase, CapturePhase.error);
    expect(controller.captureErrorMessage, contains('No speech detected'));
  });

  test('Initialization failure sets error state and preserves recovery',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService()
      ..nextInitResult = const VoiceInitResult.failure(
        VoiceCaptureError(code: 'error_permission', permanent: true),
      );
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await controller.startHoldCapture();
    expect(controller.phase, CapturePhase.error);
    expect(controller.captureErrorMessage, contains('permission'));

    // Pressing again once permission is fixed recovers cleanly.
    voice.nextInitResult = const VoiceInitResult.ready();
    await controller.startHoldCapture();
    expect(controller.phase, CapturePhase.listening);
  });

  test('Fatal mid-session error saves preserved partial speech instead of losing it',
      () async {
    final repo = _MemoryRepo();
    final voice = _ControllableVoiceService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await controller.startHoldCapture();
    voice.emitLatestWords('Buy groceries tonight');
    voice.emitError(const VoiceCaptureError(code: 'error_network', permanent: true));
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(controller.phase, CapturePhase.idle);
    expect(controller.tasks.single.title, 'Buy groceries');
    expect(controller.bannerMessage, contains('saved what you spoke'));
  });
}
