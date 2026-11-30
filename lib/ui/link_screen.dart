import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_state.dart';
import '../link.dart';
import '../models.dart';
import 'common.dart';

/// PC: scegli le playlist e mostra il QR code da inquadrare con il telefono.
class SendToPhoneScreen extends StatefulWidget {
  const SendToPhoneScreen({super.key});

  @override
  State<SendToPhoneScreen> createState() => _SendToPhoneScreenState();
}

class _SendToPhoneScreenState extends State<SendToPhoneScreen> {
  final chosen = <String>{};
  LinkServer? server;
  String status = '';
  bool connected = false;
  bool done = false;
  int sent = 0;
  String? error;

  @override
  void initState() {
    super.initState();
    chosen.addAll(app.playlists.items.map((e) => e.id));
  }

  @override
  void dispose() {
    server?.stop();
    super.dispose();
  }

  Future<void> _start() async {
    final pls = app.playlists.items.where((e) => chosen.contains(e.id)).toList();
    final s = LinkServer(
      playlists: pls,
      library: app.library,
      onEvent: (ev) {
        if (!mounted) return;
        setState(() {
          status = ev.message;
          connected = connected || ev.connected;
          sent = ev.filesSent;
          done = ev.done;
        });
      },
    );
    try {
      await s.start();
      if (s.addresses.isEmpty) {
        await s.stop();
        setState(() => error = 'Il PC non risulta collegato a una rete: collegalo al Wi-Fi o al modem di casa.');
        return;
      }
      setState(() {
        server = s;
        error = null;
        status = 'In attesa del telefono...';
      });
    } catch (e) {
      setState(() => error = '$e');
    }
  }

  int _total(List<SavedPlaylist> pls) => pls.expand((e) => e.paths).toSet().length;

  @override
  Widget build(BuildContext context) {
    final s = server;
    return Scaffold(
      appBar: AppBar(title: const Text('Invia playlist al telefono')),
      body: s == null ? _choose(context) : _qr(context, s),
    );
  }

