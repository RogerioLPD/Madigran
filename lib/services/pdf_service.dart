import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:madigran1/models/project.dart';
import 'package:madigran1/services/provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'package:provider/provider.dart';

class PDFService {
  static Future<File?> generateProjectPDF(
    CuttingProject project,
    GlobalKey canvasKey,
    BuildContext context,
  ) async {
    try {
      // Obtém o provider e calcula métricas
      final metricsProvider = Provider.of<ProjectMetricsProvider>(context, listen: false);
      metricsProvider.setProject(project);
      final metrics = metricsProvider.metrics;

      final boundary = canvasKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return null;

      // Captura do canvas
      final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return null;
      final imageBytes = byteData.buffer.asUint8List();
      final pdfImage = pw.MemoryImage(imageBytes);

      final pdf = pw.Document();
      final pageFormat = PdfPageFormat.a4;
      const double margin = 20.0;

      // --- Página 1: cabeçalho + desenho (igual ao original) ---
      final pw.Widget headerAndInfos = pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Header(
            level: 0,
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'MADIGRAN',
                  style: pw.TextStyle(
                    fontSize: 24,
                    fontWeight: pw.FontWeight.bold,
                    color: PdfColors.blue900,
                  ),
                ),
                pw.Text(
                  'Plano de Corte Profissional',
                  style: pw.TextStyle(fontSize: 12, color: PdfColors.grey700),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: PdfColors.grey400),
              borderRadius: pw.BorderRadius.circular(5),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'Projeto: ${project.name}',
                  style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
                ),
                pw.SizedBox(height: 5),
                pw.Text('Data de Criação: ${_formatDate(project.createdAt)}'),
                pw.Text('Última Modificação: ${_formatDate(project.updatedAt)}'),
                pw.Text('Tipo: ${project.type == ProjectType.photo ? 'Com Foto' : 'Em Branco'}'),
                if (project.hasGrid) pw.Text('Grade: Ativada'),
              ],
            ),
          ),
          pw.SizedBox(height: 12),
        ],
      );

      pdf.addPage(
        pw.MultiPage(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(margin),
          footer: (pw.Context pdfContext) => pw.Container(),
          build: (pw.Context context) {
            final maxImageHeight = pageFormat.height - margin * 2 - 200;
            return [
              headerAndInfos,
              pw.SizedBox(height: 10),
              pw.Center(
                child: pw.Image(
                  pdfImage,
                  width: pageFormat.width - margin * 2,
                  height: maxImageHeight,
                  fit: pw.BoxFit.contain,
                ),
              ),
            ];
          },
        ),
      );

      // --- Página 2: medições + métricas + rodapé ---
      final List<pw.Widget> measurementWidgets = [];

      if (project.measurements.isNotEmpty) {
        measurementWidgets.add(
          pw.Text('Medições:', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
        );
        measurementWidgets.add(pw.SizedBox(height: 10));
        measurementWidgets.add(
          pw.Table(
            border: pw.TableBorder.all(),
            children: [
              pw.TableRow(
                decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                children: [
                  pw.Padding(
                    padding: const pw.EdgeInsets.all(5),
                    child: pw.Text('Medição', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                  ),
                  pw.Padding(
                    padding: const pw.EdgeInsets.all(5),
                    child: pw.Text('Valor', style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
                  ),
                ],
              ),
              ...project.measurements.asMap().entries.map(
                (entry) => pw.TableRow(
                  children: [
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(5),
                      child: pw.Text('Medida ${entry.key + 1}'),
                    ),
                    pw.Padding(
                      padding: const pw.EdgeInsets.all(5),
                      child: pw.Text('${entry.value.value} ${entry.value.unit}'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        measurementWidgets.add(pw.SizedBox(height: 10));
      }

      // Adiciona métricas ao final da página 2
      if (metrics != null) {
        measurementWidgets.add(
          pw.Text(
            'Métricas do Projeto:',
            style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
          ),
        );
        measurementWidgets.add(pw.SizedBox(height: 5));
        measurementWidgets.add(
          pw.Text(
            'Área total (m²): ${metrics.areaM2.toStringAsFixed(2)}',
            style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
          ),
        );
        measurementWidgets.add(
          pw.Text(
            'Perímetro total (m): ${metrics.perimeterM.toStringAsFixed(2)}',
            style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
          ),
        );
        //measurementWidgets.add(pw.Text('Loops encontrados: ${metrics.loopsCount}'));
      }

      pdf.addPage(
        pw.MultiPage(
          pageFormat: pageFormat,
          margin: const pw.EdgeInsets.all(margin),
          footer: (pw.Context pdfContext) => pw.Padding(
            padding: const pw.EdgeInsets.only(top: 12),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'Gerado por Madigran em ${_formatDate(DateTime.now())}',
                  style: pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
                ),
                pw.Text(
                  'Página ${pdfContext.pageNumber} de ${pdfContext.pagesCount}',
                  style: pw.TextStyle(fontSize: 10, color: PdfColors.grey600),
                ),
              ],
            ),
          ),
          build: (pw.Context context) => measurementWidgets,
        ),
      );

      // Salvar arquivo
      final output = await getTemporaryDirectory();
      final file = File(
        '${output.path}/${project.name}_${DateTime.now().millisecondsSinceEpoch}.pdf',
      );
      await file.writeAsBytes(await pdf.save());

      return file;
    } catch (e) {
      print('Erro ao gerar PDF: $e');
      return null;
    }
  }

  static String _formatDate(DateTime date) {
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  static Future<void> sharePDF(File pdfFile) async {
    try {
      await Share.shareXFiles(
        [XFile(pdfFile.path)],
        subject: 'Plano de Corte - Madigran',
        text: 'Compartilhando plano de corte gerado pelo Madigran',
      );
    } catch (e) {
      print('Erro ao compartilhar PDF: $e');
    }
  }
}
