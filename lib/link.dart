// SirJoe Link per il player: il PC offre le playlist (e i brani) nella rete Wi-Fi di casa,
// il telefono inquadra il QR code e le scarica. Niente cloud e niente account:
// funziona solo in rete locale, solo mentre la finestra sul PC è aperta e solo con il codice del QR.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'importer.dart';
import 'library.dart';
import 'models.dart';
import 'playlists.dart';

const kLinkFirstPort = 47911;
const kLinkLastPort = 47919;

String _newCode() {
  const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // senza lettere che si confondono (O/0, I/1)
  final r = Random.secure();
  return List.generate(8, (_) => chars[r.nextInt(chars.length)]).join();
}

/// Indirizzi IPv4 della rete di casa, i più probabili per primi.
Future<List<String>> localAddresses() async {
  final out = <(String, int)>[];
  try {
    for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      final virtual = RegExp(r'vmware|virtualbox|vethernet|hyper-v|docker|wsl|loopback|tailscale|zerotier',
              caseSensitive: false)
          .hasMatch(ni.name);
      for (final a in ni.addresses) {
        if (a.isLoopback || a.isLinkLocal) continue;
        final ip = a.address;
        var score = ip.startsWith('192.168.') ? 0 : ip.startsWith('10.') ? 1 : ip.startsWith('172.') ? 2 : 3;
        if (virtual) score += 10;
        out.add((ip, score));
      }
    }
  } catch (_) {}
  out.sort((a, b) => a.$2.compareTo(b.$2));
  return out.map((e) => e.$1).toList();
}

// --------------------------------------------------------------------- PC

class LinkEvent {
  final String message;
  final bool connected;
  final int filesSent;
  final bool done;
  const LinkEvent(this.message, {this.connected = false, this.filesSent = 0, this.done = false});
}

class LinkServer {
  final List<SavedPlaylist> playlists;
  final Library library;
  final void Function(LinkEvent) onEvent;

  HttpServer? _server;
  String code = _newCode();
  int port = 0;
  List<String> addresses = [];
  late final List<String> files;
  int _sent = 0;

  LinkServer({required this.playlists, required this.library, required this.onEvent}) {
    final seen = <String>{};
    files = [];
    for (final pl in playlists) {
      for (final x in pl.paths) {
        if (seen.add(x) && File(x).existsSync()) files.add(x);
      }
    }
  }

  /// Testo del QR code.
  String get qrData => jsonEncode({
        'app': 'sirjoeplayer',
        'v': 1,
        'h': addresses,
        'p': port,
        'c': code,
        'n': Platform.localHostname,
      });

  Future<void> start() async {
    for (var pt = kLinkFirstPort; pt <= kLinkLastPort; pt++) {
      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, pt);
        port = pt;
        break;
      } catch (_) {}
    }
    if (_server == null) throw Exception('Nessuna porta libera tra $kLinkFirstPort e $kLinkLastPort');
    addresses = await localAddresses();
    _server!.listen(_handle, onError: (_) {});
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Map<String, dynamic> _info() {
    final index = {for (var i = 0; i < files.length; i++) files[i]: i};
    return {
      'pc': Platform.localHostname,
      'playlists': [
        for (final pl in playlists)
          {
            'name': pl.name,
            'items': [for (final x in pl.paths) if (index.containsKey(x)) index[x]],
          }
      ],
      'files': [
        for (var i = 0; i < files.length; i++)
          {
            'i': i,
            'name': p.basename(files[i]),
            'size': File(files[i]).lengthSync(),
            ...library.trackFor(files[i]).toJson()..remove('p'),
          }
      ],
    };
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      if (seg.length < 3 || seg[0] != 't') {
        res.statusCode = HttpStatus.notFound;
        return;
      }
      if (seg[1].toUpperCase() != code) {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      switch (seg[2]) {
        case 'info':
          onEvent(const LinkEvent('Telefono collegato: sceglie le playlist da ricevere', connected: true));
          final body = utf8.encode(jsonEncode(_info()));
          res.headers.contentType = ContentType.json;
          res.contentLength = body.length;
          res.add(body);
        case 'file':
          final i = seg.length > 3 ? int.tryParse(seg[3]) : null;
          if (i == null || i < 0 || i >= files.length) {
            res.statusCode = HttpStatus.notFound;
            return;
          }
          final f = File(files[i]);
          res.headers.contentType = ContentType.binary;
          res.contentLength = await f.length();
          await res.addStream(f.openRead());
          _sent++;
          onEvent(LinkEvent('Invio in corso: ${p.basename(files[i])}', connected: true, filesSent: _sent));
        case 'done':
          final n = req.uri.queryParameters['n'] ?? '$_sent';
          onEvent(LinkEvent('Trasferimento completato: il telefono ha ricevuto le playlist ($n brani nuovi)',
              connected: true, filesSent: _sent, done: true));
          res.write('ok');
        default:
          res.statusCode = HttpStatus.notFound;
      }
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }
}

