import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models.dart';
import '../state/ledger_providers.dart';

/// Full-screen pinch-to-zoom viewer for locally cached or Drive-backed receipts.
class ReceiptViewerScreen extends ConsumerStatefulWidget {
  const ReceiptViewerScreen({
    super.key,
    required this.expense,
    this.initialLocalPath,
  });

  final Expense expense;
  final String? initialLocalPath;

  @override
  ConsumerState<ReceiptViewerScreen> createState() =>
      _ReceiptViewerScreenState();
}

class _ReceiptViewerScreenState extends ConsumerState<ReceiptViewerScreen> {
  final TransformationController _transformationController =
      TransformationController();

  String? _localPath;
  bool _loading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _resolveReceipt();
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  Future<void> _resolveReceipt() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });

    final initial = widget.initialLocalPath?.trim();
    if (initial != null && initial.isNotEmpty) {
      final initialFile = File(initial);
      if (await initialFile.exists() && await initialFile.length() > 0) {
        if (!mounted) return;
        setState(() {
          _localPath = initial;
          _loading = false;
        });
        return;
      }
    }

    try {
      final downloadedPath = await ref
          .read(ledgerProvider.notifier)
          .downloadReceiptImage(widget.expense);
      if (!mounted) return;
      if (downloadedPath != null && downloadedPath.trim().isNotEmpty) {
        final file = File(downloadedPath);
        if (await file.exists() && await file.length() > 0) {
          if (!mounted) return;
          setState(() {
            _localPath = downloadedPath;
            _loading = false;
          });
          return;
        }
      }
      setState(() {
        _localPath = null;
        _loading = false;
        _errorMessage =
            'Receipt is unavailable offline. Connect to Google Drive and retry.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localPath = null;
        _loading = false;
        _errorMessage = 'Could not load receipt: $e';
      });
    }
  }

  String _receiptStatusText() {
    final driveId = widget.expense.receiptDriveFileId?.trim();
    if (driveId != null && driveId.isNotEmpty) {
      return 'Pinch to zoom • Stored in your Drive';
    }
    return 'Pinch to zoom • Pending Drive upload';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.expense.title.trim().isEmpty
                  ? 'Receipt'
                  : widget.expense.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              _receiptStatusText(),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          if (_localPath != null && !_loading)
            IconButton(
              tooltip: 'Reset zoom',
              icon: const Icon(Icons.zoom_out_map),
              onPressed: () {
                _transformationController.value = Matrix4.identity();
              },
            ),
        ],
      ),
      body: SafeArea(
        child: _buildBody(context),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Loading receipt...'),
          ],
        ),
      );
    }

    if (_errorMessage != null || _localPath == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.cloud_off_outlined,
                    size: 40,
                    color: scheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Receipt Unavailable',
                    style: textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _errorMessage ??
                        'Receipt is unavailable offline. Connect to Google Drive and retry.',
                    textAlign: TextAlign.center,
                    style: textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _resolveReceipt,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      width: double.infinity,
      height: double.infinity,
      color: scheme.surfaceContainerLowest,
      child: InteractiveViewer(
        transformationController: _transformationController,
        minScale: 0.8,
        maxScale: 5.0,
        child: Center(
          child: Image.file(
            File(_localPath!),
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => Padding(
              padding: const EdgeInsets.all(24),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.broken_image_outlined,
                        size: 40,
                        color: scheme.error,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Unable to display receipt image.',
                        style: textTheme.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _resolveReceipt,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
