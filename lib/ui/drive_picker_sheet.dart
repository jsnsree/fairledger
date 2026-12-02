import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../state/ledger_providers.dart';

/// Modal bottom sheet for joining a shared Google Drive group via an Invite
/// Code / `fairledger://join` URI or an authorized Google Drive Picker WebView.
class DrivePickerSheet extends ConsumerStatefulWidget {
  const DrivePickerSheet({
    super.key,
    this.initialInviteInput,
    this.pickerUrl,
    this.oauthAccessToken,
  });

  final String? initialInviteInput;
  final String? pickerUrl;
  final String? oauthAccessToken;

  @override
  ConsumerState<DrivePickerSheet> createState() => _DrivePickerSheetState();
}

class _DrivePickerSheetState extends ConsumerState<DrivePickerSheet> {
  late final TextEditingController _inputController;
  WebViewController? _webViewController;
  bool _showPicker = false;
  String? _pickerInitError;
  String? _errorMessage;
  bool _joining = false;

  @override
  void initState() {
    super.initState();
    _inputController = TextEditingController(
      text: widget.initialInviteInput ?? '',
    );
    if (widget.pickerUrl != null && widget.pickerUrl!.trim().isNotEmpty) {
      _initWebViewPicker(widget.pickerUrl!.trim());
    }
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  void _initWebViewPicker(String rawUrl) {
    try {
      final uri = Uri.parse(rawUrl);
      final headers = <String, String>{
        if (widget.oauthAccessToken != null &&
            widget.oauthAccessToken!.isNotEmpty)
          'Authorization': 'Bearer ${widget.oauthAccessToken}',
      };
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.unrestricted)
        ..addJavaScriptChannel(
          'FairLedgerPicker',
          onMessageReceived: (JavaScriptMessage message) {
            final selected = message.message.trim();
            if (selected.isNotEmpty && mounted) {
              setState(() {
                _inputController.text = selected;
                _showPicker = false;
                _errorMessage = null;
              });
            }
          },
        )
        ..setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (NavigationRequest request) {
              if (request.url.startsWith('fairledger://join')) {
                if (mounted) {
                  setState(() {
                    _inputController.text = request.url;
                    _showPicker = false;
                  });
                }
                return NavigationDecision.prevent;
              }
              return NavigationDecision.navigate;
            },
          ),
        )
        ..loadRequest(uri, headers: headers);

      setState(() {
        _webViewController = controller;
        _showPicker = true;
        _pickerInitError = null;
      });
    } catch (e) {
      setState(() {
        _webViewController = null;
        _showPicker = false;
        _pickerInitError =
            'Google Drive Picker WebView is unavailable on this device ($e). Paste an Invite Link or Drive Folder ID below.';
      });
    }
  }

  Future<void> _join() async {
    final raw = _inputController.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _errorMessage =
            'Paste a fairledger://join link, invite code, or Drive folder ID.';
      });
      return;
    }

    setState(() {
      _joining = true;
      _errorMessage = null;
    });

    try {
      final joined =
          await ref.read(ledgerProvider.notifier).joinSharedGroup(raw);
      if (mounted) {
        Navigator.of(context).pop(joined);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              joined != null
                  ? 'Joined "${joined.name}"'
                  : 'Authorized and synced shared group.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _joining = false;
          _errorMessage = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final hasPickerUrl =
        widget.pickerUrl != null && widget.pickerUrl!.trim().isNotEmpty;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Join Shared Group',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'FairLedger uses least-privilege drive.file access. Paste an invite link (fairledger://join...), JSON invite code, or shared Google Drive folder ID.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _inputController,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: 'Invite Link, Code, or Folder ID',
                hintText: 'fairledger://join?v=1&f=...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            if (hasPickerUrl)
              OutlinedButton.icon(
                onPressed: () {
                  if (_showPicker) {
                    setState(() => _showPicker = false);
                  } else {
                    _initWebViewPicker(widget.pickerUrl!.trim());
                  }
                },
                icon: const Icon(Icons.folder_open),
                label: Text(
                  _showPicker
                      ? 'Hide Google Drive Picker'
                      : 'Authorize via Google Drive Picker',
                ),
              ),
            if (_pickerInitError != null) ...[
              const SizedBox(height: 8),
              Text(
                _pickerInitError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
              ),
            ],
            if (_showPicker && _webViewController != null) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 300,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: WebViewWidget(controller: _webViewController!),
                ),
              ),
            ],
            if (_errorMessage != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _joining ? null : _join,
              icon: _joining
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.group_add),
              label: Text(_joining ? 'Joining...' : 'Join Group'),
            ),
          ],
        ),
      ),
    );
  }
}
