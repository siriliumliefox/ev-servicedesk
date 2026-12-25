import 'dart:async';

import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _liTitle = 'Неполадка Li Auto';
const _zeekrTitle = 'Неполадка Zeekr';
const _generalTitle = 'Общая неполадка';

List<KnowledgeArticle> _articles(int? modelId) => [
      if (modelId != null)
        KnowledgeArticle(
          id: modelId,
          vehicleModelId: modelId,
          articleType: ArticleType.troubleshooting,
          title: modelId == 1 ? _liTitle : _zeekrTitle,
          content: 'Инструкция только для этой модели',
        ),
      const KnowledgeArticle(
        id: 100,
        vehicleModelId: null,
        articleType: ArticleType.troubleshooting,
        title: _generalTitle,
        content: 'Инструкция без привязки к модели',
      ),
    ];

class _DeferredRepository extends PrototypeRepository {
  _DeferredRepository() : super(latency: Duration.zero);

  final _held = <int?, Completer<List<KnowledgeArticle>>>{};
  final requests = <int?>[];

  Completer<List<KnowledgeArticle>> holdNext(int? modelId) {
    final gate = Completer<List<KnowledgeArticle>>();
    _held[modelId] = gate;
    return gate;
  }

  @override
  Future<List<KnowledgeArticle>> articles(int? vehicleModelId, ArticleType type) {
    if (type != ArticleType.troubleshooting) return super.articles(vehicleModelId, type);
    requests.add(vehicleModelId);
    return _held.remove(vehicleModelId)?.future ?? Future.value(_articles(vehicleModelId));
  }
}

Future<AppState> _openSupport(WidgetTester tester, _DeferredRepository repo) async {
  tester.view.physicalSize = const Size(320, 900);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
  await tester.pumpAndSettle();
  final app = AppScope.read(tester.element(find.byType(SupportScreen)));
  expect(app.vehicle?.vehicleModel.id, 1);
  expect(find.text(_liTitle), findsOneWidget);
  return app;
}

void main() {
  testWidgets('смена модели скрывает старые инструкции и игнорирует запоздалый успешный ответ', (tester) async {
    final repo = _DeferredRepository();
    final app = await _openSupport(tester, repo);

    // Обновление в рамках той же модели сохраняет уже показанные данные.
    final li = repo.holdNext(1);
    final liRequests = repo.requests.where((id) => id == 1).length;
    unawaited(app.refresh());
    await tester.pumpAndSettle();
    expect(repo.requests.where((id) => id == 1).length, liRequests + 1);
    expect(find.text(_liTitle), findsOneWidget);

    // Переключение AppState — тот же путь, который использует переключатель авто.
    // Держим новую загрузку, чтобы обнаружить даже краткое отображение чужой модели.
    final zeekr = repo.holdNext(2);
    final zeekrVehicle = app.vehicles.singleWhere((v) => v.vehicleModel.id == 2);
    app.selectVehicle(zeekrVehicle.id);
    await tester.pump();
    expect(repo.requests.last, 2);
    expect(find.text(_liTitle), findsNothing);
    expect(find.text(_zeekrTitle), findsNothing);

    zeekr.complete(_articles(2));
    await tester.pumpAndSettle();
    expect(find.text(_zeekrTitle), findsOneWidget);
    expect(find.text(_liTitle), findsNothing);
    li.complete(_articles(1));
    await tester.pumpAndSettle();
    expect(find.text(_zeekrTitle), findsOneWidget);
    expect(find.text(_liTitle), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('без авто показываются только общие инструкции, поздняя ошибка старой модели не заменяет список',
      (tester) async {
    final repo = _DeferredRepository();
    final app = await _openSupport(tester, repo);
    final li = repo.holdNext(1);
    final liRequests = repo.requests.where((id) => id == 1).length;
    unawaited(app.refresh());
    await tester.pumpAndSettle();
    expect(repo.requests.where((id) => id == 1).length, liRequests + 1);
    expect(find.text(_liTitle), findsOneWidget);

    final general = repo.holdNext(null);
    final generalRequests = repo.requests.where((id) => id == null).length;
    unawaited(app.setAccountScenario(AccountScenario.empty));
    // Пройти Future.delayed(Duration.zero) в фикстурах vehicles/notifications,
    // не ждать завершения анимации индикатора зависимого запроса.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(app.vehicle, isNull);
    expect(repo.requests.where((id) => id == null).length, generalRequests + 1);
    expect(find.text(_liTitle), findsNothing);

    general.complete(_articles(null));
    await tester.pumpAndSettle();
    expect(find.text(_generalTitle), findsOneWidget);
    expect(find.text(_liTitle), findsNothing);
    li.completeError(const OfflineException());
    await tester.pumpAndSettle();
    expect(find.text(_generalTitle), findsOneWidget);
    expect(find.text(_liTitle), findsNothing);
    expect(find.text('Повторить'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
