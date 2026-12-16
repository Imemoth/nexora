// D2 probe, Flutter web variant: Material widgets, semantics enabled explicitly. See ../../SPEC.md.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'mock.dart' as api;

void main() {
  runApp(const ProbeApp());
  // Flutter web builds no accessibility tree until asked; a product would have to do this too.
  SemanticsBinding.instance.ensureSemantics();
}

class ProbeApp extends StatelessWidget {
  const ProbeApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Nexora D2-próba (Flutter web)',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF2357D9)),
    home: const Shell(),
  );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  String view = 'assigned';
  String status = '';
  List<api.Task> tasks = [];
  List<api.Grant> grants = [];
  List<api.Member> members = [];
  String? addWho;
  String addRole = 'viewer';
  final headingFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    show();
  }

  void say(String msg) {
    setState(() => status = msg);
    SemanticsService.sendAnnouncement(View.of(context), msg, TextDirection.ltr);
  }

  Future<void> show() async {
    if (view == 'assigned') {
      await refreshAssigned(announce: false);
    } else {
      await refreshRights();
    }
  }

  Future<void> refreshAssigned({bool announce = true}) async {
    final before = tasks.map((t) => t.project).toSet();
    final r = await api.assignedToMe();
    setState(() => tasks = r);
    final after = r.map((t) => t.project).toSet();
    if (announce && before.any((p) => !after.contains(p))) {
      say(
        'Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.',
      );
    }
  }

  Future<void> refreshRights() async {
    final (g, m) = await api.projectAccess();
    setState(() {
      grants = g;
      members = m;
      addWho = m.isEmpty ? null : m.first.userId;
    });
  }

  Future<void> save(api.Task t, api.Status s) async {
    final rid = api.newRequestId();
    say('Mentés folyamatban: ${t.title}');
    while (true) {
      try {
        final r = await api.updateStatus(t.id, t.version, s, rid);
        setState(() {
          t.status = r.status;
          t.version = r.version;
        });
        say('Mentve: ${t.title} – ${api.statusLabel[r.status]}');
        return;
      } on api.NetworkError {
        say(
          'Nem tudjuk, mentődött-e: ${t.title}. Újrapróbálás ugyanazzal az azonosítóval…',
        );
        await Future.delayed(const Duration(seconds: 1));
      } on api.ApiError catch (e) {
        if (e.code == 'stale_version') {
          final cur = e.detail as api.Task;
          setState(() {
            t.status = cur.status;
            t.version = cur.version;
          });
          say(
            'Ütközés: valaki közben módosította (${t.title}). Az aktuális adatot betöltöttük, nézd át és mentsd újra.',
          );
        } else {
          await refreshAssigned(announce: false);
          say(
            'Ehhez a projekthez már nincs hozzáférésed. A sorait eltávolítottuk.',
          );
        }
        return;
      }
    }
  }

  Future<void> confirmRevoke(api.Grant g) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Jog visszavonása'),
        content: Text(
          '${g.name} jogát visszavonod a Beszerzés projektben.'
          '${g.openAssignment ? ' A kiosztásai megmaradnak, de hozzáférés nélkül jelölve.' : ''}',
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Mégse'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Visszavonás'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    say('Mentés folyamatban: ${g.name} jogának visszavonása');
    await api.revoke(g.userId);
    await refreshRights();
    headingFocus.requestFocus();
    say('Mentve: ${g.name} jogát visszavontuk');
  }

  Widget heading(String text) => Focus(
    focusNode: headingFocus,
    skipTraversal: true,
    child: Semantics(
      header: true,
      headingLevel: 1,
      child: Text(text, style: Theme.of(context).textTheme.headlineMedium),
    ),
  );

  Widget assignedView() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading('Nekem kiosztva'),
      const SizedBox(height: 8),
      OutlinedButton(
        onPressed: () => refreshAssigned(),
        child: const Text('Frissítés'),
      ),
      DataTable(
        columns: const [
          DataColumn(label: Text('Feladat')),
          DataColumn(label: Text('Projekt')),
          DataColumn(label: Text('Határidő')),
          DataColumn(label: Text('Állapot')),
        ],
        rows: [
          for (final t in tasks)
            DataRow(
              cells: [
                DataCell(Text(t.title)),
                DataCell(Text(t.projectName)),
                DataCell(Text(t.due)),
                DataCell(
                  Semantics(
                    label: 'Állapot: ${t.title}',
                    child: DropdownButton<api.Status>(
                      value: t.status,
                      items: [
                        for (final s in api.Status.values)
                          DropdownMenuItem(
                            value: s,
                            child: Text(api.statusLabel[s]!),
                          ),
                      ],
                      onChanged: (s) {
                        if (s != null) save(t, s);
                      },
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    ],
  );

  Widget rightsView() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      heading('Projektjogok – Beszerzés'),
      const Text(
        'Adminként a projekt nevét és a jogosultakat látod; a feladatokat nem.',
      ),
      DataTable(
        columns: const [
          DataColumn(label: Text('Név')),
          DataColumn(label: Text('E-mail')),
          DataColumn(label: Text('Jog')),
          DataColumn(label: Text('Művelet')),
        ],
        rows: [
          for (final g in grants)
            DataRow(
              cells: [
                DataCell(Text(g.name)),
                DataCell(Text(g.email)),
                DataCell(
                  Semantics(
                    label: 'Jog: ${g.name}',
                    child: DropdownButton<String>(
                      value: g.role,
                      items: const [
                        DropdownMenuItem(
                          value: 'viewer',
                          child: Text('Megtekintő'),
                        ),
                        DropdownMenuItem(
                          value: 'editor',
                          child: Text('Szerkesztő'),
                        ),
                      ],
                      onChanged: (r) async {
                        if (r == null) return;
                        say('Mentés folyamatban: ${g.name}');
                        await api.setRole(g.userId, r);
                        setState(() => g.role = r);
                        say(
                          'Mentve: ${g.name} – ${r == 'editor' ? 'Szerkesztő' : 'Megtekintő'}',
                        );
                      },
                    ),
                  ),
                ),
                DataCell(
                  TextButton(
                    onPressed: () => confirmRevoke(g),
                    child: Text('Visszavonás: ${g.name}'),
                  ),
                ),
              ],
            ),
        ],
      ),
      Row(
        children: [
          const Text('Tag '),
          DropdownButton<String>(
            value: addWho,
            items: [
              for (final m in members)
                DropdownMenuItem(value: m.userId, child: Text(m.name)),
            ],
            onChanged: (v) => setState(() => addWho = v),
          ),
          const Text(' Jog '),
          DropdownButton<String>(
            value: addRole,
            items: const [
              DropdownMenuItem(value: 'viewer', child: Text('Megtekintő')),
              DropdownMenuItem(value: 'editor', child: Text('Szerkesztő')),
            ],
            onChanged: (v) => setState(() => addRole = v ?? 'viewer'),
          ),
          FilledButton(
            onPressed: addWho == null
                ? null
                : () async {
                    final name = members
                        .firstWhere((m) => m.userId == addWho)
                        .name;
                    say('Mentés folyamatban: $name');
                    await api.grant(addWho!, addRole);
                    await refreshRights();
                    say('Mentve: $name jogot kapott');
                  },
            child: const Text('Jog adása'),
          ),
        ],
      ),
    ],
  );

  Widget navButton(String id, String text) => Semantics(
    selected: view == id,
    child: TextButton(
      onPressed: () {
        setState(() => view = id);
        show();
      },
      child: Text(
        text,
        style: TextStyle(
          fontWeight: view == id ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    ),
  );

  Widget probeButton(String text, VoidCallback f) => OutlinedButton(
    onPressed: () {
      f();
      say('Próba: $text');
    },
    child: Text(text),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            container: true,
            label: 'Fő navigáció',
            child: Row(
              children: [
                navButton('assigned', 'Nekem kiosztva'),
                navButton('rights', 'Projektjogok'),
              ],
            ),
          ),
          view == 'assigned' ? assignedView() : rightsView(),
          Semantics(
            liveRegion: true,
            child: Text(
              status,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 24),
          Semantics(
            container: true,
            label: 'Próbavezérlő',
            child: Wrap(
              spacing: 8,
              children: [
                probeButton('Következő mentés: elavult', api.armStale),
                probeButton('Következő mentés: elveszett válasz', api.armLost),
                probeButton(
                  'Szerver: Éva jogának visszavonása (Beszerzés)',
                  api.revokeEva,
                ),
                probeButton('Alaphelyzet', () {
                  api.reset();
                  setState(() => tasks = []);
                  show();
                }),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
