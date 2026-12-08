import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/quiz_repository.dart';

/// The daily guilt trips on top of Afazeres: no quiz answered today, no
/// exercise logged today. Each knows whether it's done and how long the
/// streak at stake is.
class DailyNags {
  DailyNags._();

  static final DailyNags instance = DailyNags._();

  SupabaseClient get _client => Supabase.instance.client;

  /// Null until checked; false = nag.
  final ValueNotifier<bool?> gymDoneToday = ValueNotifier(null);

  /// Consecutive days before today with a quiz answered / a workout
  /// logged: what today would break.
  final ValueNotifier<int> quizStreak = ValueNotifier(0);
  final ValueNotifier<int> gymStreak = ValueNotifier(0);

  static String _key(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  /// Days in a row ending yesterday (or today) found in [days].
  static int _streak(Set<String> days) {
    var d = _today;
    if (!days.contains(_key(d))) d = d.subtract(const Duration(days: 1));
    var n = 0;
    while (days.contains(_key(d))) {
      n++;
      d = DateTime(d.year, d.month, d.day - 1);
    }
    return n;
  }

  Future<void> refresh() async {
    await Future.wait([
      QuizRepository.instance.refreshDoneToday(),
      _gym(),
      _quizStreak(),
    ]);
  }

  Future<void> _gym() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      gymDoneToday.value = null;
      return;
    }
    try {
      final from = _key(_today.subtract(const Duration(days: 60)));
      final rows = await _client
          .from('gym_entries')
          .select('entry_date')
          .eq('user_id', uid)
          .gte('entry_date', from);
      final days = {
        for (final r in rows) '${r['entry_date']}'.substring(0, 10),
      };
      gymDoneToday.value = days.contains(_key(_today));
      gymStreak.value = _streak(days);
    } catch (e) {
      debugPrint('Gym done-today check failed: $e');
      gymDoneToday.value ??= null;
    }
  }

  Future<void> _quizStreak() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    try {
      final from = _today.subtract(const Duration(days: 60)).toUtc();
      final rows = await _client
          .from('quiz_attempts')
          .select('created_at')
          .eq('user_id', uid)
          .gte('created_at', from.toIso8601String());
      final days = {
        for (final r in rows)
          _key(DateTime.parse('${r['created_at']}').toLocal()),
      };
      quizStreak.value = _streak(days);
    } catch (_) {}
  }
}

/// One guilt card. Gets louder as the day runs out: the mascot goes from
/// hopeful to crying, the copy from a nudge to a plea, and from 18:00 it
/// shakes every few seconds.
class NagCard extends StatefulWidget {
  final ValueListenable<bool?> done;
  final ValueListenable<int> streak;
  final NagCopy copy;
  final List<Color> colors;
  final IconData icon;
  final VoidCallback onTap;

  /// Side padding: 20 on its own, 0 inside a list that already pads.
  final double horizontalPadding;

  const NagCard._({
    required this.done,
    required this.streak,
    required this.copy,
    required this.colors,
    required this.icon,
    required this.onTap,
    this.horizontalPadding = 20,
  });

  factory NagCard.quiz({
    required VoidCallback onTap,
    double horizontalPadding = 20,
  }) => NagCard._(
    done: QuizRepository.instance.doneToday,
    streak: DailyNags.instance.quizStreak,
    copy: NagCopy.quiz,
    colors: const [Color(0xFF5B6BC0), Color(0xFF7E57C2)],
    icon: Icons.quiz_rounded,
    onTap: onTap,
    horizontalPadding: horizontalPadding,
  );

  factory NagCard.gym({
    required VoidCallback onTap,
    double horizontalPadding = 20,
  }) => NagCard._(
    done: DailyNags.instance.gymDoneToday,
    streak: DailyNags.instance.gymStreak,
    copy: NagCopy.gym,
    colors: const [Color(0xFFD84315), Color(0xFFE53935)],
    icon: Icons.fitness_center_rounded,
    onTap: onTap,
    horizontalPadding: horizontalPadding,
  );

  @override
  State<NagCard> createState() => _NagCardState();
}

