import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/models/bot_chat.dart';

void main() {
  BotMessage snapshot(String status, {String? progress, String role = 'user'}) {
    return BotMessage.fromJson({
      'id': 'test',
      'chat_id': 'chat',
      'role': role,
      'status': status,
      'error_message': progress,
    });
  }

  test('only the pending user turn shows live text', () {
    const partial = 'preview:Bom dia';
    expect(snapshot('processing', progress: partial).replyPreview, 'Bom dia');
    for (final state in ['requested', 'done', 'error']) {
      expect(snapshot(state, progress: partial).replyPreview, isNull);
    }
    expect(snapshot('processing', progress: 'Cancelado').replyPreview, isNull);
    expect(
      snapshot('processing', role: 'assistant', progress: partial).replyPreview,
      isNull,
    );
  });
}
