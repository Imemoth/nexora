// In-memory mock of the organisation pilot server contract (see ../../SPEC.md). Same behaviour as ts/src/mock.ts.
import 'dart:math';

enum Status { open, inProgress, review, done }

const statusLabel = {
  Status.open: 'Nyitott',
  Status.inProgress: 'Folyamatban',
  Status.review: 'Ellenőrzés',
  Status.done: 'Kész',
};

class Task {
  Task(this.id, this.title, this.project, this.projectName, this.due);
  final String id, title, project, projectName, due;
  Status status = Status.open;
  int version = 1;
  Task copy() => Task(id, title, project, projectName, due)
    ..status = status
    ..version = version;
}

class Grant {
  Grant(this.userId, this.name, this.email, this.role, this.openAssignment);
  final String userId, name, email;
  String role; // viewer | editor
  final bool openAssignment;
  Grant copy() => Grant(userId, name, email, role, openAssignment);
}

class Member {
  Member(this.userId, this.name);
  final String userId, name;
}

class ApiError implements Exception {
  ApiError(this.code, [this.detail]);
  final String code;
  final Object? detail;
}

class NetworkError implements Exception {}

Future<void> _wait() => Future.delayed(const Duration(milliseconds: 250));

class _State {
  final tasks =
      [
            ['Ajánlatkérés: irodaszer', 'p1', 'Beszerzés', '2027-01-08'],
            ['Szállítói szerződés átnézése', 'p1', 'Beszerzés', '2027-01-12'],
            ['Leltár előkészítése', 'p2', 'Raktár', '2027-01-15'],
            ['Raklaphelyek átszámolása', 'p2', 'Raktár', '2027-01-20'],
            ['Árajánlatok összevetése', 'p1', 'Beszerzés', '2027-01-22'],
            ['Selejtezési lista', 'p2', 'Raktár', '2027-01-28'],
            ['Keretszerződés megújítása', 'p1', 'Beszerzés', '2027-02-02'],
            ['Polccímkék cseréje', 'p2', 'Raktár', '2027-02-05'],
          ].indexed
          .map((e) => Task('t${e.$1 + 1}', e.$2[0], e.$2[1], e.$2[2], e.$2[3]))
          .toList();
  List<Grant> grants = [
    Grant('u-anna', 'Anna', 'anna@alfa.test', 'editor', true),
    Grant('u-eva', 'Éva', 'eva@alfa.test', 'editor', true),
    Grant('u-dani', 'Dani', 'dani@alfa.test', 'viewer', false),
  ];
  List<Member> members = [
    Member('u-bence', 'Bence'),
    Member('u-csilla', 'Csilla'),
  ];
  final revokedOn = <String>{};
  final results = <String, Task>{};
  String? arm;
}

var _s = _State();

void armStale() => _s.arm = 'stale';
void armLost() => _s.arm = 'lost';
void revokeEva() => _s.revokedOn.add('p1');
void reset() => _s = _State();

Future<List<Task>> assignedToMe() async {
  await _wait();
  return _s.tasks
      .where((t) => !_s.revokedOn.contains(t.project))
      .map((t) => t.copy())
      .toList();
}

Future<Task> updateStatus(
  String id,
  int base,
  Status status,
  String requestId,
) async {
  await _wait();
  final t = _s.tasks.firstWhere((x) => x.id == id);
  if (_s.revokedOn.contains(t.project)) throw ApiError('not_found');
  final stored = _s.results[requestId];
  if (stored != null) return stored.copy();
  final arm = _s.arm;
  _s.arm = null;
  if (arm == 'stale') {
    t.version += 1;
    t.status = Status.review;
    throw ApiError('stale_version', t.copy());
  }
  if (t.version != base) throw ApiError('stale_version', t.copy());
  t.status = status;
  t.version += 1;
  _s.results[requestId] = t.copy();
  if (arm == 'lost') throw NetworkError();
  return t.copy();
}

Future<(List<Grant>, List<Member>)> projectAccess() async {
  await _wait();
  return (_s.grants.map((g) => g.copy()).toList(), List.of(_s.members));
}

Future<void> setRole(String userId, String role) async {
  await _wait();
  _s.grants.firstWhere((g) => g.userId == userId).role = role;
}

Future<void> revoke(String userId) async {
  await _wait();
  final g = _s.grants.firstWhere((g) => g.userId == userId);
  _s.grants = _s.grants.where((x) => x.userId != userId).toList();
  _s.members.add(Member(userId, g.name));
  if (userId == 'u-eva') _s.revokedOn.add('p1');
}

Future<void> grant(String userId, String role) async {
  await _wait();
  final m = _s.members.firstWhere((x) => x.userId == userId);
  _s.members = _s.members.where((x) => x.userId != userId).toList();
  _s.grants.add(
    Grant(userId, m.name, '${userId.substring(2)}@alfa.test', role, false),
  );
}

final _rnd = Random.secure();
String newRequestId() => List.generate(
  16,
  (_) => _rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();
