import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/update_provider.dart';
import '../services/update_checker.dart';
import 'update_dialog.dart';

/// "Check for updates" card for Settings.
///
/// On Android it checks the GitHub releases feed for a newer
/// UniTrack APK (see [UpdateChecker]); on other platforms it renders
/// nothing — GitHub APKs cannot install there. [supportedOverride]
/// and [checker] exist so widget tests can drive the card on the
/// host, where [UpdateChecker.isSupported] is false.
class UpdateCard extends StatefulWidget {
  const UpdateCard({super.key, this.checker, this.supportedOverride});

  final UpdateChecker? checker;
  final bool? supportedOverride;

  @override
  State<UpdateCard> createState() => _UpdateCardState();
}

class _UpdateCardState extends State<UpdateCard> {
  bool _checking = false;
  String? _currentVersion;
  String? _statusMessage;

  UpdateChecker get _checker => widget.checker ?? UpdateChecker();

  bool get _supported =>
      widget.supportedOverride ?? UpdateChecker.isSupported;

  @override
  void initState() {
    super.initState();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    final version = await _checker.installedVersion();
    if (mounted) setState(() => _currentVersion = version);
  }

  Future<void> _checkNow() async {
    if (_checking) return;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _checking = true;
      _statusMessage = null;
    });
    final result = await _checker.check();
    await recordManualCheck();
    if (!mounted) return;
    setState(() => _checking = false);
    switch (result) {
      case UpdateAvailable():
        setState(() => _statusMessage = null);
        await showUpdateAvailableDialog(context, result);
      case UpdateUpToDate():
        setState(() => _statusMessage = l10n.upToDate);
      case UpdateCheckFailed(:final error):
        setState(
          () => _statusMessage = switch (error) {
            UpdateCheckError.rateLimited => l10n.updateRateLimited,
            UpdateCheckError.noApkAsset => l10n.updateNoApk,
            _ => l10n.updateCheckFailed,
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_supported) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final subtitle = _statusMessage ??
        (_currentVersion == null
            ? l10n.checkForUpdatesSubtitle
            : l10n.versionLabel(_currentVersion!));
    return Card(
      child: ListTile(
        leading: Icon(
          Icons.system_update_outlined,
          color: theme.colorScheme.primary,
        ),
        title: Text(l10n.checkForUpdates),
        subtitle: Text(subtitle),
        trailing: _checking
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            : FilledButton.tonal(
                onPressed: _checkNow,
                child: Text(l10n.checkNow),
              ),
        onTap: _checking ? null : _checkNow,
      ),
    );
  }
}
