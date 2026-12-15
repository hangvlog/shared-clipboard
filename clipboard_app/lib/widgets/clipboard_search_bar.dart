import 'dart:async';
import 'package:flutter/material.dart';

/// 历史搜索输入栏（带 300ms 防抖与一键清除）
class ClipboardSearchBar extends StatefulWidget {
  final String initialQuery;
  final ValueChanged<String> onSearch;

  const ClipboardSearchBar({
    super.key,
    required this.initialQuery,
    required this.onSearch,
  });

  @override
  State<ClipboardSearchBar> createState() => _ClipboardSearchBarState();
}

class _ClipboardSearchBarState extends State<ClipboardSearchBar> {
  late final TextEditingController _controller;
  Timer? _debounce;
  String _lastSent = '';

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
    _lastSent = widget.initialQuery.trim();
  }

  @override
  void didUpdateWidget(covariant ClipboardSearchBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery != _controller.text.trim()) {
      _debounce?.cancel();
      _controller.text = widget.initialQuery;
      _lastSent = widget.initialQuery.trim();
    }
  }

  void _emit(String value, {bool force = false}) {
    final trimmed = value.trim();
    if (!force && trimmed == _lastSent) return;
    _lastSent = trimmed;
    widget.onSearch(trimmed);
  }

  void _handleChanged(String value) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _emit(value));
  }

  void _handleSubmitted(String value) {
    _debounce?.cancel();
    _emit(value, force: true);
  }

  void _clear() {
    _debounce?.cancel();
    _controller.clear();
    setState(() {});
    _emit('', force: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: TextField(
        controller: _controller,
        textInputAction: TextInputAction.search,
        onChanged: _handleChanged,
        onSubmitted: _handleSubmitted,
        decoration: InputDecoration(
          hintText: '搜索历史内容…',
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 12,
          ),
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _controller.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded),
                  tooltip: '清除搜索',
                  onPressed: _clear,
                ),
        ),
      ),
    );
  }
}
