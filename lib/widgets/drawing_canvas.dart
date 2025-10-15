import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:madigran1/models/drawing_point.dart';
import 'package:madigran1/models/measurement.dart';

class DrawingCanvas extends StatelessWidget {
  final List<DrawingPath> paths;
  final List<Measurement> measurements;
  final Paint currentPaint;
  final bool showGrid;
  final String? backgroundImagePath;

  final bool isDrawingMode;
  final bool isMeasurementMode;
  final Offset? measurementStart;
  final Offset? measurementEnd;

  // Preview de linha
  final Offset? lineStart;
  final Offset? lineEnd;

  // Tamanho da grade (px)
  final double gridSize;

  const DrawingCanvas({
    super.key,
    required this.paths,
    required this.measurements,
    required this.currentPaint,
    this.showGrid = false,
    this.backgroundImagePath,
    this.isDrawingMode = true,
    this.isMeasurementMode = false,
    this.measurementStart,
    this.measurementEnd,
    this.lineStart,
    this.lineEnd,
    this.gridSize = 20.0,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: DrawingPainter(
        paths: paths,
        measurements: measurements,
        currentPaint: currentPaint,
        showGrid: showGrid,
        backgroundImagePath: backgroundImagePath,
        isDrawingMode: isDrawingMode,
        isMeasurementMode: isMeasurementMode,
        measurementStart: measurementStart,
        measurementEnd: measurementEnd,
        lineStart: lineStart,
        lineEnd: lineEnd,
        gridSize: gridSize,
      ),
      size: Size.infinite,
    );
  }
}

class DrawingPainter extends CustomPainter {
  final List<DrawingPath> paths;
  final List<Measurement> measurements;
  final Paint currentPaint;
  final bool showGrid;
  final String? backgroundImagePath;

  final bool isDrawingMode;
  final bool isMeasurementMode;
  final Offset? measurementStart;
  final Offset? measurementEnd;

  final Offset? lineStart;
  final Offset? lineEnd;

  final double gridSize;

  DrawingPainter({
    required this.paths,
    required this.measurements,
    required this.currentPaint,
    this.showGrid = false,
    this.backgroundImagePath,
    this.isDrawingMode = true,
    this.isMeasurementMode = false,
    this.measurementStart,
    this.measurementEnd,
    this.lineStart,
    this.lineEnd,
    this.gridSize = 20.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (showGrid) {
      _drawGrid(canvas, size);
    }

    // Desenhar caminhos
    for (final path in paths) {
      _drawPath(canvas, path);
    }

    // Medições salvas
    for (final measurement in measurements) {
      _drawMeasurement(canvas, measurement);
    }

    // Medição temporária
    if (isMeasurementMode && measurementStart != null && measurementEnd != null) {
      _drawTemporaryMeasurement(canvas, measurementStart!, measurementEnd!);
    }

    // Preview de linha
    if (lineStart != null && lineEnd != null) {
      final previewPaint = Paint()
        ..color = currentPaint.color.withOpacity(0.5)
        ..strokeWidth = currentPaint.strokeWidth
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      canvas.drawLine(lineStart!, lineEnd!, previewPaint);
    }
  }

  Offset _snapToGrid(Offset point) {
    final x = (point.dx / gridSize).round() * gridSize;
    final y = (point.dy / gridSize).round() * gridSize;
    return Offset(x.toDouble(), y.toDouble());
  }

  void _drawGrid(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = Colors.grey.withOpacity(0.3)
      ..strokeWidth = 0.5;

    for (double x = 0; x <= size.width; x += gridSize) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = 0; y <= size.height; y += gridSize) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
  }

  void _drawPath(Canvas canvas, DrawingPath drawingPath) {
    if (drawingPath.points.isEmpty) return;

    // Mantém a correção automática apenas para paths com 3+ pontos (desenho livre)
    final correctedPoints = _correctShape(drawingPath.points);
    if (correctedPoints.length < 2) return;

    final path = Path();
    path.moveTo(correctedPoints.first.point.dx, correctedPoints.first.point.dy);
    for (int i = 1; i < correctedPoints.length; i++) {
      path.lineTo(correctedPoints[i].point.dx, correctedPoints[i].point.dy);
    }
    canvas.drawPath(path, correctedPoints.first.paint);
  }

