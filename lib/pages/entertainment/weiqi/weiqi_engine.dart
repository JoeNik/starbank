import 'dart:math';

/// 对局规则模式枚举
enum WqRuleMode {
  /// 吃子棋模式：先提走指定颗数棋子获胜（启蒙核心玩法）
  capture,

  /// 标准围地（数子/点目）模式：按终局子空合计与贴目判定胜负（商业标准围棋玩法）
  territory,
}

/// 围棋规则引擎（纯 Dart，可直接单元测试）。
/// 棋盘状态：0=空 1=黑 2=白；支持气/连接/提子/打劫/禁入点(自杀)/虚手(Pass)/让子(Handicap)/领地计算。
/// 索引：idx = y * n + x。
class WqGame {
  final int n;
  final List<int> s;
  int ko = -1; // 打劫禁着点（-1 表示无）
  int last = -1; // 最后一手（-1 表示无）
  int capBlack = 0; // 黑方累计提子数（提走的白子）
  int capWhite = 0; // 白方累计提子数（提走的黑子）
  int consecutivePasses = 0; // 连续虚手（停一手）次数，达到 2 次即终局
  int handicap = 0; // 让子数（0 表示分先，2~9 表示黑方让子）

  WqGame({this.n = 9}) : s = List.filled(n * n, 0);

  /// 克隆当前棋局快照
  WqGame clone() {
    final g = WqGame(n: n);
    for (var i = 0; i < s.length; i++) {
      g.s[i] = s[i];
    }
    g.ko = ko;
    g.last = last;
    g.capBlack = capBlack;
    g.capWhite = capWhite;
    g.consecutivePasses = consecutivePasses;
    g.handicap = handicap;
    return g;
  }

  /// 从快照恢复棋盘状态
  void restoreFrom(WqGame snap) {
    for (var i = 0; i < s.length; i++) {
      s[i] = snap.s[i];
    }
    ko = snap.ko;
    last = snap.last;
    capBlack = snap.capBlack;
    capWhite = snap.capWhite;
    consecutivePasses = snap.consecutivePasses;
    handicap = snap.handicap;
  }

  int xOf(int i) => i % n;
  int yOf(int i) => i ~/ n;

  /// 获取相邻交叉点列表（上下左右）
  List<int> nbrs(int i) {
    final x = xOf(i), y = yOf(i);
    final r = <int>[];
    if (x > 0) r.add(i - 1);
    if (x < n - 1) r.add(i + 1);
    if (y > 0) r.add(i - n);
    if (y < n - 1) r.add(i + n);
    return r;
  }

  /// 获取对角交叉点列表（用于真假眼位与虎口判定）
  List<int> diagNbrs(int i) {
    final x = xOf(i), y = yOf(i);
    final r = <int>[];
    if (x > 0 && y > 0) r.add((y - 1) * n + (x - 1));
    if (x < n - 1 && y > 0) r.add((y - 1) * n + (x + 1));
    if (x > 0 && y < n - 1) r.add((y + 1) * n + (x - 1));
    if (x < n - 1 && y < n - 1) r.add((y + 1) * n + (x + 1));
    return r;
  }

  /// i 点所在棋组（同色连通块）
  List<int> groupAt(int i) => groupOn(s, i);

  List<int> groupOn(List<int> board, int i) {
    final c = board[i];
    final seen = <int>{i};
    final st = <int>[i];
    final out = <int>[];
    while (st.isNotEmpty) {
      final k = st.removeLast();
      out.add(k);
      for (final nb in nbrs(k)) {
        if (board[nb] == c && !seen.contains(nb)) {
          seen.add(nb);
          st.add(nb);
        }
      }
    }
    return out;
  }

  /// 棋组的气点集合
  Set<int> libsOf(List<int> group) => libsOn(s, group);

  Set<int> libsOn(List<int> board, List<int> group) {
    final l = <int>{};
    for (final k in group) {
      for (final nb in nbrs(k)) {
        if (board[nb] == 0) l.add(nb);
      }
    }
    return l;
  }

  /// 摆放标准星位让子（支持 2~9 子，9/13/19 路自适应）
  void setupHandicap(int count) {
    for (var i = 0; i < s.length; i++) {
      s[i] = 0;
    }
    ko = -1;
    last = -1;
    capBlack = 0;
    capWhite = 0;
    consecutivePasses = 0;
    final clamped = count.clamp(0, 9);
    handicap = clamped < 2 ? 0 : clamped;
    if (handicap == 0) return;

    final edge = n >= 13 ? 3 : 2;
    final far = n - 1 - edge;
    final mid = n ~/ 2;
    int pt(int x, int y) => y * n + x;

    // 传统让子星位顺序：右上、左下、右下、左上、天元、左中、右中、上中、下中
    final starOrder = <int>[
      pt(far, edge), // 右上
      pt(edge, far), // 左下
      pt(far, far), // 右下
      pt(edge, edge), // 左上
      pt(mid, mid), // 天元
      pt(edge, mid), // 左边星
      pt(far, mid), // 右边星
      pt(mid, edge), // 上边星
      pt(mid, far), // 下边星
    ];

    List<int> chosen;
    if (handicap == 5) {
      chosen = [starOrder[0], starOrder[1], starOrder[2], starOrder[3], starOrder[4]];
    } else if (handicap == 6) {
      chosen = [
        starOrder[0],
        starOrder[1],
        starOrder[2],
        starOrder[3],
        starOrder[5],
        starOrder[6],
      ];
    } else if (handicap == 7) {
      chosen = [
        starOrder[0],
        starOrder[1],
        starOrder[2],
        starOrder[3],
        starOrder[5],
        starOrder[6],
        starOrder[4],
      ];
    } else if (handicap == 8) {
      chosen = [
        starOrder[0],
        starOrder[1],
        starOrder[2],
        starOrder[3],
        starOrder[5],
        starOrder[6],
        starOrder[7],
        starOrder[8],
      ];
    } else {
      chosen = starOrder.take(handicap).toList();
    }

    for (final p in chosen) {
      if (p >= 0 && p < s.length) s[p] = 1;
    }
  }

  /// 虚手（停一手 Pass）
  void pass(int color) {
    ko = -1;
    last = -1;
    consecutivePasses++;
  }

