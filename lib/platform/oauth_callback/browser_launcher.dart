import 'package:url_launcher/url_launcher.dart';

import '../../core/errors/app_exceptions.dart';

/// Platform abstraction to launch an external URL in the user's system browser.
abstract interface class BrowserLauncher {
  Future<void> launchExternalUrl(Uri url);
}

/// Production [BrowserLauncher] backed by `url_launcher`.
class SystemBrowserLauncher implements BrowserLauncher {
  const SystemBrowserLauncher();

  @override
  Future<void> launchExternalUrl(Uri url) async {
    if (url.scheme != 'https' && url.scheme != 'http') {
      throw const OAuthConfigurationException(
        'URL otorisasi tidak valid dan tidak dapat dibuka di browser.',
        code: 'invalid_auth_url_scheme',
      );
    }
    final launched = await launchUrl(
      url,
      mode: LaunchMode.externalApplication,
    );
    if (!launched) {
      throw const ProviderNetworkException(
        'Gagal membuka browser sistem untuk autentikasi Google. '
        'Pastikan browser default Windows tersedia lalu coba lagi.',
        code: 'browser_launch_failed',
      );
    }
  }
}
