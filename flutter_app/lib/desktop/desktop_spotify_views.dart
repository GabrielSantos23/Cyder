// What only Spotify has: its browse area, podcasts and audiobooks, the account's library
// with folders, credits, concerts, and listening with friends.
part of 'desktop_search_and_detail_views.dart';

/// Loads something from Spotify and shows it, or why it is not there.
class _SpotifyLoad<T> extends StatefulWidget {
  const _SpotifyLoad({super.key, required this.load, required this.builder, this.quiet = false});

  final Future<T> Function() load;
  final Widget Function(BuildContext context, T found) builder;

  /// An extra of a page: shows nothing until it is there.
  final bool quiet;

  @override
  State<_SpotifyLoad<T>> createState() => _SpotifyLoadState<T>();
}

class _SpotifyLoadState<T> extends State<_SpotifyLoad<T>> {
  late Future<T> _found = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: _found,
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.done && snap.hasData) {
            return widget.builder(context, snap.data as T);
          }
          if (widget.quiet) return const SizedBox.shrink();
          if (snap.hasError) {
            debugPrint('spotify page: ${snap.error}');
            return _SpotifyMessage(
              tr('Não foi possível carregar do Spotify'),
              action: tr('Tentar de novo'),
              onAction: () => setState(() {
                _found = widget.load();
              }),
            );
          }
          return const Padding(
            padding: EdgeInsets.all(48),
            child: Center(child: PolyLiquidLoader()),
          );
        },
      );
}

class _SpotifyMessage extends StatelessWidget {
  const _SpotifyMessage(this.text, {this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (action != null) ...[
                const SizedBox(height: 8),
                TextButton(onPressed: onAction, child: Text(action!)),
              ],
            ],
          ),
        ),
      );
}

TextStyle? _spotifyHeading(BuildContext context) =>
    Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 19, fontWeight: FontWeight.w700);

/// Shows the result of a change on the account; [failed] tells what did not work.
Future<bool> _onAccount(BuildContext context, Future<void> Function() change,
    {String? done, String? failed}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await change();
    if (done != null) messenger?.showSnackBar(SnackBar(content: Text(done)));
    return true;
  } catch (e) {
    debugPrint('spotify change: $e');
    messenger?.showSnackBar(
      SnackBar(content: Text(failed ?? tr('O Spotify não aceitou a mudança. Tente de novo'))),
    );
    return false;
  }
}

// ───────────────────────── Browse ─────────────────────────

/// A colour of Spotify on which white text can be read.
Color readableUnderWhite(String hex) {
  var c = Color(0xFF000000 | (int.tryParse(hex.replaceFirst('#', ''), radix: 16) ?? 0x333333));
  // WCAG: 4.5 to 1 against white.
  while (1.05 / (c.computeLuminance() + 0.05) < 4.5) {
    c = Color.lerp(c, Colors.black, 0.08)!;
  }
  return c;
}

class _SpotifyCategories extends StatelessWidget {
  const _SpotifyCategories({required this.items, required this.nav});

  final List<SpotifyCategory> items;
  final DesktopNavController nav;

