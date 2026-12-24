class ProfileTrack {
  final String source;
  final String id;
  final String title;
  final String artist;
  final String? artwork;
  final double durationSec;

  const ProfileTrack({
    required this.source,
    required this.id,
    required this.title,
    required this.artist,
    this.artwork,
    required this.durationSec,
  });

  factory ProfileTrack.fromJson(Map<String, dynamic> j) {
    return ProfileTrack(
      source: j['source'] is String ? j['source'] as String : 'local',
      id: j['id'] is String ? j['id'] as String : '',
      title: j['title'] is String ? j['title'] as String : '',
      artist: j['artist'] is String ? j['artist'] as String : '',
      artwork: j['artwork'] is String ? j['artwork'] as String : null,
      durationSec: j['duration_sec'] is num ? (j['duration_sec'] as num).toDouble() : 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'source': source,
      'id': id,
      'title': title,
      'artist': artist,
      'artwork': artwork,
      'duration_sec': durationSec,
    };
  }
}

class ProfileStats {
  final double hours;
  final int plays;
  final List<(String, int)> topArtists;
  final List<double>? weekHours;

  const ProfileStats({
    required this.hours,
    required this.plays,
    this.topArtists = const [],
    this.weekHours,
  });
}

/// What the profile page shows; everything comes from this computer.
class Profile {
  final String name;
  final String avatarUrl;
  final String? bannerUrl;
  final String? bio;
  final ProfileTrack? currentTrack;
  final List<ProfileTrack> showcase;
  final ProfileStats stats;

  const Profile({
    required this.name,
    this.avatarUrl = '',
    this.bannerUrl,
    this.bio,
    this.currentTrack,
    this.showcase = const [],
    this.stats = const ProfileStats(hours: 0, plays: 0),
  });

  Profile copyWith({List<ProfileTrack>? showcase, ProfileStats? stats}) => Profile(
        name: name,
        avatarUrl: avatarUrl,
        bannerUrl: bannerUrl,
        bio: bio,
        currentTrack: currentTrack,
        showcase: showcase ?? this.showcase,
        stats: stats ?? this.stats,
      );
}