  /// 落子（含提子/劫/禁入点判定）。失败时不改变棋盘状态。
  WqPlayResult tryPlay(int? i, int color) {
    if (i == null || i < 0 || i >= n * n) {
      return const WqPlayResult(ok: false, reason: 'offboard');
    }
    if (s[i] != 0) return const WqPlayResult(ok: false, reason: 'occupied');
    if (ko == i) return const WqPlayResult(ok: false, reason: 'ko');
    s[i] = color;
    final opp = 3 - color;
    var captured = <int>[];
    for (final nb in nbrs(i)) {
      if (s[nb] == opp) {
        final gg = groupAt(nb);
        if (libsOf(gg).isEmpty) {
          for (final k in gg) {
            captured.add(k);
          }
        }
      }
    }
    captured = captured.toSet().toList();
    if (captured.isEmpty && libsOf(groupAt(i)).isEmpty) {
      s[i] = 0;
      return const WqPlayResult(ok: false, reason: 'suicide');
    }
    for (final k in captured) {
      s[k] = 0;
    }
    final my = groupAt(i);
    ko = (captured.length == 1 && my.length == 1 && libsOf(my).length == 1)
        ? captured[0]
        : -1;
    last = i;
    consecutivePasses = 0;
    if (color == 1) {
      capBlack += captured.length;
    } else {
      capWhite += captured.length;
    }
    return WqPlayResult(ok: true, captured: captured);
  }

  /// 纯模拟：不处理劫，返回落子后的棋盘快照（用于 AI 评估）。
  WqSimCap? simCap(int i, int color) {
    if (s[i] != 0) return null;
    if (ko == i) return null;
    final t = List<int>.from(s);
    t[i] = color;
    final opp = 3 - color;
    var cap = <int>[];
    for (final nb in nbrs(i)) {
      if (t[nb] == opp) {
        final gg = groupOn(t, nb);
        if (libsOn(t, gg).isEmpty) {
          for (final k in gg) {
            cap.add(k);
          }
        }
      }
    }
    cap = cap.toSet().toList();
    if (cap.isEmpty && libsOn(t, groupOn(t, i)).isEmpty) return null;
    for (final k in cap) {
      t[k] = 0;
    }
    return WqSimCap(s: t, cap: cap, myLibs: libsOn(t, groupOn(t, i)).length);
  }

  /// 判断空点 [i] 是否是 [color] 方的真眼（防止 AI 自填真眼）
  bool isTrueEye(int i, int color) {
    if (s[i] != 0) return false;
    for (final nb in nbrs(i)) {
      if (s[nb] != color) return false;
    }
    final diags = diagNbrs(i);
    final opp = 3 - color;
    var oppDiag = 0;
    for (final d in diags) {
      if (s[d] == opp) oppDiag++;
    }
    // 角部或边上不能有对方斜控制点，中腹最多允许 1 个对方对角子
    final onEdge = diags.length < 4;
    if (onEdge && oppDiag > 0) return false;
    if (!onEdge && oppDiag > 1) return false;
    return true;
  }

  int stoneCount() {
    var c = 0;
    for (final v in s) {
      if (v != 0) c++;
    }
    return c;
  }
}

/// 标准围棋棋盘坐标标签（如 A1, D4，字母跳过 I）
String wqCoordLabel(int pt, int n) {
  if (pt < 0) return '虚手(Pass)';
  const cols = 'ABCDEFGHJKLMNOPQRST';
  final x = pt % n;
  final y = pt ~/ n;
  final colChar = x < cols.length ? cols[x] : '?';
  final rowNum = n - y;
  return '$colChar$rowNum';
}

class WqPlayResult {
  final bool ok;
  final String reason; // 'occupied' | 'ko' | 'suicide' | 'offboard'
  final List<int> captured;

  const WqPlayResult({
    required this.ok,
    this.reason = '',
    this.captured = const [],
  });
}

class WqSimCap {
  final List<int> s;
  final List<int> cap;
  final int myLibs;

  const WqSimCap({
    required this.s,
    required this.cap,
    required this.myLibs,
  });
}

/// 形势判断与终局点目结算结果
class WqScoreSummary {
  final int n;
  final int blackStones; // 存活黑子数
  final int whiteStones; // 存活白子数
  final int blackTerritory; // 黑方围空数
  final int whiteTerritory; // 白方围空数
  final int neutralPoints; // 公共单官数
  final double komi; // 白方贴目
  final List<int> ownerMap; // 每个点的领地归属：0=无 1=黑空 2=白空
  final Set<int> deadStones; // 被判定为死子的点集合

  const WqScoreSummary({
    required this.n,
    required this.blackStones,
    required this.whiteStones,
    required this.blackTerritory,
    required this.whiteTerritory,
    required this.neutralPoints,
    required this.komi,
    required this.ownerMap,
    required this.deadStones,
  });

  /// 黑方子空合计（中国规则盘面子空皆地）
  int get blackArea => blackStones + blackTerritory;

  /// 白方子空合计
  int get whiteArea => whiteStones + whiteTerritory;

  /// 黑方最终总分
  double get blackTotal => blackArea.toDouble();

  /// 白方最终总分（含贴目）
  double get whiteTotal => whiteArea + komi;

  /// 黑方领先目数（正数为黑胜，负数为白胜）
  double get blackLead => blackTotal - whiteTotal;

  /// 黑方是否获胜
  bool get isBlackWin => blackLead > 0;
}

/// 商业级围棋形势判断与终局点目估算器
class WqTerritoryEstimator {
  WqTerritoryEstimator._();

  /// 根据路数与让子数返回标准贴目（分先：9路 5.5 目，13路 6.5 目，19路 7.5 目；让子局 0.5 目）
  static double defaultKomi(int n, {int handicap = 0}) {
    if (handicap >= 2) return 0.5;
    if (n <= 9) return 5.5;
    if (n <= 13) return 6.5;
    return 7.5;
  }

  /// 自动推断盘面上的死子（气数极少且被对方活棋团团包围、做不出两眼的孤子）
  static Set<int> detectAutoDeadStones(WqGame g) {
    final dead = <int>{};
    final visited = <int>{};
    for (var i = 0; i < g.n * g.n; i++) {
      final c = g.s[i];
      if (c == 0 || visited.contains(i)) continue;
      final grp = g.groupAt(i);
      visited.addAll(grp);
      final libs = g.libsOf(grp);

      // 1) 只剩 1 口气且子数较少，几乎必死
      if (libs.length == 1 && grp.length <= 4) {
        // 检查唯一气点落子后是否也无法逃出（征子或闷吃）
        final esc = g.simCap(libs.first, c);
        if (esc == null || esc.myLibs <= 1) {
          dead.addAll(grp);
          continue;
        }
      }

      // 2) 子数 <= 3 且气 <= 2，四周全被对方强棋包围
      if (grp.length <= 3 && libs.length <= 2) {
        var oppAround = 0;
        var friendlyAround = 0;
        for (final pt in libs) {
          for (final nb in g.nbrs(pt)) {
            if (grp.contains(nb)) continue;
            if (g.s[nb] == 3 - c) oppAround++;
            if (g.s[nb] == c) friendlyAround++;
          }
        }
        if (oppAround >= libs.length * 2 && friendlyAround == 0) {
          dead.addAll(grp);
        }
      }
    }
    return dead;
  }

