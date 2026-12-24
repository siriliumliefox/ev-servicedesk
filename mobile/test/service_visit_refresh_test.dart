import 'dart:async';

import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/data/service_visit.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Page;

const _refresh = Key('refresh-visit-status');
const _state = Key('visit-state');
const _id = 1042;

ServiceVisit _visit(ServiceVisitState state) => ServiceVisit(
      ticketId: _id,
      state: state,
      serviceTimezone: 'Europe/Minsk',
      scheduledAt: DateTime.utc(2027, 1, 10, 9),
    );

class _Repo extends PrototypeRepository {
  _Repo() : super(latency: Duration.zero);

  ServiceVisitState current = ServiceVisitState.pending;
  bool missing = false;
  bool fail = false;
  Completer<ServiceVisit?>? delayed;
  final reads = <int>[];

  @override
  Future<Page<ServiceVisit>> serviceVisits({int page = 1}) async =>
      Page(items: [_visit(current)], page: page, totalPages: 1);

  @override
  Future<ServiceVisit?> serviceVisit(int ticketId) async {
    reads.add(ticketId);
    if (fail) throw const OfflineException();
    if (missing) return null;
    if (delayed case final reply?) return reply.future;
    return _visit(current);
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, _Repo repo, {required double width, double scale = 1}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
  await _tap(tester, find.byKey(const Key('open-service-visits')));
  await _tap(tester, find.byKey(const Key('service-visit-1042')));
}

void main() {
  testWidgets('визит: явное обновление и возврат из связанного чата на 320 px', (tester) async {
    final repo = _Repo();
    await _open(tester, repo, width: 320, scale: 1.3);
    final refresh = find.byKey(_refresh);
    String? status() => tester.widget<Text>(find.byKey(_state)).data;
    expect(status(), ServiceVisitState.pending.label);
    expect(find.byKey(const Key('visit-confirmed-time')), findsNothing);
    expect(refresh, findsOneWidget);
    expect(tester.getSize(refresh).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(refresh).width, greaterThanOrEqualTo(44));

    repo.current = ServiceVisitState.scheduled;
    await _tap(tester, refresh);
    expect(status(), ServiceVisitState.scheduled.label);
    expect(find.byKey(const Key('visit-confirmed-time')), findsOneWidget);

    repo.current = ServiceVisitState.readyForPickup;
    await _tap(tester, refresh);
    expect(status(), ServiceVisitState.readyForPickup.label);

    final chat = find.byKey(const Key('visit-open-ticket'));
    await tester.scrollUntilVisible(chat, 160, scrollable: find.byType(Scrollable).first);
    await _tap(tester, chat);
    final draft = find.byKey(const Key('message'));
    await tester.enterText(draft, 'Черновик');
    expect(tester.widget<TextField>(draft).controller!.text, 'Черновик');
    tester.widget<TextField>(draft).focusNode?.unfocus();
    await tester.pumpAndSettle();
    repo.current = ServiceVisitState.completed;
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(_state), -180, scrollable: find.byType(Scrollable).first);
    expect(status(), ServiceVisitState.completed.label);
    expect(repo.reads, everyElement(_id));
    expect(tester.takeException(), isNull);
  });

  testWidgets('визит: недоступная карточка обновляется, ошибка допускает повтор на широком экране', (tester) async {
    final repo = _Repo()..missing = true;
    await _open(tester, repo, width: 650);
    expect(find.text('Карточка визита недоступна'), findsOneWidget);
    final refresh = find.byKey(_refresh);
    repo.missing = false;
    repo.fail = true;
    await _tap(tester, refresh);
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.byKey(_state), findsNothing);

    repo.fail = false;
    repo.current = ServiceVisitState.scheduled;
    await _tap(tester, find.text('Повторить'));
    expect(find.byKey(_state), findsOneWidget);
    final firstCount = repo.reads.length;
    final reply = repo.delayed = Completer<ServiceVisit?>();
    await tester.tap(refresh);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(refresh);
    await tester.pump(const Duration(milliseconds: 300));
    expect(repo.reads.length, firstCount + 1);
    repo.delayed = null;
    reply.complete(_visit(ServiceVisitState.readyForPickup));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(_state)).data, ServiceVisitState.readyForPickup.label);
    expect(repo.reads, everyElement(_id));
    expect(tester.takeException(), isNull);
  });
}
