import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_source_info.dart';
import 'package:plezy/media/tv_audio_support.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/services/jellyfin_client.dart';
import 'package:plezy/services/playback_initialization_types.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/plex_client.dart';
import 'package:plezy/services/settings_service.dart';

import '../test_helpers/backend_client_fixtures.dart';
import '../test_helpers/http_fixtures.dart';
import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

/// What the mocked Plex decision answers as its container.
var decisionContainer = 'mp4';

MediaAudioTrack _track(int id, String codec, {String? lang = 'eng', int channels = 6, String? title}) =>
    MediaAudioTrack(id: id, codec: codec, languageCode: lang, channels: channels, title: title, selected: false);

void main() {
  tearDown(() => TvAudioSupport.debugLimitedOverride = null);

  group('TvAudioSupport', () {
    test('only a limited build refuses any codec', () {
      TvAudioSupport.debugLimitedOverride = false;
      expect(TvAudioSupport.canDecode('dca'), isTrue);
      expect(TvAudioSupport.transcodeAudioCodecs('aac,dts'), 'aac,dts');
    });

    test('a Samsung TV cannot decode DTS, TrueHD or FLAC; everything else plays', () {
      TvAudioSupport.debugLimitedOverride = true;
      for (final codec in ['dca', 'DCA-MA', 'dts', 'dts-hd', 'truehd', 'mlp', 'flac', 'alac']) {
        expect(TvAudioSupport.canDecode(codec), isFalse, reason: codec);
      }
      for (final codec in ['aac', 'ac3', 'eac3', 'mp3', 'opus', 'pcm_s24le', 'vorbis', null, '']) {
        expect(TvAudioSupport.canDecode(codec), isTrue, reason: '$codec');
      }
    });

    test('transcode profiles drop undecodable codecs and lead with AC3', () {
      TvAudioSupport.debugLimitedOverride = true;
      expect(TvAudioSupport.transcodeAudioCodecs('aac,mp3,ac3,eac3,flac,opus,dts,truehd'), 'ac3,aac,mp3,eac3,opus');
      expect(TvAudioSupport.transcodeAudioCodecs('aac,mp3,ac3,eac3,opus,dts'), 'ac3,aac,mp3,eac3,opus');
    });

    test('the sibling is a same-language, non-commentary track with the most channels', () {
      TvAudioSupport.debugLimitedOverride = true;
      final dts = _track(1, 'dca');
      final tracks = [
        dts,
        _track(2, 'aac', channels: 2),
        _track(3, 'ac3', title: 'Director commentary'),
        _track(4, 'ac3'),
        _track(5, 'eac3', lang: 'fra', channels: 8),
      ];
      expect(TvAudioSupport.compatibleAudioSibling(dts, tracks)?.id, 4);
      expect(TvAudioSupport.compatibleAudioSibling(tracks[1], tracks), isNull, reason: 'AAC already plays');
      expect(TvAudioSupport.compatibleAudioSibling(dts, [dts, _track(5, 'eac3', lang: 'fra')]), isNull);
    });
  });

  group('Plex on a Samsung TV', () {
    late AppDatabase db;
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      PlexApiCache.initialize(db);
      TvAudioSupport.debugLimitedOverride = true;
    });
    tearDown(() => db.close());

    Future<({PlaybackInitializationResult result, Uri? decision})> open(
      List<Map<String, Object?>> audio, {
      int? selectedAudioStreamId,
    }) async {
      Uri? decision;
      final client = testPlexClient(
        serverId: ServerId('server-id'),
        handler: (request) async {
          if (request.url.path == '/library/metadata/42') {
            return http.Response(
              jsonEncode({
                'MediaContainer': {
                  'Metadata': [
                    {
                      'ratingKey': '42',
                      'type': 'movie',
                      'title': 'Film',
                      'Media': [
                        {
                          'id': 7,
                          'container': 'mkv',
                          'Part': [
                            {
                              'id': 99,
                              'key': '/library/parts/99/file.mkv',
                              'Stream': [
                                {'streamType': 1, 'id': 300, 'codec': 'hevc'},
                                for (final stream in audio) {'streamType': 2, ...stream},
                              ],
                            },
                          ],
                        },
                      ],
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path == '/video/:/transcode/universal/decision') {
            decision = request.url;
            return http.Response(
              jsonEncode({
                'MediaContainer': {
                  'generalDecisionCode': 1001,
                  'transcodeDecisionCode': 1001,
                  'Metadata': [
                    {
                      'Media': [
                        {'container': decisionContainer, 'protocol': 'hls', 'selected': true},
                      ],
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('unexpected request', 500);
        },
      );
      try {
        final result = await client.getPlaybackInitialization(
          PlaybackInitializationOptions(
            metadata: testMediaItem(id: '42', backend: MediaBackend.plex, kind: MediaKind.movie, serverId: 'server-id'),
            selectedMediaIndex: 0,
            selectedAudioStreamId: selectedAudioStreamId,
            qualityPreset: TranscodeQualityPreset.original,
            sessionIdentifier: 'session-id',
            transcodeSessionId: 'transcode-id',
          ),
        );
        return (result: result, decision: decision);
      } finally {
        client.close();
      }
    }

    test('DTS with a Dolby Digital track in the same language direct-plays the Dolby track', () async {
      final run = await open([
        {'id': 301, 'codec': 'dca', 'languageCode': 'eng', 'channels': 6, 'selected': true},
        {'id': 302, 'codec': 'ac3', 'languageCode': 'eng', 'channels': 6},
      ]);
      expect(run.decision, isNull);
      expect(run.result.playMethod, 'DirectPlay');
      expect(run.result.activeAudioStreamId, 302);
      expect(run.result.mediaInfo!.audioTracks.singleWhere((track) => track.selected).id, 302);
    });

    test('DTS only: the server copies the video and converts the audio', () async {
      final run = await open([
        {'id': 301, 'codec': 'dca', 'languageCode': 'eng', 'channels': 6, 'selected': true},
      ]);
      final params = run.decision!.queryParameters;
      expect(params['directPlay'], '0');
      expect(params['directStream'], '1');
      expect(params['audioStreamID'], '301');
      expect(params['X-Plex-Client-Profile-Extra'], isNot(contains('dca')));
      expect(run.result.isTranscoding, isTrue);
    });

    test('a DTS track the user picked is converted, never swapped', () async {
      final run = await open([
        {'id': 301, 'codec': 'dca', 'languageCode': 'eng', 'channels': 6},
        {'id': 302, 'codec': 'ac3', 'languageCode': 'eng', 'channels': 6, 'selected': true},
      ], selectedAudioStreamId: 301);
      expect(run.decision!.queryParameters['audioStreamID'], '301');
      expect(run.result.isTranscoding, isTrue);
    });

    test('playable audio still direct-plays untouched', () async {
      final run = await open([
        {'id': 301, 'codec': 'eac3', 'languageCode': 'eng', 'channels': 6, 'selected': true},
      ]);
      expect(run.decision, isNull);
      expect(run.result.playMethod, 'DirectPlay');
    });

    group('sound repair for AAC', () {
      final movie = testMediaItem(
        id: '42',
        backend: MediaBackend.plex,
        kind: MediaKind.movie,
        serverId: 'server-id',
      );
      const aac = {'id': 301, 'codec': 'aac', 'languageCode': 'deu', 'channels': 2, 'selected': true};

      setUp(() async {
        resetSharedPreferencesForTest();
        await SettingsService.getInstance();
      });

      test('AAC plays directly until it is switched on', () async {
        final run = await open([aac]);
        expect(run.result.isTranscoding, isFalse);
        expect(run.decision, isNull);
      });

      test('switched on for the title, the server converts the sound and keeps the video', () async {
        await TvAudioSupport.setConvertsAac(movie, true);
        final run = await open([aac]);
        expect(run.result.isTranscoding, isTrue);
        final query = run.decision!.queryParameters;
        expect(query['directPlay'], '0');
        expect(query['directStream'], '1', reason: 'the video is copied');
        expect(query['directStreamAudio'], '0');
        expect(query['X-Plex-Client-Profile-Extra'], contains('audioCodec=ac3%2Ceac3%2Cmp3'));

        await TvAudioSupport.setConvertsAac(movie, false);
        expect((await open([aac])).result.isTranscoding, isFalse);
      });

      test('the setting for all titles converts too, but leaves Dolby Digital alone', () async {
        await SettingsService.instance.write(SettingsService.convertAacAlways, true);
        expect((await open([aac])).result.isTranscoding, isTrue);
        final dolby = await open([
          {'id': 301, 'codec': 'ac3', 'languageCode': 'deu', 'channels': 2, 'selected': true},
        ]);
        expect(dolby.result.isTranscoding, isFalse);
      });

      test('a series shares one switch across its episodes', () async {
        MediaItem episode(String id) => testMediaItem(
          id: id,
          backend: MediaBackend.plex,
          kind: MediaKind.episode,
          serverId: 'server-id',
          grandparentId: '9',
        );
        await TvAudioSupport.setConvertsAac(episode('1'), true);
        expect(TvAudioSupport.convertsAac(episode('2')), isTrue);
        expect(TvAudioSupport.convertsAac(movie), isFalse);
      });
    });

    test('a Samsung TV gets MPEG-TS segments, which it can play', () async {
      PlexClient.debugTsOnlyOverride = true;
      addTearDown(() => PlexClient.debugTsOnlyOverride = null);
      decisionContainer = 'mpegts';
      addTearDown(() => decisionContainer = 'mp4');
      final run = await open([
        {'id': 301, 'codec': 'dca', 'languageCode': 'eng', 'channels': 6, 'selected': true},
      ]);
      expect(run.result.isTranscoding, isTrue);
      final profile = run.decision!.queryParameters['X-Plex-Client-Profile-Extra']!;
      expect(profile, contains('container=mpegts'));
      expect(profile, isNot(contains('container=mp4')));
    });

    test('other builds direct-play DTS as before', () async {
      TvAudioSupport.debugLimitedOverride = false;
      final run = await open([
        {'id': 301, 'codec': 'dca', 'languageCode': 'eng', 'channels': 6, 'selected': true},
      ]);
      expect(run.decision, isNull);
      expect(run.result.playMethod, 'DirectPlay');
    });
  });

  group('Jellyfin on a Samsung TV', () {
    setUp(() => TvAudioSupport.debugLimitedOverride = true);

    Future<({PlaybackInitializationResult result, Map<String, dynamic>? body, Uri? uri})> open(
      List<Map<String, Object?>> audio, {
      bool transcodingUrl = true,
    }) async {
      Map<String, dynamic>? body;
      Uri? uri;
      final streams = [
        {'Index': 0, 'Type': 'Video', 'Codec': 'hevc'},
        for (final stream in audio) {'Type': 'Audio', ...stream},
      ];
      final client = JellyfinClient.forTesting(
        connection: testJellyfinConnection(),
        httpClient: MockClient((request) async {
          if (request.url.path.endsWith('/Items/item-1') && !request.url.path.contains('PlaybackInfo')) {
            return jsonResponse({
              'Id': 'item-1',
              'Type': 'Movie',
              'Name': 'Movie',
              'MediaSources': [
                {'Id': 'src-1', 'Container': 'mkv', 'MediaStreams': streams},
              ],
            });
          }
          if (request.url.path == '/Items/item-1/PlaybackInfo') {
            uri = request.url;
            body = jsonDecode(request.body) as Map<String, dynamic>;
            final directPlay = body!['EnableDirectPlay'] != false;
            return jsonResponse({
              'PlaySessionId': 'play-1',
              'MediaSources': [
                {
                  'Id': 'src-1',
                  'Container': 'mkv',
                  'MediaStreams': streams,
                  'SupportsDirectPlay': directPlay,
                  if (!directPlay && transcodingUrl)
                    'TranscodingUrl': '/videos/item-1/master.m3u8?MediaSourceId=src-1&PlaySessionId=play-1',
                },
              ],
            });
          }
          return http.Response('{}', 404);
        }),
      );
      try {
        final result = await client.getPlaybackInitialization(
          PlaybackInitializationOptions(
            metadata: testMediaItem(id: 'item-1', backend: MediaBackend.jellyfin, kind: MediaKind.movie),
            selectedMediaIndex: 0,
          ),
        );
        return (result: result, body: body, uri: uri);
      } finally {
        client.close();
      }
    }

    test('DTS with a Dolby Digital track in the same language plays that track directly', () async {
      final run = await open([
        {'Index': 1, 'Codec': 'dts', 'Language': 'eng', 'Channels': 6, 'IsDefault': true},
        {'Index': 2, 'Codec': 'ac3', 'Language': 'eng', 'Channels': 6},
      ]);
      expect(run.body!['AudioStreamIndex'], 2);
      expect(run.body!.containsKey('EnableDirectPlay'), isFalse);
      expect(run.result.playMethod, 'DirectPlay');
      expect(run.result.activeAudioStreamId, 2);
    });

    test('DTS only: direct play is withheld and the server stream is used', () async {
      final run = await open([
        {'Index': 1, 'Codec': 'dts', 'Language': 'eng', 'Channels': 6, 'IsDefault': true},
      ]);
      expect(run.body!['EnableDirectPlay'], isFalse);
      final profiles = (run.body!['DeviceProfile'] as Map)['TranscodingProfiles'] as List;
      for (final profile in profiles.cast<Map>().where((p) => p['Type'] == 'Video')) {
        expect(profile['AudioCodec'], startsWith('ac3,'));
        expect(profile['AudioCodec'], isNot(contains('dts')));
        expect(profile['AudioCodec'], isNot(contains('truehd')));
      }
      expect(run.result.isTranscoding, isTrue);
      expect(run.result.videoUrl, contains('master.m3u8'));
    });

    test('a server that sends no stream falls back to the file', () async {
      final run = await open([
        {'Index': 1, 'Codec': 'truehd', 'Language': 'eng', 'Channels': 8, 'IsDefault': true},
      ], transcodingUrl: false);
      expect(run.result.isTranscoding, isFalse);
      expect(run.result.playMethod, 'DirectPlay');
    });

    test('other builds keep direct play and the full codec list', () async {
      TvAudioSupport.debugLimitedOverride = false;
      final run = await open([
        {'Index': 1, 'Codec': 'dts', 'Language': 'eng', 'Channels': 6, 'IsDefault': true},
      ]);
      expect(run.body!.containsKey('EnableDirectPlay'), isFalse);
      final profiles = (run.body!['DeviceProfile'] as Map)['TranscodingProfiles'] as List;
      expect((profiles.first as Map)['AudioCodec'], 'aac,mp3,ac3,eac3,flac,opus,dts,truehd');
      expect(run.result.playMethod, 'DirectPlay');
    });
  });
}
