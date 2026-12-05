import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart' show VideoWindow;
import 'package:url_launcher/url_launcher.dart';

import 'models/media_list.dart';
import 'screens/album_screen.dart';
import 'screens/artist_screen.dart';
import 'screens/batch_upload_screen.dart' show offerBatchResume;
import 'services/link_epoch.dart';
import 'screens/publish_screen.dart' show isDesktopPlatform;
import 'screens/detail_screen.dart';
import 'screens/profile_picker_screen.dart';
import 'screens/search_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/show_screen.dart';
import 'screens/terms_screen.dart';
import 'services/app_settings.dart';
import 'services/publish_api.dart';
import 'services/impeller.dart';
import 'services/tv_settings.dart';
import 'services/backup.dart';
import 'services/backup_follow.dart';
import 'services/connectivity.dart';
import 'services/data_alert.dart';
import 'services/download_foreground.dart';
import 'services/media_session.dart';
import 'services/now_playing.dart';
import 'services/download_manager.dart';
import 'services/embedded_client.dart';
import 'services/favourites.dart';
import 'services/home_rows.dart';
import 'services/home_sections.dart';
import 'services/library_store.dart';
import 'services/licenses.dart';
import 'services/low_data_mode.dart';
import 'services/metadata.dart';
import 'services/metadata_service.dart';
import 'services/network_events.dart';
import 'services/network_pause.dart';
import 'services/profiles.dart';
import 'services/metadata_seeder.dart';
import 'services/my_watch_sync.dart';
import 'services/rootmap_seeder.dart';
import 'services/season_grouping.dart';
import 'services/terms.dart';
import 'services/update_check.dart';
import 'services/update_install.dart';
import 'services/watch_state.dart';
import 'services/window_state.dart';
import 'services/x0x_cellular.dart';
import 'theme/tokens.dart';
import 'widgets/backup_follow_bar.dart';
import 'widgets/prerelease_bar.dart';
import 'widgets/brand_mark.dart';
import 'widgets/trezor_prompt.dart';
import 'widgets/tv_app_frame.dart';
import 'widgets/download_badge.dart';
import 'widgets/downloads_indicator.dart';
import 'widgets/library_drawer.dart';
import 'widgets/messenger.dart';
import 'widgets/poster_cards.dart';
import 'widgets/profile_avatar.dart';
import 'widgets/tmdb_nudge.dart';
import 'widgets/watch_progress.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await TvSettings.instance.initialize();
  // Cache the Tegra/Shield Impeller default so Settings can show why
  // Graphics compatibility mode is on (the launch decision itself is
  // Kotlin's, made before Dart runs).
  await ImpellerSettings.initialize();
  // Desktop window polish: minimum size + remembered size/position/
  // maximized across launches (no-op off desktop).
  await WindowStateKeeper.instance.start();
  MediaKit.ensureInitialized();
  // Statically linked Rust crates (self_encryption is GPL-3.0) and the
  // native media libs aren't in Flutter's registry — add them so the
  // Settings licenses page is the complete combined-work notice.
  registerNativeLicenses();
  // Start the embedded Autonomi client early so the network bootstrap
  // (tens of seconds) overlaps with browsing instead of delaying playback.
  // Awaited: it must receive the app data dir (ant-core's $HOME on
  // Android) before any other code path can lazily start it without one.
  await EmbeddedClient.start();
  // Linux X11: can mpv draw the picture into a window of its own?
  await VideoWindow.init();
  // Re-apply a persisted network pause before the first dial gets far:
  // a user who paused the app expects it to stay quiet across restarts.
  unawaited(NetworkPause.instance.start());
  // Apply the stored Trezor host-passphrase preference to the embedded
  // client (opt-in; device entry is the default). A job could start
  // before the Wallet screen is ever opened, so set it here at launch.
  unawaited(
    AppSettings.trezorHostPassphrase().then(
      (host) =>
          PublishApi().setTrezorPassphraseMode(host: host).catchError((_) {}),
    ),
  );
  unawaited(
    AppSettings.trezorKeepSession().then(
      (keep) =>
          PublishApi().setTrezorSessionMode(keep: keep).catchError((_) {}),
    ),
  );
  // Background online/offline tracking for Play gating and the Up-next
  // chain (browsing itself is never gated).
  ConnectivityMonitor.instance.start();
  // Downloads auto-pause on connection loss; wire them to auto-resume
  // when the connection is back, and to hold on mobile data when
  // Settings → Network says Wi-Fi only.
  DownloadManager.instance.bindConnectivity(ConnectivityMonitor.instance);
  DownloadManager.instance.bindNetwork(NetworkEvents.instance);
  // Android: keep transfers alive while backgrounded via the dataSync
  // foreground service + progress notification (no-op elsewhere).
  DownloadForegroundBridge.instance.bind(DownloadManager.instance);
  // Android: music keeps playing with the screen off via the
  // mediaPlayback foreground service, with controls + track info in the
  // notification shade and on the lock screen (no-op elsewhere).
  MediaSessionBridge.instance.bind(NowPlaying.instance);
  // Reconnect fast-paths: phone wake and OS network changes (cable
  // replug on Linux via NetworkManager) re-probe immediately and kick
  // the embedded client's reconnect supervisor instead of waiting for
  // the next poll/backoff round.
  WidgetsBinding.instance.addObserver(_LifecycleReconnector());
  NetworkEvents.instance.start();
  NetworkEvents.instance.addListener(() {
    if (NetworkEvents.instance.hasNetwork) {
      unawaited(ConnectivityMonitor.instance.onExternalNetworkEvent());
    } else {
      // Network fully gone: just refresh so gating flips fast — no point
      // dialling with no route.
      unawaited(ConnectivityMonitor.instance.refresh());
    }
  });
  // Data-usage transport tagging: tell the native counters whether the
  // device is on mobile data (at startup and on every OS transport
  // change) so the Data page can split Wi-Fi vs mobile bytes.
  void reportTransport() => unawaited(
    EmbeddedClient.reportMobileData(NetworkEvents.instance.onCellular),
  );
  NetworkEvents.instance.addListener(reportTransport);
  reportTransport();
  // Bundled root data maps (the demo movie) seed the embedded client's
  // store so a fresh install skips the cold network resolve on first
  // play. Fire-and-forget: fully offline, idempotent, verified server-side.
  unawaited(seedBundledRootMaps());
  // Bundled TMDB metadata + artwork for the seed catalog: a fresh
  // keyless install shows posters/descriptions without a TMDB key.
  // Gap-fill (existing rows/files win) behind a one-time flag.
  unawaited(seedBundledMetadata());
  // Update check-and-notify (desktop + Android): ≤once/24h against
  // GitHub releases, behind the Settings → About toggle; a newer tag
  // shows a quiet snackbar whose action starts the in-app update where
  // the app can apply it itself (Android / AppImage Linux / Windows /
  // macOS — same path as the Settings → About row) and opens the
  // release page everywhere else. Silent on failure/offline. A
  // completed AppImage or macOS bundle swap leaves the previous
  // version as `.old` — this launch proves the new one, drop it.
  unawaited(UpdateInstaller.cleanupOldAppImage());
  unawaited(UpdateInstaller.cleanupOldMacApp());
  // Android: an applied update's APK stays in the cache — dead weight
  // on storage-starved devices, drop it.
  unawaited(UpdateInstaller.instance.cleanupApkCache());
  UpdateCheck.instance.addListener(() {
    final tag = UpdateCheck.instance.availableTag;
    if (tag == null) return;
    final bar = updateAvailableSnackBar(tag, UpdateCheck.instance.releaseUrl);
    final messenger = wiMessengerKey.currentState;
    if (messenger != null) {
      messenger.showSnackBar(bar);
    } else {
      // A persisted result restores before the first frame — showing
      // it then would silently drop it (no messenger yet). Defer.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => wiMessengerKey.currentState?.showSnackBar(bar),
      );
    }
  });
  unawaited(UpdateCheck.instance.maybeCheck());
  // My W@tch background sync: publishes this device's lists/viewpoints
  // into the link store and merges the other devices' changes, every 30s
  // while linked (a silent no-op otherwise). A cycle also fires the
  // moment the Autonomi connection comes back, so maps and artwork that
  // failed offline retry at once instead of after the period.
  // A release whose x0x cannot sync with the previous one bumps the
  // link epoch: the old link is removed here and the home screen tells
  // the user to pair the devices again.
  await LinkEpoch.enforce();
  MyWatchSync.instance.start();
  MyWatchSync.instance.bindConnectivity(ConnectivityMonitor.instance);
  // Seed-phrase backup, phase 2: a wallet-holding device shares its
  // backup READ keys (pointer + content key — never the wallet key)
  // inside its sync doc; linked devices adopt them and poll the backup
  // from the network on a slow cadence, so a device that was offline
  // while the others synced catches up from the backup for free. The
  // same service runs the opt-in daily automatic backup on the master.
  await BackupFollowService.instance.initialize();
  MyWatchSync.instance.backupSectionProvider =
      BackupFollowService.instance.sectionForPublish;
  MyWatchSync.instance.onRemoteDocs =
      BackupFollowService.instance.noteRemoteDocs;
  // Backup-first bootstrap: a fresh joiner with shared backup read
  // keys in sight populates from the backup in one bulk fetch before
  // the gossip merge trickles the library through the doc budget.
  MyWatchSync.instance.bootstrapGate =
      BackupFollowService.instance.deferGossipMergeFor;
  BackupService.onBackupPublished =
      BackupFollowService.instance.noteBackupPublished;
  BackupFollowService.onAutoBackupFailed = (_) {
    wiMessengerKey.currentState?.showSnackBar(
      const SnackBar(
        duration: Duration(seconds: 10),
        content: Text(
          'The automatic backup failed — open Settings → Backup to see why.',
        ),
      ),
    );
  };
  BackupFollowService.instance.start();
  // Low-data mode (per device): the x0x agent stays off and the
  // backup follower carries the sync; "Sync now" runs a bounded live
  // session. initialize() also re-asserts the agent-off state after a
  // failed burst teardown.
  unawaited(LowDataMode.instance.initialize());
  // Mobile-data gate for the x0x agent (Settings → Network → Mobile
  // data): pause My W@tch on cellular when set to Wi-Fi only, resume
  // when Wi-Fi returns. A no-op with the default everything-allowed
  // settings.
  X0xCellularGate.instance.start();
  // Daily data alert (Settings → Network → Data): a quiet once-per-day
  // snackbar when the day's usage passes the chosen level. Alert-only —
  // it never pauses anything.
  DataAlert.instance.start();
  // Profiles before the first frame: a pre-profile install silently
  // becomes the lone Admin profile here, and the launch profile
  // (single / auto-login / ask) decides what the gate shows. The
  // per-profile stores reload through this hook on every later switch.
  ProfileStore.onSwitch = () async {
    WatchStateStore.instance.onProfileSwitched();
    await FavouritesStore.instance.onProfileSwitched();
    wiThemeMode.value = await AppSettings.themeMode();
  };
  await ProfileStore.instance.ensureLoaded();
  // Colour scheme (dark default / light / system) before the first frame
  // so the app never flashes the wrong theme. Per-profile — read after
  // the profile store picked the launch profile.
  wiThemeMode.value = await AppSettings.themeMode();
  runApp(const WatchItApp());
}

