import 'dart:ui';

class Measurement {
  final String id;
  final Offset startPoint;
  final Offset endPoint;
  final String value;
  final String unit;
  final DateTime createdAt;

  Measurement({
    required this.id,
    required this.startPoint,
    required this.endPoint,
    required this.value,
    this.unit = 'cm',
    required this.createdAt,
  });

  double get length => (endPoint - startPoint).distance;

  Map<String, dynamic> toJson() => {
    'id': id,
    'startX': startPoint.dx,
    'startY': startPoint.dy,
    'endX': endPoint.dx,
    'endY': endPoint.dy,
    'value': value,
    'unit': unit,
    'createdAt': createdAt.toIso8601String(),
  };

  factory Measurement.fromJson(Map<String, dynamic> json) => Measurement(
    id: json['id'],
    startPoint: Offset(json['startX'], json['startY']),
    endPoint: Offset(json['endX'], json['endY']),
    value: json['value'],
    unit: json['unit'] ?? 'cm',
    createdAt: DateTime.parse(json['createdAt']),
  );

  Measurement copyWith({
    String? id,
    Offset? startPoint,
    Offset? endPoint,
    String? value,
    String? unit,
    DateTime? createdAt,
  }) => Measurement(
    id: id ?? this.id,
    startPoint: startPoint ?? this.startPoint,
    endPoint: endPoint ?? this.endPoint,
    value: value ?? this.value,
    unit: unit ?? this.unit,
    createdAt: createdAt ?? this.createdAt,
  );
}