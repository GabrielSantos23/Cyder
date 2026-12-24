import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/desktop_player_bar.dart';
import 'package:waveform/desktop/win_platform_service.dart';

void main() {
  testWidgets('the mini player fits its window and the app comes back as it was',
      (tester) async {
    final win = WinPlatformService.instance;
    addTearDown(() => win.miniPlayer.value = false);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 820);
    addTearDown(tester.view.reset);
    final sizes = <Size>[];
    await tester.pumpWidget(MaterialApp(
      builder: (_, child) => MiniPlayerHost(child: child!),
      home: Scaffold(
        body: LayoutBuilder(builder: (_, c) {
          sizes.add(c.biggest);
          return const TextField();
        }),
      ),
    ));
    await tester.enterText(find.byType(TextField), 'typed');

    win.miniPlayer.value = true;
    await tester.pump();
    tester.view.physicalSize = miniPlayerSize;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(DesktopMiniPlayer)), miniPlayerSize);
    expect(find.byType(TextField), findsNothing);

    tester.view.physicalSize = const Size(1280, 820);
    await tester.pump();
    win.miniPlayer.value = false;
    await tester.pump();
    expect(find.byType(DesktopMiniPlayer), findsNothing);
    expect(find.text('typed'), findsOneWidget);
    expect(sizes.toSet(), {const Size(1280, 820)});
  });
}