/// The startup "Update available" notice. Where the app can apply the
/// update itself the action is **Update** and starts the same
/// download-and-install flow as the Settings → About row (previously it
/// opened the release page in a browser even on Android — the report
/// that prompted this); elsewhere **View** still opens the release page.
@visibleForTesting
SnackBar updateAvailableSnackBar(String tag, String? url) {
  // TV: a snackbar action can never take D-pad focus, so an Update/View
  // button there is a dead end (the Android TV report — "the bar at the
  // bottom shows update available but the D-pad can't get to it").
  // Point the remote at the reachable path instead.
  if (TvSettings.instance.enabled) {
    return SnackBar(
      content: Text(
        'Update available: $tag — install it from Settings → About',
      ),
      duration: const Duration(seconds: 8),
    );
  }
  final kind = UpdateInstaller.availableSelfUpdate;
  return SnackBar(
    content: Text('Update available: $tag'),
    duration: const Duration(seconds: 8),
    action: kind != null
        ? SnackBarAction(
            label: 'Update',
            onPressed: () => startSnackbarSelfUpdate(kind),
          )
        : url == null
        ? null
        : SnackBarAction(
            label: 'View',
            onPressed: () => launchUrl(Uri.parse(url)),
          ),
  );
}

/// Runs the in-app update the snackbar offered. The user may be nowhere
/// near Settings, so progress is pointed at the About row and the
/// outcome comes back through the app-wide messenger: on Android the
/// system installer opens by itself when the download lands, an
/// AppImage/macOS swap asks for a restart, Windows closes and reopens
/// on its own, and a failure names the error with a retry pointer.
@visibleForTesting
void startSnackbarSelfUpdate(SelfUpdateKind kind) {
  final installer = UpdateInstaller.instance;
  if (installer.busy) return;
  void report() {
    if (installer.stage == UpdateInstallStage.downloading) return;
    installer.removeListener(report);
    final messenger = wiMessengerKey.currentState;
    switch (installer.stage) {
      case UpdateInstallStage.awaitingRestart:
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Update installed — restart W@tch to finish.'),
          ),
        );
      case UpdateInstallStage.failed:
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              '${installer.error ?? 'Update failed.'} '
              'You can retry from Settings → About.',
            ),
          ),
        );
      case UpdateInstallStage.downloading: // unreachable — handled above
      case UpdateInstallStage.idle: // cancelled from Settings
      case UpdateInstallStage.readyToInstall: // system installer is up
      case UpdateInstallStage.applying: // the app is about to exit
        break;
    }
  }

  installer.addListener(report);
  unawaited(installer.startSelfUpdate(kind));
  wiMessengerKey.currentState?.showSnackBar(
    const SnackBar(
      content: Text(
        'Downloading the update — progress is in Settings → About.',
      ),
    ),
  );
}