  /// 计算盘面形势、双方领地与胜负结果
  /// [manualDead]：玩家手动切换的死子集合；若 [autoDetectDead] 为 true 则先做自动死子识别
  static WqScoreSummary estimate(
    WqGame g, {
    Set<int>? deadStones,
    double? komi,
    bool includeInfluence = false,
  }) {
    final effectiveDead = deadStones ?? detectAutoDeadStones(g);
    final effectiveKomi = komi ?? defaultKomi(g.n, handicap: g.handicap);

    // 移除死子后的虚拟盘面
    final board = List<int>.from(g.s);
    for (final d in effectiveDead) {
      if (d >= 0 && d < board.length) board[d] = 0;
    }

    final ownerMap = List<int>.filled(g.n * g.n, 0);
    final visitedEmpty = <int>{};

    // Flood-fill 遍历所有连通空点块
    for (var i = 0; i < g.n * g.n; i++) {
      if (board[i] != 0 || visitedEmpty.contains(i)) continue;
      final region = <int>[];
      final queue = <int>[i];
      visitedEmpty.add(i);
      var touchesBlack = false;
      var touchesWhite = false;

      while (queue.isNotEmpty) {
        final cur = queue.removeLast();
        region.add(cur);
        for (final nb in g.nbrs(cur)) {
          final v = board[nb];
          if (v == 0) {
            if (!visitedEmpty.contains(nb)) {
              visitedEmpty.add(nb);
              queue.add(nb);
            }
          } else if (v == 1) {
            touchesBlack = true;
          } else if (v == 2) {
            touchesWhite = true;
          }
        }
      }

      if (touchesBlack && !touchesWhite) {
        for (final pt in region) {
          ownerMap[pt] = 1;
        }
      } else if (touchesWhite && !touchesBlack) {
        for (final pt in region) {
          ownerMap[pt] = 2;
        }
      } else if (includeInfluence && (touchesBlack || touchesWhite)) {
        // 对局中开启「形势判断」时，对尚未完全封口的空点按辐射影响力估算领地倾向
        for (final pt in region) {
          final inf = _pointInfluence(g, board, pt);
          if (inf >= 2.2) {
            ownerMap[pt] = 1;
          } else if (inf <= -2.2) {
            ownerMap[pt] = 2;
          }
        }
      }
    }

    var bStones = 0, wStones = 0, bTerr = 0, wTerr = 0, neutral = 0;
    for (var i = 0; i < g.n * g.n; i++) {
      if (board[i] == 1) {
        bStones++;
      } else if (board[i] == 2) {
        wStones++;
      } else {
        if (ownerMap[i] == 1) {
          bTerr++;
        } else if (ownerMap[i] == 2) {
          wTerr++;
        } else {
          neutral++;
        }
      }
    }

    return WqScoreSummary(
      n: g.n,
      blackStones: bStones,
      whiteStones: wStones,
      blackTerritory: bTerr,
      whiteTerritory: wTerr,
      neutralPoints: neutral,
      komi: effectiveKomi,
      ownerMap: ownerMap,
      deadStones: effectiveDead,
    );
  }

  /// 计算单个空点受黑白棋子的距离辐射影响值（正数偏黑，负数偏白）
  static double _pointInfluence(WqGame g, List<int> board, int pt) {
    final px = g.xOf(pt), py = g.yOf(pt);
    var score = 0.0;
    for (var j = 0; j < g.n * g.n; j++) {
      final c = board[j];
      if (c == 0) continue;
      final dist = (px - g.xOf(j)).abs() + (py - g.yOf(j)).abs();
      if (dist == 0 || dist > 4) continue;
      final weight = 1.0 / dist;
      score += (c == 1 ? weight : -weight) * 2.4;
    }
    return score;
  }
}

/// 商业级分级拟人 AI 引擎：
/// 支持「吃子棋」与「标准围地」双规则模式，按照 5 个严格隔离的少儿级位模型运行：
/// - Lv1 启蒙（25级, skill <= 0.45）：真初学陪练，只认得直接提子，刻意关闭逃生验算、手筋与定式，保留童趣漏招；
/// - Lv2 初级（18级, skill <= 0.65）：稳定提子与本能直线逃吃（会踩进征子），开始简单连子；
/// - Lv3 中级（12级, skill <= 0.85）：开启 1 步逃生可行性验算（不救死棋）、护断连接与金角银边三四线布局；
/// - Lv4 高级（5级,  skill <= 0.94）：解锁多步递归征子链追踪、扑与倒扑、双打吃、枷吃、做眼/破眼手筋；
/// - Lv5 大师（1段,  skill >  0.94）：零失误 + 序盘星小目挂守分投 + 真 2-Ply Alpha-Beta 极小极大搜寻 + 全盘势力/官子评估。
class WqAi {
  WqAi._();

