import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show FontVariation, ImageFilter;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Gym chronometer: free count-up, AMRAP, EMOM, Tabata and custom
/// intervals. Dark, big digits with a glitch effect, meant to be read
/// from across the room on an iPad. Works with taps and with a hardware
/// keyboard (shortcuts listed under "?").
class GymChronoScreen extends StatefulWidget {
  const GymChronoScreen({super.key});

  @override
  State<GymChronoScreen> createState() => _GymChronoScreenState();
}

// ── PALETTE ──
const _bg = Color(0xFF0D0D0F);
const _surface = Color(0xFF1C1C22);
const _surface2 = Color(0xFF26262E);
const _accent = Color(0xFF00E5FF);
const _amber = Color(0xFFFF6B2B);
const _green = Color(0xFF39FF6A);
const _text = Color(0xFFF0F0F5);
const _muted = Color(0xFF6B6B7E);

enum _Mode { free, amrap, emom, tabata, custom }

enum _TimerColor { white, cyan, amber, green, red }

const _colorValues = {
  _TimerColor.white: Color(0xFFF0F0F5),
  _TimerColor.cyan: _accent,
  _TimerColor.amber: _amber,
  _TimerColor.green: _green,
  _TimerColor.red: Color(0xFFFF3A5C),
};

const _modeTabLabels = {
  _Mode.free: 'Free',
  _Mode.amrap: 'AMRAP',
  _Mode.emom: 'EMOM',
  _Mode.tabata: 'Tabata',
  _Mode.custom: 'Custom',
};

const _tabataWork = 20;
const _tabataRest = 10;
const _tabataRounds = 8;
const _prefsKey = 'gym_chrono_v1';

TextStyle _inter(
  double size, {
  double weight = 400,
  Color color = _text,
  double letterSpacing = 0,
  double? height,
}) {
  return TextStyle(
    fontFamily: 'Inter',
    fontSize: size,
    fontWeight: FontWeight.values[((weight / 100).round() - 1).clamp(0, 8)],
    fontVariations: [FontVariation('wght', weight)],
    color: color,
    letterSpacing: letterSpacing,
    height: height,
  );
}

TextStyle _bebas(double size, {Color color = _text, double letterSpacing = 0}) {
  return TextStyle(
    fontFamily: 'BebasNeue',
    fontSize: size,
    color: color,
    letterSpacing: letterSpacing,
  );
}

/// CSS blur radius -> Flutter blurRadius (CSS sigma is blur / 2).
double _cssBlur(double b) => math.max(0, (b / 2 - 0.5) / 0.57735);

// ── SOUND ──

/// One tone of a beep: [freq] Hz starting at [at] seconds, lasting [dur],
/// with gain falling exponentially from [vol] to 0.001 (as the web
/// version's Web Audio envelope).
class _Tone {
  final double freq, dur, vol, at;
  final bool square;
  const _Tone(this.freq, this.dur, {this.vol = 0.4, this.at = 0, this.square = false});
}

/// Short beeps synthesized into WAV once and kept loaded, one player per
/// sound so they start without decode latency. Mixes with music already
/// playing (gym playlist keeps going).
class _Beeper {
  final Map<String, AudioPlayer> _players = {};
  bool _ready = false;

  static const sounds = <String, List<_Tone>>{
    'start': [_Tone(660, 0.1), _Tone(880, 0.15, at: 0.1)],
    'round': [
      _Tone(440, 0.08),
      _Tone(440, 0.08, at: 0.13),
      _Tone(660, 0.25, at: 0.26),
    ],
    'finish': [
      _Tone(440, 0.25),
      _Tone(550, 0.25, at: 0.15),
      _Tone(660, 0.25, at: 0.3),
      _Tone(770, 0.25, at: 0.5),
    ],
    'urgent': [_Tone(1200, 0.07, vol: 0.3, square: true)],
    'click': [_Tone(660, 0.08, vol: 0.2)],
    'clickLow': [_Tone(330, 0.08, vol: 0.2)],
    'color0': [_Tone(500, 0.08, vol: 0.2)],
    'color1': [_Tone(580, 0.08, vol: 0.2)],
    'color2': [_Tone(660, 0.08, vol: 0.2)],
    'color3': [_Tone(740, 0.08, vol: 0.2)],
    'color4': [_Tone(820, 0.08, vol: 0.2)],
  };

  Future<void> init() async {
    final ctx = AudioContextConfig(
      focus: AudioContextConfigFocus.mixWithOthers,
    ).build();
    for (final entry in sounds.entries) {
      try {
        final p = AudioPlayer();
        await p.setAudioContext(ctx);
        await p.setReleaseMode(ReleaseMode.stop);
        await p.setSourceBytes(_wav(entry.value), mimeType: 'audio/wav');
        _players[entry.key] = p;
      } catch (_) {}
    }
    _ready = true;
  }

  void play(String name) {
    if (!_ready) return;
    final p = _players[name];
    if (p == null) return;
    () async {
      try {
        await p.stop();
        await p.resume();
      } catch (_) {}
    }();
  }

  void dispose() {
    for (final p in _players.values) {
      p.dispose();
    }
  }