/// On resume from background (phone wake), the QUIC sockets are often
/// dead but the client still reports ready+0 peers until the supervisor
/// notices — probe and kick right away so reconnection starts while the
/// user is still looking at the app.
class _LifecycleReconnector with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ConnectivityMonitor.instance.onExternalNetworkEvent());
      // Also restart downloads the app itself parked (6h background
      // budget, connection loss while frozen).
      unawaited(DownloadManager.instance.onAppResumed());
      // And look for a newer release: phones can go weeks without a
      // cold start, so a startup-only check never ran there. The 24h
      // throttle inside keeps this to one request a day.
      unawaited(UpdateCheck.instance.maybeCheck());
      // My W@tch: sync right away instead of waiting out the 30s
      // period (a no-op unless linked and ready).
      MyWatchSync.instance.onAppResumed();
    }
  }
}

/// Lets HomeScreen reload when a pushed page pops back to it — routes can
/// be pushed from the library drawer, which can't reach the home state.
final RouteObserver<ModalRoute<void>> wiRouteObserver =
    RouteObserver<ModalRoute<void>>();

class WatchItApp extends StatelessWidget {
  const WatchItApp({super.key});

  @override
  Widget build(BuildContext context) {
    // themeMode picks between the pair: dark (default) keeps the app's
    // original look, light uses the light token set, system follows the
    // OS. The notifier flips live from Settings → Appearance.
    final tv = TvSettings.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([wiThemeMode, tv]),
      builder: (context, _) => MaterialApp(
        title: 'W@tch',
        debugShowCheckedModeBanner: false,
        // App-wide messenger so background work (download auto-resume)
        // can report its outcome whatever screen is on top.
        scaffoldMessengerKey: wiMessengerKey,
        navigatorObservers: [wiRouteObserver],
        theme: wiTheme(WiTokens.light, brightness: Brightness.light),
        darkTheme: wiTheme(
          tv.enabled && tv.grove ? WiTokens.grove : WiTokens.dark,
          brightness: Brightness.dark,
        ),
        themeMode: wiThemeMode.value,
        builder: (context, child) => TvAppFrame(child: child!),
        home: const TrezorPromptHost(
          child: TermsGate(child: ProfileGate(child: HomeScreen())),
        ),
      ),
    );
  }
}

