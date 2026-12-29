import 'dart:async';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

class VoiceCaptureError {
  const VoiceCaptureError({
    required this.code,
    this.permanent = false,
  });

  final String code;
  final bool permanent;

  String get _normalized => code.toLowerCase();

  bool get isPermissionDenied =>
      _normalized.contains('permission') || _normalized.contains('denied');

  bool get isUnavailable =>
      _normalized.contains('notavailable') ||
      _normalized.contains('unavailable') ||
      _normalized.contains('not_available');

  bool get isTimeoutOrNoMatch =>
      _normalized.contains('speech_timeout') ||
      _normalized.contains('no_match');

  bool get isBusy => _normalized.contains('busy');

  bool get isNetwork => _normalized.contains('network');

  bool get isAudioError => _normalized.contains('audio');

  String get userMessage {
    if (isPermissionDenied) {
      return 'Microphone or speech permission was denied. Enable it in Settings or use Quick Type.';
    }
    if (isUnavailable) {
      return 'Speech recognition is unavailable on this device. Use Quick Type instead.';
    }
    if (isNetwork) {
      return 'Speech service needs a network connection or an offline speech pack.';
    }
    if (isAudioError) {
      return 'Could not access the microphone. Check if another app is using audio.';
    }
    if (isTimeoutOrNoMatch) {
      return 'No speech detected. Hold the button while speaking, then release.';
    }
    return 'Speech recognition interrupted ($code). Try again or use Quick Type.';
  }
}

class VoiceInitResult {
  const VoiceInitResult.ready()
      : ready = true,
        error = null;

  const VoiceInitResult.failure(this.error) : ready = false;

  final bool ready;
  final VoiceCaptureError? error;
}

abstract class VoiceCaptureService {
  Future<VoiceInitResult> initialize({
    required void Function(VoiceCaptureError error) onError,
    required void Function(String status) onStatus,
  });

  Future<bool> startListening({
    required void Function(String words, bool isFinal) onResult,
    required void Function(double normalizedLevel) onSoundLevel,
  });

  Future<void> stopListening();
  Future<void> cancelListening();
  bool get isListening;
}

class DeviceVoiceCaptureService implements VoiceCaptureService {
  DeviceVoiceCaptureService({SpeechToText? speech})
      : _speech = speech ?? SpeechToText();

  final SpeechToText _speech;
  bool _initialized = false;
  void Function(VoiceCaptureError error)? _onError;
  void Function(String status)? _onStatus;
  VoiceCaptureError? _initError;

  @override
  bool get isListening => _speech.isListening;

  @override
  Future<VoiceInitResult> initialize({
    required void Function(VoiceCaptureError error) onError,
    required void Function(String status) onStatus,
  }) async {
    _onError = onError;
    _onStatus = onStatus;
    _initError = null;
    if (_initialized) return const VoiceInitResult.ready();

    try {
      _initialized = await _speech.initialize(
        onError: _handleError,
        onStatus: _handleStatus,
        finalTimeout: const Duration(milliseconds: 900),
      );
      if (_initialized) {
        return const VoiceInitResult.ready();
      }
      final err = _initError ??
          const VoiceCaptureError(
            code: 'recognizerNotAvailable',
            permanent: true,
          );
      return VoiceInitResult.failure(err);
    } on PlatformException catch (e) {
      return VoiceInitResult.failure(
        VoiceCaptureError(code: e.code, permanent: true),
      );
    } catch (_) {
      return const VoiceInitResult.failure(
        VoiceCaptureError(code: 'recognizerNotAvailable', permanent: true),
      );
    }
  }

  void _handleError(SpeechRecognitionError error) {
    final captureError = VoiceCaptureError(
      code: error.errorMsg,
      permanent: error.permanent,
    );
    _initError = captureError;
    _onError?.call(captureError);
  }

  void _handleStatus(String status) {
    _onStatus?.call(status);
  }

  @override
  Future<bool> startListening({
    required void Function(String words, bool isFinal) onResult,
    required void Function(double normalizedLevel) onSoundLevel,
  }) async {
    try {
      await _speech.listen(
        onResult: (SpeechRecognitionResult result) {
          onResult(result.recognizedWords, result.finalResult);
        },
        onSoundLevelChange: (double level) {
          // speech_to_text reports dB roughly between -2 and 10+ on Android/iOS.
          final normalized = ((level + 2.0) / 12.0).clamp(0.08, 1.0);
          onSoundLevel(normalized);
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: false,
          listenMode: ListenMode.dictation,
          autoPunctuation: true,
          listenFor: const Duration(minutes: 5),
          pauseFor: const Duration(seconds: 6),
        ),
      );
      return true;
    } on ListenFailedException catch (e) {
      _onError?.call(
        VoiceCaptureError(
          code: e.message ?? 'listen_failed',
          permanent: true,
        ),
      );
      return false;
    } on PlatformException catch (e) {
      _onError?.call(VoiceCaptureError(code: e.code, permanent: true));
      return false;
    } catch (_) {
      _onError?.call(
        const VoiceCaptureError(code: 'listen_failed', permanent: true),
      );
      return false;
    }
  }

  @override
  Future<void> stopListening() async {
    if (_speech.isListening) {
      await _speech.stop();
    }
  }

  @override
  Future<void> cancelListening() async {
    if (_speech.isListening) {
      await _speech.cancel();
    }
  }
}