  static Uint8List _wav(List<_Tone> tones) {
    const rate = 22050;
    final total = tones.map((t) => t.at + t.dur).reduce(math.max) + 0.02;
    final n = (total * rate).ceil();
    final buf = Float64List(n);
    for (final t in tones) {
      final start = (t.at * rate).round();
      final len = (t.dur * rate).round();
      final k = math.log(0.001 / t.vol) / t.dur;
      for (var i = 0; i < len && start + i < n; i++) {
        final time = i / rate;
        final phase = 2 * math.pi * t.freq * time;
        final wave = t.square ? (math.sin(phase) >= 0 ? 1.0 : -1.0) : math.sin(phase);
        // 3ms release so the cut at the end doesn't click.
        final release = math.min(1.0, (len - i) / (rate * 0.003));
        buf[start + i] += wave * t.vol * math.exp(k * time) * release;
      }
    }
    final data = ByteData(44 + n * 2);
    void str(int off, String s) {
      for (var i = 0; i < s.length; i++) {
        data.setUint8(off + i, s.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    data.setUint32(4, 36 + n * 2, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, rate, Endian.little);
    data.setUint32(28, rate * 2, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    str(36, 'data');
    data.setUint32(40, n * 2, Endian.little);
    for (var i = 0; i < n; i++) {
      final v = (buf[i].clamp(-1.0, 1.0) * 32767).round();
      data.setInt16(44 + i * 2, v, Endian.little);
    }
    return data.buffer.asUint8List();
  }
}

// ── GLITCH KEYFRAMES ──

class _GlitchFrame {
  final double t;
  final int color; // 0 transparent, 1 timer color, 2 white
  final List<(double, Color)> shadows;
  final double skew, tx, scaleY;
  const _GlitchFrame(
    this.t,
    this.color, [
    this.shadows = const [],
    this.skew = 0,
    this.tx = 0,
    this.scaleY = 1,
  ]);
}

const _glitchBig = [
  _GlitchFrame(0, 0),
  _GlitchFrame(.06, 1, [(-6, _accent), (6, _amber)], -4, -3),
  _GlitchFrame(.12, 2, [(6, _accent), (-6, _amber)], 4, 3),
  _GlitchFrame(.18, 1, [(-4, _green), (4, _accent)], -3, 4, 1.02),
  _GlitchFrame(.24, 2),
  _GlitchFrame(.30, 1, [(-5, _amber), (5, _accent)], 3, -2),
  _GlitchFrame(.38, 1, [(3, _green), (-3, _amber)], -1.5),
  _GlitchFrame(.50, 1, [(-2, _accent), (2, _amber)], 1),
  _GlitchFrame(.65, 1, [(1, _accent)], -.5),
  _GlitchFrame(.80, 1, [], .2),
  _GlitchFrame(1, 0),
];

const _glitchTick = [
  _GlitchFrame(0, 0),
  _GlitchFrame(.1, 1, [(-3, _accent), (3, _amber)], -2),
  _GlitchFrame(.2, 1, [(3, _accent), (-3, _amber)], 2),
  _GlitchFrame(.3, 1, [(-2, _green)], -1, 2),
  _GlitchFrame(.5, 1, [(2, _amber)]),
  _GlitchFrame(.7, 1, [(-1, _accent), (1, _amber)], -.5),
  _GlitchFrame(1, 0),
];

// ── SCREEN ──

class _GymChronoScreenState extends State<GymChronoScreen>
    with TickerProviderStateMixin {
  // State
  _Mode _mode = _Mode.free;
  bool _running = false;
  bool _done = false;
  double _time = 0; // seconds
  String _phase = 'work';
  int _round = 1;
  int _totalRounds = 8;
  double _phaseDur = 0;
  double _phaseElapsed = 0;
  int _colorIdx = 0;
  bool _tickGlitch = true;
  bool _urgent = false;
  int _urgentBeepAt = -1;
  int _lastSecond = -1;

  // Config (custom/amrap/emom)
  int _cfgWork = 40, _cfgRest = 20, _cfgRounds = 8, _cfgAmrap = 10, _cfgEmom = 10;

  // UI
  bool _modePanelOpen = false;
  bool _modePanelShown = false; // stays true while fading out
  bool _helpOpen = false;
  bool _fullscreen = false;
  String? _fsMessage;
  Timer? _fsTimer;
  _Mode _panelSelection = _Mode.free;

  late final Ticker _ticker;
  Duration _lastTickAt = Duration.zero;
  Duration _lastUiAt = Duration.zero;

  late final AnimationController _glitchCtrl;
  List<_GlitchFrame> _glitchFrames = _glitchBig;
  late final AnimationController _flashCtrl;
  late final AnimationController _pulseCtrl;
  late final AnimationController _urgentCtrl;
  late final AnimationController _finishCtrl;

  final _beeper = _Beeper();
  final _keyFocus = FocusNode(debugLabel: 'gym-chrono-keys');
  final _cfgCtrls = {
    'work': TextEditingController(),
    'rest': TextEditingController(),
    'rounds': TextEditingController(),
    'amrap': TextEditingController(),
    'emom': TextEditingController(),
  };
  final _cfgFocus = {
    for (final k in ['work', 'rest', 'rounds', 'amrap', 'emom']) k: FocusNode(),
  };

  Color get _timerColor => _colorValues[_TimerColor.values[_colorIdx]]!;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _glitchCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 550));
    _flashCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 1));
    _urgentCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 250));
    _finishCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
    _beeper.init();
    WakelockPlus.enable().catchError((_) {});
    _initMode();
    _loadPrefs();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _glitchCtrl.dispose();
    _flashCtrl.dispose();
    _pulseCtrl.dispose();
    _urgentCtrl.dispose();
    _finishCtrl.dispose();
    _fsTimer?.cancel();
    _beeper.dispose();
    _keyFocus.dispose();
    for (final c in _cfgCtrls.values) {
      c.dispose();
    }
    for (final f in _cfgFocus.values) {
      f.dispose();
    }
    WakelockPlus.disable().catchError((_) {});
    if (_fullscreen) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
    }
    super.dispose();
  }

  // ── PERSISTENCE ──

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || !mounted) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      setState(() {
        _mode = _Mode.values.firstWhere((m) => m.name == j['mode'], orElse: () => _Mode.free);
        _cfgWork = j['work'] ?? _cfgWork;
        _cfgRest = j['rest'] ?? _cfgRest;
        _cfgRounds = j['rounds'] ?? _cfgRounds;
        _cfgAmrap = j['amrap'] ?? _cfgAmrap;
        _cfgEmom = j['emom'] ?? _cfgEmom;
        _colorIdx = ((j['color'] ?? 0) as int).clamp(0, _TimerColor.values.length - 1);
        _tickGlitch = j['glitch'] ?? true;
      });
      _initMode();
    } catch (_) {}
  }

  void _savePrefs() {
    SharedPreferences.getInstance().then((prefs) {
      prefs.setString(
        _prefsKey,
        jsonEncode({
          'mode': _mode.name,
          'work': _cfgWork,
          'rest': _cfgRest,
          'rounds': _cfgRounds,
          'amrap': _cfgAmrap,
          'emom': _cfgEmom,
          'color': _colorIdx,
          'glitch': _tickGlitch,
        }),
      );
    }).catchError((_) {});
  }

  // ── TIMER LOGIC ──

  void _initMode() {
    _stopTicker();
    _round = 1;
    _phase = 'work';
    _phaseElapsed = 0;
    _urgentBeepAt = -1;
    _done = false;
    _setUrgent(false);
    switch (_mode) {
      case _Mode.free:
        _time = 0;
        _phaseDur = 0;
      case _Mode.amrap:
        _time = _cfgAmrap * 60.0;
        _phaseDur = _time;
        _totalRounds = 1;
      case _Mode.emom:
        _time = _cfgEmom * 60.0;
        _phaseDur = 60;
        _totalRounds = _cfgEmom;
      case _Mode.tabata:
        _time = _tabataWork.toDouble();
        _phaseDur = _time;
        _totalRounds = _tabataRounds;
      case _Mode.custom:
        _time = _cfgWork.toDouble();
        _phaseDur = _time;
        _totalRounds = _cfgRounds;
    }
    if (mounted) setState(() {});
  }

  int get _workDur => _mode == _Mode.tabata ? _tabataWork : _cfgWork;
  int get _restDur => _mode == _Mode.tabata ? _tabataRest : _cfgRest;

  void _stopTicker() {
    _running = false;
    if (_ticker.isActive) _ticker.stop();
    _pulseCtrl.stop();
  }

  void _onTick(Duration elapsed) {
    if (!_running) return;
    final dt = (elapsed - _lastTickAt).inMicroseconds / 1e6;
    _lastTickAt = elapsed;
    final shownBefore = _time.abs().floor();
    final roundBefore = _round;
    final phaseBefore = _phase;

    _advance(dt);
    if (!_running) return; // finished: _finish already rebuilt

    final shown = _time.abs().floor();
    if (_tickGlitch && shown != _lastSecond) {
      _lastSecond = shown;
      _glitchTickFx();
    }
    // The digits change once a second; the progress bar eases over
    // 250ms, so ~10 rebuilds a second keep it smooth.
    if (shown != shownBefore ||
        _round != roundBefore ||
        _phase != phaseBefore ||
        elapsed - _lastUiAt >= const Duration(milliseconds: 100)) {
      _lastUiAt = elapsed;
      setState(() {});
    }
  }

  void _checkUrgent() {
    if (_time <= 3 && _time.floor() != _urgentBeepAt) {
      _urgentBeepAt = _time.floor();
      if (_urgentBeepAt >= 0) {
        _beeper.play('urgent');
        _setUrgent(true);
      }
    }
  }

  /// Advances by [dt] seconds. Loops over phase changes so a long gap
  /// (app in background) lands on the right phase.
  void _advance(double dt) {
    switch (_mode) {
      case _Mode.free:
        _time += dt;
      case _Mode.amrap:
        _time -= dt;
        if (_time <= 0) {
          _time = 0;
          _finish();
          return;
        }
        _checkUrgent();
      case _Mode.emom:
        _time -= dt;
        _phaseElapsed += dt;
        if (_time <= 0) {
          _time = 0;
          _finish();
          return;
        }
        if (_phaseElapsed >= 60) {
          while (_phaseElapsed >= 60) {
            _phaseElapsed -= 60;
            _round = math.min(_round + 1, _totalRounds);
          }
          _glitch();
          _beeper.play('round');
        }
      case _Mode.tabata:
      case _Mode.custom:
        var remaining = dt;
        while (remaining > 0 && _running) {
          final step = math.min(remaining, math.max(_time, 0.0));
          _time -= step;
          _phaseElapsed += step;
          remaining -= step;
          _checkUrgent();
          if (_time <= 0) {
            _setUrgent(false);
            if (_phase == 'work' && _restDur > 0) {
              _phase = 'rest';
              _startPhase(_restDur);
            } else {
              _round++;
              if (_round > _totalRounds) {
                _round = _totalRounds;
                _time = 0;
                _finish();
                return;
              }
              _phase = 'work';
              _startPhase(_workDur);
            }
            _glitch();
            _beeper.play('round');
          } else {
            break;
          }
        }
    }
  }

  void _startPhase(int dur) {
    _time = dur.toDouble();
    _phaseDur = _time;
    _phaseElapsed = 0;
    _urgentBeepAt = -1;
  }

  void _finish() {
    _stopTicker();
    _setUrgent(false);
    _done = true;
    _glitch();
    _beeper.play('finish');
    _finishCtrl.forward(from: 0);
    setState(() {});
  }

  void _setUrgent(bool on) {
    if (on == _urgent) return;
    _urgent = on;
    if (on) {
      _urgentCtrl.repeat(reverse: true);
    } else {
      _urgentCtrl.stop();
      _urgentCtrl.value = 0;
    }
  }

  // ── ACTIONS ──

  void _togglePlay() {
    if (_running) {
      _stopTicker();
      _setUrgent(false);
    } else {
      if (_done) _initMode();
      _running = true;
      _lastSecond = _time.abs().floor();
      _lastTickAt = Duration.zero;
      _lastUiAt = Duration.zero;
      _beeper.play('start');
      _ticker.start();
      _pulseCtrl.repeat(reverse: true);
    }
    setState(() {});
  }

  void _reset() {
    _stopTicker();
    _flashCtrl.reset();
    _glitchCtrl.reset();
    _initMode();
    _glitch();
  }

  void _addTime(double sec) {
    _done = false;
    _time = math.max(0, _time + sec);
    if (_mode != _Mode.free && _mode != _Mode.emom) {
      _phaseDur = math.max(_phaseDur, _time);
    }
    if (_time > 3) {
      _urgentBeepAt = -1;
      _setUrgent(false);
    }
    _glitch();
    _beeper.play('click');
    setState(() {});
  }

  void _cycleColor() {
    setState(() => _colorIdx = (_colorIdx + 1) % _TimerColor.values.length);
    _beeper.play('color$_colorIdx');
    _savePrefs();
  }

  void _toggleTickGlitch() {
    setState(() {
      _tickGlitch = !_tickGlitch;
      _lastSecond = -1;
    });
    _beeper.play(_tickGlitch ? 'click' : 'clickLow');
    _savePrefs();
  }

  void _toggleFullscreen() {
    setState(() => _fullscreen = !_fullscreen);
    SystemChrome.setEnabledSystemUIMode(
      _fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.manual,
      overlays: _fullscreen ? null : SystemUiOverlay.values,
    );
    _fsTimer?.cancel();
    setState(() => _fsMessage = _fullscreen ? 'FULLSCREEN ON' : 'FULLSCREEN OFF');
    _fsTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _fsMessage = null);
    });
  }

  void _selectModeTab(_Mode m) {
    _mode = m;
    _panelSelection = m;
    _savePrefs();
    _reset();
  }

  void _openModePanel() {
    _cfgCtrls['work']!.text = '$_cfgWork';
    _cfgCtrls['rest']!.text = '$_cfgRest';
    _cfgCtrls['rounds']!.text = '$_cfgRounds';
    _cfgCtrls['amrap']!.text = '$_cfgAmrap';
    _cfgCtrls['emom']!.text = '$_cfgEmom';
    setState(() {
      _panelSelection = _mode;
      _modePanelOpen = true;
      _modePanelShown = true;
      _helpOpen = false;
    });
  }

  void _closeModePanel() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _modePanelOpen = false);
    _keyFocus.requestFocus();
  }

  void _applyModePanel() {
    int read(String k, int fallback, int min, int max) {
      final v = int.tryParse(_cfgCtrls[k]!.text);
      return v == null || v < min ? fallback : math.min(v, max);
    }

    _cfgWork = read('work', 40, 1, 3600);
    _cfgRest = read('rest', 20, 0, 3600);
    // "0" is a valid rest; tryParse gives 0, which passes min 0.
    _cfgRounds = read('rounds', 8, 1, 999);
    _cfgAmrap = read('amrap', 10, 1, 120);
    _cfgEmom = read('emom', 10, 1, 60);
    _mode = _panelSelection;
    _savePrefs();
    _closeModePanel();
    _reset();
  }

  // ── FX ──

  void _glitch() {
    _glitchFrames = _glitchBig;
    _glitchCtrl.duration = const Duration(milliseconds: 550);
    _glitchCtrl.forward(from: 0);
    _flashCtrl.forward(from: 0);
  }

  void _glitchTickFx() {
    if (_glitchCtrl.isAnimating && identical(_glitchFrames, _glitchBig)) return;
    _glitchFrames = _glitchTick;
    _glitchCtrl.duration = const Duration(milliseconds: 400);
    _glitchCtrl.forward(from: 0);
  }

  // ── KEYBOARD ──

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_modePanelOpen) _closeModePanel();
      if (_helpOpen) setState(() => _helpOpen = false);
      return KeyEventResult.handled;
    }
    if (_cfgFocus.values.any((f) => f.hasFocus)) {
      if (key == LogicalKeyboardKey.enter && _modePanelOpen) {
        _applyModePanel();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final repeat = event is KeyRepeatEvent;
    final ch = event.character?.toLowerCase();

    if (ch == '1' || ch == '2' || ch == '3' || ch == '4' || ch == '5' || ch == '6') {
      const amounts = {'1': 1.0, '2': 5.0, '3': 60.0, '4': -1.0, '5': -5.0, '6': -60.0};
      _addTime(amounts[ch]!);
      return KeyEventResult.handled;
    }
    if (repeat) return KeyEventResult.handled;

    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _togglePlay();
      return KeyEventResult.handled;
    }
    switch (ch) {
      case 'r':
        _reset();
      case '0':
        _addTime(-_time);
      case 'c':
        _cycleColor();
      case 'g':
        _toggleTickGlitch();
      case 'f':
        _toggleFullscreen();
      case 'm':
        _modePanelOpen ? _closeModePanel() : _openModePanel();
      case '?':
      case '/':
        setState(() => _helpOpen = !_helpOpen);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ── FORMAT ──

  static String _fmt(int sec) {
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = sec % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  String get _phaseText {
    if (_done) return '✓ DONE';
    switch (_mode) {
      case _Mode.free:
        return '';
      case _Mode.amrap:
        return 'AMRAP';
      case _Mode.emom:
        return 'EMOM';
      default:
        return _phase == 'work' ? '● WORK' : '◌ REST';
    }
  }

  String get _roundText {
    switch (_mode) {
      case _Mode.emom:
        return 'MINUTE $_round / $_totalRounds';
      case _Mode.tabata:
      case _Mode.custom:
        return 'ROUND $_round / $_totalRounds';
      default:
        return '';
    }
  }

  double get _progress {
    double p;
    switch (_mode) {
      case _Mode.free:
        p = 0;
      case _Mode.amrap:
        p = _phaseDur == 0 ? 0 : _time / _phaseDur;
      case _Mode.emom:
        p = _phaseElapsed / 60;
      default:
        p = _phaseDur == 0 ? 0 : 1 - _time / _phaseDur;
    }
    return p.clamp(0.0, 1.0);
  }

  /// 'work' | 'rest' | '' — tints glow, phase label and progress bar.
  String get _areaClass =>
      (_mode == _Mode.tabata || _mode == _Mode.custom) ? _phase : '';

  // ── BUILD ──

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    // 1.0 on phones and small windows; bigger on iPads so the controls
    // are comfortable to tap from a step back.
    final s = (size.shortestSide / 700).clamp(1.0, 1.45);
    final narrow = size.width < 600;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: _bg,
        resizeToAvoidBottomInset: false,
        body: Focus(
          focusNode: _keyFocus,
          autofocus: true,
          onKeyEvent: _onKey,
          child: Stack(
            children: [
              SafeArea(
                child: Column(
                  children: [
                    _buildTopBar(s, size.width < 960 * s),
                    Expanded(child: _buildTimerArea(s, size)),
                    _buildControls(s, narrow),
                  ],
                ),
              ),
              _buildFinishFlash(),
              if (_helpOpen) ...[
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () => setState(() => _helpOpen = false),
                  ),
                ),
              ],
              _buildHelpPanel(s),
              if (_modePanelShown) _buildModePanel(s, narrow),
              _buildFsIndicator(s),
            ],
          ),
        ),
      ),
    );
  }

  // ── TOP BAR ──

  /// [stacked]: the mode tabs go on their own row under the logo when a
  /// single row wouldn't fit (phones, portrait iPad).
  Widget _buildTopBar(double s, bool stacked) {
    final tabs = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final m in _Mode.values) ...[
          _ModeTab(
            label: _modeTabLabels[m]!,
            active: _mode == m,
            s: s,
            onTap: () => _selectModeTab(m),
          ),
          if (m != _Mode.values.last) SizedBox(width: 6 * s),
        ],
      ],
    );
    final logo = Text(
      'GYM CHRONO',
      maxLines: 1,
      overflow: TextOverflow.clip,
      softWrap: false,
      style: _bebas(17.6 * s, color: _accent.withValues(alpha: 0.8), letterSpacing: 5.3 * s),
    );
    final leading = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CircleBtn(
          s: s,
          tooltip: 'Back',
          onTap: () => Navigator.of(context).maybePop(),
          child: Icon(Icons.arrow_back_rounded, size: 16 * s),
        ),
        SizedBox(width: 12 * s),
        Flexible(child: logo),
      ],
    );
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CircleBtn(
          s: s,
          tooltip: 'Fullscreen (F)',
          onTap: _toggleFullscreen,
          child: Icon(
            _fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
            size: 18 * s,
          ),
        ),
        SizedBox(width: 8 * s),
        _CircleBtn(
          s: s,
          tooltip: 'Keyboard shortcuts',
          active: _helpOpen,
          onTap: () => setState(() => _helpOpen = !_helpOpen),
          child: Text('?', style: _inter(12.8 * s, weight: 500, color: _muted)),
        ),
      ],
    );

    if (stacked) {
      final narrow = MediaQuery.sizeOf(context).width < 600;
      return Padding(
        padding: EdgeInsets.fromLTRB((narrow ? 16 : 28) * s, (narrow ? 12 : 18) * s, (narrow ? 16 : 28) * s, 0),
        child: Column(
          children: [
            Row(children: [Expanded(child: leading), trailing]),
            SizedBox(height: 8 * s),
            SingleChildScrollView(scrollDirection: Axis.horizontal, child: tabs),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(28 * s, 18 * s, 28 * s, 0),
      child: Row(
        children: [
          Expanded(child: Align(alignment: Alignment.centerLeft, child: leading)),
          tabs,
          Expanded(child: Align(alignment: Alignment.centerRight, child: trailing)),
        ],
      ),
    );
  }

  // ── TIMER AREA ──

  Widget _buildTimerArea(double s, Size screen) {
    final area = _areaClass;
    final glowColor = area == 'rest'
        ? _amber.withValues(alpha: 0.08)
        : area == 'work'
            ? _green.withValues(alpha: 0.07)
            : _accent.withValues(alpha: 0.06);
    final phaseColor = area == 'rest' ? _amber : area == 'work' ? _green : _accent;

    return LayoutBuilder(
      builder: (context, c) {
        final glowSize = screen.width * 0.6;
        // 22vw as on the web; portrait has height to spare, so go bigger.
        final widthFactor = screen.height > screen.width * 1.2 ? 0.4 : 0.22;
        final byWidth = (screen.width * widthFactor).clamp(100.0, 280.0 * s);
        // Leave room for the labels, progress bar and badges.
        final byHeight = (c.maxHeight - 130 * s) / 0.85;
        final fontSize = math.max(48.0, math.min(byWidth, byHeight));

        return ClipRect(
          child: Stack(
            alignment: Alignment.center,
            children: [
              TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: glowColor),
                duration: const Duration(milliseconds: 600),
                builder: (context, col, _) => IgnorePointer(
                  child: Container(
                    width: glowSize,
                    height: glowSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [col!, col.withValues(alpha: 0)],
                        stops: const [0, 0.7],
                      ),
                    ),
                  ),
                ),
              ),
              SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 19.2 * s * 1.5,
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 300),
                        style: _bebas(19.2 * s, color: phaseColor.withValues(alpha: 0.7), letterSpacing: 9.6 * s),
                        child: Text(_phaseText),
                      ),
                    ),
                    SizedBox(height: 8 * s),
                    SizedBox(
                      height: 12 * s * 1.2,
                      child: Text(
                        _roundText,
                        style: _inter(12 * s, weight: 500, color: _muted, letterSpacing: 2.4 * s),
                      ),
                    ),
                    SizedBox(height: 4 * s),
                    RepaintBoundary(child: _buildDigits(fontSize, s)),
                    SizedBox(height: 24 * s),
                    _buildProgress(s, screen.width, area),
                    SizedBox(height: 16 * s),
                    _buildStatusRow(s),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDigits(double fontSize, double s) {
    final text = _fmt(_time.abs().floor());
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: _timerColor),
      duration: const Duration(milliseconds: 400),
      builder: (context, color, _) {
        final base = _bebas(fontSize, color: color!, letterSpacing: fontSize * 0.02)
            .copyWith(height: 0.85);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedBuilder(
              animation: Listenable.merge([_pulseCtrl, _flashCtrl, _urgentCtrl]),
              builder: (context, _) => Opacity(
                opacity: _urgent ? 1 - 0.6 * Curves.easeInOut.transform(_urgentCtrl.value) : 1,
                child: Text(
                  text,
                  softWrap: false,
                  style: base.copyWith(shadows: _mainShadows(color)),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _glitchCtrl,
                  builder: (context, _) => _glitchOverlay(text, base, color, s),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Shadow> _mainShadows(Color timerColor) {
    final shadows = <Shadow>[];
    if (_running) {
      final t = Curves.easeInOut.transform(_pulseCtrl.value);
      double lerp(double a, double b) => a + (b - a) * t;
      final c = _TimerColor.values[_colorIdx];
      if (c == _TimerColor.white || c == _TimerColor.red) {
        shadows.add(Shadow(
          color: const Color(0xFFF0F0F5).withValues(alpha: lerp(0.08, 0.2)),
          blurRadius: _cssBlur(lerp(40, 80)),
        ));
      } else {
        final col = _colorValues[c]!;
        shadows.add(Shadow(color: col.withValues(alpha: lerp(0.15, 0.4)), blurRadius: _cssBlur(lerp(40, 100))));
        if (c == _TimerColor.cyan) {
          shadows.add(Shadow(color: col.withValues(alpha: lerp(0, 0.1)), blurRadius: _cssBlur(160)));
        }
      }
    }
    final f = _flashCtrl.value;
    if (_flashCtrl.isAnimating && f < 1) {
      if (f < 0.4) {
        final t = Curves.easeOut.transform(f / 0.4);
        shadows.add(Shadow(color: timerColor, blurRadius: _cssBlur(80 - 40 * t)));
        shadows.add(Shadow(color: timerColor.withValues(alpha: 1 - t), blurRadius: _cssBlur(160 * (1 - t))));
      } else {
        final t = Curves.easeOut.transform((f - 0.4) / 0.6);
        shadows.add(Shadow(color: timerColor.withValues(alpha: 1 - t), blurRadius: _cssBlur(40 * (1 - t))));
      }
    }
    return shadows;
  }

  Widget _glitchOverlay(String text, TextStyle base, Color timerColor, double s) {
    if (!_glitchCtrl.isAnimating) return const SizedBox.shrink();
    final v = _glitchCtrl.value;
    var frame = _glitchFrames.first;
    for (final f in _glitchFrames) {
      if (f.t <= v) frame = f;
    }
    if (frame.color == 0) return const SizedBox.shrink();
    final color = frame.color == 2 ? Colors.white : timerColor;
    final m = Matrix4.identity()
      ..translateByDouble(frame.tx * s, 0, 0, 1)
      ..multiply(Matrix4.skewX(frame.skew * math.pi / 180))
      ..scaleByDouble(1, frame.scaleY, 1, 1);
    return Transform(
      alignment: Alignment.center,
      transform: m,
      child: Text(
        text,
        softWrap: false,
        overflow: TextOverflow.visible,
        style: base.copyWith(
          color: color,
          shadows: [
            for (final (dx, c) in frame.shadows) Shadow(color: c, offset: Offset(dx * s, 0)),
          ],
        ),
      ),
    );
  }

  Widget _buildProgress(double s, double screenWidth, String area) {
    final gradient = area == 'rest'
        ? const LinearGradient(colors: [_amber, Color(0xFFFF9F6B)])
        : const LinearGradient(colors: [_accent, _green]);
    return Container(
      width: math.min(600 * s, screenWidth * 0.8),
      height: 3 * s,
      decoration: BoxDecoration(color: _surface2, borderRadius: BorderRadius.circular(2)),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.centerLeft,
      child: AnimatedFractionallySizedBox(
        duration: const Duration(milliseconds: 250),
        curve: Curves.linear,
        widthFactor: _progress,
        heightFactor: 1,
        child: Container(
          decoration: BoxDecoration(gradient: gradient, borderRadius: BorderRadius.circular(2)),
        ),
      ),
    );
  }

  Widget _buildStatusRow(double s) {
    final stateText = _done
        ? 'DONE'
        : _running
            ? 'RUNNING'
            : (_time == 0 && _mode == _Mode.free ? 'READY' : 'PAUSED');
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 20 * s,
      runSpacing: 8 * s,
      children: [
        _Badge(s: s, active: _running || _done, child: Text(stateText)),
        _Badge(
          s: s,
          onTap: _cycleColor,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: 10 * s,
                height: 10 * s,
                decoration: BoxDecoration(
                  color: _timerColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
                ),
              ),
              SizedBox(width: 6 * s),
              const Text('COLOR'),
            ],
          ),
        ),
        _Badge(
          s: s,
          active: _tickGlitch,
          onTap: _toggleTickGlitch,
          child: Text(_tickGlitch ? '⚡ GLITCH ON' : '⚡ GLITCH OFF'),
        ),
      ],
    );
  }

  // ── CONTROLS ──

  Widget _buildControls(double s, bool narrow) {
    Widget pair(int sec, String label) => _TimePair(
          s: s,
          compact: MediaQuery.sizeOf(context).width < 900 * s,
          label: label,
          onSub: () => _addTime(-sec.toDouble()),
          onAdd: () => _addTime(sec.toDouble()),
        );

    final playLabel = _running
        ? 'Pause'
        : _done
            ? 'Restart'
            : (_time == 0 && _mode == _Mode.free ? 'Start' : 'Resume');

    return Padding(
      padding: EdgeInsets.fromLTRB((narrow ? 16 : 28) * s, 0, (narrow ? 16 : 28) * s, (narrow ? 20 : 24) * s),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6 * s,
            runSpacing: 6 * s,
            children: [
              pair(1, '1s'),
              pair(5, '5s'),
              pair(30, '30s'),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: 2 * s),
                child: Text('|', style: _inter(9.6 * s, color: _surface2)),
              ),
              pair(60, '1m'),
              pair(300, '5m'),
            ],
          ),
          SizedBox(height: 12 * s),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12 * s,
            runSpacing: 8 * s,
            children: [
              _CtrlBtn(
                s: s,
                compact: narrow,
                icon: Icons.refresh_rounded,
                label: 'Reset',
                shortcut: narrow ? null : 'R',
                onTap: _reset,
              ),
              _CtrlBtn(
                s: s,
                large: true,
                paused: _running,
                compact: narrow,
                icon: _running ? Icons.pause_rounded : Icons.play_arrow_rounded,
                label: playLabel,
                shortcut: narrow ? null : 'Space',
                onTap: _togglePlay,
              ),
              _CtrlBtn(
                s: s,
                compact: narrow,
                icon: Icons.settings_rounded,
                label: 'Mode',
                onTap: _openModePanel,
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── OVERLAYS ──

  Widget _buildFinishFlash() {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _finishCtrl,
        builder: (context, _) {
          if (!_finishCtrl.isAnimating) return const SizedBox.shrink();
          // 3 × 0.6s: none → .12 → .06 → none.
          final p = (_finishCtrl.value * 3) % 1;
          double a;
          if (p < 0.25) {
            a = 0.12 * Curves.ease.transform(p / 0.25);
          } else if (p < 0.75) {
            a = 0.12 - 0.06 * Curves.ease.transform((p - 0.25) / 0.5);
          } else {
            a = 0.06 * (1 - Curves.ease.transform((p - 0.75) / 0.25));
          }
          return Container(color: _green.withValues(alpha: a));
        },
      ),
    );
  }

  Widget _buildHelpPanel(double s) {
    const rows = [
      ('Play / Pause', 'Space'),
      ('Reset', 'R'),
      ('Add / subtract 1s', '1 / 4'),
      ('Add / subtract 5s', '2 / 5'),
      ('Add / subtract 1m', '3 / 6'),
      ('Zero the clock', '0'),
      ('Cycle text color', 'C'),
      ('Toggle tick glitch', 'G'),
      ('Toggle fullscreen', 'F'),
      ('Mode settings', 'M'),
      ('Help', '?'),
    ];
    final top = MediaQuery.paddingOf(context).top + 68 * s;
    return Positioned(
      top: top,
      right: 28 * s,
      child: IgnorePointer(
        ignoring: !_helpOpen,
        child: AnimatedOpacity(
          opacity: _helpOpen ? 1 : 0,
          duration: const Duration(milliseconds: 200),
          child: AnimatedSlide(
            offset: _helpOpen ? Offset.zero : const Offset(0, -0.02),
            duration: const Duration(milliseconds: 200),
            child: Container(
              width: 280 * s,
              padding: EdgeInsets.fromLTRB(24 * s, 20 * s, 24 * s, 20 * s),
              decoration: BoxDecoration(
                color: _surface,
                border: Border.all(color: _surface2),
                borderRadius: BorderRadius.circular(16 * s),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('KEYBOARD SHORTCUTS',
                      style: _inter(10.4 * s, weight: 600, color: _muted, letterSpacing: 1.45 * s)),
                  SizedBox(height: 12 * s),
                  for (var i = 0; i < rows.length; i++)
                    Container(
                      padding: EdgeInsets.symmetric(vertical: 5 * s),
                      decoration: BoxDecoration(
                        border: i == rows.length - 1
                            ? null
                            : Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.04))),
                      ),
                      child: Row(
                        children: [
                          Expanded(child: Text(rows[i].$1, style: _inter(11.7 * s))),
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 7 * s, vertical: 2 * s),
                            decoration: BoxDecoration(
                              color: _bg,
                              border: Border.all(color: _surface2),
                              borderRadius: BorderRadius.circular(5 * s),
                            ),
                            child: Text(rows[i].$2,
                                style: _inter(9.9 * s, weight: 700, color: _accent, letterSpacing: 0.5 * s)),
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

  Widget _buildModePanel(double s, bool narrow) {
    const cards = [
      (_Mode.free, '🕐 Free Timer', 'Count up freely. No intervals, no pressure.'),
      (_Mode.amrap, '⏱ AMRAP', 'Countdown. As many reps as possible in time.'),
      (_Mode.emom, '🔁 EMOM', 'Every Minute On the Minute — beeps each new minute.'),
      (_Mode.tabata, '🔥 Tabata', '20s work / 10s rest × 8 rounds. Classic protocol.'),
      (_Mode.custom, '⚡ Custom Intervals', 'Set your own work, rest, and round count.'),
    ];
    final sel = _panelSelection;
    final rows = <Widget>[
      if (sel == _Mode.custom) ...[
        _configRow(s, 'Work Duration', 'work', 'sec'),
        _configRow(s, 'Rest Duration', 'rest', 'sec'),
        _configRow(s, 'Rounds', 'rounds', 'rounds'),
      ],
      if (sel == _Mode.amrap) _configRow(s, 'AMRAP Duration', 'amrap', 'min'),
      if (sel == _Mode.emom) _configRow(s, 'EMOM Duration', 'emom', 'min'),
    ];
    final cardWidth = math.min(480 * s, MediaQuery.sizeOf(context).width * 0.92);
    final columns = narrow ? 1 : 2;
    final gap = 10 * s;
    // Inner width: minus padding and the 1px border, floored so the
    // two tiles always fit on one line.
    final tileWidth = ((cardWidth - 64 * s - 2 - gap * (columns - 1)) / columns).floorToDouble();

    return Positioned.fill(
      child: AnimatedOpacity(
        opacity: _modePanelOpen ? 1 : 0,
        duration: const Duration(milliseconds: 250),
        onEnd: () {
          if (!_modePanelOpen && mounted) setState(() => _modePanelShown = false);
        },
        child: IgnorePointer(
          ignoring: !_modePanelOpen,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  onTap: _closeModePanel,
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                    child: Container(color: Colors.black.withValues(alpha: 0.85)),
                  ),
                ),
              ),
              Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    top: 16,
                    bottom: 16 + MediaQuery.viewInsetsOf(context).bottom,
                  ),
                  child: Container(
                    width: cardWidth,
                    padding: EdgeInsets.all(32 * s),
                    decoration: BoxDecoration(
                      color: _surface,
                      border: Border.all(color: _surface2),
                      borderRadius: BorderRadius.circular(20 * s),
                    ),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('WORKOUT MODE', style: _bebas(25.6 * s, letterSpacing: 2.56 * s)),
                            SizedBox(height: 24 * s),
                            Wrap(
                              spacing: gap,
                              runSpacing: gap,
                              children: [
                                for (final (m, title, desc) in cards)
                                  SizedBox(
                                    width: tileWidth,
                                    child: _ModeCard(
                                      s: s,
                                      title: title,
                                      desc: desc,
                                      selected: sel == m,
                                      onTap: () => setState(() => _panelSelection = m),
                                    ),
                                  ),
                              ],
                            ),
                            SizedBox(height: 20 * s),
                            if (rows.isNotEmpty)
                              Container(
                                padding: EdgeInsets.only(top: 16 * s),
                                decoration: const BoxDecoration(
                                  border: Border(top: BorderSide(color: _surface2)),
                                ),
                                child: Column(children: rows),
                              ),
                            SizedBox(height: 8 * s),
                            _Pressable(
                              onTap: _applyModePanel,
                              builder: (hover, pressed) => AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                width: double.infinity,
                                height: 48 * s,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: hover ? const Color(0xFF33EAFF) : _accent,
                                  borderRadius: BorderRadius.circular(10 * s),
                                  boxShadow: hover
                                      ? [BoxShadow(color: _accent.withValues(alpha: 0.3), blurRadius: 20 * s)]
                                      : null,
                                ),
                                child: Text('APPLY & RESET',
                                    style: _inter(14.4 * s, weight: 600, color: Colors.black)),
                              ),
                            ),
                          ],
                        ),
                        Positioned(
                          top: -24 * s,
                          right: -24 * s,
                          child: _Pressable(
                            onTap: _closeModePanel,
                            builder: (hover, _) => SizedBox(
                              width: 44 * s,
                              height: 44 * s,
                              child: Center(
                                child: Icon(Icons.close_rounded,
                                    size: 24 * s, color: hover ? _text : _muted),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _configRow(double s, String label, String key, String unit) {
    return Padding(
      padding: EdgeInsets.only(bottom: 14 * s),
      child: Row(
        children: [
          SizedBox(
            width: 120 * s,
            child: Text(label, style: _inter(12 * s, weight: 500, color: _muted)),
          ),
          SizedBox(width: 12 * s),
          SizedBox(
            width: 88 * s,
            child: TextField(
              controller: _cfgCtrls[key],
              focusNode: _cfgFocus[key],
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _applyModePanel(),
              cursorColor: _accent,
              style: _inter(13.6 * s),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: _bg,
                contentPadding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 11 * s),
                enabledBorder: OutlineInputBorder(
                  borderSide: const BorderSide(color: _surface2),
                  borderRadius: BorderRadius.circular(8 * s),
                ),
                focusedBorder: OutlineInputBorder(
                  borderSide: const BorderSide(color: _accent),
                  borderRadius: BorderRadius.circular(8 * s),
                ),
              ),
            ),
          ),
          SizedBox(width: 12 * s),
          Text(unit, style: _inter(12 * s, color: _muted)),
        ],
      ),
    );
  }

  Widget _buildFsIndicator(double s) {
    final show = _fsMessage != null;
    return Positioned.fill(
      child: IgnorePointer(
        child: Center(
          child: AnimatedOpacity(
            opacity: show ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: AnimatedScale(
              scale: show ? 1 : 0.8,
              duration: const Duration(milliseconds: 200),
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 24 * s, vertical: 12 * s),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.8),
                  border: Border.all(color: _surface2),
                  borderRadius: BorderRadius.circular(12 * s),
                ),
                child: Text(_fsMessage ?? (_fullscreen ? 'FULLSCREEN ON' : 'FULLSCREEN OFF'),
                    style: _inter(12.8 * s, color: _muted, letterSpacing: 1.3 * s)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── WIDGETS ──

/// Tap target with hover (mouse/trackpad) and pressed state, no focus
/// handling, so Space never "clicks" the last tapped button.
class _Pressable extends StatefulWidget {
  final VoidCallback onTap;
  final Widget Function(bool hover, bool pressed) builder;
  final String? tooltip;
  const _Pressable({required this.onTap, required this.builder, this.tooltip});

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    Widget child = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: widget.builder(_hover, _pressed),
      ),
    );
    if (widget.tooltip != null && !kIsWeb) {
      child = Tooltip(message: widget.tooltip!, waitDuration: const Duration(milliseconds: 600), child: child);
    }
    return child;
  }
}

class _ModeTab extends StatelessWidget {
  final String label;
  final bool active;
  final double s;
  final VoidCallback onTap;
  const _ModeTab({required this.label, required this.active, required this.s, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      builder: (hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        height: 36 * s,
        padding: EdgeInsets.symmetric(horizontal: 16 * s),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? _accent : _surface,
          border: Border.all(color: active ? _accent : (hover ? _surface2 : Colors.transparent)),
          borderRadius: BorderRadius.circular(20 * s),
        ),
        child: Text(
          label.toUpperCase(),
          style: _inter(11.2 * s,
              weight: 600, color: active ? Colors.black : (hover ? _text : _muted), letterSpacing: 0.9 * s),
        ),
      ),
    );
  }
}

class _CircleBtn extends StatelessWidget {
  final double s;
  final Widget child;
  final VoidCallback onTap;
  final String? tooltip;
  final bool active;
  const _CircleBtn({required this.s, required this.child, required this.onTap, this.tooltip, this.active = false});

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      tooltip: tooltip,
      builder: (hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        width: 40 * s,
        height: 40 * s,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: hover || active ? _muted : _surface2),
        ),
        child: IconTheme(
          data: IconThemeData(color: hover || active ? _text : _muted),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: hover || active ? _text : _muted),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final double s;
  final bool active;
  final Widget child;
  final VoidCallback? onTap;
  const _Badge({required this.s, required this.child, this.active = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final badge = AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: EdgeInsets.symmetric(horizontal: 10 * s, vertical: 4 * s),
      decoration: BoxDecoration(
        color: active ? _accent.withValues(alpha: 0.1) : _surface,
        border: Border.all(color: active ? _accent.withValues(alpha: 0.2) : Colors.transparent),
        borderRadius: BorderRadius.circular(12 * s),
      ),
      child: DefaultTextStyle(
        style: _inter(10.4 * s, weight: 600, color: active ? _accent : _muted, letterSpacing: 1.25 * s),
        child: child,
      ),
    );
    if (onTap == null) return badge;
    // Pad the hit area so the small badge is easy to tap.
    return _Pressable(
      onTap: onTap!,
      builder: (_, _) => Padding(padding: EdgeInsets.symmetric(vertical: 8 * s), child: badge),
    );
  }
}

class _TimePair extends StatelessWidget {
  final double s;
  final String label;
  final bool compact;
  final VoidCallback onSub, onAdd;
  const _TimePair({
    required this.s,
    required this.label,
    required this.onSub,
    required this.onAdd,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    Widget btn(String sign, bool add, VoidCallback onTap) => _Pressable(
          onTap: onTap,
          builder: (hover, pressed) {
            final hl = hover || pressed;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: (compact ? 38 : 44) * s,
              height: 44 * s,
              alignment: Alignment.center,
              color: hl ? (add ? _accent.withValues(alpha: 0.1) : _amber.withValues(alpha: 0.12)) : Colors.transparent,
              child: AnimatedScale(
                scale: pressed ? 0.92 : 1,
                duration: const Duration(milliseconds: 120),
                child: Text(sign,
                    style: _inter(16 * s, weight: 700, color: hl ? (add ? _accent : _amber) : _muted, height: 1)),
              ),
            );
          },
        );

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: _surface2),
        borderRadius: BorderRadius.circular(8 * s),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          btn('−', false, onSub),
          Container(
            height: 44 * s,
            constraints: BoxConstraints(minWidth: (compact ? 30 : 36) * s),
            padding: EdgeInsets.symmetric(horizontal: (compact ? 4 : 7) * s),
            alignment: Alignment.center,
            color: _surface,
            child: Text(label, style: _inter(10.4 * s, weight: 600, color: _muted, letterSpacing: 0.4 * s)),
          ),
          btn('+', true, onAdd),
        ],
      ),
    );
  }
}