/// First-launch gate: holds the app on the Terms of Use & Disclaimer
/// until the current [kTermsVersion] has been accepted (re-shown after a
/// terms bump). Everything behind it — including the network client
/// started in main() — keeps warming up; only the UI waits.
class TermsGate extends StatefulWidget {
  const TermsGate({super.key, required this.child});

  final Widget child;

  @override
  State<TermsGate> createState() => _TermsGateState();
}

class _TermsGateState extends State<TermsGate> {
  int? _acceptedVersion;

  @override
  void initState() {
    super.initState();
    AppSettings.termsAcceptedVersion().then((v) {
      if (mounted) setState(() => _acceptedVersion = v);
    });
  }

  Future<void> _accept() async {
    await AppSettings.setTermsAccepted(kTermsVersion);
    if (mounted) setState(() => _acceptedVersion = kTermsVersion);
  }

  @override
  Widget build(BuildContext context) {
    final accepted = _acceptedVersion;
    // One frame of blank scaffold while the pref loads (local read).
    if (accepted == null) return const Scaffold(body: SizedBox.shrink());
    if (accepted >= kTermsVersion) return widget.child;
    return TermsScreen(onAccept: _accept);
  }
}

/// Profile gate, inside the terms gate: shows "Who's w@tching?" while
/// nobody is signed in (multi-profile launch without auto-login, or
/// after Switch profile), else the app keyed by the active profile —
/// switching rekeys the whole tree so every screen rebuilds against the
/// new profile's watch states, favourites, lists and theme. Invisible
/// while only the migrated Admin profile exists.
class ProfileGate extends StatelessWidget {
  const ProfileGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ProfileStore.instance,
      builder: (context, _) {
        final store = ProfileStore.instance;
        if (!store.hasActive) return const ProfilePickerScreen();
        return KeyedSubtree(
          key: ValueKey('profile-${store.activeId}'),
          child: child,
        );
      },
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with RouteAware {
  List<MediaList> _lists = [];
  List<ContinueItem> _continue = const [];
  List<HomeItem> _recent = const [];
  List<HomeSection> _sections = const [];
  bool _tmdbNudge = false;
  // Pinned side-panel drawer (wide desktop windows): open by default,
  // the far-left burger toggles it, the choice persists. Bumping the
  // epoch remounts the panel so it re-reads lists/sections — the modal
  // drawer got that for free by being rebuilt on every open.
  bool _drawerPinned = true;
  int _drawerEpoch = 0;

  @override
  void initState() {
    super.initState();
    unawaited(
      AppSettings.drawerPinned().then((pinned) {
        if (mounted && pinned != _drawerPinned) {
          setState(() => _drawerPinned = pinned);
        }
      }),
    );
    // Watch states change while a player is open on top of this screen —
    // refresh the Continue Watching row as they land.
    WatchStateStore.instance.addListener(_reloadRows);
    // A background My W@tch sync can add/remove list entries under us.
    MyWatchSync.revision.addListener(_reload);
    // Wall cards badge their download state — have the queue loaded.
    unawaited(DownloadManager.instance.ensureLoaded());
    // A crash or shutdown can leave a batch upload cut short — once per
    // launch, offer to continue it (and sweep finished batch records).
    // A silent no-op on mobile or with nothing interrupted. Admin only:
    // uploads are an admin concern, and the dialog would leak titles a
    // kid profile shouldn't see.
    if (ProfileStore.instance.isAdmin) {
      unawaited(offerBatchResume(context, onLibraryChanged: _reload));
      // My W@tch is an admin page; the notice waits for an admin.
      unawaited(offerRelinkNotice(context));
    }
    _reload();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    wiRouteObserver.subscribe(this, ModalRoute.of(context)!);
  }

  @override
  void dispose() {
    wiRouteObserver.unsubscribe(this);
    WatchStateStore.instance.removeListener(_reloadRows);
    MyWatchSync.revision.removeListener(_reload);
    super.dispose();
  }

  /// A pushed page popped back to home. Pages can change the library,
  /// watch states, downloads, or settings (the drawer's Media/Settings
  /// pages push without going through the _open* helpers below) — reload.
  @override
  void didPopNext() {
    unawaited(_reload());
  }

  Future<void> _reload() async {
    await LibraryStore.ensureDefaults();
    // The hearted addresses behind the Favourites row must be in before
    // the first build settles.
    await FavouritesStore.instance.ensureLoaded();
    // A kid profile sees only its allow-listed lists — filtered right
    // here, so every downstream surface fed from _lists (wall rows,
    // Continue/Recent/Favourites, search, section reconcile) is gated
    // by construction.
    final lists = ProfileStore.instance.visibleLists(await LibraryStore.load());
    final continueRow = await continueWatching(lists);
    // Re-checked on every reload so the banner disappears as soon as a
    // key is entered in Settings (returning from there reloads).
    // Admin only: the banner points at Settings → Metadata, which
    // restricted profiles can't reach.
    final nudge = ProfileStore.instance.isAdmin && await shouldShowTmdbNudge();
    final sections = reconcileHomeSections(
      await AppSettings.homeSections(),
      lists,
    );
    if (!mounted) return;
    setState(() {
      _lists = lists;
      _continue = continueRow;
      _recent = recentlyAdded(lists);
      _sections = sections;
      _tmdbNudge = nudge;
      _drawerEpoch++;
    });
  }

  void _togglePinnedDrawer() {
    setState(() => _drawerPinned = !_drawerPinned);
    unawaited(AppSettings.setDrawerPinned(_drawerPinned));
  }

  Future<void> _reloadRows() async {
    // Covered by another page: nobody can see the rows, and rebuilding
    // them under a playing video costs frames. didPopNext reloads on
    // return.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final continueRow = await continueWatching(_lists);
    if (mounted) setState(() => _continue = continueRow);
  }

  // Reloading on return is didPopNext's job — no _reload() here.
  Future<void> _openSettings() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
  }

