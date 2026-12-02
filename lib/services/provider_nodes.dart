import '../models/profile.dart';
import 'protocol_catalog.dart';
import 'subscription_issue.dart';

/// Convert remote nodes only. Provider routing and local listeners are not
/// part of a node; reject per-node options we cannot represent faithfully.
List<Profile> providerNodes(Object? entries, {required bool clash}) {
  final format = clash ? 'Clash' : 'sing-box';
  if (entries is! List) throw SubscriptionIssue('$format 配置缺少节点列表');
  final result = <Profile>[];
  for (var i = 0; i < entries.length; i++) {
    try {
      final node = _object(entries[i]);
      final type = _text(node['type'], 'type');
      if (!clash &&
          const {
            'selector',
            'urltest',
            'direct',
            'block',
            'dns',
          }.contains(type)) {
        continue;
      }
      result.add(_convert(node, type, clash));
      if (result.length > 2000) throw const SubscriptionIssue('最多支持 2000 个节点');
    } on SubscriptionIssue catch (e) {
      throw SubscriptionIssue('$format 第 ${i + 1} 项：${e.message}');
    } on Object {
      throw SubscriptionIssue('$format 第 ${i + 1} 项的字段或数据类型无效');
    }
  }
  if (result.isEmpty) throw SubscriptionIssue('$format 配置中没有可导入的远端节点');
  return result;
}

Map _object(Object? v) {
  if (v is! Map) throw const SubscriptionIssue('需要配置对象');
  return v;
}

String _text(Object? v, [String field = '文本字段']) {
  if (v is! String || v.isEmpty) throw SubscriptionIssue('$field 缺失或不是有效文本');
  return v;
}

void _keys(Map obj, Set<String> allowed, String area) {
  for (final key in obj.keys) {
    if (allowed.contains(key)) continue;
    const named = {
      'plugin',
      'plugin-opts',
      'ech',
      'certificate',
      'certificate_path',
      'certificate_public_key_sha256',
      'packet-encoding',
      'packet_encoding',
      'server_ports',
      'ports',
      'up_mbps',
      'down_mbps',
      'http-opts',
      'h2-opts',
      'reality',
      'mux',
      'network',
      'max_early_data',
    };
    final option = named.contains(key) ? '：$key' : '';
    throw SubscriptionIssue('$area 包含尚未支持的选项$option');
  }
}

