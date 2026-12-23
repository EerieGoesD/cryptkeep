import 'package:flutter/material.dart';
import 'package:flutter_autofill_service/flutter_autofill_service.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app.dart';
import '../../providers/app_state.dart';
import '../../services/access_service.dart';
import '../../services/app_settings_service.dart';
import '../../services/biometric_service.dart';
import '../../services/migration_service.dart';
import '../../services/store.dart';
import '../../services/vault_cache_service.dart';
import '../../widgets/app_version_footer.dart';
import '../auth/login_screen.dart';
import 'faq_screen.dart';
import 'mfa_setup_screen.dart';
import 'premium_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _deleting = false;
  bool _biometricAvailable = false;
  bool _biometricEnabled = false;
  AutofillServiceStatus? _autofillStatus;

  @override
  void initState() {
    super.initState();
    _loadBiometric();
    _loadAutofill();
    _loadSiteIcons();
  }

  Future<void> _loadAutofill() async {
    try {
      final status = await AutofillService().status;
      if (!mounted) return;
      setState(() => _autofillStatus = status);
    } catch (_) {
      // Not supported on this platform/device; the tile stays hidden.
    }
  }

  Future<void> _toggleAutofill() async {
    if (_autofillStatus == AutofillServiceStatus.enabled) {
      await AutofillService().disableAutofillServices();
    } else {
      await AutofillService().requestSetAutofillService();
    }
    await _loadAutofill();
  }

  Future<void> _loadBiometric() async {
    final email = supabase.auth.currentUser?.email ?? '';
    final available = await BiometricService.isAvailable();
    final enabled = available && await BiometricService.isEnabledFor(email);
    if (!mounted) return;
    setState(() {
      _biometricAvailable = available;
      _biometricEnabled = enabled;
    });
  }

  bool _siteIcons = false;

  Future<void> _loadSiteIcons() async {
    final enabled = await AppSettingsService.siteIconsEnabled();
    if (mounted) setState(() => _siteIcons = enabled);
  }

  Future<void> _toggleSiteIcons(bool value) async {
    await AppSettingsService.setSiteIconsEnabled(value);
    if (!mounted) return;
    setState(() => _siteIcons = value);
  }

  Future<void> _toggleBiometric(bool value) async {
    final email = supabase.auth.currentUser?.email ?? '';
    final appState = context.read<AppState>();
    if (value) {
      if (!appState.isUnlocked) return;
      await BiometricService.enable(email, appState.encryptionKey);
    } else {
      await BiometricService.disable();
    }
    if (!mounted) return;
    setState(() => _biometricEnabled = value);
  }

  Future<void> _signOut() async {
    await BiometricService.disable();
    await VaultCacheService.clear();
    await supabase.auth.signOut();
    if (!mounted) return;
    context.read<AppState>().lock();
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (_) => false,
    );
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('Delete Account'),
        content: const Text(
          'This will permanently delete your account and all vault data. '
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final controller = TextEditingController();
    final finalConfirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('Are you sure?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Enter your master password to confirm.'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              decoration: const InputDecoration(hintText: 'Master password'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () async {
              final key =
                  await MigrationService.getKeyAsync(controller.text);
              if (!ctx.mounted) return;
              if (MigrationService.verifyPassword(key)) {
                Navigator.pop(ctx, true);
              } else {
                ScaffoldMessenger.of(ctx).showSnackBar(
                  const SnackBar(content: Text('Incorrect master password')),
                );
              }
            },
            child: const Text('Delete my account',
                style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    controller.dispose();
    if (finalConfirmed != true || !mounted) return;

    setState(() => _deleting = true);
    try {
      await supabase.rpc('delete_own_account');
      await BiometricService.disable();
      await VaultCacheService.clear();

      if (!mounted) return;
      context.read<AppState>().lock();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (_) => false,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _deleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to delete account. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = supabase.auth.currentUser?.email ?? '';

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: _deleting
          ? const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('Deleting account...'),
                ],
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text(
                  'ACCOUNT',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF94A3B8),
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 8),
                _tile(
                  icon: Icons.email_outlined,
                  title: 'Email',
                  subtitle: email,
                ),
                _tile(
                  icon: Icons.logout,
                  title: 'Sign out',
                  onTap: _signOut,
                ),
                if (Store.current != Store.none) ...[
                  const SizedBox(height: 28),
                  const Text(
                    'SUBSCRIPTION',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFFFFD700),
                      letterSpacing: 1,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _tile(
                    icon: Icons.workspace_premium,
                    title: 'CryptKeep Pro',
                    subtitle: AccessService.instance.subscribed
                        ? 'Manage your subscription'
                        : 'Subscribe to CryptKeep',
                    titleColor: const Color(0xFFFFD700),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const PremiumScreen()),
                    ),
                  ),
                ],
                const SizedBox(height: 28),
                const Text(
                  'SECURITY',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF94A3B8),
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 8),
                _tile(
                  icon: Icons.security,
                  title: 'Two-Factor Authentication',
                  subtitle: 'Authenticator app (TOTP)',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const MfaSetupScreen()),
                  ),
                ),
                if (_biometricAvailable)
                  Container(
                    margin: const EdgeInsets.only(bottom: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A1A2E),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: ListTile(
                      leading: const Icon(Icons.fingerprint,
                          color: Color(0xFF8B5CF6), size: 22),
                      title: const Text('Unlock with Biometrics',
                          style: TextStyle(
                              fontWeight: FontWeight.w500, fontSize: 14)),
                      subtitle: const Text(
                          'Use fingerprint or face to unlock the vault',
                          style:
                              TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
                      trailing: Switch(
                        value: _biometricEnabled,
                        onChanged: _toggleBiometric,
                      ),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                if (_autofillStatus != null &&
                    _autofillStatus != AutofillServiceStatus.unsupported)
                  _tile(
                    icon: Icons.password_outlined,
                    title: 'Autofill Service',
                    subtitle: _autofillStatus == AutofillServiceStatus.enabled
                        ? 'On - fill passwords in other apps'
                        : 'Off - tap to fill passwords in other apps',
                    onTap: _toggleAutofill,
                  ),
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1A2E),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: ListTile(
                    leading: const Icon(Icons.image_outlined,
                        color: Color(0xFF8B5CF6), size: 22),
                    title: const Text('Website Icons',
                        style: TextStyle(
                            fontWeight: FontWeight.w500, fontSize: 14)),
                    // Say the cost plainly. Someone choosing a zero-knowledge
                    // password manager deserves to know what turning this on
                    // gives away, rather than find out later.
                    subtitle: const Text(
                        'Show site logos instead of letters. Icons load from '
                        'Google, so Google can see which sites you have '
                        'accounts with.',
                        style:
                            TextStyle(color: Color(0xFF94A3B8), fontSize: 12)),
                    isThreeLine: true,
                    trailing: Switch(
                      value: _siteIcons,
                      onChanged: _toggleSiteIcons,
                    ),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 28),
                const Text(
                  'SUPPORT',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF94A3B8),
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 8),
                _tile(
                  icon: Icons.help_outline,
                  title: 'FAQ & About',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const FaqScreen()),
                  ),
                ),
                _tile(
                  icon: Icons.privacy_tip_outlined,
                  title: 'Privacy Policy',
                  onTap: () => launchUrl(
                    Uri.parse('https://eeriegoesd.com/privacy-policy/cryptkeep/'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                _tile(
                  icon: Icons.bug_report_outlined,
                  title: 'Report Issue',
                  onTap: () => launchUrl(
                    Uri.parse('https://support.eeriegoesd.com/report-issue/cryptkeep'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                _tile(
                  icon: Icons.lightbulb_outline,
                  title: 'Feature Request',
                  onTap: () => launchUrl(
                    Uri.parse('https://support.eeriegoesd.com/suggest-feature/cryptkeep'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                _tile(
                  icon: Icons.feedback_outlined,
                  title: 'Discussions',
                  onTap: () => launchUrl(
                    Uri.parse('https://support.eeriegoesd.com/community/cryptkeep'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                const SizedBox(height: 28),
                const Text(
                  'DANGER ZONE',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.redAccent,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 8),
                _tile(
                  icon: Icons.delete_forever,
                  title: 'Delete account',
                  subtitle: 'Permanently delete all data',
                  titleColor: Colors.redAccent,
                  onTap: _deleteAccount,
                ),
                const SizedBox(height: 40),
                const AppVersionFooter(),
              ],
            ),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    String? subtitle,
    Color? titleColor,
    VoidCallback? onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A2E),
        borderRadius: BorderRadius.circular(10),
      ),
      child: ListTile(
        leading: Icon(icon, color: titleColor ?? const Color(0xFF8B5CF6), size: 22),
        title: Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w500,
            fontSize: 14,
            color: titleColor,
          ),
        ),
        subtitle: subtitle != null
            ? Text(subtitle,
                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12))
            : null,
        trailing: onTap != null
            ? const Icon(Icons.chevron_right, color: Color(0xFF94A3B8), size: 20)
            : null,
        onTap: onTap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}
