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

class _StreamClient extends http.BaseClient {
  _StreamClient(this.response);

  final Future<http.StreamedResponse> Function() response;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => response();
}

Matcher _offline(OfflineKind kind, {int? socketCode, OfflinePhase? phase, OfflineClientReason? reason}) => throwsA(
      isA<OfflineException>()
          .having((error) => error.kind, 'kind', kind)
          .having((error) => error.socketCode, 'socketCode', socketCode)
          .having((error) => error.phase, 'phase', phase)
          .having((error) => error.clientReason, 'clientReason', reason)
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
    await expectLater(client.send('GET', '/test', auth: false),
        _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.other));
  });

  test('закрытие до заголовков и обрыв тела различаются', () async {
    final headers = _api(_StreamClient(
      () async => throw http.ClientException('Connection closed before full header was received'),
    ));
    final body = _api(_StreamClient(
      () async => http.StreamedResponse(
        Stream<List<int>>.error(http.ClientException('Connection closed while receiving data')),
        200,
      ),
    ));
    await expectLater(headers.send('GET', '/test', auth: false),
        _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.closedBeforeHeaders));
    await expectLater(body.send('GET', '/test', auth: false),
        _offline(OfflineKind.client, phase: OfflinePhase.body, reason: OfflineClientReason.closedDuringBody));
  });

  test('неизвестное сообщение и URI не попадают в диагностику', () async {
    final secret = Uri.parse('https://api.example.test/test?token=synthetic-secret');
    final body = _api(_StreamClient(
      () async => http.StreamedResponse(
        Stream<List<int>>.error(http.ClientException('Connection closed while receiving data: synthetic-secret', secret)),
        200,
      ),
    ));
    await expectLater(body.send('GET', '/test', auth: false),
        _offline(OfflineKind.client, phase: OfflinePhase.body, reason: OfflineClientReason.other));
  });

  test('закрытый экземпляр HTTP-клиента отличается от обрыва соединения', () async {
    final client = _api(_StreamClient(
      () async => throw http.ClientException('HTTP request failed. Client is already closed.'),
    ));
    await expectLater(client.send('GET', '/test', auth: false),
        _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.clientClosed));
  });

  test('тайм-аут остаётся ошибкой сети и помечается отдельно', () async {
    final stalled = Completer<http.Response>();
    final api = _api(MockClient((_) => stalled.future), timeout: const Duration(milliseconds: 15));
    await expectLater(api.send('GET', '/test', auth: false), _offline(OfflineKind.timeout));
    stalled.complete(http.Response('{}', 200));
  });
}