  @override
  Widget build(BuildContext context) => GridView.builder(
        shrinkWrap: true,
        primary: false,
        padding: EdgeInsets.zero,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 220,
          mainAxisExtent: 104,
          mainAxisSpacing: 14,
          crossAxisSpacing: 14,
        ),
        itemCount: items.length,
        itemBuilder: (context, i) {
          final c = items[i];
          return Material(
            color: readableUnderWhite(c.color),
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                tick();
                nav.openCollectionView(c);
              },
              child: Stack(
                children: [
                  if (_canLoadArtUrl(c.artwork))
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.only(topLeft: Radius.circular(8)),
                        child: SizedBox.square(dimension: 64, child: artImage(c.artwork!, size: 64)),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    child: Text(
                      c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
}

/// The genres, moods and charts under the search box.
class _SpotifyBrowseStart extends StatelessWidget {
  const _SpotifyBrowseStart({required this.nav});

  final DesktopNavController nav;

  static Future<SpotifyBrowsePage>? _page;
  static String? _lang;

  Future<SpotifyBrowsePage> _load() {
    if (_lang != appLang.value) _page = null;
    _lang = appLang.value;
    final page = _page ??= spotifyBrowse();
    page.then<void>((_) {}, onError: (_) {
      if (identical(page, _page)) _page = null;
    });
    return page;
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Navegar por tudo'), style: _spotifyHeading(context)),
          const SizedBox(height: 12),
          _SpotifyLoad(
            key: ValueKey(appLang.value),
            load: _load,
            builder: (_, page) => _SpotifyCategories(items: page.categories, nav: nav),
          ),
        ],
      );
}

/// A genre, mood or chart.
class DesktopSpotifyCategoryView extends StatelessWidget {
  const DesktopSpotifyCategoryView({super.key, required this.nav, required this.category});

  final DesktopNavController nav;
  final SpotifyCategory category;

  @override
  Widget build(BuildContext context) => CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 16),
            sliver: SliverList.list(
              children: [
                Align(alignment: Alignment.centerLeft, child: _DesktopBackPill(onTap: nav.goBack)),
                const SizedBox(height: 16),
                Text(
                  category.title,
                  style: Theme.of(context)
                      .textTheme
                      .headlineLarge
                      ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.8),
                ),
              ],
            ),
          ),
          _SpotifyLoadSliver(
            key: ValueKey(category.uri),
            load: () => spotifyBrowse(uri: category.uri),
            builder: (page) => [
              if (page.shelves.isEmpty && page.categories.isEmpty)
                SliverToBoxAdapter(child: _SpotifyMessage(tr('Nada encontrado'))),
              for (final shelf in page.shelves) ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(22, 8, 22, 12),
                  sliver: SliverToBoxAdapter(
                    child: Text(shelf.title, style: _spotifyHeading(context)),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
                  sliver: SpotifyItemsGrid(items: shelf.items, nav: nav),
                ),
              ],
              if (page.categories.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  sliver: SliverToBoxAdapter(
                    child: _SpotifyCategories(items: page.categories, nav: nav),
                  ),
                ),
            ],
          ),
          const SliverToBoxAdapter(child: SizedBox(height: DesktopTokens.pageEndPadding)),
        ],
      );
}

class _SpotifyLoadSliver<T> extends StatefulWidget {
  const _SpotifyLoadSliver({super.key, required this.load, required this.builder});

  final Future<T> Function() load;
  final List<Widget> Function(T found) builder;

  @override
  State<_SpotifyLoadSliver<T>> createState() => _SpotifyLoadSliverState<T>();
}

class _SpotifyLoadSliverState<T> extends State<_SpotifyLoadSliver<T>> {
  T? _found;

  @override
  Widget build(BuildContext context) {
    final found = _found;
    if (found != null) return SliverMainAxisGroup(slivers: widget.builder(found));
    return SliverToBoxAdapter(
      child: _SpotifyLoad<T>(
        load: () async {
          final found = await widget.load();
          if (mounted) setState(() => _found = found);
          return found;
        },
        builder: (_, _) => const SizedBox.shrink(),
      ),
    );
  }
}

// ───────────────────────── Podcasts and audiobooks ─────────────────────────

/// `yyyy-mm-dd` in the UI's language; anything else as it came.
String spotifyDate(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return iso;
  const pt = ['jan.', 'fev.', 'mar.', 'abr.', 'mai.', 'jun.', 'jul.', 'ago.', 'set.', 'out.', 'nov.', 'dez.'];
  const en = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return appLang.value == 'en'
      ? '${en[d.month - 1]} ${d.day}, ${d.year}'
      : '${d.day} de ${pt[d.month - 1]} de ${d.year}';
}

String _minutes(double sec) {
  final m = math.max(1, (sec / 60).round());
  return m < 60 ? '$m min' : '${m ~/ 60} h ${m % 60} min';
}

