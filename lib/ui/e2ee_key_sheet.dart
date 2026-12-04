import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../state/ledger_providers.dart';

/// Modes supported by [E2eeKeySheet].
enum E2eeKeySheetMode {
  showShareQr,
  importKey,
}

/// Modal bottom sheet for displaying/copying an E2EE group key QR code or
/// importing/scanning a `fairledger://key?...` URI or raw secret (`FEAT-P3-03`).
class E2eeKeySheet extends ConsumerStatefulWidget {
  const E2eeKeySheet({
    super.key,
    required this.mode,
    this.groupId,
    this.groupName,
    this.shareUri,
    this.initialPayload,
  });

  final E2eeKeySheetMode mode;
  final String? groupId;
  final String? groupName;
  final String? shareUri;
  final String? initialPayload;

  @override
  ConsumerState<E2eeKeySheet> createState() => _E2eeKeySheetState();
}

class _E2eeKeySheetState extends ConsumerState<E2eeKeySheet> {
  static const String _zeroKnowledgeNotice =
      'Zero-knowledge encryption: FairLedger has no servers and cannot recover lost group keys.';
  static const String _shareInstruction =
      'Encrypted on your device before Drive upload. Share the QR key directly with group members.';

  late final TextEditingController _payloadController;
  String? _resolvedShareUri;
  bool _loadingShareUri = false;
  bool _showScanner = false;
  bool _importing = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _payloadController = TextEditingController(
      text: widget.initialPayload ?? '',
    );
    if (widget.mode == E2eeKeySheetMode.showShareQr) {
      final provided = widget.shareUri?.trim();
      if (provided != null && provided.isNotEmpty) {
        _resolvedShareUri = provided;
      } else if (widget.groupId != null && widget.groupId!.trim().isNotEmpty) {
        _loadShareUri(widget.groupId!.trim());
      } else {
        _errorMessage = 'Missing group ID for encryption key.';
      }
    }
  }

  @override
  void dispose() {
    _payloadController.dispose();
    super.dispose();
  }

  Future<void> _loadShareUri(String groupId) async {
    setState(() {
      _loadingShareUri = true;
      _errorMessage = null;
    });
    try {
      final uri = await ref
          .read(ledgerProvider.notifier)
          .getGroupKeyShareUri(groupId);
      if (!mounted) return;
      setState(() {
        _resolvedShareUri = uri;
        _loadingShareUri = false;
        if (uri == null || uri.isEmpty) {
          _errorMessage =
              'No encryption key is stored on this device for this group.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingShareUri = false;
        _errorMessage = e.toString();
      });
    }
  }

  void _handleBarcodeCapture(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw != null && raw.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _payloadController.text = raw;
          _showScanner = false;
          _errorMessage = null;
        });
        return;
      }
    }
  }

  Future<void> _copyShareUri(String uri) async {
    await Clipboard.setData(ClipboardData(text: uri));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Key link copied')),
    );
  }

  Future<void> _importKey() async {
    if (_importing) return;
    setState(() {
      _importing = true;
      _errorMessage = null;
    });

    try {
      await ref.read(ledgerProvider.notifier).importGroupEncryptionKey(
            payload: _payloadController.text,
            expectedGroupId: widget.groupId,
          );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Group encryption key imported')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _errorMessage = e is FormatException ? e.message : e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  widget.mode == E2eeKeySheetMode.showShareQr
                      ? Icons.qr_code_2
                      : Icons.vpn_key_outlined,
                  color: scheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.mode == E2eeKeySheetMode.showShareQr
                            ? 'Group Encryption Key'
                            : 'Import Group Encryption Key',
                        style: theme.textTheme.titleLarge,
                      ),
                      if (widget.groupName != null &&
                          widget.groupName!.trim().isNotEmpty)
                        Text(
                          widget.groupName!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Card(
              color: scheme.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _zeroKnowledgeNotice,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (widget.mode == E2eeKeySheetMode.showShareQr) ...[
                      const SizedBox(height: 6),
                      Text(
                        _shareInstruction,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (widget.mode == E2eeKeySheetMode.showShareQr)
              _buildShareMode(context)
            else
              _buildImportMode(context),
          ],
        ),
      ),
    );
  }

  Widget _buildShareMode(BuildContext context) {
    final theme = Theme.of(context);
    final shareUri = _resolvedShareUri;

    if (_loadingShareUri) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (shareUri == null || shareUri.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_errorMessage != null)
            Text(
              _errorMessage!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Done'),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: QrImageView(
              data: shareUri,
              version: QrVersions.auto,
              size: 220,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 12),
        SelectableText(
          shareUri,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _copyShareUri(shareUri),
                icon: const Icon(Icons.copy),
                label: const Text('Copy Key Link'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Done'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildImportMode(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: _importing
              ? null
              : () => setState(() => _showScanner = !_showScanner),
          icon: Icon(_showScanner ? Icons.close : Icons.qr_code_scanner),
          label: Text(
            _showScanner ? 'Hide Camera Scanner' : 'Scan QR with Camera',
          ),
        ),
        if (_showScanner) ...[
          const SizedBox(height: 12),
          SizedBox(
            height: 220,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: MobileScanner(
                onDetect: _handleBarcodeCapture,
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          controller: _payloadController,
          enabled: !_importing,
          maxLines: 3,
          minLines: 1,
          onChanged: (_) {
            if (_errorMessage != null) {
              setState(() => _errorMessage = null);
            }
          },
          decoration: InputDecoration(
            labelText: 'Group Encryption Key URI or Secret',
            hintText: 'fairledger://key?g=...&k=...',
            border: const OutlineInputBorder(),
            errorText: _errorMessage,
          ),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _importing ? null : _importKey,
          icon: const Icon(Icons.vpn_key_outlined),
          label: Text(_importing ? 'Importing...' : 'Import Key'),
        ),
      ],
    );
  }
}
