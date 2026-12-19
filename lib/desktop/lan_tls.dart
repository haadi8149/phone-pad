import 'dart:io';

import 'vigem_pad.dart';

class LanTls {
  static File get _pfx => File('${DriverSetup.folder.path}\\phonepad.pfx');

  static Future<SecurityContext?> load(String ip) async {
    if (!Platform.isWindows) return null;
    await DriverSetup.folder.create(recursive: true);
    if (!_pfx.existsSync() || _pfx.lengthSync() < 200) {
      final ok = await _create(ip);
      if (!ok) return null;
    }
    try {
      return _context();
    } catch (_) {
      try {
        if (_pfx.existsSync()) _pfx.deleteSync();
      } catch (_) {}
      final ok = await _create(ip);
      if (!ok) return null;
      try {
        return _context();
      } catch (_) {
        return null;
      }
    }
  }

  static SecurityContext _context() {
    final bytes = _pfx.readAsBytesSync();
    final context = SecurityContext();
    context.useCertificateChainBytes(bytes, password: 'phonepad');
    context.usePrivateKeyBytes(bytes, password: 'phonepad');
    return context;
  }

  static Future<bool> _create(String ip) async {
    final pfx = _pfx.path.replaceAll("'", "''");
    final safeIp = ip.replaceAll("'", "");
    final script = '''
\$ErrorActionPreference = 'Stop'
\$cert = New-SelfSignedCertificate -DnsName 'PhonePad','localhost','$safeIp' -CertStoreLocation 'Cert:\\CurrentUser\\My' -KeyExportPolicy Exportable -KeySpec Signature -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(5) -FriendlyName 'PhonePad'
\$pwd = ConvertTo-SecureString -String 'phonepad' -Force -AsPlainText
Export-PfxCertificate -Cert \$cert -FilePath '$pfx' -Password \$pwd | Out-Null
''';
    final result = await Process.run('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script]);
    return result.exitCode == 0 && _pfx.existsSync() && _pfx.lengthSync() > 200;
  }
}
