import 'dart:convert';
import 'dart:async';
import 'package:clipboard_app/services/foreground_clipboard_sync.dart';
import 'package:clipboard_app/services/mobile_diagnostics.dart';
import 'package:http/testing.dart';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:clipboard_core/clipboard_core.dart';

class MemoryPlatform extends PlatformAdapter {
  List<ClipboardItem> cached = [];
  String? copied;
  @override
  Future<void> initStorage() async {}
  @override
  Future<List<ClipboardItem>> getAllCachedItems() async => cached;
  @override
  Future<void> replaceAllCached(List<ClipboardItem> items) async {
    cached = items;
  }

  @override
  Future<void> upsertItems(List<ClipboardItem> items) async {
    cached.addAll(items);
  }

  @override
  Future<void> setLastSyncTime(String time) async {}
  @override
  Future<void> writeClipboardText(String text) async {
    copied = text;
  }

  @override
  String getDeviceId() => 'test-phone';
  @override
  String getDeviceName() => 'Android test';
  @override
  String getDeviceType() => 'mobile';
  @override
  String getPlatformName() => 'android';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final useDefault in [false, true]) {
    test(
      'Unlocked history is readable (default=$useDefault) without copying or plaintext disk cache',
      () async {
        final crypto = ClipboardCryptoService();
        await crypto.deriveKeyFromUsername(
          useDefault ? '123456789' : '密码+fixture %',
          'fixture-user',
        );
        final raw = ClipboardItem(
          id: 'one',
          content: crypto.encryptText('同账号可见'),
          contentType: 'text',
          deviceId: 'other-device',
          deviceName: 'Mac',
          createdAt: '2026-10-12T12:00:00Z',
          encrypted: true,
        );
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) async {
          request.response.headers.contentType = ContentType.json;
          expect(request.headers.value('authorization'), 'Bearer synthetic');
          final dynamic data = request.uri.path.endsWith('/encryption-salt')
              ? {
                  'password': useDefault
                      ? null
                      : base64Encode(
                          utf8.encode(Uri.encodeComponent('密码+fixture %')),
                        ),
                }
              : request.uri.path.endsWith('/history')
              ? [raw.copyWith(content: '', metadataOnly: true).toJson()]
              : raw.toJson();
          request.response.write(jsonEncode({'code': 200, 'data': data}));
          await request.response.close();
        });
        final platform = MemoryPlatform();
        final base = 'http://127.0.0.1:${server.port}';
        final manager = ClipboardManager(
          config: ClipboardConfig(
            apiBaseUrl: base,
            wsBaseUrl: base,
            token: 'synthetic',
          ),
          platform: platform,
          accountUsername: 'fixture-user',
          autoCopyRemote: false,
        );
        try {
          await manager.restoreAccountEncryption();
          await manager.syncWithServer();
          expect(manager.items.single.content, '同账号可见');
          expect(platform.cached.single.content, isNot(contains('同账号可见')));
          expect(platform.copied, isNull);
          final full = await manager.readItem(manager.items.single);
          expect(full.content, '同账号可见');
          expect(full.metadataOnly, isFalse);
          await manager.copyToClipboard(manager.items.single);
          expect(platform.copied, '同账号可见');
          await manager.setEncryptionKey('wrong-password', 'fixture-user');
          // Adding another old password must not lock previously readable records.
          expect(manager.items.single.encrypted, isFalse);
          await manager.copyToClipboard(manager.items.single);
          expect(platform.copied, '同账号可见');
          manager.suspend();
          // Background keeps the short previews so returning shows the list at once.
          expect(manager.items.single.content, '同账号可见');
        } finally {
          manager.dispose();
          await server.close(force: true);
        }
      },
    );
  }
  test(
    'Android resume sync is deduplicated, paused in background and does not echo cloud writes',
    () async {
      var current = ClipboardContent(
        contentType: 'text',
        text: 'other app',
        hash: 'one',
      );
      var reads = 0;
      final sent = <String>[];
      final sync = ForegroundClipboardSync(
        read: () async {
          reads++;
          return current;
        },
        send: (item) async {
          sent.add(item.text!);
        },
        status: (_) {},
      );
      await sync.sync();
      expect(reads, 0);
      sync.enabled = true;
      await sync.sync();
      await sync.sync();
      expect(sent, ['other app']);
      sync.pause();
      current = ClipboardContent(
        contentType: 'text',
        text: 'WeChat new',
        hash: 'two',
      );
      final pausedReads = reads;
      sync.changed();
      await sync.sync();
      expect(reads, pausedReads);
      sync.enabled = true;
      await sync.sync();
      expect(sent, ['other app', 'WeChat new']);
      await sync.suppressDuring(() async {
        current = ClipboardContent(
          contentType: 'text',
          text: 'cloud copy',
          hash: 'three',
        );
        sync.changed();
        await sync.sync();
      });
      await sync.sync();
      expect(sent, ['other app', 'WeChat new']);
      sync.dispose();
    },
  );
  test('Clipboard read completing after pause cannot upload', () async {
    final pending = Completer<ClipboardContent?>();
    var sent = 0;
    final sync = ForegroundClipboardSync(
      read: () => pending.future,
      send: (_) async {
        sent++;
      },
      status: (_) {},
    );
    sync.enabled = true;
    final work = sync.sync();
    sync.pause();
    pending.complete(
      ClipboardContent(contentType: 'text', text: 'late', hash: 'late'),
    );
    await work;
    expect(sent, 0);
    sync.dispose();
  });
  test(
    'Old account configuration failure does not block new plaintext text or images',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var configOk = false;
      final posts = <Map<String, dynamic>>[];
      server.listen((request) async {
        if (request.method == 'POST') {
          final payload =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, dynamic>;
          posts.add(payload);
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'code': 200,
              'data': {
                'id': 'new-${posts.length}',
                'content': payload['content'],
                'contentType': payload['content_type'],
                'encrypted': payload['encrypted'],
                'deviceId': payload['device_id'],
                'deviceName': payload['device_name'],
                'imageUrl': payload['image_url'],
                'preview': payload['preview'],
                'createdAt': '2026-10-13T00:00:00Z',
              },
            }),
          );
          await request.response.close();
          return;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'code': configOk ? 200 : 500,
            'data': request.uri.path.endsWith('/history')
                ? []
                : {'password': null},
          }),
        );
        await request.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final manager = ClipboardManager(
        config: ClipboardConfig(
          apiBaseUrl: base,
          wsBaseUrl: base,
          token: 'synthetic',
        ),
        platform: MemoryPlatform(),
        accountUsername: 'fixture',
      );
      try {
        await manager.restoreAccountEncryption();
        expect(manager.encryptionNotice, isNotNull);
        await manager.addTextItem('new text');
        expect(posts.single['content'], 'new text');
        expect(posts.single['encrypted'], isFalse);
        configOk = true;
        await manager.restoreAccountEncryption();
        expect(manager.encryptionNotice, isNull);
        await manager.setEncryptionKey('old-custom-password', 'fixture');
        await manager.addImageItem(
          'data:image/png;base64,AQID',
          preview: 'thumbnail',
        );
        await manager.addImageItem(
          'rich text',
          imageUrl: 'data:image/png;base64,AQID',
          contentType: 'rich',
        );
        expect(posts[1]['content'], 'data:image/png;base64,AQID');
        expect(posts[1]['preview'], 'thumbnail');
        expect(posts[2]['image_url'], 'data:image/png;base64,AQID');
        expect(posts.every((p) => p['encrypted'] == false), isTrue);
      } finally {
        manager.dispose();
        await server.close(force: true);
      }
    },
  );
  test(
    'Diagnostics allowlist, rate limit and network failure are isolated',
    () async {
      final records = <Map<String, dynamic>>[];
      var calls = 0;
      final logs = MobileDiagnostics(
        endpoint: 'https://example.invalid/report',
        clientFactory: () => MockClient((request) async {
          calls++;
          records.add(jsonDecode(request.body) as Map<String, dynamic>);
          throw const SocketException('synthetic private response');
        }),
      );
      await logs.report(MobileEvent.readFailed);
      await logs.report(MobileEvent.readFailed);
      expect(calls, 1);
      expect(records.single['message'], 'readFailed');
      expect(records.single.keys, isNot(contains('detail')));
      expect(records.single.toString(), isNot(contains('synthetic private')));
      expect(
        (records.single['sessionId'] as String).length,
        lessThanOrEqualTo(64),
      );
      logs.pause();
      await logs.report(MobileEvent.autoSynced);
      expect(calls, 1);
      logs.resume();
      await logs.report(MobileEvent.autoSynced);
      expect(calls, 2);
      logs.dispose();
      await logs.report(MobileEvent.initialized);
      expect(calls, 2);
    },
  );
  test(
    'Rejected token requests session recovery without clearing the list',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      server.listen((request) async {
        requests++;
        request.response.statusCode = 401;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'detail': '未登录或登录已过期'}));
        await request.response.close();
      });
      final platform = MemoryPlatform()
        ..cached = [
          ClipboardItem(
            id: 'cached',
            content: 'cipher',
            contentType: 'text',
            deviceId: 'mac',
            deviceName: 'Mac',
            createdAt: '2026-10-12T00:00:00Z',
            encrypted: true,
          ),
        ];
      final base = 'http://127.0.0.1:${server.port}';
      var expired = 0;
      final emitted = <List<ClipboardItem>>[];
      final manager = ClipboardManager(
        config: ClipboardConfig(
          apiBaseUrl: base,
          wsBaseUrl: base,
          token: 'old',
        ),
        platform: platform,
        accountUsername: 'fixture',
        autoCopyRemote: false,
        onAuthExpired: () => expired++,
      );
      final sub = manager.itemsStream.listen(emitted.add);
      try {
        await manager.init();
        await Future<void>.delayed(Duration.zero);
        expect(requests, greaterThan(0));
        expect(expired, greaterThan(0));
        // The list stays while the session is renewed or the user is sent to login.
        expect(manager.items.single.id, 'cached');
        expect(emitted, isNotEmpty);
        await expectLater(
          manager.syncWithServer(),
          throwsA(isA<AuthExpiredException>()),
        );
      } finally {
        await sub.cancel();
        manager.dispose();
        await server.close(force: true);
      }
    },
  );
  test('Shared native/Dart encryption protocol vector', () async {
    final crypto = ClipboardCryptoService();
    await crypto.deriveKeyFromUsername('cross-platform-password', 'fixture-a');
    expect(
      crypto.decryptText(
        'AAECAwQFBgcICQoLDv7L0NrdVkdC+ltn7/sFX4vg5WGuh4bQkgGbBb+qps5Osc3qiKfycWIUlJL3Zg==',
      ),
      'Windows Mac 安卓 iPhone iPad',
    );
    await crypto.deriveKeyFromUsername('wrong', 'fixture-a');
    expect(
      () => crypto.decryptText(
        'AAECAwQFBgcICQoLDv7L0NrdVkdC+ltn7/sFX4vg5WGuh4bQkgGbBb+qps5Osc3qiKfycWIUlJL3Zg==',
      ),
      throwsA(anything),
    );
  });
  test(
    'Refresh reuses decrypted previews, background keeps the list and renewal updates the token in place',
    () async {
      final crypto = ClipboardCryptoService();
      await crypto.deriveKeyFromUsername('123456789', 'fixture-user');
      ClipboardItem encrypted(String id, String text) => ClipboardItem(
        id: id,
        content: crypto.encryptText(text),
        contentType: 'text',
        deviceId: 'mac',
        deviceName: 'Mac',
        createdAt: '2026-10-01T00:00:00',
        encrypted: true,
      );
      final records = [
        ClipboardItem(
          id: 'plain',
          content: '新内容',
          contentType: 'text',
          deviceId: 'win',
          deviceName: 'Windows',
          createdAt: '2026-11-03T00:00:00',
        ),
        encrypted('old-1', '旧记录一'),
        encrypted('old-2', '旧记录二'),
      ];
      final paths = <String>[];
      final tokens = <String?>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        paths.add(request.uri.path);
        tokens.add(request.headers.value('authorization'));
        request.response.headers.contentType = ContentType.json;
        final path = request.uri.path;
        final dynamic data = path.endsWith('/encryption-salt')
            ? {'password': null}
            : path.endsWith('/history')
            ? records
                  .map(
                    (r) =>
                        (r.encrypted
                                ? r.copyWith(content: '', metadataOnly: true)
                                : r)
                            .toJson(),
                  )
                  .toList()
            : records
                      .where((r) => path.endsWith('/${r.id}'))
                      .firstOrNull
                      ?.toJson() ??
                  {};
        request.response.write(jsonEncode({'code': 200, 'data': data}));
        await request.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final manager = ClipboardManager(
        config: ClipboardConfig(
          apiBaseUrl: base,
          wsBaseUrl: base,
          token: 'old',
        ),
        platform: MemoryPlatform(),
        accountUsername: 'fixture-user',
        autoCopyRemote: false,
      );
      int count(String kind) =>
          paths.where((p) => p.startsWith('/$kind')).length;
      try {
        await manager.restoreAccountEncryption();
        await manager.syncWithServer();
        expect(manager.items.map((i) => i.content), ['新内容', '旧记录一', '旧记录二']);
        expect(count('clipboard/history'), 1);
        expect(count('clipboard/item'), 2);
        await manager.syncWithServer();
        expect(count('clipboard/history'), 2);
        expect(
          count('clipboard/item'),
          2,
          reason: 'decrypted previews are reused',
        );
        manager.suspend();
        expect(manager.items, hasLength(3));
        await manager.resume();
        expect(count('clipboard/history'), 3);
        expect(count('clipboard/item'), 2);
        await manager.updateToken('renewed');
        expect(manager.items, hasLength(3));
        final lastHistory = paths.lastIndexWhere(
          (p) => p.endsWith('/clipboard/history'),
        );
        // The sync socket's reconnect may arrive in any order and carries no bearer header.
        expect(tokens[lastHistory], 'Bearer renewed');
        expect(count('clipboard/item'), 2);
      } finally {
        manager.dispose();
        await server.close(force: true);
      }
    },
  );

  test('supports paginating beyond 50 items and server-side keyword search', () async {
    final all = List.generate(
      75,
      (i) => ClipboardItem(
        id: 'rec-$i',
        content: i == 68 ? '第69条目标关键词-Invoice' : '普通记录-$i',
        contentType: 'text',
        deviceId: 'mac',
        deviceName: 'Mac',
        createdAt: '2026-12-01T00:${(i ~/ 60).toString().padLeft(2, '0')}:${(i % 60).toString().padLeft(2, '0')}',
      ),
    );
    final queries = <Map<String, String>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.headers.contentType = ContentType.json;
      final path = request.uri.path;
      if (path.endsWith('/encryption-salt')) {
        request.response.write(jsonEncode({'code': 1, 'data': {'password': null}}));
      } else if (path.endsWith('/history')) {
        final q = request.uri.queryParameters['q'] ?? '';
        final limit = int.parse(request.uri.queryParameters['limit'] ?? '50');
        final offset = int.parse(request.uri.queryParameters['offset'] ?? '0');
        queries.add(Map.of(request.uri.queryParameters));
        final matched = q.isEmpty
            ? all
            : all.where((r) => r.content.toLowerCase().contains(q.toLowerCase())).toList();
        final slice = matched.skip(offset).take(limit).map((r) => r.toJson()).toList();
        request.response.write(jsonEncode({
          'code': 1,
          'data': slice,
          'total': matched.length,
          'offset': offset,
          'limit': limit,
          'hasMore': offset + slice.length < matched.length,
        }));
      } else {
        request.response.write(jsonEncode({'code': 1, 'data': {}}));
      }
      await request.response.close();
    });
    final platform = MemoryPlatform();
    final base = 'http://127.0.0.1:${server.port}';
    final manager = ClipboardManager(
      config: ClipboardConfig(apiBaseUrl: base, wsBaseUrl: base, token: 'tok'),
      platform: platform,
      accountUsername: 'fixture-user',
      autoCopyRemote: false,
    );
    try {
      await manager.syncWithServer();
      expect(manager.items, hasLength(50));
      expect(manager.totalCount, 75);
      expect(manager.hasMore, isTrue);

      await manager.loadMore();
      expect(manager.items, hasLength(75));
      expect(manager.hasMore, isFalse);
      expect(manager.items.last.id, 'rec-74');

      // Search finds item #69 beyond the first 50 and does not wipe local cache.
      await manager.search('invoice');
      expect(manager.searchQuery, 'invoice');
      expect(manager.items, hasLength(1));
      expect(manager.items.first.id, 'rec-68');
      expect(manager.hasMore, isFalse);
      expect(await platform.getAllCachedItems(), hasLength(50));

      // Clearing search restores paginated history.
      await manager.search('');
      expect(manager.items, hasLength(50));
      expect(manager.hasMore, isTrue);
      expect(queries.map((m) => m['offset']), ['0', '50', '0', '0']);
      expect(queries[2]['q'], 'invoice');
    } finally {
      manager.dispose();
      await server.close(force: true);
    }
  });
}
