import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/pharmacy.dart';

/// One printed QR code: a package, or several medicines' taken together.
class PharmacyLabel {
  final String title;

  /// Printed small under the title.
  final String detail;
  final List<String> packageIds;

  const PharmacyLabel(this.title, this.detail, this.packageIds);

  /// "Dipirona" / "500 mg · Caixa 2 · Cozinha · val. 05/2027".
  factory PharmacyLabel.of(
      PharmacyData data, Medication med, MedPackage package) {
    final expires = package.expiresOn;
    return PharmacyLabel(
      med.name,
      [
        if ((med.strength ?? '').isNotEmpty) med.strength,
        data.packageLabel(package),
        if (expires != null)
          'val. ${expires.month.toString().padLeft(2, '0')}/${expires.year}',
      ].join(' · '),
      [package.id],
    );
  }
}

/// The QR codes of the Farmácia. A code holds only package ids, no names:
/// `recettas://dose/ID` or `recettas://dose/ID,ID,...`. The phone's own
/// camera opens it too (DeepLinkService).
class PharmacyLabels {
  PharmacyLabels._();

  /// More ids than this make the code too dense to scan easily.
  static const maxTogether = 10;

  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$');

  static String link(Iterable<String> packageIds) =>
      'recettas://dose/${packageIds.join(',')}';

  /// The package ids in a scanned code, or null when it isn't ours.
  static List<String>? parse(String? text) {
    final uri = Uri.tryParse((text ?? '').trim());
    if (uri == null || uri.scheme != 'recettas' || uri.host != 'dose') {
      return null;
    }
    if (uri.pathSegments.isEmpty) return null;
    final ids = uri.pathSegments.first.split(',').toSet().toList();
    return ids.every(_uuid.hasMatch) ? ids : null;
  }

  /// A4 sheet(s) of labels to cut out, three per row.
  static Future<Uint8List> pdf(List<PharmacyLabel> labels) async {
    // The PDF built-in fonts miss characters a name may have.
    Future<pw.Font> font(String name) async =>
        pw.Font.ttf(await rootBundle.load('assets/fonts/$name.ttf'));
    final doc = pw.Document(
      theme: pw.ThemeData.withFont(
        base: await font('NotoSerif-Regular'),
        bold: await font('NotoSerif-Bold'),
      ),
    );
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (_) => [
        pw.Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final l in labels) _label(l)],
        ),
      ],
    ));
    return doc.save();
  }

  static pw.Widget _label(PharmacyLabel label) {
    return pw.Container(
      width: 172,
      height: 212,
      padding: const pw.EdgeInsets.all(10),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey500, width: 0.5),
        borderRadius: pw.BorderRadius.circular(6),
      ),
      child: pw.Column(
        children: [
          pw.BarcodeWidget(
            barcode: pw.Barcode.qrCode(),
            data: link(label.packageIds),
            drawText: false,
            width: 134,
            height: 134,
          ),
          pw.SizedBox(height: 8),
          pw.Text(
            label.title,
            maxLines: 1,
            overflow: pw.TextOverflow.clip,
            textAlign: pw.TextAlign.center,
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
          ),
          if (label.detail.isNotEmpty)
            pw.Text(
              label.detail,
              maxLines: 2,
              overflow: pw.TextOverflow.clip,
              textAlign: pw.TextAlign.center,
              style: const pw.TextStyle(fontSize: 8),
            ),
        ],
      ),
    );
  }
}
