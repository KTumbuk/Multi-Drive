import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../application/auth_controller.dart';
import '../domain/auth_validators.dart';
import 'widgets/auth_card_layout.dart';

/// Desktop Login screen (`#layar-1`) for Multi Drive (Bahasa Indonesia).
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    required this.controller,
    required this.onNavigateToRegister,
    super.key,
  });

  final AuthController controller;
  final VoidCallback onNavigateToRegister;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();

  bool _obscurePassword = true;
  bool _rememberMe = true;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (widget.controller.isSubmitting) {
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    await widget.controller.login(
      email: _emailController.text,
      password: _passwordController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final isBusy = widget.controller.isSubmitting;
        return AuthCardLayout(
          title: 'Masuk ke Multi Drive',
          subtitle: 'Kelola semua drive dalam satu aplikasi',
          banner: widget.controller.banner,
          onDismissBanner: widget.controller.clearBanner,
          formChild: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Email',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                TextFormField(
                  key: const Key('login_email_field'),
                  controller: _emailController,
                  focusNode: _emailFocus,
                  enabled: !isBusy,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.email],
                  decoration: const InputDecoration(
                    hintText: 'nama@email.com',
                    isDense: true,
                  ),
                  validator: AuthValidators.validateEmail,
                  onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                ),
                const SizedBox(height: 14),
                Text(
                  'Password',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                TextFormField(
                  key: const Key('login_password_field'),
                  controller: _passwordController,
                  focusNode: _passwordFocus,
                  enabled: !isBusy,
                  obscureText: _obscurePassword,
                  textInputAction: TextInputAction.done,
                  autofillHints: const [AutofillHints.password],
                  decoration: InputDecoration(
                    hintText: 'Masukkan kata sandi Anda',
                    isDense: true,
                    suffixIcon: IconButton(
                      key: const Key('login_toggle_password_visibility'),
                      tooltip: _obscurePassword
                          ? 'Tampilkan kata sandi'
                          : 'Sembunyikan kata sandi',
                      onPressed: isBusy
                          ? null
                          : () => setState(
                                () => _obscurePassword = !_obscurePassword,
                              ),
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                    ),
                  ),
                  validator: AuthValidators.validateLoginPassword,
                  onFieldSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 10),
                InkWell(
                  onTap: isBusy
                      ? null
                      : () => setState(() => _rememberMe = !_rememberMe),
                  borderRadius: BorderRadius.circular(4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: Checkbox(
                          value: _rememberMe,
                          onChanged: isBusy
                              ? null
                              : (v) => setState(() => _rememberMe = v ?? true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Ingat saya',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 42,
                  child: FilledButton(
                    key: const Key('login_submit_button'),
                    onPressed: isBusy ? null : _submit,
                    child: isBusy
                        ? const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(width: 10),
                              Text('Memproses...'),
                            ],
                          )
                        : const Text('Masuk'),
                  ),
                ),
              ],
            ),
          ),
          footerChild: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'Belum punya akun?',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textMuted,
                ),
              ),
              TextButton(
                key: const Key('go_to_register_button'),
                onPressed: isBusy
                    ? null
                    : () {
                        widget.controller.clearBanner();
                        widget.onNavigateToRegister();
                      },
                child: const Text('Daftar'),
              ),
            ],
          ),
        );
      },
    );
  }
}