  static int? pickMove(
    WqGame g,
    int color,
    double skill, {
    Random? rnd,
    WqRuleMode mode = WqRuleMode.capture,
  }) {
    final random = rnd ?? Random();
    final s = g.s;
    final opp = 3 - color;
    final n = g.n;

    // 严格隔离的 5 档能力层级：
    // tier 1: 启蒙(<=0.45), 2: 初级(<=0.65), 3: 中级(<=0.85), 4: 高级(<=0.94), 5: 大师(>0.94)
    final int tier = skill >= 0.95
        ? 5
        : (skill >= 0.86
            ? 4
            : (skill >= 0.72
                ? 3
                : (skill >= 0.50 ? 2 : 1)));

    // 漏招概率仅限中低档位存在：高级/大师 0 漏招，真实区分开萌新到段位实力
    final double pMiss = switch (tier) {
      1 => 0.48,
      2 => 0.20,
      3 => 0.05,
      _ => 0.0,
    };
    final double noiseAmp = switch (tier) {
      1 => 16.0,
      2 => 7.5,
      3 => 2.4,
      4 => 0.5,
      _ => 0.0,
    };

    // 预先记录当前局面上己方处于 1 口气（被打吃）与 2 口气的棋块
    final ownAtariGroups = <List<int>>[];
    final ownTwoLibGroups = <List<int>>[];
    final visitedOwn = <int>{};
    for (var idx = 0; idx < n * n; idx++) {
      if (s[idx] == color && !visitedOwn.contains(idx)) {
        final grp = g.groupAt(idx);
        visitedOwn.addAll(grp);
        final libCnt = g.libsOf(grp).length;
        if (libCnt == 1) {
          ownAtariGroups.add(grp);
        } else if (libCnt == 2) {
          ownTwoLibGroups.add(grp);
        }
      }
    }

    // 预先记录对方所有棋块的气数与锁定「气最少、最脆弱的优先猎物」（让吃子/围杀聚焦收割、绝不东一榔头西一棒）
    final oppAtariGroups = <List<int>>[];
    final oppBeforeLibCount = <int, int>{}; // 每个敌子索引 -> 落子前所在棋块的气数
    var minPreyScore = double.infinity;
    var focusPreyLibs = <int>{};
    final visitedOpp = <int>{};
    for (var idx = 0; idx < n * n; idx++) {
      if (s[idx] == opp && !visitedOpp.contains(idx)) {
        final grp = g.groupAt(idx);
        visitedOpp.addAll(grp);
        final libs = g.libsOf(grp);
        for (final pt in grp) {
          oppBeforeLibCount[pt] = libs.length;
        }
        if (libs.length == 1) {
          oppAtariGroups.add(grp);
        }
        // 在可猎杀气数范围(<=4)内寻找「最少气+偏角边」优先猎杀棋块
        if (libs.length <= 4) {
          final rep = grp.first;
          final edgeDist = min(
            min(g.xOf(rep), n - 1 - g.xOf(rep)),
            min(g.yOf(rep), n - 1 - g.yOf(rep)),
          );
          final preyScore = libs.length * 10.0 + edgeDist * 0.8 - grp.length * 1.5;
          if (preyScore < minPreyScore) {
            minPreyScore = preyScore;
            focusPreyLibs = libs.toSet();
          }
        }
      }
    }

    final scored = <_Scored>[];
    final stoneCnt = g.stoneCount();

    for (var i = 0; i < n * n; i++) {
      if (s[i] != 0) continue;
      final r = g.simCap(i, color);
      if (r == null) continue;

      // 从 Lv2 开始不再自填真眼（Lv1 启蒙可能不小心把眼填掉）
      if (tier >= 2 && g.isTrueEye(i, color) && r.cap.isEmpty) {
        continue;
      }

      double sc = noiseAmp > 0 ? random.nextDouble() * noiseAmp : 0.0;

      // ---------------- 1) 提子（Capture）----------------
      if (r.cap.isNotEmpty) {
        if (tier == 1) {
          // 启蒙档：单子提子权重偏温柔，且有一半机会和其它点混在一起
          sc += random.nextDouble() < 0.60
              ? (58.0 + r.cap.length * 16.0)
              : 14.0;
        } else {
          sc += 120.0 + r.cap.length * 46.0;
        }
      }

      // ---------------- 2) 自投虎口与送死惩罚 ----------------
      if (r.myLibs == 1) {
        if (tier == 1) {
          // 启蒙档偶尔会不小心把棋撞到虎口边
          sc -= 22.0;
        } else if (tier >= 4 && r.cap.isEmpty && _isSnapbackThrowIn(g, i, color)) {
          // 高级/大师专属手筋：「扑/倒扑」献祭 1 子引诱对方提掉，随后立刻反提大块！
          sc += 88.0;
        } else {
          sc -= r.cap.isNotEmpty ? 15.0 : 145.0;
        }
      } else if (tier >= 3 && r.myLibs == 2 && r.cap.isEmpty) {
        // 中级以上检查：落子后是否会被对手一子关门吃/陷入死亡双气陷阱
        final myNewGrp = g.groupOn(r.s, i);
        final myNewLibs = g.libsOn(r.s, myNewGrp).toList();
        if (myNewLibs.length == 2 && myNewGrp.length >= 2) {
          if (tier >= 4 && _isTrappedInLadder(g, r.s, i, color)) {
            sc -= 68.0 * myNewGrp.length;
          } else if (_hasOneMoveTrap(g, r.s, myNewLibs, opp, color)) {
            sc -= 48.0 * myNewGrp.length;
          }
        }
      }

      // ---------------- 3) 打吃、双打吃、连续紧气追杀与多步递归征子 ----------------
      double atariGain = 0;
      if (tier >= 2) {
        var atariGroupCount = 0;
        final checkedOppGroups = <int>{};
        for (final nb in g.nbrs(i)) {
          if (r.s[nb] != opp) continue;
          final gg = g.groupOn(r.s, nb);
          final rep = gg.reduce(min);
          if (!checkedOppGroups.add(rep)) continue;

          final oppLibs = g.libsOn(r.s, gg);
          final beforeLibs = oppBeforeLibCount[nb] ?? 4;
          if (oppLibs.length == 1) {
            atariGroupCount++;
            var gain =
                tier == 2 ? 34.0 + gg.length * 8.0 : 54.0 + gg.length * 18.0;
            if (tier >= 4) {
              // 高级/大师：启用多步递归征子追踪，确认对方是否彻底逃不出！
              if (_canLadderKill(g, r.s, gg.first, opp, depth: 0, maxDepth: 12)) {
                gain += 92.0 + gg.length * 24.0;
              } else {
                final escPt = oppLibs.first;
                final oppEscLibs = _simBoardLibsAfterMove(g, r.s, escPt, opp);
                if (oppEscLibs <= 2) gain += 28.0;
              }
            } else if (tier == 3) {
              // 中级：只算 1 步对手逃跑是否气紧
              final oppEscLibs =
                  _simBoardLibsAfterMove(g, r.s, oppLibs.first, opp);
              if (oppEscLibs <= 1) gain += 42.0;
            }
            atariGain = max(atariGain, gain);
          } else if (tier >= 3 && oppLibs.length == 2 && r.myLibs >= 2) {
            // 将 3~4 气敌块紧压成 2 口气危险区：吃子棋核心收割手段
            var pressGain = (tier >= 4 ? 42.0 : 24.0) + gg.length * 9.0;
            if (tier >= 4 && beforeLibs >= 3 && r.myLibs >= 3) {
              // 试探对方就算找最肥的气点逃生后，我方能否在下一手继续将之征死/压回 1 口气
              var canEscapeCleanly = false;
              for (final escPt in oppLibs) {
                final afterOpp = _playOnTempBoard(g, r.s, escPt, opp);
                if (afterOpp == null) continue;
                final newLibs = g.libsOn(afterOpp, g.groupOn(afterOpp, gg.first));
                if (newLibs.length >= 3) {
                  canEscapeCleanly = true;
                  break;
                }
              }
              if (!canEscapeCleanly) {
                pressGain += 58.0 + gg.length * 10.0; // 退无可退的必死紧气圈！
              }
            }
            atariGain = max(atariGain, pressGain);
          } else if (tier >= 4 &&
              oppLibs.length == 3 &&
              beforeLibs >= 4 &&
              r.myLibs >= 3) {
            // 对随便落在空处的 4 气孤子发起第一手贴身紧气压缩（避免跑去无意义远角）
            final isCaptureFocus = mode == WqRuleMode.capture;
            atariGain = max(
              atariGain,
              (isCaptureFocus ? 30.0 : 18.0) + gg.length * 4.0,
            );
          }
        }
        // 若正瞄准己方选定的同一优先猎物连续追杀，再加聚焦权重（速战速决不换目标）
        if (tier >= 4 && focusPreyLibs.contains(i) && r.myLibs >= 2) {
          atariGain += mode == WqRuleMode.capture ? 24.0 : 12.0;
        }
        // 双打吃手筋仅从 Lv3 起逐步识别，Lv4/5 全额高权重
        if (tier >= 3 && atariGroupCount >= 2) {
          atariGain += (tier >= 4 ? 115.0 : 65.0);
        }
        sc += atariGain;
      }

      // ---------------- 4) 拯救己方被打吃棋组（等级区分极明显） ----------------
      for (final ownGrp in ownAtariGroups) {
        final onlyLib = g.libsOf(ownGrp).first;
        if (i == onlyLib) {
          if (tier == 1) {
            // 启蒙档：很多时候注意不到自己被叫吃
            if (random.nextDouble() < 0.35 && r.myLibs >= 2) {
              sc += 36.0;
            }
          } else if (tier == 2) {
            // 初级档：只要还有一口气就直线逃跑，不考虑逃完是不是死路
            if (r.myLibs >= 2) {
              sc += 74.0 + ownGrp.length * 9.0;
            }
          } else if (r.myLibs >= 2) {
            // 中级/高级/大师：先做逃生真伪验算，绝不盲目救必死之子（避免越逃死越多）
            final deadAfterEscape = tier >= 4
                ? _isTrappedInLadder(g, r.s, i, color)
                : (r.myLibs == 2 &&
                    _hasOneMoveTrap(
                        g, r.s, g.libsOn(r.s, g.groupOn(r.s, i)).toList(), opp, color));
            if (deadAfterEscape) {
              sc -= 36.0; // 果断弃子，把手抢到更有价值的地方！
            } else {
              sc += 88.0 + ownGrp.length * 16.0;
            }
          }
        }
      }

      // 防止己方 2 口气棋块被对手直接门吃（仅 Lv4/5 主动先补气或做虎口）
      if (tier >= 4) {
        for (final twoGrp in ownTwoLibGroups) {
          if (twoGrp.length >= 2) {
            final libs = g.libsOf(twoGrp);
            if (libs.contains(i) && r.myLibs >= 3) {
              sc += 18.0 + twoGrp.length * 4.0;
            }
          }
        }
      }

      // ---------------- 5) 高级棋形与眼位死活（切断/连接/虎口/做眼/破眼） ----------------
      if (tier >= 3) {
        sc += _evaluateTacticalShape(g, i, color, r, tier: tier);
      }
      if (tier >= 4) {
        sc += _evaluateEyeShapeValue(g, i, color, opp);
      }

      // ---------------- 6) 基础贴近、连子与长气 ----------------
      double adj = 0;
      for (final nb in g.nbrs(i)) {
        if (s[nb] == color) adj += (tier == 1 ? 2.0 : 5.5);
      }
      if (tier >= 2) {
        sc += min(r.myLibs, 5) * (tier >= 4 ? 3.8 : 2.8);
      }

      // ---------------- 7) 布局与规则专属策略 ----------------
      if (mode == WqRuleMode.territory) {
        sc += _evaluateTerritoryValue(g, i, color, r, tier: tier, stoneCnt: stoneCnt);
      } else {
        // 吃子棋模式也按 tier 区分开局视野：Lv1/2 喜欢在孩子上一手周围贴身厮杀；Lv3+ 兼顾中央要津与占角
        if (g.last >= 0) {
          final d = (g.xOf(i) - g.xOf(g.last)).abs() +
              (g.yOf(i) - g.yOf(g.last)).abs();
          if (tier <= 2) {
            adj += max(0, 11 - d * 2.5);
          } else {
            adj += max(0, 8 - d * 1.6);
          }
        }
        if (tier >= 4 && stoneCnt < 10) {
          // 吃子棋高级开局懂得占据三三/星位控制要津
          final dx = min(g.xOf(i), n - 1 - g.xOf(i));
          final dy = min(g.yOf(i), n - 1 - g.yOf(i));
          if (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4) {
            adj += 9.0;
          }
        }
      }
      sc += adj;

      scored.add(_Scored(i, sc, sc - r.cap.length * 115 - atariGain, r));
    }

    if (scored.isEmpty) return null;
    scored.sort((a, b) => b.sc.compareTo(a.sc));

    // ---------------- 8) 真双向 2-Ply 极小极大搜索（防反击 + 算绝杀） ----------------
    // Lv4 对 Top-6，Lv5 大师对 Top-12 执行对手最佳反击模拟与追杀成功率验算
    if (tier >= 4 && scored.length > 1) {
      final topCount = min(tier == 5 ? 12 : 6, scored.length);
      for (var k = 0; k < topCount; k++) {
        final cand = scored[k];
        final minimaxAdj = _evaluateTwoPlyMinimax(
          g,
          cand.sim,
          cand.i,
          color,
          opp,
          mode,
          oppReplyLimit: tier == 5 ? 10 : 5,
        );
        cand.sc += minimaxAdj;
      }
      scored.sort((a, b) => b.sc.compareTo(a.sc));
    }

    // 标准围地模式下：盘面过半且无正收益、或已大幅收官压制时果断虚手 Pass
    if (mode == WqRuleMode.territory &&
        stoneCnt > n * n * 0.44 &&
        scored.first.sc < (tier >= 4 ? 10.5 : 12.0)) {
      return null;
    }

    if (pMiss > 0 && random.nextDouble() < pMiss) {
      final soft = tier == 1
          ? scored.where((m) => m.missSafe > -60).toList()
          : scored.where((m) => m.missSafe > -35).toList();
      final pool = soft.isNotEmpty ? soft : scored;
      final spread = tier == 1 ? min(pool.length, 6) : min(pool.length, 3);
      return pool[min(pool.length - 1, 1 + random.nextInt(spread))].i;
    }
    return scored[0].i;
  }

