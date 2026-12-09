import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../application/auth_controller.dart';
import '../domain/auth_validators.dart';
import 'widgets/auth_card_layout.dart';

/// Desktop Registration screen (`#layar-2`) for Multi Drive (Bahasa Indonesia).
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({
    required this.controller,
    required this.onNavigateToLogin,
    super.key,
  });

  final AuthController controller;
  final VoidCallback onNavigateToLogin;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  final _namaController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  final _namaFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();

  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;

  @override
  void dispose() {
    _namaController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _namaFocus.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (widget.controller.isSubmitting) {
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    await widget.controller.register(
      nama: _namaController.text,
      email: _emailController.text,
      password: _passwordController.text,
      konfirmasiPassword: _confirmPasswordController.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final isBusy = widget.controller.isSubmitting;
        return AuthCardLayout(
          showBrandTitle: false,
          title: 'Daftar Akun Multi Drive',
          subtitle:
              'Buat akun Multi Drive baru untuk menghubungkan Google Drive, OneDrive, dan Dropbox.',
          banner: widget.controller.banner,
          onDismissBanner: widget.controller.clearBanner,
          formChild: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Nama lengkap',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                TextFormField(
                  key: const Key('register_nama_field'),
                  controller: _namaController,
                  focusNode: _namaFocus,
                  enabled: !isBusy,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.name],
                  decoration: const InputDecoration(
                    hintText: 'Masukkan nama lengkap Anda',
                    isDense: true,
                  ),
                  validator: AuthValidators.validateNama,
                  onFieldSubmitted: (_) => _emailFocus.requestFocus(),
                ),
                const SizedBox(height: 12),
                Text(
                  'Email',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                TextFormField(
                  key: const Key('register_email_field'),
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
                const SizedBox(height: 12),
                Text(
                  'Password',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                TextFormField(
                  key: const Key('register_password_field'),
                  controller: _passwordController,
                  focusNode: _passwordFocus,
                  enabled: !isBusy,
                  obscureText: _obscurePassword,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: InputDecoration(
                    hintText: 'Minimal 8 karakter',
                    isDense: true,
                    suffixIcon: IconButton(
                      key: const Key('register_toggle_password_visibility'),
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
                  validator: AuthValidators.validateRegistrationPassword,
                  onFieldSubmitted: (_) => _confirmFocus.requestFocus(),
                ),
                const SizedBox(height: 12),
                Text(
                  'Konfirmasi password',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                TextFormField(
                  key: const Key('register_confirm_password_field'),
                  controller: _confirmPasswordController,
                  focusNode: _confirmFocus,
                  enabled: !isBusy,
                  obscureText: _obscureConfirmPassword,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    hintText: 'Ulangi password',
                    isDense: true,
                    suffixIcon: IconButton(
                      key: const Key('register_toggle_confirm_visibility'),
                      tooltip: _obscureConfirmPassword
                          ? 'Tampilkan konfirmasi kata sandi'
                          : 'Sembunyikan konfirmasi kata sandi',
                      onPressed: isBusy
                          ? null
                          : () => setState(
                                () => _obscureConfirmPassword =
                                    !_obscureConfirmPassword,
                              ),
                      icon: Icon(
                        _obscureConfirmPassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                    ),
                  ),
                  validator: (value) =>
                      AuthValidators.validateKonfirmasiPassword(
                    value,
                    password: _passwordController.text,
                  ),
                  onFieldSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  height: 42,
                  child: FilledButton(
                    key: const Key('register_submit_button'),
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
                              Text('Mendaftarkan...'),
                            ],
                          )
                        : const Text('Daftar Akun'),
                  ),
                ),
              ],
            ),
          ),
          footerChild: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'Sudah punya akun?',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AppColors.textMuted,
                ),
              ),
              TextButton(
                key: const Key('go_to_login_button'),
                onPressed: isBusy
                    ? null
                    : () {
                        widget.controller.clearBanner();
                        widget.onNavigateToLogin();
                      },
                child: const Text('Masuk'),
              ),
            ],
          ),
        );
      },
    );
  }
}