  Future<void> _openSearch() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => SearchScreen(lists: _lists)));
  }

  Future<void> _openEntry(MediaEntry entry) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => DetailScreen(entry: entry)));
  }

  /// A series card opens the show's page: big artwork + synopsis with
  /// every season of the show found in the list as tiles.
  Future<void> _openShow(HomeShow group) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => ShowScreen(seasons: group.seasons)),
    );
  }

  /// An album card opens the album page: cover art + tracklist.
  Future<void> _openAlbum(HomeAlbum group) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => AlbumScreen(group: group)));
  }

  /// An artist card opens the artist page: their albums as tiles.
  Future<void> _openArtist(HomeArtist group) async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => ArtistScreen(group: group)));
  }

  @override
  Widget build(BuildContext context) {
    final t = WiTokens.of(context);
    // Lists unchecked in Settings → My Media stay out of the wall.
    final visible = [
      for (final l in _lists)
        if (l.enabled) l,
    ];
    // Desktop/TV nicety: `/` or Ctrl+F opens search (the Focus node
    // gives the shortcuts somewhere to land when nothing else is
    // focused; SearchScreen is its own route, so typing there is safe).
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.slash): _openSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _openSearch,
      },
      child: Focus(
        autofocus: !TvSettings.instance.enabled,
        skipTraversal: TvSettings.instance.enabled,
        canRequestFocus: !TvSettings.instance.enabled,
        child: _scaffold(t, visible),
      ),
    );
  }

  Widget _scaffold(WiTokens t, List<MediaList> visible) {
    final tv = TvSettings.instance.enabled;
    // Wide desktop windows pin the drawer open as a side panel with the
    // burger on the FAR LEFT toggling it (search moves into the
    // actions). Gated on window width, not just platform, so a squeezed
    // desktop window falls back to the modal layout: search in
    // `leading`, drawer from the menu action on the far right (same
    // pattern as ListHomeScreen).
    final pinnable =
        isDesktopPlatform &&
        MediaQuery.sizeOf(context).width >= kPinnedDrawerMinWindowWidth;
    final pinned = pinnable && _drawerPinned;
    final body = Column(
      children: [
        // Test builds only: says exactly which build this is.
        const PrereleaseBar(),
        if (_tmdbNudge)
          TmdbNudgeBanner(
            // Opening Settings counts as acknowledging the banner too:
            // on a TV remote the whole bar is the natural Select target
            // (the small close button rarely gets focused), and without
            // this the bar came back on every return to the home
            // screen. The Settings → Metadata tile remains the way in.
            onOpenSettings: () {
              unawaited(AppSettings.setTmdbNudgeDismissed());
              setState(() => _tmdbNudge = false);
              _openSettings();
            },
            onDismiss: () async {
              await AppSettings.setTmdbNudgeDismissed();
              if (mounted) setState(() => _tmdbNudge = false);
            },
          ),
        Expanded(
          child: visible.isEmpty
              ? _EmptyState(
                  tokens: t,
                  variant: _lists.isNotEmpty
                      ? _EmptyVariant.allHidden
                      : _EmptyVariant.empty,
                )
              : _libraryView(t, visible),
        ),
        // Narrates a running shared-backup fetch (nothing when idle) —
        // a first-time follow is the whole library arriving and must
        // not run invisibly.
        const BackupFollowBar(),
      ],
    );
    return Scaffold(
      // When the panel is available the burger toggles IT — no modal
      // drawer, so the two surfaces can never stack.
      drawer: pinnable ? null : const WiLibraryDrawer(),
      appBar: AppBar(
        toolbarHeight: tv ? 72 : null,
        leadingWidth: tv ? 156 : null,
        backgroundColor: t.ink,
        elevation: 0,
        leading: tv
            ? Builder(
                builder: (context) => TextButton.icon(
                  autofocus: true,
                  onPressed: () => Scaffold.of(context).openDrawer(),
                  icon: const Icon(Icons.menu),
                  label: const Text('Library'),
                ),
              )
            : pinnable
            ? IconButton(
                tooltip: pinned ? 'Hide library panel' : 'Show library panel',
                icon: Icon(Icons.menu, color: t.boneDim),
                onPressed: _togglePinnedDrawer,
              )
            : IconButton(
                tooltip: 'Search',
                icon: Icon(Icons.search, color: t.boneDim),
                onPressed: _openSearch,
              ),
        // App-bar lockup: the launcher icon's bucket mark + wordmark,
        // doubled from the original 16/18 (2026-10-16, user ask). The
        // FittedBox only ever shrinks it — a narrow phone with every
        // action icon showing keeps the lockup whole instead of
        // overflowing the title slot.
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: const [
              BrandMark(height: 32),
              SizedBox(width: 12),
              BrandWordmark(fontSize: 36),
            ],
          ),
        ),
        actions: [
          if (tv) ...[
            TextButton.icon(
              onPressed: _openSearch,
              icon: const Icon(Icons.search),
              label: const Text('Search'),
            ),
            TextButton.icon(
              onPressed: _openSettings,
              icon: const Icon(Icons.settings_outlined),
              label: const Text('Settings'),
            ),
            const SizedBox(width: 12),
          ],
          if (pinnable)
            IconButton(
              tooltip: 'Search',
              icon: Icon(Icons.search, color: t.boneDim),
              onPressed: _openSearch,
            ),
          // Downloads are hidden ENTIRELY from kid profiles (the agreed
          // rule — half-hiding would let kids start invisible ones).
          if (!ProfileStore.instance.isKid) const DownloadsIndicator(),
          // The active profile's avatar switches profiles — only shown
          // once a second profile exists (before that the feature is
          // invisible).
          if (ProfileStore.instance.multiProfile)
            IconButton(
              tooltip: 'Switch profile',
              icon: ProfileAvatar(
                name: ProfileStore.instance.active?.name ?? '?',
                avatar: ProfileStore.instance.active?.avatar,
                size: 26,
              ),
              onPressed: () => unawaited(switchProfileFlow(context)),
            ),
          if (!pinnable && !tv)
            Builder(
              builder: (context) => IconButton(
                tooltip: 'Browse lists',
                icon: Icon(Icons.menu, color: t.boneDim),
                onPressed: () => Scaffold.of(context).openDrawer(),
              ),
            ),
        ],
      ),
      body: pinned
          ? Row(
              children: [
                WiLibraryDrawer(
                  key: ValueKey('pinned-drawer-$_drawerEpoch'),
                  pinned: true,
                ),
                VerticalDivider(width: 1, thickness: 1, color: t.line),
                Expanded(child: body),
              ],
            )
          : body,
    );
  }

  Widget _libraryView(WiTokens t, List<MediaList> lists) {
    // Poster cards upgrade in place as TMDB matches land in the cache,
    // and re-badge as downloads progress.
    return ListenableBuilder(
      listenable: Listenable.merge([
        MetadataService.instance,
        DownloadManager.instance,
        FavouritesStore.instance,
      ]),
      builder: (context, _) => _posterWall(t, lists),
    );
  }

  Widget _sectionTitle(WiTokens t, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: t.bone,
        ),
      ),
    );
  }

  /// One horizontal shelf of wall items (a list's cards, or the Recently
  /// Added row). All episodes of one show — every season — fold into a
  /// single card that opens the show's page.
  Widget _itemsRow(WiTokens t, List<HomeItem> items) {
    return SizedBox(
      height: TvSettings.instance.enabled ? 258 : 232,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, i) => switch (items[i]) {
          HomeEntry() && final item => PosterCard(
            entry: item.entry,
            versions: item.allVersions,
            tokens: t,
            onTap: () => _openEntry(item.entry),
          ),
          HomeShow() && final group => ShowCard(
            group: group,
            tokens: t,
            onTap: () => _openShow(group),
          ),
          HomeAlbum() && final album => AlbumCard(
            group: album,
            tokens: t,
            onTap: () => _openAlbum(album),
          ),
          HomeArtist() && final artist => ArtistCard(
            group: artist,
            tokens: t,
            onTap: () => _openArtist(artist),
          ),
          // groupShows never yields bare seasons.
          HomeSeason() => const SizedBox.shrink(),
        },
      ),
    );
  }

  Widget _posterWall(WiTokens t, List<MediaList> lists) {
    // Computed here (not in _reload) so the rows appear, update, and
    // vanish live as downloads finish or hearts are toggled — this
    // builder already re-runs on every DownloadManager and
    // FavouritesStore notification.
    final downloads = downloadedItems(lists);
    final favourites = favouriteItems(lists);
    final listsById = {for (final l in lists) l.id: l};
    // _sections is still empty on the first frame (before _reload lands);
    // reconciling against nothing yields the default order either way.
    final sections = _sections.isNotEmpty
        ? _sections
        : reconcileHomeSections(const [], lists);
    final children = <Widget>[];
    for (final section in sections) {
      if (section.isSpecial) {
        if (!section.visible) continue;
        children.addAll(switch (section.id) {
          kSectionContinue => _continueSection(t, _continue),
          kSectionFavourites =>
            favourites.isEmpty
                ? const <Widget>[]
                : [_sectionTitle(t, 'Favourites'), _itemsRow(t, favourites)],
          // The Downloads row never renders for a kid profile.
          kSectionDownloads =>
            downloads.isEmpty || ProfileStore.instance.isKid
                ? const <Widget>[]
                : [_sectionTitle(t, 'Downloads'), _itemsRow(t, downloads)],
          _ =>
            _recent.isEmpty
                ? const <Widget>[]
                : [_sectionTitle(t, 'Recently Added'), _itemsRow(t, _recent)],
        });
      } else if (section.visible) {
        // Sections whose list is hidden or was deleted after the last
        // reconcile render nothing.
        children.addAll(_listSection(t, listsById[section.listId]));
      }
    }
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: children,
    );
  }

  List<Widget> _continueSection(WiTokens t, List<ContinueItem> items) {
    if (items.isEmpty) return const [];
    return [
      _sectionTitle(t, 'Continue Watching'),
      SizedBox(
        // TV's 1.15 minimum text scale needs the same taller cells as
        // the list shelves — at 232 the label bottoms cropped.
        height: TvSettings.instance.enabled ? 258 : 232,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, i) => _ContinueCard(
            item: items[i],
            tokens: t,
            onTap: () => _openEntry(items[i].entry),
          ),
        ),
      ),
    ];
  }

  List<Widget> _listSection(WiTokens t, MediaList? list) {
    if (list == null) return const [];
    return [
      _sectionTitle(t, list.title),
      if (list.entries.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'Empty list — fill it with "Add to library" in '
            'Settings → My Media.',
            style: TextStyle(fontSize: 12, color: t.ash),
          ),
        )
      else
        _itemsRow(t, groupShows(list.entries)),
    ];
  }
}

