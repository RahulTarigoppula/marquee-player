// What the threading machine may touch for ONE open film: the sidecar beside it, the hash
// cache, the film's own embedded tracks, the OpenSubtitles / Subdl search and the download
// that writes the sidecar. Built by the session; the machine (lib/engine) stays pure.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/opensubtitles.dart';
import '../api/subdl.dart';
import '../engine/hash.dart';
import '../engine/models/models.dart';
import '../engine/playback.dart';
import '../engine/threading.dart';
import '../platform/files.dart';
import '../player/engine.dart';
import 'providers.dart';

/// The film's own subtitle tracks are listed once libmpv has loaded the file. The film cannot
/// start before that either, so waiting for it costs nothing; but a file that is slow to load
/// must not hold the search back for long as well.
const Duration kEmbeddedWait = Duration(milliseconds: 1500);

class SubtitlePorts {
  final Ref ref;
  final OpenedFile file;
  final Settings settings;
  final PlayerEngine engine;

  /// The first rung knows the hash (or that there is none): record the media row then.
  final Future<void> Function(MovieHash? hash) onHashKnown;

  /// A download named the film: retitle it, if it is still the one playing.
  final Future<void> Function(String title, int? year) onFeatureTitle;

  const SubtitlePorts({
    required this.ref,
    required this.file,
    required this.settings,
    required this.engine,
    required this.onHashKnown,
    required this.onFeatureTitle,
  });

  ThreadingPorts build(Future<MovieHash> Function() hash) => ThreadingPorts(
    hash: hash,
    findExisting: _findExisting,
    search: (request) => _search(ref, request),
    subdl: settings.subdlEnabled ? _subdl : null,
    download: _download,
  );

  /// A request needs the saved key and sign-in; a film opened at launch may get here first.
  Future<void> _keys() => ref.read(accountProvider.notifier).untilKeysRestored();

  /// The searches [file] will make when it opens, made now: while "Up next" counts down, the
  /// next episode's answers go into the search cache, so its own search (which reads the
  /// cache first) costs no round trip. Searching is free: nothing is downloaded, no download
  /// from the allowance is spent. A video that will not search (it has subtitles on this
  /// device, or the viewer already chose for it) asks nothing. Never an error.
  static Future<void> prewarm(
    Ref ref,
    OpenedFile file,
    Settings settings, {
    ParsedName? parsed,
  }) async {
    if (file.isRemote) return;
    try {
      await ref.read(accountProvider.notifier).untilKeysRestored();
      if (!ref.read(openSubtitlesProvider).hasKey) return;
      if (await findSidecar(file, settings.languages) != null) return;
      MovieHash? hash;
      try {
        final read = await chunkReaderFor(file);
        hash = await movieHashOf(read, file.sizeBytes).timeout(kHashDeadline);
      } on Object {
        hash = null; // too small, unreadable or slow: the name alone is searched
      }
      final languages = settings.languages;
      if (hash != null) {
        final db = ref.read(databaseProvider);
        if (await db.cachedSubtitle(hash, languages, exists: fileExists) != null) return;
        if (FilmPrefs.fromJson(await db.filePrefsFor(hash)).subtitle != null) return;
      }
      await Future.wait([
        if (hash != null)
          _search(ref, hashSearchRequest(hash, parsed: parsed, languages: languages)),
        _search(
          ref,
          nameSearchRequest(parsed: parsed, displayName: file.displayName, languages: languages),
        ),
      ]);
    } on Object {
      // Offline, no key, a file that has gone: the film searches for itself when it opens.
    }
  }

  Future<SubtitleTrackRef?> _findExisting(MovieHash? hash) async {
    await onHashKnown(hash);
    final side = await findSidecar(file, settings.languages);
    if (side != null) {
      return ExternalSubtitle(
        path: side,
        language: settings.languages.first,
        provider: SubtitleProvider.sidecar,
        syncedByHash: false,
      );
    }
    if (hash != null) {
      final row = await ref
          .read(databaseProvider)
          .cachedSubtitle(hash, settings.languages, exists: fileExists);
      if (row != null) {
        return ExternalSubtitle(
          path: row.sidecarPath,
          language: row.language,
          provider:
              SubtitleProvider.values.asNameMap()[row.provider] ?? SubtitleProvider.openSubtitles,
          syncedByHash: row.syncedByHash,
          besideFile: row.besideFile,
          release: row.release,
        );
      }
    }
    return settings.preferEmbeddedSubtitles ? _embedded() : null;
  }

