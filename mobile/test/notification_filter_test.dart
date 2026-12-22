import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/screens/news/notification_feed.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

NotificationItem _notification(int id, NotificationType type, {bool read = false}) => NotificationItem(
      id: id,
      type: type,
      message: 'Уведомление $id\nОписание $id',
      createdAt: DateTime(2026, 12, 21),
      readAt: read ? DateTime(2026, 12, 22) : null,
    );

class _Repo extends PrototypeRepository {
  _Repo() : super(latency: Duration.zero);

  final items = [
    _notification(1, NotificationType.firmware),
    _notification(2, NotificationType.firmware, read: true),
    _notification(3, NotificationType.news),
  ];
  final reads = <int>[];
  bool failRead = false;

  @override
  Future<List<Vehicle>> vehicles() async => const [];

  @override
  Future<List<NotificationItem>> notifications() async => List.of(items);

  @override
  Future<void> markNotificationRead(int id) async {
    reads.add(id);
    if (failRead) throw Exception('test read failure');
    final i = items.indexWhere((n) => n.id == id);
    items[i] = items[i].markRead(DateTime(2026, 12, 22));
  }
}

Finder get _unread => find.byKey(const Key('filter-unread'));
Finder _row(int id) => find.byKey(Key('notification-$id'));
Finder _type(String id) => find.byKey(Key('filter-$id'));

Future<void> _pump(WidgetTester tester, _Repo repo, {bool news = false}) async {
  tester.view.physicalSize = const Size(320, 852);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final state = AppState(repo, signedIn: true);
  addTearDown(state.dispose);
  await state.refresh();
  await tester.pumpWidget(AppScope(
    state: state,
    child: MaterialApp(
      theme: evTheme(Brightness.light),
      home: news
          ? const Scaffold(
              body: NotificationFeed(
                types: [NotificationType.news, NotificationType.promo],
                emptyTitle: 'Новостей пока нет',
                emptyMessage: 'Здесь появятся новости',
              ),
            )
          : const NotificationCenterScreen(),
    ),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('центр: непрочитанные по типу, открытие, обновление и снятие фильтра', (tester) async {
    final repo = _Repo();
    await _pump(tester, repo);
    expect(find.text('Непрочитанные · 2'), findsOneWidget);
    expect(tester.widget<FilterChip>(_unread).selected, isFalse);
    expect(_row(2), findsOneWidget);
    await _tap(tester, _unread);
    expect(_row(2), findsNothing);
    expect(_row(1), findsOneWidget);
    expect(_row(3), findsOneWidget);

    await _tap(tester, _type('firmware'));
    expect(find.text('Непрочитанные · 1'), findsOneWidget);
    expect(find.text('В разделе «Прошивка»'), findsOneWidget);
    expect(_row(3), findsNothing);
    expect(repo.reads, isEmpty);
    await _tap(tester, _row(1));
    expect(find.byKey(const Key('notification-title')), findsOneWidget);
    expect(find.text('Описание 1'), findsOneWidget);
    expect(repo.reads, [1]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Непрочитанных нет'), findsOneWidget);
    expect(find.text('Непрочитанные · 0'), findsOneWidget);
    expect(_row(1), findsNothing);

    repo.items.add(_notification(4, NotificationType.firmware));
    await tester.drag(find.byType(SingleChildScrollView).last, const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(_row(4), findsOneWidget);
    expect(tester.widget<ChoiceChip>(_type('firmware')).selected, isTrue);
    expect(tester.widget<FilterChip>(_unread).selected, isTrue);
    await _tap(tester, _unread);
    expect(_row(1), findsOneWidget);
    expect(_row(2), findsOneWidget);
    expect(_row(3), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('центр: неудачная отметка не скрывает непрочитанное', (tester) async {
    final repo = _Repo()..failRead = true;
    await _pump(tester, repo);
    await _tap(tester, _unread);
    await _tap(tester, _row(1));
    expect(find.byKey(const Key('notification-title')), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_row(1), findsOneWidget);
    expect(find.text('Непрочитанные · 2'), findsOneWidget);
  });

  testWidgets('новости сохраняют существующие фильтры без переключателя непрочитанных', (tester) async {
    await _pump(tester, _Repo(), news: true);
    expect(_unread, findsNothing);
    expect(_row(1), findsNothing);
    expect(_row(3), findsOneWidget);
  });
}