Profile _convert(Map n, String type, bool clash) {
  final protocol = switch (type) {
    'ss' || 'shadowsocks' => 'shadowsocks',
    'hy2' || 'hysteria2' => 'hysteria',
    'vless' || 'vmess' || 'trojan' => type,
    'ssr' ||
    'tuic' ||
    'anytls' ||
    'hysteria' ||
    'wireguard' ||
    'ssh' => throw SubscriptionIssue('暂不支持转换 $type 节点'),
    _ => throw const SubscriptionIssue('暂不支持此节点协议'),
  };
  final host = _text(n['server'], 'server');
  final rawPort = n[clash ? 'port' : 'server_port'];
  final port = rawPort is int
      ? rawPort
      : int.tryParse(rawPort is String ? rawPort : '');
  if (port == null || port < 1 || port > 65535) {
    throw const SubscriptionIssue('服务器端口缺失或无效');
  }
  final name = n[clash ? 'name' : 'tag'];
  final settings = <String, dynamic>{'address': host, 'port': port};
  final allowed = <String>{
    'type',
    'server',
    clash ? 'tfo' : 'tcp_fast_open',
    if (clash) ...{
      'name',
      'port',
      'udp',
      'network',
      'tls',
      'servername',
      'sni',
      'alpn',
      'client-fingerprint',
      'skip-cert-verify',
      'reality-opts',
      'ws-opts',
      'grpc-opts',
    } else ...{
      'tag',
      'server_port',
      'tls',
      'transport',
    },
  };
  switch (protocol) {
    case 'vless':
      allowed.addAll({'uuid', 'flow', if (clash) 'encryption'});
      settings.addAll({
        'id': _text(n['uuid'], 'uuid'),
        'encryption': n['encryption'] ?? 'none',
        if (n['flow'] != null) 'flow': n['flow'],
      });
    case 'vmess':
      allowed.addAll({
        'uuid',
        clash ? 'alterId' : 'alter_id',
        clash ? 'cipher' : 'security',
      });
      if ((n[clash ? 'alterId' : 'alter_id'] ?? 0).toString() != '0') {
        throw const SubscriptionIssue('不支持旧版 VMess alterId');
      }
      settings.addAll({
        'id': _text(n['uuid'], 'uuid'),
        'security': n[clash ? 'cipher' : 'security'] ?? 'auto',
      });
    case 'shadowsocks':
      allowed.addAll({'password', clash ? 'cipher' : 'method'});
      if (n.containsKey('plugin')) {
        throw const SubscriptionIssue('不支持 Shadowsocks 外部插件');
      }
      settings.addAll({
        'method': _text(n[clash ? 'cipher' : 'method']),
        'password': _text(n['password'], 'password'),
      });
    case 'trojan':
      allowed.add('password');
      settings['password'] = _text(n['password'], 'password');
    case 'hysteria':
      allowed.addAll({'password', 'obfs', if (clash) 'obfs-password'});
      settings['version'] = 2;
  }
  // Both clients may emit an explicit disabled multiplex block.
  final muxKey = clash ? 'smux' : 'multiplex';
  if (n.containsKey(muxKey)) {
    if (_object(n[muxKey])['enabled'] != false) {
      throw const SubscriptionIssue('不支持该节点的多路复用配置');
    }
    allowed.add(muxKey);
  }
  if (n.containsKey('dialer-proxy') || n.containsKey('detour')) {
    throw const SubscriptionIssue('此节点依赖其他出站（代理链）');
  }
  _keys(n, allowed, '节点');
  final tls = !clash && n['tls'] != null ? _object(n['tls']) : const {};
  _keys(tls, {
    'enabled',
    'server_name',
    'insecure',
    'alpn',
    'utls',
    'reality',
  }, 'TLS');
  if ((clash ? n['skip-cert-verify'] : tls['insecure']) != null &&
      (clash ? n['skip-cert-verify'] : tls['insecure']) != false) {
    throw const SubscriptionIssue('节点要求跳过 TLS 证书验证');
  }
  final enabled = clash
      ? n['tls'] ?? (protocol == 'trojan' || protocol == 'hysteria')
      : tls['enabled'] ?? false;
  if (enabled is! bool) throw const SubscriptionIssue('TLS 开关无效');
  if (protocol == 'hysteria' && !enabled) {
    throw const SubscriptionIssue('Hysteria 2 需要启用 TLS');
  }
  final reality = _object(
    (clash ? n['reality-opts'] : tls['reality']) ?? const {},
  );
  _keys(
    reality,
    clash ? {'public-key', 'short-id'} : {'enabled', 'public_key', 'short_id'},
    'REALITY',
  );
  final isReality = clash ? reality.isNotEmpty : reality['enabled'] == true;
  final utls = _object(tls['utls'] ?? const {});
  _keys(utls, {'enabled', 'fingerprint'}, 'uTLS');
  final fp = clash
      ? n['client-fingerprint']
      : utls['enabled'] == true
      ? utls['fingerprint']
      : null;
  final sni = clash ? n['servername'] ?? n['sni'] : tls['server_name'];
  final alpn = clash ? n['alpn'] : tls['alpn'];
  final stream = <String, dynamic>{
    'security': isReality
        ? 'reality'
        : enabled
        ? 'tls'
        : 'none',
  };
  final fastOpen = n[clash ? 'tfo' : 'tcp_fast_open'];
  if (fastOpen != null) {
    if (fastOpen is! bool) throw const SubscriptionIssue('TCP Fast Open 开关无效');
    stream['sockopt'] = {'tcpFastOpen': fastOpen};
  }
  if (isReality) {
    if (!enabled) throw const SubscriptionIssue('REALITY 需要启用 TLS');
    stream['realitySettings'] = {
      'publicKey': _text(reality[clash ? 'public-key' : 'public_key']),
      'shortId': reality[clash ? 'short-id' : 'short_id'] ?? '',
      'fingerprint': fp ?? 'chrome',
      if (sni != null) 'serverName': _text(sni),
    };
  } else if (enabled) {
    stream['tlsSettings'] = {
      if (sni != null) 'serverName': _text(sni),
      if (fp != null) 'fingerprint': _text(fp),
      if (alpn != null) 'alpn': (alpn as List).map(_text).toList(),
    };
  }
  final transport = _object(n['transport'] ?? const {});
  final network = clash ? n['network'] ?? 'tcp' : transport['type'] ?? 'tcp';
  stream['network'] = network;
  switch (network) {
    case 'tcp':
      _keys(transport, {'type'}, 'TCP');
    case 'ws':
      final ws = clash ? _object(n['ws-opts'] ?? const {}) : transport;
      _keys(ws, {'type', 'path', 'headers'}, 'WebSocket');
      final headers = _object(ws['headers'] ?? const {});
      stream['wsSettings'] = {
        'path': ws['path'] ?? '/',
        'headers': {
          for (final e in headers.entries)
            _text(e.key): _text(
              e.value is List && (e.value as List).length == 1
                  ? (e.value as List).single
                  : e.value,
              'WebSocket 请求头',
            ),
        },
      };
    case 'grpc':
      final grpc = clash ? _object(n['grpc-opts'] ?? const {}) : transport;
      _keys(grpc, {
        'type',
        clash ? 'grpc-service-name' : 'service_name',
      }, 'gRPC');
      stream['grpcSettings'] = {
        'serviceName': grpc[clash ? 'grpc-service-name' : 'service_name'] ?? '',
      };
    default:
      throw const SubscriptionIssue('暂不支持此传输方式');
  }
  if (protocol == 'hysteria') {
    if (network != 'tcp' || isReality) {
      throw const SubscriptionIssue('Hysteria 2 传输参数无效');
    }
    stream['network'] = 'hysteria';
    stream['hysteriaSettings'] = {
      'version': 2,
      'auth': _text(n['password'], 'password'),
    };
    if (n['obfs'] != null) {
      final obfs = clash
          ? {'type': n['obfs'], 'password': n['obfs-password']}
          : _object(n['obfs']);
      _keys(obfs, {'type', 'password'}, 'Hysteria 2 混淆');
      if (obfs['type'] != 'salamander') {
        throw const SubscriptionIssue('不支持此 Hysteria 2 混淆方式');
      }
      stream['finalmask'] = {
        'udp': [
          {
            'type': 'salamander',
            'settings': {'password': _text(obfs['password'])},
          },
        ],
      };
    }
  }
  final profile = Profile.create(name == null ? host : _text(name), {
    'protocol': protocol,
    'settings': settings,
    'streamSettings': stream,
  });
  ProtocolCatalog.validate(profile.outbound);
  return profile;
}
