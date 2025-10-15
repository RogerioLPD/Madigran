import 'dart:io';

import 'package:madigran1/models/drawing_point.dart';
import 'package:madigran1/models/measurement.dart';

class CuttingProject {
  final String id;
  final String name;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<DrawingPath> paths;
  final List<Measurement> measurements;
  final String? backgroundImagePath;
  final bool hasGrid;
  final ProjectType type;

  CuttingProject({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.paths = const [],
    this.measurements = const [],
    this.backgroundImagePath,
    this.hasGrid = false,
    this.type = ProjectType.blank,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'paths': paths.map((p) => p.toJson()).toList(),
    'measurements': measurements.map((m) => m.toJson()).toList(),
    'backgroundImagePath': backgroundImagePath,
    'hasGrid': hasGrid,
    'type': type.index,
  };

  factory CuttingProject.fromJson(Map<String, dynamic> json) => CuttingProject(
    id: json['id'],
    name: json['name'],
    createdAt: DateTime.parse(json['createdAt']),
    updatedAt: DateTime.parse(json['updatedAt']),
    paths: (json['paths'] as List? ?? []).map((p) => DrawingPath.fromJson(p)).toList(),
    measurements: (json['measurements'] as List? ?? [])
        .map((m) => Measurement.fromJson(m))
        .toList(),
    backgroundImagePath: json['backgroundImagePath'],
    hasGrid: json['hasGrid'] ?? false,
    type: ProjectType.values[json['type'] ?? 0],
  );

  CuttingProject copyWith({
    String? id,
    String? name,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<DrawingPath>? paths,
    List<Measurement>? measurements,
    String? backgroundImagePath,
    bool? hasGrid,
    ProjectType? type,
  }) => CuttingProject(
    id: id ?? this.id,
    name: name ?? this.name,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    paths: paths ?? this.paths,
    measurements: measurements ?? this.measurements,
    backgroundImagePath: backgroundImagePath ?? this.backgroundImagePath,
    hasGrid: hasGrid ?? this.hasGrid,
    type: type ?? this.type,
  );

  File? get backgroundImage {
    if (backgroundImagePath == null) return null;
    final file = File(backgroundImagePath!);
    return file.existsSync() ? file : null;
  }
}

enum ProjectType { blank, photo }