class _CtrlBtn extends StatelessWidget {
  final double s;
  final bool large;
  final bool paused;
  final bool compact;
  final IconData icon;
  final String label;
  final String? shortcut;
  final VoidCallback onTap;
  const _CtrlBtn({
    required this.s,
    required this.icon,
    required this.label,
    required this.onTap,
    this.large = false,
    this.paused = false,
    this.compact = false,
    this.shortcut,
  });

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      builder: (hover, pressed) {
        Color bg;
        Color fg;
        List<BoxShadow>? glow;
        if (large) {
          final base = paused ? _amber : _accent;
          bg = hover ? (paused ? const Color(0xFFFF8855) : const Color(0xFF33EAFF)) : base;
          fg = Colors.black;
          if (hover) glow = [BoxShadow(color: base.withValues(alpha: 0.3), blurRadius: 24 * s)];
        } else {
          bg = hover || pressed ? _surface2 : _surface;
          fg = _text;
        }
        final dy = pressed ? 0.0 : (hover ? -1.0 : 0.0);
        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          transform: Matrix4.translationValues(0, dy, 0),
          height: (large ? 56 : 50) * s,
          padding: EdgeInsets.symmetric(horizontal: (compact ? (large ? 26 : 16) : (large ? 36 : 22)) * s),
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: large ? bg : _surface2),
            borderRadius: BorderRadius.circular(12 * s),
            boxShadow: glow,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: (large ? 20 : 18) * s, color: fg),
              SizedBox(width: 6 * s),
              Text(label, style: _inter((large ? 15.2 : 13.6) * s, weight: large ? 600 : 500, color: fg)),
              if (shortcut != null) ...[
                SizedBox(width: 6 * s),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 4 * s, vertical: 1 * s),
                  decoration: BoxDecoration(
                    color: large ? Colors.black.withValues(alpha: 0.15) : _bg,
                    borderRadius: BorderRadius.circular(3 * s),
                  ),
                  child: Text(shortcut!,
                      style: _inter(8.8 * s,
                          weight: 700,
                          color: large ? Colors.black.withValues(alpha: 0.5) : _muted,
                          letterSpacing: 0.45 * s)),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _ModeCard extends StatelessWidget {
  final double s;
  final String title, desc;
  final bool selected;
  final VoidCallback onTap;
  const _ModeCard({required this.s, required this.title, required this.desc, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      builder: (hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: EdgeInsets.all(16 * s),
        decoration: BoxDecoration(
          color: selected
              ? _accent.withValues(alpha: 0.08)
              : hover
                  ? _accent.withValues(alpha: 0.04)
                  : _bg,
          border: Border.all(color: selected || hover ? _accent : _surface2),
          borderRadius: BorderRadius.circular(12 * s),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: _inter(13.6 * s, weight: 600)),
            SizedBox(height: 4 * s),
            Text(desc, style: _inter(11.2 * s, color: _muted, height: 1.4)),
          ],
        ),
      ),
    );
  }
}
