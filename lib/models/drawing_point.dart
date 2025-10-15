import 'dart:ui';

class DrawingPoint {
  final Offset point;
  final Paint paint;

  DrawingPoint({required this.point, required this.paint});

  Map<String, dynamic> toJson() => {
    'x': point.dx,
    'y': point.dy,
    'color': paint.color.value,
    'strokeWidth': paint.strokeWidth,
  };

  factory DrawingPoint.fromJson(Map<String, dynamic> json) {
    final paint = Paint()
      ..color = Color(json['color'])
      ..strokeWidth = json['strokeWidth']
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    return DrawingPoint(point: Offset(json['x'], json['y']), paint: paint);
  }
}

class DrawingPath {
  final List<DrawingPoint> points;
  final String id;
  final DateTime createdAt;

  DrawingPath({required this.points, required this.id, required this.createdAt});

  DrawingPath copyWith({List<DrawingPoint>? points, String? id, DateTime? createdAt}) {
    return DrawingPath(
      points: points ?? this.points,
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt.toIso8601String(),
    'points': points.map((p) => p.toJson()).toList(),
  };

  factory DrawingPath.fromJson(Map<String, dynamic> json) => DrawingPath(
    id: json['id'],
    createdAt: DateTime.parse(json['createdAt']),
    points: (json['points'] as List).map((p) => DrawingPoint.fromJson(p)).toList(),
  );
}
