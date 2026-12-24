import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waveform/desktop/desktop_motion.dart';
import 'package:waveform/i18n.dart';
import 'package:waveform/profile_model.dart';
import 'package:waveform/profile_view.dart';

void main() {
  setUp(() {
    appLang.value = 'pt';
  });

  test('Profile.fromJson parses followers, following_users, and followed_artists with privacy', () {
    final p = Profile.fromJson({
      'id': 7,
      'name': 'Alex',
      'username': 'alex',
      'friends_count': 2,
      'followers_count': 1,
      'following_count': 1,
      'followers': [
        {'id': 11, 'name': 'Max', 'username': 'max'},
      ],
      'following_users': [
        {'id': 12, 'name': 'Kate', 'username': 'kate'},
      ],
      'followed_artists': [
        {'source': 'soundcloud', 'name': 'Lil Peep', 'avatar': ''},
        {'source': 'youtube', 'name': 'Nirvana', 'avatar': ''},
      ],
    });

    expect(p.followers?.length, 1);
    expect(p.followers?.first.username, 'max');
    expect(p.followingUsers?.length, 1);
    expect(p.followingUsers?.first.username, 'kate');
    expect(p.followedArtists?.length, 2);

    final hiddenSocial = asSeenBy(
      p,
      const ProfilePrivacy(social: Vis.nobody, follows: Vis.everyone),
      isFriend: false,
    );
    expect(hiddenSocial.followingUsers, isNull);
    expect(hiddenSocial.followers, isNull);
    expect(hiddenSocial.followedArtists?.length, 2);
  });

  testWidgets('ProfileView sums user subscriptions and followed artists in counter', (tester) async {
    final p = Profile(
      id: 1,
      name: 'Polyhrom',
      username: 'polyhrom',
      friendsCount: 3,
      followersCount: 2,
      followingCount: 1,
      followedArtists: const [
        ProfileArtist(source: 'soundcloud', name: 'Lil Peep'),
        ProfileArtist(source: 'youtube', name: 'FACE'),
      ],
    );

    var openedFollowing = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfileView(
            profile: p,
            own: true,
            onOpenFollowing: () => openedFollowing = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1 outgoing user + 2 followed artists = 3 seguindo
    expect(find.text('3'), findsAtLeastNWidgets(2));
    expect(find.text('seguindo'), findsOneWidget);

    await tester.tap(find.text('3').last);
    await tester.pump();
    expect(openedFollowing, isTrue);
  });

  testWidgets('showSubscriptionsSheet splits into Amigos and Artistas pills and toggles cleanly', (tester) async {
    final toggled = <(String, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showSubscriptionsSheet(
                ctx,
                people: const [
                  ProfileUser(id: 10, name: 'Dima', username: 'dima'),
                ],
                artists: const [
                  ProfileArtist(source: 'soundcloud', name: 'Lil Peep'),
                  ProfileArtist(source: 'youtube', name: 'Nirvana'),
                ],
                own: true,
                onToggleArtistFollow: (a, follow) async {
                  toggled.add((a.name, follow));
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Seguindo'), findsOneWidget);
    expect(find.text('Amigos'), findsOneWidget);
    expect(find.text('Artistas'), findsOneWidget);
    // Default section is Amigos since people is non-empty.
    expect(find.text('Dima'), findsOneWidget);
    expect(find.text('Lil Peep'), findsNothing);

    // Switch to Artistas pill.
    await tester.tap(find.text('Artistas'));
    await tester.pumpAndSettle();
    expect(find.text('Lil Peep'), findsOneWidget);
    expect(find.text('Nirvana'), findsOneWidget);
    expect(find.text('Dima'), findsNothing);

    // Toggle artist follow button.
    await tester.tap(find.text('Seguindo').at(1));
    await tester.pumpAndSettle();
    expect(toggled, [('Lil Peep', false)]);
    expect(find.text('Seguir'), findsOneWidget);
  });

  testWidgets('showSubscriptionsSheet auto-selects Artistas when user subscriptions list is empty', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showSubscriptionsSheet(
                ctx,
                people: const [],
                artists: const [
                  ProfileArtist(source: 'soundcloud', name: 'Killstation'),
                ],
                own: false,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Killstation'), findsOneWidget);
    await tester.tap(find.text('Amigos'));
    await tester.pumpAndSettle();
    expect(find.text('Não segue nenhum amigo'), findsOneWidget);
  });

  testWidgets('DesktopHorizontalTabTransition uses Clip.none when settled so borders/shadows never clip', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: DesktopHorizontalTabTransition(
            tabIndex: 0,
            child: SizedBox(width: 400, height: 100),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final clip = tester.widget<ClipRect>(find.byType(ClipRect));
    expect(clip.clipBehavior, Clip.none);
  });
}
