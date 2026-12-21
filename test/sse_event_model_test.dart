import 'package:flutter_client_sse/flutter_client_sse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('stores data, id, and event from named arguments', () {
    final sseModel = SSEModel(data: 'data', id: 'id', event: 'event');
    expect(sseModel.id, 'id');
    expect(sseModel.event, 'event');
    expect(sseModel.data, 'data');
  });
  test('fromData reads the legacy three-line format', () {
    final sseModel = SSEModel.fromData('id: id\nevent: event\ndata: data');
    expect(sseModel.id, ' id');
    expect(sseModel.event, ' event');
    expect(sseModel.data, ' data');
  });
}
