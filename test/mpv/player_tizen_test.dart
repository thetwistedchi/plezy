import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/mpv/models.dart';
import 'package:plezy/mpv/player/platform/player_tizen.dart';
import 'package:plezy/mpv/player/player_streams.dart';
import 'package:video_player_videohole/video_player.dart' as vh;
import 'package:video_player_videohole/video_player_platform_interface.dart' as vhi;

class FakeVideoPlayerController extends vh.VideoPlayerController {
  FakeVideoPlayerController(
    super.dataSource, {
    super.httpHeaders,
    super.formatHint,
    Completer<void>? initializeCompleter,
    Completer<void>? disposeCompleter,
    this.initializeError,
    this.mediaDuration = const Duration(minutes: 5),
    this.audioTrackList = const <vh.AudioTrack>[],
    this.textTrackList = const <vh.TextTrack>[],
  }) : _initializeCompleter = initializeCompleter,
       _disposeCompleter = disposeCompleter,
       super.network();

  final Completer<void>? _initializeCompleter;
  final Completer<void>? _disposeCompleter;
  final Object? initializeError;
  final Duration mediaDuration;
  final List<vh.AudioTrack> audioTrackList;
  final List<vh.TextTrack> textTrackList;

  int initializeCalls = 0;
  int disposeCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  final List<Duration> seekCalls = [];
  final List<double> volumeCalls = [];
  final List<double> speedCalls = [];

  @override
  Future<void> initialize() async {
    initializeCalls++;
    if (_initializeCompleter != null) {
      await _initializeCompleter.future;
    }
    if (initializeError != null) {
      throw initializeError!;
    }
    value = value.copyWith(
      isInitialized: true,
      duration: vhi.DurationRange(Duration.zero, mediaDuration),
      size: const Size(1920, 1080),
    );
  }

  @override
  Future<void> play() async {
    playCalls++;
    value = value.copyWith(isPlaying: true, isCompleted: false);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    value = value.copyWith(isPlaying: false);
  }

  /// When set, seekTo waits on it before landing (a slow native seek).
  Completer<void>? seekGate;

  @override
  Future<void> seekTo(Duration position) async {
    seekCalls.add(position);
    final gate = seekGate;
    if (gate != null) await gate.future;
    value = value.copyWith(position: position, isCompleted: position >= mediaDuration);
  }

  @override
  Future<void> setVolume(double volume) async {
    volumeCalls.add(volume);
    value = value.copyWith(volume: volume);
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async {
    speedCalls.add(speed);
    value = value.copyWith(playbackSpeed: speed);
  }

  @override
  Future<List<vh.AudioTrack>?> get audioTracks async => audioTrackList;

  @override
  Future<List<vh.TextTrack>?> get textTracks async => textTrackList;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (_disposeCompleter != null) {
      await _disposeCompleter.future;
    }
    super.dispose();
  }

  void emitValue(vh.VideoPlayerValue nextValue) {
    value = nextValue;
  }

  void emitError(String description) {
    value = value.copyWith(errorDescription: description);
  }

  void emitCompleted() {
    value = value.copyWith(isPlaying: false, isCompleted: true, position: mediaDuration);
  }
}