  Widget _choose(BuildContext context) {
    final items = app.playlists.items;
    final sel = items.where((e) => chosen.contains(e.id)).toList();
    return Column(children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(
          'Scegli le playlist da mandare al telefono. Sul telefono arriveranno le playlist e i brani che mancano.',
        ),
      ),
      if (error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
      Expanded(
        child: items.isEmpty
            ? const Center(child: Text('Non hai ancora playlist: creane una nella scheda Playlist.'))
            : ListView(children: [
                CheckboxListTile(
                  value: sel.length == items.length,
                  title: const Text('Seleziona tutte'),
                  onChanged: (v) => setState(() {
                    chosen.clear();
                    if (v == true) chosen.addAll(items.map((e) => e.id));
                  }),
                ),
                const Divider(height: 1),
                for (final pl in items)
                  CheckboxListTile(
                    value: chosen.contains(pl.id),
                    secondary: const Icon(Icons.queue_music),
                    title: Text(pl.name),
                    subtitle: Text('${pl.paths.length} brani'),
                    onChanged: (v) => setState(() => v == true ? chosen.add(pl.id) : chosen.remove(pl.id)),
                  ),
              ]),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: sel.isEmpty ? null : _start,
            icon: const Icon(Icons.qr_code_2),
            label: Text('Mostra il QR code (${sel.length} playlist, ${_total(sel)} brani)'),
          ),
        ),
      ),
    ]);
  }

  Widget _qr(BuildContext context, LinkServer s) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Column(children: [
            Text(
              done ? 'Fatto!' : 'Inquadra questo codice con il telefono',
              style: Theme.of(context).textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(data: s.qrData, size: 300, backgroundColor: Colors.white),
            ),
            const SizedBox(height: 16),
            const Text('Sul telefono: SirJoe Player → Playlist → "Ricevi dal PC".', textAlign: TextAlign.center),
            const SizedBox(height: 8),
            SelectableText(
              'Se la fotocamera non legge il QR, scrivi:\n${s.addresses.first}:${s.port}   codice ${s.code}',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 20),
            Card(
              child: ListTile(
                leading: Icon(
                  done ? Icons.check_circle : connected ? Icons.phone_android : Icons.hourglass_top,
                  color: done ? Colors.green : null,
                  size: 36,
                ),
                title: Text(status),
                subtitle: sent > 0 ? Text('Brani inviati: $sent') : null,
              ),
            ),
            const SizedBox(height: 12),
            if (Platform.isWindows)
              const Text(
                'Telefono e PC devono essere sulla stessa rete di casa. '
                'Se Windows chiede il permesso per la rete, premi "Consenti".',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13),
              ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
              label: Text(done ? 'Chiudi' : 'Chiudi (il telefono non potrà più collegarsi)'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Telefono: inquadra il QR del PC e ricevi playlist e brani.
class ReceiveFromPcScreen extends StatefulWidget {
  const ReceiveFromPcScreen({super.key});

  @override
  State<ReceiveFromPcScreen> createState() => _ReceiveFromPcScreenState();
}

class _ReceiveFromPcScreenState extends State<ReceiveFromPcScreen> {
  final client = LinkClient();
  bool scanning = true;
  bool busy = false;
  String? error;
  LinkInfo? info;
  final chosen = <int>{};
  String? _lastFailed;
  DateTime _lastFailedAt = DateTime(2000);

  @override
  void dispose() {
    client.close();
    super.dispose();
  }

  Future<void> _use(String raw) async {
    if (busy) return;
    // Lo stesso QR appena fallito non viene ritentato subito (la fotocamera lo rilegge di continuo).
    if (raw == _lastFailed && DateTime.now().difference(_lastFailedAt).inSeconds < 6) return;
    final t = LinkTarget.parse(raw);
    if (t == null) {
      _lastFailed = raw;
      _lastFailedAt = DateTime.now();
      setState(() => error = 'Questo non è il QR code di SirJoe Player.');
      return;
    }
    setState(() {
      busy = true;
      scanning = false;
      error = null;
    });
    try {
      final i = await client.connect(t);
      if (!mounted) return;
      setState(() {
        info = i;
        chosen
          ..clear()
          ..addAll(List.generate(i.playlists.length, (k) => k));
      });
    } catch (e) {
      _lastFailed = raw;
      _lastFailedAt = DateTime.now();
      if (!mounted) return;
      setState(() {
        error = '$e'.replaceFirst('Exception: ', '');
        scanning = true;
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _typeCode() async {
    final v = await askText(context, 'Scrivi indirizzo e codice',
        hint: 'Es. 192.168.1.35:47911 K7P2XQ9M', ok: 'Collega');
    if (v != null && v.trim().isNotEmpty) _use(v);
  }

  Future<void> _receive() async {
    final i = info!;
    final pls = [for (var k = 0; k < i.playlists.length; k++) if (chosen.contains(k)) i.playlists[k]];
    if (!await app.ensureMusicPermission()) {
      if (mounted) toast(context, 'Serve il permesso per la musica');
      return;
    }
    var cancelled = false;
    final progress = ValueNotifier<(int, int, int, int, String)>((0, 1, 0, 1, ''));
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Ricevo dal PC'),
        content: ValueListenableBuilder<(int, int, int, int, String)>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            LinearProgressIndicator(value: v.$2 == 0 ? null : (v.$1 / v.$2).clamp(0.0, 1.0), minHeight: 8),
            const SizedBox(height: 12),
            Text('Brano ${v.$3 < v.$4 ? v.$3 + 1 : v.$4} di ${v.$4}  •  ${formatBytes(v.$1)} di ${formatBytes(v.$2)}'),
            Text(v.$5, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            const Text('Tieni aperta l\'app fino alla fine.', style: TextStyle(fontSize: 12)),
          ]),
        ),
        actions: [TextButton(onPressed: () => cancelled = true, child: const Text('Annulla'))],
      ),
    );
    ReceiveResult? r;
    String? err;
    try {
      r = await client.receive(
        i,
        pls,
        library: app.library,
        store: app.playlists,
        ensureFolderInLibrary: app.ensureImportFolderInLibrary,
        addFolders: (dirs) async {
          final s = app.settings;
          final add = dirs.where((d) => !s.folders.contains(d)).toList();
          if (add.isEmpty) return;
          s.folders = [...s.folders, ...add];
          await s.save();
        },
        onProgress: (db, tb, df, tf, c) => progress.value = (db, tb, df, tf, c),
        isCancelled: () => cancelled,
      );
    } catch (e) {
      err = '$e';
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    final msg = err != null
        ? 'Si è verificato un problema: $err'
        : '${r!.cancelled ? 'Trasferimento interrotto. ' : ''}'
            'Brani nuovi: ${r.newFiles}'
            '${r.alreadyThere > 0 ? '\nGià presenti: ${r.alreadyThere}' : ''}'
            '${r.failed > 0 ? '\nNon ricevuti: ${r.failed}\n(${r.lastError ?? ''})' : ''}'
            '${r.playlistNames.isNotEmpty ? '\n\nPlaylist pronte: ${r.playlistNames.join(', ')}' : '\n\nNessuna playlist creata: nessun brano è arrivato.'}';
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(err == null && (r?.failed ?? 0) == 0 ? Icons.check_circle : Icons.warning_amber, size: 48),
        title: Text(err == null ? 'Fatto' : 'Attenzione'),
        content: Text(msg),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final i = info;
    return Scaffold(
      appBar: AppBar(title: const Text('Ricevi dal PC')),
      body: i != null
          ? _choose(context, i)
          : Column(children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Sul PC apri SirJoe Player → Playlist → "Invia al telefono", poi inquadra qui il QR code.\n'
                  'Telefono e PC devono essere sulla stessa rete Wi-Fi.',
                  textAlign: TextAlign.center,
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(error!,
                      textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
              Expanded(
                child: busy
                    ? const Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Mi collego al PC...'),
                      ]))
                    : scanning
                        ? Padding(
                            padding: const EdgeInsets.all(16),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(16),
                              child: MobileScanner(
                                onDetect: (capture) {
                                  for (final b in capture.barcodes) {
                                    final v = b.rawValue;
                                    if (v != null && v.isNotEmpty) {
                                      _use(v);
                                      break;
                                    }
                                  }
                                },
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: busy ? null : _typeCode,
                    icon: const Icon(Icons.keyboard),
                    label: const Text('Scrivi il codice a mano'),
                  ),
                ),
              ),
            ]),
    );
  }

  Widget _choose(BuildContext context, LinkInfo i) {
    final byIndex = {for (final f in i.files) f.index: f};
    int size(Iterable<int> items) => items.toSet().fold(0, (s, k) => s + (byIndex[k]?.size ?? 0));
    final sel = [for (var k = 0; k < i.playlists.length; k++) if (chosen.contains(k)) i.playlists[k]];
    final allItems = sel.expand((e) => e.items).toSet();
    return Column(children: [
      ListTile(
        leading: const Icon(Icons.computer, size: 36),
        title: Text('Collegato a ${i.pcName}'),
        subtitle: const Text('Scegli le playlist da ricevere'),
      ),
      const Divider(height: 1),
      Expanded(
        child: ListView(children: [
          for (var k = 0; k < i.playlists.length; k++)
            CheckboxListTile(
              value: chosen.contains(k),
              secondary: const Icon(Icons.queue_music),
              title: Text(i.playlists[k].name),
              subtitle: Text('${i.playlists[k].items.length} brani  •  ${formatBytes(size(i.playlists[k].items))}'),
              onChanged: (v) => setState(() => v == true ? chosen.add(k) : chosen.remove(k)),
            ),
        ]),
      ),
      const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: Text(
          'I brani già presenti sul telefono non vengono ricopiati. Le playlist con lo stesso nome vengono aggiornate.',
          style: TextStyle(fontSize: 13),
          textAlign: TextAlign.center,
        ),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            onPressed: sel.isEmpty ? null : _receive,
            icon: const Icon(Icons.download),
            label: Text('Ricevi ${sel.length} playlist (${allItems.length} brani, ${formatBytes(size(allItems))})'),
          ),
        ),
      ),
    ]);
  }
}
