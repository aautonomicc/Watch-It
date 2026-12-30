import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watchit/db/app_database.dart';
import 'package:watchit/services/library_store.dart';
import 'package:watchit/screens/batch_upload_screen.dart';
import 'package:watchit/screens/publish_screen.dart';
import 'package:watchit/services/batch_upload.dart';
import 'package:watchit/services/bundle.dart';
import 'package:watchit/services/ffmpeg.dart';
import 'package:watchit/services/publish_api.dart';
import 'package:watchit/services/publish_plan.dart'
    show MediaProbe, PublishTier;
import 'package:watchit/services/user_metadata.dart' show metadataRowFor;
import 'package:watchit/services/terms.dart';
import 'package:watchit/theme/tokens.dart';
import 'package:watchit_upload/watchit_upload.dart' as cli;

/// The in-app batch uploader (the CLI pipeline behind a screen):
/// prepare/confirm/upload against the fake embedded server, shared
/// ledger dedup, and the .watch-list bundle output.
import 'fake_embedded_http.dart';

class _NoFfmpeg extends FfmpegService {
  @override
  Future<bool> get available async => false;
}

/// App-side probe/encode without real processes: probes come from a
/// canned map by base name, encodes write a small real file (the
/// session hashes and uploads it) and report completion.
class _FakeFfmpeg extends FfmpegService {
  _FakeFfmpeg(this.probes);
  final Map<String, MediaProbe?> probes;
  final List<String> encodes = [];

  @override
  Future<bool> get available async => true;

  @override
  Future<MediaProbe?> probe(String path) async =>
      probes[path.split('/').last];

  @override
  Future<void> encode({
    required String input,
    required String output,
    required PublishTier tier,
    MediaProbe? probe,
    void Function(double? fraction)? onProgress,
  }) async {
    encodes.add(output.split('/').last);
    File(output).writeAsBytesSync(List.filled(32, encodes.length));
    onProgress?.call(1);
  }

  @override
  void cancel() {}
}

/// Mirrors HomeScreen's wiring: the startup resume offer fires from the
/// first home build's initState.
class _ResumeHost extends StatefulWidget {
  const _ResumeHost({super.key, required this.configDir});
  final Directory configDir;

  @override
  State<_ResumeHost> createState() => _ResumeHostState();
}

