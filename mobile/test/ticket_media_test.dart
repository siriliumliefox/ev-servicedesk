import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _media = Key('open-ticket-media');
const _draft = Key('message');
const _same = TicketAttachment(fileName: 'same.jpg', fileType: AttachmentType.photo);
const _video = TicketAttachment(fileName: 'video.mp4', fileType: AttachmentType.video);

class _Repo extends PrototypeRepository {
  _Repo({this.hasMedia = true}) : super(latency: Duration.zero);

  final bool hasMedia;
  bool failMedia = false;
  bool deliverAnother = false;
  final ticketReads = <int>[];
  final conversationReads = <int>[];

  @override
  Future<Ticket> ticket(int ticketId) async {
    ticketReads.add(ticketId);
    if (failMedia) throw const OfflineException();
    final t = await super.ticket(ticketId);
    return Ticket(
      id: t.id,
      vehicleId: t.vehicleId,
      category: t.category,
      status: t.status,
      summary: t.summary,
      description: 'Исходное обращение',
      createdAt: t.createdAt,
      attachments: hasMedia ? const [_same] : const [],
    );
  }

  @override
  Future<List<TicketMessage>> messages(int ticketId, {int? afterId}) async {
    conversationReads.add(ticketId);
    if (!hasMedia) return const [];
    TicketMessage item(int id, {List<TicketAttachment> attachments = const [_same]}) => TicketMessage(
          id: id,
          fromClient: false,
          authorName: 'Инженер',
          body: 'Ответ инженера',
          createdAt: DateTime(2026, 12, 21),
          attachments: attachments,
        );
    return [item(121), item(121), item(122), if (deliverAnother) item(123, attachments: const [_video])];
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  expect(finder.hitTestable(), findsOneWidget);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _openChat(WidgetTester tester, _Repo repo) async {
  tester.view.physicalSize = const Size(320, 900);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(EvServiceDeskApp(repository: repo, signedIn: true));
  await tester.pumpAndSettle();
  await _tap(tester, find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
  await _tap(tester, find.text('Обращения'));
  await _tap(tester, find.byKey(const Key('ticket-1042')));
}

void main() {
  testWidgets('чат: единый список фото и видео не теряет черновик и не повторяет сообщения', (tester) async {
    final repo = _Repo();
    await _openChat(tester, repo);
    await tester.enterText(find.byKey(_draft), 'Черновик ответа');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Фото и видео'), findsOneWidget);
    await _tap(tester, find.byKey(_media));
    expect(find.text('Фото и видео'), findsOneWidget);
    expect(find.byKey(const Key('media-original-0')), findsOneWidget);
    expect(find.byKey(const Key('media-message-121-0')), findsOneWidget);
    expect(find.byKey(const Key('media-message-122-0')), findsOneWidget);
    expect(find.text('Файл недоступен'), findsNWidgets(3));
    expect(repo.ticketReads, [1042, 1042]);
    expect(repo.conversationReads, [1042, 1042]);

    repo.deliverAnother = true;
    await _tap(tester, find.byKey(const Key('refresh-ticket-media')));
    expect(find.byKey(const Key('media-message-123-0')), findsOneWidget);
    expect(repo.ticketReads, [1042, 1042, 1042]);
    expect(repo.conversationReads, [1042, 1042, 1042]);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(_draft)).controller!.text, 'Черновик ответа');
    expect(tester.takeException(), isNull);
  });

  testWidgets('чат: ошибка списка вложений допускает повтор, действительная пустота видна', (tester) async {
    final repo = _Repo(hasMedia: false);
    await _openChat(tester, repo);
    repo.failMedia = true;
    await _tap(tester, find.byKey(_media));
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('Фото и видео пока нет'), findsNothing);
    repo.failMedia = false;
    await _tap(tester, find.text('Повторить'));
    expect(find.text('Фото и видео пока нет'), findsOneWidget);
  });
}