/// An episode of a podcast or a chapter of an audiobook.
class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.episode,
    required this.current,
    required this.playing,
    required this.onTap,
    this.showName = false,
  });

  final SpotifyEpisode episode;
  final bool current;
  final bool playing;
  final VoidCallback onTap;
  final bool showName;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = episode.track;
    final left = t.durationSec - episode.resumeSec;
    final facts = [
      if (showName && t.artist.isNotEmpty) t.artist,
      if (episode.date.isNotEmpty) spotifyDate(episode.date),
      if (!episode.playable)
        tr('Só para quem comprou')
      else if (episode.finished)
        tr('Concluído')
      else if (episode.resumeSec > 0)
        tr('Faltam {t}').replaceAll('{t}', _minutes(left))
      else if (t.durationSec > 0)
        _minutes(t.durationSec),
    ].join(' · ');
    return Opacity(
      opacity: episode.playable ? 1 : 0.6,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: episode.playable ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox.square(
                dimension: 36,
                child: Icon(
                  !episode.playable
                      ? Icons.lock_outline_rounded
                      : playing
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                  size: 24,
                  color: current ? cs.primary : cs.onSurface,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: current ? cs.primary : cs.onSurface,
                      ),
                    ),
                    if (episode.description.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        episode.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, height: 1.35, color: cs.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(facts, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                    if (episode.resumeSec > 0 && !episode.finished && t.durationSec > 0) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: 160,
                        child: LinearProgressIndicator(
                          value: (episode.resumeSec / t.durationSec).clamp(0.0, 1.0),
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(2),
                          backgroundColor: cs.onSurface.withValues(alpha: 0.12),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A podcast or an audiobook.
class DesktopSpotifyShowView extends StatefulWidget {
  const DesktopSpotifyShowView({super.key, required this.nav, required this.show});

  final DesktopNavController nav;
  final ArtistAlbumSummary show;

  @override
  State<DesktopSpotifyShowView> createState() => _DesktopSpotifyShowViewState();
}

class _DesktopSpotifyShowViewState extends State<DesktopSpotifyShowView>
    with _TrackAudioFavoritesMixin<DesktopSpotifyShowView> {
  SpotifyShow? _show;
  List<SpotifyEpisode> _episodes = const [];
  bool _failed = false;
  bool _loadingMore = false;
  bool _allText = false;

  bool get _audiobook => (_show?.item.kind ?? widget.show.kind) == 'audiobook';

  @override
  void initState() {
    super.initState();
    _initTrackAudioAndFavs();
    spotifyLibrary.addListener(_onLibrary);
    unawaited(_load());
  }

  @override
  void dispose() {
    spotifyLibrary.removeListener(_onLibrary);
    _disposeTrackAudioAndFavs();
    super.dispose();
  }

  void _onLibrary() => setState(() {});

  Future<void> _load() async {
    setState(() => _failed = false);
    try {
      final show = await spotifyShow(id: widget.show.catalogId);
      if (!mounted) return;
      setState(() {
        _show = show;
        _episodes = show.episodes;
      });
    } catch (e) {
      debugPrint('spotify show: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    setState(() => _loadingMore = true);
    await _onAccount(context, () async {
      final next = await spotifyEpisodes(
        show_: widget.show.catalogId,
        audiobook: _audiobook,
        offset: _episodes.length,
      );
      if (mounted) setState(() => _episodes = [..._episodes, ...next]);
    }, failed: tr('Não foi possível carregar do Spotify'));
    if (mounted) setState(() => _loadingMore = false);
  }

  void _play(int i) => playSpotifyEpisodes(_episodes, i, playing: _isPlaying, current: _isTrackCurrent);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final cs = t.colorScheme;
    final show = _show;
    final item = show?.item;
    final art = item?.artwork ?? widget.show.artwork;
    final saved = isSavedOnSpotify('show', widget.show.catalogId) || (spotifyLibrary.value == null && (show?.saved ?? false));
    final more = show != null && _episodes.length < show.total;
    // Where the user stopped, or the first one.
    final next = math.max(0, _episodes.indexWhere((e) => e.playable && e.resumeSec > 0 && !e.finished));

    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, DesktopTokens.pageEndPadding),
      children: [
        Align(alignment: Alignment.centerLeft, child: _DesktopBackPill(onTap: widget.nav.goBack)),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox.square(
                dimension: 156,
                child: _canLoadArtUrl(art)
                    ? artImage(art!, size: 156)
                    : ColoredBox(
                        color: cs.surfaceContainerHigh,
                        child: Icon(Icons.podcasts_rounded, size: 56, color: cs.onSurfaceVariant),
                      ),
              ),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    (_audiobook ? tr('Audiolivro') : tr('Podcast')).toUpperCase(),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    item?.name ?? widget.show.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.headlineLarge
                        ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.8),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    item?.by ?? widget.show.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      _HeroPlayCircleButton(
                        enabled: _episodes.any((e) => e.playable),
                        onPressed: () => _play(next),
                      ),
                      _HeroTonalIconButton(
                        tooltip: saved ? tr('Remover da biblioteca') : tr('Salvar na biblioteca'),
                        icon: saved ? Icons.check_circle_rounded : Icons.add_circle_outline_rounded,
                        enabled: show != null,
                        onPressed: () {
                          tick();
                          unawaited(_onAccount(context, () => saveOnSpotify(item!, !saved)));
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        if (show != null && show.description.isNotEmpty) ...[
          const SizedBox(height: 20),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _allText = !_allText),
              child: Text(
                show.description,
                maxLines: _allText ? null : 3,
                overflow: _allText ? null : TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, height: 1.45, color: cs.onSurfaceVariant),
              ),
            ),
          ),
        ],
        const SizedBox(height: 24),
        if (_failed)
          _SpotifyMessage(
            tr('Não foi possível carregar do Spotify'),
            action: tr('Tentar de novo'),
            onAction: () => unawaited(_load()),
          )
        else if (show == null)
          const Padding(padding: EdgeInsets.all(48), child: Center(child: PolyLiquidLoader()))
        else ...[
          Text(_audiobook ? tr('Capítulos') : tr('Episódios'), style: _spotifyHeading(context)),
          const SizedBox(height: 8),
          for (var i = 0; i < _episodes.length; i++)
            _EpisodeRow(
              episode: _episodes[i],
              current: _isTrackCurrent(_episodes[i].track),
              playing: _isTrackPlaying(_episodes[i].track),
              onTap: () => _play(i),
            ),
          if (more)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Center(
                child: TextButton(
                  onPressed: _loadMore,
                  child: Text(_loadingMore ? tr('Carregando…') : tr('Carregar mais')),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

/// Plays the episode at [i] from where the user stopped, then the ones under it.
void playSpotifyEpisodes(
  List<SpotifyEpisode> all,
  int i, {
  required bool playing,
  required bool Function(Track) current,
}) {
  tick();
  final h = _safeAudio();
  if (h == null) return;
  final e = all[i];
  if (current(e.track)) {
    playing ? h.pause() : h.play();
    return;
  }
  unawaited(h.playList(
    [for (final x in all.skip(i)) if (x.playable) x.track],
    0,
    shuffle: false,
    startAt: Duration(milliseconds: e.finished ? 0 : (e.resumeSec * 1000).round()),
  ));
}

// ───────────────────────── The account's library ─────────────────────────

/// One thing the user can do with something of their library.
class SpotifyAction {
  const SpotifyAction(this.icon, this.label, this.run, {this.danger = false});
  final IconData icon;
  final String label;
  final Future<void> Function() run;
  final bool danger;
}

/// Everything the user can do with [item] on their account.
List<SpotifyAction> spotifyActions(BuildContext context, SpotifyItem item) {
  final liked = item.id == 'collection';
  if (liked) return const [];
  if (item.kind == 'folder') {
    return [
      SpotifyAction(
        Icons.folder_off_outlined,
        tr('Desfazer a pasta'),
        () => _onAccount(context, () => deleteFolderOnSpotify(item)),
        danger: true,
      ),
    ];
  }
  final mine = item.kind == 'playlist' ? savedPlaylist(item.id) : null;
  final saved = isSavedOnSpotify(item.kind, item.id);
  final folders = [
    for (final i in spotifyLibrary.value ?? const <SpotifyItem>[])
      if (i.kind == 'folder') i,
  ];
  Future<bool> remove() => _onAccount(context, () => saveOnSpotify(item, false));
  return [
    if (mine != null && mine.own) ...[
      SpotifyAction(Icons.edit_outlined, tr('Renomear'), () async {
        final name = await showDesktopPlaylistNameDialog(
          context,
          title: tr('Renomear a playlist'),
          confirmLabel: tr('Salvar'),
          initialValue: mine.name,
          trimResult: true,
        );
        if (name == null || name.isEmpty || name == mine.name || !context.mounted) return;
        await _onAccount(context, () => renameOnSpotify(mine, name));
      }),
      SpotifyAction(Icons.group_add_outlined, tr('Convidar colaboradores'), () async {
        await _onAccount(
          context,
          () async => Clipboard.setData(
            ClipboardData(text: await spotifyCollaborateLink(playlist: mine.id)),
          ),
          done: tr('Convite copiado. Quem abrir pode mudar a playlist; o link vale 7 dias'),
        );
      }),
    ],
    if (mine != null && (folders.isNotEmpty || mine.folder.isNotEmpty))
      SpotifyAction(Icons.drive_file_move_outlined, tr('Mover para uma pasta'), () async {
        final to = await showDialog<String>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: Text(tr('Mover para uma pasta')),
            children: [
              for (final (id, name) in [
                if (mine.folder.isNotEmpty) ('', tr('Fora de pastas')),
                for (final f in folders)
                  if (f.id != mine.folder) (f.id, f.name),
              ])
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(name),
                  ),
                ),
            ],
          ),
        );
        if (to == null || !context.mounted) return;
        await _onAccount(context, () => moveToFolderOnSpotify(mine, to));
      }),
    if (mine != null && mine.own)
      SpotifyAction(
        Icons.delete_outline_rounded,
        tr('Excluir'),
        () async {
          final yes = await showPolyConfirmDialog(
            context,
            title: tr('Excluir a playlist?'),
            message: tr('«{name}» sai da sua conta do Spotify em todos os aparelhos.')
                .replaceAll('{name}', mine.name),
            yesLabel: tr('Excluir'),
            isDanger: true,
          );
          if (yes && context.mounted) await remove();
        },
        danger: true,
      )
    else if (item.kind == 'artist')
      SpotifyAction(
        saved ? Icons.person_remove_outlined : Icons.person_add_alt_outlined,
        saved ? tr('Deixar de seguir') : tr('Seguir'),
        () => _onAccount(context, () => saveOnSpotify(item, !saved)),
      )
    else
      SpotifyAction(
        saved ? Icons.remove_circle_outline_rounded : Icons.add_circle_outline_rounded,
        saved ? tr('Remover da biblioteca') : tr('Salvar na biblioteca'),
        () => _onAccount(context, () => saveOnSpotify(item, !saved)),
      ),
  ];
}

PopupMenuItem<SpotifyAction> _actionEntry(BuildContext context, SpotifyAction a) {
  final color = a.danger ? Theme.of(context).colorScheme.error : null;
  return PopupMenuItem(
    value: a,
    child: Row(
      children: [
        Icon(a.icon, size: 18, color: color),
        const SizedBox(width: 10),
        Flexible(
          child: Text(a.label,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color)),
        ),
      ],
    ),
  );
}

Future<void> _showSpotifyActions(BuildContext context, SpotifyItem item, Offset at) async {
  if (!spotifyActive.value) return;
  final actions = spotifyActions(context, item);
  if (actions.isEmpty) return;
  final size = (Overlay.of(context).context.findRenderObject()! as RenderBox).size;
  final chosen = await showMenu<SpotifyAction>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, size.width - at.dx, size.height - at.dy),
    color: DesktopTokens.menuSurface(context),
    surfaceTintColor: Colors.transparent,
    shape: DesktopTokens.menuShape(context, radius: 16),
    items: [for (final a in actions) _actionEntry(context, a)],
  );
  if (chosen != null && context.mounted) await chosen.run();
}

