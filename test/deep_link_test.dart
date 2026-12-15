import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/services/deep_link_service.dart';

void main() {
  const id = '3f2b8c1e-9a4d-4e2f-8b7a-1c2d3e4f5a6b';

  test('app scheme and web query links', () {
    expect(DeepLinkService.parse(Uri.parse('recettas://chat/$id')), ('chat', id));
    expect(DeepLinkService.parse(Uri.parse('recettas://bot/$id')), ('bot', id));
    expect(
        DeepLinkService.parse(Uri.parse('https://recettas-chat.web.app/?chat=$id#/')),
        ('chat', id));
    expect(DeepLinkService.parse(Uri.parse('https://recettas-chat.web.app/?bot=$id')),
        ('bot', id));
  });

  test('ignores unrelated or malformed links', () {
    expect(DeepLinkService.parse(Uri.parse('https://recettas-chat.web.app/')), isNull);
    expect(DeepLinkService.parse(Uri.parse('recettas://chat/abc')), isNull);
    expect(DeepLinkService.parse(Uri.parse('recettas://todo/$id')), isNull);
    expect(
        DeepLinkService.parse(Uri.parse('io.supabase.recettas://login-callback?code=x')),
        isNull);
  });
}
