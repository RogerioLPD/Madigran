import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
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

  // Índice espacial para snap rápido
  final SpatialHash _hash = SpatialHash(40.0); // 2x GRID por padrão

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

  // Constrói TODOS os loops (contornos) a partir dos segmentos encostados
  List<List<Offset>> _buildAllLoops() {
    final List<Measurement> lines = currentProject.measurements;
    final List<List<Offset>> loops = [];
    final Set<String> visitedEdges = {};

    String edgeKey(Offset a, Offset b) =>
        "${a.dx.toStringAsFixed(1)},${a.dy.toStringAsFixed(1)}-${b.dx.toStringAsFixed(1)},${b.dy.toStringAsFixed(1)}";

    for (final line in lines) {
      final start = line.startPoint;
      final end = line.endPoint;

      // se já foi visitada, pula
      if (visitedEdges.contains(edgeKey(start, end)) || visitedEdges.contains(edgeKey(end, start)))
        continue;

      final loop = <Offset>[start];
      Offset current = start;
      Offset target = end;
      visitedEdges.add(edgeKey(current, target));

      while (true) {
        loop.add(target);
        current = target;

        // procura próxima linha conectada ao ponto atual
        final next = lines.firstWhere(
          (l) =>
              (!visitedEdges.contains(edgeKey(l.startPoint, l.endPoint)) &&
              (l.startPoint == current || l.endPoint == current)),
          orElse: () => Measurement(
            id: "",
            startPoint: current,
            endPoint: current,
            value: "",
            unit: "",
            createdAt: DateTime.now(),
          ),
        );

        if (next.id.isEmpty) break;

        if (next.startPoint == current) {
          target = next.endPoint;
        } else {
          target = next.startPoint;
        }

        visitedEdges.add(edgeKey(current, target));

        // fechou o loop
        if ((target - loop.first).distance < 2.0) {
          loops.add(List.of(loop));
          break;
        }
      }
    }

    return loops;
  }

  ({double areaM2, double perimeterM, int loopsCount, double scaleCmPerPx})?
  _computeAreaWithHoles() {
    final loops = _buildAllLoops();
    if (loops.isEmpty) return null;

    final globalCmPerPx = _estimateCmPerPxWeighted();
    if (globalCmPerPx == null && currentProject.measurements.isNotEmpty) {
      // se há medidas mas a média falhou (ex.: entradas inválidas), sinalize null
      return null;
    }

    final areas = loops.map((L) => _polygonAreaSignedPx2(L)).toList();
    final absAreas = areas.map((a) => a.abs()).toList();

    // Encontra o maior
    int idxOuter = 0;
    for (int i = 1; i < absAreas.length; i++) {
      if (absAreas[i] > absAreas[idxOuter]) idxOuter = i;
    }
    final outer = loops[idxOuter];

    double totalAreaM2 = 0.0;
    double totalPerimeterM = 0.0;

    double perimeter(List<Offset> L) {
      double s = 0.0;
      for (int i = 0; i < L.length; i++) {
        final j = (i + 1) % L.length;
        s += (L[j] - L[i]).distance;
      }
      return s;
    }

    // escala por loop (cm/px): tenta achar específica, senão usa global
    final loopCmPerPx = List<double?>.generate(loops.length, (i) {
      final cp = _cmPerPxForLoop(loops[i]);
      return cp ?? globalCmPerPx;
    });

    // se não conseguimos encontrar NENHUMA escala para o outer, não podemos calcular com confiança
    if (loopCmPerPx[idxOuter] == null) return null;

    final outerScale =
        loopCmPerPx[idxOuter]!; // cm/px a usar como fallback para outros loops sem escala própria

    for (int i = 0; i < loops.length; i++) {
      final L = loops[i];
      final areaPx2 = absAreas[i];
      final cmPerPxUsed = loopCmPerPx[i] ?? outerScale;
      final mPerPx = cmPerPxUsed / 100.0;
      final areaM2 = areaPx2 * (mPerPx * mPerPx);
      final periM = perimeter(L) * mPerPx;

      if (i == idxOuter) {
        totalAreaM2 += areaM2;
      } else {
        final inside = _pointInPolygon(L[0], outer);
        if (inside) {
          totalAreaM2 -= areaM2;
        } else {
          totalAreaM2 += areaM2;
        }
      }

      totalPerimeterM += periM;
    }

    return (
      areaM2: totalAreaM2,
      perimeterM: totalPerimeterM,
      loopsCount: loops.length,
      scaleCmPerPx: outerScale,
    );
  }

  // tenta encontrar cm/px usando medidas que "casem" com os vértices do loop
  double? _cmPerPxForLoop(List<Offset> loop) {
    if (currentProject.measurements.isEmpty) return null;
    const double directMatchEps = 8.0; // px de tolerância para considerar que o ponto "bate"
    const double nearestAllowEps =
        15.0; // tolerância para mapear ponto medido ao vértice mais próximo

    // 1) procura medidas cujos endpoints batam diretamente com vértices do loop
    for (final m in currentProject.measurements) {
      final valCm = _parseMeasurementValue(m.value);
      if (valCm == null) continue;
      final startMatches = loop.any((v) => _near(v, m.startPoint, directMatchEps));
      final endMatches = loop.any((v) => _near(v, m.endPoint, directMatchEps));
      if (startMatches && endMatches) {
        final px = (m.endPoint - m.startPoint).distance;
        if (px > 1e-6) return valCm / px; // cm/px
      }
    }

    // 2) tenta associar cada endpoint medido ao vértice MAIS PRÓXIMO (se estiver dentro de uma tolerância)
    for (final m in currentProject.measurements) {
      final valCm = _parseMeasurementValue(m.value);
      if (valCm == null) continue;
      Offset? vs;
      double bestS = double.infinity;
      Offset? ve;
      double bestE = double.infinity;

      for (final v in loop) {
        final ds = (v - m.startPoint).distance;
        if (ds < bestS) {
          bestS = ds;
          vs = v;
        }
        final de = (v - m.endPoint).distance;
        if (de < bestE) {
          bestE = de;
          ve = v;
        }
      }

      if (vs != null &&
          ve != null &&
          (vs - ve).distance > 1e-6 &&
          bestS <= nearestAllowEps &&
          bestE <= nearestAllowEps) {
        final px = (vs - ve).distance;
        if (px > 1e-6) return valCm / px;
      }
    }

    return null; // não encontrou escala específica para este loop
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
                  Text(
                    'Escala: ${r.scaleCmPerPx.toStringAsFixed(4)} cm/px  •  Loops: ${r.loopsCount}',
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
              'Distância: ${(_measurementEnd! - _measurementStart!).distance.toStringAsFixed(1)} pixels',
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
              icon: const Icon(Icons.clear_all),
              onPressed: _clearCanvas,
              tooltip: 'Limpar tudo',
            ),
          ],
        ),
        body: Column(
          children: [
            // Toolbar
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
                  scrollDirection: Axis.horizontal, // garante rolagem em telas MUITO pequenas
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      // Modo: Desenhar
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

                      // Modo: Linha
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

                      // Modo: Medir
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

                      // Ferramentas (cor/espessura) nos modos desenho/linha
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
                              Icons.change_history, // triângulo como ícone de 45°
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

                      // Toggle grade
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

            // Canvas
            Expanded(
              child: RepaintBoundary(
                // <<< MOVIDO para englobar toda a área
                key: _canvasKey,
                child: Container(
                  color: Colors.white,
                  child: Stack(
                    children: [
                      if (currentProject.backgroundImage != null)
                        Positioned.fill(
                          child: Image.file(currentProject.backgroundImage!, fit: BoxFit.cover),
                        ),
                      Positioned.fill(
                        child: GestureDetector(
                          onPanStart: _onPanStart,
                          onPanUpdate: _onPanUpdate,
                          onPanEnd: _onPanEnd,
                          child: DrawingCanvas(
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
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),

        // FABs
        floatingActionButton: ScaleTransition(
          scale: CurvedAnimation(parent: _fabController, curve: Curves.easeOut),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // FAB Área (m²)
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
