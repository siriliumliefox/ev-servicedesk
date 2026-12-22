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

  const droppedHeaders = 'Connection closed before full header was received';

  Future<ApiClient> signedIn(http.Client client) async {
    final api = _api(client);
    await api.startSession({'access_token': 'access-test', 'refresh_token': 'refresh-test'});
    return api;
  }

  test('дерево: точный GET повторяется один раз с прежним query и токеном', () async {
    var count = 0;
    final api = await signedIn(MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, '/v1/knowledge-articles/19/decision-tree');
      expect(request.url.queryParameters, {'page_size': '50'});
      expect(request.headers['Authorization'], 'Bearer access-test');
      if (++count == 1) throw http.ClientException(droppedHeaders);
      return http.Response('{"items":[]}', 200);
    }));
    expect(await api.getDecisionTree(19, pageSize: 50), {'items': []});
    expect(count, 2);
  });

  test('дерево: второй обрыв отправляется на экран без третьей попытки', () async {
    var count = 0;
    final api = await signedIn(MockClient((_) async {
      count++;
      throw http.ClientException(droppedHeaders);
    }));
    await expectLater(api.getDecisionTree(19, pageSize: 50),
        _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.closedBeforeHeaders));
    expect(count, 2);
  });

  test('дерево: неизвестный сбой и обрыв тела не повторяются', () async {
    for (final (message, phase, reason) in [
      ('unknown', OfflinePhase.headers, OfflineClientReason.other),
      ('Connection closed before full body was received', OfflinePhase.body, OfflineClientReason.closedDuringBody),
    ]) {
      var count = 0;
      final api = await signedIn(_StreamClient(() async {
        count++;
        final error = http.ClientException(message);
        if (phase == OfflinePhase.headers) throw error;
        return http.StreamedResponse(Stream<List<int>>.error(error), 200);
      }));
      await expectLater(api.getDecisionTree(19, pageSize: 50),
          _offline(OfflineKind.client, phase: phase, reason: reason));
      expect(count, 1);
    }
  });

  test('обычный GET и запись не повторяются при таком обрыве', () async {
    for (final method in ['GET', 'POST']) {
      var count = 0;
      final api = await signedIn(MockClient((request) async {
        expect(request.method, method);
        count++;
        throw http.ClientException(droppedHeaders);
      }));
      await expectLater(api.send(method, '/unrelated'),
          _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.closedBeforeHeaders));
      expect(count, 1);
    }
  });

  test('дерево: транспортный повтор не сбрасывается после 401 и refresh', () async {
    final methods = <String>[];
    final api = await signedIn(MockClient((request) async {
      methods.add(request.method);
      if (request.method == 'POST') {
        expect(request.url.path, '/v1/auth/refresh');
        return http.Response('{"access_token":"new-access","refresh_token":"new-refresh"}', 200);
      }
      if (methods.length == 2) return http.Response('{}', 401);
      throw http.ClientException(droppedHeaders);
    }));
    await expectLater(api.getDecisionTree(19, pageSize: 50),
        _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.closedBeforeHeaders));
    expect(methods, ['GET', 'GET', 'POST', 'GET']);
  });

  test('дерево: POST refresh не повторяется ни при первом входе, ни после 401', () async {
    for (final coldStart in [true, false]) {
      final methods = <String>[];
      final client = MockClient((request) async {
        methods.add(request.method);
        if (request.method == 'GET') return http.Response('{}', 401);
        expect(request.url.path, '/v1/auth/refresh');
        throw http.ClientException(droppedHeaders);
      });
      final api = coldStart
          ? ApiClient(
              baseUrl: Uri.parse('https://api.example.test'),
              tokens: MemoryTokenStore('refresh-test'),
              httpClient: client,
            )
          : await signedIn(client);
      await expectLater(api.getDecisionTree(19, pageSize: 50),
          _offline(OfflineKind.client, phase: OfflinePhase.headers, reason: OfflineClientReason.closedBeforeHeaders));
      expect(methods, coldStart ? ['POST'] : ['GET', 'POST']);
    }
  });
}