class _NagCardState extends State<NagCard> with SingleTickerProviderStateMixin {
  late final AnimationController _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  );
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Once a minute: the countdown, the mood, and (late) a shake.
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      setState(() {});
      if (_level >= 2 && widget.done.value == false) _shake.forward(from: 0);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _level >= 1) _shake.forward(from: 0);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _shake.dispose();
    super.dispose();
  }

  /// 0 before noon, 1 afternoon, 2 from 18:00, 3 from 21:00.
  int get _level {
    final h = DateTime.now().hour;
    return h >= 21
        ? 3
        : h >= 18
        ? 2
        : h >= 12
        ? 1
        : 0;
  }

  String get _left {
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day + 1);
    final d = end.difference(now);
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return h > 0 ? '${h}h${m.toString().padLeft(2, '0')}' : '$m min';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool?>(
      valueListenable: widget.done,
      builder: (context, done, _) {
        if (done != false) return const SizedBox.shrink();
        return ValueListenableBuilder<int>(
          valueListenable: widget.streak,
          builder: (context, streak, _) => _card(streak),
        );
      },
    );
  }

  Widget _card(int streak) {
    final level = _level;
    final copy = widget.copy;
    // Same pick all day, different tomorrow.
    final now = DateTime.now();
    final seed = now.year * 400 + now.month * 31 + now.day + copy.index * 7;
    final lines = copy.lines[level];
    final line = lines[Random(seed).nextInt(lines.length)];
    final title = streak > 0
        ? copy.streakTitle(streak, level)
        : copy.titles[level];

    return AnimatedBuilder(
      animation: _shake,
      builder: (context, child) {
        final t = _shake.value;
        final dx = sin(t * pi * 6) * 8 * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          widget.horizontalPadding,
          0,
          widget.horizontalPadding,
          12,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: widget.onTap,
            child: Ink(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: widget.colors),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: widget.colors.first.withValues(
                      alpha: 0.25 + 0.1 * level,
                    ),
                    blurRadius: 10 + 4.0 * level,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      const ['🥺', '😟', '😢', '😭'][level],
                      style: const TextStyle(fontSize: 34),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          line,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    widget.icon,
                                    size: 16,
                                    color: widget.colors.first,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    copy.cta,
                                    style: TextStyle(
                                      color: widget.colors.first,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            const Icon(
                              Icons.hourglass_bottom_rounded,
                              size: 14,
                              color: Colors.white70,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              '$_left restantes',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What each nag says, per level (morning, afternoon, evening, night).
enum NagCopy {
  quiz(
    cta: 'Fazer o quiz',
    titles: [
      'O quiz de hoje está te esperando',
      'Ainda nenhuma questão hoje...',
      'Você esqueceu de mim?',
      'Último aviso: o quiz de hoje',
    ],
    lines: [
      [
        'Só umas questões. Leva menos tempo que rolar o feed.',
        'Bom dia! Que tal aquecer o cérebro?',
      ],
      [
        'A aprovação não vem sozinha. Nem as questões.',
        'Já é tarde. As questões estão ficando tristes.',
        'Seus concorrentes já fizeram o quiz de hoje.',
      ],
      [
        'Eu fiquei o dia inteiro aqui. Esperando. Sozinho.',
        'Lembra quando você disse que ia estudar todo dia?',
        'Não é nada pessoal, mas estou decepcionado.',
      ],
      [
        'O dia está acabando e você nem olhou para mim.',
        'Se não for hoje, vai ser quando? Amanhã você diz isso de novo.',
        'Uma questão. Só uma. Por favor.',
      ],
    ],
  ),
  gym(
    cta: 'Registrar treino',
    titles: [
      'Dia de treino!',
      'Nenhum exercício hoje ainda',
      'Os pesos sentem sua falta',
      'O dia está acabando e o treino não veio',
    ],
    lines: [
      [
        'O corpo que você quer começa com um treino hoje.',
        'Bora? Nem que seja rapidinho.',
      ],
      [
        'O sofá está ganhando de você hoje.',
        'A academia não vai até você. Infelizmente.',
        'Seu eu do futuro está pedindo para você ir.',
      ],
      [
        'Os halteres perguntaram por você. Eu disse que não sabia.',
        'Cada dia sem treino é um dia a mais para recomeçar.',
        'Ainda dá tempo. Mas está acabando.',
      ],
      [
        'Já que não foi à academia, pelo menos umas flexões?',
        'Hoje vai ficar em branco no histórico. Ou não?',
        'Prometa para mim que amanhã é diferente.',
      ],
    ],
  );

  final String cta;
  final List<String> titles;
  final List<List<String>> lines;

  const NagCopy({
    required this.cta,
    required this.titles,
    required this.lines,
  });

  String streakTitle(int streak, int level) {
    final days = '$streak ${streak == 1 ? 'dia' : 'dias'}';
    return switch (level) {
      0 => 'Sua sequência de $days continua hoje?',
      1 => 'Não deixe sua sequência de $days morrer',
      2 => 'Sua sequência de $days está em perigo!',
      _ => 'Sua sequência de $days vai acabar à meia-noite',
    };
  }
}