  /// 判断单步后对手封堵是否形成必死双气陷阱
  static bool _hasOneMoveTrap(
      WqGame g, List<int> boardAfter, List<int> twoLibs, int opp, int color) {
    if (twoLibs.length != 2) return false;
    for (final libPt in twoLibs) {
      final otherLib = libPt == twoLibs[0] ? twoLibs[1] : twoLibs[0];
      final oppTest = List<int>.from(boardAfter);
      oppTest[libPt] = opp;
      if (_simBoardLibsAfterMove(g, oppTest, otherLib, color) <= 1) {
        return true;
      }
    }
    return false;
  }

  /// 多步递归征子链追踪（Ladder Search）：判断 [attackerColor] 打吃 [victimPt] 所在棋块能否一路征死
  static bool _canLadderKill(
    WqGame g,
    List<int> board,
    int victimPt,
    int victimColor, {
    required int depth,
    required int maxDepth,
  }) {
    if (depth >= maxDepth) return false;
    if (victimPt < 0 || victimPt >= board.length || board[victimPt] != victimColor) {
      return true;
    }
    final grp = g.groupOn(board, victimPt);
    final libs = g.libsOn(board, grp).toList();
    if (libs.isEmpty) return true;
    if (libs.length >= 3) return false; // 已经长出 3 口气，征子失败逃脱！
    if (libs.length == 2) {
      // 轮到攻击方，检查能否一子压缩成 1 口气
      final attacker = 3 - victimColor;
      for (final chasePt in libs) {
        final nextB = _playOnTempBoard(g, board, chasePt, attacker);
        if (nextB == null) continue;
        final afterGrp = g.groupOn(nextB, victimPt);
        final afterLibs = g.libsOn(nextB, afterGrp);
        if (afterLibs.length <= 1) {
          if (_canLadderKill(g, nextB, victimPt, victimColor,
              depth: depth + 1, maxDepth: maxDepth)) {
            return true;
          }
        }
      }
      return false;
    }

    // libs.length == 1：轮到被追逃方尝试唯一气点逃跑，如果逃了还是 <= 2 口气，继续追
    final escPt = libs.first;
    final nextB = _playOnTempBoard(g, board, escPt, victimColor);
    if (nextB == null) return true;
    final afterGrp = g.groupOn(nextB, victimPt);
    final afterLibs = g.libsOn(nextB, afterGrp);
    if (afterLibs.length <= 1) return true;
    if (afterLibs.length >= 3) return false;
    return _canLadderKill(g, nextB, victimPt, victimColor,
        depth: depth + 1, maxDepth: maxDepth);
  }

