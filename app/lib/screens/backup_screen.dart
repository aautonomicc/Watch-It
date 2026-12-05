import 'package:flutter/material.dart';

import '../services/app_settings.dart';
import '../services/backup.dart';
import '../services/backup_follow.dart';
import '../services/my_watch_api.dart';
import '../theme/tokens.dart';
import 'wallet_screen.dart';
import '../widgets/copyable_error.dart';

/// Settings → Backup: the seed-phrase backup. Everything W@tch knows —
/// lists, watch points, profiles, edits, artwork, the data maps that
/// make entries playable — backed up to Autonomi under keys derived
/// from the upload wallet, restorable anywhere from its 12 words.
class BackupScreen extends StatefulWidget {
  const BackupScreen({super.key, this.service, this.myWatchApi});

  /// Test overrides.
  final BackupService? service;
  final MyWatchApi? myWatchApi;

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  BackupService get _service => widget.service ?? BackupService.instance;

  BackupStatus? _status;
  String? _error;

  /// The running job's latest polled state, while one runs from here.
  BackupJob? _progress;

  /// A newer backup from another device is being merged in before the
  /// backup that was asked for.
  bool _merging = false;
  bool _busy = false;
  bool _auto = false;

  /// Linked devices exist that follow this device's backups — drives
  /// the turn-on-auto-backup nudge (pointer followers go stale between
  /// manual backups).
  bool _hasFollowers = false;
  bool _nudgeDismissed = true;

  @override
  void initState() {
    super.initState();
    _reload();
    AppSettings.backupAuto().then((v) {
      if (mounted) setState(() => _auto = v);
    });
    AppSettings.backupAutoNudgeDismissed().then((v) {
      if (mounted) setState(() => _nudgeDismissed = v);
    });
    _loadFollowers();
  }

  Future<void> _loadFollowers() async {
    try {
      final s = await (widget.myWatchApi ?? MyWatchApi()).status();
      if (mounted) {
        setState(() => _hasFollowers =
            s.linked && s.devices.any((d) => !d.isSelf));
      }
    } catch (_) {
      // No link state — the nudge just stays hidden.
    }
  }

