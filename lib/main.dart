import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

// Universal Web 'beforeunload' listener support for browser tab close/reload warnings
import 'dart:html' as html;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StripboardApp());
}

class StripboardApp extends StatelessWidget {
  const StripboardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Stripboard App',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const StripboardHomeScreen(),
    );
  }
}

class StripboardItem {
  String id;
  String title;
  String description;
  Color color;

  StripboardItem({
    required this.id,
    required this.title,
    required this.description,
    required this.color,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'description': description,
        'color': color.value,
      };

  factory StripboardItem.fromJson(Map<String, dynamic> json) => StripboardItem(
        id: json['id'],
        title: json['title'],
        description: json['description'],
        color: Color(json['color']),
      );
}

enum SaveStatus { saved, unsaved, saving, failed }

class StripboardHomeScreen extends StatefulWidget {
  const StripboardHomeScreen({super.key});

  @override
  State<StripboardHomeScreen> createState() => _StripboardHomeScreenState();
}

class _StripboardHomeScreenState extends State<StripboardHomeScreen> {
  List<StripboardItem> items = [];
  String currentProject = 'Standaard Project';
  List<String> projects = ['Standaard Project'];

  SaveStatus _saveStatus = SaveStatus.saved;
  int? _loadedCloudTimestamp;
  bool _isLoading = false;
  String? _warningMessage;

  final List<Color> availableColors = [
    Colors.red.shade200,
    Colors.blue.shade200,
    Colors.green.shade200,
    Colors.yellow.shade200,
    Colors.orange.shade200,
    Colors.purple.shade200,
  ];

  @override
  void initState() {
    super.initState();
    _setupWebUnloadWarning();
    _loadProjectListAndCloudData();
  }

  /// Requirement 6: Warn web users when closing or reloading the tab with unsaved changes
  void _setupWebUnloadWarning() {
    if (kIsWeb) {
      html.window.onBeforeUnload.listen((event) {
        if (_saveStatus == SaveStatus.unsaved) {
          (event as html.BeforeUnloadEvent).returnValue =
              'Je hebt niet-opgeslagen wijzigingen. Weet je zeker dat je wilt afsluiten?';
        }
      });
    }
  }

  void _markUnsaved() {
    if (_saveStatus != SaveStatus.unsaved) {
      setState(() {
        _saveStatus = SaveStatus.unsaved;
      });
    }
  }

