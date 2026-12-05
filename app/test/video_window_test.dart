import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// The widget half of mpv's own X11 window: the surface rectangle and the
/// cut-outs sent to the platform side.
void main() {
  const channel = MethodChannel('com.alexmercerind/media_kit_video');
  final updates = <Map<Object?, Object?>>[];
  final destroyed = <Object?>[];

  setUp(() {
    updates.clear();
    destroyed.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'VideoWindow.Supported':
          return true;
        case 'VideoWindow.Create':
          return 77;
        case 'VideoWindow.Update':
          updates.add(call.arguments as Map<Object?, Object?>);
          return null;
        case 'VideoWindow.Destroy':
          destroyed.add((call.arguments as Map)['xid']);
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Widget app({required bool hole}) => MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(top: 50),
            child: VideoWindowSurface(
              child: Stack(
                children: [
                  if (hole)
                    const Positioned(
                      left: 10,
                      top: 20,
                      width: 100,
                      height: 40,
                      child: VideoWindowHole(child: SizedBox.expand()),
                    ),
                ],
              ),
            ),
          ),
        ),
      );

  testWidgets('places the window on the surface and cuts out the holes',
      (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.runAsync(VideoWindow.init);
    expect(VideoWindow.supported, isTrue);
    final xid = await tester.runAsync(VideoWindow.create);
    expect(xid, 77);

    await tester.pumpWidget(app(hole: false));
    await tester.pump();
    // 400×300 logical at 2x; the surface starts 50 logical px down.
    expect(updates.last['xid'], 77);
    expect(updates.last['visible'], true);
    expect(updates.last['x'], 0);
    expect(updates.last['y'], 100);
    expect(updates.last['width'], 800);
    expect(updates.last['height'], 500);
    expect(updates.last['holes'], isEmpty);

    await tester.pumpWidget(app(hole: true));
    await tester.pump();
    // Hole rectangles are in the same physical view coordinates.
    expect(updates.last['holes'], [20, 140, 200, 80]);

    // An unchanged layout sends nothing new.
    final count = updates.length;
    await tester.pump(const Duration(milliseconds: 600));
    expect(updates.length, count);

    // A page pushed above the player hides the window.
    final context = tester.element(find.byType(VideoWindowSurface));
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold()),
    );
    await tester.pumpAndSettle();
    expect(updates.last['visible'], false);

    // The surface going away hides it too.
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    expect(updates.last['visible'], true);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    expect(updates.last['visible'], false);

    await tester.runAsync(() => VideoWindow.destroy(77));
    expect(destroyed, [77]);
    expect(VideoWindow.xid, isNull);
    await tester.runAsync(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    VideoWindow.supported = false;
  });
}
