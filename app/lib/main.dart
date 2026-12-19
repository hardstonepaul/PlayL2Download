import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'models.dart';

void main() => runApp(const PlaylistSaverApp());

class PlaylistSaverApp extends StatelessWidget {
  const PlaylistSaverApp({super.key, this.controller});

  final AppController? controller;

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) =>
        ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00696D), brightness: b));
    return MaterialApp(
      title: 'Playlist Saver',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: HomePage(controller: controller),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.controller});

  final AppController? controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final AppController c = widget.controller ?? AppController();
  final _link = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text != null) _link.text = text.trim();
  }

  void _find() {
    FocusScope.of(context).unfocus();
    c.load(_link.text);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => Scaffold(
          appBar: AppBar(title: const Text('Playlist Saver')),
          body: SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: TextField(
                  controller: _link,
                  enabled: !c.busy,
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.search,
                  onSubmitted: (_) => _find(),
                  decoration: InputDecoration(
                    labelText: 'Playlist link',
                    hintText: 'Spotify, YouTube or YouTube Music',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(icon: const Icon(Icons.content_paste), tooltip: 'Paste', onPressed: _paste),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.tonal(onPressed: c.busy ? null : _find, child: const Text('Find songs')),
                ),
              ),
              if (c.problem != null) _Notice(c.problem!, error: true),
              if (c.mayBeCut)
                const _Notice('Spotify only shows the first 100 songs of a playlist. Longer ones are cut there.'),
              if (c.phase == Phase.reading) const Expanded(child: Center(child: CircularProgressIndicator())),
              if (c.items.isNotEmpty) ...[
                ListTile(title: Text(c.playlistName), subtitle: Text(_summary())),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: c.items.length,
                    itemBuilder: (context, i) => _SongTile(c: c, item: c.items[i]),
                  ),
                ),
              ],
            ]),
          ),
          bottomNavigationBar: c.items.isEmpty ? null : _bottomBar(),
        ),
      );

  String _summary() {
    final parts = ['${c.items.length} songs'];
    void add(int n, String label) {
      if (n > 0) parts.add('$n $label');
    }

    add(c.saved, 'saved');
    add(c.count(Status.ready), 'ready');
    add(c.count(Status.doubtful), 'to check');
    add(c.count(Status.notFound), 'not found');
    add(c.count(Status.failed), 'failed');
    return parts.join(' · ');
  }

  Widget _bottomBar() {
    final Widget button;
    if (c.busy) {
      final label = c.stopping
          ? 'Stopping…'
          : c.phase == Phase.searching
              ? 'Stop searching (${c.items.length - c.unsearched} of ${c.items.length})'
              : 'Stop downloading (${c.queue.length} left)';
      button = SizedBox(
        width: double.infinity,
        child: OutlinedButton(onPressed: c.stopping ? null : c.stop, child: Text(label)),
      );
    } else {
      final n = c.queue.length;
      button = Row(children: [
        if (c.unsearched > 0) ...[
          Expanded(child: OutlinedButton(onPressed: c.continueSearch, child: Text('Search ${c.unsearched} more'))),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: FilledButton.icon(
            onPressed: n == 0 ? null : c.download,
            icon: const Icon(Icons.download),
            label: Text(n == 0 ? 'Nothing selected' : 'Download $n ${n == 1 ? 'song' : 'songs'}'),
          ),
        ),
      ]);
    }
    return SafeArea(child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: button));
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      color: error ? s.errorContainer : s.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(text, style: TextStyle(color: error ? s.onErrorContainer : s.onSecondaryContainer)),
      ),
    );
  }
}

class _SongTile extends StatelessWidget {
  const _SongTile({required this.c, required this.item});

  final AppController c;
  final Item item;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme, t = item.track;
    final (String? note, Color color) = switch (item.status) {
      Status.doubtful => ('Check: ${item.chosen!.title}', s.tertiary),
      Status.notFound => ('Not found', s.error),
      Status.failed => (item.message, s.error),
      Status.alreadyThere => ('Already in your Music folder', s.primary),
      Status.saved => ('Saved', s.primary),
      _ => (null, s.onSurface),
    };
    final Widget leading = switch (item.status) {
      Status.waiting => const Icon(Icons.schedule),
      Status.searching => const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      Status.downloading => SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(
              strokeWidth: 3, value: item.progress == 0 ? null : item.progress.clamp(0, 1).toDouble())),
      Status.saved || Status.alreadyThere => Icon(Icons.check_circle, color: s.primary),
      Status.notFound => Icon(Icons.search_off, color: s.error),
      Status.failed when item.chosen == null => Icon(Icons.error_outline, color: s.error),
      _ => Checkbox(value: item.selected, onChanged: c.busy ? null : (v) => c.toggle(item, v!)),
    };
    final canPick = !c.busy && !item.isDone && item.candidates.isNotEmpty;
    return ListTile(
      leading: SizedBox(width: 40, child: Center(child: leading)),
      title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
        if (note != null) Text(note, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: color)),
      ]),
      trailing: Text(_time(t.duration)),
      onTap: canPick ? () => _pick(context) : null,
    );
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showModalBottomSheet<Candidate>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .7),
          child: ListView(shrinkWrap: true, children: [
            ListTile(
              title: Text('${item.track.artist} - ${item.track.title}'),
              subtitle: Text('Original length ${_time(item.track.duration)}. Choose the right video:'),
            ),
            for (final v in item.candidates)
              ListTile(
                leading: Icon(v == item.chosen ? Icons.radio_button_checked : Icons.radio_button_off),
                title: Text(v.title),
                subtitle: Text(v.channel),
                trailing: Text(_time(v.duration)),
                onTap: () => Navigator.pop(context, v),
              ),
          ]),
        ),
      ),
    );
    if (picked != null) c.choose(item, picked);
  }
}

String _time(Duration? d) => d == null ? '' : '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
