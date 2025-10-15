import 'dart:convert';
import 'dart:io';
import 'package:madigran1/models/project.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class StorageService {
  static const String _projectsKey = 'cutting_projects';
  static const String _projectsDir = 'cutting_projects';

  static Future<Directory> get _projectsDirectory async {
    final appDir = await getApplicationDocumentsDirectory();
    final projectsDir = Directory('${appDir.path}/$_projectsDir');
    if (!await projectsDir.exists()) {
      await projectsDir.create(recursive: true);
    }
    return projectsDir;
  }

  static Future<List<CuttingProject>> getProjects() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final projectsJson = prefs.getStringList(_projectsKey) ?? [];

      final projects = <CuttingProject>[];
      for (final jsonStr in projectsJson) {
        try {
          final projectMap = json.decode(jsonStr) as Map<String, dynamic>;
          projects.add(CuttingProject.fromJson(projectMap));
        } catch (e) {
          print('Erro ao carregar projeto: $e');
        }
      }

      projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return projects;
    } catch (e) {
      print('Erro ao carregar projetos: $e');
      return [];
    }
  }

  static Future<bool> saveProject(CuttingProject project) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final projects = await getProjects();

      final existingIndex = projects.indexWhere((p) => p.id == project.id);
      if (existingIndex != -1) {
        projects[existingIndex] = project;
      } else {
        projects.add(project);
      }

      final projectsJson = projects.map((p) => json.encode(p.toJson())).toList();
      return await prefs.setStringList(_projectsKey, projectsJson);
    } catch (e) {
      print('Erro ao salvar projeto: $e');
      return false;
    }
  }

  static Future<bool> deleteProject(String projectId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final projects = await getProjects();

      final projectIndex = projects.indexWhere((p) => p.id == projectId);
      if (projectIndex == -1) return false;

      final project = projects[projectIndex];

      // Remove imagem de background se existir
      if (project.backgroundImagePath != null) {
        final backgroundFile = File(project.backgroundImagePath!);
        if (await backgroundFile.exists()) {
          await backgroundFile.delete();
        }
      }

      projects.removeAt(projectIndex);
      final projectsJson = projects.map((p) => json.encode(p.toJson())).toList();
      return await prefs.setStringList(_projectsKey, projectsJson);
    } catch (e) {
      print('Erro ao deletar projeto: $e');
      return false;
    }
  }

  static Future<String?> saveImage(File imageFile, String projectId) async {
    try {
      final projectsDir = await _projectsDirectory;
      final fileName = '${projectId}_background.jpg';
      final savedFile = File('${projectsDir.path}/$fileName');

      await imageFile.copy(savedFile.path);
      return savedFile.path;
    } catch (e) {
      print('Erro ao salvar imagem: $e');
      return null;
    }
  }

  static Future<String> generateId() async {
    return '${DateTime.now().millisecondsSinceEpoch}';
  }
}
