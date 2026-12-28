import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/pharmacy_labels.dart';

/// Reads a Farmácia label (PharmacyLabels) and pops its package ids.
class QrDoseScannerScreen extends StatefulWidget {
  const QrDoseScannerScreen({super.key});

  @override
  State<QrDoseScannerScreen> createState() => _QrDoseScannerScreenState();
}

class _QrDoseScannerScreenState extends State<QrDoseScannerScreen> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
  );
  bool _found = false;
  bool _foreign = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    // The camera keeps reporting the code while the screen closes.
    if (_found || !mounted) return;
    for (final code in capture.barcodes) {
      final ids = PharmacyLabels.parse(code.rawValue);
      if (ids != null) {
        _found = true;
        Navigator.pop(context, ids);
        return;
      }
    }
    if (capture.barcodes.isNotEmpty && !_foreign) {
      setState(() => _foreign = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Ler etiqueta'),
        actions: [
          IconButton(
            tooltip: 'Lanterna',
            icon: const Icon(Icons.flashlight_on_outlined),
            onPressed: _controller.toggleTorch,
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Não deu para abrir a câmera. Confira a permissão nos '
                  'ajustes do aparelho.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _foreign
                      ? 'Este QR não é uma etiqueta da Farmácia'
                      : 'Aponte para o QR do remédio',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
