import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:haka_comic/database/utils.dart';
import 'package:haka_comic/network/models.dart';
import 'package:haka_comic/utils/log.dart';
import 'package:haka_comic/utils/shared_preferences_util.dart';

class TagSearchHelper with ChangeNotifier, DbBackupMixin {
  TagSearchHelper._create();

  static final _instance = TagSearchHelper._create();

  factory TagSearchHelper() => _instance;

  @override
  String get dbName => 'book.db';

  bool _isInitializing = false;
  Completer<void>? _initCompleter;
  bool _isUpdating = false;

  @override
  Future<void> initialize() async {
    if (_initCompleter != null) {
      return _initCompleter!.future;
    }
    _initCompleter = Completer<void>();
    _isInitializing = true;
    try {
      final file = File(dbPath);
    if (!await file.exists()) {
      final data = await rootBundle.load('assets/book.db');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      await file.writeAsBytes(bytes, flush: true);
    }
    await super.initialize();

    _isInitializing = false;
    _initCompleter!.complete();

    // Start background update check
    checkLoadNextDayData();
  } catch (e) {
    _initCompleter!.completeError(e);
    _initCompleter = null;
    _isInitializing = false;
    rethrow;
  }
  }

  static const int pageSize = 20;

  Future<SearchResponse> searchLocalComics({
    required String keyword,
    required int page,
    ComicSortType sort = ComicSortType.dd,
  }) async {
    if (_initCompleter == null || _isInitializing) {
      await initialize();
    }
    await _initCompleter!.future;

    final terms = keyword.split(' ').where((e) => e.isNotEmpty).toList();

    List<String> whereClauses = [];
    List<dynamic> args = [];

    for (var term in terms) {
      String actualTerm = term;
      bool exclude = false;
      if (term.startsWith('-')) {
        exclude = true;
        actualTerm = term.substring(1);
      } else if (term.startsWith('+')) {
        actualTerm = term.substring(1);
      }

      if (actualTerm.isEmpty) continue;

      if (exclude) {
        whereClauses.add("(title NOT LIKE ? AND title2 NOT LIKE ? AND author NOT LIKE ? AND tags NOT LIKE ? AND categories NOT LIKE ?)");
        args.addAll(['%$actualTerm%', '%$actualTerm%', '%$actualTerm%', '%$actualTerm%', '%$actualTerm%']);
      } else {
        whereClauses.add("(title LIKE ? OR title2 LIKE ? OR author LIKE ? OR tags LIKE ? OR categories LIKE ?)");
        args.addAll(['%$actualTerm%', '%$actualTerm%', '%$actualTerm%', '%$actualTerm%', '%$actualTerm%']);
      }
    }

    String whereString = whereClauses.isNotEmpty ? "WHERE ${whereClauses.join(' AND ')}" : "";

    // Total count
    final countResult = await db.get("SELECT COUNT(*) as count FROM book $whereString", args);
    int total = countResult['count'] as int;
    Log.i('Local search', 'keyword: "$keyword", found: $total results.');
    
    int pages = (total / pageSize).ceil();
    if (pages == 0) pages = 1;

    String orderBy = 'id DESC';
    switch (sort) {
      case ComicSortType.dd:
        orderBy = 'updated_at DESC';
        break;
      case ComicSortType.da:
        orderBy = 'updated_at ASC';
        break;
      case ComicSortType.ld:
        orderBy = 'likesCount DESC';
        break;
      case ComicSortType.vd:
        orderBy = 'totalViews DESC';
        break;
    }

    final offset = (page - 1) * pageSize;
    final data = await db.getAll(
      "SELECT * FROM book $whereString ORDER BY $orderBy LIMIT ? OFFSET ?",
      [...args, pageSize, offset],
    );

    List<SearchComic> docs = data.map((row) {
      return SearchComic(
        uid: row['id'] as String,
        title: row['title'] as String,
        author: row['author'] as String? ?? '??',
        totalViews: row['totalViews'] as int? ?? 0,
        totalLikes: row['totalLikes'] as int?,
        finished: (row['finished'] as int? ?? 0) == 1,
        categories: (row['categories'] as String? ?? '').split(',').where((e) => e.isNotEmpty).toList(),
        thumb: ImageDetail(
          fileServer: row['fileServer'] as String? ?? '',
          path: row['path'] as String? ?? '',
          originalName: '',
        ),
        likesCount: row['likesCount'] as int? ?? 0,
        tags: (row['tags'] as String? ?? '').split(',').where((e) => e.isNotEmpty).toList(),
        updated_at: row['updated_at'] as String? ?? '',
        created_at: row['created_at'] as String? ?? '',
        description: row['description'] as String?,
        chineseTeam: row['chineseTeam'] as String?,
      );
    }).toList();

    return SearchResponse(
      comics: SearchComics(
        docs: docs,
        total: total,
        limit: pageSize,
        page: page,
        pages: pages,
      ),
    );
  }
  final ValueNotifier<String> updateStatus = ValueNotifier<String>('');

