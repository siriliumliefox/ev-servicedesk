// UI E2E главы 20 (ADR 0024 п. 1): клиентский сценарий в симуляторе против стека backend — «Обучение» (Markdown),
// дерево решений → эскалация → тикет с фото (presign → MinIO стека) → ответ инженера приходит в чат по WebSocket →
// новость в центре уведомлений. Инженер — backend/scripts/e2e_support.py answer на Mac (запускает e2e_ui.sh):
// ждёт тикет из дерева, отвечает и публикует новость. Тексты — docs/specs/support_flow.json.
// Запуск: mobile/scripts/e2e_ui.sh.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:ev_servicedesk/data/api/token_store.dart';
import 'package:ev_servicedesk/data/attachments.dart';
import 'package:ev_servicedesk/data/models.dart';
import 'package:ev_servicedesk/data/repository.dart';
import 'package:ev_servicedesk/main.dart';
import 'package:ev_servicedesk/screens/support/attachment_tray.dart';
import 'package:ev_servicedesk/screens/support/decision_tree_screen.dart';
import 'package:ev_servicedesk/screens/support/support_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_chat_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_create_screen.dart';
import 'package:ev_servicedesk/screens/support/ticket_media_screen.dart';
import 'package:ev_servicedesk/ui/states.dart';

import 'support.dart';

const _phone = String.fromEnvironment('E2E_SUPPORT_PHONE');
const _mediaPhone = String.fromEnvironment('E2E_MEDIA_PHONE');
const _code = String.fromEnvironment('E2E_CODE');

/// Системный выбор фото автотест нажать не может (ADR 0024 п. 9): «галерея» отдаёт настоящий JPEG.
class _JpegSource implements AttachmentSource {
  var opens = 0;

  @override
  Future<LocalAttachment?> pick(AttachmentType type, {required bool camera}) async {
    opens++;
    final bytes = base64Decode(
      '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////'
      '////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA=',
    );
    final file = File('${Directory.systemTemp.path}/e2e-${DateTime.now().microsecondsSinceEpoch}.jpg')
      ..writeAsBytesSync(bytes);
    return LocalAttachment(path: file.path, fileType: AttachmentType.photo, sizeBytes: bytes.length);
  }
}

// Синтетические JPEG с разными размерами, чтобы проверить не только открытие экрана.
const _ticketJpeg =
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
  'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
  'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAMABADASIA'
  'AhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAb/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEB'
  'AQAAAAAAAAAAAAAAAAAABQb/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCDAVwd'
  '/9k=';
const _messageJpeg =
  '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
  'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
  'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAPABcDASIA'
  'AhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFgEB'
  'AQEAAAAAAAAAAAAAAAAAAAYH/8QAFBEBAAAAAAAAAAAAAAAAAAAAAP/aAAwDAQACEQMRAD8AjASb'
  'QgAH/9k=';

/// Системный выбор фото автотест нажать не может (ADR 0024 п. 9): «галерея» отдаёт настоящий JPEG.
class _GalleryJpegSource implements AttachmentSource {
  var opens = 0;

  @override
  Future<LocalAttachment?> pick(AttachmentType type, {required bool camera}) async {
    opens++;
    final bytes = base64Decode(opens == 1 ? _ticketJpeg : _messageJpeg);
    final file = File('${Directory.systemTemp.path}/e2e-${DateTime.now().microsecondsSinceEpoch}.jpg')
      ..writeAsBytesSync(bytes);
    return LocalAttachment(path: file.path, fileType: AttachmentType.photo, sizeBytes: bytes.length);
  }
}

