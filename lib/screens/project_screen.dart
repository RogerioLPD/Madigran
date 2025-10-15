// project_screen.dart
// Modified ProjectScreen with:
// 1) Draggable text boxes (add with long press, edit with double tap)
// 2) Select & delete line segment (tap a line to select; delete button in AppBar)
// 3) Print button (uses PDFService.generateProjectPDF + printing)
// 4) Measurement labels rendered ABOVE each measurement line (overlay painter)
//
// NOTE: integrates with your existing models/services (CuttingProject, DrawingPath, DrawingPoint, Measurement, PDFService, StorageService, DrawingCanvas).
// You mentioned you will adjust models/pdfservice as needed — this file stores textBoxes locally (not persisted).

import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:printing/printing.dart';
import 'package:madigran1/models/drawing_point.dart';
import 'package:madigran1/models/measurement.dart';
import 'package:madigran1/models/project.dart';
import 'package:madigran1/services/pdf_service.dart';
import 'package:madigran1/services/storage_service.dart';
import 'package:madigran1/widgets/drawing_canvas.dart';

// ======= Geometria/base =======

class _SegRef {
  final int pathIdx;
  final int segIdx;
  Offset a;
  Offset b;
  _SegRef(this.pathIdx, this.segIdx, this.a, this.b);
  bool get isDegenerate => (a - b).distance < 0.5;
}

class _Segment {
  Offset a;
  Offset b;
  _Segment(this.a, this.b);
  bool get isDegenerate => (a - b).distance < 0.5;
}

({Offset p, double t, double u})? _segmentIntersection(_Segment s1, _Segment s2) {
  final p = s1.a;
  final r = s1.b - s1.a;
  final q = s2.a;
  final s = s2.b - s2.a;
  final rxs = r.dx * s.dy - r.dy * s.dx;
  final qP = q - p;
  final qpxr = qP.dx * r.dy - qP.dy * r.dx;

  if (rxs.abs() < 1e-9 && qpxr.abs() < 1e-9) return null; // colinear
  if (rxs.abs() < 1e-9) return null; // paralelos

  final t = (qP.dx * s.dy - qP.dy * s.dx) / rxs;
  final u = (qP.dx * r.dy - qP.dy * r.dx) / rxs;

  if (t >= 0 && t <= 1 && u >= 0 && u <= 1) {
    final inter = p + Offset(r.dx * t, r.dy * t);
    return (p: inter, t: t, u: u);
  }
  return null;
}

// ======= Índice espacial simples para snap performático =======
class SpatialHash {
  final double cell;
  final Map<math.Point<int>, List<Offset>> _buckets = {};
  SpatialHash(this.cell);

  math.Point<int> _key(Offset p) => math.Point((p.dx / cell).floor(), (p.dy / cell).floor());

  void clear() => _buckets.clear();

  void add(Offset p) {
    final k = _key(p);
    (_buckets[k] ??= []).add(p);
  }

  Iterable<Offset> neighbors(Offset p) sync* {
    final pk = _key(p);
    for (int dx = -1; dx <= 1; dx++) {
      for (int dy = -1; dy <= 1; dy++) {
        final list = _buckets[math.Point(pk.x + dx, pk.y + dy)];
        if (list != null) yield* list;
      }
    }
  }
}

// Helper: segmento de medida (declarado em nível de arquivo para evitar erro Dart)
class _MSeg {
  int a;
  int b;
  bool used = false;
  _MSeg(this.a, this.b);
}

// Simple local model for draggable text boxes (kept in-screen; persist later if you want)
class _DraggableText {
  final String id;
  String text;
  Offset position;
  double rotation;
  double scale;

  _DraggableText({
    required this.id,
    required this.text,
    required this.position,
    this.rotation = 0,
    this.scale = 1,
  });
}

// ============ Tela principal ============

class ProjectScreen extends StatefulWidget {
  final CuttingProject project;

