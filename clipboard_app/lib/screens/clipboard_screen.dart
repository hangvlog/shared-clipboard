import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:clipboard_core/clipboard_core.dart';
import '../stores/clipboard_store.dart';
import '../stores/auth_store.dart';
import '../widgets/clipboard_item_tile.dart';
import '../widgets/clipboard_detail.dart';
import '../widgets/clipboard_search_bar.dart';
import '../widgets/glass_surface.dart';
import '../widgets/update_card.dart';

/// 剪贴板主页面
class ClipboardScreen extends StatefulWidget {
  const ClipboardScreen({super.key});

  @override
  State<ClipboardScreen> createState() => _ClipboardScreenState();
}

class _ClipboardScreenState extends State<ClipboardScreen> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleScroll);
  }

  void _handleScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 240) {
      final store = context.read<ClipboardStore>();
      if (store.hasMore && !store.isLoadingMore && !store.isLoading) {
        store.loadMore();
      }
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleScroll);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ClipboardStore>();
    final authStore = context.read<AuthStore>();
    final countText = store.totalCount > store.items.length
        ? '${store.items.length} / ${store.totalCount} 条'
        : '${store.items.length} 条记录';

    return GlassBackground(
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            '共享剪贴板',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          centerTitle: false,
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Icon(
                Icons.circle,
                size: 12,
                color: store.isConnected ? Colors.green : Colors.grey,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: store.isLoading ? null : () => store.refresh(),
              tooltip: '刷新',
            ),
            PopupMenuButton<String>(
              onSelected: (value) async {
                switch (value) {
                  case 'unlock':
                    _unlock(context, store, authStore.username!);
                    break;
                  case 'clear':
                    _showClearConfirm(context, store);
                    break;
                  case 'update':
                    checkForUpdates(context);
                    break;
                  case 'logout':
                    authStore.logout();
                    break;
                }
              },
              itemBuilder: (context) => [
                if (store.items.any((item) => item.encrypted))
                  const PopupMenuItem(value: 'unlock', child: Text('解锁旧记录')),
                const PopupMenuItem(
                  value: 'clear',
                  child: Row(
                    children: [
                      Icon(Icons.delete_sweep),
                      SizedBox(width: 8),
                      Text('清空历史'),
                    ],
                  ),
                ),
                if (Platform.isAndroid)
                  const PopupMenuItem(
                    value: 'update',
                    child: Row(
                      children: [
                        Icon(Icons.system_update_rounded),
                        SizedBox(width: 8),
                        Text('检查更新'),
                      ],
                    ),
                  ),
                const PopupMenuItem(
                  value: 'logout',
                  child: Row(
                    children: [
                      Icon(Icons.logout),
                      SizedBox(width: 8),
                      Text('退出登录'),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: GlassSurface(
                    blur: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.devices_rounded,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                store.isConnected ? '设备已连接' : '等待连接',
                                style: Theme.of(context).textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                            Text(
                              countText,
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          Platform.isAndroid
                              ? '在其他应用复制后，回到这里即可同步。'
                              : '点按下方按钮，同步当前剪贴板。',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                ),
                ClipboardSearchBar(
                  initialQuery: store.searchQuery,
                  onSearch: (q) => store.search(q),
                ),
                const UpdateCard(),
                if (store.syncNotice != null) Text(store.syncNotice!),
                if (store.encryptionNotice != null)
                  Text(store.encryptionNotice!),
                if (store.needsUnlock)
                  TextButton(
                    onPressed: () =>
                        _unlock(context, store, authStore.username!),
                    child: const Text('部分旧记录需要原密码，点此解锁'),
                  ),
                Expanded(child: _buildBody(context, store)),
              ],
            ),
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _syncClipboard(context, store),
          icon: const Icon(Icons.content_paste_go),
          label: const Text('同步剪贴板'),
          tooltip: '读取并同步当前剪贴板内容到其他设备',
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, ClipboardStore store) {
    if (store.isLoading && store.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (store.items.isEmpty) {
      final searching = store.searchQuery.isNotEmpty;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              searching ? Icons.search_off_rounded : Icons.content_paste_off,
              size: 64,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              searching ? '没有找到匹配的记录' : '还没有剪贴板记录',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (searching)
              TextButton(
                onPressed: () => store.search(''),
                child: const Text('清除搜索'),
              )
            else
              Text(
                '复制一段文字，开始在设备间共享',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
          ],
        ),
      );
    }

    final showFooter =
        store.hasMore || store.isLoadingMore || store.items.length > 50;

    return RefreshIndicator(
      onRefresh: () => store.refresh(),
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.only(bottom: 110),
        itemCount: store.items.length + (showFooter ? 1 : 0),
        itemBuilder: (context, index) {
          if (index >= store.items.length) {
            return _buildFooter(context, store);
          }
          final item = store.items[index];
          return ClipboardItemTile(
            item: item,
            onCopy: () => _copyItem(context, store, item),
            onView: () => showClipboardDetail(
              context,
              read: () => store.readItem(item),
              copy: (full) => store.copyItem(full),
            ),
            onDelete: () => _confirmDelete(context, store, item),
          );
        },
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ClipboardStore store) {
    if (store.isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    }
    if (store.hasMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Center(
          child: OutlinedButton(
            onPressed: () => store.loadMore(),
            child: Text('加载更多（已显示 ${store.items.length} / ${store.totalCount}）'),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '已显示全部 ${store.items.length} 条记录',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    );
  }

  Future<void> _syncClipboard(
    BuildContext context,
    ClipboardStore store,
  ) async {
    try {
      await store.syncCurrentClipboard();
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
      return;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('剪贴板内容已同步'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _copyItem(
    BuildContext context,
    ClipboardStore store,
    ClipboardItem item,
  ) async {
    try {
      await store.copyItem(item);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
      return;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已复制到剪贴板'),
          duration: Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> _unlock(
    BuildContext context,
    ClipboardStore store,
    String username,
  ) async {
    var input = "";
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('解锁旧记录'),
        content: TextField(
          onChanged: (value) => input = value,
          obscureText: true,
          decoration: const InputDecoration(labelText: '旧记录原来使用的密码'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, input),
            child: const Text('解锁'),
          ),
        ],
      ),
    );
    if (password != null && password.isNotEmpty) {
      try {
        await store.unlock(password, username);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                store.needsUnlock ? '已尝试解锁；仍锁定的记录可能使用其他密码' : '已解锁同账号记录',
              ),
            ),
          );
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('解锁失败，请检查密码或网络')));
        }
      }
    }
  }

  void _confirmDelete(
    BuildContext context,
    ClipboardStore store,
    ClipboardItem item,
  ) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除记录'),
        content: const Text('确定要删除这条剪贴板记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              store.deleteItem(item.id);
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  void _showClearConfirm(BuildContext context, ClipboardStore store) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空历史'),
        content: const Text('确定要清空所有剪贴板历史记录吗？此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              store.clearHistory();
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('清空'),
          ),
        ],
      ),
    );
  }
}