/// Asks for a name and makes a playlist, or a folder, on the account.
/// Returns the new playlist.
Future<SpotifyItem?> createOnSpotify(BuildContext context, {bool folder = false}) async {
  final name = await showDesktopPlaylistNameDialog(
    context,
    title: folder ? tr('Nova pasta no Spotify') : tr('Nova playlist no Spotify'),
    confirmLabel: tr('Criar'),
    trimResult: true,
  );
  if (name == null || name.isEmpty || !context.mounted) return null;
  SpotifyItem? made;
  await _onAccount(context, () async {
    if (folder) {
      await spotifyCreateFolder(name: name);
      return loadSpotifyLibrary();
    }
    final id = await spotifyCreatePlaylist(name: name);
    final all = spotifyLibrary.value ?? const <SpotifyItem>[];
    made = SpotifyItem(
      id: id,
      kind: 'playlist',
      name: name,
      by: spotifyUser.value ?? '',
      canEdit: true,
      own: true,
      folder: '',
    );
    // After the liked songs, where Spotify puts it too.
    spotifyLibrary.value = [...all.take(1), made!, ...all.skip(1)];
  });
  return made;
}

enum _LibraryKind { playlists, albums, artists, shows }

/// The account's playlists with their folders, albums, artists and shows.
class SpotifyLibrarySection extends StatefulWidget {
  const SpotifyLibrarySection({super.key, required this.nav, required this.query, required this.side});

