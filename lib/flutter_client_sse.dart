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
  static http.Client _client = new http.Client();

  /// Retry the SSE connection after a delay.
  ///
  /// [method] is the request method (GET or POST).
  /// [url] is the URL of the SSE endpoint.
  /// [header] is a map of request headers.
  /// [body] is an optional request body for POST requests.
  /// [streamController] is required to persist the stream from the old connection
  static void _retryConnection(
      {required SSERequestType method,
      required String url,
      required Map<String, String> header,
      required StreamController<SSEModel> streamController,
      http.Client? client,
      Map<String, dynamic>? body}) {
    print('---RETRY CONNECTION---');
    Future.delayed(Duration(seconds: 5), () {
      if (streamController.isClosed) return;
      subscribeToSSE(
        method: method,
        url: url,
        header: header,
        client: client,
        body: body,
        oldStreamController: streamController,
      );
    });
  }

  /// Subscribe to Server-Sent Events.
  ///
  /// [method] is the request method (GET or POST).
  /// [url] is the URL of the SSE endpoint.
  /// [header] is a map of request headers.
  /// [body] is an optional request body for POST requests.
  /// [oldStreamController] stream controller, used to retry to persist the
  /// stream from the old connection.
  /// [client] is an optional http client used for testing purpose
  /// or custom client.
  ///
  /// Returns a [Stream] of [SSEModel] representing the SSE events. Terminal
  /// HTTP response failures are delivered as [SSEHttpException]s.
  static Stream<SSEModel> subscribeToSSE(
      {required SSERequestType method,
      required String url,
      required Map<String, String> header,
      StreamController<SSEModel>? oldStreamController,
      http.Client? client,
      Map<String, dynamic>? body}) {
    StreamController<SSEModel> streamController = StreamController();
    if (oldStreamController != null) {
      streamController = oldStreamController;
    }
    var lineRegex = RegExp(r'^([^:]*)(?::)?(?: )?(.*)?$');
    var currentSSEModel = SSEModel(data: '', id: '', event: '');
    http.Client? ownedClient;

    void finish([Object? error, StackTrace? stackTrace]) {
      ownedClient?.close();
      if (streamController.isClosed) return;
      if (error != null) streamController.addError(error, stackTrace);
      streamController.close();
    }

    void retry() {
      ownedClient?.close();
      _retryConnection(
        method: method,
        url: url,
        header: header,
        client: client,
        body: body,
        streamController: streamController,
      );
    }

    print("--SUBSCRIBING TO SSE---");
    while (true) {
      try {
        _client = client ?? (ownedClient = http.Client());
        var request = new http.Request(
          method == SSERequestType.GET ? "GET" : "POST",
          Uri.parse(url),
        );

        /// Adding headers to the request
        header.forEach((key, value) {
          request.headers[key] = value;
        });

        /// Adding body to the request if exists
        if (body != null) {
          request.body = jsonEncode(body);
        }

        Future<http.StreamedResponse> response = _client.send(request);

        response.asStream().listen((data) async {
          final statusCode = data.statusCode;
          final contentType = {
            for (final header in data.headers.entries)
              header.key.toLowerCase(): header.value,
          }['content-type'];
          final mediaType = contentType?.split(';').first.trim().toLowerCase();

          if (statusCode != 200 || mediaType != 'text/event-stream') {
            // Release rejected responses without consuming their contents.
            try {
              await data.stream.listen(null).cancel();
            } catch (error, stackTrace) {
              finish(error, stackTrace);
              return;
            }

            if (statusCode == 204) {
              finish();
            } else if (statusCode == 408 ||
                statusCode == 429 ||
                (statusCode >= 500 && statusCode < 600)) {
              retry();
            } else {
              finish(SSEHttpException(
                statusCode,
                request.url,
                statusCode == 200
                    ? 'Expected a text/event-stream response'
                    : 'The server rejected the SSE request',
              ));
            }
            return;
          }

          /// Applying transforms and listening to it
          data.stream.transform(Utf8Decoder()).transform(LineSplitter()).listen(
            (dataLine) {
              if (dataLine.isEmpty) {
                /// This means that the complete event set has been read.
                /// We then add the event to the stream
                streamController.add(currentSSEModel);
                currentSSEModel = SSEModel(data: '', id: '', event: '');
                return;
              }

              /// Get the match of each line through the regex
              Match match = lineRegex.firstMatch(dataLine)!;
              var field = match.group(1);
              if (field!.isEmpty) {
                return;
              }
              var value = '';
              if (field == 'data') {
                // If the field is data, we get the data through the substring
                value = dataLine.substring(
                  5,
                );
              } else {
                value = match.group(2) ?? '';
              }
              switch (field) {
                case 'event':
                  currentSSEModel.event = value;
                  break;
                case 'data':
                  currentSSEModel.data =
                      (currentSSEModel.data ?? '') + value + '\n';
                  break;
                case 'id':
                  currentSSEModel.id = value;
                  break;
                case 'retry':
                  break;
              }
            },
            onError: (e, s) {
              print('---ERROR---');
              print(e);
              retry();
            },
            onDone: () {
              print('---STREAM DONE---');
              finish();
            },
            cancelOnError: true,
          );
        }, onError: (e, s) {
          print('---ERROR---');
          print(e);
          retry();
        });
      } catch (e) {
        print('---ERROR---');
        print(e);
        retry();
      }
      return streamController.stream;
    }
  }

  /// Unsubscribe from the SSE.
  static void unsubscribeFromSSE() {
    _client.close();
  }
}