// --------------------------------------------------------------- Telefono

class LinkTarget {
  final List<String> hosts;
  final int port;
  final String code;
  final String pcName;
  const LinkTarget(this.hosts, this.port, this.code, this.pcName);

  /// Legge il QR code, oppure un codice scritto a mano: "192.168.1.35:47911 K7P2XQ9M".
  static LinkTarget? parse(String raw) {
    final s = raw.trim();
    try {
      final j = jsonDecode(s);
      if (j is Map && j['app'] == 'sirjoeplayer') {
        return LinkTarget(
          (j['h'] as List).cast<String>(),
          (j['p'] as num).toInt(),
          (j['c'] as String).toUpperCase(),
          (j['n'] as String?) ?? 'PC',
        );
      }
    } catch (_) {}
    final m = RegExp(r'(\d{1,3}(?:\.\d{1,3}){3})\s*:\s*(\d{2,5})\s*[^A-Za-z0-9]*([A-Za-z0-9]{8})').firstMatch(s);
    if (m != null) {
      return LinkTarget([m.group(1)!], int.parse(m.group(2)!), m.group(3)!.toUpperCase(), 'PC');
    }
    return null;
  }
}

class RemoteFile {
  final int index;
  final String name;
  final int size;
  final Map<String, dynamic> tags;
  const RemoteFile(this.index, this.name, this.size, this.tags);
}

class RemotePlaylist {
  final String name;
  final List<int> items;
  const RemotePlaylist(this.name, this.items);
}

class LinkInfo {
  final String baseUrl;
  final String pcName;
  final List<RemotePlaylist> playlists;
  final List<RemoteFile> files;
  const LinkInfo(this.baseUrl, this.pcName, this.playlists, this.files);
}

class ReceiveResult {
  final int newFiles;
  final int alreadyThere;
  final int failed;
  final List<String> playlistNames;
  final bool cancelled;
  final String? lastError;
  const ReceiveResult(this.newFiles, this.alreadyThere, this.failed, this.playlistNames, this.cancelled,
      [this.lastError]);
}

class LinkClient {
  final HttpClient _http = HttpClient()..connectionTimeout = const Duration(seconds: 4);