/// Continue Watching card: the poster with a progress bar along its
/// bottom edge for a partially watched file, or a "Next up" tag for the
/// episode after a finished one. Tap opens the detail page (which offers
/// Resume / Play).
class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.item,
    required this.tokens,
    required this.onTap,
  });

  final ContinueItem item;
  final WiTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final entry = item.entry;
    final meta = MetadataService.instance.metadataFor(entry);
    final parsed = parseMediaName(entry.name);
    final marker = parsed.isEpisode
        ? 'S${parsed.season.toString().padLeft(2, '0')}'
              'E${parsed.episode.toString().padLeft(2, '0')}'
        : null;
    final state = item.state;
    final progress = state != null && state.resumable ? state.progress : null;
    final subtitle = [
      if (item.isNextUp) 'Next up',
      ?marker,
      if (!item.isNextUp)
        state?.remainingLabel ?? (progress != null ? 'In progress' : null),
    ].nonNulls.join(' · ');
    return WiCardInk(
      tokens: t,
      onTap: onTap,
      child: SizedBox(
        width: 120,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 120,
                height: 180,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    posterImage(meta, fit: BoxFit.cover) ??
                        Container(
                          color: t.ink2,
                          child: Icon(
                            marker != null
                                ? Icons.live_tv_outlined
                                : parsed.isAudio
                                ? Icons.music_note
                                : Icons.movie_outlined,
                            color: t.ash,
                            size: 40,
                          ),
                        ),
                    if (progress != null && progress > 0)
                      watchProgressBar(t, progress),
                    // Music badge: a track resumed here is "continue
                    // listening" — tell it from video at a glance.
                    if (parsed.isAudio)
                      Positioned(
                        top: 5,
                        left: 5,
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.65),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            Icons.music_note,
                            size: 13,
                            color: t.accent,
                          ),
                        ),
                      ),
                    // Aggregated across the title's quality tiers — a
                    // downloaded 1080p copy badges the card even when
                    // the resume point is on the 480p upload.
                    ?versionsDownloadBadge(t, item.allVersions),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: kCardLabelPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    meta.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: t.boneDim),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: t.ash),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _EmptyVariant {
  /// No media anywhere.
  empty,

  /// Lists exist but every one is unchecked in Settings → My Media.
  allHidden,
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.tokens, this.variant = _EmptyVariant.empty});

  final WiTokens tokens;
  final _EmptyVariant variant;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final (title, hint) = switch (variant) {
      _EmptyVariant.empty => (
        'Your library is empty',
        'Use "Add to library" in Settings → My Media to get started.',
      ),
      _EmptyVariant.allHidden => (
        'All your lists are hidden',
        'Enable a list in Settings → My Media to show it here.',
      ),
    };
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.play_circle_outline, size: 64, color: t.accent),
          const SizedBox(height: 16),
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: t.bone,
            ),
          ),
          const SizedBox(height: 8),
          Text(hint, style: TextStyle(fontSize: 12, color: t.ash)),
        ],
      ),
    );
  }
}
