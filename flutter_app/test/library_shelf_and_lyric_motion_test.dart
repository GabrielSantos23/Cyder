import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderPointerListener;
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/client_album_resolver.dart' show ArtistAlbumSummary;
import 'package:waveform/desktop/desktop_player_bar.dart';
import 'package:waveform/desktop/desktop_theme_tokens.dart';
import 'package:waveform/desktop/library_shelf.dart';
import 'package:waveform/desktop/lyric_motion.dart';
import 'package:waveform/src/rust/api/library.dart' show LyricLine;
import 'package:waveform/word_lyrics.dart';

void main() {
  test('back and forward go through the pages as they were opened', () {
    final nav = DesktopNavController();
    nav.selectTab(DesktopNavTab.library);
    nav.openPlaylist('p1');
    nav.openArtistView('A');
    nav.openArtistView('B');
    nav.setSideMode(DesktopSideMode.queue); // not a page
    nav.goBack();
    expect(nav.activeArtistName, 'A');
    nav.goBack();
    expect((nav.tab, nav.activePlaylistId), (DesktopNavTab.library, 'p1'));
    nav.goForward();
    nav.goForward();
    expect((nav.tab, nav.activeArtistName), (DesktopNavTab.artist, 'B'));
    expect(nav.canGoForward, isFalse);
    nav.goBack();
    nav.selectTab(DesktopNavTab.home);
    expect(nav.canGoForward, isFalse, reason: 'a new page drops the ones ahead');
    for (var i = 0; i < 4; i++) {
      nav.goBack();
    }
    expect((nav.tab, nav.canGoBack), (DesktopNavTab.home, false));
  });

  test('pins and recent items', () {
    const album = ArtistAlbumSummary(
      id: 'spotify:playlist:x', source: 'spotify', catalogId: 'x', //
      title: 'Manhã', artist: 'Eu', year: 2020, kind: 'playlist',
    );
    final item = ShelfItem.fromJson(ShelfItem.catalog(album).toJson());
    expect(item, ShelfItem.catalog(album));
    expect((item.catalog!.catalogId, item.catalog!.kind, item.isPlaylist), ('x', 'playlist', true));

    togglePinned(item);
    expect(pinnedShelf.value, [item]);
    togglePinned(item);
    expect(pinnedShelf.value, isEmpty);

    for (var i = 0; i < maxRecents + 3; i++) {
      noteRecent(ShelfItem.playlist('$i', 'P$i'));
    }
    noteRecent(const ShelfItem.playlist('9', 'P9'));
    expect(recentShelf.value.first.id, '9');
    expect(recentShelf.value.length, maxRecents);
    expect(recentShelf.value.where((i) => i.id == '9').length, 1);

    expect(shelfMatches('Canção da MANHÃ', ' cancao '), isTrue);
    expect(shelfMatches('Noite', 'dia'), isFalse);
  });

  group('lyrics', () {
    const lines = <LyricLine>[
      WordLine(timeSec: 10, text: 'a', words: [LyricWord(10, 14, 'a')]),
      WordLine(timeSec: 13, text: 'b', words: [LyricWord(13, 15, 'b')]),
      WordLine(timeSec: 25, text: 'c', words: [LyricWord(25, 26, 'c')]),
    ];

    test('lines sung over each other are lit together', () {
      expect(litLines(lines, 9), isEmpty);
      expect(litLines(lines, 12), [0]);
      expect(litLines(lines, 13.5), [0, 1]);
      expect(litLines(lines, 14.5), [1]);
      expect(nextLyricChange(lines, 12), 12.5);
    });

    test('a line and its translation at the same time are one', () {
      const l = [
        LyricLine(timeSec: 1, text: 'x'),
        LyricLine(timeSec: 1.02, text: 'tr'),
        LyricLine(timeSec: 5, text: 'y'),
      ];
      expect(litLines(l, 2), [0, 1]);
      expect(litLines(l, 5), [2]);
    });

    test('long silences become breaks', () {
      expect(
        [for (final l in withBreaks(lines)) (l.timeSec, l.text)],
        [(0.0, '♪'), (10.0, 'a'), (13.0, 'b'), (15.0, '♪'), (25.0, 'c')],
      );
      const plain = [LyricLine(timeSec: 30, text: 'x')];
      expect(withBreaks(plain), same(plain));
    });

    test('lines trail the one scrolled to, as in cyder', () {
      expect(lyricScrollSeconds(0, 100), closeTo(0.750 + 0.0554518 + 0.02, 1e-6));
      expect(lyricScrollSeconds(-3, 100), closeTo(0.810, 1e-9));
      expect(lyricScrollSeconds(3, 100), greaterThan(lyricScrollSeconds(1, 100)));
      final a = LyricScroll(100, 2)..start = Duration.zero;
      expect(a.offsetOf(2, Duration.zero), 100);
      expect(a.offsetOf(2, const Duration(seconds: 2)), closeTo(0, 1e-6));
    });

    test('a word lights up from its start to a little after its end', () {
      expect(wordSweep(-0.1, 1).to, lessThan(0));
      expect(wordSweep(1.5, 1).from, closeTo(1.4, 1e-9));
      expect(letterFloat(-5, 1, 0, 4).lift, 0);
      expect(letterFloat(9, 1, 3, 4).lift, closeTo(0.02, 1e-9));
    });
  });

  testWidgets('the player keeps clicks and the wheel from the page under it', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var taps = 0;
    var wheels = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: (_) => wheels++,
                onPointerDown: (_) => taps++,
              ),
            ),
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: DesktopPlayerBar(
                nav: DesktopNavController(),
                topHeadroom: DesktopPlayerBar.defaultTopHeadroom,
                bottomHeadroom: DesktopPlayerBar.defaultBottomHeadroom,
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));
    final bar = tester.getRect(find.byKey(const ValueKey('desktop_player_bar_container')));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    for (var x = bar.left + 20; x < bar.right - 10; x += 40) {
      final at = Offset(x, bar.bottom - 8);
      mouse.hover(at);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 40)));
      final hit = tester.hitTestOnBinding(at);
      expect(hit.path.any((e) => e.target is RenderPointerListener &&
          (e.target as RenderPointerListener).onPointerSignal != null &&
          (e.target as RenderPointerListener).size.height > 400), isFalse);
    }
    expect((taps, wheels), (0, 0));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
