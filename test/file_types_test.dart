import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/utils/file_types.dart';

void main() {
  final when = DateTime(2026, 12, 2, 9, 5, 7);

  test('temp names from the iOS picker become readable', () {
    expect(galleryPhotoName('image_picker_8F3A-11.jpg', when, 2),
        'Foto 2026-12-02 09.05.07 (2).jpg');
  });

  test('real names are kept', () {
    expect(galleryPhotoName('IMG_1234.HEIC', when, 1), 'IMG_1234.HEIC');
    expect(mimeTypeForName('IMG_1234.HEIC'), 'image/heic');
  });
}