  Future<void> checkLoadNextDayData() async {
    if (_isUpdating) return;
    _isUpdating = true;
    try {
      updateStatus.value = '正在检查数据库更新...';
      final response = await Dio().get('https://raw.jpacg.cc/bika-robot/picacg-database/main/version3.txt');
      final newTickStr = response.data.toString().trim();
      final newTick = int.tryParse(newTickStr) ?? 0;
      if (newTick == 0) {
        updateStatus.value = '';
        return;
      }

      while (true) {
        final systemInfoList = await db.getAll("SELECT * FROM system ORDER BY id DESC LIMIT 1");
        if (systemInfoList.isEmpty) {
          updateStatus.value = '';
          return;
        }
        final systemInfo = systemInfoList.first;

        final timeStr = systemInfo['time'] as String;
        final curSubVersion = systemInfo['sub_version'] as int? ?? 0;

        DateTime curTimeUtc = _parseTimeAsUtc8(timeStr);
        final curUpdateTick = curTimeUtc.millisecondsSinceEpoch ~/ 1000;

        Log.i('checkLoadNextDayData', 'newTick: $newTick, curUpdateTick: $curUpdateTick, curTime: $curTimeUtc');

        if (newTick <= curUpdateTick) {
          Log.i('checkLoadNextDayData', 'Local data is up to date.');
          if (curSubVersion > 0) {
            updateStatus.value = '本地数据库今日已更新';
          } else {
            updateStatus.value = '本地数据库已是最新';
          }
          break;
        }

        // Python: day = ToolUtil.DiffDays(newTick, self.curUpdateTick)
        int day = _diffDays(newTick, curUpdateTick);

        // Python: offset = ... + 8*3600
        // curTime = datetime.fromtimestamp(self.curUpdateTick+offset)
        DateTime curTimeUtc8 = curTimeUtc.add(const Duration(hours: 8));

        // Python: curFirstTime = curTime - timedelta(curTime.weekday())
        DateTime curFirstTime = _getMonday(curTimeUtc8);

        // Python: nowTime = datetime.fromtimestamp(int(time.time())+offset)
        DateTime nowUtc8 = DateTime.now().toUtc().add(const Duration(hours: 8));
        
        // Python: nowFirstTIme = nowTime - timedelta(nowTime.weekday())
        DateTime nowFirstTime = _getMonday(nowUtc8);

        String url;
        bool isWeekUpdate = false;
        int nextUpdateTick;
        int nextSubVersion = curSubVersion;
        String dayStrForMsg = '';

        // Python: if curFirstTime.date() == nowFirstTIme.date():
        if (curFirstTime.year == nowFirstTime.year &&
            curFirstTime.month == nowFirstTime.month &&
            curFirstTime.day == nowFirstTime.day) {
          
          if (day <= 0) {
            // Python: 同日更新
            // self.AddHttpTask(req.DownloadDatabaseReq(url, newTick), ..., backParam=(newTick, newTick))
            DateTime reqDay = DateTime.fromMillisecondsSinceEpoch(newTick * 1000, isUtc: true).add(const Duration(hours: 8));
            String dayStr = "${reqDay.year}-${reqDay.month.toString().padLeft(2, '0')}-${reqDay.day.toString().padLeft(2, '0')}";
            url = 'https://raw.jpacg.cc/bika-robot/picacg-database/main/data3/$dayStr.data';
            nextUpdateTick = newTick;
            dayStrForMsg = dayStr;
          } else {
            // Python: 跨日更新（请求本地时间的下一天）
            // self.curSubVersion = 0
            nextSubVersion = 0;
            
            // self.AddHttpTask(req.DownloadDatabaseReq(url, self.curUpdateTick+offset), ...)
            String dayStr = "${curTimeUtc8.year}-${curTimeUtc8.month.toString().padLeft(2, '0')}-${curTimeUtc8.day.toString().padLeft(2, '0')}";
            url = 'https://raw.jpacg.cc/bika-robot/picacg-database/main/data3/$dayStr.data';
            dayStrForMsg = dayStr;
            
            // backParam=(ToolUtil.GetCurZeroDatatime(self.curUpdateTick + 24*3600), newTick)
            DateTime nextDayUtc8 = curTimeUtc8.add(const Duration(days: 1));
            // GetCurZeroDatatime returns local (UTC+8) 00:00:00 as a timestamp. 
            // We need to convert it back to real UTC timestamp.
            DateTime zeroUtc8 = DateTime.utc(nextDayUtc8.year, nextDayUtc8.month, nextDayUtc8.day);
            nextUpdateTick = zeroUtc8.subtract(const Duration(hours: 8)).millisecondsSinceEpoch ~/ 1000;
          }
        } else {
          // Python: 跨周情况
          // self.curSubVersion = 0
          nextSubVersion = 0;
          isWeekUpdate = true;

          // curEndTime = curTime + timedelta(7 - curTime.weekday())
          // Python weekday: 0=Mon, 6=Sun. Dart weekday: 1=Mon, 7=Sun.
          // In python, `curTime + timedelta(7 - curTime.weekday())` gives Next Monday if weekday is 0-6.
          int daysToNextMonday = 8 - curTimeUtc8.weekday;
          DateTime curEndTimeUtc8 = curTimeUtc8.add(Duration(days: daysToNextMonday));
          
          // curEndTime = datetime(curEndTime.year, curEndTime.month, curEndTime.day)
          DateTime zeroCurEndTimeUtc8 = DateTime.utc(curEndTimeUtc8.year, curEndTimeUtc8.month, curEndTimeUtc8.day);
          
          // weekTick = int(curEndTime.timestamp()-offset)
          nextUpdateTick = zeroCurEndTimeUtc8.subtract(const Duration(hours: 8)).millisecondsSinceEpoch ~/ 1000;

          // req.DownloadDatabaseWeekReq computes newTick = curEndTime.timestamp()
          // day = time.strftime('%Y-%m-%d', time.localtime(newTick)) 
          // Python's DownloadDatabaseWeekReq takes `curUpdateTick`, adds (6-weekday) to get Sunday!
          int daysToSunday = 7 - curTimeUtc8.weekday;
          DateTime sundayUtc8 = curTimeUtc8.add(Duration(days: daysToSunday));
          String dayStr = "${sundayUtc8.year}-${sundayUtc8.month.toString().padLeft(2, '0')}-${sundayUtc8.day.toString().padLeft(2, '0')}";
          url = 'https://raw.jpacg.cc/bika-robot/picacg-database/main/data3/week/${dayStr}_week.data';
          dayStrForMsg = '${dayStr}_week';
        }

        updateStatus.value = '正在拉取数据: $dayStrForMsg...';

        final success = await _pullUpdate(url, isWeekUpdate, nextUpdateTick, nextSubVersion, curUpdateTick);
        if (!success) {
          updateStatus.value = '网络错误，请稍后重试';
          break;
        }
      }
    } catch (e, st) {
      Log.e('checkLoadNextDayData error', error: e, stackTrace: st);
      updateStatus.value = '更新出错: $e';
    } finally {
      _isUpdating = false;
      // Clear status after 3 seconds if it was completed
      if (updateStatus.value == '本地数据库已是最新' || updateStatus.value == '本地数据库今日已更新') {
        Future.delayed(const Duration(seconds: 3), () {
          if (!_isUpdating && (updateStatus.value == '本地数据库已是最新' || updateStatus.value == '本地数据库今日已更新')) {
            updateStatus.value = '';
          }
        });
      }
    }
  }

