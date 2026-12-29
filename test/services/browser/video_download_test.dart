import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/browser/video_download/dash_manifest.dart';
import 'package:plezy/services/browser/video_download/hls_playlist.dart';
import 'package:plezy/services/browser/video_download/video_downloader.dart';
import 'package:plezy/services/browser/video_download/video_muxer.dart';
import 'package:plezy/services/browser/video_download/webvtt.dart';

void main() {
  final base = Uri.parse('https://cdn.example.com/v/master.m3u8');

  group('HLS master with separate sound and subtitles', () {
    const text = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Deutsch",LANGUAGE="de",DEFAULT=YES,URI="audio/de.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",LANGUAGE="en",URI="audio/en.m3u8"
#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Deutsch",LANGUAGE="de",URI="subs/de.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="avc1.4d401e,mp4a.40.2",AUDIO="aud",SUBTITLES="subs"
360/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="aud",SUBTITLES="subs"
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=96000,CODECS="mp4a.40.2",AUDIO="aud"
audio/de.m3u8
''';

    test('lists renditions with language and default', () {
      final master = HlsPlaylist.parse(text, base) as HlsMaster;
      final audio = master.renditions.where((r) => r.type == 'AUDIO').toList();
      expect(audio.map((r) => r.language), ['de', 'en']);
      expect(audio.first.isDefault, isTrue);
      expect(audio.first.uri.toString(), 'https://cdn.example.com/v/audio/de.m3u8');
      expect(master.renditions.where((r) => r.type == 'SUBTITLES').single.name, 'Deutsch');
    });

    test('qualities best first; audio-only variant recognised', () {
      final master = HlsPlaylist.parse(text, base) as HlsMaster;
      expect(master.variants.first.label, '1080p');
      expect(master.hasSeparateAudio(master.variants.first), isTrue);
      expect(master.variants.where((v) => v.isAudioOnly), hasLength(1));
    });
  });

  test('HLS: H.264 with AAC wins over other codecs of the same size', () {
    const text = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=3840x2160,CODECS="hvc1.2.4.L150,mp4a.40.2"
2160-hevc.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080,CODECS="hvc1.1.6.L120,mp4a.40.2"
1080-hevc.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5200000,RESOLUTION=1920x1080,CODECS="avc1.640028,ec-3"
1080-dolby.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
1080-avc.m3u8
''';
    final master = HlsPlaylist.parse(text, base) as HlsMaster;
    expect(master.variants.map((v) => v.uri.pathSegments.last), ['2160-hevc.m3u8', '1080-avc.m3u8']);
    expect(master.variants.map((v) => videoCodecName(v.codecs)), ['HEVC', 'H.264']);
  });

  test("reads ffmpeg's description of a file", () {
    final info = MediaFileInfo.parse('''
  Duration: 01:02:03.50, start: 0.000000, bitrate: 2500 kb/s
  Stream #0:0(und): Video: h264 (High) (avc1 / 0x31637661), yuv420p(tv, bt709, progressive), 1920x1080, 25 fps
  Stream #0:1[0x2](eng): Audio: ac3 (ac-3 / 0x332D6361), 48000 Hz, 5.1(side), fltp, 384 kb/s
  Stream #0:2(eng): Subtitle: subrip (srt)
  Stream #0:3: Video: mjpeg (Baseline), yuvj420p(pc), 600x600 (attached pic)
''');
    expect(info.isPlainH264, isTrue);
    expect(info.seconds, 3723.5);
    expect(info.audios, [(codec: 'ac3', surround: true)]);
    expect(info.subtitles, ['subrip']);
    final hdr = MediaFileInfo.parse(
      '  Stream #0:0: Video: vp9 (Profile 2), yuv420p10le(tv, bt2020nc/bt2020/smpte2084), 3840x2160, 24 fps',
    );
    expect(hdr.isHdr, isTrue);
    expect(hdr.isPlainH264, isFalse);
  });

  group('DASH', () {
    const mpd = '''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT10S">
  <BaseURL>https://cdn.example.com/d/</BaseURL>
  <Period>
    <AdaptationSet mimeType="video/mp4">
      <SegmentTemplate timescale="1000" initialization="\$RepresentationID\$/init.mp4" media="\$RepresentationID\$/seg-\$Number%05d\$.m4s" startNumber="1" duration="4000"/>
      <Representation id="v720" bandwidth="2000000" width="1280" height="720" codecs="avc1.64001f"/>
      <Representation id="v1080" bandwidth="4000000" width="1920" height="1080" codecs="avc1.640028"/>
    </AdaptationSet>
    <AdaptationSet mimeType="audio/mp4" lang="de">
      <Role schemeIdUri="urn:mpeg:dash:role:2011" value="main"/>
      <SegmentTemplate timescale="48000" initialization="a/init.mp4" media="a/\$Time\$.m4s">
        <SegmentTimeline><S t="0" d="96000" r="2"/><S d="48000"/></SegmentTimeline>
      </SegmentTemplate>
      <Representation id="a1" bandwidth="128000" codecs="mp4a.40.2"/>
    </AdaptationSet>
    <AdaptationSet mimeType="text/vtt" lang="en">
      <Representation id="t1" bandwidth="1000"><BaseURL>subs/en.vtt</BaseURL></Representation>
    </AdaptationSet>
  </Period>
</MPD>''';

    test('streams by kind', () {
      final m = DashManifest.parse(mpd, Uri.parse('https://cdn.example.com/x/manifest.mpd'))!;
      expect(m.isLive, isFalse);
      expect(m.isProtected, isFalse);
      expect(m.duration, 10);
      expect(m.videos.map((v) => v.id), ['v720', 'v1080']);
      expect(m.audios.single.language, 'de');
      expect(m.texts.single.language, 'en');
    });

    test('numbered template pieces', () {
      final m = DashManifest.parse(mpd, Uri.parse('https://cdn.example.com/x/manifest.mpd'))!;
      final segments = m.byId('v1080')!.segments();
      expect(segments, hasLength(3)); // 10 s in 4 s pieces
      expect(segments.first.uri.toString(), 'https://cdn.example.com/d/v1080/seg-00001.m4s');
      expect(segments.first.init!.uri.toString(), 'https://cdn.example.com/d/v1080/init.mp4');
    });

    test('timeline pieces', () {
      final m = DashManifest.parse(mpd, Uri.parse('https://cdn.example.com/x/manifest.mpd'))!;
      final segments = m.byId('a1')!.segments();
      expect(segments.map((s) => s.uri.pathSegments.last), ['0.m4s', '96000.m4s', '192000.m4s', '288000.m4s']);
    });

    test('a plain subtitle file is one piece', () {
      final m = DashManifest.parse(mpd, Uri.parse('https://cdn.example.com/x/manifest.mpd'))!;
      expect(m.byId('t1')!.segments().single.uri.toString(), 'https://cdn.example.com/d/subs/en.vtt');
    });

    test('copy protection and live streams are noticed', () {
      final protected = mpd.replaceFirst(
        '<AdaptationSet mimeType="video/mp4">',
        '<AdaptationSet mimeType="video/mp4"><ContentProtection schemeIdUri="urn:uuid:edef8ba9"/>',
      );
      expect(DashManifest.parse(protected, base)!.isProtected, isTrue);
      expect(DashManifest.parse(mpd.replaceFirst('type="static"', 'type="dynamic"'), base)!.isLive, isTrue);
    });

    test('ISO durations', () {
      expect(parseIsoDuration('PT1H2M3.5S'), 3723.5);
      expect(parseIsoDuration('P1DT1S'), 86401);
      expect(parseIsoDuration('nonsense'), isNull);
    });
  });

  group('webVttToSrt', () {
    test('joins pieces, drops repeats and styling', () {
      const vtt = '''WEBVTT
X-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000

00:01.000 --> 00:02.500 align:start
<c.yellow>Hallo</c> <i>Welt</i>

WEBVTT

00:01.000 --> 00:02.500
<c.yellow>Hallo</c> <i>Welt</i>

1:00:03.000 --> 1:00:04.000
Tom &amp; Jerry
''';
      expect(
        webVttToSrt(vtt),
        '1\n00:00:01,000 --> 00:00:02,500\nHallo <i>Welt</i>\n\n'
        '2\n01:00:03,000 --> 01:00:04,000\nTom & Jerry\n\n',
      );
    });
  });

  group('cleanVideoFileName', () {
    test("drops the site's name and adds the quality", () {
      expect(
        cleanVideoFileName('Big Buck Bunny | Vimeo', '1080p', 'mp4', host: 'player.vimeo.com'),
        'Big Buck Bunny (1080p).mp4',
      );
      expect(cleanVideoFileName('BBC iPlayer - Planet Earth', '', 'mp4', host: 'www.bbc.co.uk'), 'Planet Earth.mp4');
    });

    test('keeps parts that are not the site', () {
      expect(
        cleanVideoFileName('Episode 1 - The Return', '', 'mp4', host: 'example.com'),
        'Episode 1 - The Return.mp4',
      );
      expect(cleanVideoFileName('(3) A/B: test', '', 'mp4'), 'A B test.mp4');
    });
  });
}
