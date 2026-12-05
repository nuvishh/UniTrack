import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:ota_update/ota_update.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../services/update_checker.dart';

/// "Update available" dialog + APK download flow, shared by the
/// Settings "Check for updates" row and the once-a-day automatic
/// check on the home screen.
///
/// The update is always optional — the dialog only ever offers
/// "Download & install" or "Later". Downloading runs through
/// [OtaUpdate]: it fetches the APK into internal storage (with
/// progress) and then fires the standard Android install prompt.
/// The app itself is a regular sideloaded app, so the install prompt
/// is the normal one — no silent install, no PackageInstaller mode.
Future<void> showUpdateAvailableDialog(
  BuildContext context,
  UpdateAvailable update,
) async {
  final l10n = AppLocalizations.of(context);
  final notes = update.releaseNotes.trim();
  final showNotes = notes.isNotEmpty;
  final download = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.updateAvailableTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.updateAvailableMessage(
                update.latestVersion,
                update.currentVersion,
              ),
            ),
            if (showNotes) ...[
              const SizedBox(height: 12),
              Text(
                l10n.releaseNotes,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                notes.length > 600 ? '${notes.substring(0, 600)}…' : notes,
              ),
            ],
            const SizedBox(height: 12),
            InkWell(
              onTap: () => unawaited(
                launchUrl(
                  Uri.parse(update.releaseUrl),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              child: Text(
                l10n.viewRelease,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.later),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.downloadAndInstall),
        ),
      ],
    ),
  );
  if (download != true || !context.mounted) return;
  await startUpdateDownload(context, update);
}

/// Downloads the release APK with a progress dialog, then lets the
/// system install prompt take over. Errors and the missing
/// "install unknown apps" permission are reported in plain words.
Future<void> startUpdateDownload(
  BuildContext context,
  UpdateAvailable update,
) async {
  final l10n = AppLocalizations.of(context);
  final outcome = await showDialog<_DownloadOutcome>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _DownloadProgressDialog(
      apkUrl: update.apkUrl,
      fileName: 'UniTrack.${update.latestVersion}.apk',
    ),
  );
  if (!context.mounted) return;
  switch (outcome) {
    case _DownloadOutcome.done:
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.updateInstalled)));
    case _DownloadOutcome.permissionDenied:
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.updatePermissionTitle),
          content: Text(l10n.updatePermissionMessage),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(l10n.ok),
            ),
          ],
        ),
      );
    case _DownloadOutcome.downloadError:
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.updateDownloadFailed)));
    case _DownloadOutcome.installError:
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.updateInstallFailed)));
    case _DownloadOutcome.checksumError:
    case _DownloadOutcome.alreadyRunning:
    case _DownloadOutcome.internalError:
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.updateDownloadFailed)));
    case _DownloadOutcome.canceled:
    case null:
      break;
  }
}

enum _DownloadOutcome {
  done,
  canceled,
  permissionDenied,
  downloadError,
  installError,
  checksumError,
  alreadyRunning,
  internalError,
}

/// Progress dialog that owns the [OtaUpdate] stream: it subscribes
/// in [initState], rebuilds on progress events, and pops itself with
/// the outcome on any terminal event (or when the user cancels).
class _DownloadProgressDialog extends StatefulWidget {
  const _DownloadProgressDialog({required this.apkUrl, required this.fileName});

  final String apkUrl;
  final String fileName;

  @override
  State<_DownloadProgressDialog> createState() =>
      _DownloadProgressDialogState();
}

class _DownloadProgressDialogState extends State<_DownloadProgressDialog> {
  StreamSubscription<OtaEvent>? _subscription;
  int _progress = 0;
  bool _installing = false;
  bool _failedToStart = false;

  @override
  void initState() {
    super.initState();
    try {
      final events = OtaUpdate().execute(
        widget.apkUrl,
        destinationFilename: widget.fileName,
      );
      _subscription = events.listen(_onEvent);
    } on OtaUpdateException {
      _failedToStart = true;
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  void _onEvent(OtaEvent event) {
    if (!mounted) return;
    switch (event.status) {
      case OtaStatus.DOWNLOADING:
        setState(() {
          _progress = int.tryParse(event.value ?? '') ?? 0;
        });
      case OtaStatus.INSTALLING:
        setState(() => _installing = true);
      case OtaStatus.INSTALLATION_DONE:
        Navigator.of(context).pop(_DownloadOutcome.done);
      case OtaStatus.CANCELED:
        Navigator.of(context).pop(_DownloadOutcome.canceled);
      case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.permissionDenied);
      case OtaStatus.DOWNLOAD_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.downloadError);
      case OtaStatus.INSTALLATION_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.installError);
      case OtaStatus.CHECKSUM_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.checksumError);
      case OtaStatus.ALREADY_RUNNING_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.alreadyRunning);
      case OtaStatus.INTERNAL_ERROR:
        Navigator.of(context).pop(_DownloadOutcome.internalError);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_failedToStart) {
      // Invalid filename can only happen with a bad asset name —
      // close at once and let the caller report the failure.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(_DownloadOutcome.downloadError);
      });
    }
    return AlertDialog(
      title: Text(
        _installing ? l10n.installingUpdate : l10n.downloadingUpdate,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: _installing ? null : _progress / 100),
          const SizedBox(height: 12),
          Text(
            _installing
                ? l10n.installingUpdate
                : l10n.downloadingPercent(_progress),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await OtaUpdate().cancel();
          },
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}
