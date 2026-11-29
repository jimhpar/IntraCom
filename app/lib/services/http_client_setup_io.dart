import 'dart:io';

class _IntraComHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    // Trust direct Oracle VM IP fallback cert ONLY for 129.225.125.127 when mobile carrier DNS blocks calling.asf.run
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      return host == '129.225.125.127';
    };
    return client;
  }
}

void setupNativeHttpOverrides() {
  HttpOverrides.global = _IntraComHttpOverrides();
}

Future<bool> canResolveDomain(String host) async {
  try {
    final res = await InternetAddress.lookup(host).timeout(const Duration(seconds: 2));
    return res.isNotEmpty && res.first.rawAddress.isNotEmpty;
  } catch (_) {
    return false;
  }
}
