import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:haka_comic/config/app_config.dart';
import 'package:haka_comic/mixin/pagination.dart';
import 'package:haka_comic/providers/block_provider.dart';
import 'package:haka_comic/providers/search_provider.dart';
import 'package:haka_comic/database/tag_search_helper.dart';
import 'package:haka_comic/network/http.dart';
import 'package:haka_comic/network/models.dart';
import 'package:haka_comic/router/aware_page_wrapper.dart';
import 'package:haka_comic/utils/log.dart';
import 'package:haka_comic/utils/request/request.dart';
import 'package:haka_comic/views/comics/common_pagination_footer.dart';
import 'package:haka_comic/views/comics/common_tmi_list.dart';
import 'package:haka_comic/views/comics/page_selector.dart';
import 'package:haka_comic/views/comics/sort_type_selector.dart';
import 'package:haka_comic/views/settings/browse_mode.dart';
import 'package:haka_comic/widgets/error_page.dart';
import 'package:provider/provider.dart';

class SearchComics extends StatefulWidget {
  const SearchComics({super.key, required this.keyword, this.isLocal = false});

  final String keyword;
  final bool isLocal;

  @override
  State<SearchComics> createState() => _SearchComicsState();
}

class _SearchComicsState extends State<SearchComics>
    with RequestMixin, PaginationMixin {
  final _searchController = TextEditingController();
  bool _isLocal = false;

  Future<SearchResponse> _fetchData(SearchPayload payload) async {
    Log.i('_fetchData', 'isLocal=$_isLocal, keyword=${payload.keyword}');
    if (_isLocal) {
      return TagSearchHelper().searchLocalComics(
        keyword: payload.keyword,
        page: payload.page,
        sort: payload.sort,
      );
    } else {
      return searchComics(payload);
    }
  }

  late final _handler = _fetchData.useRequest(
    defaultParams: SearchPayload(
      keyword: widget.keyword,
      page: _page,
      sort: _sortType,
    ),
    onSuccess: (data, _) {
      Log.i('Search comics success', data.toString());
    },
    onError: (e, _) {
      Log.e('Search comics error', error: e);
    },
    reducer: pagination
        ? null
        : (prev, current) {
            if (prev == null) return current;
            return current.copyWith.comics(
              docs: [...prev.comics.docs, ...current.comics.docs],
            );
          },
  );

  int _page = 1;
  ComicSortType _sortType = ComicSortType.dd;

  @override
  List<RequestHandler> registerHandler() => [_handler];

  @override
  Future<void> loadMore() async {
    final pages = _handler.state.data?.comics.pages ?? 1;
    if (_page >= pages) return;
    await _onPageChange(_page + 1);
  }

  @override
  void initState() {
    _searchController.text = widget.keyword;
    _isLocal = widget.isLocal;
    super.initState();
    if (_isLocal) {
      TagSearchHelper().checkLoadNextDayData();
    }
  }

  Future<void> _onPageChange(int page) async {
    setState(() {
      _page = page;
    });
    await _handler.run(
      SearchPayload(
        keyword: _searchController.text,
        page: _page,
        sort: _sortType,
      ),
    );
  }

  bool get isSimpleMode => AppConf().comicBlockMode == ComicBlockMode.simple;

  @override
  Widget build(BuildContext context) {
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
                  _onPageChange(1);
                }
              },
            ),
            actions: [
              Row(
                children: [
                  const Text('Local', style: TextStyle(fontSize: 12)),
                  Switch(
                    value: _isLocal,
                    onChanged: (val) {
                      setState(() {
                        _isLocal = val;
                        _page = 1;
                      });
                      if (val) {
                        TagSearchHelper().checkLoadNextDayData();
                      }
                      context.read<SearchProvider>().isLocal = val;
                      _handler.mutate(SearchResponse.empty);
                      _handler.run(
                        SearchPayload(keyword: _searchController.text, page: 1, sort: _sortType),
                      );
                    },
                  ),
                ],
              ),
              IconButton(
                tooltip: '排序',
                icon: const Icon(Icons.sort),
                onPressed: _buildSortTypeSelector,
              ),
            ],
            bottom: !_isLocal
                ? null
                : PreferredSize(
                    preferredSize: const Size.fromHeight(24.0),
                    child: ValueListenableBuilder<String>(
                      valueListenable: TagSearchHelper().updateStatus,
                      builder: (context, status, child) {
                        if (status.isEmpty) return const SizedBox.shrink();
                        return Container(
                          width: double.infinity,
                          color: Theme.of(context).colorScheme.secondaryContainer,
                          padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 16.0),
                          child: Text(
                            status,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.onSecondaryContainer,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        );
                      },
                    ),
                  ),
          ),
          body: switch (_handler.state) {
            RequestState(:final data) when data != null => CommonTMIList(
              controller: pagination ? null : scrollController,
              comics: context.filtered(data.comics.docs),
              pageSelectorBuilder: pagination
                  ? (context) => PageSelector(
                      currentPage: _page,
                      pages: data.comics.pages,
                      onPageChange: _onPageChange,
                    )
                  : null,
              footerBuilder: pagination
                  ? null
                  : (context) {
                      final loading = _handler.state.loading;
                      return CommonPaginationFooter(loading: loading);
                    },
            ),
            Error(:final error) => ErrorPage(
              errorMessage: error.toString(),
              onRetry: _handler.refresh,
            ),
            _ => const Center(child: CircularProgressIndicator()),
          },
        );
      },
    );
  }

  void _buildSortTypeSelector() {
    showDialog(
      context: context,
      builder: (context) => SortTypeSelector(
        sortType: _sortType,
        onSortTypeChange: _onSortTypeChange,
      ),
    );
  }

  void _onSortTypeChange(ComicSortType type) {
    if (type == _sortType) return;
    setState(() {
      _sortType = type;
      _page = 1;
    });
    _handler.mutate(SearchResponse.empty);
    _handler.run(
      SearchPayload(keyword: _searchController.text, page: 1, sort: type),
    );
  }
}