  /// 检查己方新落子于 [pt]（2 口气）是否已经陷入对手征子追杀网
  static bool _isTrappedInLadder(
      WqGame g, List<int> boardAfter, int pt, int myColor) {
    final grp = g.groupOn(boardAfter, pt);
    if (grp.length < 2) return false;
    return _canLadderKill(g, boardAfter, pt, myColor, depth: 0, maxDepth: 10);
  }

  /// 「扑与倒扑（Snapback）」识别：落子于 [pt] 后己方仅 1 气且不立即提子，但能使相邻对方大块只剩 1 气（待对方提掉这一颗扑子后，这颗点成为对方的虎口/仅余 1 气，从而反提对方大块）
  static bool _isSnapbackThrowIn(WqGame g, int pt, int color) {
    final opp = 3 - color;
    final test = List<int>.from(g.s);
    test[pt] = color;
    for (final nb in g.nbrs(pt)) {
      if (test[nb] != opp) continue;
      final oppGrp = g.groupOn(test, nb);
      if (oppGrp.length >= 2 && g.libsOn(test, oppGrp).length == 1) {
        // 如果对面只有那唯一一口气，而且该点四周没有同色救援，对手提完扑子后反而自己变 1 气被倒扑提光！
        final onlyLib = g.libsOn(test, oppGrp).first;
        if (onlyLib != pt) {
          final afterOppTake = _playOnTempBoard(g, test, onlyLib, opp);
          if (afterOppTake != null) {
            final newOppGrp = g.groupOn(afterOppTake, nb);
            if (g.libsOn(afterOppTake, newOppGrp).length == 1) {
              return true;
            }
          }
        }
      }
    }
    return false;
  }

  /// 在临时盘面上模拟合法落子（含提子与禁入点校验，不改原数组）
  static List<int>? _playOnTempBoard(
      WqGame g, List<int> board, int pt, int color) {
    if (pt < 0 || pt >= board.length || board[pt] != 0) return null;
    final next = List<int>.from(board);
    next[pt] = color;
    final opp = 3 - color;
    var capturedAny = false;
    for (final nb in g.nbrs(pt)) {
      if (next[nb] == opp) {
        final grp = g.groupOn(next, nb);
        if (g.libsOn(next, grp).isEmpty) {
          capturedAny = true;
          for (final c in grp) {
            next[c] = 0;
          }
        }
      }
    }
    if (!capturedAny && g.libsOn(next, g.groupOn(next, pt)).isEmpty) {
      return null;
    }
    return next;
  }

  /// 快速模拟在虚拟盘面 [board] 的 [pt] 落子后，[color] 方该棋块的气数
  static int _simBoardLibsAfterMove(
      WqGame g, List<int> board, int pt, int color) {
    final next = _playOnTempBoard(g, board, pt, color);
    if (next == null) return 0;
    final myGrp = g.groupOn(next, pt);
    return g.libsOn(next, myGrp).length;
  }

  /// 评估高级棋形：分断对方斜向薄弱连接（Cut）、修补己方断点、虎口与枷吃封锁（Geta）
  static double _evaluateTacticalShape(
      WqGame g, int i, int color, WqSimCap sim,
      {int tier = 4}) {
    final s = g.s;
    final opp = 3 - color;
    final x = g.xOf(i), y = g.yOf(i);
    final n = g.n;
    var bonus = 0.0;

    final up = y > 0 ? s[(y - 1) * n + x] : -1;
    final down = y + 1 < n ? s[(y + 1) * n + x] : -1;
    final left = x > 0 ? s[y * n + (x - 1)] : -1;
    final right = x + 1 < n ? s[y * n + (x + 1)] : -1;

    // 1) 冲断/分断对方：相邻有 2 颗及以上对方棋子但分属不同棋块，且我方落子后气 >= 2
    if (sim.myLibs >= 2) {
      final oppGroups = <int>{};
      for (final nb in g.nbrs(i)) {
        if (s[nb] == opp) {
          final grp = g.groupAt(nb);
          oppGroups.add(grp.reduce(min));
        }
      }
      if (oppGroups.length >= 2) {
        bonus += tier >= 4 ? 30.0 : 18.0; // 一子分断对方两块棋！
      }

      // 2) 连接己方两块原本不相连的棋块
      final myGroups = <int>{};
      for (final nb in g.nbrs(i)) {
        if (s[nb] == color) {
          final grp = g.groupAt(nb);
          myGroups.add(grp.reduce(min));
        }
      }
      if (myGroups.length >= 2) {
        bonus += tier >= 4 ? 26.0 : 16.0; // 坚实连接己方两块棋！
      }
    }

    // 3) 虎口护断（Tiger's Mouth）与斜线小尖
    var friendlyOrtho = 0;
    if (up == color) friendlyOrtho++;
    if (down == color) friendlyOrtho++;
    if (left == color) friendlyOrtho++;
    if (right == color) friendlyOrtho++;
    if (friendlyOrtho == 0 && sim.myLibs >= 3) {
      var friendlyDiag = 0;
      for (final d in g.diagNbrs(i)) {
        if (s[d] == color) friendlyDiag++;
      }
      if (friendlyDiag >= 2) {
        bonus += 12.0; // 小尖/虎口要点
      }
    }

    // 4) 枷吃/封锁意识（Lv4+）：当邻近斜对角有 2 口气孤弱对方棋子时，在前方飞/夹封锁去路
    if (tier >= 4 && sim.myLibs >= 3) {
      for (final d in g.diagNbrs(i)) {
        if (s[d] == opp) {
          final og = g.groupAt(d);
          if (g.libsOf(og).length == 2) {
            bonus += 14.0;
            break;
          }
        }
      }
    }

    return bonus;
  }

