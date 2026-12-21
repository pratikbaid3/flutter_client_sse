import 'dart:async';
import 'dart:convert';

import 'package:flutter_client_sse/constants/sse_request_type_enum.dart';
import 'package:flutter_client_sse/flutter_client_sse.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';

class MockHttp extends Mock implements http.Client {}

final _url = Uri.parse('https://example.test/events');

void main() {
  group('SSE Client', () {
    setUpAll(() => registerFallbackValue(http.Request('GET', _url)));

    test('GET sends headers and delivers events in order before EOF', () async {
      final client = MockHttp();
      final chunks = [
        'id: 1\nevent: message\ndata: Hello\n\n',
        'id: 2\nevent: update\ndata: World\n\n',
      ];
      when(() => client.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.fromIterable(chunks.map(utf8.encode)),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );

      final events = await SSEClient.subscribeToSSE(
        client: client,
        method: SSERequestType.GET,
        url: _url.toString(),
        header: {'Accept': 'text/event-stream', 'X-Request-ID': 'example'},
      ).toList();

      final request = verify(() => client.send(captureAny())).captured.single
          as http.Request;
      expect(request.method, 'GET');
      expect(request.url, _url);
      expect(request.headers['accept'], 'text/event-stream');
      expect(request.headers['x-request-id'], 'example');
      expect(events.map((event) => event.id), ['1', '2']);
      expect(events.map((event) => event.event), ['message', 'update']);
      expect(events.map((event) => event.data?.trim()), ['Hello', 'World']);
    });

    test('POST sends a JSON request body and reads the response', () async {
      final client = MockHttp();
      final body = {
        'name': 'Hello',
        'customerInfo': {'age': 25, 'height': 168},
      };
      when(() => client.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          Stream.value(utf8.encode('data: accepted\n\n')),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );

      final events = await SSEClient.subscribeToSSE(
        client: client,
        method: SSERequestType.POST,
        url: _url.toString(),
        header: {'Content-Type': 'application/json'},
        body: body,
      ).toList();

      final request = verify(() => client.send(captureAny())).captured.single
          as http.Request;
      expect(request.method, 'POST');
      expect(request.headers['content-type'], startsWith('application/json'));
      expect(jsonDecode(request.body), body);
      expect(events.single.data?.trim(), 'accepted');
    });

    test('delivers an event before the server closes the response', () async {
      final client = MockHttp();
      final response = StreamController<List<int>>();
      when(() => client.send(any())).thenAnswer(
        (_) async => http.StreamedResponse(
          response.stream,
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      final firstEvent = Completer<SSEModel>();
      final done = Completer<void>();
      final subscription = SSEClient.subscribeToSSE(
        client: client,
        method: SSERequestType.GET,
        url: _url.toString(),
        header: {},
      ).listen(
        firstEvent.complete,
        onError: firstEvent.completeError,
        onDone: done.complete,
      );
      addTearDown(subscription.cancel);

      response.add(utf8.encode('data: before EOF\n\n'));
      expect((await firstEvent.future).data?.trim(), 'before EOF');
      expect(done.isCompleted, isFalse);
      await response.close();
      await done.future;
    });
  });
}
