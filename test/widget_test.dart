import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voicedrop/main.dart';
import 'package:voicedrop/models/action_item.dart';
import 'package:voicedrop/services/notification_service.dart';
import 'package:voicedrop/services/task_repository.dart';
import 'package:voicedrop/services/voice_capture_service.dart';
import 'package:voicedrop/services/widget_sync_service.dart';
import 'package:voicedrop/state/voicedrop_controller.dart';

class _InMemoryTaskRepository implements TaskRepository {
  List<ActionItem> _tasks = [];
  VoiceSettings _settings = const VoiceSettings();
  final Map<AiProvider, String> _keys = {};

  @override
  Future<void> deleteApiKey(AiProvider provider) async =>
      _keys.remove(provider);

  @override
  Future<String?> loadApiKey(AiProvider provider) async => _keys[provider];

  @override
  Future<VoiceSettings> loadSettings() async => _settings;

  @override
  Future<List<ActionItem>> loadTasks() async => List.of(_tasks);

  @override
  Future<void> saveApiKey(AiProvider provider, String apiKey) async =>
      _keys[provider] = apiKey;

  @override
  Future<void> saveSettings(VoiceSettings settings) async =>
      _settings = settings;

  @override
  Future<void> saveTasks(List<ActionItem> tasks) async =>
      _tasks = List.of(tasks);
}

class _FakeVoiceCaptureService implements VoiceCaptureService {
  bool _listening = false;
  void Function(String words, bool isFinal)? _onResult;
  void Function(double normalizedLevel)? _onSoundLevel;
  void Function(VoiceCaptureError error)? _onError;
  void Function(String status)? _onStatus;
  int startCount = 0;
  int stopCount = 0;
  int cancelCount = 0;

  @override
  bool get isListening => _listening;

  @override
  Future<VoiceInitResult> initialize({
    required void Function(VoiceCaptureError error) onError,
    required void Function(String status) onStatus,
  }) async {
    _onError = onError;
    _onStatus = onStatus;
    return const VoiceInitResult.ready();
  }

  @override
  Future<bool> startListening({
    required void Function(String words, bool isFinal) onResult,
    required void Function(double normalizedLevel) onSoundLevel,
  }) async {
    startCount += 1;
    _listening = true;
    _onResult = onResult;
    _onSoundLevel = onSoundLevel;
    return true;
  }

  void emitWords(String words, {bool isFinal = false}) {
    _onResult?.call(words, isFinal);
  }

  void emitSoundLevel(double level) {
    _onSoundLevel?.call(level);
  }

  void emitError(VoiceCaptureError error) {
    _onError?.call(error);
  }

  void emitStatus(String status) {
    _onStatus?.call(status);
  }

  @override
  Future<void> stopListening() async {
    stopCount += 1;
    _listening = false;
  }

  @override
  Future<void> cancelListening() async {
    cancelCount += 1;
    _listening = false;
  }
}

class _FakeNotificationService implements NotificationService {
  final List<String> scheduledIds = [];
  final List<String> cancelledIds = [];
  int testNotificationCount = 0;

  @override
  Future<void> cancelForTask(String id) async {
    cancelledIds.add(id);
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> scheduleForTask(ActionItem item) async {
    if (item.scheduledAt != null && !item.isDone) {
      scheduledIds.add(item.id);
    }
  }

  @override
  Future<void> sendImmediateTest({
    String title = 'VoiceDrop Reminder Active',
    String body = 'Your voice-captured reminders will alert right on time.',
  }) async {
    testNotificationCount += 1;
  }

  @override
  Future<void> syncAll(List<ActionItem> items, {required bool enabled}) async {}
}

class _FakeWidgetSyncService implements WidgetSyncService {
  int syncCount = 0;
  List<ActionItem> lastSynced = [];

  @override
  void dispose() {}

  @override
  Future<void> initialize({
    required void Function(Uri uri) onWidgetLaunch,
  }) async {}

