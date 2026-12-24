
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/music_folder.dart'
    show isPlaceholderArtistName, isPlaceholderOfflineTrack, parseMirroredTrackFilename;
import 'package:waveform/selection.dart' show TrackSelection;
import 'package:waveform/src/rust/api/core.dart' show Track;
import 'package:waveform/year_review_data.dart';
import 'package:waveform/year_review_page.dart';

void main() {

  group('Year in Review 2026 window & analytics', () {
    test('opens automatically on Dec 31, 2026 through Jan 15, 2027', () {
      expect(isYearReviewWindowOpen(DateTime(2026, 12, 30, 23, 59, 59)), isFalse);
      expect(isYearReviewWindowOpen(DateTime(2026, 12, 31, 0, 0, 0)), isTrue);
      expect(isYearReviewWindowOpen(DateTime(2027, 1, 1, 12, 0, 0)), isTrue);
      expect(isYearReviewWindowOpen(DateTime(2027, 1, 15, 23, 59, 59)), isTrue);
      expect(isYearReviewWindowOpen(DateTime(2027, 1, 16, 0, 0, 0)), isFalse);

    });

    test('computes consecutive listening streak accurately', () {
      expect(
        computeLongestStreak(['2026-12-01', '2026-12-02', '2026-12-03', '2026-12-05', '2026-12-06']),
        3,
      );
      expect(computeLongestStreak(const []), 0);
    });

    testWidgets('YearReviewPage navigates all 7 slides cleanly without overflow', (tester) async {
      final sample = YearReviewData(
        year: 2026,
        displayName: 'Polyhrom',
        totalPlays: 482,
        totalHours: 31.4,
        topArtists: const [
          ('Lil Peep', 124),
          ('Brennan Savage', 88),
          ('Juice WRLD', 64),
          ('Nirvana', 41),
        ],
        topTracks: const [
          (
            Track(
              source: 'soundcloud',
              id: 't1',
              title: 'Waste of Time',
              artist: 'Brennan Savage',
              durationSec: 168,
              url: '',
            ),
            42,
          ),
          (
            Track(
              source: 'soundcloud',
              id: 't2',
              title: 'Witchblades',
              artist: 'Lil Peep',
              durationSec: 163,
              url: '',
            ),
            37,
          ),
        ],
        dayParts: const [0.38, 0.12, 0.22, 0.28],
        likesCount: 94,
        playlistsCount: 6,
        followedCount: 14,
        activeDays: 112,
        longestStreakDays: 19,
        peakMonth: 11,
        collageArtworks: const [],
        archetype: pickYearReviewArchetype(
          totalPlays: 482,
          totalHours: 31.4,
          topArtists: const [('Lil Peep', 124)],
          dayParts: const [0.38, 0.12, 0.22, 0.28],
          likesCount: 94,
          playlistsCount: 6,
        ),
        dominantDayPartIndex: 0,
      );

      tester.view.physicalSize = const Size(920, 853);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: YearReviewPage(initialData: sample),
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Polyhrom'), findsOneWidget);

      // Step through all 6 transitions to reach the final share card (Slide 7)
      for (var s = 0; s < 6; s++) {
        await tester.tap(find.text('Avançar'));
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(find.text('Salvar PNG'), findsOneWidget);
      expect(find.text('Compartilhar'), findsOneWidget);
    });
  });

  group('TrackSelection drag-to-select & offline placeholder filtering', () {
    test('startDragSelect + updateDragSelect selects and reverses range accurately', () {
      final list = [
        for (var i = 0; i < 6; i++)
          Track(
            source: 'soundcloud',
            id: 't$i',
            title: 'Song $i',
            artist: 'Artist $i',
            durationSec: 180,
            url: '',
          ),
      ];
      final sel = TrackSelection(allTracks: () => list);
      sel.startDragSelect(list[1]);
      expect(sel.count, 1);
      expect(sel.has(list[1]), isTrue);

      // Drag down to index 4 -> selects 1..4
      expect(sel.updateDragSelect(list[4], list), isTrue);
      expect(sel.count, 4);
      expect([for (var i = 0; i < 6; i++) sel.has(list[i])], [false, true, true, true, true, false]);

      // Drag back up to index 2 -> cleanly restores 3 and 4
      expect(sel.updateDragSelect(list[2], list), isTrue);
      expect(sel.count, 2);
      expect([for (var i = 0; i < 6; i++) sel.has(list[i])], [false, true, true, false, false, false]);
      sel.endDragSelect();

      // Drag starting on already-selected item deselects swept range
      sel.startDragSelect(list[1]);
      sel.updateDragSelect(list[2], list);
      expect(sel.count, 0);
      sel.dispose();
    });

    test('placeholder filters catch soundcloud/Faixa baixada stubs and parseMirroredTrackFilename recovers real tags', () {
      expect(isPlaceholderOfflineTrack('Faixa baixada', 'soundcloud'), isTrue);
      expect(isPlaceholderArtistName('soundcloud'), isTrue);
      expect(isPlaceholderOfflineTrack('Waste of Time', 'Brennan Savage'), isFalse);
      final parsed = parseMirroredTrackFilename('Brennan Savage - Waste of Time.m4a');
      expect(parsed?.artist, 'Brennan Savage');
      expect(parsed?.title, 'Waste of Time');
    });
  });
}