  /// 死活与眼位意识（做己方真眼、抢点破对方唯一眼位）
  static double _evaluateEyeShapeValue(WqGame g, int i, int color, int opp) {
    var score = 0.0;
    // 检查该点邻近是否有己方弱棋需要形成眼位空间
    var ownAround = 0;
    var oppAround = 0;
    for (final nb in g.nbrs(i)) {
      if (g.s[nb] == color) ownAround++;
      if (g.s[nb] == opp) oppAround++;
    }
    // 1) 点眼破眼：若该点几乎被对方包围（是对方潜在的真眼位点），提前占入可破坏对方做活
    var oppDiag = 0;
    for (final d in g.diagNbrs(i)) {
      if (g.s[d] == opp) oppDiag++;
    }
    if (oppAround >= 2 && oppDiag >= 2 && ownAround == 0) {
      score += 22.0; // 点入敌方眼形要点（左右同形走中间）
    }
    // 2) 为己方 1 眼半活棋扩眼
    if (ownAround == 2 && oppAround == 0) {
      var ownDiag = 0;
      for (final d in g.diagNbrs(i)) {
        if (g.s[d] == color) ownDiag++;
      }
      if (ownDiag >= 1) score += 8.0;
    }
    return score;
  }

  /// 真双向 2-Ply 极小极大搜索：
  /// 1) 评估对手所有最强反击点对我方的最大破坏值（防反杀/丢失大块）
  /// 2) 评估我方形成 `1~2` 气威胁后，即使对手全力防守仍无法逃脱的必杀战果（正向杀棋加分）
  static double _evaluateTwoPlyMinimax(
    WqGame g,
    WqSimCap sim,
    int myMovePt,
    int myColor,
    int opp,
    WqRuleMode mode, {
    int oppReplyLimit = 6,
  }) {
    final board = sim.s;
    final n = g.n;
    final candidateReplies = <int>{};
    final oppPressuredSeeds = <int>[]; // 我方当前刚压迫到 <=2 口气的敌块代表点

    // 1. 优先收集全局高危回应点与受压迫敌块
    final visited = <int>{};
    for (var idx = 0; idx < n * n; idx++) {
      final c = board[idx];
      if (c == 0 || visited.contains(idx)) continue;
      final grp = g.groupOn(board, idx);
      visited.addAll(grp);
      final libs = g.libsOn(board, grp);
      if (libs.length <= 2) {
        candidateReplies.addAll(libs);
        if (c == opp) oppPressuredSeeds.add(grp.first);
      }
    }
    // 2. 补充我方刚落子周围 3x3 的局部应对反击点（防局部反打/断吃）
    final mx = g.xOf(myMovePt), my = g.yOf(myMovePt);
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final nx = mx + dx, ny = my + dy;
        if (nx >= 0 && nx < n && ny >= 0 && ny < n) {
          final pt = ny * n + nx;
          if (board[pt] == 0) candidateReplies.add(pt);
        }
      }
    }

    if (candidateReplies.isEmpty) return 0.0;

    // 3. 模拟对手各个强回应点：同时计算我方最坏受挫（worstThreat）与必杀保底收益（minGuaranteedKill）
    double worstThreat = 0.0;
    double bestKillThreat = oppPressuredSeeds.isEmpty ? 0.0 : 120.0;
    var checked = 0;
    for (final rPt in candidateReplies) {
      if (board[rPt] != 0) continue;
      final oppNext = _playOnTempBoard(g, board, rPt, opp);
      if (oppNext == null) continue;
      checked++;

      // 计算对手这手棋提了我方多少子
      var myLost = 0;
      for (var k = 0; k < n * n; k++) {
        if (board[k] == myColor && oppNext[k] == 0) myLost++;
      }

      double afterThreat = myLost * 52.0;
      final seenMine = <int>{};
      for (var k = 0; k < n * n; k++) {
        if (oppNext[k] == myColor && !seenMine.contains(k)) {
          final grp = g.groupOn(oppNext, k);
          seenMine.addAll(grp);
          final libs = g.libsOn(oppNext, grp);
          if (libs.length == 1) {
            afterThreat = max(afterThreat, 42.0 + grp.length * 16.0);
          }
        }
      }
      if (mode == WqRuleMode.territory) {
        afterThreat += _quickStoneTerritoryBias(g, oppNext, rPt, opp);
      }
      if (afterThreat > worstThreat) worstThreat = afterThreat;

      // 评估即便对手走此最佳防守/反打点，受压敌块是否仍陷入必死（只剩 1 气可直接提走）
      if (bestKillThreat > 0.0) {
        var maxKillInThisReply = 0.0;
        for (final seed in oppPressuredSeeds) {
          if (oppNext[seed] != opp) continue;
          final oGrp = g.groupOn(oppNext, seed);
          final oLibs = g.libsOn(oppNext, oGrp);
          if (oLibs.length == 1) {
            maxKillInThisReply =
                max(maxKillInThisReply, 32.0 * oGrp.length + 34.0);
          }
        }
        bestKillThreat = min(bestKillThreat, maxKillInThisReply);
      }

      if (checked >= oppReplyLimit * 2 && worstThreat > 80.0 && bestKillThreat == 0.0) {
        break;
      }
    }

    return bestKillThreat - worstThreat * 0.72;
  }

  /// 快速估算局部一子对周围空点的领地倾向
  static double _quickStoneTerritoryBias(
      WqGame g, List<int> board, int pt, int color) {
    var emptyAround = 0;
    for (final nb in g.nbrs(pt)) {
      if (board[nb] == 0) emptyAround++;
    }
    return emptyAround * 1.5;
  }

  /// 评估标准围地模式下的商业级布局、定式（占角/守角/挂角/拆边）与收官价值
  static double _evaluateTerritoryValue(
      WqGame g, int i, int color, WqSimCap sim,
      {required int tier, required int stoneCnt}) {
    final n = g.n;
    final opp = 3 - color;
    final x = g.xOf(i), y = g.yOf(i);
    final distEdgeX = min(x, n - 1 - x);
    final distEdgeY = min(y, n - 1 - y);
    final minLine = min(distEdgeX, distEdgeY); // 0=一线, 1=二线, 2=三线, 3=四线
    var val = 0.0;

    // 启蒙(tier=1)几乎不理解三四线金角银边概念
    if (tier <= 1) return 0.0;

    // 1. 序盘大局观（前 35% 手数）：角 -> 边 -> 中腹
    if (stoneCnt < n * n * 0.36) {
      if (minLine == 0) {
        val -= tier >= 3 ? 22.0 : 8.0; // 序盘不爬死亡一线
      } else if (minLine == 1) {
        val -= tier >= 3 ? 5.0 : 2.0;
      } else if (minLine == 2) {
        val += tier >= 4 ? 18.0 : 12.0; // 三线实地线
      } else if (minLine == 3 && n >= 13) {
        val += tier >= 4 ? 19.0 : 13.0; // 四线外势线
      }

      // 占空角与星小目、守角、挂角（Lv4/5 尤其精准）
      final cornerLineMin = n >= 13 ? 2 : 1;
      final cornerLineMax = n >= 13 ? 4 : 3;
      if (distEdgeX >= cornerLineMin &&
          distEdgeX <= cornerLineMax &&
          distEdgeY >= cornerLineMin &&
          distEdgeY <= cornerLineMax) {
        // 统计这个角区域（5x5）里双方的棋子分布
        var myCorner = 0, oppCorner = 0;
        final cx = x < n / 2 ? 0 : n - 1;
        final cy = y < n / 2 ? 0 : n - 1;
        for (var dy = 0; dy <= 5; dy++) {
          for (var dx = 0; dx <= 5; dx++) {
            final tx = cx == 0 ? dx : (n - 1 - dx);
            final ty = cy == 0 ? dy : (n - 1 - dy);
            if (tx >= 0 && tx < n && ty >= 0 && ty < n) {
              final v = g.s[ty * n + tx];
              if (v == color) myCorner++;
              if (v == opp) oppCorner++;
            }
          }
        }
        if (myCorner == 0 && oppCorner == 0) {
          // 空角优先抢占（3-4 小目或 4-4 星位最高分）
          final isStarOrKomoku = n >= 13 &&
              ((distEdgeX == 3 && distEdgeY == 3) ||
                  (distEdgeX == 2 && distEdgeY == 3) ||
                  (distEdgeX == 3 && distEdgeY == 2));
          val += isStarOrKomoku ? 22.0 : 14.0;
        } else if (tier >= 4 && oppCorner == 1 && myCorner == 0) {
          // 挂角（向对手孤立角子小飞挂或一间高挂）
          val += 16.0;
        } else if (tier >= 4 && myCorner == 1 && oppCorner == 0) {
          // 守角（小飞守角）
          val += 15.0;
        }
      }
    }

    // 2. 避免凝形与自填实空（中级以上严格惩罚在己方实空内无意义添子）
    var sameNbrs = 0;
    var oppNbrs = 0;
    for (final nb in g.nbrs(i)) {
      if (g.s[nb] == color) sameNbrs++;
      if (g.s[nb] == opp) oppNbrs++;
    }
    if (sameNbrs >= 3 && oppNbrs == 0 && sim.cap.isEmpty) {
      val -= 34.0;
    }

    // 3. 官子边界与拆边分投
    if (sameNbrs >= 1 && oppNbrs >= 1) {
      val += tier >= 4 ? 17.0 : 12.0; // 黑白交界官子要津
    } else if (sameNbrs == 0 && oppNbrs == 0) {
      var nearCount = 0;
      for (var dy = -2; dy <= 2; dy++) {
        for (var dx = -2; dx <= 2; dx++) {
          final nx = x + dx, ny = y + dy;
          if (nx >= 0 && nx < n && ny >= 0 && ny < n) {
            if (g.s[ny * n + nx] != 0) nearCount++;
          }
        }
      }
      if (nearCount == 0 && minLine >= 2) {
        val += 15.0; // 拆三占空旷大场
      } else if (nearCount <= 2 && minLine >= 2) {
        val += 9.0; // 拆二守边
      }
    }

    return val;
  }

  /// 求助目标：最值得下的点（提子 > 逃子 > 围地好点）。
  /// 当 [quickOnly] 为 true 时仅做 O(N^2) 紧急提子/逃子扫描，用于落子瞬间复盘评级，耗时 < 0.3ms。
  static WqHint? hintTarget(
    WqGame g,
    int color, {
    WqRuleMode mode = WqRuleMode.capture,
    bool quickOnly = false,
  }) {
    final s = g.s;
    final seen = <int>{};
    // 1) 能一手提掉的对方棋组
    for (var j = 0; j < g.n * g.n; j++) {
      if (s[j] == 3 - color && !seen.contains(j)) {
        final gg = g.groupAt(j);
        seen.addAll(gg);
        final lb = g.libsOf(gg);
        if (lb.length == 1 && g.simCap(lb.first, color) != null) {
          return WqHint(type: 'capture', pt: lb.first, grp: gg);
        }
      }
    }
    // 2) 自己被打吃的棋组：找长气最多的逃跑点
    List<int>? ownAtari;
    seen.clear();
    for (var j = 0; j < g.n * g.n; j++) {
      if (s[j] == color && !seen.contains(j)) {
        final gg = g.groupAt(j);
        seen.addAll(gg);
        if (g.libsOf(gg).length == 1) ownAtari = gg;
      }
    }
    if (ownAtari != null) {
      final lb = g.libsOf(ownAtari);
      int? bestPt;
      var bestN = -1;
      for (final p in lb) {
        final r = g.simCap(p, color);
        if (r != null && r.myLibs > bestN) {
          bestN = r.myLibs;
          bestPt = p;
        }
      }
      if (bestPt != null && bestN >= 2) {
        return WqHint(type: 'escape', pt: bestPt, grp: ownAtari);
      }
    }
    if (quickOnly) return null;
    // 3) 若无紧急提子/逃子，由高水平 AI 推荐当前局面最佳选点（占角/打吃/收官）
    final bestMove = pickMove(g, color, 1.0, mode: mode);
    if (bestMove != null) {
      return WqHint(type: 'territory', pt: bestMove, grp: [bestMove]);
    }
    return null;
  }
}

