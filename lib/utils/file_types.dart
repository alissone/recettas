import 'package:flutter/material.dart';

String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

IconData iconForFileName(String name) => switch (_extensionOf(name)) {
      'pdf' => Icons.picture_as_pdf_outlined,
      'txt' || 'md' || 'log' => Icons.description_outlined,
      'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'heic' || 'heif' =>
        Icons.image_outlined,
      'zip' || 'rar' || '7z' || 'gz' => Icons.folder_zip_outlined,
      _ => Icons.insert_drive_file_outlined,
    };

/// Content type to store with an upload, or null when the extension
/// isn't one we know (the server then treats it as a generic binary).
String? mimeTypeForName(String name) => switch (_extensionOf(name)) {
      'pdf' => 'application/pdf',
      'txt' || 'log' => 'text/plain',
      'md' => 'text/markdown',
      'csv' => 'text/csv',
      'json' => 'application/json',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      'zip' => 'application/zip',
      _ => null,
    };

/// Name to store a gallery photo under. iOS hands over a temp name like
/// "image_picker_8F3A...jpg", which becomes "Foto 2026-12-22 14.05.09 (1).jpg";
/// real names are kept. [index] tells apart photos picked together.
String galleryPhotoName(String original, DateTime when, int index) {
  if (!original.startsWith('image_picker')) return original;
  String two(int n) => n.toString().padLeft(2, '0');
  final ext = _extensionOf(original);
  return 'Foto ${when.year}-${two(when.month)}-${two(when.day)} '
      '${two(when.hour)}.${two(when.minute)}.${two(when.second)} ($index)'
      '.${ext.isEmpty ? 'jpg' : ext}';
}
