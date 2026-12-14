import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/anki_database.dart';
import '../../import/apkg_importer.dart';
import '../../theme/app_theme.dart';
import '../../theme/pressable.dart';

/// Picks one `.apkg` file, or null when the user cancels.
/// Injectable seam: production passes [pickApkgFile]; widget tests
/// pass a fake returning a fixture path or null, so no test ever
/// touches platform channels.
typedef PickApkgFile = Future<String?> Function();

/// Production picker: system file dialog restricted to `.apkg`.
/// (file_picker 13.x: static methods on [FilePicker], no
/// `.platform` accessor; empty list means the user cancelled.)
Future<String?> pickApkgFile() async {
  final files = await FilePicker.pickFiles(
    type: FileType.custom,
    allowedExtensions: const <String>['apkg'],
  );
  if (files.isEmpty) return null;
  return files.single.path;
}

enum _ImportState { idle, importing, done, error }

/// Import tab body (Task 11): pick → import → progress → report.
///
/// The importer exposes no progress callbacks, so progress is
/// indeterminate by design (no progress API was added to the
/// importer for this task). A returned report always has
/// `failed == 0`; a hard failure throws [ImportException] and
/// leaves no partial state, and its reason is shown.
///
/// Store paths match the other loaders exactly: the documents
/// directory's `memojourney/collection.db` plus
/// `memojourney/media`. An import into any other file would be a
/// silent failure of the whole feature. When [database] is given
/// (tests), it is used directly with [mediaDirectory] and never
/// closed here — the caller owns it. Otherwise the page opens the
/// app store itself (creating the base directory first, mirroring
/// `ReviewSession.open`) and closes it after the import.
///
/// On success [onImported] fires so the app can refresh the deck
/// home and review entry points (see main.dart's shared refresh
/// signal); the page itself never opens a review session.
class ImportPage extends StatefulWidget {
  ImportPage({
    super.key,
    required this.pickFile,
    this.database,
    this.mediaDirectory,
    this.onImported,
  }) {
    if ((database == null) != (mediaDirectory == null)) {
      throw ArgumentError(
        'database and mediaDirectory must be given together or not at all.',
      );
    }
  }

  final PickApkgFile pickFile;
  final AnkiDatabase? database;
  final Directory? mediaDirectory;
  final VoidCallback? onImported;

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _ImportPageState extends State<ImportPage> {
  var _state = _ImportState.idle;
  String? _fileName;
  ImportReport? _report;
  String? _error;

  Future<void> _pickAndImport() async {
    final path = await widget.pickFile();
    // Cancel is a no-op back to idle: no import runs, no state
    // change beyond staying where we were.
    if (path == null || !mounted) return;
    setState(() {
      _state = _ImportState.importing;
      _fileName = _basename(path);
      _report = null;
      _error = null;
    });
    try {
      final report = await _import(path);
      if (!mounted) return;
      setState(() {
        _state = _ImportState.done;
        _report = report;
      });
      widget.onImported?.call();
    } on ImportException catch (e) {
      if (!mounted) return;
      setState(() {
        _state = _ImportState.error;
        _error = e.message;
      });
    } catch (e) {
      // Defensive: the importer throws ImportException for its own
      // failures, but a vanished picked file or a store error must
      // still surface as a shown failure, never a crash.
      if (!mounted) return;
      setState(() {
        _state = _ImportState.error;
        _error = '导入失败：$e';
      });
    }
  }

  Future<ImportReport> _import(String packagePath) async {
    final db = widget.database;
    final mediaDirectory = widget.mediaDirectory;
    if (db != null && mediaDirectory != null) {
      return ApkgImporter(db: db, mediaDirectory: mediaDirectory)
          .import(packagePath);
    }
    final dir = await getApplicationDocumentsDirectory();
    final base = Directory('${dir.path}/memojourney');
    await base.create(recursive: true);
    final storeDb = AnkiDatabase.openFile('${base.path}/collection.db');
    try {
      return await ApkgImporter(
        db: storeDb,
        mediaDirectory: Directory('${base.path}/media'),
      ).import(packagePath);
    } finally {
      await storeDb.close();
    }
  }

  void _reset() {
    setState(() {
      _state = _ImportState.idle;
      _fileName = null;
      _report = null;
      _error = null;
    });
  }

  static String _basename(String path) {
    final parts = path.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
      children: [
        switch (_state) {
          _ImportState.idle => _idleBody(),
          _ImportState.importing => _importingBody(),
          _ImportState.done => _reportBody(),
          _ImportState.error => _errorBody(),
        },
      ],
    );
  }