  final DesktopNavController nav;

  /// What was typed in the search box, in lower case.
  final String query;

  /// Space on both sides.
  final double side;

  @override
  State<SpotifyLibrarySection> createState() => _SpotifyLibrarySectionState();
}

class _SpotifyLibrarySectionState extends State<SpotifyLibrarySection> {
  // Kept while the user opens something and comes back.
  static _LibraryKind _kind = _LibraryKind.playlists;
  static String _folder = '';

  static bool _is(_LibraryKind k, SpotifyItem i) => switch (k) {
        _LibraryKind.playlists => i.kind == 'playlist' || i.kind == 'folder',
        _LibraryKind.albums => const {'album', 'single', 'ep'}.contains(i.kind),
        _LibraryKind.artists => i.kind == 'artist',
        _LibraryKind.shows => i.kind == 'show' || i.kind == 'audiobook',
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([spotifyLibrary, spotifyLibraryFailed]),
        builder: (context, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final library = spotifyLibrary.value;
    final all = library ?? const <SpotifyItem>[];
    final query = widget.query;
    final folder = all.where((i) => i.kind == 'folder' && i.id == _folder).firstOrNull;
    final inside = _kind == _LibraryKind.playlists && query.isEmpty;
    final items = [
      for (final i in all)
        if (query.isNotEmpty
            ? spotifySummary(i).title.toLowerCase().contains(query)
            : _is(_kind, i) && (!inside || i.folder == (folder?.id ?? '')))
          i,
    ];
    if (query.isNotEmpty && items.isEmpty) return const SliverToBoxAdapter();
    final names = {
      _LibraryKind.playlists: tr('Playlists'),
      _LibraryKind.albums: tr('Álbuns'),
      _LibraryKind.artists: tr('Artistas'),
      _LibraryKind.shows: tr('Podcasts e audiolivros'),
    };

    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(widget.side, 28, widget.side, 14),
          sliver: SliverList.list(
            children: [
              Text(tr('No Spotify'), style: _spotifyHeading(context)),
              if (query.isEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final k in _LibraryKind.values)
                      ChoiceChip(
                        label: Text(names[k]!),
                        selected: _kind == k,
                        showCheckmark: false,
                        onSelected: (_) {
                          tick();
                          setState(() => _kind = k);
                        },
                      ),
                    if (inside) ...[
                      TextButton.icon(
                        onPressed: () => unawaited(createOnSpotify(context)),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: Text(tr('Nova playlist')),
                      ),
                      TextButton.icon(
                        onPressed: () => unawaited(createOnSpotify(context, folder: true)),
                        icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                        label: Text(tr('Nova pasta')),
                      ),
                    ],
                  ],
                ),
                if (inside && folder != null) ...[
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _folder = ''),
                      icon: const Icon(Icons.chevron_left_rounded, size: 20),
                      label: Text(folder.name),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: widget.side),
          sliver: items.isNotEmpty
              ? SpotifyItemsGrid(
                  items: items,
                  nav: widget.nav,
                  onOpen: (i) {
                    if (i.kind != 'folder') return openSpotifyItem(widget.nav, i);
                    tick();
                    setState(() {
                      _kind = _LibraryKind.playlists;
                      _folder = i.id;
                    });
                    if (query.isNotEmpty) widget.nav.setSearchQuery('');
                  },
                )
              : SliverToBoxAdapter(
                  child: spotifyLibraryFailed.value
                      ? _SpotifyMessage(
                          tr('Não foi possível carregar a biblioteca do Spotify'),
                          action: tr('Tentar de novo'),
                          onAction: () => unawaited(loadSpotifyLibrary()),
                        )
                      : library == null
                          ? const Padding(
                              padding: EdgeInsets.all(48),
                              child: Center(child: PolyLiquidLoader()),
                            )
                          : Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Text(
                                folder != null && inside
                                    ? tr('Esta pasta está vazia')
                                    : tr('Nada salvo aqui ainda'),
                                style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant),
                              ),
                            ),
                ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: DesktopTokens.pageEndPadding)),
      ],
    );
  }
}