  /// Requirements 4 & 5: Load last saved projects from Firebase without auto-creating starter data
  Future<void> _loadProjectListAndCloudData() async {
    setState(() {
      _isLoading = true;
      _warningMessage = null;
    });

    try {
      final doc = await FirebaseFirestore.instance
          .collection('stripboards')
          .doc('user_data')
          .get();

      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        _loadedCloudTimestamp = data['updatedAt'] as int?;
        final cloudProjects = List<String>.from(data['project_list'] ?? []);
        final cloudItemsJson = data[currentProject] as String?;

        setState(() {
          if (cloudProjects.isNotEmpty) {
            projects = cloudProjects;
          }
          if (cloudItemsJson != null) {
            final List decoded = jsonDecode(cloudItemsJson);
            items = decoded.map((e) => StripboardItem.fromJson(e)).toList();
          } else {
            items = [];
          }
          _saveStatus = SaveStatus.saved;
        });
      } else {
        // Requirement 5: Never automatically create or save starter-project data if Firebase is empty
        setState(() {
          _warningMessage =
              'Geen cloud-data gevonden of Firebase is leeg. Geen starter-data geladen om bestaande data te beschermen.';
          _saveStatus = SaveStatus.saved;
        });
      }
    } catch (e) {
      // Requirement 5: Warning if Firebase is unavailable, delayed, or returns an error
      setState(() {
        _warningMessage =
            'Fout bij het laden uit Firebase. Zorg voor een werkende verbinding. Error: $e';
        _saveStatus = SaveStatus.failed;
      });
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  /// Requirements 2 & 7: Explicit Save Button with Conflict Protection against newer cloud saves
  Future<void> _saveToCloud() async {
    setState(() {
      _saveStatus = SaveStatus.saving;
    });

    try {
      final docRef = FirebaseFirestore.instance
          .collection('stripboards')
          .doc('user_data');
      final doc = await docRef.get();

      if (doc.exists && doc.data() != null) {
        final cloudTimestamp = doc.data()!['updatedAt'] as int?;

        // Requirement 7: Protect against overwriting newer saved data from another device or old browser tab
        if (cloudTimestamp != null &&
            _loadedCloudTimestamp != null &&
            cloudTimestamp > _loadedCloudTimestamp!) {
          _showConflictDialog();
          setState(() {
            _saveStatus = SaveStatus.unsaved;
          });
          return;
        }
      }

      final newTimestamp = DateTime.now().millisecondsSinceEpoch;
      final String encodedItems =
          jsonEncode(items.map((e) => e.toJson()).toList());

      await docRef.set({
        'updatedAt': newTimestamp,
        'project_list': projects,
        currentProject: encodedItems,
      }, SetOptions(merge: true));

      // Backup to local SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(currentProject, encodedItems);
      await prefs.setStringList('project_list', projects);

      setState(() {
        _loadedCloudTimestamp = newTimestamp;
        _saveStatus = SaveStatus.saved;
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Succesvol opgeslagen in Firebase!')),
        );
      }
    } catch (e) {
      setState(() {
        _saveStatus = SaveStatus.failed;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Opslaan mislukt: $e')),
        );
      }
    }
  }

  void _showConflictDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Conflict: Nieuwere Cloud-data Gevonden'),
        content: const Text(
            'Er is een nieuwere versie opgeslagen vanaf een ander apparaat of tabblad. '
            'Wilt u de nieuwste cloud-data herladen of uw huidige wijzigingen alsnog overschrijven?'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _loadProjectListAndCloudData();
            },
            child: const Text('Herladen van Cloud'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              Navigator.pop(context);
              _forceSaveToCloud();
            },
            child: const Text('Overschrijven'),
          ),
        ],
      ),
    );
  }

  Future<void> _forceSaveToCloud() async {
    _loadedCloudTimestamp = 0; // Bypass version check for forced overwrite
    await _saveToCloud();
  }

  /// Requirement 1: Manual saving only (No auto-saving on edits, adds, deletes, reorders, or project switching)
  void _addItem() {
    setState(() {
      items.add(StripboardItem(
        id: DateTime.now().toIso8601String(),
        title: 'Nieuwe Scene',
        description: 'Beschrijving...',
        color: availableColors.first,
      ));
    });
    _markUnsaved();
  }

  void _editItem(int index) {
    final item = items[index];
    final titleController = TextEditingController(text: item.title);
    final descController = TextEditingController(text: item.description);
    Color selectedColor = item.color;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Scene Bewerken'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleController,
                  decoration: const InputDecoration(labelText: 'Titel'),
                ),
                TextField(
                  controller: descController,
                  decoration: const InputDecoration(labelText: 'Beschrijving'),
                ),
                const SizedBox(height: 16),
                const Text('Kies een kleur:'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: availableColors.map((color) {
                    return GestureDetector(
                      onTap: () {
                        setDialogState(() {
                          selectedColor = color;
                        });
                      },
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selectedColor == color
                                ? Colors.black
                                : Colors.transparent,
                            width: 3,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () {
                setState(() {
                  items[index].title = titleController.text;
                  items[index].description = descController.text;
                  items[index].color = selectedColor;
                });
                _markUnsaved();
                Navigator.pop(context);
              },
              child: const Text('Toepassen'),
            ),
          ],
        ),
      ),
    );
  }

  void _createNewProject() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Nieuw Project Maken'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: 'Projectnaam'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annuleren'),
          ),
          ElevatedButton(
            onPressed: () {
              if (controller.text.isNotEmpty &&
                  !projects.contains(controller.text)) {
                setState(() {
                  projects.add(controller.text);
                  currentProject = controller.text;
                  items = [];
                });
                _markUnsaved();
                Navigator.pop(context);
              }
            },
            child: const Text('Maken'),
          ),
        ],
      ),
    );
  }

  /// Requirement 8: Export Backup button that downloads all projects as a JSON file
  void _exportBackup() async {
    final Map<String, dynamic> backupData = {
      'exportedAt': DateTime.now().toIso8601String(),
      'currentProject': currentProject,
      'project_list': projects,
      'items': items.map((e) => e.toJson()).toList(),
    };

    final String jsonString = jsonEncode(backupData);

    try {
      String? outputPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Exporteer Backup JSON',
        fileName: '${currentProject.replaceAll(' ', '_')}_backup.json',
        bytes: utf8.encode(jsonString),
      );

      if (outputPath == null) {
        await Share.share(jsonString,
            subject: 'Stripboard Backup: $currentProject');
      }
    } catch (e) {
      await Share.share(jsonString,
          subject: 'Stripboard Backup: $currentProject');
    }
  }

  /// Requirement 3: Status badge widget displaying Unsaved changes, Saving..., Saved, or Save failed
  Widget _buildStatusWidget() {
    switch (_saveStatus) {
      case SaveStatus.saving:
        return const Row(
          children: [
            SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Saving...', style: TextStyle(color: Colors.orange, fontSize: 13)),
          ],
        );
      case SaveStatus.unsaved:
        return const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.amber, size: 16),
            SizedBox(width: 4),
            Text('Unsaved changes',
                style: TextStyle(
                    color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 13)),
          ],
        );
      case SaveStatus.failed:
        return const Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red, size: 16),
            SizedBox(width: 4),
            Text('Save failed', style: TextStyle(color: Colors.red, fontSize: 13)),
          ],
        );
      case SaveStatus.saved:
      default:
        return const Row(
          children: [
            Icon(Icons.check_circle_outline, color: Colors.green, size: 16),
            SizedBox(width: 4),
            Text('Saved', style: TextStyle(color: Colors.green, fontSize: 13)),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    // Requirement 6: Mobile/App navigation warning guard
    return PopScope(
      canPop: _saveStatus != SaveStatus.unsaved,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldLeave = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Niet-opgeslagen wijzigingen'),
            content: const Text(
                'U heeft niet-opgeslagen wijzigingen. Weet u zeker dat u wilt afsluiten zonder op te slaan?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Blijven'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Afsluiten'),
              ),
            ],
          ),
        );
        if (shouldLeave == true && mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Row(
            children: [
              PopupMenuButton<String>(
                initialValue: currentProject,
                onSelected: (String project) {
                  setState(() {
                    currentProject = project;
                  });
                  _loadProjectListAndCloudData();
                },
                itemBuilder: (BuildContext context) {
                  return projects.map((String project) {
                    return PopupMenuItem<String>(
                      value: project,
                      child: Text(project),
                    );
                  }).toList();
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(currentProject),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _buildStatusWidget(),
            ],
          ),
          actions: [
            // Requirement 2: Clearly visible Save Button
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 4.0),
              child: ElevatedButton.icon(
                onPressed: _saveStatus == SaveStatus.saving ? null : _saveToCloud,
                icon: const Icon(Icons.cloud_upload, size: 18),
                label: const Text('Save'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _saveStatus == SaveStatus.unsaved
                      ? Colors.amber.shade700
                      : Colors.blue,
                  foregroundColor: Colors.white,
                ),
              ),
            ),
            // Requirement 8: Export Backup button
            IconButton(
              icon: const Icon(Icons.file_download_outlined),
              onPressed: _exportBackup,
              tooltip: 'Export Backup JSON',
            ),
            IconButton(
              icon: const Icon(Icons.create_new_folder),
              onPressed: _createNewProject,
              tooltip: 'Nieuw Project',
            ),
          ],
        ),
        body: Column(
          children: [
            if (_isLoading) const LinearProgressIndicator(),
            if (_warningMessage != null)
              Container(
                color: Colors.orange.shade100,
                width: double.infinity,
                padding: const EdgeInsets.all(12.0),
                child: Text(
                  _warningMessage!,
                  style: const TextStyle(color: Colors.black80, fontWeight: FontWeight.w500),
                ),
              ),
            Expanded(
              child: ReorderableListView(
                onReorder: (oldIndex, newIndex) {
                  setState(() {
                    if (oldIndex < newIndex) {
                      newIndex -= 1;
                    }
                    final StripboardItem item = items.removeAt(oldIndex);
                    items.insert(newIndex, item);
                  });
                  _markUnsaved(); // Manual status only
                },
                children: [
                  for (int index = 0; index < items.length; index++)
                    Card(
                      key: ValueKey(items[index].id),
                      color: items[index].color,
                      margin:
                          const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      child: ListTile(
                        title: Text(items[index].title,
                            style: const TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text(items[index].description),
                        onTap: () => _editItem(index),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete),
                          onPressed: () {
                            setState(() {
                              items.removeAt(index);
                            });
                            _markUnsaved(); // Manual status only
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          onPressed: _addItem,
          child: const Icon(Icons.add),
        ),
      ),
    );
  }
}