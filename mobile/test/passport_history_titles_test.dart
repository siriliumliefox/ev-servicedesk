import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/car/vehicle_card_screen.dart';
import 'package:ev_servicedesk/ui/format.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Page;

class _Repo extends PrototypeRepository {
  _Repo() : super(latency: Duration.zero);

  bool failSecondPage = true;

  @override
  Future<List<AggregateStatusItem>> aggregateStatuses(int vehicleId) async => [
        AggregateStatusItem(
          aggregateTypeCode: 'cabin_filter',
          aggregateTypeName: vehicleId == 101 ? 'Салонный фильтр' : 'Фильтр климата',
          status: AggregateStatus.unknown,
        ),
      ];

  @override
  Future<Page<MaintenanceRecord>> maintenanceRecordsPage(
    int vehicleId, {
    int page = 1,
    int pageSize = 20,
    String? aggregateTypeCode,
  }) async {
    if (page == 2 && failSecondPage) throw const OfflineException();
    MaintenanceRecord record(int id, {String? code, String? description, required MaintenanceKind kind}) =>
        MaintenanceRecord(
          id: id,
          aggregateTypeCode: code,
          performedAt: DateTime(2026, 12, 20),
          mileageAtService: 10000 + id,
          kind: kind,
          description: description,
        );
    return Page(
      items: page == 1
          ? [
              record(1, code: 'cabin_filter', kind: MaintenanceKind.replacement, description: 'Проверили работу'),
              record(2, code: 'retired_code', kind: MaintenanceKind.work),
            ]
          : [record(3, kind: MaintenanceKind.work)],
      page: page,
      totalPages: 2,
    );
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('паспорт: действие, агрегат нужного авто, дата и повтор истории на 320 px', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repo = _Repo();
    await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
    await tester.pumpAndSettle();
    final summary = find.byKey(const Key('open-vehicle-card'));
    final known = find.byKey(const Key('record-1'));
    final unknown = find.byKey(const Key('record-2'));
    final more = find.byKey(const Key('more-records'));
    Finder inRow(Finder row, String value) => find.descendant(of: row, matching: find.text(value));
    Finder historyScroll() =>
        find.descendant(of: find.byType(VehicleCardScreen), matching: find.byType(Scrollable)).first;

    await _tap(tester, summary);
    await tester.scrollUntilVisible(known, 150, scrollable: historyScroll());
    expect(inRow(known, 'Замена · Салонный фильтр'), findsOneWidget);
    expect(inRow(known, formatDate(DateTime(2026, 12, 20))), findsOneWidget);
    expect(inRow(known, formatKm(10001)), findsOneWidget);
    expect(inRow(known, 'Проверили работу'), findsOneWidget);
    expect(inRow(unknown, 'Работа'), findsOneWidget);
    expect(find.descendant(of: unknown, matching: find.byType(Text)), findsNWidgets(3));
    expect(find.textContaining('retired_code'), findsNothing);

    await tester.scrollUntilVisible(more, 150, scrollable: historyScroll());
    await _tap(tester, more);
    expect(find.text('Повторить'), findsOneWidget);
    expect(known, findsOneWidget);
    repo.failSecondPage = false;
    await _tap(tester, more);
    expect(inRow(find.byKey(const Key('record-3')), 'Работа'), findsOneWidget);
    expect(more, findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.byKey(const Key('vehicle-switcher')));
    await _tap(tester, find.descendant(of: find.byType(BottomSheet), matching: find.textContaining('Zeekr 001')));
    await _tap(tester, summary);
    await tester.scrollUntilVisible(known, 150, scrollable: historyScroll());
    expect(inRow(known, 'Замена · Фильтр климата'), findsOneWidget);
    expect(inRow(known, 'Замена · Салонный фильтр'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