/// The account's buttons beside the play button of an album or playlist.
class _SpotifyHeroActions extends StatelessWidget {
  const _SpotifyHeroActions({required this.item, required this.nav});

  final SpotifyItem item;
  final DesktopNavController nav;

  Future<void> _run(SpotifyAction a) async {
    tick();
    await a.run();
    // Its page has nothing more to show.
    if (item.own && savedPlaylist(item.id) == null && nav.activeCatalogAlbum?.catalogId == item.id) {
      nav.goBack();
    }
  }

  @override
  Widget build(BuildContext context) {
    final actions = spotifyActions(context, item);
    if (actions.isEmpty) return const SizedBox.shrink();
    if (actions.length == 1) {
      return _HeroTonalIconButton(
        tooltip: actions.single.label,
        icon: isSavedOnSpotify(item.kind, item.id)
            ? Icons.check_circle_rounded
            : Icons.add_circle_outline_rounded,
        onPressed: () => unawaited(_run(actions.single)),
      );
    }
    return PopupMenuButton<SpotifyAction>(
      tooltip: tr('Mais'),
      shape: DesktopTokens.menuShape(context, radius: 16),
      color: DesktopTokens.menuSurface(context),
      surfaceTintColor: Colors.transparent,
      onSelected: (a) => unawaited(_run(a)),
      itemBuilder: (_) => [for (final a in actions) _actionEntry(context, a)],
      child: const IgnorePointer(
        child: _HeroTonalIconButton(tooltip: '', icon: Icons.more_horiz_rounded, onPressed: _nothing),
      ),
    );
  }

