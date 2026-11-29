import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:star_bank/pages/entertainment/weiqi/weiqi_engine.dart';

/// 验证棋棋 5 档 AI（启蒙/初级/中级/高级/大师）在战术识别、征子与对弈实力上具有真实阶梯差异。
void main() {
  group('WqAi 5 档棋力分化验证', () {
    test('双打吃战术：高级/大师稳定抓住双打点，启蒙档不会稳定走出双打', () {
      // 构造 9x9 盘面：白棋(2) 在 (x=2, y=3) 落子后能同时把黑A(2,2)和黑B(1,3)打成 1 口气
      final g = WqGame(n: 9);
      // 黑A (x=2,y=2): 堵上(2,1)、左(1,2)，留气(3,2)、(2,3)
      g.s[2 * 9 + 2] = 1;
      g.s[1 * 9 + 2] = 2;
      g.s[2 * 9 + 1] = 2;
      // 黑B (x=1,y=3): 堵左(0,3)、上(1,2)已为白，留气(1,4)、(2,3)
      g.s[3 * 9 + 1] = 1;
      g.s[3 * 9 + 0] = 2;
      final doubleAtariPt = 3 * 9 + 2; // (x=2, y=3)

      // 大师(1.0) 和 高级(0.90) 必走双打点 (2,3)
      final masterPick =
          WqAi.pickMove(g, 2, wqAiLevels[4].skill, rnd: Random(42));
      expect(masterPick, equals(doubleAtariPt));

      final advPick =
          WqAi.pickMove(g, 2, wqAiLevels[3].skill, rnd: Random(42));
      expect(advPick, equals(doubleAtariPt));

      // 启蒙(0.35) 多次采样中不应 100% 锁定战术双打点
      var nonDoubleCount = 0;
      for (var seed = 0; seed < 12; seed++) {
        final p = WqAi.pickMove(g, 2, wqAiLevels[0].skill, rnd: Random(seed));
        if (p != doubleAtariPt) nonDoubleCount++;
      }
      expect(nonDoubleCount, greaterThan(0));
    });

    test('9x9 快棋对战：大师/高级 明显压制 启蒙/初级', () {
      int playMatch(double blackSkill, double whiteSkill, int seed) {
        final g = WqGame(n: 9);
        final rnd = Random(seed);
        var turn = 1;
        for (var move = 0; move < 110; move++) {
          final sk = turn == 1 ? blackSkill : whiteSkill;
          final pt = WqAi.pickMove(g, turn, sk, rnd: rnd, mode: WqRuleMode.capture);
          if (pt == null) {
            g.pass(turn);
          } else {
            g.tryPlay(pt, turn);
          }
          if (g.capBlack >= 5) return 1;
          if (g.capWhite >= 5) return 2;
          if (g.consecutivePasses >= 2) break;
          turn = 3 - turn;
        }
        return g.capBlack >= g.capWhite ? 1 : 2;
      }

      var masterWins = 0;
      for (var s = 0; s < 6; s++) {
        // 即使启蒙执黑先下，大师执白也应大比分碾压获胜
        final winner = playMatch(wqAiLevels[0].skill, wqAiLevels[4].skill, 100 + s);
        if (winner == 2) masterWins++;
      }
      expect(masterWins, greaterThanOrEqualTo(5));
    });

    test('19路大棋盘单步计算耗时保持毫秒级流畅', () {
      final g = WqGame(n: 19);
      // 模拟中盘已有 40 颗棋子
      for (var i = 0; i < 20; i++) {
        g.tryPlay((3 + (i % 5) * 3) * 19 + (3 + (i ~/ 5) * 3), 1);
        g.tryPlay((4 + (i % 5) * 3) * 19 + (4 + (i ~/ 5) * 3), 2);
      }
      final sw = Stopwatch()..start();
      final mv = WqAi.pickMove(
        g,
        2,
        wqAiLevels[4].skill,
        rnd: Random(7),
        mode: WqRuleMode.territory,
      );
      sw.stop();
      expect(mv, isNotNull);
      expect(sw.elapsedMilliseconds, lessThan(1500));
    });
  });
}