  Future<LinkInfo> connect(LinkTarget t) async {
    Object? lastError;
    for (final h in t.hosts) {
      final base = 'http://$h:${t.port}/t/${t.code}';
      try {
        final req = await _http.getUrl(Uri.parse('$base/info'));
        final res = await req.close().timeout(const Duration(seconds: 10));
        if (res.statusCode == 403) throw Exception('Codice non valido: rifai la scansione del QR');
        if (res.statusCode != 200) throw Exception('Risposta ${res.statusCode} dal PC');
        final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
        return LinkInfo(
          base,
          (j['pc'] as String?) ?? t.pcName,
          [
            for (final pl in (j['playlists'] as List))
              RemotePlaylist(pl['name'] as String, (pl['items'] as List).map((e) => (e as num).toInt()).toList()),
          ],
          [
            for (final f in (j['files'] as List))
              RemoteFile((f['i'] as num).toInt(), f['name'] as String, (f['size'] as num).toInt(),
                  Map<String, dynamic>.from(f as Map)),
          ],
        );
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError is Exception && '$lastError'.contains('Codice')) throw lastError;
    throw Exception('Non riesco a raggiungere il PC. Controlla che telefono e PC siano sulla stessa rete Wi-Fi '
        'e che sul PC la finestra con il QR code sia aperta.');
  }

  /// Scarica i brani mancanti delle playlist scelte e le crea sul telefono.
  Future<ReceiveResult> receive(
    LinkInfo info,
    List<RemotePlaylist> chosen, {
    required Library library,
    required PlaylistStore store,
    required Future<void> Function() ensureFolderInLibrary,
    Future<void> Function(List<String>)? addFolders,
    void Function(int doneBytes, int totalBytes, int doneFiles, int totalFiles, String current)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final dest = Directory(p.join(await Importer.destinationDir(), 'Dal PC'));
    await dest.create(recursive: true);
    // Il file provvisorio va nella cartella dell'app: Android non accetta file non musicali
    // (come "brano.mp3.part") dentro la cartella Musica.
    final tmpDir = Directory(p.join((await getTemporaryDirectory()).path, 'ricezione'));
    await tmpDir.create(recursive: true);
    String? lastError;
    final extraFolders = <String>{};
    final needed = <int>{for (final pl in chosen) ...pl.items}.toList()..sort();
    final byIndex = {for (final f in info.files) f.index: f};
    final total = needed.fold<int>(0, (s, i) => s + (byIndex[i]?.size ?? 0));
    final localPath = <int, String>{};
    var doneBytes = 0, newFiles = 0, already = 0, failed = 0;
    var cancelled = false;

    for (var k = 0; k < needed.length; k++) {
      if (isCancelled?.call() == true) {
        cancelled = true;
        break;
      }
      final f = byIndex[needed[k]];
      if (f == null) continue;
      onProgress?.call(doneBytes, total, k, needed.length, f.name);
      var target = p.join(dest.path, f.name);
      final existing = File(target);
      if (await existing.exists()) {
        if (await existing.length() == f.size) {
          localPath[f.index] = target;
          already++;
          doneBytes += f.size;
          continue;
        }
        var n = 2;
        final base = p.basenameWithoutExtension(f.name), ext = p.extension(f.name);
        while (await File(target).exists()) {
          target = p.join(dest.path, '$base ($n)$ext');
          n++;
        }
      }
      final tmp = File(p.join(tmpDir.path, 'brano_${f.index}.part'));
      try {
        final req = await _http.getUrl(Uri.parse('${info.baseUrl}/file/${f.index}'));
        final res = await req.close();
        if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
        final sink = tmp.openWrite();
        var got = 0;
        var lastReport = DateTime.now();
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          if (DateTime.now().difference(lastReport).inMilliseconds > 250) {
            lastReport = DateTime.now();
            onProgress?.call(doneBytes + got, total, k, needed.length, f.name);
          }
          if (isCancelled?.call() == true) break;
        }
        await sink.close();
        if (isCancelled?.call() == true) {
          await tmp.delete();
          cancelled = true;
          break;
        }
        // Copia nella cartella Musica (una rename non funziona tra cartelle di dischi diversi).
        try {
          await tmp.copy(target);
        } on FileSystemException {
          // Alcuni formati (es. video .webm/.mp4 con solo audio) Android non li accetta in Musica:
          // vanno in Download/SirJoe Player/Dal PC, che resta nella libreria.
          if (!Platform.isAndroid) rethrow;
          final alt = Directory('/storage/emulated/0/Download/SirJoe Player/Dal PC');
          await alt.create(recursive: true);
          target = p.join(alt.path, p.basename(target));
          await tmp.copy(target);
          extraFolders.add(p.dirname(alt.path));
        }
        await tmp.delete();
        localPath[f.index] = target;
        newFiles++;
        doneBytes += f.size;
      } catch (e) {
        failed++;
        lastError = '$e';
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
    }
    onProgress?.call(doneBytes, total, needed.length, needed.length, '');

    // Libreria: i brani nuovi, con le informazioni (artista, genere, album) catalogate sul PC.
    await ensureFolderInLibrary();
    if (extraFolders.isNotEmpty) await addFolders?.call(extraFolders.toList());
    final paths = localPath.values.toList();
    await library.addFiles(paths);
    final withTags = <Track>[];
    for (final e in localPath.entries) {
      final tags = Map<String, dynamic>.from(byIndex[e.key]!.tags)..['p'] = e.value;
      try {
        withTags.add(Track.fromJson(tags));
      } catch (_) {}
    }
    if (withTags.isNotEmpty) await library.updateTracks(withTags);
    await Importer.notifyAndroid(paths);

    // Playlist: stesso nome sul telefono = viene aggiornata.
    final names = <String>[];
    for (final pl in chosen) {
      final list = [for (final i in pl.items) if (localPath.containsKey(i)) localPath[i]!];
      if (list.isEmpty) continue;
      store.createOrReplace(pl.name, list);
      names.add(pl.name);
    }

    try {
      final req = await _http.getUrl(Uri.parse('${info.baseUrl}/done?n=$newFiles'));
      await (await req.close()).drain<void>();
    } catch (_) {}
    return ReceiveResult(newFiles, already, failed, names, cancelled, lastError);
  }

  void close() => _http.close(force: true);
}

String formatBytes(int b) {
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
  if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
