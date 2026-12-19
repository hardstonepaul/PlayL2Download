import 'dart:convert';
import 'dart:typed_data';

/// Writes iTunes-style tags into an M4A file. The audio itself is not touched.
Uint8List writeMp4Tags(
  Uint8List file, {
  required String title,
  required String artist,
  String album = '',
  String year = '',
  String genre = '',
  String comment = '',
  int? track,
  Uint8List? jpegCover,
}) {
  final moov = _boxes(file, 0, file.length).where((b) => b.type == 'moov').firstOrNull;
  if (moov == null) throw const FormatException('Not a complete M4A file');

  final kids = BytesBuilder();
  for (final b in _boxes(file, moov.body, moov.end)) {
    if (b.type != 'udta') kids.add(Uint8List.sublistView(file, b.start, b.end));
  }
  final items = [
    _text('\u00a9nam', title),
    _text('\u00a9ART', artist),
    _text('aART', artist),
    if (album.isNotEmpty) _text('\u00a9alb', album),
    if (year.isNotEmpty) _text('\u00a9day', year),
    if (genre.isNotEmpty) _text('\u00a9gen', genre),
    if (comment.isNotEmpty) _text('\u00a9cmt', comment),
    if (track != null) _box('trkn', _data(0, [0, 0, track >> 8, track & 255, 0, 0, 0, 0])),
    if (jpegCover != null) _box('covr', _data(13, jpegCover)),
  ];
  final hdlr = _box('hdlr', [0, 0, 0, 0, 0, 0, 0, 0, ...latin1.encode('mdirappl'), 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  final ilst = _box('ilst', [for (final i in items) ...i]);
  kids.add(_box('udta', _box('meta', [0, 0, 0, 0, ...hdlr, ...ilst])));

  final newMoov = _box('moov', kids.takeBytes());
  final shift = newMoov.length - (moov.end - moov.start);
  _shiftOffsets(newMoov, 8, newMoov.length, moov.start, shift);

  return (BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(file, 0, moov.start))
        ..add(newMoov)
        ..add(Uint8List.sublistView(file, moov.end)))
      .takeBytes();
}

/// The sample tables hold absolute file positions; audio stored after the
/// enlarged header has moved by [shift] bytes.
void _shiftOffsets(Uint8List b, int from, int to, int moovStart, int shift) {
  final d = ByteData.sublistView(b);
  for (final box in _boxes(b, from, to)) {
    if (const ['trak', 'mdia', 'minf', 'stbl'].contains(box.type)) {
      _shiftOffsets(b, box.body, box.end, moovStart, shift);
    } else if (box.type == 'stco' || box.type == 'co64') {
      final size = box.type == 'stco' ? 4 : 8, n = d.getUint32(box.body + 4);
      for (var i = 0, p = box.body + 8; i < n; i++, p += size) {
        final v = size == 4 ? d.getUint32(p) : d.getUint64(p);
        if (v < moovStart) continue;
        size == 4 ? d.setUint32(p, v + shift) : d.setUint64(p, v + shift);
      }
    }
  }
}

class _Box {
  _Box(this.type, this.start, this.body, this.end);
  final String type;
  final int start, body, end;
}

Iterable<_Box> _boxes(Uint8List b, int from, int to) sync* {
  final d = ByteData.sublistView(b);
  var p = from;
  while (p + 8 <= to) {
    var size = d.getUint32(p), head = 8;
    if (size == 1) {
      size = d.getUint64(p + 8);
      head = 16;
    } else if (size == 0) {
      size = to - p;
    }
    if (size < head || p + size > to) throw const FormatException('Damaged M4A file');
    yield _Box(latin1.decode(Uint8List.sublistView(b, p + 4, p + 8)), p, p + head, p + size);
    p += size;
  }
}

Uint8List _box(String type, List<int> body) {
  final out = Uint8List(8 + body.length);
  ByteData.sublistView(out).setUint32(0, out.length);
  out.setRange(4, 8, latin1.encode(type));
  out.setRange(8, out.length, body);
  return out;
}

Uint8List _data(int kind, List<int> value) => _box('data', [0, 0, 0, kind, 0, 0, 0, 0, ...value]);

Uint8List _text(String type, String value) => _box(type, _data(1, utf8.encode(value)));
