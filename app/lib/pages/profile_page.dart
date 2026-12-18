import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/tokens.dart';
import '../feedback.dart';
import '../translation.dart';
import '../widgets/error_view.dart';
import 'login_page.dart';
import 'push_settings_page.dart';

/// Fixed list view to switch to when returning from Profile to the feed.
///
/// Starred/hidden are fixed views of the feed (server-side), not detail pages;
/// so we only carry the user's intent back and let `FeedPage` reuse `_selectPreset`.
enum ProfileAction { starred, hidden }

/// Profile: account, reading, reminders, sites, about.
///
/// These entries used to be crammed into the AppBar's `PopupMenuButton`;
/// now each is a real page with a description.
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  /// Keep in sync with `pubspec.yaml` version; no file reads (would need package_info_plus).
  static const version = '1.0.0';
  static const homepage = 'https://github.com/ZiChuanLan/freebie-radar';

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _busy = false;

  Future<void> _login() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const LoginPage()),
    );
    if (!mounted) return;
    // On successful login, go back to the list: login state is broadcast by AppState,
    // the list re-fetches on its own; staying here only confuses the user.
    if (ok == true) Navigator.of(context).pop();
  }

  Future<void> _logout() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    String? failure;
    try {
      await AppScope.read(context).logout();
    } on ApiFailure catch (error) {
      // Local session is cleared, just not confirmed by server: show the original
      // error, then go back to the list as a guest.
      failure = error.message;
    }
    if (!mounted) return;
    if (failure != null) showMessageOn(messenger, failure);
    navigator.pop();
  }

  Future<void> _openHomepage() async {
    if (!await openExternalUrl(ProfilePage.homepage)) {
      if (mounted) showMessage(context, 'No app can open this link:\n${ProfilePage.homepage}');
    }
  }

  Future<void> _openBaseUrl() async {
    final state = AppScope.read(context);
    final value = await BaseUrlDialog.show(context, state.baseUrl);
    if (value == null || !mounted) return;
    await state.changeBaseUrl(value);
  }

  Future<void> _openPushSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const PushSettingsPage()),
    );
  }

  Future<void> _openTranslationSettings() async {
    final tm = AppScope.read(context).translationManager;
    final result = await showDialog<TranslationSettingsResult>(
      context: context,
      builder: (context) => _TranslationSettingsDialog(tm: tm),
    );
    if (result != null && mounted) {
      if (result.enabled != tm.enabled) await tm.setEnabled(result.enabled);
      if (result.targetLanguage != tm.targetLanguage) await tm.setTargetLanguage(result.targetLanguage);
      if (result.provider != tm.provider) await tm.setProvider(result.provider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final state = AppScope.of(context);
    final loggedIn = state.isLoggedIn;

    return Scaffold(
      backgroundColor: colors.canvas,
      appBar: AppBar(title: const Text('Me')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.lg, AppSpace.xxl),
        children: [
          _account(colors, state),
          if (loggedIn) ...[
            const SizedBox(height: AppSpace.xl),
            _group(
              colors,
              'Reading',
              [
                _row(colors, icon: Icons.star_border, title: 'My stars', onTap: () => Navigator.of(context).pop(ProfileAction.starred)),
                _row(colors, icon: Icons.visibility_off_outlined, title: 'Hidden', onTap: () => Navigator.of(context).pop(ProfileAction.hidden)),
              ],
            ),
            const SizedBox(height: AppSpace.xl),
            _group(
              colors,
              'Reminders',
              [_reminderRow(colors, state)],
            ),
          ],
          const SizedBox(height: AppSpace.xl),
          _group(
            colors,
            'Site',
            [
              _row(
                colors,
                icon: Icons.dns_outlined,
                title: 'API Base URL',
                subtitle: _hostOf(state.baseUrl),
                onTap: _openBaseUrl,
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xl),
          _group(
            colors,
            'Translation',
            [
              _row(
                colors,
                icon: Icons.translate,
                title: 'Auto-translate news',
                subtitle: state.translationManager.enabled
                    ? 'Enabled (${state.translationManager.provider})'
                    : 'Disabled',
                onTap: _openTranslationSettings,
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xl),
          _group(
            colors,
            'About',
            [
              _row(
                colors,
                icon: Icons.tag,
                title: 'Version',
                trailing: Text(
                  ProfilePage.version,
                  style: AppType.micro.copyWith(color: colors.ink400, fontFeatures: AppType.tabular),
                ),
              ),
              _row(colors, icon: Icons.code, title: 'Project homepage', onTap: _openHomepage),
              _row(
                colors,
                icon: Icons.description_outlined,
                title: 'Open source license',
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Freebie Radar',
                  applicationVersion: ProfilePage.version,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Account block: when not logged in, show a "Login" exit; when logged in, show avatar initial + logout.
  Widget _account(AppColors colors, AppState state) {
    final user = state.user;
    if (user == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
        child: Row(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: colors.surfaceSubtle, shape: BoxShape.circle),
              child: Icon(Icons.person_outline, size: 24, color: colors.ink400),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Not signed in', style: AppType.screenTitle.copyWith(color: colors.ink950)),
                  const SizedBox(height: AppSpace.xs),
                  Text(
                    'Sign in to sync stars and read status across devices',
                    style: AppType.body.copyWith(color: colors.ink500),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.md),
            if (state.loginEnabled) FilledButton(onPressed: _busy ? null : _login, child: const Text('Sign in')),
          ],
        ),
      );
    }

    final name = user.displayName;
    final initial = name.isEmpty ? '?' : name.characters.first;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xl, bottom: AppSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: colors.accentSoft, shape: BoxShape.circle),
                child: Text(initial, style: AppType.itemTitle.copyWith(color: colors.accent)),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppType.screenTitle.copyWith(color: colors.ink950)),
                    const SizedBox(height: AppSpace.xs),
                    Text('Signed in', style: AppType.meta.copyWith(color: colors.ink500)),
                  ],
                ),
              ),
            ],
          ),
          TextButton(
            onPressed: _busy ? null : _logout,
            style: TextButton.styleFrom(foregroundColor: colors.alert, padding: EdgeInsets.zero),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
  }

  /// The reminder switch reads `pushAlertsEnabled`; this preference bit is written back to false
  /// by AppState itself when "notification permission is denied / foreground service won't start"
  /// (see `_syncPushAlerts`) — so the existing field can only distinguish
  /// "on" vs "off". The third state (on but denied by system) has no independent readable field
  /// in AppState; to display it, AppState would have to expose the `PushNotificationHost` state.
  /// We don't change business logic here, so we just document "why it closes itself".
  Widget _reminderRow(AppColors colors, AppState state) {
    final on = state.pushAlertsEnabled;
    return _row(
      colors,
      icon: Icons.notifications_none,
      title: 'New item reminders',
      subtitle: on
          ? 'On: keeps a background connection and sends a system notification when new items appear'
          : 'Off. When system notifications are denied the switch reverts to off; allow notifications in system settings',
      onTap: _openPushSettings,
      trailing: Switch(
        value: on,
        onChanged: (value) => state.setPushAlertsEnabled(value),
      ),
    );
  }

  /// Group name + a "surface card + 1px row divider" container. Zero shadow for static panels.
  Widget _group(AppColors colors, String title, List<Widget> rows) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: AppSpace.xs, bottom: AppSpace.sm),
          child: Text(title, style: AppType.micro.copyWith(color: colors.ink400, letterSpacing: 0.4)),
        ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: AppRadius.lgAll,
            border: Border.all(color: colors.line),
          ),
          child: Column(
            children: [
              for (var index = 0; index < rows.length; index += 1) ...[
                if (index > 0) Divider(height: 1, thickness: 1, indent: AppSpace.lg, color: colors.line),
                rows[index],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(
    AppColors colors, {
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final showChevron = onTap != null && trailing == null;
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 56,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Row(
            children: [
              Icon(icon, size: 20, color: colors.ink600),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: AppType.rowLabel.copyWith(color: colors.ink950)),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.meta.copyWith(color: colors.ink400),
                        ),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: AppSpace.sm), trailing],
              if (showChevron) ...[
                const SizedBox(width: AppSpace.xs),
                Icon(Icons.chevron_right, size: 18, color: colors.ink400),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Just the host (with non-default port): squeezing the whole URL into two lines is harder to read than a one-line host.
  String _hostOf(String baseUrl) {
    final uri = Uri.tryParse(baseUrl);
    final host = uri?.host ?? '';
    if (host.isEmpty) return baseUrl;
    return uri!.hasPort ? '$host:${uri.port}' : host;
  }
}

/// Translation settings dialog result.
class TranslationSettingsResult {
  const TranslationSettingsResult({
    required this.enabled,
    required this.targetLanguage,
    required this.provider,
  });

  final bool enabled;
  final String targetLanguage;
  final String provider;
}

/// Translation settings dialog.
class _TranslationSettingsDialog extends StatefulWidget {
  const _TranslationSettingsDialog({required this.tm});

  final TranslationManager tm;

  @override
  State<_TranslationSettingsDialog> createState() => _TranslationSettingsDialogState();
}

class _TranslationSettingsDialogState extends State<_TranslationSettingsDialog> {
  late bool _enabled;
  late String _targetLanguage;
  late String _provider;

  static const _languages = {
    'en': 'English',
    'zh': 'Chinese (Simplified)',
    'ja': 'Japanese',
    'ko': 'Korean',
    'fr': 'French',
    'de': 'German',
    'es': 'Spanish',
    'ru': 'Russian',
  };

  static const _providers = {
    'none': 'Disabled',
    'google': 'Google Translate (free)',
    'libre': 'LibreTranslate',
  };

  @override
  void initState() {
    super.initState();
    _enabled = widget.tm.enabled;
    _targetLanguage = widget.tm.targetLanguage;
    _provider = widget.tm.provider;
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return AlertDialog(
      title: const Text('Auto-translate Settings'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              title: const Text('Enable auto-translate'),
              subtitle: const Text('Translate news content to your preferred language'),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
            const SizedBox(height: 16),
            if (_enabled) ...[
              DropdownButtonFormField<String>(
                initialValue: _targetLanguage,
                decoration: const InputDecoration(labelText: 'Target language'),
                items: _languages.entries.map((e) => DropdownMenuItem(
                  value: e.key,
                  child: Text(e.value),
                )).toList(),
                onChanged: (v) => setState(() => _targetLanguage = v ?? 'en'),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _provider,
                decoration: const InputDecoration(labelText: 'Translation provider'),
                items: _providers.entries.map((e) => DropdownMenuItem(
                  value: e.key,
                  child: Text(e.value),
                )).toList(),
                onChanged: (v) => setState(() => _provider = v ?? 'none'),
              ),
              const SizedBox(height: 8),
              Text(
                'Google Translate uses the free unofficial endpoint. '
                'LibreTranslate requires a self-hosted or public instance URL.',
                style: AppType.meta.copyWith(color: colors.ink500),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(TranslationSettingsResult(
            enabled: _enabled,
            targetLanguage: _targetLanguage,
            provider: _provider,
          )),
          child: const Text('Save'),
        ),
      ],
    );
  }
}