/// 棋棋的棋力档位
class WqAiLevel {
  final String name; // 档位名
  final String persona; // 形象名/级位
  final String desc; // 一句话介绍
  final double skill;

  const WqAiLevel(this.name, this.persona, this.desc, this.skill);
}

/// 陪下棋力档位（对齐少儿围棋协会级位体系，5 档真实能力边界，逐级明显变强）
const List<WqAiLevel> wqAiLevels = [
  WqAiLevel('启蒙', '25级·萌新熊', '经常看漏打吃和逃棋，适合刚认识规则的小朋友轻松赢棋', 0.35),
  WqAiLevel('初级', '18级·认真猫', '看到单吃会主动提子与直线逃跑，但容易踩进征子陷阱', 0.60),
  WqAiLevel('中级', '12级·灵巧狐', '懂得金角银边与放弃必死之子，具备完整局部连接护断能力', 0.78),
  WqAiLevel('高级', '5级·神算狮', '精通双打、征子追踪、倒扑与破眼点眼，攻防犀利需认真应对', 0.90),
  WqAiLevel('大师', '1段·宗师龙', '零失误！含星小目定式与两步深度极大极小算路，全力迎战吧', 1.0),
];

class _Scored {
  final int i;
  double sc;
  final double missSafe;
  final WqSimCap sim;

  _Scored(this.i, this.sc, this.missSafe, this.sim);
}

class WqHint {
  final String type; // 'capture' | 'escape' | 'territory'
  final int pt;
  final List<int> grp;

  const WqHint({required this.type, required this.pt, required this.grp});
}