  int _diffDays(int tick1, int tick2) {
    DateTime date1 = DateTime.fromMillisecondsSinceEpoch(tick1 * 1000, isUtc: true).add(const Duration(hours: 8));
    DateTime date2 = DateTime.fromMillisecondsSinceEpoch(tick2 * 1000, isUtc: true).add(const Duration(hours: 8));
    DateTime day1 = DateTime.utc(date1.year, date1.month, date1.day);
    DateTime day2 = DateTime.utc(date2.year, date2.month, date2.day);
    return day1.difference(day2).inDays;
  }

  DateTime _parseTimeAsUtc8(String timeStr) {
    try {
      final parts = timeStr.split(' ');
      final dateParts = parts[0].split('-');
      final timeParts = parts[1].split(':');
      final utc8 = DateTime.utc(
        int.parse(dateParts[0]),
        int.parse(dateParts[1]),
        int.parse(dateParts[2]),
        int.parse(timeParts[0]),
        int.parse(timeParts[1]),
        int.parse(timeParts[2]),
      );
      return utc8.subtract(const Duration(hours: 8));
    } catch (e) {
      return DateTime.now().toUtc();
    }
  }

  Future<bool> _pullUpdate(String url, bool isWeekUpdate, int updateTick, int curSubVersion, int curUpdateTick) async {
    Log.i('pullUpdate', 'Fetching url: $url');

    try {
      final response = await Dio().get(url);
      final lines = response.data.toString().split(RegExp(r'\r?\n'));
      List<String> validLines;
      int nextSubVersion = curSubVersion;

      if (!isWeekUpdate) {
        if (_diffDays(updateTick, curUpdateTick) <= 0) {
          // Python: dataList = data.split("\r\n"); dataList = list(filter(lambda data: data != "", dataList))
          List<String> dataList = lines.where((line) => line.trim().isNotEmpty).toList();
          // Python: rawList = dataList[self.curSubVersion:]
          validLines = dataList.sublist(curSubVersion.clamp(0, dataList.length));
          // Python: self.curSubVersion = len(dataList)
          nextSubVersion = dataList.length;
        } else {
          // Python: 全部更新
          validLines = lines.where((line) => line.trim().isNotEmpty).toList();
        }
      } else {
        validLines = lines.where((line) => line.trim().isNotEmpty).toList();
      }

      Log.i('pullUpdate', 'Downloaded ${validLines.length} new lines from $url');
      if (validLines.isNotEmpty) {
        await _applyUpdateData(validLines);
      }

      // Python finally: self.curUpdateTick = updateTick
      await _advanceSystemTime(updateTick, nextSubVersion);
      return true;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        Log.w('pullUpdate: Data not found (404) for $url, skipping');
        await _advanceSystemTime(updateTick, curSubVersion);
        return true;
      }
      Log.e('pullUpdate failed to download $url', error: e);
      return false;
    } catch (e, st) {
      Log.e('pullUpdate failed for $url', error: e, stackTrace: st);
      return false;
    }
  }

  Future<void> _advanceSystemTime(int updateTick, int subVersion) async {
    DateTime t = DateTime.fromMillisecondsSinceEpoch(updateTick * 1000, isUtc: true).add(const Duration(hours: 8));
    String formattedNextTime =
        "${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} "
        "${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:${t.second.toString().padLeft(2, '0')}";
    await db.execute('''
      UPDATE system
      SET time = ?, sub_version = ?
      WHERE id = (SELECT id FROM system ORDER BY id DESC LIMIT 1)
    ''', [formattedNextTime, subVersion]);
  }

  DateTime _getMonday(DateTime date) {
    int daysToSubtract = date.weekday - 1;
    return DateTime.utc(date.year, date.month, date.day).subtract(Duration(days: daysToSubtract));
  }

  Future<void> _applyUpdateData(List<String> lines) async {
    // Process in small batches to avoid holding the write lock for too long,
    // which would block concurrent read queries (search).
    const batchSize = 50;
    for (var i = 0; i < lines.length; i += batchSize) {
      final batch = lines.sublist(i, (i + batchSize).clamp(0, lines.length));
      bool success = false;
      int retries = 0;
      while (!success && retries < 10) {
        try {
          await db.writeTransaction((tx) async {
            for (var line in batch) {
              if (line.trim().isEmpty) continue;

              try {
                // data strings are base64 encoded JSON
                String decodedString;
                try {
                   decodedString = utf8.decode(base64.decode(line.trim()));
                } catch (_) {
                   decodedString = line.trim(); // fallback if already json
                }
                final Map<String, dynamic> data = jsonDecode(decodedString);

                await tx.execute('''
                  INSERT INTO book (
                    id, title, title2, author, chineseTeam, categories, tags, description,
                    epsCount, pages, finished, likesCount, totalLikes, totalViews,
                    path, fileServer, created_at, updated_at, creator
                  ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                  ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    title2 = excluded.title2,
                    author = excluded.author,
                    chineseTeam = excluded.chineseTeam,
                    categories = excluded.categories,
                    tags = excluded.tags,
                    description = excluded.description,
                    epsCount = excluded.epsCount,
                    pages = excluded.pages,
                    finished = excluded.finished,
                    likesCount = excluded.likesCount,
                    totalLikes = excluded.totalLikes,
                    totalViews = excluded.totalViews,
                    path = excluded.path,
                    fileServer = excluded.fileServer,
                    created_at = excluded.created_at,
                    updated_at = excluded.updated_at,
                    creator = excluded.creator
                ''', [
                  data['id'],
                  data['title'],
                  data['title2'],
                  data['author'],
                  data['chineseTeam'],
                  data['categories'],
                  data['tags'],
                  data['description'],
                  data['epsCount'],
                  data['pages'],
                  data['finished'] == true || data['finished'] == 1 ? 1 : 0,
                  data['likesCount'],
                  data['totalLikes'],
                  data['totalViews'],
                  data['path'],
                  data['fileServer'],
                  data['created_at'],
                  data['updated_at'],
                  data['creator']
                ]);
              } catch (e) {
                Log.e('Failed to parse/insert update line', error: e);
              }
            }
          });
          success = true;
        } catch (e) {
          if (e.toString().contains('database is locked')) {
            Log.w('Database is locked, retrying batch $i (retry $retries/10)');
            retries++;
            await Future.delayed(const Duration(seconds: 2));
          } else {
            rethrow;
          }
        }
      }
      
      if (!success) {
        throw Exception('Failed to apply update batch after 10 retries due to database lock.');
      }
      
      // Yield between batches so read queries aren't starved
      await Future.delayed(const Duration(milliseconds: 10));
    }
  }
}
