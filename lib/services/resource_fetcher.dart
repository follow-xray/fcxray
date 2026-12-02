import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../models/resources.dart';
import 'subscription_issue.dart';

enum DownloadRoute { proxy, system }

/// Bounded HTTPS downloads. Errors deliberately omit credential-bearing URLs.
class ResourceFetcher {
  const ResourceFetcher({this.allowLoopbackHttp = false});
  final bool allowLoopbackHttp;
  static const _resourceAgent = 'fcxray/0.7.1';
  Uri validateUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    final local =
        uri != null &&
        ['localhost', '127.0.0.1', '::1', '[::1]'].contains(uri.host);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        (uri.scheme != 'https' &&
            !(allowLoopbackHttp && local && uri.scheme == 'http'))) {
      throw const SubscriptionIssue('请输入有效的 HTTPS 地址（不含用户名、密码或 #片段）');
    }
    return uri;
  }

  Stream<List<int>> download(
    String source, {
    required int limit,
    void Function(HttpHeaders)? onHeaders,
    String userAgent = _resourceAgent,
    Uri? proxy,
  }) async* {
    var uri = validateUrl(source);
    if (proxy != null &&
        (proxy.scheme != 'http' ||
            !['127.0.0.1', '::1', '[::1]'].contains(proxy.host) ||
            !proxy.hasPort ||
            proxy.port < 1)) {
      throw const SubscriptionIssue('本地代理地址无效');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = (_) =>
          proxy == null ? 'DIRECT' : 'PROXY ${proxy.host}:${proxy.port}';
    try {
      for (var redirects = 0; redirects <= 5; redirects++) {
        final request = await client
            .getUrl(uri)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
        final response = await request.close().timeout(
          const Duration(seconds: 20),
        );
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null || redirects == 5) {
            throw const SubscriptionIssue('重定向无效或次数过多');
          }
          try {
            uri = validateUrl(uri.resolve(location).toString());
          } on FormatException {
            throw const SubscriptionIssue('重定向地址无效或未使用 HTTPS');
          }
          // Do not download a redirect body or leave its connection open.
          (await response.detachSocket()).destroy();
          continue;
        }
        if (response.statusCode != 200) {
          final hint = switch (response.statusCode) {
            401 => '（需要认证）',
            403 => '（服务端拒绝访问）',
            404 => '（订阅地址不存在）',
            429 => '（请求过于频繁）',
            _ => '',
          };
          throw SubscriptionIssue('HTTP ${response.statusCode}$hint');
        }
        if (response.contentLength > limit) {
          throw const SubscriptionIssue('下载内容超过大小限制');
        }
        var count = 0;
        final deadline = DateTime.now().add(const Duration(minutes: 3));
        await for (final chunk in response.timeout(
          const Duration(seconds: 30),
        )) {
          count += chunk.length;
          if (count > limit) throw const SubscriptionIssue('下载内容超过大小限制');
          if (DateTime.now().isAfter(deadline)) {
            throw const SubscriptionIssue('下载总时长超过三分钟');
          }
          yield chunk;
        }
        if (count == 0) throw const SubscriptionIssue('服务器返回了空文件');
        onHeaders?.call(response.headers);
        return;
      }
    } on TimeoutException {
      throw const SubscriptionIssue('下载超时，请稍后重试');
    } on SocketException catch (e) {
      final reason = e.message.toLowerCase().contains('host lookup')
          ? 'DNS 域名解析失败'
          : '无法建立网络连接';
      final code = e.osError?.errorCode;
      throw SubscriptionIssue(code == null ? reason : '$reason（系统错误码 $code）');
    } on HandshakeException {
      throw const SubscriptionIssue('TLS 握手失败，请检查服务器证书、主机名和设备时间');
    } on HttpException {
      throw const SubscriptionIssue('下载响应不完整');
    } finally {
      client.close(force: true);
    }
  }

  /// Each retry gets a fresh consumer. A partial proxy response can never be
  /// concatenated with the direct retry, or overwrite an installed Geo file.
  Future<T> fetch<T>(
    String source, {
    required int limit,
    void Function(HttpHeaders)? onHeaders,
    String userAgent = _resourceAgent,
    Uri? proxy,
    void Function(DownloadRoute)? onRoute,
    required Future<T> Function(Stream<List<int>>) consume,
    bool describeAttempts = false,
  }) async {
    String? proxyError;
    if (proxy != null) {
      onRoute?.call(DownloadRoute.proxy);
      try {
        return await consume(
          download(
            source,
            limit: limit,
            proxy: proxy,
            userAgent: userAgent,
            onHeaders: onHeaders,
          ),
        );
      } on Object catch (e) {
        proxyError = e is SubscriptionIssue ? e.message : '请求未完成';
      }
    }
    onRoute?.call(DownloadRoute.system);
    try {
      return await consume(
        download(
          source,
          limit: limit,
          userAgent: userAgent,
          onHeaders: onHeaders,
        ),
      );
    } on Object catch (e) {
      if (describeAttempts && proxyError != null) {
        final direct = e is SubscriptionIssue ? e.message : '请求未完成';
        throw SubscriptionIssue('当前代理：$proxyError\n系统网络：$direct');
      }
      rethrow;
    }
  }

  Future<String> subscription(
    String url, {
    void Function(SubscriptionUsage?)? onUsage,
    String userAgent = SubscriptionAgent.xrayHeader,
    Uri? proxy,
    void Function(DownloadRoute)? onRoute,
  }) => fetch(
    url,
    limit: 1024 * 1024,
    describeAttempts: true,
    onHeaders: (headers) => onUsage?.call(
      SubscriptionUsage.parse(headers['subscription-userinfo']?.join(';')),
    ),
    userAgent: userAgent,
    proxy: proxy,
    onRoute: onRoute,
    consume: (bytes) async {
      final data = await bytes.fold<List<int>>(
        [],
        (buffer, chunk) => buffer..addAll(chunk),
      );
      try {
        return utf8.decode(data);
      } on FormatException {
        throw const SubscriptionIssue('响应不是有效的 UTF-8 文本');
      }
    },
  );
}
