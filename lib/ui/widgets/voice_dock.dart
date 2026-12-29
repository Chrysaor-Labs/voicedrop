import 'dart:ui';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../state/voicedrop_controller.dart';
import '../../theme/voicedrop_theme.dart';

class VoiceDock extends StatefulWidget {
  const VoiceDock({
    super.key,
    required this.phase,
    required this.liveTranscript,
    required this.soundLevel,
    required this.elapsedSeconds,
    required this.isAccessibleSession,
    this.errorMessage,
    required this.onHoldStart,
    required this.onHoldEnd,
    required this.onCancel,
    required this.onAccessibilityToggle,
    required this.onDismissError,
    required this.onOpenQuickType,
  });

  final CapturePhase phase;
  final String liveTranscript;
  final double soundLevel;
  final int elapsedSeconds;
  final bool isAccessibleSession;
  final String? errorMessage;
  final VoidCallback onHoldStart;
  final VoidCallback onHoldEnd;
  final VoidCallback onCancel;
  final VoidCallback onAccessibilityToggle;
  final VoidCallback onDismissError;
  final VoidCallback onOpenQuickType;

  @override
  State<VoiceDock> createState() => _VoiceDockState();
}

class _VoiceDockState extends State<VoiceDock> {
  static const double _cancelDragThreshold = -56.0;
  static const double _cancelDragResetThreshold = -38.0;

  int? _activePointer;
  Offset? _pointerDownPosition;
  bool _isPressed = false;
  bool _inCancelZone = false;

  bool get _isStarting => widget.phase == CapturePhase.starting;
  bool get _isListening => widget.phase == CapturePhase.listening;
  bool get _isFinalizing => widget.phase == CapturePhase.finalizing;
  bool get _isProcessing => widget.phase == CapturePhase.processing;
  bool get _isError => widget.phase == CapturePhase.error;
  bool get _isBusy => _isFinalizing || _isProcessing;