  Widget _idleBody() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: AppTheme.raisedLg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '从 .apkg 文件导入牌组',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: AppTheme.ink900,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '支持 .apkg（anki2 / anki21 / anki21b），导入内容、媒体与学习进度。',
            style: TextStyle(
              fontSize: 13.5,
              height: 1.5,
              color: AppTheme.ink500,
            ),
          ),
          const SizedBox(height: 20),
          _pickButton(),
        ],
      ),
    );
  }

  Widget _importingBody() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: AppTheme.raisedMd,
      ),
      child: Column(
        children: [
          const SizedBox(height: 48),
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text('正在导入${_fileName == null ? '…' : '：$_fileName'}'),
          const Text('大文件导入需要一些时间，请勿退出'),
        ],
      ),
    );
  }

  Widget _reportBody() {
    final report = _report!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: const ShapeDecoration(
              color: AppTheme.ink900,
              shape: StadiumBorder(),
            ),
            child: const Text(
              '导入完成',
              style: TextStyle(
                color: AppTheme.primaryButtonText,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        GridView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            mainAxisSpacing: 9,
            crossAxisSpacing: 9,
            mainAxisExtent: 64,
          ),
          children: [
            _metricCell('新增笔记 ${report.importedNotes} 条'),
            _metricCell('新增卡片 ${report.importedCards} 张'),
            _metricCell('更新笔记 ${report.updatedNotes} 条'),
            _metricCell('跳过 ${report.skipped} 条'),
            _metricCell('音频 ${report.mediaAudio} 个'),
            _metricCell('图片 ${report.mediaImages} 张'),
            _metricCell('子牌组 ${report.subdeckCount} 个'),
            _metricCell(
              '缺失媒体 ${report.missingMedia} 个',
              highlightLeft: report.missingMedia > 0,
            ),
          ],
        ),
        const SizedBox(height: 24),
        Center(
          child: SizedBox(
            height: 40,
            child: TextButton(
              onPressed: _reset,
              child: const Text('再导入一个'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _metricCell(String label, {bool highlightLeft = false}) {
    final inner = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(label, style: AppTheme.tabularFigure()),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.hairline),
        boxShadow: AppTheme.raisedSm,
      ),
      child: highlightLeft
          ? ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(
                    left: BorderSide(color: AppTheme.ink800, width: 3),
                  ),
                ),
                child: inner,
              ),
            )
          : inner,
    );
  }

  Widget _errorBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          decoration: BoxDecoration(
            color: AppTheme.card,
            borderRadius: BorderRadius.circular(AppTheme.panelRadius),
            border: Border.all(color: AppTheme.hairline),
            boxShadow: AppTheme.raisedMd,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.panelRadius),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                border: Border(
                  left: BorderSide(color: AppTheme.ink800, width: 3),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '导入失败',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    Text(_error ?? '未知原因'),
                    const Text('未导入任何内容，原有牌组不受影响。'),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Center(
          child: SizedBox(
            height: 40,
            child: TextButton(
              onPressed: _reset,
              child: const Text('重新选择'),
            ),
          ),
        ),
      ],
    );
  }

  Widget _pickButton() {
    return Pressable(
      onTap: _state == _ImportState.importing ? null : _pickAndImport,
      builder: (context, pressed) => Transform.scale(
        scale: pressed ? 0.98 : 1.0,
        child: Container(
          height: 40,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: ShapeDecoration(
            gradient: AppTheme.primaryButtonGradient,
            shape: const StadiumBorder(
              side: BorderSide(color: AppTheme.primaryButtonBorder),
            ),
            shadows: pressed
                ? AppTheme.primaryPressedShadow
                : AppTheme.primaryButtonShadow,
          ),
          child: const Text(
            '选择 .apkg 文件',
            style: TextStyle(color: AppTheme.primaryButtonText, fontSize: 16),
          ),
        ),
      ),
    );
  }
}