  // ======== Correção/Reconhecimento de formas (seu código original) ========

  List<DrawingPoint> _correctShape(List<DrawingPoint> points) {
    if (points.length < 3) return points;
    if (_isApproximateLine(points)) return _correctToLine(points);
    if (_isApproximateRectangle(points)) return _correctToRectangle(points);
    if (_isApproximateCircle(points)) return _correctToCircle(points);
    return _smoothPath(points);
  }

  bool _isApproximateLine(List<DrawingPoint> points) {
    if (points.length < 3) return true;
    final start = points.first.point;
    final end = points.last.point;
    final lineLength = (end - start).distance;
    if (lineLength < 20) return false;

    const tolerance = 15.0;
    int pointsOnLine = 0;
    for (final point in points) {
      final distanceToLine = _pointToLineDistance(point.point, start, end);
      if (distanceToLine <= tolerance) pointsOnLine++;
    }
    return (pointsOnLine / points.length) > 0.8;
  }

  bool _isApproximateRectangle(List<DrawingPoint> points) {
    if (points.length < 20) return false;
    final bounds = _getBounds(points);
    final width = bounds.width;
    final height = bounds.height;
    if (width < 50 || height < 50) return false;

    const tolerance = 20.0;
    int cornersFound = 0;
    final corners = [bounds.topLeft, bounds.topRight, bounds.bottomLeft, bounds.bottomRight];
    for (final corner in corners) {
      for (final point in points) {
        if ((point.point - corner).distance <= tolerance) {
          cornersFound++;
          break;
        }
      }
    }
    return cornersFound >= 3;
  }

  bool _isApproximateCircle(List<DrawingPoint> points) {
    if (points.length < 15) return false;
    final bounds = _getBounds(points);
    final center = bounds.center;
    final avgRadius = (bounds.width + bounds.height) / 4;
    if (avgRadius < 25) return false;

    const tolerance = 20.0;
    int pointsOnCircle = 0;
    for (final point in points) {
      final distance = (point.point - center).distance;
      if ((distance - avgRadius).abs() <= tolerance) pointsOnCircle++;
    }
    return (pointsOnCircle / points.length) > 0.7;
  }

  List<DrawingPoint> _correctToLine(List<DrawingPoint> points) {
    final start = points.first;
    final end = points.last;
    return [start, end];
  }

  List<DrawingPoint> _correctToRectangle(List<DrawingPoint> points) {
    final bounds = _getBounds(points);
    final paint = points.first.paint;
    return [
      DrawingPoint(point: bounds.topLeft, paint: paint),
      DrawingPoint(point: bounds.topRight, paint: paint),
      DrawingPoint(point: bounds.bottomRight, paint: paint),
      DrawingPoint(point: bounds.bottomLeft, paint: paint),
      DrawingPoint(point: bounds.topLeft, paint: paint),
    ];
  }

  List<DrawingPoint> _correctToCircle(List<DrawingPoint> points) {
    final bounds = _getBounds(points);
    final center = bounds.center;
    final radius = (bounds.width + bounds.height) / 4;
    final paint = points.first.paint;
    const pointCount = 36;
    final circlePoints = <DrawingPoint>[];
    for (int i = 0; i <= pointCount; i++) {
      final angle = (i * 2 * pi) / pointCount;
      final x = center.dx + radius * cos(angle);
      final y = center.dy + radius * sin(angle);
      circlePoints.add(DrawingPoint(point: Offset(x, y), paint: paint));
    }
    return circlePoints;
  }