  /// An embedded subtitle in a wanted language (best language first; a "forced" track only
  /// covers foreign dialogue, so it never counts). Waits for libmpv to list the tracks.
  Future<EmbeddedSubtitle?> _embedded() async {
    if (!await engine.whenLoaded(timeout: kEmbeddedWait)) return null;
    final tracks = engine.snapshot.subtitleTracks
        .where((t) => !engine.isExternal(t.id))
        .where((t) => !(t.title ?? '').toLowerCase().contains('forced'))
        .toList();
    for (final lang in settings.languages) {
      final t = tracks.where((t) => languageMatches(t.language, lang)).firstOrNull;
      if (t != null) return EmbeddedSubtitle(mpvTrackId: t.id, language: lang, title: t.title);
    }
    return null;
  }

  /// One search, answered from the 24-hour cache when it was asked before. It needs nothing
  /// of the open film, so the search made ahead for the next one ([prewarm]) is this too.
  static Future<List<SubtitleCandidate>> _search(Ref ref, SearchRequest req) async {
    await ref.read(accountProvider.notifier).untilKeysRestored();
    final os = ref.read(openSubtitlesProvider);
    if (!os.hasKey) throw const ThreadingException(ThreadingFailure.noApiKey);
    final db = ref.read(databaseProvider);
    final key = OpenSubtitlesClient.cacheKey(req);
    final cached = await db.cachedSearch(key);
    if (cached != null) return OpenSubtitlesClient.parseSearch(cached);
    String body;
    try {
      body = await os.searchRaw(req);
    } on ThreadingException catch (e) {
      // An expired sign-in must not block search, which only needs the API key: forget the
      // token and ask again anonymously.
      if (e.failure != ThreadingFailure.unauthorized || os.jwt == null) rethrow;
      ref.read(accountProvider.notifier).markExpired();
      body = await os.searchRaw(req);
    }
    await db.putSearch(key, body);
    return OpenSubtitlesClient.parseSearch(body);
  }

  Future<List<SubtitleCandidate>> _subdl(SearchRequest req) async {
    await _keys();
    final key = await ref.read(accountProvider.notifier).subdlKey();
    final client = SubdlClient(apiKey: key);
    try {
      return await client.search(req);
    } finally {
      client.client.close();
    }
  }

  Future<DownloadOutcome> _download(ScoredCandidate pick, MovieHash? hash) async {
    final c = pick.candidate;
    Uint8List bytes;
    var ext = 'srt';
    int? remaining;
    DateTime? reset;
    if (c.provider == SubtitleProvider.subdl) {
      final client = SubdlClient();
      final ZipText z;
      try {
        z = await client.download(c.id);
      } finally {
        client.client.close();
      }
      bytes = z.bytes;
      if (!z.name.toLowerCase().endsWith('.srt')) ext = 'ass';
    } else {
      await _keys();
      final os = ref.read(openSubtitlesProvider);
      if (!os.hasKey) throw const ThreadingException(ThreadingFailure.noApiKey);
      try {
        final link = await os.requestDownload(c.id);
        remaining = link.remaining;
        reset = link.resetUtc;
        ref.read(quotaProvider.notifier).afterDownload(link.remaining, link.resetUtc);
        bytes = await os.fetchLink(link.link);
      } on ThreadingException catch (e) {
        if (e.failure == ThreadingFailure.unauthorized) {
          ref.read(accountProvider.notifier).markExpired();
        }
        if (e.failure == ThreadingFailure.quotaExhausted) {
          ref.read(quotaProvider.notifier).afterDownload(0, null);
        }
        rethrow;
      }
    }
    final written = await writeSidecar(
      file,
      language: c.language,
      bytes: bytes,
      besideFile: settings.saveBesideFile,
      extension: ext,
    );
    if (hash != null) {
      await ref
          .read(databaseProvider)
          .putCachedSubtitle(
            hash: hash,
            language: c.language,
            provider: c.provider.name,
            sidecarPath: written.path,
            syncedByHash: c.moviehashMatch,
            besideFile: written.besideFile,
            fileId: c.id,
            release: c.release,
          );
    }
    final title = c.feature?.title;
    if (title != null) await onFeatureTitle(title, c.feature!.year);
    return DownloadOutcome(
      attached: ExternalSubtitle(
        path: written.path,
        language: c.language,
        provider: c.provider,
        syncedByHash: c.moviehashMatch,
        besideFile: written.besideFile,
        release: c.release,
      ),
      remaining: remaining,
      resetUtc: reset,
    );
  }
}
