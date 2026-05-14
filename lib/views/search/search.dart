import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:haka_comic/providers/search_provider.dart';
import 'package:haka_comic/router/aware_page_wrapper.dart';
import 'package:haka_comic/views/search/hot_search_words.dart';
import 'package:haka_comic/views/search/search_history.dart';
import 'package:provider/provider.dart';

class Search extends StatefulWidget {
  const Search({super.key});

  @override
  State<Search> createState() => _SearchState();
}

class _SearchState extends State<Search> {
  final TextEditingController _searchController = TextEditingController();
  bool isRouteAnimationCompleted = false;

  @override
  Widget build(BuildContext context) {
    final searchProvider = context.watch<SearchProvider>();
    final List<String> history = searchProvider.history;
    final bool isLocal = searchProvider.isLocal;
    return RouteAwarePageWrapper(
      builder: (context, completed) {
        return Scaffold(
          appBar: AppBar(
            title: TextField(
              controller: _searchController,
              textAlignVertical: TextAlignVertical.center,
              decoration: InputDecoration(
                hintText: '搜索',
                border: InputBorder.none,
                suffixIcon: IconButton(
                  onPressed: () {
                    if (_searchController.text.isEmpty) {
                      context.pop();
                    } else {
                      _searchController.clear();
                    }
                  },
                  icon: const Icon(Icons.close),
                ),
              ),
              onSubmitted: (value) {
                if (value.isNotEmpty) {
                  context.read<SearchProvider>().add(value);
                  final kw = Uri.encodeComponent(value);
                  context.push('/search_comics?keyword=$kw&isLocal=$isLocal');
                }
              },
            ),
            actions: [
              Row(
                children: [
                  const Text('Local', style: TextStyle(fontSize: 12)),
                  Switch(
                    value: isLocal,
                    onChanged: (val) {
                      context.read<SearchProvider>().isLocal = val;
                    },
                  ),
                ],
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.all(10.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: history.isEmpty ? 0 : 20,
              children: [
                SearchHistory(isLocal: isLocal),
                HotSearchWords(isRouteAnimationCompleted: completed, isLocal: isLocal),
              ],
            ),
          ),
        );
      },
    );
  }
}