void main() {
  group('PlayerTizen', () {
    test('open() aborts cleanly when superseded while releasing the previous controller', () async {
      final firstDispose = Completer<void>();
      final created = <FakeVideoPlayerController>[];
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          final c = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            disposeCompleter: created.isEmpty ? firstDispose : null,
          );
          created.add(c);
          return c;
        },
      );
      addTearDown(() async {
        if (!firstDispose.isCompleted) firstDispose.complete();
        await player.dispose();
      });

      await player.open(const Media('https://example.com/first.mkv'));
      expect(created, hasLength(1));
      final firstController = created[0];

      // Start open #2 (blocks while releasing controller #1), then immediately start open #3.
      final secondOpen = player.open(const Media('https://example.com/second.mkv'));
      final thirdOpen = player.open(const Media('https://example.com/third.mkv'));

      // Release finishes for controller #1; open #2 must bail without creating a controller.
      firstDispose.complete();
      await Future.wait([secondOpen, thirdOpen]);

      expect(created, hasLength(2));
      expect(firstController.disposeCalls, 1);
      expect(created[1].dataSource, 'https://example.com/third.mkv');
      expect(player.controller.value, same(created[1]));
      expect(created[1].initializeCalls, 1);
      expect(created[1].playCalls, 1);
    });

    test('open() supersedes an in-flight initialize() without double-disposing the first controller', () async {
      final firstInit = Completer<void>();
      final created = <FakeVideoPlayerController>[];
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          final c = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            initializeCompleter: uri.contains('first') ? firstInit : null,
          );
          created.add(c);
          return c;
        },
      );
      addTearDown(player.dispose);

      final firstOpen = player.open(const Media('https://example.com/first.mkv'));
      await pumpEventQueue();
      expect(created, hasLength(1));

      final secondOpen = player.open(const Media('https://example.com/second.mkv'));
      await secondOpen;

      firstInit.complete();
      await firstOpen;

      expect(created, hasLength(2));
      expect(created[0].disposeCalls, 1);
      expect(player.controller.value, same(created[1]));
      expect(created[1].playCalls, 1);
    });

    test('releases the controller and reports failure when initialize() throws', () async {
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            initializeError: StateError('Failed https://server/video.mkv?X-Plex-Token=secret'),
          );
          return controller;
        },
      );
      addTearDown(player.dispose);

      final errors = <PlayerError>[];
      var failedEvents = 0;
      final sub1 = player.streams.error.listen(errors.add);
      final sub2 = player.streams.fileLoadFailed.listen((_) => failedEvents++);
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
      });

      await player.open(const Media('https://server/video.mkv?X-Plex-Token=secret'));

      expect(player.controller.value, isNull);
      expect(controller.disposeCalls, 1);
      expect(failedEvents, 1);
      expect(errors, hasLength(1));
      expect(errors.single.message, contains('?<redacted>'));
      expect(errors.single.message, isNot(contains('secret')));
    });

    test('reports source failure only once per source even if controller fires repeated errors', () async {
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(uri, httpHeaders: httpHeaders, formatHint: formatHint);
          return controller;
        },
      );
      addTearDown(player.dispose);

      final errors = <PlayerError>[];
      final sourceFailures = <PlayerSourceFailed>[];
      var fileFailedCount = 0;
      final sub1 = player.streams.error.listen(errors.add);
      final sub2 = player.streams.sourceFailed.listen(sourceFailures.add);
      final sub3 = player.streams.fileLoadFailed.listen((_) => fileFailedCount++);
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
        await sub3.cancel();
      });

      await player.open(const Media('https://server/item.mp4?token=abc'));

      controller.emitError('Decode error at https://server/item.mp4?token=abc');
      controller.emitError('Second notification for https://server/item.mp4?token=abc');
      controller.emitError('Third notification');
      await pumpEventQueue();

      expect(errors, hasLength(1));
      expect(sourceFailures, hasLength(1));
      expect(fileFailedCount, 1);
      expect(errors.single.message, isNot(contains('abc')));
      expect(errors.single.message, contains('?<redacted>'));
    });

    test('queues seek, play, and pause requested before initialize() completes', () async {
      final initCompleter = Completer<void>();
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            initializeCompleter: initCompleter,
          );
          return controller;
        },
      );
      addTearDown(player.dispose);

      // Case 1: open with play=true, then pause + seek before initialize finishes.
      final openFuture = player.open(const Media('https://server/a.mkv', start: Duration(seconds: 15)), play: true);
      await player.seek(const Duration(seconds: 45));
      await player.pause();

      expect(controller.seekCalls, isEmpty);
      expect(controller.playCalls, 0);
      expect(controller.pauseCalls, 0);

      initCompleter.complete();
      await openFuture;

      expect(controller.seekCalls, [const Duration(seconds: 45)]);
      expect(controller.playCalls, 0);
      expect(player.state.hasRenderedFrame, isTrue);

      // Case 2: open with play=false, then call play() before initialize finishes.
      final initCompleter2 = Completer<void>();
      final player2 = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            initializeCompleter: initCompleter2,
          );
          return controller;
        },
      );
      addTearDown(player2.dispose);

      final openFuture2 = player2.open(const Media('https://server/b.mkv'), play: false);
      await player2.play();
      expect(controller.playCalls, 0);

      initCompleter2.complete();
      await openFuture2;

      expect(controller.playCalls, 1);
    });

    test('seeking back from the end resets completed to false and emits completed=false', () async {
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            mediaDuration: const Duration(minutes: 2),
          );
          return controller;
        },
      );
      addTearDown(player.dispose);

      final completedEvents = <bool>[];
      final sub = player.streams.completed.listen(completedEvents.add);
      addTearDown(sub.cancel);

      await player.open(const Media('https://server/movie.mp4'));
      controller.emitCompleted();
      await pumpEventQueue();

      expect(player.state.completed, isTrue);
      expect(completedEvents, [true]);

      await player.seek(const Duration(seconds: 30));
      await pumpEventQueue();

      expect(player.state.completed, isFalse);
      expect(completedEvents, [true, false]);
      expect(controller.seekCalls.last, const Duration(seconds: 30));
    });

    test('a native value event during a seek back from the end does not re-latch completed', () async {
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            mediaDuration: const Duration(minutes: 2),
          );
          return controller;
        },
      );
      addTearDown(player.dispose);

      final completedEvents = <bool>[];
      final sub = player.streams.completed.listen(completedEvents.add);
      addTearDown(sub.cancel);

      await player.open(const Media('https://server/movie.mp4'));
      controller.emitCompleted();
      await pumpEventQueue();
      expect(completedEvents, [true]);

      // The real plugin keeps isCompleted=true until seekTo lands; a
      // buffering update arriving meanwhile still carries it.
      final gate = Completer<void>();
      controller.seekGate = gate;
      final seeking = player.seek(const Duration(seconds: 10));
      await pumpEventQueue();
      controller.emitValue(controller.value.copyWith(buffered: 50));
      await pumpEventQueue();
      expect(player.state.completed, isFalse);

      gate.complete();
      await seeking;
      await pumpEventQueue();
      expect(player.state.completed, isFalse);
      expect(completedEvents, [true, false]);

      // A genuine end after that still reports completion.
      controller.emitCompleted();
      await pumpEventQueue();
      expect(completedEvents, [true, false, true]);
    });

    test('seek and pause requested while the previous source is still releasing apply to the new one', () async {
      final firstDispose = Completer<void>();
      final created = <FakeVideoPlayerController>[];
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          final c = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            disposeCompleter: created.isEmpty ? firstDispose : null,
          );
          created.add(c);
          return c;
        },
      );
      addTearDown(() async {
        if (!firstDispose.isCompleted) firstDispose.complete();
        await player.dispose();
      });

      await player.open(const Media('https://server/one.mkv'));
      final secondOpen = player.open(const Media('https://server/two.mkv'));
      await pumpEventQueue();
      expect(player.controller.value, isNull, reason: 'first controller is being released');

      await player.seek(const Duration(seconds: 30));
      await player.pause();

      firstDispose.complete();
      await secondOpen;

      final second = created[1];
      expect(second.seekCalls, [const Duration(seconds: 30)]);
      expect(second.playCalls, 0);
      expect(player.state.hasRenderedFrame, isTrue);
    });

    test('stop() while initialising releases the controller and never plays it', () async {
      final init = Completer<void>();
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(
            uri,
            httpHeaders: httpHeaders,
            formatHint: formatHint,
            initializeCompleter: init,
          );
          return controller;
        },
      );
      addTearDown(player.dispose);

      final opening = player.open(const Media('https://server/a.mkv'));
      await pumpEventQueue();
      await player.stop();
      init.complete();
      await opening;

      expect(player.controller.value, isNull);
      expect(controller.disposeCalls, 1);
      expect(controller.playCalls, 0);
    });

    test('redacts query strings from error text even with single or double quotes', () async {
      late FakeVideoPlayerController controller;
      final player = PlayerTizen(
        controllerFactory: (uri, {required httpHeaders, formatHint}) {
          controller = FakeVideoPlayerController(uri, httpHeaders: httpHeaders, formatHint: formatHint);
          return controller;
        },
      );
      addTearDown(player.dispose);

      final errors = <PlayerError>[];
      final logs = <PlayerLog>[];
      final sub1 = player.streams.error.listen(errors.add);
      final sub2 = player.streams.log.listen(logs.add);
      addTearDown(() async {
        await sub1.cancel();
        await sub2.cancel();
      });

      await player.open(const Media('https://server/a.mp4?X-Plex-Token=tok1'));
      controller.emitError(
        "HTTP 403 for 'https://server/a.mp4?X-Plex-Token=tok1&foo=bar' and \"https://other/b?api_key=tok2\"",
      );
      await pumpEventQueue();

      expect(errors, hasLength(1));
      expect(errors.single.message, isNot(contains('tok1')));
      expect(errors.single.message, isNot(contains('tok2')));
      expect(
        errors.single.message,
        "HTTP 403 for 'https://server/a.mp4?<redacted>' and \"https://other/b?<redacted>\"",
      );
      expect(logs.any((l) => l.text == errors.single.message), isTrue);
    });
  });
}
