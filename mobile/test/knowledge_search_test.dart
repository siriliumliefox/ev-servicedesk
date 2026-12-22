import 'package:ev_servicedesk/app/app_state.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/screens/learning/learning_screen.dart';
import 'package:ev_servicedesk/screens/support/decision_tree_screen.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:ev_servicedesk/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _first = Vehicle(
  id: 101, vin: 'DEMO0000000001234', mileage: 10,
  vehicleModel: VehicleModel(id: 1, brand: 'Zeekr', model: '001'),
);
const _second = Vehicle(
  id: 102, vin: 'DEMO0000000005678', mileage: 20,
  vehicleModel: VehicleModel(id: 2, brand: 'Zeekr', model: 'X'),
);
const _field = Key('knowledge-search');

class _KnowledgeRepo extends PrototypeRepository {
  _KnowledgeRepo() : super(latency: Duration.zero);

  @override
  Future<List<Vehicle>> vehicles() async => const [_first, _second];

  @override
  Future<List<NotificationItem>> notifications() async => const [];

  @override
  Future<List<KnowledgeArticle>> articles(int? modelId, ArticleType articleType) async => [
        if (modelId == 1) ...[
          KnowledgeArticle(id: 1, vehicleModelId: modelId, articleType: articleType,
              title: 'Навигация', content: 'Проверьте приём сигнала GPS'),
          KnowledgeArticle(id: 2, vehicleModelId: modelId, articleType: articleType,
              title: 'Подключение телефона', content: 'Включите Bluetooth'),
        ],
        if (modelId == 2)
          KnowledgeArticle(id: 3, vehicleModelId: modelId, articleType: articleType,
              title: 'Подключение зарядки', content: 'Откройте крышку порта'),
      ];

  @override
  Future<List<DecisionTreeNode>> decisionTree(int articleId) async => [
    DecisionTreeNode(id: 1, articleId: articleId, questionText: 'Виден ли сигнал?', isRoot: true),
  ];
}

Future<AppState> _mount(WidgetTester tester, Widget screen) async {
  tester.view.physicalSize = const Size(320, 852);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final state = AppState(_KnowledgeRepo(), signedIn: true);
  addTearDown(state.dispose);
  await state.refresh();
  state.selectVehicle(_first.id);
  await tester.pumpWidget(AppScope(
    state: state,
    child: MaterialApp(theme: evTheme(Brightness.light), home: screen),
  ));
  await tester.pumpAndSettle();
  return state;
}

Future<void> _search(WidgetTester tester, String value) async {
  await tester.enterText(find.byKey(_field), value);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('обучение: поиск по тексту, очистка и переключение автомобиля', (tester) async {
    final state = await _mount(tester, const LearningScreen());
    await _search(tester, '  ПРИЕМ gps ');
    expect(find.text('Навигация'), findsOneWidget);
    expect(find.text('Подключение телефона'), findsNothing);
    await tester.tap(find.byKey(const Key('article-1')));
    await tester.pumpAndSettle();
    expect(find.byType(ArticleScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _search(tester, 'не существует');
    expect(find.text('Ничего не найдено'), findsOneWidget);
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pumpAndSettle();
    expect(find.text('Подключение телефона'), findsOneWidget);
    await _search(tester, 'навигация');
    state.selectVehicle(_second.id);
    await tester.pumpAndSettle();
    expect(find.text('Навигация'), findsNothing);
    expect(find.text('Подключение зарядки'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('неполадки: поиск оставляет переход к дереву диагностики', (tester) async {
    await _mount(tester, const SupportScreen());
    await _search(tester, 'навигация');
    expect(find.text('Подключение телефона'), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('article-1')));
    await tester.tap(find.byKey(const Key('article-1')));
    await tester.pumpAndSettle();
    expect(find.byType(DecisionTreeScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