  @override
  Future<void> syncTasks(List<ActionItem> tasks) async {
    syncCount += 1;
    lastSynced = List.of(tasks);
  }
}

void main() {
  testWidgets('Sample dump populates actions and supports completion & filter',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('VoiceDrop'), findsOneWidget);
    expect(find.text('Hold to speak'), findsOneWidget);
    expect(find.text('Try Sample'), findsOneWidget);

    await tester.tap(find.text('Try Sample'));
    await tester.pumpAndSettle();

    expect(find.text('Call Maya'), findsOneWidget);
    expect(find.text('Pick up coffee beans and oat milk'), findsOneWidget);
    expect(find.text('Fix the billing webhook'), findsOneWidget);
    expect(find.text('Inbox (3)'), findsOneWidget);

    // Filter to Urgent only.
    await tester.tap(find.text('Urgent (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Fix the billing webhook'), findsOneWidget);
    expect(find.text('Call Maya'), findsNothing);

    // Switch back to Inbox and complete a task via its Semantics button.
    await tester.tap(find.text('Inbox (3)'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Complete Call Maya'));
    await tester.pumpAndSettle();

    expect(find.text('Inbox (2)'), findsOneWidget);
    expect(find.text('Done (1)'), findsOneWidget);
  });

  testWidgets('Genuine hold-to-speak captures live words on press and saves on release',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 30),
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    final buttonCenter = tester.getCenter(find.text('Hold to speak'));
    final gesture = await tester.startGesture(buttonCenter);
    await tester.pump(const Duration(milliseconds: 50));

    expect(controller.phase, CapturePhase.listening);
    expect(find.text('Release to save · 0:00'), findsOneWidget);

    voice.emitSoundLevel(0.85);
    voice.emitWords('Email Alex tomorrow and buy espresso beans');
    await tester.pump();
    expect(
      find.text('Email Alex tomorrow and buy espresso beans'),
      findsOneWidget,
    );

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();

    expect(controller.phase, CapturePhase.idle);
    expect(find.text('Email Alex'), findsOneWidget);
    expect(find.text('Buy espresso beans'), findsOneWidget);
  });

  testWidgets('Hold capture continues cleanly beyond 10 seconds with no cutoff',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 30),
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    final gesture =
        await tester.startGesture(tester.getCenter(find.text('Hold to speak')));
    await tester.pump();

    for (var s = 0; s < 12; s++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(controller.phase, CapturePhase.listening);
    expect(controller.elapsedSeconds, 12);
    expect(find.text('Listening · 0:12'), findsOneWidget);

    voice.emitWords('Prepare Q1 roadmap tomorrow');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();

    expect(controller.phase, CapturePhase.idle);
    expect(find.text('Prepare Q1 roadmap'), findsOneWidget);
  });

  testWidgets('Slide up to cancel discards captured words',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    final buttonCenter = tester.getCenter(find.text('Hold to speak'));
    final gesture = await tester.startGesture(buttonCenter);
    await tester.pump(const Duration(milliseconds: 40));

    voice.emitWords('Cancel this reminder tomorrow');
    await tester.pump();

    await gesture.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(find.text('Release to cancel'), findsAtLeastNWidgets(1));

    await gesture.up();
    await tester.pumpAndSettle();

    expect(controller.phase, CapturePhase.idle);
    expect(controller.tasks, isEmpty);
    expect(voice.cancelCount, 1);
  });

  testWidgets('Pointer cancel stops capture safely without saving',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    final gesture =
        await tester.startGesture(tester.getCenter(find.text('Hold to speak')));
    await tester.pump(const Duration(milliseconds: 40));
    expect(controller.phase, CapturePhase.listening);

    voice.emitWords('Interrupted clip');
    await gesture.cancel();
    await tester.pumpAndSettle();

    expect(controller.phase, CapturePhase.idle);
    expect(controller.tasks, isEmpty);
  });

  testWidgets('Quick Type fallback remains usable and adds tasks',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
    );
    await controller.init();

    await tester.pumpWidget(VoiceDropApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(CupertinoIcons.keyboard).first);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextField),
      'Book dentist tomorrow at 10am',
    );
    await tester.tap(find.text('Extract Action Items'));
    await tester.pumpAndSettle();

    expect(find.text('Book dentist'), findsOneWidget);
  });

  testWidgets('Respects reduced motion accessibility preference cleanly',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      finalizeGraceTimeout: const Duration(milliseconds: 30),
    );
    await controller.init();

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: VoiceDropApp(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    final gesture =
        await tester.startGesture(tester.getCenter(find.text('Hold to speak')));
    await tester.pump();
    expect(controller.phase, CapturePhase.listening);
    voice.emitWords('Send contract tonight');
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();

    expect(find.text('Send contract'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Renders cleanly in both light and dark themes across states',
      (WidgetTester tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    for (final brightness in [Brightness.light, Brightness.dark]) {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      final repo = _InMemoryTaskRepository();
      final voice = _FakeVoiceCaptureService();
      final controller = VoiceDropController(
        repository: repo,
        voiceService: voice,
        finalizeGraceTimeout: const Duration(milliseconds: 30),
      );
      await controller.init();

      await tester.pumpWidget(VoiceDropApp(controller: controller));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final gesture = await tester
          .startGesture(tester.getCenter(find.text('Hold to speak')));
      await tester.pump(const Duration(milliseconds: 40));
      voice.emitWords('Review product notes');
      await tester.pump();
      expect(tester.takeException(), isNull);

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();
      expect(find.text('Review product notes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('Controller schedules notifications and syncs home widget',
      (WidgetTester tester) async {
    final repo = _InMemoryTaskRepository();
    final voice = _FakeVoiceCaptureService();
    final notifications = _FakeNotificationService();
    final widgetSync = _FakeWidgetSyncService();
    final controller = VoiceDropController(
      repository: repo,
      voiceService: voice,
      notificationService: notifications,
      widgetSyncService: widgetSync,
    );
    await controller.init();

    await controller.submitTranscript('Call Maya tomorrow at 3pm');
    expect(notifications.scheduledIds, hasLength(1));
    expect(widgetSync.lastSynced, hasLength(1));

    final taskId = controller.tasks.first.id;
    await controller.toggleTaskDone(taskId);
    expect(notifications.cancelledIds, contains(taskId));

    await controller.sendTestNotification();
    expect(notifications.testNotificationCount, 1);
  });
}
