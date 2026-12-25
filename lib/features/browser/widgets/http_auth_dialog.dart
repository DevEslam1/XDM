import 'package:material_ui/material_ui.dart';

import '../../../core/app_theme.dart';
import '../../../core/utils/localization.dart';

/// User-entered HTTP Basic/Digest authentication credentials.
class HttpAuthCredentials {
  final String username;
  final String password;
  final bool rememberForSession;

  const HttpAuthCredentials({
    required this.username,
    required this.password,
    this.rememberForSession = false,
  });
}

/// Modal dialog for HTTP Basic / Digest authentication challenges
/// (`onReceivedHttpAuthRequest`).
class HttpAuthDialog extends StatefulWidget {
  final String host;
  final String? realm;
  final int? port;
  final bool isIncognito;
  final bool isDarkMode;
  final int previousFailureCount;

  const HttpAuthDialog({
    super.key,
    required this.host,
    this.realm,
    this.port,
    required this.isIncognito,
    required this.isDarkMode,
    this.previousFailureCount = 0,
  });

  static Future<HttpAuthCredentials?> show(
    BuildContext context, {
    required String host,
    String? realm,
    int? port,
    required bool isIncognito,
    required bool isDarkMode,
    int previousFailureCount = 0,
  }) {
    return showDialog<HttpAuthCredentials>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => HttpAuthDialog(
        host: host,
        realm: realm,
        port: port,
        isIncognito: isIncognito,
        isDarkMode: isDarkMode,
        previousFailureCount: previousFailureCount,
      ),
    );
  }

  @override
  State<HttpAuthDialog> createState() => _HttpAuthDialogState();
}

class _HttpAuthDialogState extends State<HttpAuthDialog> {
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passController = TextEditingController();
  bool _obscurePassword = true;
  bool _rememberForSession = false;

  @override
  void dispose() {
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(
      HttpAuthCredentials(
        username: _userController.text,
        password: _passController.text,
        rememberForSession: !widget.isIncognito && _rememberForSession,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDarkMode;
    final isRtl = L10n.isRtl(context);
    final accent = isDark ? AppTheme.neonBlue : AppTheme.lightNeonBlue;
    final red = isDark ? AppTheme.neonRed : AppTheme.lightNeonRed;
    final textPrimary = AppTheme.textPrimaryOf(isDark);
    final textSecondary = AppTheme.textSecondaryOf(isDark);
    final hostLabel = (widget.port != null && widget.port! > 0)
        ? '${widget.host}:${widget.port}'
        : widget.host;

    return AlertDialog(
      backgroundColor: isDark ? AppTheme.surface : AppTheme.lightSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Row(
        children: [
          Icon(Icons.lock_person_rounded, color: accent, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              isRtl ? 'تسجيل الدخول مطلوب' : 'Sign in required',
              style: TextStyle(
                color: textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              isRtl
                  ? 'الموقع "$hostLabel" يطلب اسم المستخدم وكلمة المرور.'
                  : 'The site "$hostLabel" requires a username and password.',
              style: TextStyle(color: textSecondary, fontSize: 13, height: 1.4),
            ),
            if (widget.realm != null && widget.realm!.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                isRtl
                    ? 'النطاق: ${widget.realm}'
                    : 'Realm: ${widget.realm}',
                style: TextStyle(
                  color: textSecondary,
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
            if (widget.previousFailureCount > 0) ...[
              const SizedBox(height: 8),
              Text(
                isRtl
                    ? 'بيانات الدخول غير صحيحة، حاول مرة أخرى.'
                    : 'Incorrect credentials, please try again.',
                style: TextStyle(
                  color: red,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: _userController,
              autofocus: true,
              textInputAction: TextInputAction.next,
              style: TextStyle(color: textPrimary, fontSize: 14),
              decoration: InputDecoration(
                labelText: isRtl ? 'اسم المستخدم' : 'Username',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passController,
              obscureText: _obscurePassword,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              style: TextStyle(color: textPrimary, fontSize: 14),
              decoration: InputDecoration(
                labelText: isRtl ? 'كلمة المرور' : 'Password',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            if (!widget.isIncognito) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: _rememberForSession,
                activeColor: accent,
                onChanged: (v) =>
                    setState(() => _rememberForSession = v ?? false),
                title: Text(
                  isRtl ? 'تذكر لهذه الجلسة' : 'Remember for this session',
                  style: TextStyle(color: textSecondary, fontSize: 12),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(isRtl ? 'إلغاء' : 'Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: AppTheme.inkOn(accent),
          ),
          child: Text(isRtl ? 'تسجيل الدخول' : 'Sign in'),
        ),
      ],
    );
  }
}
