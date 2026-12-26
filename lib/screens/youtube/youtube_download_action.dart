import 'package:flutter/material.dart';

import '../../services/browser/video_download/video_downloader.dart';
import '../../services/browser/video_download/video_muxer.dart';
import '../../services/youtube/youtube_service.dart';
import '../../utils/dialogs.dart';
import '../../i18n/retro_strings.dart';
import 'youtube_strings.dart';

/// Fork: saves [video] for watching offline (Windows, with yt-dlp): asks
/// for the quality, and once for ffmpeg when it is needed to join picture
/// and sound. The download shows in the browser's downloads list.
Future<void> downloadYouTubeVideo(BuildContext context, YouTubeVideo video) async {
  if (!YtDlpTool.isSupported) return;
  final quality = await showOptionPickerDialog<YouTubeDownloadQuality>(
    context,
    title: YtStrings.downloadVideo,
    options: [
      for (final q in YouTubeDownloadQuality.values) (icon: null, label: YtStrings.downloadQuality(q.name), value: q),
    ],
  );
  if (quality == null || !context.mounted) return;
  var mayFetchFfmpeg = true;
  if (quality != YouTubeDownloadQuality.audio && await VideoMuxer.needsDownload) {
    if (!context.mounted) return;
    mayFetchFfmpeg = await showConfirmDialog(
      context,
      title: RetroStrings.videoNeedsFfmpegTitle,
      message: YtStrings.downloadNeedsFfmpeg,
      confirmText: RetroStrings.videoFfmpegDownload,
      cancelText: RetroStrings.videoSaveWithout,
    );
  }
  await VideoDownloader.instance.startYouTube(
    videoId: video.id,
    title: video.title,
    quality: quality,
    mayFetchFfmpeg: mayFetchFfmpeg,
  );
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(YtStrings.downloadStarted)));
  }
}
