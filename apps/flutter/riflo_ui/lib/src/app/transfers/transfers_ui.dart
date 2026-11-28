import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/session_bridge.dart';
import '../../theme/riflo_theme.dart';
import '../riflo_strings.dart';
import '../riflo_widgets.dart';
import 'file_transfer_controller.dart';

String joinLocalPath(String directory, String name) {
  final separator = Platform.isWindows ? '\\' : '/';
  if (directory.endsWith('/') || directory.endsWith('\\')) {
    return '$directory$name';
  }
  return '$directory$separator$name';
}

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '$bytes B';
}

/// Yerel dosya secici — coklu secim dogal platform panelinden gelir.
Future<List<String>> pickLocalFiles() async {
  final files = await openFiles();
  return files
      .map((file) => file.path)
      .where((path) => path.isNotEmpty)
      .toList();
}

/// Alt transfer durumu alani — her transfer ayri satirda, tek global state yok.
class TransferToast extends StatelessWidget {
  const TransferToast({super.key, required this.controller});

  final FileTransferController controller;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final items = controller.items
            .where((item) => !item.isTerminal)
            .toList();
        if (items.isEmpty) return const SizedBox.shrink();
        return GlassSurface(
          radius: RifloRadius.toast,
          padding: const EdgeInsets.all(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 330, maxHeight: 190),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              item.direction == TransferDirection.incoming
                                  ? Icons.arrow_downward
                                  : Icons.arrow_upward,
                              size: 14,
                              color: RifloColors.accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                item.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: RifloTypography.caption.copyWith(
                                  color: RifloColors.textBright,
                                ),
                              ),
                            ),
                            if (item.state == TransferState.offered) ...[
                              Pressable(
                                onPressed: () =>
                                    unawaited(_accept(context, item)),
                                child: const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.check,
                                    size: 16,
                                    color: RifloColors.online,
                                  ),
                                ),
                              ),
                              Pressable(
                                onPressed: () =>
                                    unawaited(controller.rejectOffer(item.id)),
                                child: const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.close,
                                    size: 16,
                                    color: RifloColors.danger,
                                  ),
                                ),
                              ),
                            ] else
                              Text(
                                '${formatBytes(item.done)} / ${formatBytes(item.total)}',
                                style: RifloTypography.statsMono.copyWith(
                                  color: RifloColors.textTertiary,
                                  fontSize: 9,
                                ),
                              ),
                          ],
                        ),
                        if (item.state != TransferState.offered) ...[
                          const SizedBox(height: 5),
                          LinearProgressIndicator(
                            value: item.progress,
                            minHeight: 3,
                            color: RifloColors.accent,
                            backgroundColor: RifloColors.glassFillStrong,
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _accept(BuildContext context, FileTransferItem item) async {
    final directory = await getDirectoryPath(
      confirmButtonText: S.saveHere,
    );
    if (directory == null) return;
    await controller.acceptOffer(item.id, joinLocalPath(directory, item.name));
  }
}

/// Uzak dosya browser — navigation stack tek canonical path kaynagindan,
/// mesaj bazli cache yaklasimi yok. Her gorunumde taze liste cekilir.
class RemoteFileBrowser extends StatefulWidget {
  const RemoteFileBrowser({super.key, required this.controller});

  final FileTransferController controller;

  @override
  State<RemoteFileBrowser> createState() => _RemoteFileBrowserState();
}

class _RemoteFileBrowserState extends State<RemoteFileBrowser> {
  String _path = '';
  List<RemoteFileEntry> _entries = [];
  String _error = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load(''));
  }

  Future<void> _load(String path) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final listing = await widget.controller.listDirectory(path);
      if (!mounted) return;
      setState(() {
        _path = listing.path;
        _entries = listing.entries;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  String get _parent {
    final normalized = _path.replaceAll('\\', '/');
    final index = normalized.lastIndexOf('/');
    if (index <= 0) return '';
    return normalized.substring(0, index);
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: RifloColors.sidebarBase,
      child: SizedBox(
        width: 520,
        height: 430,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Pressable(
                    onPressed: _path.isEmpty
                        ? null
                        : () => unawaited(_load(_parent)),
                    child: const GlassCircle(
                      size: 30,
                      child: Icon(Icons.arrow_back, size: 15),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _path.isEmpty ? S.remoteHomeFolder : _path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: RifloTypography.calloutSemibold,
                    ),
                  ),
                  Pressable(
                    onPressed: () => unawaited(_load(_path)),
                    child: const GlassCircle(
                      size: 30,
                      child: Icon(Icons.refresh, size: 15),
                    ),
                  ),
                  const SizedBox(width: 8),
                  RifloButton(
                    label: S.uploadHere,
                    onPressed: () async {
                      final paths = await pickLocalFiles();
                      if (paths.isNotEmpty) {
                        unawaited(
                          widget.controller.sendFiles(
                            paths,
                            remoteDirectory: _path,
                          ),
                        );
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(
                child: _loading
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : _error.isNotEmpty
                    ? Center(child: Text(_error, textAlign: TextAlign.center))
                    : ListView(
                        children: [
                          for (final entry in _entries)
                            ListTile(
                              dense: true,
                              leading: Icon(
                                entry.isDirectory
                                    ? Icons.folder
                                    : Icons.insert_drive_file,
                                color: entry.isDirectory
                                    ? RifloColors.accent
                                    : RifloColors.textSecondary,
                              ),
                              title: Text(entry.name),
                              subtitle: entry.isDirectory
                                  ? null
                                  : Text(formatBytes(entry.size)),
                              trailing: entry.isDirectory
                                  ? null
                                  : IconButton(
                                      icon: const Icon(
                                        Icons.download,
                                        size: 18,
                                      ),
                                      onPressed: () => unawaited(
                                        widget.controller.pullFile(entry.path),
                                      ),
                                    ),
                              onTap: entry.isDirectory
                                  ? () => unawaited(_load(entry.path))
                                  : null,
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
