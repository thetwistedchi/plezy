import 'dart:io' show Platform;

import 'strings.g.dart';
import '../models/dialogue_boost.dart';
import '../services/retrowave/audio/audio_settings.dart';

/// Texts for the fork's 0.8 additions, English and German. Kept out of the
/// slang files so the fork stays easy to rebase onto upstream Plezy.
class RetroStrings {
  RetroStrings._();

  static bool get _de => LocaleSettings.currentLocale == AppLocale.de;
  static String _t(String en, String de) => _de ? de : en;

  static bool get isGerman => _de;
  static String get remoteShortcuts => _t('Remote shortcuts', 'Tasten der Fernbedienung');
  static String get remoteShortcutsSubtitle =>
      _t('What the TV remote\'s buttons do', 'Was die Tasten der TV-Fernbedienung tun');

  static String get germanVoicesLoading => _t('Looking up German voices…', 'Deutsche Stimmen werden gesucht…');
  static String get germanVoicesNone => _t('No German voices found', 'Keine deutschen Stimmen gefunden');
  static String germanVoicesFrom(String source) => _t('German voices: $source', 'Deutsche Stimmen: $source');
  static String get audioTrack => _t('Audio track', 'Tonspur');
  static String get subtitleTrack => _t('Subtitles', 'Untertitel');

