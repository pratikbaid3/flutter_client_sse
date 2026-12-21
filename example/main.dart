import 'dart:io';

import 'package:flutter_client_sse/constants/sse_request_type_enum.dart';
import 'package:flutter_client_sse/flutter_client_sse.dart';

Future<void> main() async {
  final subscription = SSEClient.subscribeToSSE(
    method: SSERequestType.GET,
    url: 'http://localhost:3000/sse',
    header: {'Accept': 'text/event-stream'},
  ).listen(
    (event) => print(event.data),
    onError: (Object error) => stderr.writeln(error),
    onDone: () => print('The server closed the event stream.'),
  );

  print('Press Enter to stop listening.');
  try {
    await stdin.isEmpty;
  } finally {
    await subscription.cancel();
  }
}