// В CI выводим только тип или безопасный код, без ответа сервера, URL и пользовательских данных.
String _errorKind(Object? error) => switch (error) {
      ApiException(:final code) when RegExp(r'^[A-Z][A-Z0-9_]{0,40}$').hasMatch(code) => code,
      ApiException() => 'ApiException',
      OfflineException(:final kind, :final socketCode, :final phase, :final clientReason) =>
        'OfflineException(${kind?.name ?? 'unknown'}, errno=${socketCode ?? 'none'}, '
            'phase=${phase?.name ?? 'none'}, reason=${clientReason?.name ?? 'none'})',
      null => 'нет причины',
      _ => error.runtimeType.toString(),
    };

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets('обучение → дерево решений → тикет с фото → ответ инженера в чате → новость', (tester) async {
    expect(apiBaseUrl, isNotEmpty, reason: 'нужен --dart-define=API_BASE_URL');
    expect(_phone, startsWith('+375'), reason: 'нужен --dart-define=E2E_SUPPORT_PHONE');
    await (await SecureTokenStore.open()).clear();
    final attachmentSource = _JpegSource();
    await tester.pumpWidget(EvServiceDeskApp(repository: await createRepository(), attachmentSource: attachmentSource));

    // Вход новым клиентом и авто по VIN.
    await waitFor(tester, find.text('Получить код'));
    await tester.enterText(find.byKey(const Key('phone')), _phone.substring(4));
    await tapLikeUser(tester, find.text('Получить код'));
    await waitFor(tester, find.byKey(const Key('code')));
    await tester.enterText(find.byKey(const Key('code')), _code);
    await tapLikeUser(tester, find.descendant(of: find.byKey(const Key('consent')), matching: find.byType(Checkbox)));
    await tapLikeUser(tester, find.text('Войти'));
    await waitFor(tester, find.byKey(const Key('vin')));
    final random = Random();
    await tester.enterText(
        find.byKey(const Key('vin')), 'L6TZ001${List.generate(10, (_) => random.nextInt(10)).join()}');
    await tapLikeUser(tester, find.text('Добавить'));
    await waitFor(tester, find.byKey(const Key('open-vehicle-card')));

    // «Обучение»: статья в Markdown — заголовки без символов разметки.
    await tapLikeUser(tester, find.descendant(of: find.byType(NavigationBar), matching: find.text('Обучение')));
    await waitFor(tester, find.text('Как обновить карты навигации'));
    await tapLikeUser(tester, find.text('Как обновить карты навигации'));
    await waitFor(tester, find.byKey(const Key('article-content')));
    expect(find.text('Как обновить'), findsOneWidget);
    expect(find.textContaining('## '), findsNothing);
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 500));

    // «Поддержка» → дерево решений → эскалация.
    await tapLikeUser(tester, find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка')));
    final support = find.byType(SupportScreen);
    final article = find.ancestor(
      of: find.descendant(of: support, matching: find.text('Навигация не строит маршрут')),
      matching: find.byType(InkWell),
    );
    await waitFor(tester, article);
    await tapLikeUser(tester, article);
    final tree = find.byType(DecisionTreeScreen);
    final no = find.descendant(of: tree, matching: find.text('Нет'));
    final emptyTree = find.descendant(of: tree, matching: find.text('Сценарий пока не заполнен'));
    final treeError = find.descendant(of: tree, matching: find.byType(ErrorState));
    try {
      final result = await waitForAny(tester, [no, emptyTree, treeError]);
      if (result == treeError) {
        final error = tester.widget<ErrorState>(treeError).error;
        throw TestFailure('Ошибка загрузки дерева диагностики: ${_errorKind(error)}');
      }
      expect(result, no, reason: 'Вместо первого ответа показано пустое дерево');
    } on TestFailure {
      final opened = tree.evaluate().isNotEmpty;
      final loading = find.descendant(of: tree, matching: find.byType(CircularProgressIndicator)).evaluate().isNotEmpty;
      final state = !opened ? 'экран не открылся' : loading ? 'дерево ещё загружается' : 'первый ответ не появился';
      if (emptyTree.evaluate().isNotEmpty || treeError.evaluate().isNotEmpty) rethrow;
      throw TestFailure('Переход из карточки диагностики: $state');
    }
    await tapLikeUser(tester, no);
    await waitFor(tester, find.text('Нет, не строится'));
    await tapLikeUser(tester, find.text('Нет, не строится'));
    await waitFor(tester, find.byKey(const Key('escalate')));
    await tapLikeUser(tester, find.byKey(const Key('escalate')));

    // Форма: категория и ход диагностики подставлены; фото загружается сразу после выбора.
    await waitFor(tester, find.byKey(const Key('category-navigation')));
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('category-navigation'))).selected, isTrue);
    final form = find.byType(TicketCreateScreen);
    await revealIn(tester, form, find.byKey(const Key('attach')));
    await tapLikeUser(tester, find.byKey(const Key('attach')));
    final gallery = find.byKey(const Key('attach-photo-gallery'));
    await waitFor(tester, gallery);
    await tapLikeUser(tester, gallery);
    final uploaded = find.descendant(of: form, matching: find.bySemanticsLabel(RegExp('Фото 1.*загружено')));
    final uploadError = find.descendant(of: form, matching: find.text('Не загрузилось — повторить'));
    try {
      final result = await waitForAny(tester, [uploaded, uploadError]);
      if (result == uploadError) {
        final tray = tester.widget<AttachmentTray>(find.descendant(of: form, matching: find.byType(AttachmentTray)));
        final failed = tray.uploads.items.firstWhere((item) => item.status == UploadStatus.failed);
        throw TestFailure('Ошибка загрузки фото: ${_errorKind(failed.error)}');
      }
    } on TestFailure {
      if (uploadError.evaluate().isNotEmpty) rethrow;
      final queued = find.descendant(of: form, matching: find.byKey(const Key('attachment-0'))).evaluate().isNotEmpty;
      throw TestFailure('Фото не загрузилось: выбор вызван ${attachmentSource.opens} раз, файл в очереди: $queued');
    }
    await revealIn(tester, form, find.byKey(const Key('submit-ticket')));
    await tapLikeUser(tester, find.byKey(const Key('submit-ticket')));

    // Чат: своё сообщение с фото, затем ответ инженера — без обновления экрана (WebSocket).
    await waitFor(tester, find.byKey(const Key('chat-messages')));
    expect(find.textContaining('Навигация не строит маршрут'), findsWidgets);
    await waitForAny(tester, [find.textContaining('Обновите карты по инструкции')],
        timeout: const Duration(seconds: 90));
    await waitFor(tester, find.descendant(of: find.byKey(const Key('chat-status')), matching: find.text('В работе')));
    expect(find.byKey(const Key('chat-reconnecting')), findsNothing);

    // Центр уведомлений: новость, опубликованная после регистрации клиента.
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 500));
    await tapLikeUser(tester, find.byKey(const Key('notification-bell')).first);
    await waitForAny(tester, [find.text('Новый сервисный центр в Гомеле')], timeout: const Duration(seconds: 30));
    await tapLikeUser(tester, find.text('Новый сервисный центр в Гомеле'));
    await waitFor(tester, find.byKey(const Key('notification-title')));
  });

  // A separate test case is still run if the legacy support scenario fails.
  // Its non-navigation ticket cannot satisfy the legacy engineer responder.
  testWidgets('галерея реального обращения: исходное фото и фото из сообщения', (tester) async {
    expect(apiBaseUrl, isNotEmpty, reason: 'нужен тестовый API');
    expect(_mediaPhone, startsWith('+375'), reason: 'нужен отдельный синтетический владелец');
    await tester.pumpWidget(const SizedBox.shrink());
    await (await SecureTokenStore.open()).clear();
    final repository = await createRepository();
    final attachmentSource = _GalleryJpegSource();
    await tester.pumpWidget(EvServiceDeskApp(repository: repository, attachmentSource: attachmentSource));

    await requestCode(tester, _mediaPhone);
    await tester.enterText(find.byKey(const Key('code')), _code);
    await tapLikeUser(tester, find.descendant(of: find.byKey(const Key('consent')), matching: find.byType(Checkbox)));
    await tapLikeUser(tester, find.text('Войти'));
    await waitFor(tester, find.byKey(const Key('vin')));
    await tester.enterText(find.byKey(const Key('vin')), 'L6TZ0019900109012');
    await tapLikeUser(tester, find.text('Добавить'));
    await waitFor(tester, find.byKey(const Key('open-vehicle-card')));

    final support = find.descendant(of: find.byType(NavigationBar), matching: find.text('Поддержка'));
    await tapLikeUser(tester, support);
    final create = find.byKey(const Key('new-ticket'));
    await waitFor(tester, create);
    await tapLikeUser(tester, create);
    final form = find.byType(TicketCreateScreen);
    final category = find.byKey(const Key('category-audio'));
    await waitFor(tester, category);
    await tapLikeUser(tester, category);
    const originalText = 'Тестовое обращение с исходным фото';
    final description = find.byKey(const Key('description'));
    await revealIn(tester, form, description);
    await tester.enterText(description, originalText);
    final attach = find.descendant(of: form, matching: find.byKey(const Key('attach')));
    await revealIn(tester, form, attach);
    await tapLikeUser(tester, attach);
    final gallery = find.byKey(const Key('attach-photo-gallery'));
    await waitFor(tester, gallery);
    await tapLikeUser(tester, gallery);
    final uploaded = find.descendant(of: form, matching: find.bySemanticsLabel(RegExp('Фото 1.*загружено')));
    final uploadError = find.descendant(of: form, matching: find.text('Не загрузилось — повторить'));
    expect(await waitForAny(tester, [uploaded, uploadError]), uploaded,
        reason: 'Исходная фотография должна загрузиться в тестовое хранилище');
    final submit = find.byKey(const Key('submit-ticket'));
    await revealIn(tester, form, submit);
    await tapLikeUser(tester, submit);
    await waitFor(tester, find.byKey(const Key('chat-messages')));
    final originalBody = find.descendant(
      of: find.byKey(const Key('chat-messages')),
      matching: find.text(originalText),
    );
    await waitFor(tester, originalBody);
    final expectedStatus = find.descendant(of: find.byKey(const Key('chat-status')), matching: find.text('Новое'));
    await waitFor(tester, expectedStatus);

    // Вторая фотография приходит из отдельного сообщения, а не дублирует вложение обращения.
    final chat = find.byType(TicketChatScreen);
    final ticketId = tester.widget<TicketChatScreen>(chat).ticket.id;
    // Уведомление о создании тикета может ещё закрывать композер после ответа инженера.
    final attachInChat = find.descendant(
      of: chat,
      matching: find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.key == const Key('attach') && widget.onPressed != null,
        description: 'доступная кнопка прикрепления файла в чате',
      ),
    ).hitTestable();
    await waitFor(tester, attachInChat);
    await tester.tap(attachInChat);
    await waitFor(tester, gallery);
    await tapLikeUser(tester, gallery);
    final chatUploaded = find.descendant(of: chat, matching: find.bySemanticsLabel(RegExp('Фото 1.*загружено')));
    final chatUploadError = find.descendant(of: chat, matching: find.text('Не загрузилось — повторить'));
    expect(await waitForAny(tester, [chatUploaded, chatUploadError]), chatUploaded,
        reason: 'Фото для сообщения должно загрузиться в тестовое хранилище');
    const sentText = 'Дополнительное фото для инженера';
    await tester.enterText(find.byKey(const Key('message')), sentText);
    await tapLikeUser(tester, find.byKey(const Key('send')));
    final sentMessageText = find.descendant(
      of: find.byKey(const Key('chat-messages')),
      matching: find.text(sentText),
    );
    await waitFor(tester, sentMessageText);
    expect(attachmentSource.opens, 2);

    final original = await repository.ticket(ticketId);
    final message = (await repository.messages(ticketId)).singleWhere((m) => m.body == sentText);
    expect(original.attachments.map((a) => a.fileType), [AttachmentType.photo]);
    expect(message.attachments.map((a) => a.fileType), [AttachmentType.photo]);

    final mediaButton = find.byKey(const Key('open-ticket-media'));
    await waitFor(tester, mediaButton);
    await tapLikeUser(tester, mediaButton);
    final media = find.byType(TicketMediaScreen);
    final originalRow = find.byKey(const Key('media-original-0'));
    final messageRow = find.byKey(Key('media-message-${message.id}-0'));
    await waitFor(tester, originalRow);
    final refresh = find.descendant(of: media, matching: find.byType(RefreshIndicator));
    // Дожидаемся завершения нового запроса списка, не только его запуска жестом.
    await tester.widget<RefreshIndicator>(refresh).onRefresh();
    await tester.pump();

    Future<void> checkPhoto(Finder row, int width, int height) async {
      await waitFor(tester, find.byKey(const Key('refresh-ticket-media')));
      await revealIn(tester, media, row);
      expect(row, findsOneWidget);
      await tapLikeUser(tester, find.descendant(of: row, matching: find.text('Открыть фото')));
      final decoded = find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image?.width == width && widget.image?.height == height,
          description: 'декодированное тестовое фото ${width}x$height',
        ),
      );
      final error = find.textContaining('Фото не загрузилось.');
      expect(await waitForAny(tester, [decoded, error]), decoded,
          reason: 'На экране просмотра должна быть декодированная фотография');
      expect(decoded, findsOneWidget);
      await tester.pageBack();
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(find.descendant(of: originalRow, matching: find.text('Исходное обращение')), findsOneWidget);
    await checkPhoto(originalRow, 16, 12);
    await checkPhoto(messageRow, 23, 15);
    debugPrint('PASS  фото обращения и сообщения декодированы в галерее');
    await tester.pageBack();
    await tester.pump(const Duration(milliseconds: 500));
    await waitFor(tester, find.byKey(const Key('chat-messages')));
    expect(tester.widget<TicketChatScreen>(chat).ticket.id, ticketId);
    expect(sentMessageText, findsOneWidget);
    expect(originalBody, findsOneWidget);
    expect(expectedStatus, findsOneWidget);
  });
}