  /// Skip button label for the extra Jellyfin segment kinds, else null.
  static String? skipSegment(String type) => switch (type) {
    'recap' => _t('Skip recap', 'Rückblick überspringen'),
    'preview' => _t('Skip preview', 'Vorschau überspringen'),
    'commercial' => _t('Skip ad', 'Werbung überspringen'),
    _ => null,
  };
  static String get libraryLanguages => _t('Languages for this library', 'Sprachen für diese Mediathek');
  static String libraryLanguagesTitle(String library) => _t('Languages: $library', 'Sprachen: $library');
  static String get profileLanguage => _t('None (profile language)', 'Keine (Sprache des Profils)');
  static String libraryLanguagesActive(String audio, String subtitle) =>
      _t('Languages: audio $audio · subtitles $subtitle', 'Sprachen: Audio $audio · Untertitel $subtitle');
  static String get languageDefault => _t('default', 'Standard');
  static String get audioLanguageCode => _t('Audio language', 'Audiosprache');
  static String get subtitleLanguageCode => _t('Subtitle language', 'Untertitelsprache');
  static String get readerView => _t('Reader view', 'Leseansicht');
  static String get readerFailed => _t('This page could not be loaded.', 'Diese Seite konnte nicht geladen werden.');
  static String get readerEmpty =>
      _t('No article text found on this page.', 'Auf dieser Seite wurde kein Artikeltext gefunden.');
  static String get smallerText => _t('Smaller text', 'Kleinere Schrift');
  static String get largerText => _t('Larger text', 'Größere Schrift');
  static String get playInAppPlayer => _t("Play video in the app's player", 'Video im App-Player abspielen');
  static String get noVideoFound =>
      _t('No playable video found on this page.', 'Auf dieser Seite wurde kein abspielbares Video gefunden.');
  // Fork: page video downloads (lib/services/browser/video_download).
  static String get downloadVideo => _t('Download video', 'Video herunterladen');
  static String get checkingVideo => _t('Checking the video…', 'Video wird geprüft …');
  static String get videoDownloadStarted =>
      _t('Download started. It shows under Downloads.', 'Download gestartet. Er erscheint unter Downloads.');
  static String get videoQuality => _t('Quality', 'Qualität');
  static String get videoOriginal => _t('Original', 'Original');
  static String get videoYouTubeNoDownload =>
      _t("YouTube videos can't be downloaded here.", 'YouTube-Videos können hier nicht heruntergeladen werden.');
  static String get videoProtected => _t(
    'This video is copy protected and can only be played by licensed players.',
    'Dieses Video ist kopiergeschützt und kann nur in lizenzierten Playern abgespielt werden.',
  );
  static String get videoLive =>
      _t("Live streams can't be downloaded.", 'Livestreams können nicht heruntergeladen werden.');
  static String get upcomingAsCalendar => _t('Calendar', 'Kalender');
  static String get upcomingAsList => _t('List', 'Liste');
  static String weekdayShort(int weekday) => _t(
    const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][weekday - 1],
    const ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'][weekday - 1],
  );
  static String get statsSaveImage => _t('Save as image', 'Als Bild speichern');
  static String get statsImageSaved => _t('Image saved', 'Bild gespeichert');
  static String get statsImageFailed => _t("The image couldn't be saved", 'Das Bild konnte nicht gespeichert werden');
  static String get filmSeriesWatchlistMissing => _t('Missing parts to watchlist', 'Fehlende Teile auf die Merkliste');
  static String filmSeriesWatchlistAdded(int n) => _t(
    '$n ${n == 1 ? 'part' : 'parts'} added to the watchlist',
    '$n ${n == 1 ? 'Teil' : 'Teile'} auf die Merkliste gesetzt',
  );

  /// Fork: under the Ratings & links row.
  static String ratingsUpdated(DateTime at) {
    final days = DateTime.now().difference(at).inDays;
    if (days <= 0) return _t('Scores updated today', 'Wertungen heute aktualisiert');
    if (days == 1) return _t('Scores updated yesterday', 'Wertungen gestern aktualisiert');
    return _t('Scores updated $days days ago', 'Wertungen vor $days Tagen aktualisiert');
  }

  static String get correctSubtitleLanguage => _t('Correct a recognised language', 'Erkannte Sprache korrigieren');
  static String get subtitleLanguageIs => _t('The subtitle language is', 'Die Untertitelsprache ist');
  static String get subtitleLanguageUnknown => _t('Unknown', 'Unbekannt');
  static String get settingsSearchHint => _t('Search settings', 'Einstellungen durchsuchen');
  static String get settingsSearchNone => _t('No setting found', 'Keine Einstellung gefunden');
  static String get settingsImportedRestart => _t(
    'Settings imported. Restart Plezy to apply all of them.',
    'Einstellungen importiert. Plezy neu starten, damit alle wirksam werden.',
  );
  static String get videosOnPage => _t('Videos on this page', 'Videos auf dieser Seite');
  static String get videoAudio => _t('Sound', 'Ton');
  static String get videoSubtitles => _t('Subtitles (saved as .srt)', 'Untertitel (als .srt gespeichert)');
  static String get videoJoining => _t('Joining picture and sound', 'Bild und Ton werden zusammengefügt');
  static String get videoConverting => _t('Converting to H.264', 'Wird in H.264 umgewandelt');
  static String get videoFetchingYtDlp => _t('Downloading yt-dlp', 'yt-dlp wird geladen');
  static String get videoFetchingJoinTool => _t('Downloading ffmpeg (once)', 'ffmpeg wird geladen (einmalig)');
  static String get videoNeedsFfmpegTitle => _t('Save as one file?', 'Als eine Datei speichern?');
  static String get videoNeedsFfmpeg => _t(
    'To save this video as one MP4 file, Plezy needs ffmpeg. It is downloaded once (about 100 MB). '
        'Without it, the video is saved as it comes, with picture and sound as separate files if they are delivered that way.',
    'Um dieses Video als eine MP4-Datei zu speichern, braucht Plezy ffmpeg. Es wird einmalig geladen (etwa 100 MB). '
        'Ohne ffmpeg wird das Video so gespeichert, wie es kommt, mit Bild und Ton als getrennte Dateien, wenn sie getrennt geliefert werden.',
  );
  static String get videoFfmpegDownload => _t('Download ffmpeg', 'ffmpeg laden');
  static String get videoSaveWithout => _t('Save without', 'Ohne speichern');
  static String get videoUnreachable =>
      _t("The video couldn't be loaded from the site.", 'Das Video konnte nicht von der Seite geladen werden.');
  static String get playVideo => _t('Play', 'Abspielen');
  static String get back10 => _t('Back 10 seconds', '10 Sekunden zurück');
  static String get forward10 => _t('Forward 10 seconds', '10 Sekunden vor');
  static String filmSeries(String name, int have, int total) => _t(
    'Part of the film series "$name" · $have of $total parts in your library',
    'Teil der Filmreihe „$name“ · $have von $total Teilen in deiner Mediathek',
  );
  static String get notInLibrary => _t('Not in your library', 'Nicht in deiner Mediathek');
  static String get yourViewing => _t('Your viewing', 'Dein Schauen');
  // Fork: groups in the item menu (rarer entries of a kind together).
  static String get menuPlayOptions => _t('Play options', 'Wiedergabeoptionen');
  static String get menuInfoAndLinks => _t('Info & links', 'Infos & Links');
  static String get menuManage => _t('Manage', 'Verwalten');

  // Fork: the Plezy watchlist (a list of its own, apart from Plex, Trakt etc.).
  static String get plezyWatchlist => _t('Plezy Watchlist', 'Plezy-Merkliste');
  static String get watchlistAdded => _t('Added to the Plezy Watchlist', 'Zur Plezy-Merkliste hinzugefügt');
  static String get watchlistRemoved => _t('Removed from the Plezy Watchlist', 'Von der Plezy-Merkliste entfernt');
  static String get watchlistFailed =>
      _t('The Plezy Watchlist could not be updated', 'Die Plezy-Merkliste konnte nicht aktualisiert werden');
  static String get watchlistRemoveWatched => _t('Remove when watched', 'Gesehenes entfernen');
  static String get watchlistRemoveWatchedHint => _t(
    'Titles leave the list once you finish them; shows after the last episode',
    'Titel verlassen die Liste, sobald du sie gesehen hast; Serien nach der letzten Folge',
  );
  static String get watchlistEmpty => _t(
    'Nothing here yet. Add movies and shows from their page or card menu. The list is the same on all your devices.',
    'Noch nichts hier. Füge Filme und Serien auf ihrer Seite oder im Kartenmenü hinzu. Die Liste ist auf all deinen Geräten gleich.',
  );
  static String get kidsLibrary => _t('Kids', 'Kinder');
  static String get detailInfo => _t('Info', 'Info');
  static String personNotFound(String name) =>
      _t('No titles with $name found on this server.', 'Keine Titel mit $name auf diesem Server gefunden.');
  static String get kidsHide => _t('Hide from Kids', 'Aus Kinder ausblenden');
  static String get kidsAll => _t('All', 'Alle');
  static String get kidsMovies => _t('Movies', 'Filme');
  static String get kidsShows => _t('Shows', 'Serien');
  static String get kidsUnwatched => _t('Unwatched', 'Ungesehen');
  static String get kidsWatched => _t('Watched', 'Gesehen');
  static String get kidsAllGenres => _t('All genres', 'Alle Genres');
  static String get kidsEmpty => _t('No titles match.', 'Keine passenden Titel.');
  static String get sortDescending => _t('Descending', 'Absteigend');
  static String get sortAscending => _t('Ascending', 'Aufsteigend');
  static String get kidsMaxAge => _t('Kids library: age limit', 'Kinder-Bibliothek: Altersgrenze');
  static String kidsAge(int age) => _t('Rated up to $age', 'Freigegeben bis $age Jahre');
  static String get kidsMaxAgeHint => _t(
    'Kids, family and animation movies and shows from all servers rated up to this age; without a rating only kids and family titles. Horror, thriller, crime and war titles are always left out, as are hidden libraries.',
    'Kinder-, Familien- und Animationsfilme und -serien aller Server mit Freigabe bis zu diesem Alter; ohne Freigabe nur Kinder- und Familientitel. Horror, Thriller, Krimis und Kriegsfilme bleiben immer außen vor, ebenso ausgeblendete Bibliotheken.',
  );
  static String get upcomingRefresh => _t('Check again', 'Erneut prüfen');
  static String get upcomingEpisodes => _t('Upcoming episodes', 'Kommende Folgen');
  static String get upcomingEpisodesDescription =>
      _t('Next air dates of the shows in your libraries', 'Nächste Sendetermine der Serien in deinen Mediatheken');
  static String get upcomingNone => _t('No upcoming episodes announced.', 'Keine kommenden Folgen angekündigt.');
  static String get subtitleManagementNotAllowed => _t(
    'This server lets only users with subtitle management search for subtitles. '
        'An administrator can turn on "Allow subtitle management" for your user in the dashboard (Users).',
    'Dieser Server erlaubt die Untertitelsuche nur Benutzern mit Untertitelverwaltung. '
        'Ein Administrator kann „Untertitelverwaltung erlauben“ für deinen Benutzer im Dashboard (Benutzer) einschalten.',
  );
  static String get subtitleAddedOnServer => _t(
    'Subtitle added on the server. It shows up the next time the video starts.',
    'Untertitel auf dem Server hinzugefügt. Er steht beim nächsten Start des Videos bereit.',
  );
  static String get videoNotPlayable => _t(
    'This video can\'t be played in the app player. Start it on the page first, then try again.',
    'Dieses Video kann der App-Player nicht abspielen. Starte es zuerst auf der Seite und versuche es dann erneut.',
  );
  static String get tomorrow => _t('Tomorrow', 'Morgen');
  // Fork: Upcoming episodes, aired ones and reminders.
  static String get yesterday => _t('Yesterday', 'Gestern');
  static String get aired => _t('Aired', 'Gelaufen');
  static String get upcomingRemind => _t('Remind me when new episodes air', 'Erinnern, wenn neue Folgen laufen');
  static String get upcomingRemindOff => _t('Stop reminders', 'Nicht mehr erinnern');
  static String upcomingReminding(String show) => _t('You will be reminded of $show', 'Erinnerung für $show ist an');
  static String upcomingNowAiring(String show) => _t('New episode of $show', 'Neue Folge von $show');
  static String get upcomingOpen => _t('Open', 'Öffnen');
  static String upcomingKeepAired(int days) => days == 0
      ? _t('Aired: hide', 'Gelaufene: ausblenden')
      : _t(
          'Aired: keep $days ${days == 1 ? 'day' : 'days'}',
          'Gelaufene: $days ${days == 1 ? 'Tag' : 'Tage'} behalten',
        );
  static List<int> get upcomingKeepChoices => const [0, 1, 3, 7, 14];
  static String rowCardStyle(String style) => _t('Row design: switch to $style', 'Reihendesign: wechseln zu $style');
  static String get rowStyleStandard => _t('Standard', 'Standard');
  static String get rowStylePoster => _t('Posters', 'Poster');
  static String get rowStyleWide => _t('Wide (backdrop)', 'Breit (Hintergrundbild)');
  static String get rowStyleSmall => _t('Small posters', 'Kleine Poster');
  static String get upcomingTab => _t('Upcoming', 'Demnächst');
  static String upcomingChecking(int done, int total) =>
      _t('Checking air dates: $done of $total shows', 'Prüfe Sendetermine: $done von $total Serien');
  static String get upcomingOnHome => _t('Show on Home', 'Auf der Startseite zeigen');
  static String get upcomingMovies => _t('Upcoming Movies', 'Kommende Filme');
  static String get upcomingDiscs => _t('Upcoming on Disc', 'Kommende Blu-rays & DVDs');
  static String get moviesCinema => _t('Cinema', 'Kino');
  static String get moviesStreaming => _t('Streaming', 'Streaming');
  static String get moviesDisc => _t('Blu-ray & DVD', 'Blu-ray & DVD');
  static String get moviesNotableOnly => _t('Well-known only', 'Nur bekanntere');
  static String get moviesNotableOnlyHint => _t(
    'Hides releases without a poster, ratings or trailer',
    'Blendet Veröffentlichungen ohne Poster, Bewertungen oder Trailer aus',
  );
  static String get moviesFailed => _t(
    'Trakt could not be reached. Showing the last saved list, if any; refresh to try again.',
    'Trakt war nicht erreichbar. Gezeigt wird die zuletzt gespeicherte Liste, falls vorhanden; Aktualisieren versucht es erneut.',
  );
  static String get moviesRemind => _t('Remind me on the release day', 'Am Erscheinungstag erinnern');
  static String get moviesRemindOff => _t('Stop the reminder', 'Erinnerung beenden');
  static String get moviesHide => _t('Hide this movie', 'Diesen Film ausblenden');
  static String moviesHidden(int n) => _t('Hidden movies ($n)', 'Ausgeblendete Filme ($n)');
  static String moviesOutToday(String title) => _t('Out today: $title', 'Heute erschienen: $title');
  static String get moviesNone =>
      _t('Nothing found for the next three months', 'Nichts gefunden für die nächsten drei Monate');
  static String get moviesSourceNote => _t(
    'Next three months, from Trakt. Dates are mostly the US release.',
    'Nächste drei Monate, von Trakt. Die Daten sind meist die US-Veröffentlichung.',
  );
  static String get watchStats => _t('Watch statistics', 'Statistik');
  static String get watchStatsDescription =>
      _t('Hours watched, favourite genres, recent months', 'Gesehene Stunden, Lieblingsgenres, letzte Monate');
  static String get statsHours => _t('hours watched', 'Stunden gesehen');
  static String get statsMovies => _t('films', 'Filme');
  static String get statsEpisodes => _t('episodes', 'Folgen');
  static String get statsShows => _t('shows', 'Serien');
  static String get statsGenres => _t('Favourite genres', 'Lieblingsgenres');
  static String get statsMonths => _t('Last twelve months', 'Letzte zwölf Monate');
  static String get statsRefresh => _t('Read again from the servers', 'Neu von den Servern lesen');
  static String statsReading(String library) => _t('Reading $library…', 'Lese $library…');
  static String statsUpdated(String ago) => _t('Updated $ago ago', 'Aktualisiert vor $ago');
  static String get justNow => _t('a moment', 'einem Moment');
  static String get statsAllTime => _t('All time', 'Gesamt');
  static String get statsThisYear => _t('This year', 'Dieses Jahr');
  static String get statsLast12 => _t('Last 12 months', 'Letzte 12 Monate');
  static String get statsAllServers => _t('All servers', 'Alle Server');
  static String get statsAllLibraries => _t('All libraries', 'Alle Mediatheken');
  static String get statsLongestStreak => _t('days in a row (longest)', 'Tage am Stück (längste)');
  static String get statsCurrentStreak => _t('days in a row (now)', 'Tage am Stück (aktuell)');
  static String get statsActiveDays => _t('days with something watched', 'Tage mit Geschautem');
  static String get statsPeriodHint => _t(
    'Servers only keep the last viewing of each title, so a period counts titles last watched in it.',
    'Server speichern nur die letzte Wiedergabe eines Titels, daher zählt ein Zeitraum die darin zuletzt gesehenen Titel.',
  );
  static String get statsDecades => _t('Decades', 'Jahrzehnte');
  static String get statsDirectors => _t('Directors', 'Regie');
  static String get statsActors => _t('Actors', 'Darsteller');
  static String get statsTopDirector => _t('Top director', 'Top-Regie');
  static String get statsTopActor => _t('Top actor', 'Top-Darsteller');
  static String get statsHoursByLibrary => _t('Hours by library', 'Stunden nach Mediathek');
  static String statsEpisodeCount(int n) => _t('$n ep.', '$n Fo.');
  static String get upcomingHide => _t('Hide from upcoming episodes', 'Aus kommenden Folgen ausblenden');
  static String upcomingHidden(int n) => _t('Hidden shows ($n)', 'Ausgeblendete Serien ($n)');
  // Fork: audio player
  static String get audioSleepEndOfChapter => _t('End of chapter', 'Ende des Kapitels');
  static String audioSleepAfterTracks(int n) => _t('After $n tracks', 'Nach $n Titeln');
  static String get audioSleepEndOfFolder => _t('End of folder', 'Ende des Ordners');
  static String get audioSingleTrack => _t('Only this track (pause afterwards)', 'Nur dieser Titel (danach pausieren)');
  static String get audioOnlineLyrics => _t('Lyrics from LRCLIB', 'Songtexte von LRCLIB');
  static String get audioOnlineLyricsHint => _t(
    'When the server has no lyrics for a track, look them up on lrclib.net (sends artist, title, album and length)',
    'Wenn der Server keinen Songtext hat, auf lrclib.net nachsehen (sendet Interpret, Titel, Album und Länge)',
  );
  static String get audioContinueListening => _t('Continue listening', 'Weiterhören');
  static String get audioRecentlyFinished => _t('Recently finished', 'Zuletzt beendet');
  static String get audioNewEpisodes => _t('New episodes', 'Neue Folgen');
  static String get audioNextInSeries => _t('Next in your series', 'Als Nächstes in deinen Reihen');
  static String audioMoreFrom(String author) => _t('More from $author', 'Mehr von $author');
  static String get audioShortListens => _t('Short listens (under 3 h)', 'Kurz gehört (unter 3 Std.)');
  static String get audioNotStarted => _t('Not started yet', 'Noch nicht begonnen');
  static String get audioNotHeardYet => _t('Not heard yet', 'Noch nicht gehört');
  static String audioAdSkipped(String chapter) => _t('Skipped: $chapter', 'Übersprungen: $chapter');
  static String get audioTrim => _t('Skip intro and outro', 'Intro und Outro überspringen');
  static String get audioTrimHint => _t(
    'For every episode of this podcast, e.g. a fixed ad or jingle at the start.',
    'Für jede Folge dieses Podcasts, z. B. feste Werbung oder ein Jingle am Anfang.',
  );
  static String get audioTrimStart => _t('At the start', 'Am Anfang');
  static String get audioTrimEnd => _t('At the end', 'Am Ende');
  static String get audioSkipAdChapters => _t('Skip ad chapters', 'Werbekapitel überspringen');
  static String get audioSkipAdChaptersHint => _t(
    'Podcast chapters whose title contains one of the words below are skipped.',
    'Podcast-Kapitel, deren Titel eines der Wörter unten enthält, werden übersprungen.',
  );
  static String get audioAdKeywords => _t('Ad words', 'Werbewörter');
  static String get audioReverseOrder => _t('Reverse order', 'Umgekehrte Reihenfolge');
  static String get audioSortBy => _t('Sort by', 'Sortieren nach');
  static String audioTrackSort(AudioTrackSort s) => switch (s) {
    AudioTrackSort.trackOrder => _t('Track order', 'Reihenfolge'),
    AudioTrackSort.title => _t('Title', 'Titel'),
    AudioTrackSort.newest => _t('Newest first', 'Neueste zuerst'),
    AudioTrackSort.oldest => _t('Oldest first', 'Älteste zuerst'),
    AudioTrackSort.longest => _t('Longest first', 'Längste zuerst'),
    AudioTrackSort.shortest => _t('Shortest first', 'Kürzeste zuerst'),
  };
  static String audioFolderSort(AudioFolderSort s) => switch (s) {
    AudioFolderSort.standard => _t('Standard', 'Standard'),
    AudioFolderSort.title => _t('Title', 'Titel'),
    AudioFolderSort.newest => _t('Newest first', 'Neueste zuerst'),
    AudioFolderSort.oldest => _t('Oldest first', 'Älteste zuerst'),
    AudioFolderSort.recentlyAdded => _t('Recently added', 'Zuletzt hinzugefügt'),
  };
  static String get audioSpeed => _t('Speed', 'Geschwindigkeit');
  static String get audioChapters => _t('Chapters', 'Kapitel');
  static String get audioBookmarks => _t('Bookmarks', 'Lesezeichen');
  static String get audioAddBookmark => _t('Add bookmark', 'Lesezeichen setzen');
  static String get audioBookmarkNote => _t('Note (optional)', 'Notiz (optional)');
  static String get audioDeleteBookmarks => _t('Delete bookmarks…', 'Lesezeichen löschen…');
  static String get audioEqualizer => _t('Equalizer', 'Equalizer');
  static String audioEqPreset(AudioEqPreset p) => switch (p) {
    AudioEqPreset.flat => _t('Flat', 'Neutral'),
    AudioEqPreset.bass => _t('Bass', 'Bass'),
    AudioEqPreset.treble => _t('Treble', 'Höhen'),
    AudioEqPreset.loudness => _t('Loudness', 'Loudness'),
    AudioEqPreset.speech => _t('Speech', 'Sprache'),
    AudioEqPreset.vocal => _t('Vocals', 'Gesang'),
  };

  /// The word for "music" in the server's row titles of a spoken library.
  static String audioRowTerm(AudioMode m) => switch (m) {
    AudioMode.music => _t('Music', 'Musik'),
    AudioMode.audiobook => _t('Audiobooks', 'Hörbücher'),
    AudioMode.audioDrama => _t('Audio Dramas', 'Hörspiele'),
    AudioMode.podcast => _t('Podcasts', 'Podcasts'),
  };
  static String audioSkipBack(int s) => _t('Back $s s', '$s s zurück');
  static String audioSkipForward(int s) => _t('Forward $s s', '$s s vor');
  static String audioMode(AudioMode m) => switch (m) {
    AudioMode.music => _t('Music', 'Musik'),
    AudioMode.audiobook => _t('Audiobooks', 'Hörbücher'),
    AudioMode.audioDrama => _t('Audio dramas', 'Hörspiele'),
    AudioMode.podcast => _t('Podcasts', 'Podcasts'),
  };
  static String get audioLibraryType => _t('Library type', 'Art der Bibliothek');
  static String get audioLibraryTypeHint => _t(
    'Audiobooks, audio dramas and podcasts get skip buttons, speed and chapters; books continue where they stopped.',
    'Hörbücher, Hörspiele und Podcasts bekommen Sprungtasten, Geschwindigkeit und Kapitel; Bücher machen dort weiter, wo sie aufgehört haben.',
  );
  static String get audioSettings => _t('Audio player', 'Audio-Player');
  static String get audioSettingsDescription => _t(
    'Levelling, fading, equalizer, skip buttons, scrobbling',
    'Lautstärkeausgleich, Überblenden, Equalizer, Sprungtasten, Scrobbling',
  );
  static String get audioLevelling => _t('Volume levelling', 'Lautstärkeausgleich');
  static String audioLevellingOption(AudioLevelling l) => switch (l) {
    AudioLevelling.off => _t('Off', 'Aus'),
    AudioLevelling.track => _t('ReplayGain (track)', 'ReplayGain (Titel)'),
    AudioLevelling.album => _t('ReplayGain (album)', 'ReplayGain (Album)'),
    AudioLevelling.automatic => _t('Automatic (measured loudness)', 'Automatisch (gemessene Lautheit)'),
  };
  static String get audioLevellingHint => _t(
    'ReplayGain uses the tags of the files; automatic levels any file but needs a little more CPU.',
    'ReplayGain nutzt die Tags der Dateien; automatisch gleicht jede Datei an, braucht aber etwas mehr Rechenleistung.',
  );
  static String get audioFade => _t('Fade between albums', 'Überblenden zwischen Alben');
  static String get audioFadeHint => _t(
    'Fades out the last seconds before a track of another album and fades the next one in. Tracks of the same album stay gapless.',
    'Blendet die letzten Sekunden vor einem Titel eines anderen Albums aus und den nächsten ein. Titel desselben Albums bleiben lückenlos.',
  );
  static String audioSeconds(int n) => n == 0 ? _t('Off', 'Aus') : '$n s';
  static String get audioNightMode => _t('Night mode', 'Nachtmodus');
  static String get audioNightModeHint => _t(
    'Evens out loud and quiet parts for listening at low volume',
    'Gleicht laute und leise Stellen für leises Hören an',
  );
  static String get audioEqMusic => _t('Equalizer for music', 'Equalizer für Musik');
  static String get audioEqSpoken =>
      _t('Equalizer for audiobooks, audio dramas and podcasts', 'Equalizer für Hörbücher, Hörspiele und Podcasts');
  static String get audioSkipBackSetting => _t('Skip back', 'Zurückspringen');
  static String get audioSkipForwardSetting => _t('Skip forward', 'Vorspringen');
  static String get audioScrobbling => _t('Scrobbling', 'Scrobbling');
  static String get listenBrainz => 'ListenBrainz';
  static String get listenBrainzHint => _t(
    'Paste your user token from listenbrainz.org/settings.',
    'Füge deinen User-Token von listenbrainz.org/settings ein.',
  );
  static String get lastFm => 'Last.fm';
  static String get lastFmHint => _t(
    'Needs your own API account from last.fm/api/account/create (API key and shared secret).',
    'Braucht ein eigenes API-Konto von last.fm/api/account/create (API key und Shared secret).',
  );
  static String get scrobbleToken => _t('User token', 'User-Token');
  static String get scrobbleApiKey => 'API key';
  static String apiKeyFor(String provider) => _t('$provider API key', 'API-Schlüssel für $provider');
  static String get scrobbleSecret => 'Shared secret';
  static String get scrobbleUser => _t('User name', 'Benutzername');
  static String get scrobblePassword => _t('Password', 'Passwort');
  static String get scrobbleSignIn => _t('Sign in', 'Anmelden');
  static String get scrobbleSignOut => _t('Sign out', 'Abmelden');
  static String scrobbleSignedIn(String user) => _t('Signed in as $user', 'Angemeldet als $user');
  static String get scrobbleNotSet => _t('Not set up', 'Nicht eingerichtet');
  static String get scrobbleInvalid => _t('This token was not accepted.', 'Dieser Token wurde nicht akzeptiert.');
  static String audioTimeLeft(String left) => _t('$left left', 'noch $left');
  static String get audioRestartBook => _t('Start from the beginning', 'Von vorn beginnen');
  static String get audioMarkPlayed => _t('Mark as played', 'Als gehört markieren');
  static String get audioMarkOlderPlayed =>
      _t('Mark this and older episodes as played', 'Diese und ältere Folgen als gehört markieren');
  static String get audioMarkUnplayed => _t('Mark as not played', 'Als nicht gehört markieren');
  static String get audioSonicallySimilar => _t('Sonically similar', 'Klanglich ähnlich');
  static String get audioNoSonic => _t(
    'The server found no similar tracks. This needs Plex Pass and sonic analysis of the library (library settings on the server).',
    'Der Server hat keine ähnlichen Titel gefunden. Dafür braucht es Plex Pass und die Klanganalyse der Bibliothek (Bibliothekseinstellungen auf dem Server).',
  );
  static String get audioStations => _t('Radio stations', 'Radiosender');
  static String get audioNoStations =>
      _t('This server offers no radio stations.', 'Dieser Server bietet keine Radiosender an.');
  static String get statsMusic => _t('Music', 'Musik');
  static String get statsVideo => _t('Films & shows', 'Filme & Serien');
  static String get statsTracks => _t('tracks', 'Titel');
  static String get statsListened => _t('hours listened', 'Stunden gehört');
  static String get statsTopArtists => _t('Top artists', 'Top-Interpreten');
  static String get statsTopAlbums => _t('Top albums', 'Top-Alben');
  static String get statsTopTracks => _t('Top tracks', 'Top-Titel');
  static String get statsMusicEmpty => _t(
    'Music you listen to from now on is counted here (a track counts after half of it, at most four minutes).',
    'Musik, die du ab jetzt hörst, wird hier gezählt (ein Titel zählt nach der Hälfte, höchstens vier Minuten).',
  );
  static String get statsShowCount => _t('Entries per list', 'Einträge pro Liste');
  static String get statsExclude => _t('Exclude from statistics', 'Aus der Statistik nehmen');
  static String get statsCountOnce => _t('Count as watched once', 'Nur einmal zählen');
  static String get statsCountAll => _t('Count every viewing', 'Jede Wiedergabe zählen');
  static String get statsExcludedTitles => _t('Excluded titles', 'Ausgenommene Titel');
  static String get statsExcludedNone => _t('No titles are excluded.', 'Keine Titel ausgenommen.');
  static String get statsCountedOnce => _t('counted once', 'einmal gezählt');
  static String get statsRestore => _t('Restore', 'Wiederherstellen');
  static String get statsRestoreAll => _t('Restore all', 'Alle wiederherstellen');
  static String get statsPeopleHint =>
      _t('From films, as far as the server lists them', 'Aus Filmen, soweit der Server sie nennt');
  static String get statsTopShows => _t('Most watched shows', 'Meistgesehene Serien');
  static String get statsRewatched => _t('Watched more than once', 'Mehrfach gesehen');
  static String get statsShowProgress => _t('Shows', 'Serien');
  static String get statsShowProgressHint =>
      _t('Put aside: nothing watched for half a year', 'Pausiert: seit einem halben Jahr nichts gesehen');
  static String get statsFinished => _t('Finished', 'Abgeschlossen');
  static String get statsInProgress => _t('In progress', 'Am Laufen');
  static String get statsAbandoned => _t('Put aside', 'Pausiert');
  static String get statsWeekdays => _t('Weekdays', 'Wochentage');
  static String get statsDatesHint =>
      _t('By the last viewing of each title', 'Nach der letzten Wiedergabe jedes Titels');
  static String get statsHoursOfDay => _t('Time of day', 'Tageszeit');
  static String statsYearInReview(int year) => _t('Your $year', 'Dein $year');
  static String get statsTopGenre => _t('Top genre', 'Top-Genre');
  static String get statsTopShow => _t('Top show', 'Top-Serie');
  static String get statsBusiestMonth => _t('Busiest month', 'Stärkster Monat');
  static List<String> get weekdaysShort =>
      _de ? const ['Mo', 'Di', 'Mi', 'Do', 'Fr', 'Sa', 'So'] : const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static String monthName(int month) => (_de
      ? const [
          'Januar',
          'Februar',
          'März',
          'April',
          'Mai',
          'Juni',
          'Juli',
          'August',
          'September',
          'Oktober',
          'November',
          'Dezember',
        ]
      : const [
          'January',
          'February',
          'March',
          'April',
          'May',
          'June',
          'July',
          'August',
          'September',
          'October',
          'November',
          'December',
        ])[(month - 1).clamp(0, 11)];
  static String get traktImport => _t('Import watch history from Trakt', 'Verlauf von Trakt importieren');
  static String get traktImportDescription =>
      _t('Mark everything watched on Trakt as watched', 'Alles auf Trakt Gesehene als gesehen markieren');
  static String get traktImportHelp => _t(
    'Every film and episode you have watched on Trakt is marked as watched on your servers. Titles are matched by their IMDb, TMDB and TVDB ids. Nothing is marked as unwatched.',
    'Jeder Film und jede Folge, die du auf Trakt gesehen hast, wird auf deinen Servern als gesehen markiert. Zugeordnet wird über IMDb-, TMDB- und TVDB-IDs. Nichts wird als ungesehen markiert.',
  );
  static String get traktNotConnected =>
      _t('Connect Trakt first under Settings > Services.', 'Zuerst Trakt unter Einstellungen > Dienste verbinden.');
  static String get traktImportStart => _t('Start import', 'Import starten');
  static String get traktReading => _t('Reading your Trakt history…', 'Trakt-Verlauf wird gelesen…');
  static String traktProgress(int n, int total) => _t('Title $n of $total', 'Titel $n von $total');
  static String get traktFailed =>
      _t('The import stopped with an error.', 'Der Import wurde mit einem Fehler beendet.');
  static String traktImportDone(int movies, int episodes, int missing) => _t(
    'Done: $movies films and $episodes episodes marked as watched. $missing titles are not in your libraries.',
    'Fertig: $movies Filme und $episodes Folgen als gesehen markiert. $missing Titel sind nicht in deinen Mediatheken.',
  );
  static String get nightMode => _t('Night mode', 'Nachtmodus');
  static String get nightModeDescription => _t(
    'Quieter loud scenes and clearer dialogue at low volume',
    'Leisere laute Szenen und verständlichere Dialoge bei geringer Lautstärke',
  );
  static String get dialogueBoost => _t('Dialogue boost', 'Dialogverstärkung');
  static String get dialogueBoostDescription => _t(
    'Makes voices louder than music and effects. Works best with 5.1 and 7.1 sound.',
    'Macht Stimmen lauter als Musik und Effekte. Wirkt am besten bei 5.1- und 7.1-Ton.',
  );
  static String dialogueBoostLevel(DialogueBoost level) => switch (level) {
    DialogueBoost.off => _t('Off', 'Aus'),
    DialogueBoost.low => _t('Low', 'Niedrig'),
    DialogueBoost.medium => _t('Medium', 'Mittel'),
    DialogueBoost.high => _t('High', 'Hoch'),
  };
  static String get passthroughOffMeanwhile =>
      _t('Audio passthrough is off while this is on.', 'Audio-Passthrough ist dabei ausgeschaltet.');
  static String passthroughOffDueTo(String setting) =>
      _t('Off while “$setting” is on', 'Aus, solange „$setting“ eingeschaltet ist');
  static String get importBookmarks => _t('Import bookmarks', 'Lesezeichen importieren');
  static String get importBookmarksDescription => _t(
    'From an HTML export of Chrome, Firefox, Edge, Brave or Safari',
    'Aus einem HTML-Export von Chrome, Firefox, Edge, Brave oder Safari',
  );
  static String get importAction => _t('Import', 'Importieren');
  static String bookmarksImported(int n) => _t('$n bookmark${n == 1 ? '' : 's'} imported', '$n Lesezeichen importiert');
  static String get bookmarksImportFailed => _t('That file could not be read', 'Die Datei konnte nicht gelesen werden');
  static String get saveLogs => _t('Save logs to a file', 'Logs in Datei speichern');
  static String get logsSaved => _t('Logs saved', 'Logs gespeichert');
  static String get logsSaveFailed => _t('Could not save the logs', 'Logs konnten nicht gespeichert werden');
  static String get previousLogSave => _t('Save the previous session\'s log', 'Log der vorherigen Sitzung speichern');
  static String get previousLogNone =>
      _t('There is no log from a previous session', 'Es gibt kein Log einer vorherigen Sitzung');
  static String get previousCrashed => _t(
    'Plezy closed unexpectedly last time. Its log was kept.',
    'Plezy wurde zuletzt unerwartet beendet. Das Log wurde behalten.',
  );
  static String get previousLogShow => _t('Logs', 'Logs');
  static String get actionMessageTime =>
      _t('Messages with a button disappear after', 'Meldungen mit Schaltfläche verschwinden nach');
  static String actionMessageSeconds(int s) =>
      s <= 0 ? _t('Never (until closed)', 'Nie (bis geschlossen)') : _t('$s seconds', '$s Sekunden');
  static String get allServers => _t('All servers', 'Alle Server');
  static String get libraryRows => _t('Rows', 'Zeilen');
  static String libraryRowsHidden(int n) => _t('Rows ($n hidden)', 'Zeilen ($n ausgeblendet)');
  static String get libraryRowsHint => _t(
    'Switches apply to every library of this type. Rows like "More by …" or "Most played in …" count as one kind each.',
    'Die Schalter gelten für alle Bibliotheken dieser Art. Zeilen wie „Mehr von …" oder „Meistgespielt im …" zählen jeweils als eine Art.',
  );
  static String get libraryRowsEdit => _t('Rows of this library type…', 'Zeilen dieser Bibliotheksart…');
  static String get libraryRowHide => _t('Hide rows like this', 'Zeilen wie diese ausblenden');
  static String get kidsNew => _t('New in Kids', 'Neu für Kinder');
  static String get copyTitle => _t('Copy title', 'Titel kopieren');
  static String get copyImdbLink => _t('Copy IMDb link', 'IMDb-Link kopieren');
  static String get copyTmdbLink => _t('Copy TMDB link', 'TMDB-Link kopieren');
  static String get copied => _t('Copied', 'Kopiert');
  static String get logsSavedTvHint =>
      _t('Copy the file to a computer with this command:', 'Die Datei mit diesem Befehl auf einen Computer kopieren:');
  static String get gamepadInput => _t('Game controller input', 'Controller-Eingaben');
  static String get cecOkHold => _t('Remote repeats OK when held', 'Fernbedienung wiederholt OK beim Halten');
  static String get cecOkHoldDescription => _t(
    'For TVs that pass their remote to this device over HDMI (e.g. LG Magic Remote): holding OK or Back counts as one held button instead of many presses. A short press reacts a moment later.',
    'Für Fernseher, die ihre Fernbedienung per HDMI an dieses Gerät weitergeben (z. B. LG Magic Remote): Halten von OK oder Zurück zählt als ein gehaltener Knopf statt vieler Drücke. Ein kurzer Druck reagiert einen Moment später.',
  );
  static String get gamepadInputDescription =>
      _t('Navigate with a connected game controller', 'Mit einem angeschlossenen Controller navigieren');
  static String get showHiddenLibrariesEntry =>
      _t('"Hidden libraries" in the sidebar', '„Ausgeblendete Bibliotheken" in der Seitenleiste');
  static String get showHiddenLibrariesEntryHint => _t(
    'Off: hidden libraries stay reachable in Manage libraries only.',
    'Aus: ausgeblendete Bibliotheken sind nur noch über Bibliotheken verwalten erreichbar.',
  );
  static String get pinTopBar => _t('Keep top bar visible', 'Obere Leiste sichtbar lassen');
  static String get pinTopBarHint => _t(
    'In libraries and YouTube the top bar stays while scrolling. Libraries can override this in Manage libraries.',
    'In Bibliotheken und YouTube bleibt die obere Leiste beim Scrollen stehen. Bibliotheken können das unter Bibliotheken verwalten abweichend einstellen.',
  );
  static String get topBarMenu => _t('Top bar', 'Obere Leiste');
  static String topBarDefault(bool pinned) => _t(
    'Like the app setting (${pinned ? 'always visible' : 'hides when scrolling'})',
    'Wie in den Einstellungen (${pinned ? 'immer sichtbar' : 'beim Scrollen ausblenden'})',
  );
  static String get topBarPinned => _t('Always visible', 'Immer sichtbar');
  static String get topBarFloating => _t('Hide when scrolling', 'Beim Scrollen ausblenden');
  static String get showFilmSeries => _t('Film series', 'Filmreihen');
  static String get showFilmSeriesDescription => _t(
    "On a movie's page, every part of its series, with the ones missing from the library marked",
    'Auf der Seite eines Films alle Teile seiner Reihe, fehlende markiert',
  );
  static String get germanVoiceActors => _t('German voice actors', 'Deutsche Synchronsprecher');
  static String get germanVoiceActorsDescription => _t(
    'With German audio selected, show the German voice under each cast member (Deutsche Synchronkartei)',
    'Bei deutscher Tonspur die deutsche Stimme unter jedem Darsteller zeigen (Deutsche Synchronkartei)',
  );

  // Home rows
  static String get hideWatched => _t('Hide watched', 'Gesehenes ausblenden');

  // Free on Plex (Plex's ad-supported Movies & Shows)
  static String get freeOnPlex => _t('Free on plex.tv', 'Kostenlos auf plex.tv');
  static String get freeOnPlexOpenInBrowser => _t('Open in browser', 'Im Browser öffnen');
  static String get freeOnPlexPageFailed => _t(
    'The page could not be shown here. Open it in your browser instead.',
    'Die Seite konnte hier nicht angezeigt werden. Öffne sie stattdessen im Browser.',
  );
  static String get freeOnPlexAll => _t('All titles', 'Alle Titel');
  static String get freeOnPlexEpisodes => _t('Episodes (free on Plex)', 'Folgen (kostenlos auf Plex)');
  static String get freeOnPlexChooseSeason => _t('Choose a season', 'Staffel wählen');
  static String get freeOnPlexChooseEpisode => _t('Choose an episode', 'Folge wählen');
  static String get freeOnPlexPlexChoice => _t('Where Plex continues', 'Wo Plex weitermacht');
  static String get freeOnPlexContinue => _t('Continue watching', 'Weiterschauen');
  static String get freeOnPlexWatchlist => _t('Free on your watchlist', 'Kostenlos auf deiner Merkliste');
  static String get freeOnPlexSearch => _t('Search Plex\'s free titles', 'Kostenlose Titel von Plex suchen');
  static String freeOnPlexResults(String query) => _t('Free results for "$query"', 'Kostenlose Treffer für „$query"');
  static String freeOnPlexSearching(String query) =>
      _t('Searching Plex\'s free titles for "$query"…', 'Suche in den kostenlosen Titeln von Plex nach „$query“…');
  static String get freeOnPlexNoResults => _t('No free titles found.', 'Keine kostenlosen Titel gefunden.');
  static String get freeOnPlexPlay => _t('Watch free on Plex', 'Kostenlos auf Plex ansehen');
  static String get freeOnPlexWatch => _t('Plex (free, with ads)', 'Plex (kostenlos, mit Werbung)');
  static String get freeOnPlexHint => Platform.isAndroid
      ? _t(
          'Plex\'s free, ad-supported movies and shows. Open a title and press "Watch free on Plex": it plays full screen in Plex Web, Back closes it.',
          'Die kostenlosen, werbefinanzierten Filme und Serien von Plex. Titel öffnen und „Kostenlos auf Plex ansehen" drücken: Er läuft im Vollbild in Plex Web, Zurück schließt ihn.',
        )
      : _t(
          'Plex\'s free, ad-supported movies and shows. Open a title and press "Watch free on Plex": it plays in Plex Web.',
          'Die kostenlosen, werbefinanzierten Filme und Serien von Plex. Titel öffnen und „Kostenlos auf Plex ansehen" drücken: Er läuft in Plex Web.',
        );
  static String get freeOnPlexNoAccount => _t(
    'Sign in with a Plex account to see Plex\'s free titles.',
    'Melde dich mit einem Plex-Konto an, um die kostenlosen Titel von Plex zu sehen.',
  );
  static String get freeOnPlexEmpty =>
      _t('Plex offers no free titles here right now.', 'Plex bietet hier gerade keine kostenlosen Titel an.');
  static String get freeOnPlexFailed =>
      _t('Plex\'s free catalog could not be loaded.', 'Der kostenlose Katalog von Plex konnte nicht geladen werden.');
  static String get showWatched => _t('Show watched', 'Gesehenes anzeigen');
  static String get hideWatchedInRow => _t('Hide watched in this row', 'Gesehenes in dieser Reihe ausblenden');
  static String get showWatchedInRow => _t('Show watched in this row', 'Gesehenes in dieser Reihe anzeigen');

  // Startup
  static String get startupLibrary => _t('Startup library', 'Mediathek beim Start');
  static String get lastUsedLibrary => _t('Last used', 'Zuletzt genutzt');

  // Hover preview
  static String get hoverPreview => _t('Poster preview on hover', 'Poster-Vorschau beim Darüberfahren');
  static String get hoverPreviewDescription => _t(
    'Shows plot, runtime and genres after resting the mouse on a poster',
    'Zeigt Handlung, Laufzeit und Genres, wenn die Maus kurz auf einem Poster ruht',
  );

  static String get hoverPreviewDelay => _t('Hover preview delay', 'Verzögerung der Vorschau');
  static String delayLabel(int ms) {
    final seconds = (ms / 1000).toStringAsFixed(ms % 1000 == 0 ? 0 : (ms % 100 == 0 ? 1 : 2));
    return _de ? '${seconds.replaceAll('.', ',')} s' : '$seconds s';
  }

  // Details page
  static String get playFromStart => _t('Play from start', 'Von vorne abspielen');
  static String get noTrailer => _t('No trailer found', 'Kein Trailer gefunden');
  static String allScores(int median) => _t('All scores · median $median', 'Alle Wertungen · Median $median');
  static String get similarInLibrary => _t('Similar in your library', 'Ähnliches in deiner Mediathek');

  // Per-title memory
  static String get rememberTracks => _t('Remember tracks per title', 'Spuren pro Titel merken');
  static String get rememberTracksDescription => _t(
    'Reuses the audio and subtitle track and the zoom mode last chosen for a movie or series',
    'Nutzt die zuletzt gewählte Audio- und Untertitelspur und den Zoom eines Films oder einer Serie wieder',
  );

  // Shortcuts overlay
  static String get shortcuts => _t('Keyboard shortcuts', 'Tastenkürzel');
  static String get shortcutsHint =>
      _t('Press ? anywhere to show this list', 'Drücke überall ?, um diese Liste zu zeigen');
  static String get general => _t('General', 'Allgemein');
  static String get player => _t('Player', 'Player');
  static String get close => _t('Close', 'Schließen');
  static String get moveFocus => _t('Move between items', 'Zwischen Einträgen wechseln');
  static String get openSelect => _t('Open or select', 'Öffnen oder auswählen');
  static String get goBack => _t('Back', 'Zurück');

  // In-app browser
  static String get browser => _t('Browser', 'Browser');

  /// The browser's menu entry; still a beta on Android.
  static String get browserNav => Platform.isAndroid ? _t('Browser (Beta)', 'Browser (Beta)') : browser;

  /// Same label as the sidebar's Home entry.
  static String get home => t.common.home;
  static String get newTab => _t('New tab', 'Neuer Tab');
  static String get closeTab => _t('Close tab', 'Tab schließen');
  static String get forward => _t('Forward', 'Vorwärts');
  static String get reload => _t('Reload', 'Neu laden');
  static String get stopLoading => _t('Stop', 'Stopp');
  static String get leaveBrowser => _t('Leave browser', 'Browser verlassen');
  static String addressHint(String engine) =>
      _t('Search with $engine or enter an address', 'Mit $engine suchen oder Adresse eingeben');
  static String get secureConnection => _t('Secure connection', 'Sichere Verbindung');
  static String get insecureConnection =>
      _t('Not secure: this page is not encrypted', 'Nicht sicher: Diese Seite ist nicht verschlüsselt');
  static String get addBookmark => _t('Add bookmark', 'Lesezeichen hinzufügen');
  static String get removeBookmark => _t('Remove bookmark', 'Lesezeichen entfernen');
  static String get bookmarks => _t('Bookmarks', 'Lesezeichen');
  static String get noBookmarks => _t(
    'No bookmarks yet. Use the star in the address bar to add one.',
    'Noch keine Lesezeichen. Mit dem Stern in der Adressleiste fügst du eins hinzu.',
  );
  static String get renameBookmark => _t('Rename', 'Umbenennen');
  static String get delete => _t('Delete', 'Löschen');
  static String get cancel => _t('Cancel', 'Abbrechen');
  static String get save => _t('Save', 'Speichern');
  static String get allow => _t('Allow', 'Erlauben');
  static String get block => _t('Block', 'Blockieren');
  static String get popupBlocked => _t('Pop-up blocked', 'Pop-up blockiert');
  static String popupBlockedFrom(String site) => _t('Pop-up from $site blocked', 'Pop-up von $site blockiert');
  static String redirectBlocked(String site) => _t(
    '$site tried to leave for another site after opening a pop-up',
    '$site wollte nach einem Pop-up zu einer anderen Seite wechseln',
  );
  static String get alwaysAllow => _t('Always allow', 'Immer erlauben');
  static String get popupNeverHere => _t('Never show for this site', 'Für diese Seite nie anzeigen');
  static String get popupQuietSites => _t('Pop-ups blocked without a notice on', 'Pop-ups ohne Hinweis blockiert auf');
  static String get popupSites => _t('Pop-ups allowed on', 'Pop-ups erlaubt auf');
  static String get popupSitesEmpty => _t(
    'Pop-ups only open after a click on a link or within the same site. Sites you allow from the pop-up notice are listed here.',
    'Pop-ups öffnen sich nur nach einem Klick auf einen Link oder innerhalb derselben Seite. Seiten, die du über den Pop-up-Hinweis erlaubst, stehen hier.',
  );
  static String get openAnyway => _t('Open anyway', 'Trotzdem öffnen');
  static String get httpsFailed =>
      _t('This site could not be loaded securely.', 'Diese Seite konnte nicht sicher geladen werden.');
  static String get loadOverHttp => _t('Load without encryption', 'Unverschlüsselt laden');
  static String get schemeBlocked => _t(
    'Local files and scripts in the address bar are blocked.',
    'Lokale Dateien und Skripte in der Adressleiste sind blockiert.',
  );
  static String get tabUnresponsive => _t('This page is not responding.', 'Diese Seite reagiert nicht.');
  static String get wait => _t('Wait', 'Warten');
  static String get tabCrashed => _t('This tab stopped working.', 'Dieser Tab funktioniert nicht mehr.');
  static String permissionAsk(String host, String what) =>
      _t('$host wants to use your $what.', '$host möchte $what verwenden.');
  static String permissionKind(int kind) => switch (kind) {
    1 => permMicrophone,
    2 => permCamera,
    3 => permLocation,
    5 => permSensors,
    6 => permClipboard,
    _ => permOther,
  };
  static String permissionLabel(int kind) => switch (kind) {
    1 => _t('Microphone', 'Mikrofon'),
    2 => _t('Camera', 'Kamera'),
    3 => _t('Location', 'Standort'),
    5 => _t('Motion sensors', 'Bewegungssensoren'),
    6 => _t('Clipboard', 'Zwischenablage'),
    _ => _t('Device features', 'Gerätefunktionen'),
  };
  static String get rememberForSite => _t('Remember for this site', 'Für diese Seite merken');
  static String get permCamera => _t('camera', 'deine Kamera');
  static String get permMicrophone => _t('microphone', 'dein Mikrofon');
  static String get permLocation => _t('location', 'deinen Standort');
  static String get permClipboard => _t('clipboard', 'deine Zwischenablage');
  static String get permSensors => _t('motion sensors', 'Bewegungssensoren');
  static String get permOther => _t('device features', 'Gerätefunktionen');
  static String get downloadTitle => _t('Download file?', 'Datei herunterladen?');
  static String downloadFrom(String host) => _t('From $host', 'Von $host');
  static String get downloadRisky => _t(
    'This file type can run programs on your PC. Only download it if you trust the site.',
    'Dieser Dateityp kann Programme auf deinem PC ausführen. Lade ihn nur herunter, wenn du der Seite vertraust.',
  );
  static String get download => _t('Download', 'Herunterladen');
  static String saveTo(String folder) => _t('Saved to $folder', 'Wird gespeichert in $folder');
  static String get saveAs => _t('Save as…', 'Speichern unter…');
  static String get downloadDone => _t('Done', 'Fertig');
  static String get downloadSection => _t('Downloads', 'Downloads');
  static String get downloadFolder => _t('Download folder', 'Download-Ordner');
  static String get downloadFolderDefault => _t('Windows Downloads folder', 'Windows-Download-Ordner');
  static String get videoFolder => _t('Folder for videos from web pages', 'Ordner für Videos von Webseiten');
  static String get videoFolderDefault => _t('Same as the download folder', 'Wie der Download-Ordner');
  static String get convertVideos => _t('Convert videos to H.264 and AAC', 'Videos in H.264 und AAC umwandeln');
  static String get convertVideosHint => _t(
    'Videos from web pages in other formats are converted after the download, so they play on almost every device. '
        'This takes longer and costs a little quality. HDR videos stay as they are.',
    'Videos von Webseiten in anderen Formaten werden nach dem Download umgewandelt, damit sie auf fast jedem Gerät laufen. '
        'Das dauert länger und kostet etwas Qualität. HDR-Videos bleiben, wie sie sind.',
  );
  static String get privateTabsUnsupported => _t(
    'Private tabs need a newer Android System WebView. Update it in the Play Store.',
    'Private Tabs brauchen ein neueres Android System WebView. Aktualisiere es im Play Store.',
  );
  static String get openDownloads => _t('Open downloads', 'Downloads öffnen');
  static String get phoneRemote => _t('Phone as remote', 'Handy als Fernbedienung');
  static String get phoneRemoteHint => _t(
    'Scan the code with a phone in the same network. The page that opens moves the pointer, clicks, scrolls and types into the browser. Only the first phone that opens it is accepted.',
    'Scanne den Code mit einem Handy im selben Netzwerk. Die Seite, die sich öffnet, bewegt den Zeiger, klickt, scrollt und tippt in den Browser. Nur das erste Handy, das sie öffnet, wird angenommen.',
  );
  static String get phoneRemoteConnected => _t('Phone connected', 'Handy verbunden');
  static String get phoneRemoteNoNetwork =>
      _t('No local network found for the phone remote.', 'Kein lokales Netzwerk für die Handy-Fernbedienung gefunden.');
  static String get stopRemote => _t('Stop', 'Beenden');

  static String get change => _t('Change', 'Ändern');
  static String get reset => _t('Reset', 'Zurücksetzen');
  static String get askWhereToSave =>
      _t('Ask where to save each file', 'Bei jeder Datei fragen, wo sie gespeichert wird');

  static String get tabSleeping => _t(
    'Sleeping: paused to save resources, continues when opened',
    'Schläft: pausiert, um Ressourcen zu sparen, läuft beim Öffnen weiter',
  );
  static String get newPrivateTab => _t('New private tab', 'Neuer privater Tab');
  static String get privateTab => _t('Private tab', 'Privater Tab');
  static String get privateTabHint => _t(
    'Private tab: cookies, history and site data of private tabs are deleted when the last private tab closes. Downloads and bookmarks stay.',
    'Privater Tab: Cookies, Verlauf und Websitedaten privater Tabs werden gelöscht, sobald der letzte private Tab geschlossen wird. Downloads und Lesezeichen bleiben.',
  );
  static String get recentlyClosed => _t('Recently closed tabs…', 'Kürzlich geschlossene Tabs…');
  static String reopenAllClosed(int n) => _t('Reopen all ($n)', 'Alle wieder öffnen ($n)');
  static String get duplicateTab => _t('Duplicate tab', 'Tab duplizieren');
  static String get closeOtherTabs => _t('Close other tabs', 'Andere Tabs schließen');
  static String get muteTab => _t('Mute tab', 'Tab stummschalten');
  static String get unmuteTab => _t('Unmute tab', 'Ton wieder einschalten');
  static String get openInDefaultBrowser => _t('Open in default browser', 'Im Standardbrowser öffnen');
  static String get moreActions => _t('More', 'Mehr');
  static String get downloads => _t('Downloads', 'Downloads');
  static String get noDownloads => _t('No downloads yet.', 'Noch keine Downloads.');
  static String get showInFolder => _t('Show in folder', 'Im Ordner anzeigen');
  static String get pause => _t('Pause', 'Pausieren');
  static String get resume => _t('Resume', 'Fortsetzen');
  static String get clearList => _t('Clear list', 'Liste leeren');
  static String get downloadFailed => _t('Failed', 'Fehlgeschlagen');
  static String get downloadPaused => _t('Paused', 'Pausiert');

  // Ad blocker
  static String get adblock => _t('Ad blocker', 'Werbeblocker');
  static String adblockCount(int n) => _t(
    n == 1 ? '1 request blocked on this page' : '$n requests blocked on this page',
    n == 1 ? '1 Anfrage auf dieser Seite blockiert' : '$n Anfragen auf dieser Seite blockiert',
  );
  static String adblockOnSite(String site) => _t('Blocking on $site', 'Blockieren auf $site');
  static String get adblockOffEverywhere =>
      _t('The ad blocker is switched off.', 'Der Werbeblocker ist ausgeschaltet.');
  static String get filterLists => _t('Filter lists', 'Filterlisten');
  static String get adblockDescription => _t(
    'Blocks ads, trackers and known malware sites with the filter lists below. Uses Brave\'s open-source adblock engine and uBlock Origin\'s filter syntax.',
    'Blockiert Werbung, Tracker und bekannte Schadseiten mit den Filterlisten unten. Nutzt Braves Open-Source-Werbeblocker und die Filtersyntax von uBlock Origin.',
  );
  static String get updateLists => _t('Update now', 'Jetzt aktualisieren');
  static String get updatingLists => _t('Updating…', 'Wird aktualisiert…');
  static String listRules(int n) => _t('$n rules', '$n Regeln');
  static String get listNotLoaded => _t('Not downloaded yet', 'Noch nicht heruntergeladen');
  static String get listFailed => _t('Download failed', 'Download fehlgeschlagen');
  static String get customLists => _t('Your lists', 'Eigene Listen');
  static String get addListUrl => _t('Add a list by its address', 'Liste über ihre Adresse hinzufügen');
  static String get addList => _t('Add', 'Hinzufügen');
  static String get myFilters => _t('My filters', 'Meine Filter');
  static String get myFiltersHint => _t(
    'One filter per line, in uBlock Origin / Adblock Plus syntax, e.g. ||ads.example.com^ or example.com##.banner',
    'Ein Filter pro Zeile, in uBlock-Origin-/Adblock-Plus-Syntax, z. B. ||ads.example.com^ oder example.com##.banner',
  );
  static String get apply => _t('Apply', 'Übernehmen');
  static String get adblockOffSites => _t('Sites without blocking', 'Seiten ohne Blockieren');
  static String get adblockOffSitesEmpty => _t(
    'Sites you switch blocking off for (shield button) appear here.',
    'Seiten, auf denen du das Blockieren ausschaltest (Schild-Knopf), erscheinen hier.',
  );
  static String filterGroup(String group) => switch (group) {
    'builtin' => 'uBlock Origin',
    'ads' => _t('Ads', 'Werbung'),
    'privacy' => _t('Privacy', 'Privatsphäre'),
    'malware' => _t('Malware protection, security', 'Schutz vor Schadsoftware, Sicherheit'),
    'annoyances' => _t('Annoyances (cookie notices, pop-ups)', 'Störendes (Cookie-Hinweise, Pop-ups)'),
    'multipurpose' => _t('Multipurpose', 'Mehrzweck'),
    'regional' => _t('Regions, languages', 'Regionen, Sprachen'),
    _ => _t('Your lists', 'Eigene Listen'),
  };
  static String get pageBlockedTitle => _t('Page blocked', 'Seite blockiert');
  static String pageBlockedText(String host) => _t(
    '$host is on one of your filter lists, for example as a known malware, phishing, tracking or ad site. The ad blocker kept it from opening.',
    '$host steht auf einer deiner Filterlisten, zum Beispiel als bekannte Schad-, Phishing-, Tracking- oder Werbeseite. Der Werbeblocker hat das Öffnen verhindert.',
  );
  static String get proceedOnce => _t('Open anyway', 'Trotzdem öffnen');

  // Browser settings
  static String get browserSettings => _t('Browser settings', 'Browser-Einstellungen');
  static String get searchEngine => _t('Search engine', 'Suchmaschine');
  static String get customSearchEngine => _t('Custom', 'Eigene');
  static String get customSearchHint =>
      _t('Address with %s for the search words', 'Adresse mit %s für die Suchbegriffe');
  static String get newTabPageSetting => _t('New tab page', 'Neuer-Tab-Seite');
  static String get newTabRecent => _t('Recently visited pages', 'Zuletzt besuchte Seiten');
  static String get recentCount => _t('Pages shown', 'Angezeigte Seiten');
  static String get recentEmpty => _t('Pages you visit will show up here.', 'Besuchte Seiten erscheinen hier.');
  static String get blockThirdPartyCookies => _t('Block third-party cookies', 'Drittanbieter-Cookies blockieren');
  static String get blockThirdPartyCookiesHint => _t(
    'Stops most tracking across sites. Some sign-ins may need it off. Applies after restarting the app.',
    'Verhindert das meiste seitenübergreifende Tracking. Manche Anmeldungen brauchen es aus. Gilt nach einem Neustart der App.',
  );
  static String get extensions => _t('Extensions', 'Erweiterungen');
  static String get extensionsHint => _t(
    'Chrome extensions such as a password manager. Open shows the extension\'s own page in a tab.',
    'Chrome-Erweiterungen wie ein Passwortmanager. Öffnen zeigt die Seite der Erweiterung in einem Tab.',
  );
  static String get openLinkInNewTab => _t('Open link in new tab', 'Link in neuem Tab öffnen');
  static String get openLinkInBackground => _t('Open link in background tab', 'Link in Hintergrund-Tab öffnen');
  static String get openLinkInPrivateTab => _t('Open link in private tab', 'Link in privatem Tab öffnen');
  static String get copyLinkAddress => _t('Copy link address', 'Link-Adresse kopieren');
  static String get copyCleanLink => _t('Copy clean link', 'Bereinigten Link kopieren');
  static String get pasteAndGo => _t('Paste and go', 'Einfügen und öffnen');
  static String get copyLinkText => _t('Copy link text', 'Linktext kopieren');
  static String get bookmarkLink => _t('Bookmark link', 'Link als Lesezeichen');
  static String get saveLinkAs => _t('Save link as…', 'Link speichern unter…');
  static String get openImageInNewTab => _t('Open image in new tab', 'Bild in neuem Tab öffnen');
  static String get saveImageAs => _t('Save image as…', 'Bild speichern unter…');
  static String get copyImage => _t('Copy image', 'Bild kopieren');
  static String get copyImageAddress => _t('Copy image address', 'Bildadresse kopieren');
  static String get openVideoInNewTab => _t('Open video in new tab', 'Video in neuem Tab öffnen');
  static String get saveVideoAs => _t('Save video as…', 'Video speichern unter…');
  static String get copyVideoAddress => _t('Copy video address', 'Videoadresse kopieren');
  static String searchForText(String engine, String text) =>
      _t('Search $engine for "$text"', 'Mit $engine nach „$text“ suchen');
  static String get openAsAddress => _t('Go to address', 'Adresse öffnen');
  static String get copyText => _t('Copy', 'Kopieren');
  static String get cutText => _t('Cut', 'Ausschneiden');
  static String get pasteText => _t('Paste', 'Einfügen');
  static String get pastePlain => _t('Paste as plain text', 'Als reinen Text einfügen');
  static String get undoText => _t('Undo', 'Rückgängig');
  static String get redoText => _t('Redo', 'Wiederholen');
  static String get selectAllText => _t('Select all', 'Alles auswählen');
  static String get emojiText => _t('Emoji', 'Emoji');
  static String get bookmarkPage => _t('Bookmark this page', 'Lesezeichen für diese Seite');
  static String get savePageAs => _t('Save page as…', 'Seite speichern unter…');
  static String get printPage => _t('Print…', 'Drucken…');
  static String get closeTabsToRight => _t('Close tabs to the right', 'Tabs rechts schließen');
  static String get copyPageAddress => _t('Copy page address', 'Seitenadresse kopieren');
  static String get extensionSettings => _t('Extension settings', 'Einstellungen der Erweiterung');
  static String get noExtensions => _t(
    'No extensions yet. Add them in the browser settings.',
    'Noch keine Erweiterungen. Hinzufügen in den Browser-Einstellungen.',
  );
  static String get on => _t('On', 'An');
  static String get off => _t('Off', 'Aus');
  static String get addProtonPass => _t('Add Proton Pass', 'Proton Pass hinzufügen');
  static String get addProtonVpn => _t('Add Proton VPN', 'Proton VPN hinzufügen');
  static String get protonVpnHint => _t(
    'Covers websites only: video downloads, the YouTube tab and your media servers don\'t use it.',
    'Gilt nur für Webseiten: Video-Downloads, der YouTube-Tab und deine Medienserver nutzen es nicht.',
  );
  static String extensionVersion(String version) => _t('Version $version', 'Version $version');
  static String get extensionInPrivate => _t('Also in private tabs', 'Auch in privaten Tabs');
  static String get extensionInPrivateHint => _t(
    'With a sign-in of its own there. Private tabs then use their own profile, which Plezy clears when the last one closes. Applies once no private tab is open.',
    'Mit eigener Anmeldung dort. Private Tabs nutzen dann ein eigenes Profil, das Plezy leert, sobald der letzte geschlossen wird. Gilt, sobald kein privater Tab offen ist.',
  );
  static String get noExtensionsInPrivate => _t(
    'No extension runs in private tabs. You can allow them in the browser settings.',
    'In privaten Tabs läuft keine Erweiterung. Erlauben kannst du sie in den Browser-Einstellungen.',
  );
  static String privateTabExtensions(String names) => _t(
    'These extensions run in private tabs: $names. Cookies, history and site data are deleted when the last private tab closes, or at the next start if Plezy ends first. Downloads and bookmarks stay.',
    'Diese Erweiterungen laufen in privaten Tabs: $names. Cookies, Verlauf und Websitedaten werden gelöscht, sobald der letzte private Tab geschlossen wird, oder beim nächsten Start, falls Plezy vorher beendet wird. Downloads und Lesezeichen bleiben.',
  );
  static String get privateTabOwnVpn => _t(
    'Proton VPN has its own connection in private tabs: open it from the extensions menu here and connect.',
    'Proton VPN hat in privaten Tabs eine eigene Verbindung: Öffne es hier im Erweiterungsmenü und verbinde dich.',
  );
  static String get privateTabNoVpn => _t(
    'Proton VPN does not cover private tabs. You can allow it there in the browser settings.',
    'Proton VPN gilt nicht für private Tabs. Du kannst es dort in den Browser-Einstellungen erlauben.',
  );
  static String get privateExtensionsFailed =>
      _t('An extension did not start in private tabs', 'Eine Erweiterung ist in privaten Tabs nicht gestartet');
  static String extensionUpdateReady(String version) => _t(
    'Version $version installs when the browser next starts',
    'Version $version wird beim nächsten Start des Browsers installiert',
  );
  static String extensionUpdateAsks(String version, String permissions) => _t(
    'Version $version asks for more access: $permissions',
    'Version $version verlangt weitere Zugriffe: $permissions',
  );
  static String get extensionUpdateNow => _t('Update now', 'Jetzt aktualisieren');
  static String get extensionUpdateCheck => _t('Check for updates', 'Nach Updates suchen');
  static String get extensionUpdateChecking => _t('Checking…', 'Suche läuft…');
  static String get extensionUpdateNone => _t('All extensions are up to date', 'Alle Erweiterungen sind aktuell');
  static String get extensionUpdateFailed =>
      _t('The Chrome Web Store did not answer', 'Der Chrome Web Store hat nicht geantwortet');
  static String get addExtensionFile => _t('Add .crx / .zip file', '.crx- / .zip-Datei hinzufügen');
  static String get addExtensionFolder => _t('Add unpacked folder', 'Entpackten Ordner hinzufügen');
  static String get removeExtension => _t('Remove extension', 'Erweiterung entfernen');
  static String get extensionAdded => _t('Extension added', 'Erweiterung hinzugefügt');
  static String get extensionFailed => _t('Extension not added', 'Erweiterung nicht hinzugefügt');
  static String get extensionInstalling => _t('Installing…', 'Wird installiert…');
  static String get pinnedSites => _t('Pinned sites', 'Angeheftete Seiten');
  static String get pinToNewTab => _t('Pin to new tab page', 'An Neuer-Tab-Seite anheften');
  static String get unpinFromNewTab => _t('Unpin from new tab page', 'Von Neuer-Tab-Seite lösen');
  static String get bookmarksBar => _t('Bookmarks bar', 'Lesezeichenleiste');
  static String get bookmarksBarHint =>
      _t('Bookmarks as a row under the address bar', 'Lesezeichen als Leiste unter der Adresszeile');
  static String get openInNewTab => _t('Open in new tab', 'In neuem Tab öffnen');
  static String get sleepTabNow => _t('Put tab to sleep', 'Tab schlafen legen');
  static String get removeFromList => _t('Remove from list', 'Aus der Liste entfernen');
  static String get history => _t('History', 'Verlauf');
  static String get searchHistory => _t('Search history', 'Verlauf durchsuchen');
  static String get historyEmpty => _t('No visited pages.', 'Keine besuchten Seiten.');
  static String get today => _t('Today', 'Heute');
  static String get earlier => _t('Earlier', 'Früher');
  static String get clearHistory => _t('Clear history', 'Verlauf löschen');
  static String get historyDescription =>
      _t('The recently visited pages on the new tab page', 'Die zuletzt besuchten Seiten auf der Neuer-Tab-Seite');
  static String get keepHistory => _t('Remember visited pages', 'Besuchte Seiten merken');
  static String get keepHistoryDescription => _t(
    'Keep the recently visited pages after the app is closed. When off, the list starts empty with every app start.',
    'Die zuletzt besuchten Seiten auch nach dem Schließen der App behalten. Wenn aus, ist die Liste bei jedem App-Start leer.',
  );
  static String get historyCleared => _t('History cleared.', 'Verlauf gelöscht.');
  static String get open => _t('Open', 'Öffnen');
  static String get newTabBlank => _t('Empty', 'Leer');
  static String get newTabCustom => _t('Custom address', 'Eigene Adresse');
  static String get suspendTabs => _t('Pause tabs in the background', 'Tabs im Hintergrund pausieren');
  static String suspendAfter(int minutes) => minutes <= 0
      ? _t('Never', 'Nie')
      : _t(
          'After $minutes ${minutes == 1 ? 'minute' : 'minutes'}',
          'Nach $minutes ${minutes == 1 ? 'Minute' : 'Minuten'}',
        );
  static String get suspendDescription => _t(
    'Only the tab on screen keeps running. Others pause after this time and continue when you open them. When memory runs low, they pause right away.',
    'Nur der sichtbare Tab läuft weiter. Andere pausieren nach dieser Zeit und laufen weiter, sobald du sie öffnest. Bei knappem Arbeitsspeicher pausieren sie sofort.',
  );
  static String get tvPointer => _t('Pointer for the remote', 'Zeiger für die Fernbedienung');
  static String get tvPointerHere => _t('Pointer on this site', 'Zeiger auf dieser Seite');
  static String get tvPointerDescription => _t(
    'The arrows move a pointer over the page (hold for faster) and OK clicks. Off: the arrows select the page\'s links and buttons. Holding OK on a page or the ⋮ menu switches it for that website; the choice is remembered per site.',
    'Die Pfeiltasten bewegen einen Zeiger über die Seite (gedrückt halten für schneller), OK klickt. Aus: Die Pfeiltasten wählen die Links und Schaltflächen der Seite. OK gedrückt halten oder das ⋮-Menü schaltet ihn für diese Website um; das wird pro Seite gemerkt.',
  );
  static String get keepPlayingAwake => _t('Keep tabs playing audio running', 'Tabs mit Ton weiterlaufen lassen');
  static String get restoreTabs => _t('Restore tabs', 'Tabs wiederherstellen');
  static String get restoreTabsDescription =>
      _t('Open the last tabs again after a restart', 'Nach einem Neustart die letzten Tabs wieder öffnen');
  static String get httpsUpgrade => _t('Always use HTTPS', 'Immer HTTPS verwenden');
  static String get httpsUpgradeDescription => _t(
    'Loads pages encrypted when possible. Addresses in your home network are left as they are.',
    'Lädt Seiten wenn möglich verschlüsselt. Adressen im Heimnetz bleiben unverändert.',
  );
  static String get hardwareVideo => _t('Hardware video decoding', 'Hardwaredekodierung für Videos');
  static String get hardwareVideoHint => _t(
    'Turn this off if videos on websites cause errors or graphics driver crashes. The processor then does the work, and copy-protected videos (Netflix, for example) may not play. Open pages load again.',
    'Ausschalten, wenn Videos auf Webseiten Fehler oder Abstürze des Grafiktreibers auslösen. Die Arbeit übernimmt dann der Prozessor, und kopiergeschützte Videos (z. B. Netflix) laufen eventuell nicht. Offene Seiten laden neu.',
  );
  static String get hardwareVideoLater => _t(
    'Applies after restarting the app, as a download is not finished yet',
    'Gilt nach einem Neustart der App, da ein Download noch nicht fertig ist',
  );
  static String get browserCacheLimit => _t('Cache limit', 'Cache-Limit');
  static String get browserCacheLimitDescription => _t(
    'Applies after clearing the cache or restarting the app',
    'Gilt nach dem Leeren des Caches oder einem Neustart der App',
  );
  static String get browserCache => _t('Browser cache', 'Browser-Cache');
  static String browserCacheUsed(String size) => _t(
    '$size used · clearing keeps you signed in on websites',
    '$size belegt · Leeren hält dich auf Webseiten angemeldet',
  );
  static String get clearBrowserCache => _t('Clear cache', 'Cache leeren');
  static String get browserCacheCleared => _t('Browser cache cleared.', 'Browser-Cache geleert.');
  static String fileSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    return '${(bytes / 1024).ceil()} KB';
  }

  static String get darkMode => _t('Dark mode for websites', 'Dunkelmodus für Webseiten');
  static String get darkModeDescription => _t(
    'Shows bright websites dark, using Dark Reader. Can slow down very large pages.',
    'Zeigt helle Webseiten dunkel an, mit Dark Reader. Kann sehr große Seiten verlangsamen.',
  );
  static String darkOnSite(String site) => _t('Dark mode on $site', 'Dunkelmodus auf $site');
  static String get darkBrightness => _t('Brightness', 'Helligkeit');
  static String get darkContrast => _t('Contrast', 'Kontrast');
  static String get darkExcluded => _t('Shown without dark mode', 'Ohne Dunkelmodus angezeigt');
  static String get darkExcludedEmpty => _t(
    'Sites you turn dark mode off for (⋮ menu) appear here.',
    'Seiten, für die du den Dunkelmodus ausschaltest (⋮-Menü), erscheinen hier.',
  );
  static String get trackingPrevention => _t('Tracking prevention', 'Schutz vor Tracking');
  static String get trackingDescription => Platform.isAndroid ? _trackingAndroid : _trackingWindows;
  static String get _trackingAndroid => _t(
    'Balanced and Strict block third-party cookies, which other sites use to follow you across pages, and tell pages not to track you or sell your data (Global Privacy Control). Turn it down if a sign-in on another site stops working.',
    'Ausgewogen und Streng blockieren Drittanbieter-Cookies, mit denen fremde Seiten dich über Seiten hinweg verfolgen, und teilen Seiten mit, dich nicht zu verfolgen und deine Daten nicht zu verkaufen (Global Privacy Control). Stell es niedriger, wenn eine Anmeldung über eine andere Seite nicht mehr klappt.',
  );
  static String get _trackingWindows => _t(
    'Blocks known trackers and fingerprinting services, like in Microsoft Edge. Strict blocks the most and may break some sites.',
    'Blockiert bekannte Tracker und Fingerprinting-Dienste wie in Microsoft Edge. Streng blockiert am meisten und kann einzelne Seiten stören.',
  );
  static String trackingLevel(int level) => switch (level) {
    0 => _t('Off', 'Aus'),
    1 => _t('Basic', 'Einfach'),
    3 => _t('Strict', 'Streng'),
    _ => _t('Balanced', 'Ausgewogen'),
  };
  static String get siteData => _t('Cookies and site data', 'Cookies und Websitedaten');
  static String get siteDataDescription => _t(
    'Signs you out of all websites and removes what they stored on this PC.',
    'Meldet dich auf allen Webseiten ab und entfernt, was sie auf diesem PC gespeichert haben.',
  );
  static String get deleteSiteData => _t('Delete', 'Löschen');
  static String get siteDataDeleted => _t('Cookies and site data deleted.', 'Cookies und Websitedaten gelöscht.');
  static String get clearOnExit => _t('Delete when the app closes', 'Beim Schließen der App löschen');
  static String get clearOnExitDescription => _t(
    'Every app start begins without cookies, so you are signed out of websites each time.',
    'Jeder App-Start beginnt ohne Cookies, du bist also jedes Mal auf Webseiten abgemeldet.',
  );
  static String get sitePermissions => _t('Site permissions', 'Website-Berechtigungen');
  static String get sitePermissionsEmpty => _t(
    'Answers you choose to remember when a site asks for the camera, microphone or location appear here.',
    'Antworten, die du dir beim Zugriff auf Kamera, Mikrofon oder Standort merken lässt, erscheinen hier.',
  );
  static String get allowed => _t('Allowed', 'Erlaubt');
  static String get blocked => _t('Blocked', 'Blockiert');

  static String get browserProtection => _t('Built-in protection', 'Eingebauter Schutz');
  static String get browserProtectionDescription =>
      Platform.isAndroid ? _browserProtectionAndroid : _browserProtectionWindows;
  static String get _browserProtectionAndroid => _t(
    'Pop-ups only open from a clicked link or within the same site, pages can\'t jump to another site right after opening one, websites get no access to the camera, microphone or location, and Google Safe Browsing warns about known dangerous sites.',
    'Pop-ups öffnen sich nur über einen angeklickten Link oder innerhalb derselben Seite, Seiten können nach einem Pop-up nicht sofort zu einer anderen Seite springen, Websites erhalten keinen Zugriff auf Kamera, Mikrofon oder Standort und Google Safe Browsing warnt vor bekannten gefährlichen Seiten.',
  );
  static String get _browserProtectionWindows => _t(
    'Pop-ups only open from a clicked link or within the same site, pages can\'t jump to another site right after opening one, notification requests are declined, passwords and form data are not saved, and Microsoft Defender SmartScreen warns about known dangerous sites and downloads.',
    'Pop-ups öffnen sich nur über einen angeklickten Link oder innerhalb derselben Seite, Seiten können nach einem Pop-up nicht sofort zu einer anderen Seite springen, Benachrichtigungsanfragen werden abgelehnt, Passwörter und Formulardaten werden nicht gespeichert und Microsoft Defender SmartScreen warnt vor bekannten gefährlichen Seiten und Downloads.',
  );

  // Fork: per-series skip settings.
  static String get seriesSkip => _t('Series settings', 'Serien-Einstellungen');
  static String get seriesSkipHint => _t(
    'Applies to this series only. "Default" keeps the app setting, or for languages the library\'s and profile\'s.',
    'Gilt nur für diese Serie. „Standard“ behält die App-Einstellung, bei Sprachen die der Bibliothek und des Profils.',
  );
  static String get seriesAudioLanguage => _t('Audio language', 'Audiosprache');
  static String get seriesSubtitleLanguage => _t('Subtitle language', 'Untertitelsprache');
  static String get seriesSkipDefault => _t('Default', 'Standard');
  static String seriesSkipAppIs(String mode) => _t('Default: $mode', 'Standard: $mode');
  static String albumPlayed(int percent) => _t('$percent % of the album played', '$percent % des Albums gehört');
  static String get mutedPlayerIcons => _t('Muted player icons', 'Gedämpfte Player-Symbole');
  static String get mutedPlayerIconsHint => _t(
    'Retrowave: calmer pastel icons in the video and YouTube players instead of full neon',
    'Retrowave: ruhigere Pastell-Symbole in Video- und YouTube-Player statt vollem Neon',
  );
  static String get englishTitle => _t('English title', 'Englischer Titel');
  static String bookPlayed(int percent) => _t('$percent % of the book played', '$percent % des Buchs gehört');
  static String get seriesNoLanguages =>
      _t('No languages found in the files', 'Keine Sprachen in den Dateien gefunden');
}
