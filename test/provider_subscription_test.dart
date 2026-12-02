import 'dart:convert';
import 'dart:io';
import 'package:fcxray/controllers/app_controller.dart';
import 'package:fcxray/models/resources.dart';
import 'package:fcxray/services/profile_importer.dart';
import 'package:fcxray/services/core_backend.dart';
import 'package:fcxray/services/config_builder.dart';
import 'package:fcxray/services/resource_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'test_support.dart';

const clashBody = '''
mixed-port: 7890
proxies:
  - {name: Test, type: vless, server: node.example, port: 443, uuid: 11111111-1111-4111-8111-111111111111, tls: true, servername: vpn.example, network: ws, ws-opts: {path: /ws, headers: {Host: ws.example}}}
''';
const singBody =
    '{"outbounds":[{"type":"selector","tag":"choose","outbounds":["test"]},{"type":"hysteria2","tag":"test","server":"hy.example","server_port":443,"password":"fixture-secret","tls":{"enabled":true,"server_name":"vpn.example"}},{"type":"direct"}]}';

void main() {
  test(
    'provider formats convert transport and credentials; unsafe TLS and detours are rejected',
    () {
      final clash = ProfileImporter.parse(clashBody).single;
      expect(clash.protocol, 'vless');
      final stream = clash.outbound['streamSettings'];
      expect(stream['wsSettings']['headers']['Host'], 'ws.example');
      expect(stream['tlsSettings']['serverName'], 'vpn.example');
      final sing = ProfileImporter.parse(
        base64.encode(utf8.encode(singBody)),
      ).single;
      expect(sing.protocol, 'hysteria');
      expect(
        sing.outbound['streamSettings']['hysteriaSettings']['auth'],
        'fixture-secret',
      );
      expect(
        () => ProfileImporter.parse(
          clashBody.replaceFirst(
            'tls: true',
            'tls: true, skip-cert-verify: true',
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => ProfileImporter.parse(
          singBody.replaceFirst(
            '"server_port"',
            '"detour":"chain","server_port"',
          ),
        ),
        throwsFormatException,
      );
      expect(
        SubscriptionAgent.singbox.header('zh-Hans-CN', ''),
        'SFA (sing-box 1.14.0-rc.1; language zh_Hans_CN)',
      );
    },
  );

  final binary = File(
    'native/bin/fcxray-core${Platform.isWindows ? '.exe' : ''}',
  );
  test('converted provider nodes validate in pinned Xray', () async {
    final backend = DesktopCoreBackend(executable: binary.absolute.path);
    addTearDown(backend.close);
    for (final body in [
      clashBody,
      singBody,
      '''proxies:
  - {name: ss, type: ss, server: ss.example, port: 8388, cipher: aes-128-gcm, password: pass}
  - {name: grpc, type: trojan, server: trojan.example, port: 443, password: pass, network: grpc, grpc-opts: {grpc-service-name: svc}}
  - {name: vm, type: vmess, server: vm.example, port: 443, uuid: 11111111-1111-4111-8111-111111111111, alterId: 0, cipher: auto}
''',
    ]) {
      for (final p in ProfileImporter.parse(body)) {
        final cfg = ConfigBuilder.build(
          p,
          platform: 'android',
          mode: ConnectionMode.proxy,
          routing: RoutingMode.global,
        );
        await backend.call('validate', jsonEncode(cfg));
      }
    }
  }, skip: !binary.existsSync());
  test(
    'content negotiation on real HTTP requests and actionable errors preserve nodes and omit credentials',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var status = 200, badYaml = false;
      server.listen((r) async {
        r.response.statusCode = status;
        r.response.write(
          badYaml
              ? 'proxies: [token=secret'
              : switch (r.headers.value('user-agent')) {
                  'FlClash/v0.8.96 clash-verge Platform/android' => clashBody,
                  final String ua when ua.startsWith('SFA (sing-box ') =>
                    singBody,
                  _ => 'bad ua',
                },
        );
        await r.response.close();
      });
      final c = AppController(
        backend: FakeBackend(),
        store: MemoryStore(),
        platform: 'windows',
        fetcher: const ResourceFetcher(allowLoopbackHttp: true),
      );
      addTearDown(c.dispose);
      await c.initialize(poll: false);
      final id = (await c.addSubscriptions(
        'Fixture',
        'http://127.0.0.1:${server.port}/s?token=secret',
        0,
      )).single;
      for (final agent in [
        SubscriptionAgent.clash,
        SubscriptionAgent.singbox,
      ]) {
        await c.setSubscriptionAgent(agent, '');
        final ok = await c.updateSubscription(id);
        expect(ok, true, reason: c.subscriptions.single.error);
      }
      final saved = c.profiles.single;
      status = 403;
      expect(await c.updateSubscription(id), false);
      expect(c.subscriptions.single.error, contains('HTTP 403'));
      expect(c.subscriptions.single.error, isNot(contains('secret')));
      status = 200;
      badYaml = true;
      expect(await c.updateSubscription(id), false);
      expect(c.subscriptions.single.error, contains('YAML 语法错误'));
      expect(c.subscriptions.single.error, isNot(contains('secret')));
      expect(c.profiles.single, same(saved));
    },
  );
}
