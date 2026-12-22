// HTTP-транспорт клиента (ADR 0022): JSON, тайм-аут, ошибки контракта, сессия и обновление токенов.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, IOException, SocketException;

import 'package:http/http.dart' as http;

import '../repository.dart';
import 'error_text.dart';
import 'token_store.dart';

class ApiClient {
  ApiClient({
    required this.baseUrl,
    required this.tokens,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _http = httpClient ?? http.Client();

  /// Адрес backend без /v1, например http://192.168.1.10:8000.
  final Uri baseUrl;
  final TokenStore tokens;
  final Duration timeout;
  final http.Client _http;

  // sync: подписчик (AppState) узнаёт о завершении сессии до того, как запрос вернёт ошибку экрану.
  final _sessionEnded = StreamController<void>.broadcast(sync: true);

  /// Сессия завершена сервером (refresh отклонён) — приложение возвращается к онбордингу.
  Stream<void> get sessionEnded => _sessionEnded.stream;

  String? _access;
  Future<String>? _refreshing;

  /// Вход потерян при обновлении хранилища — как завершённая сессия: экран входа с сообщением.
  Future<bool> hasSession() async {
    if (tokens.takeLostOnUpgrade()) {
      await endSession(notify: true);
      return false;
    }
    return await tokens.read() != null;
  }

  /// Пара токенов из verify-code: refresh — в хранилище до того, как access станет доступен запросам.
  Future<void> startSession(Map<String, Object?> authTokens) async {
    await tokens.write(authTokens['refresh_token']! as String);
    _access = authTokens['access_token']! as String;
  }

  Future<void> endSession({bool notify = false}) async {
    _access = null;
    await tokens.clear();
    if (notify) _sessionEnded.add(null);
  }

  Future<Object?> get(String path, {Map<String, Object?>? query}) => send('GET', path, query: query);

  /// Read-only diagnostic tree: a connection closed before headers gets one fresh request.
  Future<Object?> getDecisionTree(int articleId, {required int pageSize}) => _send(
        'GET',
        '/knowledge-articles/$articleId/decision-tree',
        query: {'page_size': pageSize},
        retryClosedRead: true,
      );

  Future<Object?> post(String path, {Object? body, bool auth = true}) => send('POST', path, body: body, auth: auth);

  Future<Object?> patch(String path, {Object? body}) => send('PATCH', path, body: body);

  Future<Object?> delete(String path) => send('DELETE', path);

  /// Запрос с авторизацией: на 401 — обновление токена и один повтор; повторный 401 завершает сессию.
  Future<Object?> send(String method, String path,
      {Object? body, Map<String, Object?>? query, bool auth = true}) =>
      _send(method, path, body: body, query: query, auth: auth);

  Future<Object?> _send(String method, String path,
      {Object? body, Map<String, Object?>? query, bool auth = true, bool retryClosedRead = false}) async {
    if (!auth) return _decode(await _raw(method, path, body: body, query: query));
    // The logical GET shares one transport retry across the ordinary 401 path.
    // The refresh call itself never enters this closure.
    var canRetry = retryClosedRead;
    Future<http.Response> request(String access) async {
      try {
        return await _raw(method, path, body: body, query: query, access: access);
      } on OfflineException catch (error) {
        if (!canRetry ||
            error.kind != OfflineKind.client ||
            error.phase != OfflinePhase.headers ||
            error.clientReason != OfflineClientReason.closedBeforeHeaders) {
          rethrow;
        }
        canRetry = false;
        return await _raw(method, path, body: body, query: query, access: access);
      }
    }

    var access = _access ?? await _refresh(null);
    var response = await request(access);
    if (response.statusCode == 401) {
      access = await _refresh(access);
      response = await request(access);
      if (response.statusCode == 401) {
        await endSession(notify: true);
        throw const ApiException('UNAUTHORIZED', sessionEndedText);
      }
    }
    return _decode(response);
  }

  /// Access-токен для WebSocket (первый кадр auth, ADR 0024 п. 8); stale — токен, отклонённый сервером (4401):
  /// обновляется тем же единственным refresh, что и для HTTP.
  Future<String> accessToken({String? stale}) async {
    final current = _access;
    if (stale == null && current != null) return current;
    return _refresh(stale ?? current);
  }

  /// Адрес WebSocket того же backend: http → ws, https → wss.
  Uri webSocketUrl(String path) => baseUrl.replace(
        scheme: baseUrl.scheme == 'https' ? 'wss' : 'ws',
        path: '${baseUrl.path}/v1$path',
      );

  /// PUT файла по presigned URL S3 (без авторизации API). Тайм-аут — от размера: не медленнее ~50 КБ/с.
  Future<void> putFile(
    Uri url,
    File file, {
    required String contentType,
    required int length,
    void Function(double progress)? onProgress,
  }) async {
    final request = http.StreamedRequest('PUT', url)
      ..headers['Content-Type'] = contentType
      ..contentLength = length;
    var sent = 0;
    file.openRead().listen(
      (chunk) {
        request.sink.add(chunk);
        sent += chunk.length;
        if (length > 0) onProgress?.call(sent / length);
      },
      onDone: request.sink.close,
      onError: request.sink.addError,
      cancelOnError: true,
    );
    final limit = timeout + Duration(seconds: length ~/ 50000);
    final http.StreamedResponse response;
    try {
      response = await _http.send(request).timeout(limit);
      await response.stream.drain<void>().timeout(timeout);
    } on TimeoutException {
      throw const OfflineException(kind: OfflineKind.timeout);
    } on SocketException catch (error) {
      throw OfflineException(kind: OfflineKind.socket, socketCode: error.osError?.errorCode);
    } on IOException {
      throw const OfflineException(kind: OfflineKind.io);
    } on http.ClientException {
      throw const OfflineException(kind: OfflineKind.client);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException('UPLOAD_FAILED', errorText('UPLOAD_FAILED'));
    }
  }

  /// Один запрос refresh на все параллельные 401 (ADR 0022 п. 6): если access уже обновил другой запрос — берём его.
  Future<String> _refresh(String? stale) {
    final current = _access;
    if (current != null && current != stale) return Future.value(current);
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  /// Не повторяется автоматически: повтор уже ротированного токена backend считает кражей и завершает все сессии.
  /// Ошибка сети или 5xx сессию не завершает — пользователь повторит, когда связь вернётся.
  Future<String> _doRefresh() async {
    final refresh = await tokens.read();
    if (refresh == null) {
      await endSession(notify: true);
      throw const ApiException('UNAUTHORIZED', sessionEndedText);
    }
    final response = await _raw('POST', '/auth/refresh', body: {'refresh_token': refresh});
    if (response.statusCode == 200) {
      final pair = _decode(response)! as Map<String, Object?>;
      await startSession(pair);
      return _access!;
    }
    if (response.statusCode >= 400 && response.statusCode < 500) {
      await endSession(notify: true);
      throw const ApiException('UNAUTHORIZED', sessionEndedText);
    }
    throw _error(response);
  }

  Future<http.Response> _raw(
    String method,
    String path, {
    Object? body,
    Map<String, Object?>? query,
    String? access,
  }) async {
    final params = {
      for (final e in (query ?? const <String, Object?>{}).entries)
        if (e.value != null) e.key: '${e.value}',
    };
    final uri = baseUrl.replace(path: '${baseUrl.path}/v1$path', queryParameters: params.isEmpty ? null : params);
    final request = http.Request(method, uri)
      ..headers['Accept'] = 'application/json'
      ..followRedirects = false;
    if (access != null) request.headers['Authorization'] = 'Bearer $access';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    var phase = OfflinePhase.headers;
    try {
      final response = await _http.send(request).timeout(timeout);
      phase = OfflinePhase.body;
      return await http.Response.fromStream(response).timeout(timeout);
    } on TimeoutException {
      throw const OfflineException(kind: OfflineKind.timeout);
    } on SocketException catch (error) {
      throw OfflineException(kind: OfflineKind.socket, socketCode: error.osError?.errorCode);
    } on IOException {
      throw const OfflineException(kind: OfflineKind.io);
    } on http.ClientException catch (error) {
      throw OfflineException(kind: OfflineKind.client, phase: phase, clientReason: _clientReason(error));
    }
  }

  // package:http may wrap HttpException at either stage; match only fixed SDK
  // messages. No raw message, request address or exception survives this boundary.
  static OfflineClientReason _clientReason(http.ClientException error) => switch (error.message) {
        'Connection closed before full header was received' ||
        'Connection closed before response was received' ||
        'Connection closed before data was received' =>
          OfflineClientReason.closedBeforeHeaders,
        'Connection closed before full body was received' ||
        'Connection closed while receiving data' =>
          OfflineClientReason.closedDuringBody,
        'HTTP request failed. Client is already closed.' => OfflineClientReason.clientClosed,
        _ => OfflineClientReason.other,
      };

  Object? _decode(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) throw _error(response);
    if (response.bodyBytes.isEmpty) return null;
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  static ApiException _error(http.Response response) {
    var code = response.statusCode >= 500 ? 'SERVER_ERROR' : 'HTTP_${response.statusCode}';
    Map<String, Object?>? details;
    try {
      final error =
          (jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>)['error']! as Map<String, Object?>;
      code = error['code']! as String;
      details = error['details'] as Map<String, Object?>?;
    } on Object {
      // Ответ не по контракту (прокси, HTML) — общий текст по статусу.
    }
    final retryAfter = int.tryParse(response.headers['retry-after'] ?? '');
    return ApiException(
      code,
      errorText(code, details: details, retryAfterSeconds: retryAfter),
      retryAfter: retryAfter == null ? null : Duration(seconds: retryAfter),
    );
  }
}