  List<DrawingPoint> _smoothPath(List<DrawingPoint> points) {
    if (points.length < 3) return points;
    final smoothedPoints = <DrawingPoint>[];
    smoothedPoints.add(points.first);
    for (int i = 1; i < points.length - 1; i++) {
      final prev = points[i - 1].point;
      final curr = points[i].point;
      final next = points[i + 1].point;
      final smoothed = Offset((prev.dx + curr.dx + next.dx) / 3, (prev.dy + curr.dy + next.dy) / 3);
      smoothedPoints.add(DrawingPoint(point: smoothed, paint: points[i].paint));
    }
    smoothedPoints.add(points.last);
    return smoothedPoints;
  }

  double _pointToLineDistance(Offset point, Offset lineStart, Offset lineEnd) {
    final lineVec = lineEnd - lineStart;
    final pointVec = point - lineStart;
    final lineLength = lineVec.distance;
    if (lineLength == 0) return pointVec.distance;
    final projection =
        (pointVec.dx * lineVec.dx + pointVec.dy * lineVec.dy) / (lineLength * lineLength);
    if (projection < 0) {
      return (point - lineStart).distance;
    } else if (projection > 1) {
      return (point - lineEnd).distance;
    } else {
      final closestPoint = lineStart + lineVec * projection;
      return (point - closestPoint).distance;
    }
  }

  Rect _getBounds(List<DrawingPoint> points) {
    double minX = points.first.point.dx;
    double maxX = points.first.point.dx;
    double minY = points.first.point.dy;
    double maxY = points.first.point.dy;
    for (final point in points) {
      minX = min(minX, point.point.dx);
      maxX = max(maxX, point.point.dx);
      minY = min(minY, point.point.dy);
      maxY = max(maxY, point.point.dy);
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  void _drawMeasurement(Canvas canvas, Measurement measurement) {
    // Snap também nas medições salvas
    final snappedStart = _snapToGrid(measurement.startPoint);
    final snappedEnd = _snapToGrid(measurement.endPoint);

    final midPoint = Offset(
      (snappedStart.dx + snappedEnd.dx) / 2,
      (snappedStart.dy + snappedEnd.dy) / 2,
    );

    final text = "${measurement.value} ${measurement.unit}";
    final textPainter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(color: Colors.red, fontSize: 14, fontWeight: FontWeight.bold),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final dx = snappedEnd.dx - snappedStart.dx;
    final dy = snappedEnd.dy - snappedStart.dy;
    final angle = atan2(dy, dx);

    // deslocamento perpendicular (10px "acima" da linha)
    const double perpendicularOffset = 12.0;
    final offsetAbove = Offset(-perpendicularOffset * sin(angle), perpendicularOffset * cos(angle));

    // posição ajustada (acima da linha)
    final adjustedMid = midPoint + offsetAbove;

    const padding = 4.0;
    final rect = Rect.fromLTWH(
      -textPainter.width / 2 - padding,
      -textPainter.height / 2 - padding,
      textPainter.width + padding * 2,
      textPainter.height + padding * 2,
    );

    canvas.save();
    canvas.translate(adjustedMid.dx, adjustedMid.dy);
    canvas.rotate(angle);

    final backgroundPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawRect(rect, backgroundPaint);

    final borderPaint = Paint()
      ..color = Colors.black.withOpacity(0.3)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawRect(rect, borderPaint);

    textPainter.paint(canvas, Offset(-textPainter.width / 2, -textPainter.height / 2));

    canvas.restore();

    // Desenhar linha da medição
    final linePaint = Paint()
      ..color = Colors.red
      ..strokeWidth = 2.0;
    canvas.drawLine(snappedStart, snappedEnd, linePaint);
  }

  void _drawTemporaryMeasurement(Canvas canvas, Offset start, Offset end) {
    // Snap para a grade
    final snappedStart = _snapToGrid(start);
    final snappedEnd = _snapToGrid(end);

    final paint = Paint()
      ..color = Colors.orange
      ..strokeWidth = 2.0;

    canvas.drawLine(snappedStart, snappedEnd, paint);
    canvas.drawCircle(snappedStart, 4, paint);
    canvas.drawCircle(snappedEnd, 4, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