  const ProjectScreen({super.key, required this.project});

  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> with TickerProviderStateMixin {
  late CuttingProject currentProject;
  final List<DrawingPoint> _currentPath = [];
  late Paint _currentPaint;

  bool _isDrawingMode = true;
  bool _isLineMode = false;
  bool _isMeasurementMode = false;

  // Snaps de ângulo
  bool _snapOrtho = false; // 0/90°
  bool _snap45 = false; // múltiplos de 45°

  Offset? _lineStart;
  Offset? _lineEnd;
  Offset? _measurementStart;
  Offset? _measurementEnd;

  bool _showGrid = false;
  final GlobalKey _canvasKey = GlobalKey();
  late AnimationController _toolbarController;
  late Animation<double> _toolbarAnimation;
  late AnimationController _fabController;

  // Parâmetros
  static const double _GRID = 20.0; // px
  static const double _EPS = 8.0; // tolerância p/ encostar
  static const double _MIN_SEG = 1.0; // remove fragmentos minúsculos

  // Tolerância específica para conectar endpoints de medidas
  static const double _MEAS_EPS = 8.0;
  static const double _MEAS_NEAREST_ALLOW = 15.0;

  // Índice espacial para snap rápido
  final SpatialHash _hash = SpatialHash(40.0); // 2x GRID por padrão

  // New state for selection & texts
  int? _selectedPathIdx;
  int? _selectedSegIdx;
  final List<_DraggableText> _texts = [];
  int? _selectedIndex;

  final Map<int, double> _baseScales = {};
  final Map<int, double> _baseRotations = {};
  final Map<int, Offset> _baseFocalPoints = {};

  @override
  void initState() {
    super.initState();
    currentProject = widget.project;
    _showGrid = currentProject.hasGrid;
    _currentPaint = Paint()
      ..color = Colors.black
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    _toolbarController = AnimationController(
      duration: const Duration(milliseconds: 200),
      vsync: this,
    );
    _toolbarAnimation = CurvedAnimation(parent: _toolbarController, curve: Curves.easeInOut);
    _fabController = AnimationController(duration: const Duration(milliseconds: 300), vsync: this);

    _toolbarController.forward();
    _fabController.forward();

    _rebuildSpatialHash();
  }

  @override
  void dispose() {
    _toolbarController.dispose();
    _fabController.dispose();
    super.dispose();
  }

  // ========== Utils gerais ==========

  void _rebuildSpatialHash() {
    _hash.clear();
    for (final path in currentProject.paths) {
      for (final dp in path.points) {
        final p = _showGrid ? _snapToGrid(dp.point) : dp.point;
        _hash.add(p);
      }
    }
    // também indexar endpoints das medidas para permitir snap entre medidas
    for (final m in currentProject.measurements) {
      _hash.add(m.startPoint);
      _hash.add(m.endPoint);
    }
  }

  Offset _snapToGrid(Offset p) {
    if (!_showGrid) return p;
    final sx = (p.dx / _GRID).roundToDouble() * _GRID;
    final sy = (p.dy / _GRID).roundToDouble() * _GRID;
    return Offset(sx, sy);
  }

  bool _near(Offset a, Offset b, [double eps = _EPS]) => (a - b).distance <= eps;

  // Parser de medida - retorna valor em CM
  double? _parseMeasurementValue(String s) {
    if (s.trim().isEmpty) return null;
    final raw = s.trim().replaceAll(',', '.').toLowerCase();
    final hasCm = raw.contains('cm');
    final hasM = raw.contains('m') && !hasCm;
    final numStr = raw.replaceAll(RegExp(r'[^\d\.\-]'), '');
    if (numStr.isEmpty) return null;
    final parsed = double.tryParse(numStr);
    if (parsed == null) return null;
    if (hasM) return parsed * 100.0; // metros -> centímetros
    return parsed; // assume cm por padrão
  }

  // Snap a endpoints existentes (usa SpatialHash)
  Offset _snapToExistingEndpoint(Offset p) {
    Offset best = p;
    double bestD = double.infinity;
    for (final q in _hash.neighbors(p)) {
      final d = (q - p).distance;
      if (d < bestD && d <= _EPS) {
        bestD = d;
        best = q;
      }
    }
    return best;
  }

  // Tentativa de snap a endpoints já registrados nas medidas (unifica pequenas diferenças)
  Offset _snapToExistingMeasurementEndpoint(Offset p) {
    for (final m in currentProject.measurements) {
      if ((m.startPoint - p).distance <= _MEAS_EPS) return m.startPoint;
      if ((m.endPoint - p).distance <= _MEAS_EPS) return m.endPoint;
    }
    return p;
  }

  List<_SegRef> _extractSegmentsWithRefs() {
    final segs = <_SegRef>[];
    for (int pi = 0; pi < currentProject.paths.length; pi++) {
      final pts = currentProject.paths[pi].points;
      if (pts.length >= 2) {
        for (int si = 0; si < pts.length - 1; si++) {
          segs.add(_SegRef(pi, si, pts[si].point, pts[si + 1].point));
        }
      }
    }
    return segs;
  }

  // Divide paths existentes nas interseções
  void _splitExistingAtIntersections(Map<int, List<({int segIdx, Offset p})>> byPath) {
    final newPaths = [...currentProject.paths];

    byPath.forEach((pathIdx, inserts) {
      final orig = newPaths[pathIdx];
      final pts = [...orig.points];

      inserts.sort((a, b) => b.segIdx.compareTo(a.segIdx)); // desc p/ não deslocar

      for (final ins in inserts) {
        final i = ins.segIdx;
        if (i >= 0 && i < pts.length - 1) {
          final paint = pts[i].paint;
          final snapped = _snapToExistingEndpoint(_snapToGrid(ins.p));
          pts.insert(i + 1, DrawingPoint(point: snapped, paint: Paint.from(paint)));
          _hash.add(snapped);
        }
      }

      // Remove fragmentos minúsculos
      final cleaned = <DrawingPoint>[];
      if (pts.isNotEmpty) cleaned.add(pts.first);
      for (int i = 1; i < pts.length; i++) {
        final prev = cleaned.last.point;
        final cur = pts[i].point;
        if ((cur - prev).distance >= _MIN_SEG) {
          cleaned.add(pts[i]);
        } else {
          cleaned[cleaned.length - 1] = DrawingPoint(point: cur, paint: cleaned.last.paint);
        }
      }

      newPaths[pathIdx] = orig.copyWith(points: cleaned);
    });

    currentProject = currentProject.copyWith(paths: newPaths, updatedAt: DateTime.now());
  }

  // Aparar NOVO e dividir EXISTENTES
  _Segment _trimNewAndSplitExisting(_Segment s) {
    var res = _Segment(s.a, s.b);

    final insertsByPath = <int, List<({int segIdx, Offset p})>>{};
    Offset? closestCut;
    double closestDistToEnd = double.infinity;
    bool cutEndA = false;

    for (final other in _extractSegmentsWithRefs()) {
      final inter = _segmentIntersection(_Segment(res.a, res.b), _Segment(other.a, other.b));
      if (inter == null) continue;

      if (inter.u > 1e-3 && inter.u < 1 - 1e-3) {
        insertsByPath.putIfAbsent(other.pathIdx, () => []);
        insertsByPath[other.pathIdx]!.add((segIdx: other.segIdx, p: inter.p));
      }

      if (inter.t > 1e-3 && inter.t < 1 - 1e-3) {
        final dA = (inter.p - res.a).distance;
        final dB = (inter.p - res.b).distance;
        final dMin = math.min(dA, dB);
        if (dMin < closestDistToEnd) {
          closestDistToEnd = dMin;
          closestCut = _snapToExistingEndpoint(_snapToGrid(inter.p));
          cutEndA = dA < dB;
        }
      }
    }

    if (closestCut != null) {
      res = cutEndA ? _Segment(closestCut, res.b) : _Segment(res.a, closestCut);
    }

    if (insertsByPath.isNotEmpty) {
      _splitExistingAtIntersections(insertsByPath);
    }

    return res;
  }

  // Normaliza todos os pontos (grade + encosto); reconstrói hash
  void _normalizeAllEndpoints() {
    final newPaths = <DrawingPath>[];

    for (final path in currentProject.paths) {
      final np = <DrawingPoint>[];
      for (final dp in path.points) {
        var p = _showGrid ? _snapToGrid(dp.point) : dp.point;
        p = _snapToExistingEndpoint(p);
        np.add(DrawingPoint(point: p, paint: Paint.from(dp.paint)));
      }
      newPaths.add(path.copyWith(points: np));
    }

    currentProject = currentProject.copyWith(paths: newPaths, updatedAt: DateTime.now());
    _rebuildSpatialHash();
  }

  void _addTwoPointPath(Offset a, Offset b) {
    final newPath = DrawingPath(
      points: [
        DrawingPoint(point: a, paint: Paint.from(_currentPaint)),
        DrawingPoint(point: b, paint: Paint.from(_currentPaint)),
      ],
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      createdAt: DateTime.now(),
    );

    currentProject = currentProject.copyWith(
      paths: [...currentProject.paths, newPath],
      updatedAt: DateTime.now(),
    );

    _hash.add(a);
    _hash.add(b);
  }

  // ======= Snap de ângulo =======
  Offset _applyAngleSnap(Offset start, Offset rawEnd) {
    final v = rawEnd - start;
    final L = v.distance;
    if (L < 1e-6) return rawEnd;

    double stepDeg = 0;
    if (_snapOrtho) stepDeg = 90;
    if (_snap45) stepDeg = 45;
    if (stepDeg == 0) return rawEnd;

    final ang = math.atan2(v.dy, v.dx);
    final steps = (ang * 180 / math.pi) / stepDeg;
    final snappedSteps = steps.roundToDouble();
    final snappedDeg = snappedSteps * stepDeg;
    final snappedRad = snappedDeg * math.pi / 180;

    final end = start + Offset(L * math.cos(snappedRad), L * math.sin(snappedRad));
    return end;
  }

  // ========== Handlers ==========

  void _onPanStart(DragStartDetails details) {
    final pos = details.localPosition;

    if (_isDrawingMode) {
      _currentPath.clear();
      _currentPath.add(
        DrawingPoint(point: _showGrid ? _snapToGrid(pos) : pos, paint: Paint.from(_currentPaint)),
      );
    } else if (_isLineMode) {
      var p = _showGrid ? _snapToGrid(pos) : pos;
      p = _snapToExistingEndpoint(p);
      _lineStart = p;
      _lineEnd = null;
    } else if (_isMeasurementMode) {
      _measurementStart = _showGrid ? _snapToGrid(pos) : pos;
      _measurementEnd = null;
    }
    setState(() {});
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final pos = details.localPosition;

    if (_isDrawingMode) {
      _currentPath.add(
        DrawingPoint(point: _showGrid ? _snapToGrid(pos) : pos, paint: Paint.from(_currentPaint)),
      );
    } else if (_isLineMode) {
      var p = _showGrid ? _snapToGrid(pos) : pos;
      if (_lineStart != null) {
        p = _applyAngleSnap(_lineStart!, p);
      }
      p = _snapToExistingEndpoint(p);
      _lineEnd = p; // preview
    } else if (_isMeasurementMode) {
      _measurementEnd = _showGrid ? _snapToGrid(pos) : pos;
    }
    setState(() {});
  }

  void _onPanEnd(DragEndDetails details) {
    if (_isDrawingMode && _currentPath.isNotEmpty) {
      final newPath = DrawingPath(
        points: List.from(_currentPath),
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        createdAt: DateTime.now(),
      );

      currentProject = currentProject.copyWith(
        paths: [...currentProject.paths, newPath],
        updatedAt: DateTime.now(),
      );
      _currentPath.clear();

      _rebuildSpatialHash();
      _normalizeAllEndpoints();
    } else if (_isLineMode && _lineStart != null && _lineEnd != null) {
      var a = _showGrid ? _snapToGrid(_lineStart!) : _lineStart!;
      var b = _showGrid ? _snapToGrid(_lineEnd!) : _lineEnd!;

      // Snap de ângulo no fim também
      b = _applyAngleSnap(a, b);

      a = _snapToExistingEndpoint(a);
      b = _snapToExistingEndpoint(b);

      var seg = _Segment(a, b);
      if (!seg.isDegenerate) {
        seg = _trimNewAndSplitExisting(seg);
      }

      if (!seg.isDegenerate) {
        _addTwoPointPath(seg.a, seg.b);
        _normalizeAllEndpoints();
      }

      _lineStart = null;
      _lineEnd = null;
    } else if (_isMeasurementMode && _measurementStart != null && _measurementEnd != null) {
      _showMeasurementDialog();
    }
    setState(() {});
  }

  // ======= CÁLCULO DE ÁREA/ PERÍMETRO ==========
  // média ponderada por pixel (usa _parseMeasurementValue)
  double? _estimateCmPerPxWeighted() {
    if (currentProject.measurements.isEmpty) return null;
    double sumCm = 0.0;
    double sumPx = 0.0;

    for (final m in currentProject.measurements) {
      final px = (m.endPoint - m.startPoint).distance;
      final val = _parseMeasurementValue(m.value);
      if (px > 0 && val != null && val > 0) {
        sumCm += val; // val está em cm
        sumPx += px;
      }
    }
    if (sumPx == 0) return null;
    return sumCm / sumPx;
  }

  // Shoelace (px²) e orientação (y cresce p/ baixo → sinal invertido do cartesiano)
  double _polygonAreaSignedPx2(List<Offset> pts) {
    double sum = 0.0;
    for (int i = 0; i < pts.length; i++) {
      final j = (i + 1) % pts.length;
      sum += pts[i].dx * pts[j].dy - pts[j].dx * pts[i].dy;
    }
    return 0.5 * sum; // pode ser negativo
  }

  // Ponto em polígono (ray casting)
  bool _pointInPolygon(Offset p, List<Offset> poly) {
    bool inside = false;
    for (int i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final pi = poly[i], pj = poly[j];
      final intersect =
          ((pi.dy > p.dy) != (pj.dy > p.dy)) &&
          (p.dx <
              (pj.dx - pi.dx) * (p.dy - pi.dy) / ((pj.dy - pi.dy) == 0 ? 1e-9 : (pj.dy - pi.dy)) +
                  pi.dx);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  // Constrói TODOS os loops (contornos) a partir dos segmentos de MEDIÇÃO
  List<List<Offset>> _buildAllLoops() {
    final lines = currentProject.measurements;
    final List<List<Offset>> loops = [];

    if (lines.isEmpty) return loops;

    // 1) canonicalizar vértices com tolerância
    final List<Offset> verts = [];
    int findOrAdd(Offset p) {
      for (int i = 0; i < verts.length; i++) {
        if ((verts[i] - p).distance <= _MEAS_EPS) return i;
      }
      verts.add(p);
      return verts.length - 1;
    }

    // segmentos "discretizados" por índice de vértice
    final List<_MSeg> segs = [];
    for (final m in lines) {
      final aIdx = findOrAdd(m.startPoint);
      final bIdx = findOrAdd(m.endPoint);
      if (aIdx == bIdx) continue;
      segs.add(_MSeg(aIdx, bIdx));
    }

    if (segs.isEmpty) return loops;

    // adjacency: vértice -> lista de índices de segmento
    final Map<int, List<int>> adjacency = {};
    for (int i = 0; i < segs.length; i++) {
      adjacency.putIfAbsent(segs[i].a, () => []).add(i);
      adjacency.putIfAbsent(segs[i].b, () => []).add(i);
    }

    // percorre segmentos buscando ciclos
    for (int startSegIdx = 0; startSegIdx < segs.length; startSegIdx++) {
      if (segs[startSegIdx].used) continue;

      // inicia caminhada a partir desse segmento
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
          // ciclo fechado
          final loopOffsets = loopVerts.map((vi) => verts[vi]).toList();
          if (loopOffsets.length >= 2 && (loopOffsets.first - loopOffsets.last).distance <= 1e-6) {
            loopOffsets.removeLast();
          }
          if (loopOffsets.length >= 3) loops.add(loopOffsets);
          break;
        }

        // encontrar próximo segmento em currentV que ainda não foi usado e que não volte para prevV (se possível)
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

        if (chosenSegIdx == null) {
          final backSeg = (adjacency[currentV] ?? []).firstWhereOrNull((si) {
            if (segs[si].used) return false;
            final other = segs[si].a == currentV ? segs[si].b : segs[si].a;
            return other == startV;
          });
          if (backSeg != null) {
            segs[backSeg].used = true;
            loopVerts.add(startV);
            currentV = startV;
            continue;
          }
          break;
        }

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

  // ======= CÁLCULO DE ÁREA/ PERÍMETRO REAL ======
  ({double areaM2, double perimeterM, int loopsCount})? _computeAreaWithHoles() {
    final loops = _buildAllLoops();
    if (loops.isEmpty) return null;

    // Função auxiliar: tenta obter escala (metros por desenho) para um segmento
    double? segmentScale(Offset a, Offset b) {
      for (final m in currentProject.measurements) {
        final valCm = _parseMeasurementValue(m.value);
        if (valCm == null) continue;
        if ((_near(a, m.startPoint, _MEAS_EPS) && _near(b, m.endPoint, _MEAS_EPS)) ||
            (_near(a, m.endPoint, _MEAS_EPS) && _near(b, m.startPoint, _MEAS_EPS))) {
          return valCm / 100.0 / (a - b).distance; // metros / desenho
        }
      }
      return null;
    }

    double totalAreaM2 = 0.0;
    double totalPerimeterM = 0.0;

    for (final loop in loops) {
      if (loop.length < 3) continue;

      // Construir coordenadas X e Y reais (em metros)
      List<Offset> realLoop = [Offset.zero];
      for (int i = 0; i < loop.length; i++) {
        final nextI = (i + 1) % loop.length;
        final scale = segmentScale(loop[i], loop[nextI]);
        if (scale == null) continue; // ignora se não houver medida correspondente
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

    return (areaM2: totalAreaM2, perimeterM: totalPerimeterM, loopsCount: loops.length);
  }

  void _showAreaSheet() {
    final r = _computeAreaWithHoles();

    if (r == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Área indisponível: defina ao menos 1 medição (cm) e garanta contornos fechados.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Área da Peça',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(Icons.square_foot, color: Colors.indigo),
                  const SizedBox(width: 8),
                  Text(
                    'Área: ${r.areaM2.toStringAsFixed(4)} m²',
                    style: const TextStyle(fontSize: 16),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.timeline, color: Colors.green),
                  const SizedBox(width: 8),
                  Text('Perímetro total: ${r.perimeterM.toStringAsFixed(3)} m'),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.straighten, color: Colors.grey),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (context) {
                      final scale = _estimateCmPerPxWeighted();
                      return Text(
                        scale != null
                            ? 'Escala: ${scale.toStringAsFixed(4)} cm/px  •  Loops: ${r.loopsCount}'
                            : 'Escala: indefinida  •  Loops: ${r.loopsCount}',
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Dica: use “Medir” para calibrar a escala (ex.: 120 cm). '
                'Certifique-se de que as linhas estejam encostadas e fechadas.',
                style: TextStyle(color: Colors.grey[700]),
              ),
              const SizedBox(height: 6),
            ],
          ),
        );
      },
    );
  }

  // ======= Diálogos existentes =======

  void _showMeasurementDialog() {
    final valueController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Adicionar Medida'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Distância em pixels: ${(_measurementEnd! - _measurementStart!).distance.toStringAsFixed(1)} px',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: valueController,
              decoration: const InputDecoration(
                labelText: 'Medida (ex: 120 ou 1.2m)',
                suffixText: 'cm',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.text,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              setState(() {
                _measurementStart = null;
                _measurementEnd = null;
              });
            },
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () {
              final raw = valueController.text.trim();
              final parsedCm = _parseMeasurementValue(raw);
              if (parsedCm == null || parsedCm <= 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Valor da medida inválido.'),
                    backgroundColor: Colors.orange,
                  ),
                );
                return;
              }

              // aplica grade/snap e depois snap para endpoints existentes (melhora correspondência com arestas)
              var a = _showGrid ? _snapToGrid(_measurementStart!) : _measurementStart!;
              var b = _showGrid ? _snapToGrid(_measurementEnd!) : _measurementEnd!;
              a = _snapToExistingEndpoint(a);
              b = _snapToExistingEndpoint(b);

              // --- snap para endpoints de medidas já registradas (unifica vértices)
              a = _snapToExistingMeasurementEndpoint(a);
              b = _snapToExistingMeasurementEndpoint(b);

              final measurement = Measurement(
                id: DateTime.now().millisecondsSinceEpoch.toString(),
                startPoint: a,
                endPoint: b,
                value: parsedCm.toString(), // armazenamos em cm (string normalizada)
                unit: "cm",
                createdAt: DateTime.now(),
              );

              currentProject = currentProject.copyWith(
                measurements: [...currentProject.measurements, measurement],
                updatedAt: DateTime.now(),
              );

              // reconstruir hash incluindo endpoints de medidas
              _rebuildSpatialHash();

              Navigator.of(context).pop();
              setState(() {
                _measurementStart = null;
                _measurementEnd = null;
              });
            },
            child: const Text('Salvar'),
          ),
        ],
      ),
    );
  }

  Future<void> _saveProject() async {
    final success = await StorageService.saveProject(currentProject);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success ? 'Projeto salvo com sucesso' : 'Erro ao salvar projeto'),
          backgroundColor: success ? Colors.green : Colors.red,
        ),
      );
    }
  }

  Future<void> _generateAndSharePDF() async {
    try {
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => const Center(
          child: Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Gerando PDF...'),
                ],
              ),
            ),
          ),
        ),
      );

      await _saveProject();

      final pdfFile = await PDFService.generateProjectPDF(currentProject, _canvasKey, context);

      if (mounted) Navigator.of(context).pop();

      if (pdfFile != null) {
        final action = await showDialog<String>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('PDF Gerado'),
            content: const Text('O que você gostaria de fazer com o PDF?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop('save'),
                child: const Text('Apenas Salvar'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop('share'),
                child: const Text('Compartilhar'),
              ),
            ],
          ),
        );

        if (action == 'share') {
          await PDFService.sharePDF(pdfFile);
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('PDF gerado com sucesso!'), backgroundColor: Colors.green),
          );
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Erro ao gerar PDF'), backgroundColor: Colors.red),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        Navigator.of(context).pop();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao gerar PDF: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  // Print using printing package (generates pdf via your PDFService and sends to printing)
  Future<void> _printProject() async {
    try {
      final pdfFile = await PDFService.generateProjectPDF(currentProject, _canvasKey, context);
      if (pdfFile == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Erro ao gerar PDF para imprimir')));
        return;
      }
      final bytes = await pdfFile.readAsBytes();
      await Printing.layoutPdf(onLayout: (format) async => bytes);
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Erro ao imprimir: $e')));
    }
  }

  void _clearCanvas() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Limpar Canvas'),
        content: const Text('Tem certeza que deseja remover todos os desenhos e medidas?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancelar')),
          TextButton(
            onPressed: () {
              setState(() {
                currentProject = currentProject.copyWith(
                  paths: [],
                  measurements: [],
                  updatedAt: DateTime.now(),
                );
                _texts.clear();
              });
              _rebuildSpatialHash();
              Navigator.of(context).pop();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Limpar'),
          ),
        ],
      ),
    );
  }

  // ======= Selection helpers =======
  double _distanceToSegment(Offset p, Offset a, Offset b) {
    final ap = p - a;
    final ab = b - a;
    final ab2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (ab2 == 0) return (p - a).distance;
    final t = (ap.dx * ab.dx + ap.dy * ab.dy) / ab2;
    if (t < 0.0) return (p - a).distance;
    if (t > 1.0) return (p - b).distance;
    final proj = Offset(a.dx + t * ab.dx, a.dy + t * ab.dy);
    return (p - proj).distance;
  }

  void _handleTapDown(TapDownDetails details) {
    final pos = details.localPosition;
    bool found = false;
    for (int pi = 0; pi < currentProject.paths.length; pi++) {
      final pts = currentProject.paths[pi].points;
      for (int si = 0; si < pts.length - 1; si++) {
        final a = pts[si].point;
        final b = pts[si + 1].point;
        final d = _distanceToSegment(pos, a, b);
        if (d <= _EPS) {
          setState(() {
            _selectedPathIdx = pi;
            _selectedSegIdx = si;
          });
          found = true;
          break;
        }
      }
      if (found) break;
    }
    if (!found) {
      setState(() {
        _selectedPathIdx = null;
        _selectedSegIdx = null;
      });
    }
  }

  void _deleteSelectedLine() {
    if (_selectedPathIdx == null) return;
    setState(() {
      final newPaths = List<DrawingPath>.from(currentProject.paths);
      // remove the whole path that contains the selected segment for simplicity
      newPaths.removeAt(_selectedPathIdx!);
      currentProject = currentProject.copyWith(paths: newPaths, updatedAt: DateTime.now());
      _selectedPathIdx = null;
      _selectedSegIdx = null;
      _rebuildSpatialHash();
    });
  }

  // ======= Text boxes (add by long press, drag to move, double tap to edit) =======
  Future<void> _addTextAt(Offset pos) async {
    final controller = TextEditingController();
    final res = await showDialog<String?>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Adicionar Texto'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Texto'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, null), child: const Text('Cancelar')),
          ElevatedButton(
            onPressed: () => Navigator.pop(c, controller.text.trim()),
            child: const Text('Adicionar'),
          ),
        ],
      ),
    );

    if (res != null && res.isNotEmpty) {
      setState(() {
        _texts.add(
          _DraggableText(
            id: DateTime.now().millisecondsSinceEpoch.toString(),
            text: res,
            position: pos,
          ),
        );
        _selectedIndex = _texts.length - 1;
      });
    }
  }

  // ======= UI =======
  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) {
          await _saveProject();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(currentProject.name),
          actions: [
            IconButton(icon: const Icon(Icons.save), onPressed: _saveProject, tooltip: 'Salvar'),
            IconButton(
              icon: const Icon(Icons.picture_as_pdf),
              onPressed: _generateAndSharePDF,
              tooltip: 'Gerar PDF',
            ),
            IconButton(
              icon: const Icon(Icons.print),
              onPressed: _printProject,
              tooltip: 'Imprimir',
            ),
            if (_selectedPathIdx != null)
              IconButton(
                icon: const Icon(Icons.delete, color: Colors.redAccent),
                onPressed: _deleteSelectedLine,
                tooltip: 'Deletar linha selecionada',
              ),
            IconButton(
              icon: const Icon(Icons.clear_all),
              onPressed: _clearCanvas,
              tooltip: 'Limpar tudo',
            ),
          ],
        ),
        body: Column(
          children: [
            // Toolbar (same as original)
            SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, -1),
                end: Offset.zero,
              ).animate(_toolbarAnimation),
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  border: Border(
                    bottom: BorderSide(color: Theme.of(context).dividerColor, width: 1),
                  ),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ChoiceChip(
                        label: const Text('Desenhar'),
                        selected: _isDrawingMode,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() {
                              _isDrawingMode = true;
                              _isLineMode = false;
                              _isMeasurementMode = false;
                              _lineStart = null;
                              _lineEnd = null;
                              _measurementStart = null;
                              _measurementEnd = null;
                            });
                          }
                        },
                        avatar: const Icon(Icons.draw, size: 18),
                      ),
                      ChoiceChip(
                        label: const Text('Linha'),
                        selected: _isLineMode,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() {
                              _isDrawingMode = false;
                              _isLineMode = true;
                              _isMeasurementMode = false;
                              _currentPath.clear();
                              _measurementStart = null;
                              _measurementEnd = null;
                            });
                          }
                        },
                        avatar: const Icon(Icons.show_chart, size: 18),
                      ),
                      ChoiceChip(
                        label: const Text('Medir'),
                        selected: _isMeasurementMode,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() {
                              _isDrawingMode = false;
                              _isLineMode = false;
                              _isMeasurementMode = true;
                              _currentPath.clear();
                              _lineStart = null;
                              _lineEnd = null;
                            });
                          }
                        },
                        avatar: const Icon(Icons.straighten, size: 18),
                      ),
                      const VerticalDivider(),
                      if (_isDrawingMode || _isLineMode) ...[
                        IconButton(
                          icon: Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: _currentPaint.color,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.grey),
                            ),
                          ),
                          onPressed: _showColorPicker,
                          tooltip: 'Cor',
                        ),
                        IconButton(
                          icon: const Icon(Icons.line_weight),
                          onPressed: _showStrokeWidthPicker,
                          tooltip: 'Espessura',
                        ),
                        Tooltip(
                          message: 'Travar ortogonal (0/90°)',
                          child: IconButton(
                            icon: Icon(
                              Icons.align_horizontal_center,
                              color: _snapOrtho ? Theme.of(context).colorScheme.primary : null,
                            ),
                            onPressed: () {
                              setState(() {
                                _snapOrtho = !_snapOrtho;
                                if (_snapOrtho) _snap45 = false;
                              });
                            },
                          ),
                        ),
                        Tooltip(
                          message: 'Travar a 45°',
                          child: IconButton(
                            icon: Icon(
                              Icons.change_history,
                              color: _snap45 ? Theme.of(context).colorScheme.primary : null,
                            ),
                            onPressed: () {
                              setState(() {
                                _snap45 = !_snap45;
                                if (_snap45) _snapOrtho = false;
                              });
                            },
                          ),
                        ),
                      ],
                      IconButton(
                        icon: Icon(
                          _showGrid ? Icons.grid_off : Icons.grid_on,
                          color: _showGrid ? Theme.of(context).primaryColor : null,
                        ),
                        onPressed: () {
                          setState(() {
                            _showGrid = !_showGrid;
                            currentProject = currentProject.copyWith(hasGrid: _showGrid);
                            _rebuildSpatialHash();
                          });
                        },
                        tooltip: _showGrid ? 'Ocultar grade' : 'Mostrar grade',
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Canvas area
            Expanded(
              child: RepaintBoundary(
                key: _canvasKey,
                child: Container(
                  color: Colors.white,
                  child: Stack(
                    children: [
                      if (currentProject.backgroundImage != null)
                        Positioned.fill(
                          child: Image.file(currentProject.backgroundImage!, fit: BoxFit.cover),
                        ),
                      // Main drawing canvas (existing widget)
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: _handleTapDown,
                          onLongPressStart: (details) {
                            // add text on long press
                            final pos = details.localPosition;
                            _addTextAt(pos);
                          },
                          onPanStart: _onPanStart,
                          onPanUpdate: _onPanUpdate,
                          onPanEnd: _onPanEnd,
                          child: Stack(
                            children: [
                              DrawingCanvas(
                                paths: [
                                  ...currentProject.paths,
                                  if (_currentPath.isNotEmpty)
                                    DrawingPath(
                                      points: _currentPath,
                                      id: 'temp',
                                      createdAt: DateTime.now(),
                                    ),
                                ],
                                measurements: currentProject.measurements,
                                currentPaint: _currentPaint,
                                showGrid: _showGrid,
                                backgroundImagePath: currentProject.backgroundImagePath,
                                isDrawingMode: _isDrawingMode,
                                isMeasurementMode: _isMeasurementMode,
                                measurementStart: _measurementStart,
                                measurementEnd: _measurementEnd,
                                lineStart: _lineStart,
                                lineEnd: _lineEnd,
                                gridSize: 20.0,
                              ),
                              // Overlay painter: measurement labels above lines + highlight selected segment
                              Positioned.fill(
                                child: CustomPaint(
                                  painter: _OverlayPainter(
                                    measurements: currentProject.measurements,
                                    paths: currentProject.paths,
                                    selectedPathIdx: _selectedPathIdx,
                                    selectedSegIdx: _selectedSegIdx,
                                  ),
                                ),
                              ),
                              // Draggable text boxes
                              for (int i = 0; i < _texts.length; i++) _buildTextWidget(i),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        floatingActionButton: ScaleTransition(
          scale: CurvedAnimation(parent: _fabController, curve: Curves.easeOut),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              /// Botão flutuante para abrir o modal
              FloatingActionButton.extended(
                onPressed: () => _addTextAt(Offset.zero),
                label: const Text('Adicionar Texto'),
                icon: const Icon(Icons.text_fields),
              ),

              const SizedBox(height: 12),
              FloatingActionButton.extended(
                heroTag: 'area',
                onPressed: _showAreaSheet,
                icon: const Icon(Icons.square_foot),
                label: const Text('Área (m²)'),
                backgroundColor: Colors.indigo,
              ),
              const SizedBox(height: 12),
              if (currentProject.paths.isNotEmpty || currentProject.measurements.isNotEmpty)
                FloatingActionButton(
                  heroTag: 'undo',
                  onPressed: () {
                    setState(() {
                      if (_isMeasurementMode && currentProject.measurements.isNotEmpty) {
                        currentProject = currentProject.copyWith(
                          measurements: currentProject.measurements.sublist(
                            0,
                            currentProject.measurements.length - 1,
                          ),
                          updatedAt: DateTime.now(),
                        );
                      } else if ((_isDrawingMode || _isLineMode) &&
                          currentProject.paths.isNotEmpty) {
                        currentProject = currentProject.copyWith(
                          paths: currentProject.paths.sublist(0, currentProject.paths.length - 1),
                          updatedAt: DateTime.now(),
                        );
                        _rebuildSpatialHash();
                      }
                    });
                  },
                  mini: true,
                  child: const Icon(Icons.undo),
                ),
              const SizedBox(height: 12),
              FloatingActionButton(
                heroTag: 'save',
                onPressed: _saveProject,
                child: const Icon(Icons.save),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextWidget(int index) {
    final t = _texts[index];
    final isSelected = _selectedIndex == index;

    return Positioned(
      left: t.position.dx,
      top: t.position.dy,
      child: GestureDetector(
        onTap: () => setState(() => _selectedIndex = index),

        // início do gesto
        onScaleStart: (details) {
          _baseScales[index] = t.scale;
          _baseFocalPoints[index] = details.focalPoint;
        },

        // durante o gesto
        onScaleUpdate: (details) {
          setState(() {
            if (details.pointerCount == 1) {
              // mover com um dedo
              t.position = Offset(
                t.position.dx + details.focalPointDelta.dx,
                t.position.dy + details.focalPointDelta.dy,
              );
            } else {
              // zoom (pinch) com dois dedos
              final baseScale = _baseScales[index] ?? t.scale;
              double newScale = (baseScale * details.scale).clamp(0.5, 6.0);
              t.scale = newScale;
            }
          });
        },

        onScaleEnd: (_) {
          _baseScales.remove(index);
          _baseFocalPoints.remove(index);
        },

        onDoubleTap: () async {
          final controller = TextEditingController(text: t.text);
          final res = await showDialog<String?>(
            context: context,
            builder: (c) => AlertDialog(
              title: const Text('Editar Texto'),
              content: TextField(
                controller: controller,
                decoration: const InputDecoration(labelText: 'Texto'),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, null), child: const Text('Cancelar')),
                ElevatedButton(
                  onPressed: () => Navigator.pop(c, controller.text.trim()),
                  child: const Text('Salvar'),
                ),
              ],
            ),
          );
          if (res != null && res.isNotEmpty) {
            setState(() => t.text = res);
          }
        },

        onLongPress: () {
          showModalBottomSheet(
            context: context,
            builder: (c) => SafeArea(
              child: Wrap(
                children: [
                  ListTile(
                    leading: const Icon(Icons.delete, color: Colors.red),
                    title: const Text('Remover texto'),
                    onTap: () {
                      setState(() {
                        _texts.removeAt(index);
                        if (_selectedIndex == index) _selectedIndex = null;
                      });
                      Navigator.pop(c);
                    },
                  ),
                ],
              ),
            ),
          );
        },

        child: Transform(
          alignment: Alignment.center,
          transform: Matrix4.identity()
            ..rotateZ(t.rotation)
            ..scale(t.scale),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.yellow.shade200,
                  borderRadius: BorderRadius.circular(4),
                  border: isSelected ? Border.all(color: Colors.blueAccent, width: 1.5) : null,
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.15), blurRadius: 2)],
                ),
                child: Text(t.text, style: const TextStyle(fontSize: 14, color: Colors.black)),
              ),

              // 🔵 Botão de rotação (a cada toque gira 90°)
              if (isSelected)
                Positioned(
                  right: -25,
                  bottom: -25,
                  child: GestureDetector(
                    onTap: () {
                      setState(() {
                        // rotaciona 90° (π/2 rad)
                        t.rotation += math.pi / 2;
                        // mantém o ângulo dentro de 0–360°
                        if (t.rotation >= 2 * math.pi) t.rotation = 0;
                      });
                    },
                    child: Container(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.blueAccent,
                        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 4)],
                      ),
                      padding: const EdgeInsets.all(6),
                      child: const Icon(Icons.rotate_90_degrees_ccw, color: Colors.white, size: 18),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ======= Utilitários de UI =======

  void _showColorPicker() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Escolher Cor'),
        content: SingleChildScrollView(
          child: ColorPicker(
            pickerColor: _currentPaint.color,
            onColorChanged: (color) {
              setState(() {
                _currentPaint.color = color;
              });
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('OK')),
        ],
      ),
    );
  }

  void _showStrokeWidthPicker() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Espessura da Linha'),
        content: StatefulBuilder(
          builder: (context, setStateDialog) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${_currentPaint.strokeWidth.toInt()}px'),
              Slider(
                value: _currentPaint.strokeWidth,
                min: 1,
                max: 10,
                divisions: 9,
                onChanged: (value) {
                  setStateDialog(() {
                    _currentPaint.strokeWidth = value;
                  });
                  setState(() {});
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('OK')),
        ],
      ),
    );
  }
}

// Overlay painter that draws measurement labels ABOVE the line and highlights selected segment
class _OverlayPainter extends CustomPainter {
  final List<Measurement> measurements;
  final List<DrawingPath> paths;
  final int? selectedPathIdx;
  final int? selectedSegIdx;

  _OverlayPainter({
    required this.measurements,
    required this.paths,
    this.selectedPathIdx,
    this.selectedSegIdx,
  });

  @override
  void paint(Canvas canvas, Size size) {
    //final textStyle = TextStyle(fontSize: 12, color: Colors.blue.shade700);
    //final labelPaint = Paint()..color = Colors.blue.shade700;
    final selPaint = Paint()
      ..color = Colors.redAccent
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;

    // draw measurement labels above measurement lines
    for (final m in measurements) {
      final start = m.startPoint;
      final end = m.endPoint;
      final mid = Offset((start.dx + end.dx) / 2, (start.dy + end.dy) / 2);

      final dx = end.dx - start.dx;
      final dy = end.dy - start.dy;
      final angle = math.atan2(dy, dx);

      // perpendicular offset (10 px)
      final offsetAbove = mid + Offset(-10 * math.sin(angle), -10 * math.cos(angle));

      final text = (m.value.isNotEmpty)
          ? '${m.value}${m.unit ?? ''}'
          : '${(end - start).distance.toStringAsFixed(1)} px';
      final tp = TextPainter(
        //text: TextSpan(text: text, style: textStyle),
        textDirection: TextDirection.ltr,
      );
      tp.layout();
      final pos = offsetAbove - Offset(tp.width / 2, tp.height / 2);
      tp.paint(canvas, pos);
    }

    // highlight selected segment (if any)
    if (selectedPathIdx != null && selectedSegIdx != null) {
      if (selectedPathIdx! >= 0 && selectedPathIdx! < paths.length) {
        final pts = paths[selectedPathIdx!].points;
        if (selectedSegIdx! >= 0 && selectedSegIdx! < pts.length - 1) {
          final a = pts[selectedSegIdx!].point;
          final b = pts[selectedSegIdx! + 1].point;
          canvas.drawLine(a, b, selPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) {
    return oldDelegate.measurements != measurements ||
        oldDelegate.selectedPathIdx != selectedPathIdx ||
        oldDelegate.selectedSegIdx != selectedSegIdx;
  }
}

// extensão utilitária para firstWhereOrNull (evita importar collection)
extension _FirstWhereOrNull<E> on Iterable<E> {
  E? firstWhereOrNull(bool Function(E) test) {
    for (final e in this) {
      if (test(e)) return e;
    }
    return null;
  }
}
