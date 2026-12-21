library flutter_client_sse;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_client_sse/constants/sse_request_type_enum.dart';
import 'package:http/http.dart' as http;

part 'sse_event_model.dart';

/// A server response that could not be used as an SSE stream.
class SSEHttpException implements Exception {
  SSEHttpException(this.statusCode, this.uri, this.message);

  final int statusCode;
  final Uri uri;
  final String message;

  @override
  String toString() => 'SSEHttpException: $message (HTTP $statusCode, $uri)';
}

/// A client for subscribing to Server-Sent Events (SSE).
class SSEClient {
  static _SSEConnection? _latestConnection;

  /// Subscribe to Server-Sent Events.
  ///
  /// [method] selects GET or POST. [url] and [header] describe the request,
  /// and [body] is an optional JSON body.
  ///
  /// Cancel the returned stream's subscription to stop this connection and
  /// any pending retry. A clean server EOF completes the stream. Terminal
  /// HTTP response failures are delivered as [SSEHttpException]s.
  ///
  /// If supplied, [client] remains owned by the caller and can be shared.
  /// [oldStreamController] supplies a controller for the returned stream.
  static Stream<SSEModel> subscribeToSSE({
    required SSERequestType method,
    required String url,
    required Map<String, String> header,
    StreamController<SSEModel>? oldStreamController,
    http.Client? client,
    Map<String, dynamic>? body,
  }) {
    final controller = oldStreamController ?? StreamController<SSEModel>();
    final connection = _SSEConnection(
      controller: controller,
      method: method,
      url: url,
      header: header,
      client: client,
      body: body,
    );
    final previousOnCancel = controller.onCancel;
    controller.onCancel = () async {
      await connection.stop();
      await previousOnCancel?.call();
    };

    _latestConnection = connection;
    connection.connect();
    return controller.stream;
  }

  /// Stop the most recently started subscription if it is still active.
  ///
  /// Prefer cancelling the specific stream subscription when more than one
  /// connection is active.
  static void unsubscribeFromSSE() {
    _latestConnection?.stop();
  }
}

class _SSEConnection {
  _SSEConnection({
    required this.controller,
    required this.method,
    required this.url,
    required this.header,
    required this.client,
    required this.body,
  });

  static final _lineRegex = RegExp(r'^([^:]*)(?::)?(?: )?(.*)?$');
  static const _retryDelay = Duration(seconds: 5);

  final StreamController<SSEModel> controller;
  final SSERequestType method;
  final String url;
  final Map<String, String> header;
  final http.Client? client;
  final Map<String, dynamic>? body;

  http.Client? _ownedClient;
  StreamSubscription<Object>? _responseSubscription;
  Timer? _retryTimer;
  Future<void>? _attemptCleanup;
  Future<void>? _stopping;
  bool _stopped = false;

  Future<void> connect() async {
    if (controller.isClosed) {
      await stop();
      return;
    }
    if (_stopped) return;

    _attemptCleanup = null;
    print('--SUBSCRIBING TO SSE---');
    try {
      final requestClient = client ?? (_ownedClient = http.Client());
      final request = http.Request(
        method == SSERequestType.GET ? 'GET' : 'POST',
        Uri.parse(url),
      );
      request.headers.addAll(header);
      if (body != null) request.body = jsonEncode(body);

      final response = await requestClient.send(request);
      if (_stopped || controller.isClosed) {
        await response.stream.listen(null).cancel();
        await stop();
        return;
      }

      await _handleResponse(request.url, response);
    } catch (error) {
      if (_stopped) return;
      print('---ERROR---');
      print(error);
      await _scheduleRetry();
    }
  }

  Future<void> _handleResponse(Uri uri, http.StreamedResponse response) async {
    final statusCode = response.statusCode;
    final contentType = {
      for (final header in response.headers.entries)
        header.key.toLowerCase(): header.value,
    }['content-type'];
    final mediaType = contentType?.split(';').first.trim().toLowerCase();

    if (statusCode == 200 && mediaType == 'text/event-stream') {
      _listenToEvents(response.stream);
      return;
    }

    // Release rejected responses without consuming their contents.
    _responseSubscription = response.stream.listen(null);
    try {
      await _disposeAttempt();
    } catch (error, stackTrace) {
      await stop(error, stackTrace);
      return;
    }

    if (statusCode == 204) {
      await stop();
    } else if (statusCode == 408 ||
        statusCode == 429 ||
        (statusCode >= 500 && statusCode < 600)) {
      await _scheduleRetry();
    } else {
      await stop(SSEHttpException(
        statusCode,
        uri,
        statusCode == 200
            ? 'Expected a text/event-stream response'
            : 'The server rejected the SSE request',
      ));
    }
  }

  void _listenToEvents(Stream<List<int>> body) {
    var event = SSEModel(data: '', id: '', event: '');

    _responseSubscription =
        body.transform(Utf8Decoder()).transform(LineSplitter()).listen(
      (line) {
        if (_stopped || controller.isClosed) return;
        if (line.isEmpty) {
          controller.add(event);
          event = SSEModel(data: '', id: '', event: '');
          return;
        }

        final match = _lineRegex.firstMatch(line)!;
        switch (match.group(1)) {
          case 'event':
            event.event = match.group(2) ?? '';
            break;
          case 'data':
            final value = line.length == 4 ? '' : line.substring(5);
            event.data = (event.data ?? '') + value + '\n';
            break;
          case 'id':
            event.id = match.group(2) ?? '';
            break;
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        print('---ERROR---');
        print(error);
        _scheduleRetry();
      },
      onDone: () {
        print('---STREAM DONE---');
        stop();
      },
      cancelOnError: true,
    );
  }

  Future<void> _scheduleRetry() async {
    if (_stopped || _retryTimer != null) return;
    try {
      await _disposeAttempt();
    } catch (error, stackTrace) {
      await stop(error, stackTrace);
      return;
    }

    if (_stopped || _retryTimer != null) return;
    if (controller.isClosed) {
      await stop();
      return;
    }

    print('---RETRY CONNECTION---');
    _retryTimer = Timer(_retryDelay, () {
      _retryTimer = null;
      connect();
    });
  }

  Future<void> stop([Object? error, StackTrace? stackTrace]) {
    if (_stopped) return _stopping ?? Future<void>.value();

    _stopped = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    if (identical(SSEClient._latestConnection, this)) {
      SSEClient._latestConnection = null;
    }

    return _stopping = _finish(error, stackTrace);
  }

  Future<void> _finish(Object? error, StackTrace? stackTrace) async {
    try {
      await _disposeAttempt();
    } catch (cleanupError, cleanupStackTrace) {
      if (error == null) {
        error = cleanupError;
        stackTrace = cleanupStackTrace;
      }
    }

    if (controller.isClosed) return;
    if (error != null) controller.addError(error, stackTrace);
    // Waiting for close here would wait on the controller's onCancel callback.
    controller.close();
  }

  Future<void> _disposeAttempt() => _attemptCleanup ??= _closeAttempt();

  Future<void> _closeAttempt() async {
    final response = _responseSubscription;
    final ownedClient = _ownedClient;
    _responseSubscription = null;
    _ownedClient = null;
    Future<void>? cancellation;
    try {
      cancellation = response?.cancel();
    } finally {
      ownedClient?.close();
    }
    await cancellation;
  }
}