  Future<void> _reload() async {
    setState(() {
      _status = null;
      _error = null;
    });
    try {
      final status = await _service.status();
      if (mounted) setState(() => _status = status);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _backUpNow() async {
    final t = WiTokens.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Back up now?'),
        content: Text(
          'Your library, watch points, profiles, edits and artwork are '
          'encrypted and stored on Autonomi, paid from the upload '
          'wallet. The first backup uploads everything; later backups '
          'only pay for what changed.\n\n'
          'Anyone with this wallet\'s 12 words can read the backup — '
          'they are the key.'
          '${(_status?.hardware ?? false) ? kTrezorBackupConfirmations : ''}',
          style: TextStyle(color: t.bone, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Back up'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    setState(() {
      _busy = true;
      _progress = null;
    });
    try {
      BackupRunSummary summary;
      try {
        summary = await _runBackup(force: false);
      } on BackupMergeException catch (e) {
        if (!mounted) return;
        setState(() => _merging = false);
        final anyway = await showDialog<bool>(
          context: navigator.context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('A newer backup was not merged'),
            content: SingleChildScrollView(
              child: Text(
                '$e\n\n'
                'Nothing was backed up. You can try again later. If you '
                'back up anyway, anything that only the other device\'s '
                'backup holds will not be in the newest backup (it stays '
                'on that device and returns with its next backup).',
                style: TextStyle(color: t.bone, fontSize: 14),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Back up anyway'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Not now'),
              ),
            ],
          ),
        );
        if (anyway != true || !mounted) return;
        summary = await _runBackup(force: true);
      }
      if (!mounted) return;
      final merged = summary.merged;
      final backedUp = summary.uploaded == 0
          ? 'Backup up to date — nothing had changed.'
          : 'Backed up — ${summary.uploaded} of ${summary.objects} '
              'object(s) uploaded.';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: Duration(seconds: merged == null ? 4 : 10),
        content: Text(merged == null
            ? backedUp
            : 'A newer backup from another device was merged in first '
                '(${merged.entriesAdded} list entries added). $backedUp'),
      ));
    } catch (e) {
      // A dialog, not a snackbar: a backup can run for minutes, and the
      // reason it stopped must still be there when the user comes back.
      await showErrorDialog(navigator, title: 'Backup failed', message: '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _merging = false;
          _progress = null;
        });
        await _reload();
      }
    }
  }

  Future<BackupRunSummary> _runBackup({required bool force}) =>
      _service.runBackup(
        force: force,
        onMerging: () {
          if (mounted) setState(() => _merging = true);
        },
        onProgress: (job) {
          if (mounted) {
            setState(() {
              _progress = job;
              if (job.kind == 'backup') _merging = false;
            });
          }
        },
      );

  Future<void> _restore() async {
    final t = WiTokens.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore from backup?'),
        content: Text(
          'The backup made with this wallet is fetched from Autonomi '
          'and merged into this device — nothing here is deleted, and '
          'anything newer on this device wins.',
          style: TextStyle(color: t.bone, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    setState(() {
      _busy = true;
      _progress = null;
    });
    try {
      final summary = await _service.restore(
        onProgress: (job) {
          if (mounted) setState(() => _progress = job);
        },
      );
      if (!mounted) return;
      final parts = <String>[
        if (summary.entriesAdded > 0) '${summary.entriesAdded} entries',
        if (summary.watchApplied > 0)
          '${summary.watchApplied} watch point(s)',
        if (summary.profilesChanged > 0)
          '${summary.profilesChanged} profile(s)',
        if (summary.detailsApplied + summary.tmdbApplied > 0)
          '${summary.detailsApplied + summary.tmdbApplied} detail(s)',
        if (summary.artInstalled > 0) '${summary.artInstalled} artwork file(s)',
      ];
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restore finished'),
          content: Text(
            [
              parts.isEmpty
                  ? 'Everything in the backup was already on this device.'
                  : 'Restored ${parts.join(', ')}.',
              if (summary.legacy)
                'This backup was made by an older W@tch. Everything restored '
                    'fine — your next backup starts a fresh line under the '
                    'upgraded backup keys, so it uploads everything once.',
              for (final p in summary.problems) p,
            ].join('\n\n'),
            style: TextStyle(color: t.bone, fontSize: 14),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ],
        ),
      );
    } catch (e) {
      // A dialog, not a snackbar: a backup can run for minutes, and the
      // reason it stopped must still be there when the user comes back.
      await showErrorDialog(navigator, title: 'Restore failed', message: '$e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
        await _reload();
      }
    }
  }

  /// The phase-2 follower card (wallet-less devices): whether a linked
  /// device has shared its backup read keys, when this device last
  /// caught up from the backup, and a manual check button.
  Widget _followerCard(WiTokens t) {
    String ago(int ms) {
      final mins =
          (DateTime.now().millisecondsSinceEpoch - ms) ~/ 60000;
      if (mins < 1) return 'just now';
      if (mins < 60) return '$mins min ago';
      final hours = mins ~/ 60;
      return hours < 48 ? '$hours h ago' : '${hours ~/ 24} days ago';
    }

    return ValueListenableBuilder<BackupFollowStatus>(
      valueListenable: BackupFollowService.status,
      builder: (context, follow, _) {
        if (!follow.following) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              'When a device linked over My W@tch backs up with its '
              'wallet, this device receives the backup\'s read keys '
              'automatically and catches up from it — nothing to set '
              'up here.',
              style: TextStyle(color: t.ash, fontSize: 12, height: 1.4),
            ),
          );
        }
        final applied = follow.lastAppliedMs;
        final checked = follow.lastCheckMs;
        return Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.cloud_sync_outlined, color: t.accent),
                title: Text('Following a shared backup',
                    style: TextStyle(color: t.bone, fontSize: 15)),
                subtitle: Text(
                  [
                    'A linked device shared its backup keys over '
                        'My W@tch.',
                    if (applied != null)
                      'Last caught up ${ago(applied)}.'
                    else if (checked != null)
                      'Checked ${ago(checked)} — nothing fetched yet.',
                    ?follow.lastSummary,
                  ].join(' '),
                  style: TextStyle(color: t.ash, fontSize: 12, height: 1.4),
                ),
              ),
              // Live stage while a fetch runs — a first-time follow can
              // move a whole library and must not look like nothing is
              // happening (the 2026-10-12 round-trip test's wrinkle).
              if (follow.fetching)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: t.accent),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          follow.firstTime
                              ? 'Recovering the library — '
                                  '${follow.stage ?? '…'}'
                              : 'Catching up — ${follow.stage ?? '…'}',
                          style:
                              TextStyle(color: t.accent, fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
              OutlinedButton.icon(
                icon: const Icon(Icons.refresh),
                label: const Text('Check the backup now'),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final navigator =
                      Navigator.of(context, rootNavigator: true);
                  try {
                    final outcome =
                        await BackupFollowService.instance.checkNow();
                    messenger
                        .showSnackBar(SnackBar(content: Text(outcome)));
                  } catch (e) {
                    await showErrorDialog(navigator,
                        title: 'Check failed', message: '$e');
                  }
                },
              ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );
  }

  /// Shown while this install still carries a backup line recorded under
  /// a PREVIOUS identity (the sign-to-derive update, or a swapped
  /// wallet): the next backup starts fresh and re-uploads everything
  /// once — said up front so the one-time size/cost never reads as a
  /// bug. Disappears by itself after that first backup.
  Widget _freshLineCard(WiTokens t) {
    return Card(
      color: t.ink2,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline,
                size: 18, color: WiTokens.warnAmber),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'This update changed how backup keys derive, so your '
                'next backup starts a fresh line and uploads everything '
                'once — expect it to take longer and cost more than '
                'usual, one time only. After that, backups go back to '
                'paying for changes only. Your earlier backups still '
                'restore from the same 12 words.',
                style: TextStyle(fontSize: 13, color: t.bone, height: 1.4),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The last automatic backup failed. It ran with nobody watching, so
  /// the reason stays here until a backup succeeds or it is dismissed.
  Widget _autoFailureCard(WiTokens t, AutoBackupFailure failure) {
    final hint = fundsHintFor(failure.message);
    final when = DateTime.fromMillisecondsSinceEpoch(failure.ms);
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${when.year}-${two(when.month)}-${two(when.day)} '
        '${two(when.hour)}:${two(when.minute)}';
    return Card(
      color: t.ink2,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 18, color: t.rust),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'The automatic backup on $date failed. Linked '
                    'devices keep following the last backup that '
                    'worked. W@tch tries again by itself; "Back up '
                    'now" tries at once.',
                    style: TextStyle(
                        fontSize: 13, color: t.bone, height: 1.4),
                  ),
                ),
              ],
            ),
            if (hint != null) ...[
              const SizedBox(height: 8),
              Text(hint, style: TextStyle(fontSize: 13, color: t.bone)),
            ],
            const SizedBox(height: 8),
            CopyableErrorText(failure.message),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: BackupFollowService.instance.dismissAutoFailure,
                child: const Text('Dismiss'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One-time nudge once another linked device exists: followers only
  /// ever see this device's LAST backup, so without automatic backups
  /// they go stale between manual ones.
  Widget _autoNudgeCard(WiTokens t) {
    return Card(
      color: t.ink2,
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.notifications_active_outlined,
                    size: 18, color: WiTokens.warnAmber),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Your linked devices follow this device\'s backups '
                    '— but they only see what you back up. Turn on '
                    'automatic backups so they stay current while '
                    'apart.',
                    style: TextStyle(
                        fontSize: 13, color: t.bone, height: 1.4),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () async {
                    await AppSettings.setBackupAutoNudgeDismissed();
                    if (mounted) setState(() => _nudgeDismissed = true);
                  },
                  child: const Text('Not now'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () async {
                    await AppSettings.setBackupAuto(true);
                    if (mounted) setState(() => _auto = true);
                  },
                  child: const Text('Turn on'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _lastLine(BackupLast last) {
    final when = DateTime.fromMillisecondsSinceEpoch(last.ms);
    final date = '${when.year}-${when.month.toString().padLeft(2, '0')}-'
        '${when.day.toString().padLeft(2, '0')} '
        '${when.hour.toString().padLeft(2, '0')}:'
        '${when.minute.toString().padLeft(2, '0')}';
    return 'Backup #${last.backups} · $date · ${last.objects} object(s)';
  }

  @override
  Widget build(BuildContext context) {
    final t = WiTokens.of(context);
    final status = _status;
    return Scaffold(
      appBar: AppBar(title: const Text('Backup')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Backs up everything W@tch knows — your lists, watch '
            'points, profiles, edits and artwork — to the Autonomi '
            'network, encrypted so only this wallet\'s 12 words can '
            'read it. A fresh install restores the lot from the words '
            'alone: no other device needed.',
            style: TextStyle(color: t.ash, fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 20),
          if (_error != null) ...[
            CopyableErrorText('Could not read the backup state: $_error',
                style: TextStyle(color: t.rust, fontSize: 13)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _reload, child: const Text('Retry')),
          ] else if (status == null) ...[
            const Center(child: CircularProgressIndicator()),
          ] else if (!status.configured) ...[
            _followerCard(t),
            Text(
              status.locked
                  ? 'The wallet on this device is passphrase-locked. '
                        'Unlock it in Settings → Wallet, then come back '
                        'here to back up or restore.'
                  : 'No upload wallet is set up on this device yet. The '
                        'backup lives under keys derived from the wallet, so set '
                        'one up first — to restore an existing backup, import '
                        'the same 12 words.',
              style: TextStyle(color: t.bone, fontSize: 14, height: 1.4),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: Icon(status.locked
                  ? Icons.lock_open_outlined
                  : Icons.account_balance_wallet_outlined),
              label: Text(
                  status.locked ? 'Unlock the wallet' : 'Set up the wallet'),
              onPressed: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WalletScreen()),
                );
                await _reload();
              },
            ),
          ] else ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.history, color: t.accent),
              title: Text('Last backup from this device',
                  style: TextStyle(color: t.bone, fontSize: 15)),
              subtitle: Text(
                status.last == null
                    ? 'Never backed up from this device'
                    : _lastLine(status.last!),
                style: TextStyle(color: t.ash, fontSize: 12),
              ),
            ),
            ValueListenableBuilder<AutoBackupFailure?>(
              valueListenable: BackupFollowService.autoFailure,
              builder: (context, failure, _) => failure == null
                  ? const SizedBox.shrink()
                  : _autoFailureCard(t, failure),
            ),
            if (status.lastIsLegacy) _freshLineCard(t),
            if (!_auto &&
                !_nudgeDismissed &&
                _hasFollowers &&
                status.last != null)
              _autoNudgeCard(t),
            const SizedBox(height: 8),
            if (_busy) ...[
              LinearProgressIndicator(
                value: (_progress?.total ?? 0) > 0
                    ? _progress!.done / _progress!.total
                    : null,
              ),
              const SizedBox(height: 8),
              Text(
                _merging
                    ? 'Another device has backed up since — merging that '
                        'backup in first. ${_progress?.label ?? ''}'
                    : _progress?.label ?? 'Starting…',
                style: TextStyle(color: t.ash, fontSize: 13),
              ),
              const SizedBox(height: 16),
            ] else ...[
              FilledButton.icon(
                icon: const Icon(Icons.cloud_upload_outlined),
                label: const Text('Back up now'),
                onPressed: _backUpNow,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const Icon(Icons.cloud_download_outlined),
                label: const Text('Restore from backup'),
                onPressed: _restore,
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Back up automatically',
                    style: TextStyle(color: t.bone, fontSize: 15)),
                subtitle: Text(
                  'Once a day, and only when something changed. Each '
                  'backup costs a little ANT from the upload wallet.',
                  style: TextStyle(color: t.ash, fontSize: 12),
                ),
                value: _auto,
                onChanged: (v) async {
                  await AppSettings.setBackupAuto(v);
                  if (mounted) setState(() => _auto = v);
                },
              ),
              const SizedBox(height: 8),
              Text(
                'Backing up costs a little ANT from the upload wallet '
                '(only what changed since last time). Restoring is '
                'free. Linked devices receive the backup\'s read keys '
                'over My W@tch and catch up from it automatically. '
                'Replacing the wallet starts a new backup line — the '
                'old one stays readable with the old words.',
                style: TextStyle(color: t.ash, fontSize: 12, height: 1.4),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// What a hardware-wallet backup asks of the device, said up front.
const kTrezorBackupConfirmations =
    '\n\nYour Trezor asks for one confirmation: the payment, which covers '
    'the whole backup. The first backup after starting W@tch also asks '
    'once to confirm the backup identity, and a brand-new wallet once '
    'more to allow storage payments.';
