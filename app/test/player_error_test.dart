import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:watchit/screens/player_screen.dart';
import 'package:watchit/services/embedded_client.dart';
import 'package:watchit/theme/tokens.dart';

void main() {
  group('connectivityErrorFor', () {
    test('healthy client keeps the raw player error', () {
      expect(
        connectivityErrorFor(const ClientHealth(state: 'ready', peers: 5)),
        isNull,
      );
    });

    test('ready with zero peers rewords (the VPN-blocking case)', () {
      final e =
          connectivityErrorFor(const ClientHealth(state: 'ready', peers: 0));
      expect(e, isNotNull);
      expect(e!.title, "Can't reach the Autonomi network");
      expect(e.message, contains('VPN'));
      expect(e.message, contains('Connected'));
    });

    test('connecting rewords with the wait-for-connection advice', () {
      final e = connectivityErrorFor(
        const ClientHealth(state: 'connecting', attempts: 2),
      );
      expect(e, isNotNull);
      expect(e!.title, "Can't reach the Autonomi network");
      expect(e.message, contains('VPN'));
    });

    test('paused gets its own settings-pointing message', () {
      final e = connectivityErrorFor(const ClientHealth(state: 'paused'));
      expect(e, isNotNull);
      expect(e!.message, contains('paused'));
      expect(e.message, contains('Settings'));
      expect(e.message, isNot(contains('VPN')));
    });

    test('error and unavailable states reword too', () {
      for (final state in ['error', 'unavailable']) {
        expect(
          connectivityErrorFor(ClientHealth(state: state)),
          isNotNull,
          reason: state,
        );
      }
    });
  });

  group('waitWhileConnecting', () {
    test('returns at once when the client is ready or unavailable', () async {
      for (final state in ['ready', 'paused', 'unavailable', 'error']) {
        var calls = 0;
        final waited = await waitWhileConnecting(
          probe: () async {
            calls++;
            return ClientHealth(state: state, peers: 3);
          },
          onWaiting: (_) => fail('must not wait'),
        );
        expect(waited, isFalse);
        expect(calls, 1);
      }
    });

    test('waits through connecting and reports each reading', () async {
      var calls = 0;
      final seen = <int>[];
      final waited = await waitWhileConnecting(
        interval: const Duration(milliseconds: 1),
        probe: () async {
          calls++;
          return calls < 4
              ? ClientHealth(state: 'connecting', attempts: calls)
              : const ClientHealth(state: 'ready', peers: 5);
        },
        onWaiting: (h) => seen.add(h.attempts),
      );
      expect(waited, isTrue);
      expect(seen, [1, 2, 3]);
    });

    test('gives up after the timeout and when cancelled', () async {
      var calls = 0;
      await waitWhileConnecting(
        interval: const Duration(milliseconds: 1),
        timeout: const Duration(milliseconds: 5),
        probe: () async {
          calls++;
          return const ClientHealth(state: 'connecting');
        },
      );
      expect(calls, 6);
      calls = 0;
      await waitWhileConnecting(
        interval: const Duration(milliseconds: 1),
        cancelled: () => calls >= 2,
        probe: () async {
          calls++;
          return const ClientHealth(state: 'connecting');
        },
      );
      expect(calls, 2);
    });
  });

  testWidgets('ConnectingOverlay names the wait and the attempt', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: wiTheme(WiTokens.dark, brightness: Brightness.dark),
      home: const Scaffold(body: ConnectingOverlay(attempts: 3)),
    ));
    expect(find.text('Connecting to the Autonomi network…'), findsOneWidget);
    expect(find.textContaining('attempt 3'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}
