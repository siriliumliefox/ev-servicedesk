import 'dart:async';
import 'dart:io' show HttpException, OSError, SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:ev_servicedesk/data/api/api_client.dart';
import 'package:ev_servicedesk/data/api/token_store.dart';
import 'package:ev_servicedesk/data/repository.dart';

ApiClient _api(http.Client client, {Duration timeout = const Duration(seconds: 1)}) => ApiClient(
      baseUrl: Uri.parse('https://api.example.test'),
      tokens: MemoryTokenStore(),
      httpClient: client,
      timeout: timeout,
    );

Matcher _offline(OfflineKind kind, {int? socketCode}) => throwsA(
      isA<OfflineException>()
          .having((error) => error.kind, 'kind', kind)
          .having((error) => error.socketCode, 'socketCode', socketCode)
          .having((error) => error.toString(), 'текст для пользователя', 'Нет подключения к интернету'),
    );

void main() {
  test('сокет: числовой код ОС сохраняется, исходное сообщение не показывается', () async {
    final api = _api(MockClient((_) async {
      throw const SocketException('не для журнала', osError: OSError('не для журнала', 104));
    }));
    await expectLater(api.send('GET', '/test', auth: false), _offline(OfflineKind.socket, socketCode: 104));
  });

  test('ошибки чтения и ошибки HTTP-клиента различаются', () async {
    final io = _api(MockClient((_) async => throw const HttpException('не для журнала')));
    final client = _api(MockClient((_) async => throw http.ClientException('не для журнала')));
    await expectLater(io.send('GET', '/test', auth: false), _offline(OfflineKind.io));
    await expectLater(client.send('GET', '/test', auth: false), _offline(OfflineKind.client));
  });

  test('тайм-аут остаётся ошибкой сети и помечается отдельно', () async {
    final stalled = Completer<http.Response>();
    final api = _api(MockClient((_) => stalled.future), timeout: const Duration(milliseconds: 15));
    await expectLater(api.send('GET', '/test', auth: false), _offline(OfflineKind.timeout));
    stalled.complete(http.Response('{}', 200));
  });
}
