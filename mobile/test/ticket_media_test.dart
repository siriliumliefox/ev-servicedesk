import 'dart:async';

import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/prototype_repository.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/data/ticket_live.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:ev_servicedesk/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _media = Key('open-ticket-media');
const _draft = Key('message');
const _same = TicketAttachment(fileName: 'same.jpg', fileType: AttachmentType.photo);
const _video = TicketAttachment(fileName: 'video.mp4', fileType: AttachmentType.video);

class _Live implements TicketLive {
  final channel = StreamController<TicketLiveEvent>.broadcast(sync: true);

  @override
  Stream<TicketLiveEvent> get events => channel.stream;
  @override
  final state = ValueNotifier<LiveState>(LiveState.live);
  @override
  void pause() {}
  @override
  void resume() {}
  @override
  Future<void> close() async {
    state.dispose();
    await channel.close();
  }
}

class _Repo extends PrototypeRepository {
  _Repo({this.hasMedia = true}) : super(latency: Duration.zero);

  final bool hasMedia;
  bool failMessages = false;
  bool deliverAnother = false;
  final ticketReads = <int>[];
  final conversationReads = <int>[];
  final live = _Live();

  @override
  TicketLive watchTicket(int ticketId, {required int afterId}) => live;

  TicketMessage item(int id, {List<TicketAttachment> attachments = const [_same]}) => TicketMessage(
        id: id,
        fromClient: false,
        authorName: 'Инженер',
        body: 'Ответ инженера',
        createdAt: DateTime(2026, 12, 21),
        attachments: attachments,
      );

  void deliverMedia() {
    deliverAnother = true;
    live.channel.add(LiveMessage(item(123, attachments: const [_video])));
  }

  @override
  Future<Ticket> ticket(int ticketId) async {
    ticketReads.add(ticketId);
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
    if (failMessages) throw const OfflineException();
    if (!hasMedia) return const [];
    final repeated = item(121, attachments: const [_same, _same]);
    return [
      repeated,
      repeated,
      item(122),
      if (deliverAnother) ...[
        item(123, attachments: const [_video]),
        item(124, attachments: const [
          TicketAttachment(
            fileName: 'later.jpg',
            fileType: AttachmentType.photo,
            url: 'https://example.invalid/later.jpg?test=private-signature',
          ),
        ]),
      ],
    ];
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
    tester.widget<TextField>(find.byKey(_draft)).focusNode?.unfocus();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Фото и видео'), findsOneWidget);
    await _tap(tester, find.byKey(_media));
    expect(find.text('Фото и видео'), findsOneWidget);
    expect(find.byKey(const Key('media-original-0')), findsOneWidget);
    expect(find.byKey(const Key('media-message-121-0')), findsOneWidget);
    expect(find.byKey(const Key('media-message-121-1')), findsOneWidget);
    expect(find.byKey(const Key('media-message-122-0')), findsOneWidget);
    expect(find.text('Файл недоступен'), findsNWidgets(4));
    expect(repo.ticketReads, [1042, 1042]);
    expect(repo.conversationReads, [1042, 1042]);

    repo.deliverMedia();
    await _tap(tester, find.byKey(const Key('refresh-ticket-media')));
    expect(find.byKey(const Key('media-message-123-0')), findsOneWidget);
    expect(repo.ticketReads, [1042, 1042, 1042]);
    expect(repo.conversationReads, [1042, 1042, 1042]);
    final later = find.byKey(const Key('media-message-124-0'));
    await tester.scrollUntilVisible(later, 150, scrollable: find.byType(Scrollable).first);
    await _tap(tester, find.descendant(of: later, matching: find.text('Открыть фото')));
    expect(find.textContaining('Фото не загрузилось'), findsOneWidget);
    expect(find.textContaining('private-signature'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(_draft)).controller!.text, 'Черновик ответа');
    expect(find.byKey(const Key('message-123')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('чат: ошибка списка вложений допускает повтор, действительная пустота видна', (tester) async {
    final repo = _Repo(hasMedia: false);
    await _openChat(tester, repo);
    repo.failMessages = true;
    await _tap(tester, find.byKey(_media));
    expect(find.text('Повторить'), findsOneWidget);
    expect(find.text('Фото и видео пока нет'), findsNothing);
    repo.failMessages = false;
    await _tap(tester, find.text('Повторить'));
    expect(find.text('Фото и видео пока нет'), findsOneWidget);
  });
}
