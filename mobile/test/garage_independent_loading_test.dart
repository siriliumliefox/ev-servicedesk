import 'dart:async';

import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/car/car_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

NotificationItem _notification(int id, NotificationType type, {bool read = false}) => NotificationItem(
      id: id,
      type: type,
      message: 'Уведомление',
      createdAt: DateTime(2026, 12, 24),
      readAt: read ? DateTime(2026, 12, 25) : null,
    );

class _Repo extends PrototypeRepository {
  _Repo({AccountScenario account = AccountScenario.multiple})
      : super(account: account, latency: Duration.zero);

  Completer<List<Vehicle>>? nextVehicles;
  Completer<List<NotificationItem>>? nextNotifications;
  int notificationCalls = 0;
  final ended = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get sessionEnded => ended.stream;

  @override
  Future<List<Vehicle>> vehicles() {
    final pending = nextVehicles;
    nextVehicles = null;
    return pending?.future ?? super.vehicles();
  }

  @override
  Future<List<NotificationItem>> notifications() async {
    notificationCalls++;
    final pending = nextNotifications;
    nextNotifications = null;
    if (pending != null) return pending.future;
    return const [];
  }
}

void main() {
  for (final scenario in [AccountScenario.single, AccountScenario.empty]) {
    testWidgets('гараж ${scenario.name}: список авто не ожидает счётчика уведомлений', (tester) async {
      tester.view.physicalSize = const Size(320, 850);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final repo = _Repo(account: scenario);
      addTearDown(repo.ended.close);
      final vehicles = (await tester.runAsync(repo.vehicles))!;
      final vehicleReply = Completer<List<Vehicle>>();
      repo.nextVehicles = vehicleReply;
      await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
      await tester.pump();
      final app = AppScope.read(tester.element(find.byType(CarScreen)));
      expect(app.loadingVehicles, isTrue);
      // Вкладка «Новости» также монтируется в IndexedStack. Её начальный запрос
      // уже сделан; удерживаем только следующий запрос счётчика после GET авто.
      expect(repo.notificationCalls, greaterThan(0));
      final badgeReply = Completer<List<NotificationItem>>();
      repo.nextNotifications = badgeReply;
      final before = repo.notificationCalls;
      vehicleReply.complete(vehicles);
      await tester.pump();
      expect(repo.nextNotifications, isNull);
      expect(badgeReply.isCompleted, isFalse);
      expect(app.loadingVehicles, isFalse);
      expect(app.vehicles, vehicles);
      expect(app.unreadNotifications, 0);
      // Не ждём pumpAndSettle до проверки состояния — старый код держит спиннер.
      await tester.pump();
      await tester.pump();
      if (scenario == AccountScenario.empty) {
        expect(find.text('Добавьте автомобиль'), findsOneWidget);
        expect(find.byKey(const Key('open-vehicle-card')), findsNothing);
      } else {
        expect(find.byKey(const Key('open-vehicle-card')), findsOneWidget);
        expect(find.text('Добавьте автомобиль'), findsNothing);
      }
      expect(repo.notificationCalls, greaterThanOrEqualTo(before + 1));
      final callsBeforeBadge = repo.notificationCalls;
      badgeReply.complete([
        _notification(1, NotificationType.news),
        _notification(2, NotificationType.maintenance),
        _notification(3, NotificationType.news, read: true),
      ]);
      await tester.pumpAndSettle();
      expect(app.unreadNotifications, 2);
      expect(app.unreadNews, 1);
      expect(repo.notificationCalls, callsBeforeBadge);
      expect(tester.takeException(), isNull);
    });
  }

  test('счётчик: поздний ответ и ошибка не перезаписывают последнее значение', () async {
    final repo = _Repo();
    final app = AppState(repo, signedIn: true);
    addTearDown(repo.ended.close);
    addTearDown(app.dispose);
    final old = Completer<List<NotificationItem>>();
    repo.nextNotifications = old;
    final first = app.refreshUnread();
    final newest = Completer<List<NotificationItem>>();
    repo.nextNotifications = newest;
    final second = app.refreshUnread();
    newest.complete([_notification(1, NotificationType.news)]);
    await second;
    expect(app.unreadNotifications, 1);
    expect(app.unreadNews, 1);
    old.complete([_notification(2, NotificationType.maintenance), _notification(3, NotificationType.maintenance)]);
    await first;
    expect(app.unreadNotifications, 1);
    expect(app.unreadNews, 1);

    final failed = Completer<List<NotificationItem>>();
    repo.nextNotifications = failed;
    final third = app.refreshUnread();
    failed.completeError(StateError('invalid test payload'));
    await third;
    expect(app.unreadNotifications, 1);
    expect(app.unreadNews, 1);
  });

  for (final serverEnded in [false, true]) {
    test('выход (serverEnded=$serverEnded): поздние авто и счётчик не возвращают старые данные', () async {
      final repo = _Repo();
      final app = AppState(repo, signedIn: true);
      addTearDown(repo.ended.close);
      addTearDown(app.dispose);
      final oldVehicles = await repo.vehicles();
      final vehicles = Completer<List<Vehicle>>();
      final badge = Completer<List<NotificationItem>>();
      repo.nextVehicles = vehicles;
      repo.nextNotifications = badge;
      final loadingVehicles = app.refresh();
      final loadingBadge = app.refreshUnread();
      if (serverEnded) {
        repo.ended.add(null);
      } else {
        await app.signOut();
      }
      expect(app.signedIn, isFalse);
      expect(app.loadingVehicles, isFalse);

      // Новый вход до поздних ответов старой сессии.
      repo.reset(AccountScenario.empty);
      await app.signIn();
      vehicles.complete(oldVehicles);
      badge.complete([_notification(1, NotificationType.news)]);
      await loadingVehicles;
      await loadingBadge;
      expect(app.signedIn, isTrue);
      expect(app.vehicles, isEmpty);
      expect(app.unreadNotifications, 0);
      expect(app.unreadNews, 0);
      expect(app.loadingVehicles, isFalse);
    });
  }

  test('перекрывающиеся загрузки авто: последний результат и ошибка актуальны', () async {
    final repo = _Repo();
    final app = AppState(repo, signedIn: true);
    addTearDown(repo.ended.close);
    addTearDown(app.dispose);
    final oldVehicles = await repo.vehicles();
    final old = Completer<List<Vehicle>>();
    repo.nextVehicles = old;
    final first = app.refresh();
    final newest = Completer<List<Vehicle>>();
    repo.nextVehicles = newest;
    final second = app.refresh();
    newest.completeError(const OfflineException());
    await second;
    expect(app.vehiclesError, isA<OfflineException>());
    expect(app.loadingVehicles, isFalse);
    old.complete(oldVehicles);
    await first;
    expect(app.vehicles, isEmpty);
    expect(app.vehiclesError, isA<OfflineException>());
    expect(repo.notificationCalls, 0);
  });
}
