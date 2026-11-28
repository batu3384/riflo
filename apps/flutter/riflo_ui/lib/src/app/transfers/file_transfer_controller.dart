// ignore_for_file: prefer_initializing_formals — cross-library constructor injection; private named param cagiran tarafta erisilemez.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/session_bridge.dart';

enum TransferDirection { incoming, outgoing }

enum TransferState { offered, active, completed, failed, rejected, cancelled }

class FileTransferItem {
  FileTransferItem({
    required this.id,
    required this.name,
    required this.direction,
    required this.total,
    this.done = 0,
    this.state = TransferState.offered,
    this.error = '',
  });

  final int id;
  final String name;
  final TransferDirection direction;
  final int total;
  int done;
  TransferState state;
  String error;

  double get progress => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
  bool get isTerminal =>
      state == TransferState.completed ||
      state == TransferState.failed ||
      state == TransferState.rejected ||
      state == TransferState.cancelled;
}

/// Coklu dosya aktarim durumu. Apple v1'deki tek global transferText'in aksine
/// tum offer/progress/completion state'i transfer id bazli map'te tutulur —
/// eszamanli teklifler ve gonderimler birbirini ezmez.
class FileTransferController extends ChangeNotifier {
  FileTransferController({required RifloSessionBridge bridge})
    : _bridge = bridge;

  final RifloSessionBridge _bridge;
  final Map<int, FileTransferItem> transfers = {};
  String lastError = '';

  List<FileTransferItem> get items {
    final list = transfers.values.toList();
    list.sort((lhs, rhs) => lhs.id.compareTo(rhs.id));
    return List.unmodifiable(list);
  }

  List<FileTransferItem> get pendingOffers => items
      .where(
        (item) =>
            item.direction == TransferDirection.incoming &&
            item.state == TransferState.offered,
      )
      .toList(growable: false);

  void handleEvent(SessionEvent event) {
    switch (event) {
      case FileOfferEvent(:final transferId, :final name, :final size):
        transfers[transferId] = FileTransferItem(
          id: transferId,
          name: name,
          direction: TransferDirection.incoming,
          total: size,
        );
      case FileProgressEvent(
        :final transferId,
        :final done,
        :final total,
        :final status,
        :final isSend,
        :final terminal,
      ):
        final item =
            transfers[transferId] ??
            (transfers[transferId] = FileTransferItem(
              id: transferId,
              name: isSend ? 'Gönderilen dosya' : 'Alınan dosya',
              direction: isSend
                  ? TransferDirection.outgoing
                  : TransferDirection.incoming,
              total: total,
            ));
        item.done = done;
        if (total > 0) {
          // total wire authority'dir; sendFiles'taki basename metadata korunur.
        }
        if (!terminal) {
          item.state = TransferState.active;
        } else if (isSend) {
          item.state = switch (status) {
            0 => TransferState.completed,
            -4 => TransferState.rejected,
            -2 => TransferState.cancelled,
            _ => TransferState.failed,
          };
        } else {
          item.state = switch (status) {
            1 => TransferState.completed,
            -2 => TransferState.cancelled,
            _ => TransferState.failed,
          };
        }
      default:
        return;
    }
    notifyListeners();
  }

  /// Birden fazla dosyayi paralel baslatir. Her cagri kendi transfer id'sini
  /// dondurur; baslangic hatasi yalnizca o dosyayi failed yapar.
  Future<List<int>> sendFiles(
    List<String> paths, {
    String? remoteDirectory,
  }) async {
    final ids = <int>[];
    for (final path in paths) {
      final fallbackId = -1 - transfers.length;
      try {
        final id = remoteDirectory == null
            ? await _bridge.sendFile(path)
            : await _bridge.sendFileInto(path, remoteDirectory);
        transfers[id] = FileTransferItem(
          id: id,
          name: _basename(path),
          direction: TransferDirection.outgoing,
          total: 0,
          state: TransferState.active,
        );
        ids.add(id);
      } catch (error) {
        transfers[fallbackId] = FileTransferItem(
          id: fallbackId,
          name: _basename(path),
          direction: TransferDirection.outgoing,
          total: 0,
          state: TransferState.failed,
          error: '$error',
        );
        lastError = '$error';
      }
      notifyListeners();
    }
    return ids;
  }

  Future<void> acceptOffer(int transferId, String destinationPath) async {
    final item = transfers[transferId];
    if (item == null) return;
    try {
      await _bridge.acceptFile(transferId, destinationPath);
      item.state = TransferState.active;
      lastError = '';
    } catch (error) {
      item.state = TransferState.failed;
      item.error = '$error';
      lastError = '$error';
    }
    notifyListeners();
  }

  Future<RemoteDirectoryListing> listDirectory(String path) =>
      _bridge.listDirectory(path);

  Future<void> pullFile(String path) => _bridge.pullFile(path);

  Future<void> rejectOffer(int transferId) async {
    final item = transfers[transferId];
    if (item == null) return;
    try {
      await _bridge.rejectFile(transferId);
    } catch (_) {
      // tek-shot offer zaten expire olmus olabilir — UI yine kullanicinin
      // reject kararini terminal gosterir.
    }
    item.state = TransferState.rejected;
    notifyListeners();
  }

  /// Tamamlananlari listeden temizler; aktif/bekleyen transferlere dokunmaz.
  void clearFinished() {
    transfers.removeWhere((_, item) => item.isTerminal);
    notifyListeners();
  }

  static String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');
    return parts.isEmpty ? path : parts.last;
  }
}
