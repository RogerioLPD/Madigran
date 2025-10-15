import 'package:flutter/material.dart';
import 'dart:ui';
import 'package:madigran1/models/project.dart';

class ProjectMetrics {
  final double areaM2;
  final double perimeterM;
  final int loopsCount;

  ProjectMetrics({required this.areaM2, required this.perimeterM, required this.loopsCount});
}

class ProjectMetricsProvider extends ChangeNotifier {
  CuttingProject? _project;

  ProjectMetricsProvider(this._project);

  ProjectMetrics? _metrics;
  ProjectMetrics? get metrics => _metrics;

  CuttingProject? get project => _project;

  /// Atualiza o projeto no provider e recalcula métricas
  void setProject(CuttingProject project) {
    _project = project;
    updateMetrics();
  }

  /// Recalcula métricas do projeto atual
  void updateMetrics() {
    if (_project == null) return;
    final result = _computeAreaWithHoles(_project!);
    _metrics = result;
    notifyListeners();
  }

  // =================== Função de cálculo (adaptada do ProjectScreen) ===================
  ProjectMetrics? _computeAreaWithHoles(CuttingProject project) {
    final loops = _buildAllLoops(project);
    if (loops.isEmpty) return null;

    double totalAreaM2 = 0.0;
    double totalPerimeterM = 0.0;

    double? segmentScale(Offset a, Offset b) {
      for (final m in project.measurements) {
        final valCm = double.tryParse(m.value);
        if (valCm == null) continue;
        if ((a - m.startPoint).distance < 1e-6 && (b - m.endPoint).distance < 1e-6 ||
            (a - m.endPoint).distance < 1e-6 && (b - m.startPoint).distance < 1e-6) {
          return valCm / 100.0 / (a - b).distance;
        }
      }
      return null;
    }

    for (final loop in loops) {
      if (loop.length < 3) continue;

      List<Offset> realLoop = [Offset.zero];
      for (int i = 0; i < loop.length; i++) {
        final nextI = (i + 1) % loop.length;
        final scale = segmentScale(loop[i], loop[nextI]);
        if (scale == null) continue;
        final dx = (loop[nextI].dx - loop[i].dx) * scale;
        final dy = (loop[nextI].dy - loop[i].dy) * scale;
        final prev = realLoop.last;
        realLoop.add(Offset(prev.dx + dx, prev.dy + dy));
      }

      if (realLoop.length < 3) continue;

      // Perímetro
      double peri = 0.0;
      for (int i = 0; i < realLoop.length - 1; i++) {
        peri += (realLoop[i + 1] - realLoop[i]).distance;
      }

      // Área (shoelace)
      double area = 0.0;
      for (int i = 0; i < realLoop.length - 1; i++) {
        area += realLoop[i].dx * realLoop[i + 1].dy - realLoop[i + 1].dx * realLoop[i].dy;
      }
      area = area.abs() * 0.5;

      totalPerimeterM += peri;
      totalAreaM2 += area;
    }

    return ProjectMetrics(
      areaM2: totalAreaM2,
      perimeterM: totalPerimeterM,
      loopsCount: loops.length,
    );
  }

  // =================== Construção de loops ===================
  List<List<Offset>> _buildAllLoops(CuttingProject project) {
    final lines = project.measurements;
    final List<List<Offset>> loops = [];

    if (lines.isEmpty) return loops;

    final List<Offset> verts = [];
    int findOrAdd(Offset p) {
      for (int i = 0; i < verts.length; i++) {
        if ((verts[i] - p).distance <= 1e-6) return i;
      }
      verts.add(p);
      return verts.length - 1;
    }

    final List<_MSeg> segs = [];
    for (final m in lines) {
      final aIdx = findOrAdd(m.startPoint);
      final bIdx = findOrAdd(m.endPoint);
      if (aIdx == bIdx) continue;
      segs.add(_MSeg(aIdx, bIdx));
    }

    if (segs.isEmpty) return loops;

    final Map<int, List<int>> adjacency = {};
    for (int i = 0; i < segs.length; i++) {
      adjacency.putIfAbsent(segs[i].a, () => []).add(i);
      adjacency.putIfAbsent(segs[i].b, () => []).add(i);
    }

    for (int startSegIdx = 0; startSegIdx < segs.length; startSegIdx++) {
      if (segs[startSegIdx].used) continue;

      segs[startSegIdx].used = true;
      int startV = segs[startSegIdx].a;
      int currentV = segs[startSegIdx].b;
      int prevV = startV;

      final List<int> loopVerts = [startV, currentV];
      int safety = 0;

      while (true) {
        safety++;
        if (safety > segs.length * 4) break;

        if (currentV == startV) {
          final loopOffsets = loopVerts.map((vi) => verts[vi]).toList();
          if (loopOffsets.length >= 2 && (loopOffsets.first - loopOffsets.last).distance <= 1e-6) {
            loopOffsets.removeLast();
          }
          if (loopOffsets.length >= 3) loops.add(loopOffsets);
          break;
        }

        final candidateSegs = (adjacency[currentV] ?? []).where((si) => !segs[si].used).toList();
        int? chosenSegIdx;
        for (final si in candidateSegs) {
          final other = segs[si].a == currentV ? segs[si].b : segs[si].a;
          if (other != prevV) {
            chosenSegIdx = si;
            break;
          }
        }
        if (chosenSegIdx == null && candidateSegs.isNotEmpty) chosenSegIdx = candidateSegs.first;

        if (chosenSegIdx == null) break;

        segs[chosenSegIdx].used = true;
        final nextV = segs[chosenSegIdx].a == currentV
            ? segs[chosenSegIdx].b
            : segs[chosenSegIdx].a;
        loopVerts.add(nextV);
        prevV = currentV;
        currentV = nextV;
      }
    }

    return loops;
  }
}

// Helper para segmento usado nos loops
class _MSeg {
  int a;
  int b;
  bool used = false;
  _MSeg(this.a, this.b);
}