class _ResumeHostState extends State<_ResumeHost> {
  @override
  void initState() {
    super.initState();
    offerBatchResume(context,
        apiBase: FakeEmbeddedHttp.base,
        configDir: widget.configDir,
        ffmpegOverride: _NoFfmpeg());
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: SizedBox.shrink());
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeEmbeddedHttp fake;
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(
        {'terms_accepted_version_v1': kTermsVersion});
    BatchUploadSession.resetForTesting();
    // The done-stage seed + auto-add touch the library database.
    await LibraryStore.useForTesting(
        AppDatabase.forTesting(NativeDatabase.memory()));
    fake = FakeEmbeddedHttp();
    HttpOverrides.global = fake;
    tempDir = Directory.systemTemp.createTempSync('wi-batch-test');
  });

  tearDown(() {
    BatchUploadSession.resetForTesting();
    HttpOverrides.global = null;
    tempDir.deleteSync(recursive: true);
  });

  File mediaFile(String name, [int fill = 1]) =>
      File('${tempDir.path}/$name')
        ..writeAsBytesSync(List.filled(64, fill));

  Directory dirIn(String name) =>
      Directory('${tempDir.path}/$name')..createSync(recursive: true);

  PublishApi api() => PublishApi(base: FakeEmbeddedHttp.base);

  /// A matcher stub keyed by base name; unknown files return no-match.
  Future<cli.MatchOutcome> Function(String, cli.MediaProbe?,
      {cli.Sidecar? sidecar, String? forcedType}) scriptedMatcher(
          Map<String, cli.MatchOutcome> byName) =>
      (path, probe, {sidecar, forcedType}) async {
        // A manual-entry sidecar answers like the real matcher: custom
        // case-B outcome with the manual fields.
        if (sidecar != null && sidecar.isManualEntry) {
          return cli.MatchOutcome(
            type: sidecar.type ?? 'video',
            name: '${sidecar.title}'
                '${sidecar.year != null ? ' (${sidecar.year})' : ''}.mp4',
            method: 'sidecar',
            confidence: 'high',
            custom: true,
            customFields: {
              'title': sidecar.title,
              if (sidecar.year != null) 'year': sidecar.year,
            },
            description: sidecar.description,
          );
        }
        final name = path.split('/').last;
        return byName[name] ??
            cli.MatchOutcome(type: 'video', note: 'no match for $name');
      };

  test('prepare→confirm→upload: statuses, ledger, bundle', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final auto = mediaFile('auto.mp4', 1);
    final confirmMe = mediaFile('confirm.mp4', 2);
    final noMatch = mediaFile('nomatch.mp4', 3);
    final addrA = 'aa' * 32, addrB = 'bb' * 32;
    fake.uploadResults = [
      {
        'address': addrA,
        'size': 64,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
      {
        'address': addrB,
        'size': 64,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
    ];
    fake.datamaps[addrA] = [1, 2, 3];
    fake.datamaps[addrB] = [4, 5, 6];

    final session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({
      'auto.mp4': cli.MatchOutcome(
        type: 'video',
        name: 'Auto Movie (1968) {imdb-tt0063350}.mp4',
        ids: {'imdb': 'tt0063350'},
        method: 'tags',
        confidence: 'high',
        note: 'Auto Movie (1968)',
      ),
      'confirm.mp4': cli.MatchOutcome(
        type: 'video',
        name: 'Confirm Movie (1970).mp4',
        method: 'search',
        confidence: 'confirm',
        note: 'Confirm Movie (1970)',
      ),
    });
    session.probeOverride = (path) async => null;

    final confirmSeen = <String>[];
    session.addListener(() {
      final c = session.pendingConfirm;
      if (c != null && !confirmSeen.contains(c.path)) {
        confirmSeen.add(c.path);
        session.confirmAccept();
      }
    });

    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Batch Test',
      workDir: dirIn('work'),
      configDir: dirIn('config'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // The search match AND the no-match file waited for eyes (the
    // no-match card is where manual details/artwork can be entered);
    // the tags match auto-accepted. Accepting the unmatched outcome
    // lands it needs-attention.
    expect(confirmSeen, [confirmMe.path, noMatch.path]);
    // The auto-accepted file never paused the flow, but its match is
    // not silent either: a decided card, reopenable from the summary.
    expect(session.confirmables.length, 3);
    expect(session.canReopen(auto.path), isTrue);
    expect(session.readyCount, 2);
    expect(session.attentionCount, 1);
    expect(session.stage, BatchStage.review);

    // Estimate scaled from the fake's quote (3 chunks · both files).
    while (session.costEstimate == null && session.estimateError == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(session.estimatedTotalAtto, isNotNull);

    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(session.stage, BatchStage.done);
    expect(session.uploadedCount, 2);
    expect(session.failedCount, 0);

    final byName = {
      for (final e in session.entries)
        if (e.status == 'uploaded') e.name!: e,
    };
    expect(byName['Auto Movie (1968) {imdb-tt0063350}.mp4']!.address, addrA);

    // Ledger lines landed in the injected config dir.
    final ledger = File('${tempDir.path}/config/ledger.jsonl');
    expect(ledger.existsSync(), isTrue);
    expect(ledger.readAsLinesSync().length, 2);

    // The bundle parses with the app's own importer and carries both
    // datamap members.
    expect(session.bundlePath, isNotNull);
    final parsed = parseBundle(
        Uint8List.fromList(File(session.bundlePath!).readAsBytesSync()));
    expect(parsed.datamapMembers.keys, containsAll([
      'Auto Movie (1968) {imdb-tt0063350}.mp4.datamap',
      'Confirm Movie (1970).mp4.datamap',
    ]));

    // The auto file's un-uploaded sibling stays needs-attention.
    expect(session.attentionCount, 1);
    expect(auto.existsSync(), isTrue);
  });

  test('ledger dedup: a re-prepared file never re-uploads', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final file = mediaFile('dedup.mp4', 7);
    final addr = 'cc' * 32;
    fake.uploadResult = {
      'address': addr,
      'size': 64,
      'chunks': 3,
      'cost_atto': '1000',
      'gas_wei': '1',
    };
    fake.datamaps[addr] = [9, 9, 9];

    final config = dirIn('config');
    var session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({
      'dedup.mp4': cli.MatchOutcome(
        type: 'video',
        name: 'Dedup Movie (1980).mp4',
        method: 'tags',
        confidence: 'high',
      ),
    });
    session.probeOverride = (path) async => null;
    await session.startPrepare(
      api: api(),
      paths: [file.path],
      listName: 'First',
      workDir: dirIn('work1'),
      configDir: config,
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(session.uploadedCount, 1);

    // Second pass, fresh session, same config dir: the matcher must not
    // even run — the content hash is already in the ledger.
    BatchUploadSession.resetForTesting();
    session = BatchUploadSession.instance;
    session.matchOverride = (path, probe, {sidecar, forcedType}) async =>
        throw StateError('matcher must not run for a ledger hit');
    session.probeOverride =
        (path) async => throw StateError('probe must not run');
    await session.startPrepare(
      api: api(),
      paths: [file.path],
      listName: 'Second',
      workDir: dirIn('work2'),
      configDir: config,
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(session.dedupCount, 1);
    expect(session.readyCount, 0);
    expect(session.entries.single.name, 'Dedup Movie (1980).mp4');
    expect(session.entries.single.address, addr);
  });

  test('upload-all: the whole set goes up as ONE pooled batch post, '
      'per-file outcomes map back in order, and a failed file retries '
      'free as a second failed-only batch', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    mediaFile('one.mp4', 1);
    mediaFile('two.mp4', 2);
    final addrA = 'aa' * 32, addrB = 'bb' * 32;
    final resultA = {'address': addrA, 'size': 64, 'chunks': 3,
        'cost_atto': '1000', 'gas_wei': '1'};
    final resultB = {'address': addrB, 'size': 64, 'chunks': 3,
        'cost_atto': '1000', 'gas_wei': '1'};
    fake.uploadResults = [resultA, resultB];
    fake.datamaps[addrA] = [1, 2, 3];
    fake.datamaps[addrB] = [4, 5, 6];
    // The second file's chunks fail their first batch; by the time the
    // automatic retry pass runs, the "network" has recovered (the
    // payment survived core-side, so the retry batch is free).
    fake.batchFailures['Two Movie (1971).mp4'] = 'close group store failed';

    final session = BatchUploadSession.instance;
    session.addListener(() {
      if (session.entries.any((e) => e.status == 'failed') &&
          fake.batchFailures.isNotEmpty) {
        fake.batchFailures.clear();
        // The retry batch carries only the failed file, so its per-order
        // result slot is the first one.
        fake.uploadResults = [resultB];
      }
    });
    session.matchOverride = scriptedMatcher({
      'one.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'One Movie (1970).mp4',
          method: 'tags',
          confidence: 'high'),
      'two.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Two Movie (1971).mp4',
          method: 'tags',
          confidence: 'high'),
    });
    session.probeOverride = (path) async => null;
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Pooled',
      workDir: dirIn('work'),
      configDir: dirIn('config'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    while (session.costEstimate == null && session.estimateError == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // Improvement (e): the review page can say how many payment
    // transactions the pooled batch needs — here everything fits one
    // ≤256-chunk merkle sub-batch.
    expect(session.estimatedPayments, 1);

    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(session.stage, BatchStage.done);
    expect(session.failedCount, 0);
    expect(session.uploadedCount, 2);

    // ONE pooled post carried the whole set (not one POST per file)…
    expect(fake.batchUploadPosts, hasLength(2));
    final first = jsonDecode(fake.batchUploadPosts.first)
        as Map<String, dynamic>;
    expect(
      [for (final f in first['files'] as List) f['name']],
      ['One Movie (1970).mp4', 'Two Movie (1971).mp4'],
    );
    // …and the retry batch carried ONLY the failed file.
    final second = jsonDecode(fake.batchUploadPosts.last)
        as Map<String, dynamic>;
    expect(
      [for (final f in second['files'] as List) f['name']],
      ['Two Movie (1971).mp4'],
    );
    // Per-file outcomes mapped back by position.
    final byName = {
      for (final e in session.entries)
        if (e.status == 'uploaded') e.name!: e,
    };
    expect(byName['One Movie (1970).mp4']!.address, addrA);
    expect(byName['Two Movie (1971).mp4']!.address, addrB);
  });

  test('a failure decided at the Trezor is NOT retried automatically — '
      'running the batch again would only put the same prompt straight '
      'back up; Retry on the done page is the user\'s to press', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    mediaFile('one.mp4', 1);
    final addr = 'aa' * 32;
    fake.uploadResults = [
      {'address': addr, 'size': 64, 'chunks': 3,
          'cost_atto': '1000', 'gas_wei': '1'},
    ];
    fake.datamaps[addr] = [1, 2, 3];
    fake.batchFailures['One Movie (1970).mp4'] =
        'payment failed: cancelled on the Trezor — nothing was changed';

    final session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({
      'one.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'One Movie (1970).mp4',
          method: 'tags',
          confidence: 'high'),
    });
    session.probeOverride = (path) async => null;
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Refused',
      workDir: dirIn('work'),
      configDir: dirIn('config'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    while (session.costEstimate == null && session.estimateError == null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(session.stage, BatchStage.done);
    expect(session.failedCount, 1);
    expect(fake.batchUploadPosts, hasLength(1),
        reason: 'no automatic second batch after a refusal at the device');

    // The user's own Retry still runs it again — and it goes through.
    fake.batchFailures.clear();
    session.retryFailed();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(fake.batchUploadPosts, hasLength(2));
    expect(session.failedCount, 0);
    expect(session.uploadedCount, 1);
  });

  test('a batch that stops at the payment for lack of funds is not run '
      'again by itself, says why, and keeps its finished encodes so the '
      'retry uploads the same bytes without encoding again', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final vid = mediaFile('show-tape.mkv', 64);
    final addr1 = 'a1' * 32, addr2 = 'b2' * 32;
    fake.uploadResults = [
      for (final a in [addr1, addr2])
        {'address': a, 'size': 32, 'chunks': 3,
            'cost_atto': '1000', 'gas_wei': '1'},
    ];
    fake.datamaps[addr1] = [1, 1];
    fake.datamaps[addr2] = [2, 2];
    const reason = 'batch upload failed: payment error: Insufficient tokens '
        'to pay for quotes. Have: 0 atto, need: 61529667000000000000 atto';
    fake.batchFailures['Show Tape (1999) [720p].mp4'] = reason;
    fake.batchFailures['Show Tape (1999) [480p].mp4'] = reason;
    addTearDown(fake.batchFailures.clear);

    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'show-tape.mkv': cli.MatchOutcome(
        type: 'video',
        name: 'Show Tape (1999).mkv',
        ids: {'imdb': 'tt0000001'},
        method: 'tags',
        confidence: 'high',
      ),
    });
    final ffmpeg = _FakeFfmpeg({
      'show-tape.mkv': const MediaProbe(
        hasVideo: true,
        width: 1280,
        height: 720,
        videoCodec: 'hevc',
        pixelFormat: 'yuv420p10le',
        hasAudio: true,
        audioCodec: 'eac3',
        container: 'matroska,webm',
        durationSeconds: 60,
      ),
    });
    final work = dirIn('work-funds-keep');
    await session.startPrepare(
      api: api(),
      paths: [vid.path],
      listName: 'Tapes',
      workDir: work,
      configDir: dirIn('config-funds-keep'),
      ffmpeg: ffmpeg,
    );
    while (session.stage == BatchStage.preparing || session.tiers.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await session.startUpload();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(session.failedCount, 2);
    expect(fake.batchUploadPosts, hasLength(1),
        reason: 'no automatic second batch when the wallet is short');
    expect(session.failureReasons, [reason]);
    expect(ffmpeg.encodes, hasLength(2));
    final encodes = Directory('${work.path}/encodes');
    expect(File('${encodes.path}/Show Tape (1999) [720p].mp4').existsSync(),
        isTrue);
    expect(File('${encodes.path}/Show Tape (1999) [480p].mp4').existsSync(),
        isTrue);
    expect(Directory('${encodes.path}/partial').existsSync(), isFalse);

    // Topped up: Retry uploads the kept encodes — nothing is encoded
    // again — and the working copies go once everything is up.
    fake.batchFailures.clear();
    session.retryFailed();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(ffmpeg.encodes, hasLength(2));
    expect(session.failedCount, 0);
    expect(session.uploadedCount, 2);
    expect(encodes.existsSync(), isFalse);
  });

  test('isFundsFailure picks out a wallet that cannot pay', () {
    expect(BatchUploadSession.isFundsFailure('Insufficient tokens to pay'),
        isTrue);
    expect(BatchUploadSession.isFundsFailure('close group store failed'),
        isFalse);
    expect(BatchUploadSession.isFundsFailure(null), isFalse);
  });

  test('isTrezorRefusal sorts device refusals from network failures', () {
    expect(
        BatchUploadSession.isTrezorRefusal(
            'cancelled on the Trezor — nothing was changed'),
        isTrue);
    expect(
        BatchUploadSession.isTrezorRefusal(
            'stopped waiting for the Trezor — nothing was changed'),
        isTrue);
    expect(BatchUploadSession.isTrezorRefusal('close group store failed'),
        isFalse);
    expect(BatchUploadSession.isTrezorRefusal(null), isFalse);
  });

  test('estimatedPayments: one merkle transaction per 256-chunk '
      'sub-batch, upper bound', () {
    final session = BatchUploadSession.instance;
    session.costEstimate = {'total_chunks': 1};
    expect(session.estimatedPayments, 1);
    session.costEstimate = {'total_chunks': 256};
    expect(session.estimatedPayments, 1);
    session.costEstimate = {'total_chunks': 257};
    expect(session.estimatedPayments, 2);
    session.costEstimate = {'total_chunks': 0};
    expect(session.estimatedPayments, isNull);
    session.costEstimate = null;
    expect(session.estimatedPayments, isNull);
  });

  test('confirm actions: skip and reject land the CLI statuses', () async {
    final session = BatchUploadSession.instance;
    mediaFile('skipme.mp4', 4);
    mediaFile('rejectme.mp4', 5);
    session.matchOverride = scriptedMatcher({
      'skipme.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Skip (2000).mp4',
          method: 'search',
          confidence: 'confirm'),
      'rejectme.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Reject (2001).mp4',
          method: 'search',
          confidence: 'confirm'),
    });
    session.probeOverride = (path) async => null;
    session.addListener(() {
      final c = session.pendingConfirm;
      if (c == null) return;
      if (c.path.endsWith('skipme.mp4')) session.confirmSkip();
      if (c.path.endsWith('rejectme.mp4')) session.confirmReject();
    });
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Choices',
      workDir: dirIn('work'),
      configDir: dirIn('config'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(session.skippedCount, 1);
    expect(session.attentionCount, 1);
    expect(session.readyCount, 0);
  });

  test('manual entry: case-B outcome becomes a userEdited bundle row',
      () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    mediaFile('home-video.mp4', 6);
    final addr = 'dd' * 32;
    fake.uploadResult = {
      'address': addr,
      'size': 64,
      'chunks': 3,
      'cost_atto': '1000',
      'gas_wei': '1',
    };
    fake.datamaps[addr] = [7, 7, 7];

    final session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({});
    session.probeOverride = (path) async => null;
    var manualSent = false;
    session.addListener(() {
      final c = session.pendingConfirm;
      if (c != null && !manualSent) {
        manualSent = true;
        session.confirmManual(cli.Sidecar(
          type: 'video',
          title: 'Our Wedding',
          year: 2019,
          description: 'The big day.',
        ));
      }
    });
    // An unmatched file raises the confirm card too (that IS the
    // manual-entry entry point) — the listener answers it with the
    // manual form's sidecar.
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Home',
      workDir: dirIn('work'),
      configDir: dirIn('config'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final entry = session.entries.single;
    expect(entry.status, 'ready');
    expect(entry.custom, isTrue);
    expect(entry.name, 'Our Wedding (2019).mp4');

    await session.startUpload();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final parsed = parseBundle(
        Uint8List.fromList(File(session.bundlePath!).readAsBytesSync()));
    expect(parsed.metadataRows.length, 1);
    final row = parsed.metadataRows.values.single;
    expect(row['userEdited'], isTrue);
    expect(row['title'], 'Our Wedding');
    expect(row['overview'], 'The big day.');
  });

  group('album-at-a-time review', () {
    cli.MediaProbe albumProbe(int n, {String? mbid}) => cli.MediaProbe(
          hasAudio: true,
          hasRealVideo: false,
          tags: {
            'musicbrainz_albumid': ?mbid,
            'artist': 'Band',
            'album': 'Alb',
            'title': 'Song $n',
            'track': '$n',
          },
        );

    /// Matcher stub for a 3-track release [mbid]: plain matches answer
    /// with [method]/[confidence]; a release-mbid sidecar answers like
    /// the real matcher's high-confidence sidecar path.
    Future<cli.MatchOutcome> Function(String, cli.MediaProbe?,
        {cli.Sidecar? sidecar, String? forcedType}) releaseMatcher(
            String mbid,
            {required String method,
            required String confidence}) =>
        (path, probe, {sidecar, forcedType}) async {
          final n = probe?.trackNumber ??
              cli.guessMusicName(path.split('/').last).track ??
              0;
          if (sidecar != null && sidecar.releaseMbid != mbid) {
            throw StateError('unexpected release ${sidecar.releaseMbid}');
          }
          return cli.MatchOutcome(
            type: 'music',
            name: 'Band - Alb (1990) - 0$n Song $n {mbid-$mbid}.mp3',
            ids: {'release_mbid': mbid},
            method: sidecar != null ? 'sidecar' : method,
            confidence: sidecar != null ? 'high' : confidence,
            note: 'Band — Alb (1990), track $n "Song $n"',
          );
        };

    test('tagged album auto-accepts whole — no cards at all', () async {
      mediaFile('t1.mp3', 11);
      mediaFile('t2.mp3', 12);
      mediaFile('t3.mp3', 13);
      final session = BatchUploadSession.instance;
      session.probeOverride = (path) async {
        final n = int.parse(path.split('/').last[1]);
        return albumProbe(n, mbid: 'r1');
      };
      session.matchOverride =
          releaseMatcher('r1', method: 'tags', confidence: 'high');
      var cards = 0;
      session.addListener(() {
        if (session.pendingConfirm != null ||
            session.pendingAlbumConfirm != null) {
          cards++;
        }
      });
      await session.startPrepare(
        api: api(),
        paths: [tempDir.path],
        listName: 'Music',
        workDir: dirIn('work'),
        configDir: dirIn('config'),
      );
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(cards, 0);
      expect(session.readyCount, 3);
      for (final e in session.entries) {
        expect(e.ids['release_mbid'], 'r1');
        expect(e.type, 'music');
      }
      // The silent auto-accept still left a visible trace: one decided
      // album card, reopenable from the summary for any of its tracks.
      expect(session.confirmables.length, 1);
      final card = session.confirmables.single as AlbumConfirm;
      expect(card.decided, isTrue);
      expect(session.canReopen(card.tracks.first), isTrue);
    });

    test('search match raises ONE album card, not track by track',
        () async {
      mediaFile('b1.mp3', 21);
      mediaFile('b2.mp3', 22);
      mediaFile('b3.mp3', 23);
      final session = BatchUploadSession.instance;
      session.probeOverride = (path) async {
        final n = int.parse(path.split('/').last[1]);
        return albumProbe(n);
      };
      session.matchOverride =
          releaseMatcher('r2', method: 'search', confidence: 'confirm');
      final albumCards = <AlbumConfirm>{};
      session.addListener(() {
        final c = session.pendingAlbumConfirm;
        expect(session.pendingConfirm, isNull);
        if (c != null && albumCards.add(c)) {
          expect(c.tracks.length, 3);
          // Every track already resolved against the one release.
          expect(c.outcomes.every((o) => o?.matched ?? false), isTrue);
          expect(c.albumLine, 'Band — Alb (1990)');
          session.albumAccept();
        }
      });
      await session.startPrepare(
        api: api(),
        paths: [tempDir.path],
        listName: 'Music',
        workDir: dirIn('work'),
        configDir: dirIn('config'),
      );
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(albumCards.length, 1);
      expect(session.readyCount, 3);
      // Album order: track numbers 1..3 regardless of scan order.
      final names = [
        for (final e in session.entries)
          if (e.status == 'ready') e.name,
      ];
      expect(names, [
        'Band - Alb (1990) - 01 Song 1 {mbid-r2}.mp3',
        'Band - Alb (1990) - 02 Song 2 {mbid-r2}.mp3',
        'Band - Alb (1990) - 03 Song 3 {mbid-r2}.mp3',
      ]);
    });

    test('album reject and skip land whole-album statuses', () async {
      mediaFile('c1.mp3', 31);
      mediaFile('c2.mp3', 32);
      final session = BatchUploadSession.instance;
      session.probeOverride = (path) async =>
          albumProbe(int.parse(path.split('/').last[1]));
      session.matchOverride =
          releaseMatcher('r3', method: 'search', confidence: 'confirm');
      final seen = <AlbumConfirm>{};
      session.addListener(() {
        final c = session.pendingAlbumConfirm;
        if (c != null && seen.add(c)) session.albumReject();
      });
      await session.startPrepare(
        api: api(),
        paths: [tempDir.path],
        listName: 'Music',
        workDir: dirIn('work'),
        configDir: dirIn('config'),
      );
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(seen.length, 1);
      expect(session.attentionCount, 2);
      expect(session.readyCount, 0);
    });

    test('no-match album: pick a searched release re-resolves all tracks',
        () async {
      mediaFile('Band - Tape - 01 One.mp3', 41);
      mediaFile('Band - Tape - 02 Two.mp3', 42);
      final session = BatchUploadSession.instance;
      session.probeOverride = (path) async => null;
      session.matchOverride = (path, probe, {sidecar, forcedType}) async {
        if (sidecar?.releaseMbid == 'r9') {
          final n = sidecar!.track!;
          return cli.MatchOutcome(
            type: 'music',
            name: 'Band - Tape (1999) - 0$n T$n {mbid-r9}.mp3',
            ids: {'release_mbid': 'r9'},
            method: 'sidecar',
            confidence: 'high',
            note: 'Band — Tape (1999), track $n "T$n"',
          );
        }
        return cli.MatchOutcome(type: 'music', note: 'no MB match');
      };
      var picked = false;
      session.addListener(() {
        final c = session.pendingAlbumConfirm;
        if (c == null || picked) return;
        picked = true;
        expect(c.album, isNull); // NO ALBUM MATCH state
        expect(c.defaults['artist'], 'Band');
        expect(c.defaults['album'], 'Tape');
        session.albumPickMb('r9').then((_) => session.albumAccept());
      });
      await session.startPrepare(
        api: api(),
        paths: [tempDir.path],
        listName: 'Music',
        workDir: dirIn('work'),
        configDir: dirIn('config'),
      );
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(session.readyCount, 2);
      final names = [for (final e in session.entries) e.name]..sort();
      expect(names, [
        'Band - Tape (1999) - 01 T1 {mbid-r9}.mp3',
        'Band - Tape (1999) - 02 T2 {mbid-r9}.mp3',
      ]);
    });
  });

  testWidgets(
      'unmatched album shows ONE card; album manual entry covers every '
      'track', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await LibraryStore.useForTesting(
        AppDatabase.forTesting(NativeDatabase.memory()));
    final tape = dirIn('tape');
    File('${tape.path}/side-a.mp3').writeAsBytesSync(List.filled(64, 51));
    File('${tape.path}/side-b.mp3').writeAsBytesSync(List.filled(64, 52));
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = (path, probe, {sidecar, forcedType}) async {
      if (sidecar != null && sidecar.isManualEntry) {
        return cli.MatchOutcome(
          type: 'music',
          name: '${sidecar.artist} - ${sidecar.album}'
              '${sidecar.year != null ? ' (${sidecar.year})' : ''}'
              ' - 0${sidecar.track} ${sidecar.title}.mp3',
          method: 'sidecar',
          confidence: 'high',
          custom: true,
          customFields: {
            'artist': sidecar.artist,
            'album': sidecar.album,
            'title': sidecar.title,
            'track': sidecar.track,
          },
        );
      }
      return cli.MatchOutcome(type: 'music', note: 'no MB match');
    };

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await session.startPrepare(
        api: api(),
        paths: [tape.path],
        listName: 'Music',
        workDir: dirIn('work-alb'),
        configDir: dirIn('config-alb'),
      );
      while (session.pendingAlbumConfirm == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    // One card for the whole folder, both tracks on it, no per-file card.
    expect(find.text('NO ALBUM MATCH'), findsOneWidget);
    expect(find.text('NO MATCH FOUND'), findsNothing);
    expect(find.textContaining('side-a.mp3'), findsOneWidget);
    expect(find.textContaining('side-b.mp3'), findsOneWidget);
    expect(find.text('Skip album'), findsOneWidget);

    await tester.tap(find.text('Enter details…'));
    await tester.pumpAndSettle();
    expect(find.text('Enter album details'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Artist'), 'Band');
    await tester.enterText(find.widgetWithText(TextField, 'Album'), 'Tape');
    await tester.enterText(
        find.widgetWithText(TextField, 'Year (optional)'), '1999');
    await tester.tap(find.text('Save'));
    await tester.pump();

    await tester.runAsync(() async {
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(session.readyCount, 2);
    for (final e in session.entries) {
      expect(e.status, 'ready');
      expect(e.type, 'music');
      expect(e.custom, isTrue);
      expect(e.name, contains('Band - Tape (1999)'));
    }
  });

  test('defaultBatchList: defaults follow the media type — Music, '
      'TV Shows, Movies', () {
    final dir = dirIn('music-batch');
    File('${dir.path}/a.mp3').writeAsBytesSync([1]);
    File('${dir.path}/b.flac').writeAsBytesSync([1]);
    File('${dir.path}/c.mp4').writeAsBytesSync([1]);
    expect(defaultBatchList([dir.path]), 'Music');

    final vids = dirIn('video-batch');
    File('${vids.path}/a.mp4').writeAsBytesSync([1]);
    File('${vids.path}/b.mkv').writeAsBytesSync([1]);
    expect(defaultBatchList([vids.path]), 'Movies');

    final eps = dirIn('episode-batch');
    File('${eps.path}/Show S01E01.mkv').writeAsBytesSync([1]);
    File('${eps.path}/Show S01E02.mkv').writeAsBytesSync([1]);
    File('${eps.path}/extra.mp4').writeAsBytesSync([1]);
    expect(defaultBatchList([eps.path]), 'TV Shows');

    expect(defaultBatchList(const [], fallback: 'Kept'), 'Kept');
    expect(defaultBatchList(['/no/such/path'], fallback: 'Kept'), 'Kept');
  });

  test('prepare reports per-file steps and fingerprint progress', () async {
    mediaFile('movie.mp4', 7);
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'movie.mp4': cli.MatchOutcome(
        type: 'video',
        name: 'Movie (2001) {imdb-tt0000001}.mp4',
        ids: {'imdb': 'tt0000001'},
        method: 'tags',
        confidence: 'high',
      ),
    });

    final steps = <PrepareStep?>[];
    final fractions = <double>[];
    session.addListener(() {
      if (steps.isEmpty || steps.last != session.prepareStep) {
        steps.add(session.prepareStep);
      }
      final f = session.hashFraction;
      if (f != null) fractions.add(f);
    });

    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Steps',
      workDir: dirIn('work-steps'),
      configDir: dirIn('config-steps'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    expect(steps.whereType<PrepareStep>().toList(),
        [PrepareStep.fingerprint, PrepareStep.mediaInfo, PrepareStep.match]);
    // The fingerprint read reported byte progress up to the whole file.
    expect(fractions, isNotEmpty);
    expect(fractions.last, 1.0);
    // Cleared once the scan is over.
    expect(session.prepareStep, isNull);
    expect(session.hashFraction, isNull);
  });

  testWidgets('preparing page explains the fingerprint step with its own '
      'progress bar', (tester) async {
    final session = BatchUploadSession.instance;
    session.stage = BatchStage.preparing;
    session.prepareTotal = 1;
    session.currentFile = 'Big Movie (2001).mp4';
    session.prepareStep = PrepareStep.fingerprint;
    session.hashFraction = 0.42;

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pump();

    expect(find.textContaining('Fingerprinting · 42%'), findsOneWidget);
    expect(find.textContaining('never paid for twice'), findsOneWidget);
    // The batch bar plus the per-file fingerprint bar.
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));

    // Database lookup step: no second bar, wording follows the file type.
    session.prepareStep = PrepareStep.match;
    session.hashFraction = null;
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pump();
    expect(find.text('Looking it up on the movie database (TMDB)…'),
        findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    session.currentFile = '01 Track.mp3';
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pump();
    expect(find.text('Looking it up on MusicBrainz…'), findsOneWidget);
  });

  testWidgets(
      'no-match file raises the confirm card; manual form has type '
      'toggle and artwork picker', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // The screen's list dropdown reads the library on open.
    await LibraryStore.useForTesting(
        AppDatabase.forTesting(NativeDatabase.memory()));
    final mystery = mediaFile('mystery.mp4', 8);
    final session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({});
    session.probeOverride = (path) async => null;

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pumpAndSettle();

    // Prepare runs real file IO — drive it outside the fake-async zone.
    await tester.runAsync(() async {
      await session.startPrepare(
        api: api(),
        paths: [mystery.path],
        listName: 'Mystery',
        workDir: dirIn('work-nm'),
        configDir: dirIn('config-nm'),
      );
      while (session.pendingConfirm == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();

    // The unmatched file waits for eyes instead of silently landing in
    // needs-attention; there is no match to accept.
    expect(find.text('NO MATCH FOUND'), findsOneWidget);
    expect(find.text('Use this match'), findsNothing);
    expect(find.text('Enter details…'), findsOneWidget);

    await tester.tap(find.text('Enter details…'));
    await tester.pumpAndSettle();
    expect(find.text('Video'), findsOneWidget);
    expect(find.text('Music'), findsOneWidget);
    expect(find.text('Artwork from file…'), findsOneWidget);

    // Flip to music — the manual fields follow.
    await tester.tap(find.text('Music'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'Artist'), 'Ella');
    await tester.enterText(
        find.widgetWithText(TextField, 'Album'), 'Home Tapes');
    await tester.enterText(
        find.widgetWithText(TextField, 'Track title'), 'Song One');
    await tester.enterText(
        find.widgetWithText(TextField, 'Track number'), '1');
    await tester.tap(find.text('Save'));
    await tester.pump();

    await tester.runAsync(() async {
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    final entry = session.entries.single;
    expect(entry.status, 'ready');
    expect(entry.type, 'music');
    expect(entry.custom, isTrue);
  });

  testWidgets('Upload screen links to the batch uploader', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: PublishScreen(
          apiBase: FakeEmbeddedHttp.base, ffmpeg: _NoFfmpeg()),
    ));
    await tester.pumpAndSettle();
    // One way in — the tier flow lives on the batch review page now.
    expect(find.text('Upload files or folders'), findsOneWidget);
    expect(find.text('Encode quality versions…'), findsNothing);
    await tester.tap(find.text('Upload files or folders'));
    await tester.pumpAndSettle();
    expect(find.byType(BatchUploadScreen), findsOneWidget);
    expect(find.text('Add files'), findsOneWidget);
    expect(find.text('Add a folder'), findsOneWidget);
  });

  test('carousel: an earlier answer can be revisited and replaced',
      () async {
    final a = mediaFile('a.mp4', 61);
    mediaFile('b.mp4', 62);
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'a.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Alpha (2000).mp4',
          method: 'search',
          confidence: 'confirm'),
      'b.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Beta (2001).mp4',
          method: 'search',
          confidence: 'confirm'),
    });
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Carousel',
      workDir: dirIn('work-car'),
      configDir: dirIn('config-car'),
    );
    while (!session.reviewingMatches) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    // Both cards queued during the scan; answered one at a time.
    expect(session.confirmables.length, 2);
    expect(session.pendingConfirm!.path, a.path);
    session.confirmAccept();
    expect(session.pendingConfirm!.path, endsWith('b.mp4'));
    // Back/forward navigation reaches the answered card.
    session.confirmPrevious();
    expect(session.pendingConfirm!.path, a.path);
    expect(session.pendingConfirm!.decided, isTrue);
    session.confirmNext();
    session.confirmAccept();
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(session.stage, BatchStage.review);
    expect(session.readyCount, 2);

    // Reopen the first decision from the summary and change it: the
    // manifest record is replaced, not duplicated.
    expect(session.canReopen(a.path), isTrue);
    session.reopenConfirmForSource(a.path);
    expect(session.stage, BatchStage.preparing);
    expect(session.pendingConfirm!.path, a.path);
    session.confirmSkip();
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(session.stage, BatchStage.review);
    expect(session.readyCount, 1);
    expect(session.skippedCount, 1);
    expect(session.entries.length, 2);
  });

  test('auto-accepted match gets a decided, reopenable card', () async {
    final auto = mediaFile('quiet.mp4', 69);
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'quiet.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Quiet Movie (1999).mp4',
          method: 'tags',
          confidence: 'high',
          note: 'Quiet Movie (1999)'),
    });
    await session.startPrepare(
      api: api(),
      paths: [auto.path],
      listName: 'Quiet',
      workDir: dirIn('work-quiet'),
      configDir: dirIn('config-quiet'),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    // Straight to the summary — the flow never paused…
    expect(session.stage, BatchStage.review);
    expect(session.readyCount, 1);
    // …but the match is inspectable and replaceable, not silent.
    final card = session.confirmables.single as BatchConfirm;
    expect(card.decided, isTrue);
    expect(session.canReopen(auto.path), isTrue);
    session.reopenConfirmForSource(auto.path);
    expect(session.pendingConfirm!.outcome.name, 'Quiet Movie (1999).mp4');
    session.confirmSkip();
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(session.stage, BatchStage.review);
    expect(session.readyCount, 0);
    expect(session.skippedCount, 1);
    expect(session.entries.length, 1);
  });

  test('done: batch auto-adds to the chosen list and seeds local '
      'metadata from its own bundle', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    mediaFile('home-movie.mp4', 63);
    final addr = 'ee' * 32;
    fake.uploadResult = {
      'address': addr,
      'size': 64,
      'chunks': 3,
      'cost_atto': '1000',
      'gas_wei': '1',
    };
    fake.datamaps[addr] = [8, 8, 8];
    final session = BatchUploadSession.instance;
    session.matchOverride = scriptedMatcher({});
    session.probeOverride = (path) async => null;
    var manualSent = false;
    session.addListener(() {
      final c = session.pendingConfirm;
      if (c != null && !manualSent) {
        manualSent = true;
        session.confirmManual(cli.Sidecar(
          type: 'video',
          title: 'Garden Party',
          year: 2021,
          description: 'Backyard afternoon.',
        ));
      }
    });
    await session.startPrepare(
      api: api(),
      paths: [tempDir.path],
      listName: 'Family',
      workDir: dirIn('work-seed'),
      configDir: dirIn('config-seed'),
    );
    while (session.stage != BatchStage.review) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await session.startUpload();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    // Auto-added to the setup page's list — the done page reports it.
    expect(session.autoAddedList, 'Family');
    expect(session.autoAddedCount, 1);
    final lists = await LibraryStore.load();
    final family = lists.singleWhere((l) => l.title == 'Family');
    expect(family.entries.single.name, 'Garden Party (2021).mp4');
    expect(family.entries.single.address, addr);

    // The manual-entry details reached the LOCAL metadata cache (the
    // old bug: they only travelled in the bundle).
    final row = await metadataRowFor('movie:garden party:2021');
    expect(row, isNotNull);
    expect(row!.userEdited, isTrue);
    expect(row.title, 'Garden Party');
    expect(row.overview, 'Backyard afternoon.');
  });

  test('quality tiers: a video entry expands into per-tier encodes, '
      'manifest rows, bundle members and library versions', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final vid = mediaFile('show-tape.mkv', 64);
    final addr1 = 'a1' * 32, addr2 = 'b2' * 32;
    fake.uploadResults = [
      {
        'address': addr1,
        'size': 32,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
      {
        'address': addr2,
        'size': 32,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
    ];
    fake.datamaps[addr1] = [1, 1];
    fake.datamaps[addr2] = [2, 2];

    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'show-tape.mkv': cli.MatchOutcome(
        type: 'video',
        name: 'Show Tape (1999).mkv',
        ids: {'imdb': 'tt0000001'},
        method: 'tags',
        confidence: 'high',
      ),
    });
    final ffmpeg = _FakeFfmpeg({
      'show-tape.mkv': const MediaProbe(
        hasVideo: true,
        width: 1280,
        height: 720,
        videoCodec: 'hevc',
        pixelFormat: 'yuv420p10le',
        hasAudio: true,
        audioCodec: 'eac3',
        container: 'matroska,webm',
        durationSeconds: 60,
      ),
    });
    await session.startPrepare(
      api: api(),
      paths: [vid.path],
      listName: 'Tapes',
      workDir: dirIn('work-tiers'),
      configDir: dirIn('config-tiers'),
      ffmpeg: ffmpeg,
    );
    while (session.stage == BatchStage.preparing ||
        session.tiers.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // 720p HEVC source: Medium + Low offered and default-ticked,
    // Original offered but unticked (not universal).
    expect(session.readyVideoEntries.length, 1);
    expect(session.tiers, {PublishTier.medium, PublishTier.low});
    expect(session.plannedUploadCount, 2);

    await session.startUpload();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // Two encodes, two uploads, two manifest rows under tier names.
    expect(ffmpeg.encodes, [
      'Show Tape (1999) [720p].mp4',
      'Show Tape (1999) [480p].mp4',
    ]);
    final names = [
      for (final e in session.entries)
        if (e.status == 'uploaded') e.name,
    ];
    expect(names, [
      'Show Tape (1999) [720p].mp4',
      'Show Tape (1999) [480p].mp4',
    ]);
    expect(session.videoInfoByName['Show Tape (1999) [720p].mp4'],
        '720p H.264');
    // Both versions land in the auto-added list and the bundle.
    final lists = await LibraryStore.load();
    final tapes = lists.singleWhere((l) => l.title == 'Tapes');
    expect(tapes.entries.length, 2);
    expect(tapes.entries.first.videoInfo, '720p H.264');
    final parsed = parseBundle(
        Uint8List.fromList(File(session.bundlePath!).readAsBytesSync()));
    expect(parsed.datamapMembers.keys, containsAll([
      'Show Tape (1999) [720p].mp4.datamap',
      'Show Tape (1999) [480p].mp4.datamap',
    ]));
    // The ledger carries one row per output (content-hash of each).
    final ledger = File('${tempDir.path}/config-tiers/ledger.jsonl');
    expect(ledger.readAsLinesSync().length, 2);
  });

  test('no usable ffmpeg (the Android case): a present-but-unavailable '
      'service plans no tiers — the video uploads once, as the original '
      'file', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final vid = mediaFile('phone-clip.mkv', 66);
    final addr = 'c3' * 32;
    fake.uploadResults = [
      {
        'address': addr,
        'size': 64,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
    ];
    fake.datamaps[addr] = [3, 3];

    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'phone-clip.mkv': cli.MatchOutcome(
        type: 'video',
        name: 'Phone Clip (2026).mkv',
        ids: {'imdb': 'tt0000002'},
        method: 'tags',
        confidence: 'high',
      ),
    });
    // Android ships no ffmpeg: the session still gets a REAL service
    // object, just one whose `available` is false — the degrade must
    // not depend on the ffmpeg param being null.
    await session.startPrepare(
      api: api(),
      paths: [vid.path],
      listName: 'Clips',
      workDir: dirIn('work-android'),
      configDir: dirIn('config-android'),
      ffmpeg: _NoFfmpeg(),
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // No probes → nothing for the QUALITY section, one as-is upload.
    expect(session.readyVideoEntries, isEmpty);
    expect(session.offeredTiers, isEmpty);
    expect(session.plannedUploadCount, 1);

    await session.startUpload();
    while (session.stage != BatchStage.done) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // One upload under the matched name — the original file, no tier
    // outputs.
    final uploaded = [
      for (final e in session.entries)
        if (e.status == 'uploaded') e,
    ];
    expect(uploaded.length, 1);
    expect(uploaded.single.name, 'Phone Clip (2026).mkv');
    expect(uploaded.single.address, addr);
    expect(
        File('${tempDir.path}/config-android/ledger.jsonl')
            .readAsLinesSync()
            .length,
        1);
  });

  test('needs-attention resume: a second pass over the same work dir '
      're-matches and replaces the entry', () async {
    final file = mediaFile('lost.mp4', 65);
    final config = dirIn('config-att');
    final work = dirIn('work-att');
    var session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({});
    session.addListener(() {
      if (session.pendingConfirm != null) session.confirmReject();
    });
    await session.startPrepare(
      api: api(),
      paths: [file.path],
      listName: 'Lost Batch',
      workDir: work,
      configDir: config,
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(session.attentionCount, 1);

    // The manifest on disk is what the attention scan reads.
    final batches = await scanAttentionBatches(Directory(tempDir.path));
    expect(batches.length, 1);
    expect(batches.single.listName, 'Lost Batch');
    expect(batches.single.sources, [file.path]);

    // Second pass (the Review button): the file re-matches and its
    // needs-attention row is replaced by the ready one.
    BatchUploadSession.resetForTesting();
    session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'lost.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Found (2002).mp4',
          method: 'search',
          confidence: 'confirm'),
    });
    session.addListener(() {
      if (session.pendingConfirm != null) session.confirmAccept();
    });
    await session.startPrepare(
      api: api(),
      paths: batches.single.sources,
      listName: batches.single.listName,
      workDir: batches.single.workDir,
      configDir: config,
    );
    while (session.stage == BatchStage.preparing) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(session.entries.length, 1);
    expect(session.entries.single.status, 'ready');
    expect(session.entries.single.name, 'Found (2002).mp4');
  });

  testWidgets('earlier-batches card refreshes when the session returns '
      'to setup', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final file = mediaFile('mystery.mp4', 68);
    final root = dirIn('batch_uploads');
    final old = Directory('${root.path}/old-batch')..createSync();
    File('${old.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Old Batch"
entries:
  - source: "${file.path}"
    status: "needs-attention"
''');
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({
      'mystery.mp4': cli.MatchOutcome(
          type: 'video',
          name: 'Solved (2001).mp4',
          method: 'id',
          confidence: 'high'),
    });
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(
          apiBase: FakeEmbeddedHttp.base,
          batchRootProvider: () async => root),
    ));
    await tester.pumpAndSettle();
    expect(
        find.text('1 file from earlier uploads still needs attention'),
        findsOneWidget);

    // The Review flow re-runs prepare over the batch's own work dir;
    // the file resolves and the batch is closed. Back on the setup
    // page the card must be gone WITHOUT leaving the screen (it used
    // to stay until the screen was reopened).
    await tester.runAsync(() async {
      await session.startPrepare(
        api: api(),
        paths: [file.path],
        listName: 'Old Batch',
        workDir: old,
        configDir: dirIn('config-refresh'),
      );
      while (session.stage == BatchStage.preparing) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      session.clear();
    });
    await tester.pumpAndSettle();
    expect(
        find.textContaining('from earlier uploads still'), findsNothing);
  });

  testWidgets('carousel header: N of M with back/forward arrows',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    mediaFile('one.mp4', 66);
    mediaFile('two.mp4', 67);
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;
    session.matchOverride = scriptedMatcher({});

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(apiBase: FakeEmbeddedHttp.base),
    ));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await session.startPrepare(
        api: api(),
        paths: [tempDir.path],
        listName: 'Two',
        workDir: dirIn('work-carw'),
        configDir: dirIn('config-carw'),
      );
      while (!session.reviewingMatches) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump();
    expect(find.text('Review matches · 1 of 2'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    expect(find.text('Review matches · 2 of 2'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.chevron_left));
    await tester.pump();
    expect(find.text('Review matches · 1 of 2'), findsOneWidget);
  });

  // ── previous-batch isolation and management ──────────────────────────

  test('batchDirName: a fresh slugged dir per start time — new batches '
      'never inherit an old manifest', () {
    expect(batchDirName('Music', now: DateTime(2026, 9, 2, 15, 30)),
        'Music-20260902-153000');
    expect(batchDirName('My uploads', now: DateTime(2026, 9, 2, 15, 30)),
        'My-uploads-20260902-153000');
    expect(batchDirName('', now: DateTime(2026, 1, 1)),
        'batch-20260101-000000');
    expect(batchDirName('Music', now: DateTime(2026, 9, 2, 15, 30)),
        isNot(batchDirName('Music', now: DateTime(2026, 9, 2, 15, 31))));
  });

  test('scanPreviousBatches: every batch with counts; dismiss flips '
      'needs-attention to skipped; delete removes the dir', () async {
    final lost = mediaFile('lost2.mp4', 70);
    final root = dirIn('batch_uploads2');
    final a = Directory('${root.path}/att-batch')..createSync();
    File('${a.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Attention Batch"
created: "2026-09-02T10:00:00"
entries:
  - source: "${lost.path}"
    status: "needs-attention"
  - source: "/gone/missing.mp4"
    status: "needs-attention"
  - source: "${lost.path}"
    status: "uploaded"
    sha256: "aaaa"
''');
    final b = Directory('${root.path}/done-batch')..createSync();
    File('${b.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Done Batch"
created: "2026-09-01T10:00:00"
entries:
  - source: "${lost.path}"
    status: "uploaded"
    sha256: "cccc"
  - source: "/other/deduped.mp4"
    status: "already-uploaded"
    sha256: "dddd"
  - source: "/other/skipped.mp4"
    status: "skipped"
    sha256: "eeee"
''');

    final batches = await scanPreviousBatches(root);
    expect([for (final x in batches) x.listName],
        ['Attention Batch', 'Done Batch']); // newest first
    final att = batches.first;
    expect(att.counts,
        {'needs-attention': 2, 'uploaded': 1});
    // Only files still on disk are reviewable.
    expect(att.attentionSources, [lost.path]);
    expect(att.interrupted, isFalse);
    expect(att.finished, isFalse);
    expect(att.uploadedShas, ['aaaa']);
    // Deduped rows count as this batch's uploads too; skipped don't.
    expect(batches.last.uploadedShas, ['cccc', 'dddd']);
    // Every entry uploaded/skipped and nothing to resume = finished —
    // the setup page hides these behind the Show toggle.
    expect(batches.last.needsAttention, isFalse);
    expect(batches.last.interrupted, isFalse);
    expect(batches.last.finished, isTrue);

    // Dismiss: the manifest's needs-attention rows flip to skipped, so
    // the attention scan stops surfacing the batch.
    dismissBatch(att);
    expect(await scanAttentionBatches(root), isEmpty);
    final rescanned = await scanPreviousBatches(root);
    expect(rescanned.first.counts,
        {'skipped': 2, 'uploaded': 1});
    expect(rescanned.first.finished, isTrue);

    // Delete: the whole work dir goes.
    deleteBatch(rescanned.first);
    expect(a.existsSync(), isFalse);
    expect([for (final x in await scanPreviousBatches(root)) x.listName],
        ['Done Batch']);

    // Forget: the opt-in drops exactly this batch's hashes from the
    // shared ledger — other batches' rows survive.
    final config = dirIn('config-forget');
    File('${config.path}/ledger.jsonl').writeAsStringSync('''
{"sha256":"cccc","name":"C.mp4","size_bytes":1,"date":"d"}
{"sha256":"dddd","name":"D.mp4","size_bytes":2,"date":"d"}
{"sha256":"ffff","name":"Other.mp4","size_bytes":3,"date":"d"}
''');
    final done = (await scanPreviousBatches(root)).single;
    expect(forgetUploads(done, configDir: config), 2);
    final ledger = cli.Ledger.load(File('${config.path}/ledger.jsonl'));
    expect(ledger.lookup('cccc'), isNull);
    expect(ledger.lookup('dddd'), isNull);
    expect(ledger.lookup('ffff')!.name, 'Other.mp4');
  });

  test('resumeBatch: an interrupted upload continues where it stopped — '
      'uploaded entries kept, failed retried, missing sources fail '
      'cleanly', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final readyFile = mediaFile('resume-ready.mp4', 80);
    final failedFile = mediaFile('resume-failed.mp4', 81);
    final work = dirIn('work-resume');
    Directory('${work.path}/datamaps').createSync();
    final doneMap = File('${work.path}/datamaps/Done (2001).mp4.datamap')
      ..writeAsBytesSync([7, 7, 7]);
    final addrDone = 'aa' * 32, addrB = 'bb' * 32, addrC = 'cc' * 32;
    File('${work.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Cut Short"
created: "2026-09-02T10:00:00"
entries:
  - source: "/gone/done-source.mp4"
    status: "uploaded"
    name: "Done (2001).mp4"
    address: "$addrDone"
    datamap: "${doneMap.path}"
  - source: "${readyFile.path}"
    status: "ready"
    name: "Ready (2002).mp4"
    size_bytes: 64
  - source: "${failedFile.path}"
    status: "failed"
    name: "Failed (2003).mp4"
    error: "upload died mid-flight"
  - source: "/gone/vanished.mp4"
    status: "ready"
    name: "Vanished (2004).mp4"
''');
    fake.uploadResults = [
      {
        'address': addrB,
        'size': 64,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
      {
        'address': addrC,
        'size': 64,
        'chunks': 3,
        'cost_atto': '1000',
        'gas_wei': '1',
      },
    ];
    fake.datamaps[addrB] = [1];
    fake.datamaps[addrC] = [2];

    final session = BatchUploadSession.instance;
    await session.resumeBatch(
        api: api(), workDir: work, configDir: dirIn('config-resume'));
    expect(session.stage, BatchStage.review);
    expect(session.uploadedCount, 1);
    expect(session.readyCount, 2); // still-ready + the flipped failure
    expect(session.failedCount, 1); // its source file is gone

    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(session.stage, BatchStage.done);
    expect(session.uploadedCount, 3);
    expect(session.failedCount, 1);
    // Everything on the network — the earlier upload too — lands in
    // the batch's list and bundle.
    expect(session.autoAddedList, 'Cut Short');
    expect(session.autoAddedCount, 3);
    final parsed = parseBundle(
        Uint8List.fromList(File(session.bundlePath!).readAsBytesSync()));
    expect(
        parsed.datamapMembers.keys,
        containsAll([
          'Done (2001).mp4.datamap',
          'Ready (2002).mp4.datamap',
          'Failed (2003).mp4.datamap',
        ]));
  });

  test('resumeBatch: tier-expansion siblings collapse and already-'
      'uploaded outputs are never planned again', () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final video = mediaFile('resume-video.mp4', 82);
    final work = dirIn('work-resume2');
    final addr = 'dd' * 32;
    // Interrupted after the 480p tier uploaded: the manifest still
    // holds the source row AND its sibling, both ready.
    File('${work.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Tiered"
created: "2026-09-02T10:00:00"
entries:
  - source: "${video.path}"
    status: "ready"
    name: "Movie (2000) [480p].mp4"
  - source: "${video.path}"
    status: "ready"
    name: "Movie (2000) [360p].mp4"
  - source: "${video.path}"
    status: "uploaded"
    name: "Movie (2000) [480p].mp4"
    address: "$addr"
''');
    final session = BatchUploadSession.instance;
    await session.resumeBatch(
        api: api(), workDir: work, configDir: dirIn('config-resume2'));
    // One ready row per source survives the collapse.
    expect(session.readyCount, 1);
    expect(session.uploadedCount, 1);
    // Its name is a tier output already on the network — startUpload
    // must not pay for it again (no ffmpeg here, so no re-expansion).
    await session.startUpload();
    while (session.stage == BatchStage.uploading) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(session.stage, BatchStage.done);
    expect(session.uploadedCount, 1);
    expect(session.skippedCount, 1);
  });

  testWidgets('previous-uploads card: finished batches are swept on '
      'sight, interrupted ones offer Continue, Dismiss retires and '
      'sweeps a batch, Delete (after confirm) removes its records',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final lost = mediaFile('lost3.mp4', 71);
    final root = dirIn('batch_uploads3');
    final cut = Directory('${root.path}/cut-batch')..createSync();
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Half Way"
created: "2026-09-02T11:00:00"
entries:
  - source: "${lost.path}"
    status: "ready"
    name: "Half (2001).mp4"
  - source: "${lost.path}"
    status: "uploaded"
    name: "Other (2002).mp4"
    sha256: "aa11"
''');
    final config = dirIn('config-prevcard');
    File('${config.path}/ledger.jsonl').writeAsStringSync('''
{"sha256":"aa11","name":"Other (2002).mp4","size_bytes":1,"date":"d"}
{"sha256":"keep","name":"Elsewhere.mp4","size_bytes":2,"date":"d"}
''');
    final a = Directory('${root.path}/att-batch')..createSync();
    File('${a.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Needs Eyes"
created: "2026-09-02T10:00:00"
entries:
  - source: "${lost.path}"
    status: "needs-attention"
''');
    final b = Directory('${root.path}/done-batch')..createSync();
    File('${b.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "All Done"
created: "2026-09-01T10:00:00"
entries:
  - source: "${lost.path}"
    status: "uploaded"
''');
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: BatchUploadScreen(
          apiBase: FakeEmbeddedHttp.base,
          configDir: config,
          batchRootProvider: () async => root),
    ));
    await tester.pumpAndSettle();
    expect(
        find.text('1 file from earlier uploads still needs attention'),
        findsOneWidget);
    // The interrupted batch offers Continue; the attention one Review.
    expect(find.textContaining('Half Way'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);
    expect(find.textContaining('Needs Eyes'), findsOneWidget);
    expect(find.text('1 uploaded · 1 ready'), findsOneWidget);
    // The fully finished batch was swept on sight — row AND records
    // gone, no kept-records pile.
    expect(find.textContaining('All Done'), findsNothing);
    expect(b.existsSync(), isFalse);
    expect(find.text('Show'), findsNothing);
    expect(find.textContaining('kept as upload records'), findsNothing);

    // A batch with no recorded content hashes (Needs Eyes' manifest
    // predates them) never offers the forget opt-in — nothing to
    // forget. Rows sort newest first, so its delete button is last.
    await tester.tap(find.byTooltip('Delete batch').last);
    await tester.pumpAndSettle();
    expect(find.text('Delete this batch\'s records?'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    // Dismiss gives up on the attention batch — nothing left to do, so
    // the reload sweeps its records too.
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.textContaining('from earlier uploads still'),
        findsNothing);
    expect(find.text('Previous uploads'), findsOneWidget);
    expect(find.textContaining('Needs Eyes'), findsNothing);
    expect(a.existsSync(), isFalse);

    // Delete the interrupted batch — confirm dialog, then gone. Only
    // the batch's records go: library entries stay put. Its one
    // uploaded entry offers the forget opt-in; ticking it drops that
    // hash from the shared ledger while other rows survive.
    await tester.tap(find.byTooltip('Delete batch'));
    await tester.pumpAndSettle();
    expect(find.text('Delete this batch\'s records?'), findsOneWidget);
    expect(find.text('Also forget this upload'), findsOneWidget);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(cut.existsSync(), isFalse);
    expect(find.textContaining('Half Way'), findsNothing);
    // Nothing left — the whole card is gone.
    expect(find.text('Previous uploads'), findsNothing);
    final ledger =
        cli.Ledger.load(File('${config.path}/ledger.jsonl'));
    expect(ledger.lookup('aa11'), isNull);
    expect(ledger.lookup('keep')!.name, 'Elsewhere.mp4');
  });

  test('clear() sweeps a fully successful done batch\'s whole work '
      'dir; a batch with failures keeps its records', () {
    final session = BatchUploadSession.instance;
    final work = dirIn('work-sweep');
    final mf = File('${work.path}/watchit-manifest.yaml')
      ..writeAsStringSync('''
version: 1
list_name: "Done"
entries:
  - source: "/x/a.mp4"
    status: "uploaded"
''');
    session.manifest = cli.Manifest.load(mf);
    session.workDir = work;
    session.stage = BatchStage.done;
    session.clear();
    expect(work.existsSync(), isFalse);
    expect(session.stage, BatchStage.idle);

    // A failure keeps the work dir — it is the resume/retry state.
    final work2 = dirIn('work-keep');
    final mf2 = File('${work2.path}/watchit-manifest.yaml')
      ..writeAsStringSync('''
version: 1
list_name: "Partial"
entries:
  - source: "/x/a.mp4"
    status: "uploaded"
  - source: "/x/b.mp4"
    status: "failed"
''');
    session.manifest = cli.Manifest.load(mf2);
    session.workDir = work2;
    session.stage = BatchStage.done;
    session.clear();
    expect(work2.existsSync(), isTrue);
  });

  test('deleteFinishedBatches sweeps only finished batches (honouring '
      'keepPath); scanInterruptedBatches lists the cut-short ones',
      () async {
    final src = mediaFile('sweep-src.mp4', 77);
    final root = dirIn('root-sweep');
    Directory seed(String name, String status, {String? source}) {
      final d = Directory('${root.path}/$name')..createSync();
      File('${d.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "$name"
created: "2026-09-02T0$name"
entries:
  - source: "${source ?? src.path}"
    status: "$status"
''');
      return d;
    }

    final finished = seed('1', 'uploaded');
    final interrupted = seed('2', 'ready');
    final attention = seed('3', 'needs-attention');
    // Attention/ready rows whose source is gone are nothing to do —
    // the batch counts finished and sweeps too.
    final stale = seed('4', 'ready', source: '${root.path}/gone.mp4');
    final kept = seed('5', 'uploaded');

    expect(await deleteFinishedBatches(root, keepPath: kept.path), 2);
    expect(finished.existsSync(), isFalse);
    expect(stale.existsSync(), isFalse);
    expect(interrupted.existsSync(), isTrue);
    expect(attention.existsSync(), isTrue);
    expect(kept.existsSync(), isTrue);

    expect([
      for (final b in await scanInterruptedBatches(root)) b.listName
    ], ['2']);
  });

  testWidgets('startup resume prompt: sweeps finished records, offers '
      'the cut-short batch, Continue reopens it at its review page',
      (tester) async {
    resetBatchResumeOffer();
    final lost = mediaFile('resume-lost.mp4', 91);
    final root = dirIn('root-prompt');
    final cut = Directory('${root.path}/cut')..createSync();
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Road Trip"
created: "2026-09-02T12:00:00"
entries:
  - source: "${lost.path}"
    status: "ready"
    name: "Waiting (2001).mp4"
  - source: "${lost.path}"
    status: "uploaded"
    name: "Done (2000).mp4"
    address: "${'ee' * 32}"
''');
    final done = Directory('${root.path}/done')..createSync();
    File('${done.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Old Records"
entries:
  - source: "${lost.path}"
    status: "uploaded"
''');
    batchResumeRootOverride = () async => root;
    addTearDown(() => batchResumeRootOverride = null);
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final session = BatchUploadSession.instance;
    session.probeOverride = (path) async => null;

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(configDir: dirIn('config-prompt')),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Finish an interrupted upload?'), findsOneWidget);
    expect(find.textContaining('"Road Trip" was cut short'),
        findsOneWidget);
    expect(find.textContaining('never paid for twice'), findsOneWidget);
    // The startup pass swept the finished batch's records.
    expect(done.existsSync(), isFalse);

    await tester.tap(find.text('Continue upload'));
    await tester.pumpAndSettle();
    expect(find.byType(BatchUploadScreen), findsOneWidget);
    expect(session.stage, BatchStage.review);
    expect(session.uploadedCount, 1);
    expect(session.readyCount, 1);
  });

  testWidgets('startup resume prompt: several cut-short batches open '
      'the management list, Not now leaves them, offered once per '
      'launch', (tester) async {
    resetBatchResumeOffer();
    final lost = mediaFile('resume-lost2.mp4', 92);
    final root = dirIn('root-prompt2');
    for (final name in ['one', 'two']) {
      final d = Directory('${root.path}/$name')..createSync();
      File('${d.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Batch $name"
entries:
  - source: "${lost.path}"
    status: "ready"
''');
    }
    batchResumeRootOverride = () async => root;
    addTearDown(() => batchResumeRootOverride = null);
    final config = dirIn('config-prompt2');

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('h1'), configDir: config),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 upload batches were cut short'),
        findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.byType(BatchUploadScreen), findsNothing);
    expect(Directory('${root.path}/one').existsSync(), isTrue);

    // Once per launch: a second home build must not re-prompt.
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('h2'), configDir: config),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Finish an interrupted upload?'), findsNothing);

    // Re-armed (next launch): Continue with several waiting opens the
    // batch screen's management list instead of resuming one blindly.
    resetBatchResumeOffer();
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('h3'), configDir: config),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue upload'));
    await tester.pumpAndSettle();
    expect(find.byType(BatchUploadScreen), findsOneWidget);
    expect(find.text('Continue'), findsNWidgets(2));
    expect(BatchUploadSession.instance.idle, isTrue);
  });

  test('cancelInterruptedBatch: drops what was waiting, keeps what '
      'already uploaded in the batch\'s list, removes the records',
      () async {
    final waiting = mediaFile('cancel-waiting.mp4', 51);
    final done = mediaFile('cancel-done.mp4', 52);
    final root = dirIn('root-cancel');
    final cut = Directory('${root.path}/cut')..createSync();
    final maps = Directory('${cut.path}/datamaps')..createSync();
    final map = File('${maps.path}/Done (2000).mp4.datamap')
      ..writeAsBytesSync([1, 2, 3]);
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Road Trip"
created: "2026-09-02T12:00:00"
entries:
  - source: "${done.path}"
    status: "uploaded"
    name: "Done (2000).mp4"
    address: "${'ee' * 32}"
    datamap: "${map.path}"
    size_bytes: 64
  - source: "${waiting.path}"
    status: "ready"
    name: "Waiting (2001).mp4"
  - source: "${waiting.path}"
    status: "failed"
    name: "Broke (2002).mp4"
''');
    final batch = (await scanInterruptedBatches(root)).single;
    expect(batch.resumableSources, hasLength(2));

    final result = await cancelInterruptedBatch(batch);
    expect(result.kept, 1);
    expect(result.list, 'Road Trip');
    expect(cut.existsSync(), isFalse, reason: 'records are gone');
    expect(await scanInterruptedBatches(root), isEmpty);
    // The paid-for upload is in the library; the waiting files are not.
    final lists = await LibraryStore.load();
    final trip = lists.singleWhere((l) => l.title == 'Road Trip');
    expect([for (final e in trip.entries) e.name], ['Done (2000).mp4']);
    expect(trip.entries.single.address, 'ee' * 32);
    // The live session was never touched.
    expect(BatchUploadSession.instance.idle, isTrue);
    // Source files are the user's — untouched.
    expect(waiting.existsSync(), isTrue);
  });

  testWidgets('startup resume prompt: Cancel upload asks first, Keep it '
      'leaves the batch, confirming removes it for good',
      (tester) async {
    resetBatchResumeOffer();
    final lost = mediaFile('resume-cancel.mp4', 93);
    final root = dirIn('root-prompt-cancel');
    final cut = Directory('${root.path}/cut')..createSync();
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Road Trip"
created: "2026-09-02T12:00:00"
entries:
  - source: "${lost.path}"
    status: "ready"
    name: "Waiting (2001).mp4"
''');
    batchResumeRootOverride = () async => root;
    addTearDown(() => batchResumeRootOverride = null);
    final config = dirIn('config-prompt-cancel');

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('c1'), configDir: config),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Finish an interrupted upload?'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);
    expect(find.text('Continue upload'), findsOneWidget);

    await tester.tap(find.text('Cancel upload'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this upload?'), findsOneWidget);
    expect(
        find.textContaining(
            'The 1 file still waiting in "Road Trip" will not be uploaded'),
        findsOneWidget);
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    await tester.tap(find.text('Keep it'));
    await tester.pumpAndSettle();
    expect(cut.existsSync(), isTrue, reason: 'Keep it changes nothing');
    expect(find.byType(BatchUploadScreen), findsNothing);

    // Next launch: still offered — and this time cancelled for real.
    resetBatchResumeOffer();
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('c2'), configDir: config),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel upload'));
    await tester.pumpAndSettle();
    expect(cut.existsSync(), isFalse);
    expect(find.text('Upload cancelled.'), findsOneWidget);
    expect(find.byType(BatchUploadScreen), findsNothing);
    expect(lost.existsSync(), isTrue, reason: 'the file itself stays');

    // And the launch after that has nothing to ask about.
    resetBatchResumeOffer();
    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(key: const ValueKey('c3'), configDir: config),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Finish an interrupted upload?'), findsNothing);
  });

  test('the quote: estimating while in flight, costKnown only once it '
      'lands, a failed quote never leaves an old figure standing',
      () async {
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    final src = mediaFile('quote-src.mp4', 61);
    final work = dirIn('work-quote');
    File('${work.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Quotes"
entries:
  - source: "${src.path}"
    status: "ready"
    name: "Quoted (2001).mp4"
    size_bytes: 64
''');
    final session = BatchUploadSession.instance;
    await session.resumeBatch(
        api: api(), workDir: work, configDir: dirIn('config-quote'));
    expect(session.estimating, isFalse);
    expect(session.costKnown, isTrue);
    final first = session.estimatedTotalAtto;
    expect(first, isNotNull);

    // A re-quote (what a quality-tier change triggers): in flight the
    // cost is not "known", even though the old figure is still there.
    final seen = <bool>[];
    void watch() => seen.add(session.costKnown);
    session.addListener(watch);
    final requote = session.refreshEstimate();
    expect(session.estimating, isTrue);
    expect(session.costKnown, isFalse);
    await requote;
    session.removeListener(watch);
    expect(seen.first, isFalse);
    expect(seen.last, isTrue);
    expect(session.estimating, isFalse);

    // A failed quote clears the figure instead of leaving it to pass
    // for the current cost.
    fake.estimateFailure = (502, 'no quotes right now');
    await session.refreshEstimate();
    expect(session.estimating, isFalse);
    expect(session.estimateError, contains('no quotes right now'));
    expect(session.estimatedTotalAtto, isNull);
    expect(session.costKnown, isFalse);

    fake.estimateFailure = null;
    await session.refreshEstimate();
    expect(session.costKnown, isTrue);
    expect(session.estimatedTotalAtto, first);
  });

  testWidgets('review page: Upload stays locked until the quote lands '
      '— a failed quote keeps it locked, Retry unlocks it',
      (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    resetBatchResumeOffer();
    final lost = mediaFile('gate-src.mp4', 94);
    final root = dirIn('root-gate');
    final cut = Directory('${root.path}/cut')..createSync();
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Gate"
created: "2026-09-02T12:00:00"
entries:
  - source: "${lost.path}"
    status: "ready"
    name: "Waiting (2001).mp4"
    size_bytes: 64
''');
    batchResumeRootOverride = () async => root;
    addTearDown(() => batchResumeRootOverride = null);
    fake.wallet = {'configured': true, 'address': '0xabc', 'storage': 'file'};
    fake.estimateFailure = (502, 'no quotes right now');
    BatchUploadSession.instance.probeOverride = (path) async => null;

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(configDir: dirIn('config-gate')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue upload'));
    await tester.pumpAndSettle();
    expect(BatchUploadSession.instance.stage, BatchStage.review);

    FilledButton uploadButton() => tester.widget<FilledButton>(find.ancestor(
        of: find.text('Upload'),
        matching: find.byWidgetPredicate((w) => w is FilledButton)));

    expect(find.textContaining('Estimate failed'), findsOneWidget);
    expect(find.textContaining('Upload stays locked until the cost is known'),
        findsOneWidget);
    // Rights ticked and wallet ready — still locked without a cost.
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(uploadButton().onPressed, isNull);

    fake.estimateFailure = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.textContaining('estimated cost'), findsOneWidget);
    expect(uploadButton().onPressed, isNotNull);
  });

  testWidgets('review page: a wallet that cannot pay is told before the '
      'upload starts — no ETH blocks, short ANT blocks until "Upload '
      'anyway", a topped-up wallet unlocks on "Check again"', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    resetBatchResumeOffer();
    final src = mediaFile('funds-src.mp4', 95);
    final root = dirIn('root-funds');
    final cut = Directory('${root.path}/cut')..createSync();
    File('${cut.path}/watchit-manifest.yaml').writeAsStringSync('''
version: 1
list_name: "Funds"
created: "2026-09-02T12:00:00"
entries:
  - source: "${src.path}"
    status: "ready"
    name: "Short (2001).mp4"
    size_bytes: 64
''');
    batchResumeRootOverride = () async => root;
    addTearDown(() => batchResumeRootOverride = null);
    fake.wallet = {
      'configured': true,
      'address': '0xabc',
      'storage': 'file',
      'kind': 'trezor',
    };
    final richAnt = fake.antAtto;
    final richEth = fake.ethWei;
    addTearDown(() {
      fake.antAtto = richAnt;
      fake.ethWei = richEth;
      fake.allowanceGranted = null;
    });
    fake.antAtto = '1';
    fake.allowanceGranted = false;
    BatchUploadSession.instance.probeOverride = (path) async => null;

    await tester.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: _ResumeHost(configDir: dirIn('config-funds')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue upload'));
    await tester.pumpAndSettle();
    final session = BatchUploadSession.instance;
    expect(session.stage, BatchStage.review);
    expect(session.fundsShortfall, 'ant');

    FilledButton uploadButton() => tester.widget<FilledButton>(find.ancestor(
        of: find.text('Upload'),
        matching: find.byWidgetPredicate((w) => w is FilledButton)));

    // A hardware wallet hears how many confirmations are coming.
    expect(
        find.textContaining('Your Trezor will ask for 2 confirmations'),
        findsOneWidget);

    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    expect(find.textContaining('this upload is estimated at'), findsOneWidget);
    expect(uploadButton().onPressed, isNull);
    await tester.tap(find.text('Upload anyway'));
    await tester.pumpAndSettle();
    expect(uploadButton().onPressed, isNotNull);

    // No ETH for the fee: nothing can be sent, so no override either.
    fake.ethWei = '0';
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(session.fundsShortfall, 'gas');
    expect(find.textContaining('has no ETH'), findsOneWidget);
    expect(find.text('Upload anyway'), findsNothing);
    expect(uploadButton().onPressed, isNull);

    // Topped up: the warning goes and Upload unlocks.
    fake.antAtto = richAnt;
    fake.ethWei = richEth;
    fake.allowanceGranted = true;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(session.fundsShortfall, isNull);
    expect(find.text('Check again'), findsNothing);
    expect(find.textContaining('Your Trezor will ask for 1 confirmation.'),
        findsOneWidget);
    expect(uploadButton().onPressed, isNotNull);
  });

  test('trezorConfirmationsLine counts payments and the one-time allowance',
      () {
    expect(trezorConfirmationsLine(1, true),
        'Your Trezor will ask for 1 confirmation.');
    expect(trezorConfirmationsLine(1, false),
        startsWith('Your Trezor will ask for 2 confirmations — a one-time'));
    expect(trezorConfirmationsLine(3, true),
        'Your Trezor will ask for about 3 confirmations — one per payment.');
    expect(trezorConfirmationsLine(1, null),
        contains('1 confirmation, plus one more the first time'));
  });
}