  static void _nothing() {}
}

// ───────────────────────── Concerts and credits ─────────────────────────

/// The artist's next concerts; nothing while there are none.
class _ArtistConcerts extends StatelessWidget {
  const _ArtistConcerts({super.key, required this.artist});

  final String artist;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _SpotifyLoad(
      quiet: true,
      load: () => spotifyConcerts(name: artist),
      builder: (context, found) => found.isEmpty
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 30),
                Text(tr('Próximos shows'), style: _spotifyHeading(context)),
                const SizedBox(height: 8),
                for (final c in found.take(8))
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => launchUrl(Uri.parse(c.url), mode: LaunchMode.externalApplication),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 130,
                            child: Text(
                              // The time is the venue's own, so it must not become the user's.
                              spotifyDate(c.date.split('T').first),
                              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              c.city.isEmpty ? c.title : '${c.city} · ${c.title}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Icon(Icons.open_in_new_rounded, size: 16, color: cs.onSurfaceVariant),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// A dialog in the app's own style: a title, a close button and the rest.
class _SpotifyDialog extends StatelessWidget {
  const _SpotifyDialog({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(
        data: desktopSolidDialogTheme(context),
        child: Dialog(
          backgroundColor: DesktopTokens.dialogSurface(context),
          surfaceTintColor: Colors.transparent,
          shape: DesktopTokens.dialogShape(context),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 620),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 18, 14, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Fechar'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

TextStyle _dialogHeading(BuildContext context) => TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w700,
      color: Theme.of(context).colorScheme.onSurface,
    );

/// Who made a song.
Future<void> showSpotifyCredits(BuildContext context, Track track) {
  final nav = DesktopNavScope.peek(context);
  return showDialog<void>(
    context: context,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      return _SpotifyDialog(
        title: tr('Créditos'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(track.title, style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant)),
            _SpotifyLoad(
              load: () async {
                final id = await spotifyMatch(source: track.source, id: track.id);
                return id == null
                    ? const SpotifyCredits(people: [], sources: [])
                    : await spotifyCredits(id: id);
              },
              builder: (ctx, found) {
                if (found.people.isEmpty) {
                  return _SpotifyMessage(tr('O Spotify não tem os créditos desta música'));
                }
                final groups = <String, List<SpotifyCredit>>{};
                for (final p in found.people) {
                  (groups[p.group] ??= []).add(p);
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final MapEntry(:key, :value) in groups.entries) ...[
                      const SizedBox(height: 20),
                      Text(key, style: _dialogHeading(ctx)),
                      for (final p in value)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: p.artist && nav != null
                                      ? InkWell(
                                          onTap: () {
                                            Navigator.of(ctx).pop();
                                            nav.openArtistView(p.name, source: 'spotify');
                                          },
                                          child: Text(
                                            p.name,
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: cs.primary,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        )
                                      : Text(p.name, style: const TextStyle(fontSize: 14)),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  p.role,
                                  textAlign: TextAlign.end,
                                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    if (found.sources.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        '${tr('Gravadora')}: ${found.sources.join(', ')}',
                        style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ],
                );
              },
            ),
          ],
        ),
      );
    },
  );
}

// ───────────────────────── With friends ─────────────────────────

/// Jam, Blend and what friends listen to.
Future<void> showSpotifyFriends(BuildContext context) => showDialog<void>(
      context: context,
      builder: (_) => _SpotifyDialog(title: tr('Ouvir com amigos'), child: const _WithFriends()),
    );

class _WithFriends extends StatefulWidget {
  const _WithFriends();

  @override
  State<_WithFriends> createState() => _WithFriendsState();
}

class _WithFriendsState extends State<_WithFriends> {
  final TextEditingController _link = TextEditingController();
  SpotifyJam? _jam;
  bool _busy = true;

  /// What just happened; a message of the page would be behind the dialog.
  String? _note;

  @override
  void initState() {
    super.initState();
    unawaited(_do(() async => _jam = await spotifyJam()));
  }

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _do(Future<void> Function() action, {String? done, String? failed}) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    String? note;
    try {
      await action();
      note = done;
    } catch (e) {
      debugPrint('spotify friends: $e');
      note = failed;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  Future<void> _copy(String text) => Clipboard.setData(ClipboardData(text: text));

  void _join() => unawaited(_do(
        () async => _jam = await spotifyJamJoin(link: _link.text),
        failed: tr('Não foi possível entrar. Confira o link do convite'),
      ));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final faint = TextStyle(fontSize: 13, height: 1.4, color: cs.onSurfaceVariant);
    final jam = _jam;
    final failed = tr('Não deu certo. Tente de novo');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Jam'), style: _dialogHeading(context)),
        const SizedBox(height: 4),
        if (jam == null) ...[
          Text(tr('Todos ouvem juntos e escolhem as próximas músicas.'), style: faint),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _busy
                ? null
                : () => _do(() async {
                      final started = _jam = await spotifyJamStart();
                      await _copy(started.link);
                    }, done: tr('Convite copiado. Mande para seus amigos'), failed: failed),
            child: Text(tr('Iniciar uma Jam')),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _link,
                  onSubmitted: _busy ? null : (_) => _join(),
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: tr('Link do convite'),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(onPressed: _busy ? null : _join, child: Text(tr('Entrar'))),
            ],
          ),
        ] else ...[
          Text(
            jam.members.isEmpty ? tr('Você está em uma Jam') : '${tr('Na Jam')}: ${jam.members.join(', ')}',
            style: faint,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => _do(() => _copy(jam.link), done: tr('Convite copiado. Mande para seus amigos')),
                child: Text(tr('Copiar convite')),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _do(() async {
                          await spotifyJamLeave(id: jam.id, host: jam.host);
                          _jam = null;
                        }, failed: failed),
                child: Text(jam.host ? tr('Encerrar a Jam') : tr('Sair da Jam')),
              ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        Text(tr('Blend'), style: _dialogHeading(context)),
        const SizedBox(height: 4),
        Text(tr('Uma playlist que mistura o seu gosto com o de um amigo.'), style: faint),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => _do(() async => _copy(await spotifyBlendLink()),
                  done: tr('Convite copiado. A playlist aparece quando seu amigo aceitar'), failed: failed),
          child: Text(tr('Copiar convite do Blend')),
        ),
        if (_note != null) ...[
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: Text(_note!, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: cs.primary)),
          ),
        ],
        const SizedBox(height: 24),
        Text(tr('O que seus amigos ouvem'), style: _dialogHeading(context)),
        const SizedBox(height: 4),
        _SpotifyLoad(
          load: spotifyFriends,
          builder: (context, friends) => friends.isEmpty
              ? Text(
                  tr('Ninguém por aqui. Aparecem as pessoas que você segue e que compartilham o que ouvem.'),
                  style: faint,
                )
              : Column(
                  children: [
                    for (final f in friends)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        tileColor: Colors.transparent,
                        leading: CircleAvatar(
                          backgroundImage:
                              _canLoadArtUrl(f.image) ? artProvider(f.image!, size: 40) : null,
                          child: _canLoadArtUrl(f.image) ? null : const Icon(Icons.person_rounded),
                        ),
                        title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${f.track.title} · ${f.track.artist}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.play_arrow_rounded),
                        onTap: () {
                          tick();
                          _safeAudio()?.playList([f.track], 0);
                        },
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}