  @override
  void didUpdateWidget(covariant VoiceDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.phase == CapturePhase.idle || widget.phase == CapturePhase.error) {
      _inCancelZone = false;
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_isBusy || _activePointer != null) return;
    setState(() {
      _activePointer = event.pointer;
      _pointerDownPosition = event.position;
      _isPressed = true;
      _inCancelZone = false;
    });
    if (!(widget.isAccessibleSession && _isListening)) {
      widget.onHoldStart();
    }
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    final downPosition = _pointerDownPosition;
    if (downPosition == null) return;
    final dy = event.position.dy - downPosition.dy;
    if (!_inCancelZone && dy <= _cancelDragThreshold) {
      setState(() => _inCancelZone = true);
      HapticFeedback.selectionClick();
    } else if (_inCancelZone && dy > _cancelDragResetThreshold) {
      setState(() => _inCancelZone = false);
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    final shouldCancel = _inCancelZone;
    setState(() {
      _activePointer = null;
      _pointerDownPosition = null;
      _isPressed = false;
      _inCancelZone = false;
    });
    if (shouldCancel) {
      widget.onCancel();
    } else {
      widget.onHoldEnd();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointer) return;
    setState(() {
      _activePointer = null;
      _pointerDownPosition = null;
      _isPressed = false;
      _inCancelZone = false;
    });
    widget.onCancel();
  }

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final bottomPadding = MediaQuery.viewPaddingOf(context).bottom;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final showCard = _isStarting ||
        _isListening ||
        _isFinalizing ||
        _isProcessing ||
        _isError;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, bottomPadding + 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 200),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: showCard
                ? Padding(
                    key: ValueKey('capture_card_${_isError ? 'error' : 'live'}'),
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _CaptureStatusCard(
                      phase: widget.phase,
                      transcript: widget.liveTranscript,
                      soundLevel: widget.soundLevel,
                      elapsedSeconds: widget.elapsedSeconds,
                      inCancelZone: _inCancelZone,
                      errorMessage: widget.errorMessage,
                      reduceMotion: reduceMotion,
                      onCancel: widget.onCancel,
                      onDismissError: widget.onDismissError,
                      onQuickType: () {
                        widget.onDismissError();
                        widget.onOpenQuickType();
                      },
                    ),
                  )
                : const SizedBox.shrink(key: ValueKey('empty_capture_card')),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(34),
            child: BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: reduceMotion ? 0 : 16,
                sigmaY: reduceMotion ? 0 : 16,
              ),
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: palette.frostedDock,
                  borderRadius: BorderRadius.circular(34),
                  border: Border.all(color: palette.hairline, width: 0.9),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(34),
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        palette.glassHighlight.withValues(alpha: 0.18),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  padding: const EdgeInsets.all(7),
                  child: Row(
                    children: [
                      _DockKeyboardButton(
                        enabled: !_isListening &&
                            !_isStarting &&
                            !_isFinalizing &&
                            !_isProcessing,
                        onTap: widget.onOpenQuickType,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _HoldToSpeakButton(
                          phase: widget.phase,
                          soundLevel: widget.soundLevel,
                          elapsedSeconds: widget.elapsedSeconds,
                          isPressed: _isPressed,
                          inCancelZone: _inCancelZone,
                          isAccessibleSession: widget.isAccessibleSession,
                          reduceMotion: reduceMotion,
                          onPointerDown: _handlePointerDown,
                          onPointerMove: _handlePointerMove,
                          onPointerUp: _handlePointerUp,
                          onPointerCancel: _handlePointerCancel,
                          onAccessibilityToggle: widget.onAccessibilityToggle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CaptureStatusCard extends StatelessWidget {
  const _CaptureStatusCard({
    required this.phase,
    required this.transcript,
    required this.soundLevel,
    required this.elapsedSeconds,
    required this.inCancelZone,
    required this.errorMessage,
    required this.reduceMotion,
    required this.onCancel,
    required this.onDismissError,
    required this.onQuickType,
  });

  final CapturePhase phase;
  final String transcript;
  final double soundLevel;
  final int elapsedSeconds;
  final bool inCancelZone;
  final String? errorMessage;
  final bool reduceMotion;
  final VoidCallback onCancel;
  final VoidCallback onDismissError;
  final VoidCallback onQuickType;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final isStarting = phase == CapturePhase.starting;
    final isListening = phase == CapturePhase.listening;
    final isFinalizing = phase == CapturePhase.finalizing;
    final isProcessing = phase == CapturePhase.processing;
    final isError = phase == CapturePhase.error;

    final borderColor = isError
        ? palette.warning.withValues(alpha: 0.45)
        : (isListening && !inCancelZone
            ? palette.accent.withValues(alpha: 0.42)
            : palette.hairline);

    final statusText = isError
        ? 'Could not capture'
        : isStarting
            ? 'Starting microphone...'
            : isFinalizing
                ? 'Finishing capture...'
                : isProcessing
                    ? 'Saving note...'
                    : inCancelZone
                        ? 'Release to cancel'
                        : 'Listening · ${_formatElapsed(elapsedSeconds)}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 14),
      decoration: BoxDecoration(
        color: palette.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 22,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (isError)
                Icon(
                  CupertinoIcons.exclamationmark_circle_fill,
                  size: 16,
                  color: palette.warning,
                )
              else
                _WaveformBars(
                  level: soundLevel,
                  active: isListening && !inCancelZone,
                  reduceMotion: reduceMotion,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isError
                        ? palette.warning
                        : inCancelZone
                            ? palette.secondaryLabel
                            : (isListening ? palette.accent : palette.secondaryLabel),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (isListening || isStarting)
                Semantics(
                  button: true,
                  label: 'Cancel recording',
                  child: InkResponse(
                    onTap: onCancel,
                    radius: 22,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(
                        CupertinoIcons.xmark_circle_fill,
                        size: 20,
                        color: palette.tertiaryLabel,
                      ),
                    ),
                  ),
                )
              else if (isError)
                Semantics(
                  button: true,
                  label: 'Dismiss notice',
                  child: InkResponse(
                    onTap: onDismissError,
                    radius: 22,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(
                        CupertinoIcons.xmark,
                        size: 18,
                        color: palette.secondaryLabel,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (isError) ...[
            Text(
              errorMessage ?? 'Microphone unavailable. Use Quick Type instead.',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: palette.label,
                  ),
            ),
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: onQuickType,
              style: TextButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                backgroundColor: palette.elevatedSurface,
                foregroundColor: palette.label,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(CupertinoIcons.keyboard, size: 15),
              label: const Text('Use Quick Type'),
            ),
          ] else ...[
            Text(
              transcript.isEmpty
                  ? 'Speak naturally — pause anytime while holding'
                  : transcript,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: transcript.isEmpty
                        ? palette.tertiaryLabel
                        : palette.label,
                  ),
            ),
            if (isListening) ...[
              const SizedBox(height: 8),
              Text(
                inCancelZone
                    ? 'Let go to discard this clip'
                    : 'Release to save · Slide up to cancel',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: palette.tertiaryLabel,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  String _formatElapsed(int totalSeconds) {
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

class _WaveformBars extends StatelessWidget {
  const _WaveformBars({
    required this.level,
    required this.active,
    required this.reduceMotion,
  });

  final double level;
  final bool active;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    const multipliers = [0.42, 0.72, 1.0, 0.82, 0.54, 0.76, 0.45];

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (var i = 0; i < multipliers.length; i++)
          AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 95),
            curve: Curves.easeOutCubic,
            margin: const EdgeInsets.symmetric(horizontal: 1.4),
            width: 3,
            height: active
                ? (5 + (17 * level * multipliers[i])).clamp(5.0, 22.0)
                : 5,
            decoration: BoxDecoration(
              color: active ? palette.accent : palette.tertiaryLabel,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
      ],
    );
  }
}

class _HoldToSpeakButton extends StatelessWidget {
  const _HoldToSpeakButton({
    required this.phase,
    required this.soundLevel,
    required this.elapsedSeconds,
    required this.isPressed,
    required this.inCancelZone,
    required this.isAccessibleSession,
    required this.reduceMotion,
    required this.onPointerDown,
    required this.onPointerMove,
    required this.onPointerUp,
    required this.onPointerCancel,
    required this.onAccessibilityToggle,
  });

  final CapturePhase phase;
  final double soundLevel;
  final int elapsedSeconds;
  final bool isPressed;
  final bool inCancelZone;
  final bool isAccessibleSession;
  final bool reduceMotion;
  final void Function(PointerDownEvent event) onPointerDown;
  final void Function(PointerMoveEvent event) onPointerMove;
  final void Function(PointerUpEvent event) onPointerUp;
  final void Function(PointerCancelEvent event) onPointerCancel;
  final VoidCallback onAccessibilityToggle;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    final isStarting = phase == CapturePhase.starting;
    final isListening = phase == CapturePhase.listening;
    final isFinalizing = phase == CapturePhase.finalizing;
    final isProcessing = phase == CapturePhase.processing;
    final isBusy = isFinalizing || isProcessing;

    final scale = reduceMotion
        ? 1.0
        : isListening
            ? (inCancelZone ? 0.96 : 1.02)
            : (isPressed || isStarting ? 0.96 : 1.0);

    final Color bgColor;
    final Color fgColor;
    if (isListening) {
      bgColor = inCancelZone ? palette.elevatedSurface : palette.accent;
      fgColor = inCancelZone ? palette.label : Colors.white;
    } else if (isStarting) {
      bgColor = palette.accent.withValues(alpha: 0.85);
      fgColor = Colors.white;
    } else if (isBusy) {
      bgColor = palette.elevatedSurface;
      fgColor = palette.label;
    } else {
      bgColor = palette.label;
      fgColor = palette.background;
    }

    final String label;
    if (isProcessing) {
      label = 'Saving note...';
    } else if (isFinalizing) {
      label = 'Finishing...';
    } else if (isStarting) {
      label = 'Starting...';
    } else if (isListening) {
      if (inCancelZone) {
        label = 'Release to cancel';
      } else if (isAccessibleSession) {
        label = 'Tap to finish · ${_formatElapsed(elapsedSeconds)}';
      } else {
        label = 'Release to save · ${_formatElapsed(elapsedSeconds)}';
      }
    } else {
      label = 'Hold to speak';
    }

    return Semantics(
      button: true,
      enabled: !isBusy,
      label: isListening
          ? 'Stop and save voice note'
          : 'Hold to speak and capture voice note',
      onTap: isBusy ? null : onAccessibilityToggle,
      child: Focus(
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.space ||
                  event.logicalKey == LogicalKeyboardKey.enter)) {
            if (!isBusy) {
              onAccessibilityToggle();
              return KeyEventResult.handled;
            }
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: onPointerDown,
          onPointerMove: onPointerMove,
          onPointerUp: onPointerUp,
          onPointerCancel: onPointerCancel,
          child: AnimatedScale(
            scale: scale,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 58,
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(29),
                boxShadow: [
                  if (isListening && !inCancelZone)
                    BoxShadow(
                      color: palette.accent
                          .withValues(alpha: 0.28 + soundLevel * 0.22),
                      blurRadius: 18 + soundLevel * 10,
                      spreadRadius: 1,
                    ),
                ],
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (isBusy || isStarting)
                    CupertinoActivityIndicator(color: fgColor)
                  else
                    Icon(
                      isListening
                          ? (inCancelZone
                              ? CupertinoIcons.xmark
                              : CupertinoIcons.waveform)
                          : CupertinoIcons.mic_fill,
                      size: 20,
                      color: fgColor,
                    ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2,
                        color: fgColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _formatElapsed(int totalSeconds) {
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

class _DockKeyboardButton extends StatelessWidget {
  const _DockKeyboardButton({
    required this.enabled,
    required this.onTap,
  });

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = VoiceDropTheme.of(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: 'Quick type note',
      child: Material(
        color: palette.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(27),
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(27),
          child: Container(
            width: 54,
            height: 58,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(27),
              border: Border.all(color: palette.hairline, width: 0.8),
            ),
            child: Icon(
              CupertinoIcons.keyboard,
              size: 21,
              color: enabled ? palette.label : palette.tertiaryLabel,
            ),
          ),
        ),
      ),
    );
  }
}
