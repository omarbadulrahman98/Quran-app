// قورئانی پیرۆز - Flutter project (data from assets/quran/*.json)
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart' show SpringDescription;
import 'dart:async';
import 'dart:ui' show DartPluginRegistrant;
import 'package:android_alarm_manager_plus/android_alarm_manager_plus.dart';
import 'dart:io' show File, Directory, HttpClient, HttpHeaders, IOSink, Platform;

import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'dart:typed_data' show Int32List, Int64List, Uint16List, Uint8List;
import 'dart:ui' as ui show FrameTiming;
import 'package:flutter/foundation.dart' show compute, debugPrint;
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, FontLoader, rootBundle, SystemUiOverlayStyle;
import 'package:path_provider/path_provider.dart'
    show getApplicationSupportDirectory, getLibraryDirectory;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_recognition_error.dart'
    show SpeechRecognitionError;
import 'package:speech_to_text/speech_recognition_result.dart'
    show SpeechRecognitionResult;
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:recite_quran/recite_quran.dart' as rq;
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:audio_session/audio_session.dart' as asn;
import 'package:flutter_compass/flutter_compass.dart' as fc;
import 'package:geolocator/geolocator.dart' as geo;
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    as fln;
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tzl;

// ============================================================
//  قورئانی پیرۆز - Quran + Kurdish tafseer
//  (UI part - identical in the DartPad and the Flutter project)
// ============================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await JustAudioBackground.init(
      androidNotificationChannelId: 'com.quran.kurdish.audio',
      androidNotificationChannelName: 'Quran audio',
      androidNotificationOngoing: true,
    );
  } catch (_) {}
  try { await settings.load(); } catch (_) {}
  runApp(const QuranApp()); // the splash appears immediately
}

/// Everything the app needs, loaded while the splash is on screen.
Future<void> _bootApp() async {
  try { await offline.init(); } catch (_) {} // surahs saved for offline listening
  audio.trimCache(); // old downloaded audio never piles up
  try { await PrayerData.load(); } catch (_) {} // assets/prayer_times.json
  // every step has its own try: one failing load must never stop the adhan
  try { await locPrefs.ensureLoaded(); } catch (_) {}
  try { await adhanPrefs.load(); } catch (_) {}
  try { await azkarPrefs.load(); } catch (_) {}
  try {
    // Adhan notifications: same PrayerCalc data as the prayer card.
    await AdhanScheduler.init();
    await _registerAdhanRefresh(); // keeps the alarms refilled while the app stays closed
    locPrefs.addListener(AdhanScheduler.scheduleSoon);
    adhanPrefs.addListener(AdhanScheduler.scheduleSoon);
    locPrefs.addListener(AzkarAuto.scheduleSoon);
    azkarPrefs.addListener(AzkarAuto.scheduleSoon);
    WidgetsBinding.instance.addObserver(_AdhanLifecycle());
    // a fresh install / update can lose the notification permission
    if (adhanPrefs.mode.any((m) => m != 0)) {
      AdhanScheduler.ensureNotificationPermission();
    }
    AdhanScheduler.scheduleSoon();
    AzkarAuto.scheduleSoon();
  } catch (_) {}
  // every letter and word of every ayah of all 114 surahs goes into the coach's
  // index in the background, long before the reader taps the microphone
  Future<void>.delayed(const Duration(seconds: 3), _QuranIndex.warmUp);
}

// ---------- colours / fonts ----------
const Color _green = Color(0xFF1E7A3E);
const Color _gold = Color(0xFFD9A21B);
const Color _creamBg = Color(0xFFE9F2F9); // pale sky blue (page background of the whole app)
const Color _darkBg = Color(0xFF111A14);
/// Quran/ayah font (KFGQPC Uthmanic Script HAFS) - declared in pubspec.yaml
const String _quranFont = 'UthmanicHafs';
const List<String> _arFonts = [
  'Amiri',
  'Noto Naskh Arabic',
  'Scheherazade New',
  'Traditional Arabic',
  'Arial',
];

bool _isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color _cardColor(BuildContext c) =>
    _isDark(c) ? const Color(0xFF1B2620) : const Color(0xFFFAFDFF);
Color _lineColor(BuildContext c) =>
    _isDark(c) ? const Color(0xFF2C3A31) : const Color(0xFFD3E2EE);
Color _inkColor(BuildContext c) =>
    _isDark(c) ? const Color(0xFFEDE6D3) : const Color(0xFF2A2A22);
Color _mutedColor(BuildContext c) =>
    _isDark(c) ? const Color(0xFFA9B5AC) : const Color(0xFF6B6A5E);

// ---------- model ----------
enum Tr { puxt, asan, none }

const Map<Tr, String> _trLabels = {
  Tr.puxt: 'کوردی (پوخت)',
  Tr.asan: 'کوردی (ئاسان)',
  Tr.none: 'بێ تەفسیر',
};

class Ayah {
  final int n;
  final String ar;
  final String? puxt;
  final String? asan;
  Ayah(this.n, this.ar, [this.puxt, this.asan]);

  String? tr(Tr t) {
    switch (t) {
      case Tr.puxt:
        return puxt;
      case Tr.asan:
        return asan;
      case Tr.none:
        return null;
    }
  }
}

class SurahInfo {
  final int n;
  final String ar;
  final String en;
  final bool makki;
  final int count;
  const SurahInfo(this.n, this.ar, this.en, this.makki, this.count);
}

// ---------- settings (dark mode, font size, translation) ----------
class Settings extends ChangeNotifier {
  bool dark = false;
  double arabicSize = 28;
  Tr tr = Tr.puxt;
  bool mushaf = true; // true: real Mushaf pages, false: one card per ayah
  String rec = 'Alafasy_128kbps';
  List<List<String>> custom = [];
  List<String> marks = [];
  int lastSurah = 0;
  int lastAyah = 0;
  int coachLevel = 2; // 2 balanced (recommended), 3 strict (level 1 removed)
  int coachSpeed = 1; // offline engine: 0 hadr (fast), 1 tadweer, 2 tahqeeq (slow)
  // where the live recitation stopped last (surah, ayah number, word inside the ayah)
  int coachSurah = 0, coachAyah = 0, coachWord = 0;
  final ValueNotifier<int> lastTick = ValueNotifier<int>(0);

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      dark = p.getBool('dark') ?? false;
      arabicSize = p.getDouble('size') ?? 28;
      mushaf = p.getBool('mushaf') ?? true;
      final tn = p.getString('tr2');
      if (tn != null) {
        for (final t in Tr.values) {
          if (t.name == tn) tr = t;
        }
      } else {
        // older installs stored an index: 0 puxt, 1 asan, 2 English, 3 none
        const legacy = {0: Tr.puxt, 1: Tr.asan, 2: Tr.puxt, 3: Tr.none};
        tr = legacy[p.getInt('tr') ?? 0] ?? Tr.puxt;
      }
      rec = p.getString('rec') ?? rec;
      marks = p.getStringList('marks') ?? [];
      lastSurah = p.getInt('lastS') ?? 0;
      lastAyah = p.getInt('lastA') ?? 0;
      // 3 tiers now. Older installs stored 0..6: map them onto the new tiers.
      final lv3 = p.getInt('coachLvl3');
      if (lv3 != null) {
        coachLevel = lv3.clamp(2, 3).toInt();
      } else {
        const migrate = {0: 2, 1: 2, 2: 3, 3: 3, 4: 2, 5: 3, 6: 2};
        coachLevel = migrate[p.getInt('coachLvl') ?? 1] ?? 2;
      }
      coachSpeed = (p.getInt('coachSpd') ?? 1).clamp(0, 2).toInt();
      coachSurah = p.getInt('cSur') ?? 0;
      coachAyah = p.getInt('cAy') ?? 0;
      coachWord = p.getInt('cWd') ?? 0;
      final c = p.getString('custom');
      if (c != null) {
        custom = (jsonDecode(c) as List<dynamic>)
            .map((e) => (e as List<dynamic>).map((x) => '$x').toList())
            .toList();
      }
      // a reciter that was removed (or whose folder was renamed): follow the
      // new entry, otherwise go back to Alafasy
      final same = allReciters().where((r) => r[0].split('|').contains(rec));
      rec = same.isNotEmpty ? same.first[0] : 'Alafasy_128kbps';
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('dark', dark);
      await p.setDouble('size', arabicSize);
      await p.setBool('mushaf', mushaf);
      await p.setString('tr2', tr.name);
      await p.setString('rec', rec);
      await p.setString('custom', jsonEncode(custom));
      await p.setStringList('marks', marks);
      await p.setInt('coachLvl3', coachLevel);
      await p.setInt('coachSpd', coachSpeed);
    } catch (_) {}
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _save();
  }

  bool isMarked(int s, int a) => marks.contains('$s:$a');

  void toggleMark(int s, int a) {
    final k = '$s:$a';
    marks = marks.contains(k)
        ? marks.where((m) => m != k).toList()
        : [...marks, k];
    notifyListeners();
  }

  void setLast(int s, int a) {
    if (s == lastSurah && a == lastAyah) return;
    lastSurah = s;
    lastAyah = a;
    lastTick.value++;
    _saveLast();
  }

  Future<void> _saveLast() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('lastS', lastSurah);
      await p.setInt('lastA', lastAyah);
    } catch (_) {}
  }

  void setRec(String f) {
    rec = f;
    notifyListeners();
  }

  void removeReciter(String f) {
    custom = custom.where((r) => r[0] != f).toList();
    if (rec == f) rec = 'Alafasy_128kbps';
    notifyListeners();
  }

  void toggleDark() {
    dark = !dark;
    notifyListeners();
  }

  void setTr(Tr t) {
    tr = t;
    notifyListeners();
  }

  void toggleMushaf() {
    mushaf = !mushaf;
    notifyListeners();
  }

  /// Remembers where the recitation is, so a new session continues there.
  Future<void> saveCoachPos(int s, int a, int w) async {
    if (s == coachSurah && a == coachAyah && w == coachWord) return;
    coachSurah = s;
    coachAyah = a;
    coachWord = w;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('cSur', s);
      await p.setInt('cAy', a);
      await p.setInt('cWd', w);
    } catch (_) {}
  }

  void setCoachLevel(int l) {
    coachLevel = l.clamp(2, 3).toInt();
    notifyListeners();
  }

  void setCoachSpeed(int v) {
    coachSpeed = v.clamp(0, 2).toInt();
    notifyListeners();
  }
}

final Settings settings = Settings();

// ---------- app ----------
class QuranApp extends StatelessWidget {
  const QuranApp({super.key});

  ThemeData _theme(Brightness b) {
    final dark = b == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      brightness: b,
      colorScheme: ColorScheme.fromSeed(seedColor: _green, brightness: b),
      scaffoldBackgroundColor: dark ? _darkBg : _creamBg,
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF051C4E),
        foregroundColor: Colors.white,
        centerTitle: true,
        elevation: 0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => MaterialApp(
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: appMessenger,
        title: 'قورئانی پیرۆز',
        themeMode: settings.dark ? ThemeMode.dark : ThemeMode.light,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const _SplashGate(),
      ),
    );
  }
}

// ---------- blue page background (same as the opening screen) ----------
const LinearGradient _blueGradient = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFF051C4E), Color(0xFF07296B), Color(0xFF0B5CB8)],
);

class _PageScaffold extends StatelessWidget {
  final PreferredSizeWidget? appBar;
  final Widget? body, bottomNavigationBar;
  final Color? backgroundColor; // pages with their own colour stay as they are
  final bool extendBodyBehindAppBar;
  const _PageScaffold({
    this.appBar,
    this.body,
    this.bottomNavigationBar,
    this.backgroundColor,
    this.extendBodyBehindAppBar = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    var content = body;
    if (content != null && backgroundColor == null) {
      content = SizedBox.expand(
        child: DecoratedBox(
          decoration: BoxDecoration(gradient: dark ? null : _blueGradient),
          child: CustomPaint(
            painter: _StarLatticePainter(
                color: dark ? const Color(0xFF6FA8D6) : const Color(0xFFE8C45A),
                alpha: dark ? 0.04 : 0.07),
            child: Align(alignment: Alignment.topLeft, child: content),
          ),
        ),
      );
    }
    return Scaffold(
      appBar: appBar,
      body: content,
      bottomNavigationBar: bottomNavigationBar,
      backgroundColor: backgroundColor,
      extendBodyBehindAppBar: extendBodyBehindAppBar,
    );
  }
}

/// The same pale sky-blue shapes, for bottom sheets.
class _SheetPattern extends StatelessWidget {
  final Widget child;
  const _SheetPattern({required this.child});

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _StarLatticePainter(
          color: const Color(0xFF6FA8D6),
          alpha: Theme.of(context).brightness == Brightness.dark ? 0.04 : 0.11,
        ),
        child: child,
      );
}

// ---------- opening screen ----------
class _SplashGate extends StatefulWidget {
  const _SplashGate();
  @override
  State<_SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<_SplashGate>
    with SingleTickerProviderStateMixin {
  static final _badge = base64Decode(_kSplashBadge);
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 3200));
  bool _ready = false, _hide = false, _gone = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final animation = _c.forward().orCancel.catchError((_) {});
    await WidgetsBinding.instance.endOfFrame; // paint the splash first
    try {
      await _bootApp();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _ready = true);
    await animation;
    if (mounted) setState(() => _hide = true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  double _part(double a, double b, [Curve curve = Curves.easeOutCubic]) =>
      Interval(a, b, curve: curve).transform(_c.value);

  /// Fade in while sliding up, between [a] and [b] of the animation.
  Widget _rise(double a, double b, Widget child) => Opacity(
        opacity: _part(a, b),
        child: Transform.translate(
            offset: Offset(0, 26 * (1 - _part(a, b))), child: child),
      );

  Widget _circle(double size, Alignment at) => Align(
        alignment: at,
        child: Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(
              shape: BoxShape.circle, color: Color(0x12FFFFFF)),
        ),
      );

  /// The app picture in a glass frame, with a light sweeping across it.
  Widget _logo(double w) {
    final t = _part(0.25, 0.75, Curves.easeInOut);
    return Opacity(
      opacity: _part(0, 0.22),
      child: Transform.scale(
        scale: 0.7 + 0.3 * _part(0, 0.38, Curves.easeOutBack),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: const Color(0x14FFFFFF),
            borderRadius: BorderRadius.circular(w * 0.13),
            border: Border.all(color: const Color(0x66E8C45A), width: 1.2),
            boxShadow: const [
              BoxShadow(color: Color(0x55000B24), blurRadius: 34)
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(w * 0.11),
            child: ShaderMask(
              blendMode: BlendMode.srcATop,
              shaderCallback: (r) => LinearGradient(
                begin: Alignment(-3 + 4 * t, -1),
                end: Alignment(-1 + 4 * t, 1),
                colors: const [
                  Color(0x00FFFFFF),
                  Color(0x66FFFFFF),
                  Color(0x00FFFFFF),
                ],
              ).createShader(r),
              child: Image.memory(_badge, width: w * 0.48),
            ),
          ),
        ),
      ),
    );
  }

  /// "قورئانی پیرۆز" in Nastaliq calligraphy with a gold gradient.
  Widget _title(double w) {
    Text text(Color color, [List<Shadow>? shadows]) => Text(
          'قورئانی پیرۆز',
          textAlign: TextAlign.center,
          textScaler: TextScaler.noScaling,
          maxLines: 1,
          style: TextStyle(
            fontFamily: 'SplashNastaliq',
            fontFamilyFallback: _arFonts,
            fontSize: w * 0.105,
            height: 2.3,
            color: color,
            shadows: shadows,
          ),
        );
    return SizedBox(
      width: w * 0.92,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Stack(
            children: [
              text(const Color(0xFF6B4A0C), const [
                Shadow(
                    color: Color(0xAA000A22),
                    blurRadius: 12,
                    offset: Offset(0, 5))
              ]),
              ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (r) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xFFFFF3C4),
                    Color(0xFFF0C14B),
                    Color(0xFFC08A1E),
                    Color(0xFFFFE08A),
                  ],
                  stops: [0.2, 0.45, 0.62, 0.85],
                ).createShader(r),
                child: text(Colors.white),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(IconData icon, String label) => Expanded(
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 5),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0x14FFFFFF),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0x33E8C45A)),
          ),
          child: Column(
            children: [
              Icon(icon, size: 22, color: const Color(0xFFF0C14B)),
              const SizedBox(height: 6),
              Text(label,
                  style: const TextStyle(fontSize: 13, color: Colors.white)),
            ],
          ),
        ),
      );

  Widget _screen(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final w = math.min(math.min(size.width, size.height * 0.56), 460.0);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Material(
        color: const Color(0xFF051C4E),
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Stack(
            fit: StackFit.expand,
            children: [
              // starts as the flat colour of the native screen, then lights up
              Opacity(
                opacity: _part(0, 0.3),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xFF051C4E),
                            Color(0xFF07296B),
                            Color(0xFF0B5CB8),
                          ],
                        ),
                      ),
                    ),
                    const CustomPaint(
                        painter: _StarLatticePainter(
                            color: Color(0xFFE8C45A), alpha: 0.07)),
                    _circle(w * 0.8, const Alignment(-1.9, -1.15)),
                    _circle(w * 0.55, const Alignment(1.7, -0.6)),
                    _circle(w * 0.7, const Alignment(-1.7, 1.15)),
                  ],
                ),
              ),
              SafeArea(
                child: Column(
                  children: [
                    const Spacer(flex: 3),
                    _logo(w),
                    const SizedBox(height: 8),
                    _rise(0.22, 0.55, _title(w)),
                    Container(
                      width: w * 0.55 * _part(0.4, 0.7),
                      height: 1.5,
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(colors: [
                          Color(0x00E8C45A),
                          Color(0xFFE8C45A),
                          Color(0x00E8C45A),
                        ]),
                      ),
                    ),
                    const SizedBox(height: 26),
                    _rise(
                      0.5,
                      0.82,
                      SizedBox(
                        width: w * 0.9,
                        child: Row(
                          children: [
                            _chip(Icons.menu_book_rounded, 'خوێندنەوە'),
                            _chip(Icons.headphones_rounded, 'گوێگرتن'),
                            _chip(Icons.school_rounded, 'فێربوون'),
                          ],
                        ),
                      ),
                    ),
                    const Spacer(flex: 4),
                    SizedBox(
                      width: w * 0.62,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _ready
                              ? _part(0, 1, Curves.easeInOut)
                              : 0.9 * _part(0, 1, Curves.easeOut),
                          minHeight: 4,
                          color: const Color(0xFFF0C14B),
                          backgroundColor: const Color(0x33FFFFFF),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text('بە ناوی خوای بەخشندە و میهرەبان',
                        style:
                            TextStyle(fontSize: 13, color: Color(0xCCFFFFFF))),
                    const SizedBox(height: 32),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // built only after everything is loaded
        _ready ? const DashboardPage() : const SizedBox.shrink(),
        if (!_gone)
          IgnorePointer(
            ignoring: _hide,
            child: AnimatedOpacity(
              opacity: _hide ? 0 : 1,
              duration: const Duration(milliseconds: 500),
              onEnd: () => setState(() => _gone = true),
              child: _screen(context),
            ),
          ),
      ],
    );
  }
}

// ---------- small widgets ----------
class _Badge extends StatelessWidget {
  final int n;
  final double size;
  const _Badge(this.n, {this.size = 32});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Transform.rotate(
            angle: 0.7853981634,
            child: Container(
              width: size * 0.72,
              height: size * 0.72,
              decoration: BoxDecoration(
                border: Border.all(color: _gold, width: 1.4),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          Text(
            '$n',
            style: TextStyle(
              fontSize: size * 0.36,
              color: _gold,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- surah list ----------
class SurahListPage extends StatefulWidget {
  const SurahListPage({super.key});

  @override
  State<SurahListPage> createState() => _SurahListPageState();
}

class _SurahListPageState extends State<SurahListPage> {
  String _q = '';

  bool _match(SurahInfo s) {
    if (_q.isEmpty) return true;
    return '${s.n}' == _q ||
        s.en.toLowerCase().contains(_q) ||
        s.ar.contains(_q);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final items = kSurahs.where(_match).toList();
        return _PageScaffold(
          bottomNavigationBar: const PlayerBar(),
          appBar: AppBar(
            title: const Text(
              'قورئانی پیرۆز',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            actions: [
              IconButton(
                tooltip: 'گەڕان لە ئایەتەکان',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SearchPage()),
                ),
                icon: const Icon(Icons.manage_search),
              ),
              IconButton(
                tooltip: 'نیشانەکان',
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const BookmarksPage()),
                ),
                icon: const Icon(Icons.bookmarks),
              ),
              IconButton(
                tooltip: settings.mushaf
                    ? 'شێوازی کارتی ئایەتەکان'
                    : 'شێوازی لاپەڕەی قورئان',
                onPressed: () {
                  settings.toggleMushaf();
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(SnackBar(
                      duration: const Duration(seconds: 2),
                      content: Text(settings.mushaf
                          ? 'شێوازی لاپەڕەی قورئان هەڵبژێردرا'
                          : 'شێوازی کارتی ئایەتەکان هەڵبژێردرا'),
                    ));
                },
                icon: Icon(settings.mushaf
                    ? Icons.view_agenda_outlined
                    : Icons.auto_stories),
              ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                children: [
                  const _ContinueCard(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    child: TextField(
                      onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
                      decoration: InputDecoration(
                        hintText: 'گەڕان بە ناو یان ژمارە...',
                        prefixIcon: const Icon(Icons.search),
                        filled: true,
                        fillColor: _cardColor(context),
                        contentPadding: const EdgeInsets.symmetric(vertical: 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: _lineColor(context)),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: _lineColor(context)),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _SurahTile(items[i]),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SurahTile extends StatelessWidget {
  final SurahInfo s;
  const _SurahTile(this.s);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => SurahPage(number: s.n)),
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _lineColor(context)),
            ),
            child: Row(
              children: [
                _Badge(s.n),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.en,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: _inkColor(context),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${s.count} ئایەت • ${s.makki ? 'مەککی' : 'مەدەنی'}',
                        style: TextStyle(fontSize: 12.5, color: _mutedColor(context)),
                      ),
                    ],
                  ),
                ),
                Text(
                  s.ar,
                  style: const TextStyle(
                    fontSize: 24,
                    color: _gold,
                    fontWeight: FontWeight.bold,
                    fontFamilyFallback: _arFonts,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------- one surah ----------
class SurahPage extends StatefulWidget {
  final int number;
  final int initialAyah;
  final bool autoCoach; // opened from the microphone card: switch the teacher on
  const SurahPage({
    super.key,
    required this.number,
    this.initialAyah = 0,
    this.autoCoach = false,
  });

  @override
  State<SurahPage> createState() => _SurahPageState();
}

class _SurahPageState extends State<SurahPage> {
  late final Future<List<Ayah>> _future;
  final ItemScrollController _sc = ItemScrollController();
  final ItemPositionsListener _pl = ItemPositionsListener.create();
  Timer? _t;
  List<Ayah>? _ayahs;
  int _followed = 0;
  int _coachFollowed = 0;
  // Mushaf page mode (full screen: the toolbar hides, tap the page to show it)
  bool _bars = false;
  PageController? _pc;
  int _firstPage = 1;
  int _lastPage = 1;
  int _coachPage = -1;
  int _followedPage = -1;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _future = loadSurah(widget.number);
    _firstPage = _pageOf(widget.number, 1);
    _lastPage = _pageOf(widget.number, kSurahs[widget.number - 1].count);
    final startIdx = widget.initialAyah > 0
        ? _pageOf(widget.number, widget.initialAyah) - _firstPage
        : 0;
    _pc = PageController(
        initialPage: startIdx.clamp(0, _lastPage - _firstPage).toInt());
    if (widget.autoCoach) {
      _future.then((a) {
        if (!mounted) return;
        _ayahs = a;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _turnCoachOn();
        });
      }).catchError((Object _) {});
    }
    _pl.itemPositions.addListener(_onPos);
    audio.addListener(_follow);
    coach.addListener(_coachFollow);
    coach.onForeignSurah = _onFoundSurah; // the reader may be in another surah
  }

  /// The coach heard that the reader is in another surah: show it. The
  /// session (and the microphone) keep running, only the page changes.
  void _onFoundSurah(int s, int a) {
    if (_leaving || !mounted || s == widget.number) return;
    _leaving = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, __, ___) => SurahPage(number: s, initialAyah: a),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    _pc?.dispose();
    _pl.itemPositions.removeListener(_onPos);
    audio.removeListener(_follow);
    coach.removeListener(_coachFollow);
    if (coach.onForeignSurah == _onFoundSurah) coach.onForeignSurah = null;
    coach.detach(widget.number); // leaving the page switches the mic off
    wordLesson.off(quiet: true);
    super.dispose();
  }

  // keep the ayah being recited in view
  /// Page mode: turn to the page that holds [ayah].
  void _showPageOf(int ayah, {required bool byCoach}) {
    final pc = _pc;
    if (pc == null || !pc.hasClients) return;
    final idx = (_pageOf(widget.number, ayah) - _firstPage)
        .clamp(0, _lastPage - _firstPage)
        .toInt();
    if (byCoach) {
      if (idx == _coachPage) return;
      _coachPage = idx;
    } else {
      if (idx == _followedPage) return;
      _followedPage = idx;
    }
    final cur = pc.page;
    if (cur != null && cur.round() == idx) return;
    pc.animateToPage(
      idx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
    );
  }

  /// Reached the end of this surah: carry on with the next Mushaf page, which
  /// belongs to the next surah. The new reader opens on exactly the page that
  /// is already on screen, so the change is not visible.
  void _goNext(int p) {
    if (_leaving || p < 1 || p > 604) return;
    _leaving = true;
    final s = _pgS(p);
    final a = _pgA(p);
    settings.setLast(s, a);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, __, ___) => SurahPage(number: s, initialAyah: a),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      );
    });
  }

  void _onPage(int i) {
    final p = _firstPage + i;
    if (p > _lastPage) return;
    final first = _pgS(p) == widget.number ? _pgA(p) : 1;
    settings.setLast(widget.number, first);
    _QcfStore.prefetch(p); // get the next pages ready before they are needed
  }

  void _coachFollow() {
    if (!coach.on || coach.surah != widget.number) return;
    if (settings.mushaf) {
      final pa = coach.followAyah;
      if (pa >= 1) _showPageOf(pa, byCoach: true);
      return;
    }
    if (!_sc.isAttached) return;
    final a = coach.followAyah;
    if (a < 1 || a == _coachFollowed) return;
    _coachFollowed = a;
    _sc.scrollTo(
      index: a + 1,
      alignment: 0.05,
      duration: const Duration(milliseconds: 400),
    );
  }

  void _turnCoachOn() {
    final ay = _ayahs;
    if (ay == null) {
      appMessenger.currentState?.showSnackBar(
        const SnackBar(content: Text('چاوەڕێ بکە تا سوورەتەکە بار دەبێت')),
      );
      return;
    }
    _coachFollowed = 0;
    _coachPage = -1;
    // no start position: the reader may begin at any ayah, the coach finds it
    coach.start(widget.number, ay);
  }

  void _onPos() {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 700), () {
      final ay = _ayahs;
      if (ay == null || ay.isEmpty) return;
      int? first;
      for (final p in _pl.itemPositions.value) {
        if (p.index >= 2 && p.index - 2 < ay.length && p.itemTrailingEdge > 0.05) {
          if (first == null || p.index < first) first = p.index;
        }
      }
      if (first != null) settings.setLast(widget.number, ay[first - 2].n);
    });
  }

  void _follow() {
    if (settings.mushaf) {
      if (audio.surah == widget.number && audio.all && audio.ayah > 0) {
        _showPageOf(audio.ayah, byCoach: false);
      }
      return;
    }
    if (audio.surah == widget.number &&
        audio.all &&
        audio.ayah != _followed &&
        _sc.isAttached) {
      _followed = audio.ayah;
      _sc.scrollTo(
        index: audio.ayah + 1,
        alignment: 0.05,
        duration: const Duration(milliseconds: 400),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = kSurahs[widget.number - 1];
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final bar = AppBar(
            systemOverlayStyle: SystemUiOverlayStyle.light,
            leading: const BackButton(),
            title: Text(
              info.ar,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                fontFamilyFallback: _arFonts,
              ),
            ),
            actions: [
              // recitation coach (mic) switch
              _CoachToggle(onTurnOn: _turnCoachOn),
              IconButton(
                tooltip: 'خوێندنەوە وشە بە وشە',
                onPressed: () {
                  if (settings.mushaf) {
                    // page mode: tap a word, the teacher reads it
                    if (coach.on) coach.stop();
                    _bars = false;
                    wordLesson.toggle();
                  } else {
                    _openLesson(
                        context,
                        widget.number,
                        settings.lastSurah == widget.number &&
                                settings.lastAyah > 0
                            ? settings.lastAyah
                            : 1);
                  }
                },
                icon: ListenableBuilder(
                  listenable: wordLesson,
                  builder: (_, __) => Icon(
                    wordLesson.on ? Icons.school : Icons.school_outlined,
                    color: wordLesson.on ? _gold : null,
                  ),
                ),
              ),
              IconButton(
                tooltip: settings.mushaf
                    ? 'شێوازی کارتی ئایەتەکان'
                    : 'شێوازی لاپەڕەی قورئان',
                onPressed: () {
                  _bars = true;
                  settings.toggleMushaf();
                },
                icon: Icon(settings.mushaf
                    ? Icons.view_agenda_outlined
                    : Icons.auto_stories),
              ),
            ],
          );
        final reader = FutureBuilder<List<Ayah>>(
            future: _future,
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(child: Text('هەڵە: ${snap.error}'));
              }
              final ayahs = snap.data;
              if (ayahs == null) {
                return const Center(child: CircularProgressIndicator());
              }
              _ayahs = ayahs;
              if (settings.mushaf) {
                final total = _lastPage - _firstPage + 1;
                return NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n is ScrollStartNotification) {
                      _QcfStore.busy = true;
                    } else if (n is ScrollEndNotification) {
                      _QcfStore.busy = false;
                      final pg = _pc?.page;
                      if (pg != null && pg.round() >= total && _lastPage < 604) {
                        _goNext(_lastPage + 1);
                      }
                    }
                    return false;
                  },
                  child: PageView.builder(
                  controller: _pc,
                  physics: const _SnappyPagePhysics(),
                  allowImplicitScrolling: true,
                  itemCount: _lastPage < 604 ? total + 1 : total,
                  onPageChanged: _onPage,
                  itemBuilder: (context, i) {
                    if (i >= total) {
                      // the next page of the Mushaf (the next surah starts here)
                      final np = _lastPage + 1;
                      return _MushafPage(
                        key: ValueKey('pg$np'),
                        page: np,
                        surah: _pgS(np),
                      );
                    }
                    return _MushafPage(
                      key: ValueKey('pg${_firstPage + i}'),
                      page: _firstPage + i,
                      surah: info.n,
                    );
                  },
                  ),
                );
              }
              final showBismillah = info.n != 1 && info.n != 9;
              final start = widget.initialAyah > 0
                  ? (widget.initialAyah + 1).clamp(0, ayahs.length + 2).toInt()
                  : 0;
              return SelectionArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: ScrollablePositionedList.builder(
                      itemScrollController: _sc,
                      itemPositionsListener: _pl,
                      initialScrollIndex: start,
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: ayahs.length + 3,
                      itemBuilder: (context, i) {
                        if (i == 0) return _SurahHeader(info);
                        if (i == 1) {
                          return showBismillah
                              ? _Bismillah()
                              : const SizedBox(height: 12);
                        }
                        if (i == ayahs.length + 2) return _NavRow(info.n);
                        return _AyahCard(ayahs[i - 2], info.n);
                      },
                    ),
                  ),
                ),
              );
            },
          );
        final immersive = settings.mushaf;
        final dark = Theme.of(context).brightness == Brightness.dark;
        final topInset = MediaQuery.paddingOf(context).top;
        final barH = kToolbarHeight + topInset;
        final overlay = (immersive && !_bars)
            ? (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
            : SystemUiOverlayStyle.light;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay.copyWith(
            statusBarColor: Colors.transparent,
          ),
          child: _PageScaffold(
            backgroundColor: immersive ? _pageBaseColor(context) : null,
            bottomNavigationBar: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [_LessonBar(), _CoachPanel(), PlayerBar()],
            ),
            // card mode: normal toolbar. Mushaf mode: no toolbar, the page
            // fills the screen; tap the page to slide the toolbar in/out.
            appBar: immersive ? null : bar,
            body: !immersive
                ? reader
                : Stack(
                    children: [
                      Positioned.fill(
                        child: SafeArea(
                          bottom: false,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: () => setState(() => _bars = !_bars),
                            child: reader,
                          ),
                        ),
                      ),
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                        top: _bars ? 0 : -(barH + 12),
                        left: 0,
                        right: 0,
                        height: barH,
                        child: bar,
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _SurahHeader extends StatelessWidget {
  final SurahInfo s;
  const _SurahHeader(this.s);

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 14, 12, 4),
      padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
      decoration: BoxDecoration(
        color: _green,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Text(
            s.ar,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 32,
              color: _gold,
              fontWeight: FontWeight.bold,
              fontFamilyFallback: _arFonts,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            s.en,
            textDirection: TextDirection.ltr,
            style: const TextStyle(
              fontSize: 15,
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'سوورەی ${s.n} • ${s.makki ? 'مەککی' : 'مەدەنی'} • ${s.count} ئایەت',
            style: const TextStyle(fontSize: 12.5, color: Color(0xCCFFFFFF)),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [_PlayAllButton(s.n)],
          ),
        ],
      ),
    );
  }
}

class _Bismillah extends StatelessWidget {
  const _Bismillah();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18, horizontal: 12),
      child: Text(
        'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: settings.arabicSize,
          color: _gold,
          fontFamilyFallback: _arFonts,
        ),
      ),
    );
  }
}

class _AyahCard extends StatelessWidget {
  final Ayah a;
  final int surah;
  const _AyahCard(this.a, this.surah);

  @override
  Widget build(BuildContext context) {
    final t = settings.tr;
    final text = a.tr(t);
    final double trSize = (settings.arabicSize * 0.56).clamp(13.0, 24.0).toDouble();
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _lineColor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListenableBuilder(
            listenable: audio,
            builder: (context, _) {
              final active = audio.surah == surah && audio.ayah == a.n;
              return Row(
                children: [
                  _Badge(a.n, size: 30),
                  const Spacer(),
                  IconButton(
                    tooltip: 'خوێندنەوە وشە بە وشە',
                    onPressed: () => _openLesson(context, surah, a.n),
                    icon: const Icon(Icons.school, color: _gold, size: 28),
                  ),
                  IconButton(
                    tooltip: 'نیشانەکردن',
                    onPressed: () => settings.toggleMark(surah, a.n),
                    icon: Icon(
                      settings.isMarked(surah, a.n)
                          ? Icons.bookmark
                          : Icons.bookmark_border,
                      color: _gold,
                      size: 28,
                    ),
                  ),
                  IconButton(
                    tooltip: 'گوێگرتن',
                    onPressed: () =>
                        active ? audio.toggle() : audio.play(surah, a.n),
                    icon: Icon(
                      active && audio.playing
                          ? Icons.pause_circle
                          : Icons.play_circle,
                      color: _gold,
                      size: 36,
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          _AyahArabic(a, surah),
          if (t != Tr.none) ...[
            const SizedBox(height: 8),
            Divider(height: 1, color: _lineColor(context)),
            const SizedBox(height: 10),
            Text(
              (text == null || text.isEmpty) ? '(ئەم وەرگێڕانە بۆ ئەم ئایەتە بەردەست نییە)' : text,
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.start,
              style: TextStyle(
                fontSize: trSize,
                height: 1.7,
                color: _mutedColor(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _NavRow extends StatelessWidget {
  final int n;
  const _NavRow(this.n);

  void _go(BuildContext context, int to) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => SurahPage(number: to)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          if (n > 1)
            OutlinedButton.icon(
              onPressed: () => _go(context, n - 1),
              icon: const Icon(Icons.arrow_back),
              label: Text('سوورەتی پێشوو (${n - 1})'),
            )
          else
            const SizedBox.shrink(),
          if (n < 114)
            OutlinedButton.icon(
              onPressed: () => _go(context, n + 1),
              icon: const Icon(Icons.arrow_forward),
              label: Text('سوورەتی دواتر (${n + 1})'),
            )
          else
            const SizedBox.shrink(),
        ],
      ),
    );
  }
}

// ---------- data: assets/quran/<n>.json ----------
const List<Tr> kTrOptions = [Tr.puxt, Tr.asan, Tr.none];

final Map<int, List<Ayah>> _cache = {};
Map<String, dynamic>? _all;

Map<String, dynamic> _parseAll(String t) =>
    jsonDecode(t) as Map<String, dynamic>;

Future<Map<String, dynamic>> loadAll() async {
  final cached = _all;
  if (cached != null) return cached;
  final txt = await rootBundle.loadString('quran.json');
  final m = await compute(_parseAll, txt);
  _all = m;
  return m;
}

Ayah _ayahFrom(Map<String, dynamic> m) => Ayah(
      m['n'] as int,
      m['ar'] as String,
      m['puxt'] as String?,
      m['asan'] as String?,
    );

Future<List<Ayah>> loadSurah(int n) async {
  final hit = _cache[n];
  if (hit != null) return hit;
  final all = await loadAll();
  final list = (all['$n'] as List<dynamic>)
      .map((e) => _ayahFrom(e as Map<String, dynamic>))
      .toList();
  _cache[n] = list;
  return list;
}

const List<SurahInfo> kSurahs = [
  SurahInfo(1, "الفاتحة", "Al-Fatihah", true, 7),
  SurahInfo(2, "البقرة", "Al-Baqarah", false, 286),
  SurahInfo(3, "آل عمران", "Ali 'Imran", false, 200),
  SurahInfo(4, "النساء", "An-Nisa", false, 176),
  SurahInfo(5, "المائدة", "Al-Ma'idah", false, 120),
  SurahInfo(6, "الأنعام", "Al-An'am", true, 165),
  SurahInfo(7, "الأعراف", "Al-A'raf", true, 206),
  SurahInfo(8, "الأنفال", "Al-Anfal", false, 75),
  SurahInfo(9, "التوبة", "At-Tawbah", false, 129),
  SurahInfo(10, "يونس", "Yunus", true, 109),
  SurahInfo(11, "هود", "Hud", true, 123),
  SurahInfo(12, "يوسف", "Yusuf", true, 111),
  SurahInfo(13, "الرعد", "Ar-Ra'd", false, 43),
  SurahInfo(14, "إبراهيم", "Ibrahim", true, 52),
  SurahInfo(15, "الحجر", "Al-Hijr", true, 99),
  SurahInfo(16, "النحل", "An-Nahl", true, 128),
  SurahInfo(17, "الإسراء", "Al-Isra", true, 111),
  SurahInfo(18, "الكهف", "Al-Kahf", true, 110),
  SurahInfo(19, "مريم", "Maryam", true, 98),
  SurahInfo(20, "طه", "Ta-Ha", true, 135),
  SurahInfo(21, "الأنبياء", "Al-Anbiya", true, 112),
  SurahInfo(22, "الحج", "Al-Hajj", false, 78),
  SurahInfo(23, "المؤمنون", "Al-Mu'minun", true, 118),
  SurahInfo(24, "النور", "An-Nur", false, 64),
  SurahInfo(25, "الفرقان", "Al-Furqan", true, 77),
  SurahInfo(26, "الشعراء", "Ash-Shu'ara", true, 227),
  SurahInfo(27, "النمل", "An-Naml", true, 93),
  SurahInfo(28, "القصص", "Al-Qasas", true, 88),
  SurahInfo(29, "العنكبوت", "Al-'Ankabut", true, 69),
  SurahInfo(30, "الروم", "Ar-Rum", true, 60),
  SurahInfo(31, "لقمان", "Luqman", true, 34),
  SurahInfo(32, "السجدة", "As-Sajdah", true, 30),
  SurahInfo(33, "الأحزاب", "Al-Ahzab", false, 73),
  SurahInfo(34, "سبأ", "Saba", true, 54),
  SurahInfo(35, "فاطر", "Fatir", true, 45),
  SurahInfo(36, "يس", "Ya-Sin", true, 83),
  SurahInfo(37, "الصافات", "As-Saffat", true, 182),
  SurahInfo(38, "ص", "Sad", true, 88),
  SurahInfo(39, "الزمر", "Az-Zumar", true, 75),
  SurahInfo(40, "غافر", "Ghafir", true, 85),
  SurahInfo(41, "فصلت", "Fussilat", true, 54),
  SurahInfo(42, "الشورى", "Ash-Shuraa", true, 53),
  SurahInfo(43, "الزخرف", "Az-Zukhruf", true, 89),
  SurahInfo(44, "الدخان", "Ad-Dukhan", true, 59),
  SurahInfo(45, "الجاثية", "Al-Jathiyah", true, 37),
  SurahInfo(46, "الأحقاف", "Al-Ahqaf", true, 35),
  SurahInfo(47, "محمد", "Muhammad", false, 38),
  SurahInfo(48, "الفتح", "Al-Fath", false, 29),
  SurahInfo(49, "الحجرات", "Al-Hujurat", false, 18),
  SurahInfo(50, "ق", "Qaf", true, 45),
  SurahInfo(51, "الذاريات", "Adh-Dhariyat", true, 60),
  SurahInfo(52, "الطور", "At-Tur", true, 49),
  SurahInfo(53, "النجم", "An-Najm", true, 62),
  SurahInfo(54, "القمر", "Al-Qamar", true, 55),
  SurahInfo(55, "الرحمن", "Ar-Rahman", false, 78),
  SurahInfo(56, "الواقعة", "Al-Waqi'ah", true, 96),
  SurahInfo(57, "الحديد", "Al-Hadid", false, 29),
  SurahInfo(58, "المجادلة", "Al-Mujadila", false, 22),
  SurahInfo(59, "الحشر", "Al-Hashr", false, 24),
  SurahInfo(60, "الممتحنة", "Al-Mumtahanah", false, 13),
  SurahInfo(61, "الصف", "As-Saff", false, 14),
  SurahInfo(62, "الجمعة", "Al-Jumu'ah", false, 11),
  SurahInfo(63, "المنافقون", "Al-Munafiqun", false, 11),
  SurahInfo(64, "التغابن", "At-Taghabun", false, 18),
  SurahInfo(65, "الطلاق", "At-Talaq", false, 12),
  SurahInfo(66, "التحريم", "At-Tahrim", false, 12),
  SurahInfo(67, "الملك", "Al-Mulk", true, 30),
  SurahInfo(68, "القلم", "Al-Qalam", true, 52),
  SurahInfo(69, "الحاقة", "Al-Haqqah", true, 52),
  SurahInfo(70, "المعارج", "Al-Ma'arij", true, 44),
  SurahInfo(71, "نوح", "Nuh", true, 28),
  SurahInfo(72, "الجن", "Al-Jinn", true, 28),
  SurahInfo(73, "المزمل", "Al-Muzzammil", true, 20),
  SurahInfo(74, "المدثر", "Al-Muddaththir", true, 56),
  SurahInfo(75, "القيامة", "Al-Qiyamah", true, 40),
  SurahInfo(76, "الإنسان", "Al-Insan", false, 31),
  SurahInfo(77, "المرسلات", "Al-Mursalat", true, 50),
  SurahInfo(78, "النبأ", "An-Naba", true, 40),
  SurahInfo(79, "النازعات", "An-Nazi'at", true, 46),
  SurahInfo(80, "عبس", "'Abasa", true, 42),
  SurahInfo(81, "التكوير", "At-Takwir", true, 29),
  SurahInfo(82, "الإنفطار", "Al-Infitar", true, 19),
  SurahInfo(83, "المطففين", "Al-Mutaffifin", true, 36),
  SurahInfo(84, "الإنشقاق", "Al-Inshiqaq", true, 25),
  SurahInfo(85, "البروج", "Al-Buruj", true, 22),
  SurahInfo(86, "الطارق", "At-Tariq", true, 17),
  SurahInfo(87, "الأعلى", "Al-A'la", true, 19),
  SurahInfo(88, "الغاشية", "Al-Ghashiyah", true, 26),
  SurahInfo(89, "الفجر", "Al-Fajr", true, 30),
  SurahInfo(90, "البلد", "Al-Balad", true, 20),
  SurahInfo(91, "الشمس", "Ash-Shams", true, 15),
  SurahInfo(92, "الليل", "Al-Layl", true, 21),
  SurahInfo(93, "الضحى", "Ad-Duha", true, 11),
  SurahInfo(94, "الشرح", "Ash-Sharh", true, 8),
  SurahInfo(95, "التين", "At-Tin", true, 8),
  SurahInfo(96, "العلق", "Al-'Alaq", true, 19),
  SurahInfo(97, "القدر", "Al-Qadr", true, 5),
  SurahInfo(98, "البينة", "Al-Bayyinah", false, 8),
  SurahInfo(99, "الزلزلة", "Az-Zalzalah", false, 8),
  SurahInfo(100, "العاديات", "Al-'Adiyat", true, 11),
  SurahInfo(101, "القارعة", "Al-Qari'ah", true, 11),
  SurahInfo(102, "التكاثر", "At-Takathur", true, 8),
  SurahInfo(103, "العصر", "Al-'Asr", true, 3),
  SurahInfo(104, "الهمزة", "Al-Humazah", true, 9),
  SurahInfo(105, "الفيل", "Al-Fil", true, 5),
  SurahInfo(106, "قريش", "Quraysh", true, 4),
  SurahInfo(107, "الماعون", "Al-Ma'un", true, 7),
  SurahInfo(108, "الكوثر", "Al-Kawthar", true, 3),
  SurahInfo(109, "الكافرون", "Al-Kafirun", true, 6),
  SurahInfo(110, "النصر", "An-Nasr", false, 3),
  SurahInfo(111, "المسد", "Al-Masad", true, 5),
  SurahInfo(112, "الإخلاص", "Al-Ikhlas", true, 4),
  SurahInfo(113, "الفلق", "Al-Falaq", true, 5),
  SurahInfo(114, "الناس", "An-Nas", true, 6),
];

// ============================================================
//  Reciters + audio (audio streamed from everyayah.com)
// ============================================================
// A folder entry may list several everyayah.com folders separated by "|":
// the first one that answers is used (see AudioCtl._folder).
const List<List<String>> kReciters = [
  ['Alafasy_128kbps', 'مشاری العفاسی'],
  ['Abdul_Basit_Murattal_192kbps', 'عبدالباسط عبدالصمد'],
  ['Abdurrahmaan_As-Sudais_192kbps', 'عبدالرحمن السدیس'],
  ['MaherAlMuaiqly128kbps', 'ماهر المعیقلی'],
  ['Saood_ash-Shuraym_128kbps', 'سعود الشریم'],
  ['Minshawy_Murattal_128kbps', 'محمد صدیق المنشاوی'],
  ['S:https://cdn.mp3quran.net/audio/ahmad-ajmi/r1/{S}.mp3', 'أحمد العجمي'],
  ['Ghamadi_40kbps', 'سعد الغامدي'],
  ['S:https://cdn.mp3quran.net/audio/raad-kurdi/r1/{S}.mp3', 'رعد الكردي'],
  // 'S:' = ONE mp3 per surah (not per ayah); {S} becomes 001..114
  ['S:https://cdn.mp3quran.net/audio/peshawa-kurdi/r1/{S}.mp3', 'پێشەوا الكردي'],
];

List<List<String>> allReciters() => [...kReciters, ...settings.custom];

String reciterName() {
  for (final r in allReciters()) {
    if (r[0] == settings.rec) return r[1];
  }
  return settings.rec;
}

/// Downloaded teacher audio (prefetch) may use at most this much storage.
const int kAudioCacheMaxBytes = 50 * 1024 * 1024;

/// Files not used for this long are removed even when the cache is small.
const Duration kAudioCacheMaxAge = Duration(days: 7);

class _CachedFile {
  final File file;
  final int size;
  final DateTime time; // last use (refreshed whenever the file is played)
  const _CachedFile(this.file, this.size, this.time);
}

// ============================================================
//  Offline recitations: whole surahs saved inside the app, so the reciter
//  plays with NO internet. Files live in the app's own folder (never in the
//  cache, so the phone does not clean them). Saved per reciter.
// ============================================================
final OfflineAudio offline = OfflineAudio();

class OfflineAudio extends ChangeNotifier {
  Directory? _root;
  final HttpClient _dl = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10);
  final Set<String> _have = <String>{}; // 'slug:surah' of the finished surahs

  int busySurah = 0; // the surah being saved right now (0 = none)
  double progress = 0; // 0..1 for that surah
  double overall = 0; // 0..1 for the "save every surah" run
  bool all = false; // "save every surah" is running
  int allDone = 0; // surahs finished in that run
  int allTotal = 1; // surahs chosen for that run
  bool _cancel = false;
  String? note; // last problem, shown to the user

  static String slug(String rec) {
    final t = rec.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
    return t.length > 70 ? t.substring(t.length - 70) : t;
  }

  static String _n3(int n) => n.toString().padLeft(3, '0');

  Future<void> init() async {
    try {
      final base = await getApplicationSupportDirectory();
      final r = Directory('${base.path}/offline');
      _root = r;
      if (r.existsSync()) {
        for (final d in r.listSync()) {
          if (d is! Directory) continue;
          final segs = d.uri.pathSegments.where((x) => x.isNotEmpty).toList();
          if (segs.isEmpty) continue;
          final sl = segs.last;
          for (final f in d.listSync()) {
            if (f is! File) continue;
            final name = f.uri.pathSegments.last;
            if (!name.endsWith('.done')) continue;
            final s = int.tryParse(name.substring(0, name.length - 5));
            if (s != null) _have.add('$sl:$s');
          }
        }
      }
    } catch (_) {}
    notifyListeners();
  }

  bool has(String rec, int s) => _have.contains('${slug(rec)}:$s');

  int countFor(String rec) {
    final p = '${slug(rec)}:';
    var n = 0;
    for (final k in _have) {
      if (k.startsWith(p)) n++;
    }
    return n;
  }

  String? _file(String rec, String name) {
    final r = _root;
    if (r == null) return null;
    final p = '${r.path}/${slug(rec)}/$name';
    try {
      final f = File(p);
      if (f.existsSync() && f.lengthSync() > 0) return p;
    } catch (_) {}
    return null;
  }

  /// the saved recording of a whole surah (null = not saved)
  String? wholeFile(String rec, int s) => _file(rec, '${_n3(s)}.mp3');

  /// one saved ayah (null = not saved)
  String? ayahFile(String rec, int s, int a) =>
      _file(rec, '${_n3(s)}${_n3(a)}.mp3');

  /// ayah start times (ms) saved with a whole-surah recording
  List<int>? savedTiming(String rec, int s) {
    try {
      final p = _file(rec, '${_n3(s)}.json');
      if (p == null) return null;
      final v = jsonDecode(File(p).readAsStringSync());
      if (v is List) return [for (final x in v) (x as num).round()];
    } catch (_) {}
    return null;
  }

  Future<void> saveTiming(String rec, int s, List<int> starts) async {
    try {
      final d = await _dir(rec);
      await File('${d.path}/${_n3(s)}.json').writeAsString(jsonEncode(starts));
    } catch (_) {}
  }

  Future<Directory> _dir(String rec) async {
    var r = _root;
    if (r == null) {
      final base = await getApplicationSupportDirectory();
      r = Directory('${base.path}/offline');
      _root = r;
    }
    final d = Directory('${r.path}/${slug(rec)}');
    if (!d.existsSync()) await d.create(recursive: true);
    return d;
  }

  /// Downloads [url] into [path]. The data goes to a '.part' file first and is
  /// renamed only when complete, so a broken download is never played.
  Future<bool> _fetch(String url, String path, void Function(double)? onFrac) async {
    final part = File('$path.part');
    IOSink? sink;
    try {
      final req = await _dl.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        return false;
      }
      final total = res.contentLength; // -1 when the server does not say
      var got = 0;
      sink = part.openWrite();
      await for (final chunk in res.timeout(const Duration(seconds: 25))) {
        if (_cancel) throw StateError('cancelled');
        sink.add(chunk);
        got += chunk.length;
        if (onFrac != null && total > 0) onFrac(got / total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (part.lengthSync() < 2000) throw StateError('too small');
      await part.rename(path);
      return true;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (part.existsSync()) await part.delete();
      } catch (_) {}
      return false;
    }
  }

  /// FAST download of one big file: the server is asked for [parts] pieces at the same
  /// time (HTTP byte ranges), then the pieces are glued together. A server without range
  /// support, or a small file, falls back to the normal single download.
  Future<bool> _fetchFast(String url, String path, void Function(double) onFrac,
      {int parts = 6}) async {
    var total = -1;
    try {
      final req = await _dl.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final res = await req.close();
      await res.drain<void>();
      if (res.statusCode == 206) {
        final cr = res.headers.value(HttpHeaders.contentRangeHeader);
        final slash = cr == null ? -1 : cr.lastIndexOf('/');
        if (cr != null && slash > 0) {
          total = int.tryParse(cr.substring(slash + 1)) ?? -1;
        }
      }
    } catch (_) {}
    if (total < 600000) return _fetch(url, path, onFrac);

    final size = (total / parts).ceil();
    var got = 0;
    var failed = false;
    Future<bool> one(int i) async {
      final start = i * size;
      final end = math.min(total - 1, start + size - 1);
      if (start > end) return true;
      final f = File('$path.p$i');
      IOSink? sink;
      try {
        final req = await _dl.getUrl(Uri.parse(url));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final res = await req.close();
        if (res.statusCode != 206) {
          await res.drain<void>();
          failed = true;
          return false;
        }
        sink = f.openWrite();
        await for (final c in res.timeout(const Duration(seconds: 25))) {
          if (_cancel || failed) throw StateError('stop');
          sink.add(c);
          got += c.length;
          onFrac(got / total);
        }
        await sink.flush();
        await sink.close();
        sink = null;
        if (f.lengthSync() != end - start + 1) {
          failed = true;
          return false;
        }
        return true;
      } catch (_) {
        failed = true;
        try {
          await sink?.close();
        } catch (_) {}
        return false;
      }
    }

    final rs = await Future.wait([for (var i = 0; i < parts; i++) one(i)]);
    var ok = rs.every((x) => x);
    if (ok) {
      try {
        final out = File('$path.part').openWrite();
        for (var i = 0; i < parts; i++) {
          final f = File('$path.p$i');
          if (f.existsSync()) await out.addStream(f.openRead());
        }
        await out.flush();
        await out.close();
        await File('$path.part').rename(path);
      } catch (_) {
        ok = false;
      }
    }
    for (var i = 0; i < parts; i++) {
      try {
        final f = File('$path.p$i');
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    try {
      final f = File('$path.part');
      if (!ok && f.existsSync()) f.deleteSync();
    } catch (_) {}
    if (!ok && !_cancel) return _fetch(url, path, onFrac); // one more try, plain
    return ok;
  }

  /// Saves one surah of the CURRENT reciter. true = finished.
  Future<bool> downloadSurah(int s, [String? reciter]) async {
    if (busySurah != 0) return false;
    final rec = reciter ?? settings.rec;
    busySurah = s;
    progress = 0;
    note = null;
    notifyListeners();
    var ok = false;
    try {
      final d = await _dir(rec);
      if (rec.startsWith('S:')) {
        // ONE mp3 for the whole surah
        final url = rec.substring(2).replaceAll('{S}', _n3(s));
        final path = '${d.path}/${_n3(s)}.mp3';
        if (File(path).existsSync() && File(path).lengthSync() > 2000) {
          ok = true;
        } else {
          ok = await _fetchFast(url, path, (p) {
            progress = p;
            if (all) overall = (allDone + p) / allTotal;
            notifyListeners();
          });
        }
        if (ok) {
          // the ayah start times too, so the ayah number follows the voice offline
          final st = await audio.timingForSave(s, rec);
          if (st != null) await saveTiming(rec, s, st);
        }
      } else {
        final folder = await audio.folderFor(rec);
        if (folder == null) {
          note = 'ئەم قاریە دەنگی بۆ دابەزاندن نییە';
        } else {
          final n = kSurahs[s - 1].count;
          var done = 0;
          var failed = false;
          var next = 1;
          Future<void> worker() async {
            while (!failed && !_cancel) {
              final a = next++;
              if (a > n) return;
              final path = '${d.path}/${_n3(s)}${_n3(a)}.mp3';
              var got = File(path).existsSync() && File(path).lengthSync() > 0;
              for (var t = 0; t < 3 && !got && !_cancel; t++) {
                got = await _fetch(
                    'https://everyayah.com/data/$folder/${_n3(s)}${_n3(a)}.mp3',
                    path,
                    null);
              }
              if (!got) {
                failed = true;
                return;
              }
              done++;
              progress = done / n;
              if (all) overall = (allDone + progress) / allTotal;
              notifyListeners();
            }
          }

          await Future.wait([for (var i = 0; i < 10; i++) worker()]);
          ok = !failed && !_cancel && done >= n;
        }
      }
      if (ok) {
        await File('${d.path}/${_n3(s)}.done').writeAsString('1');
        _have.add('${slug(rec)}:$s');
      } else if (note == null && !_cancel) {
        note = 'دابەزاندن تەواو نەبوو. ئینتەرنێت بپشکنە و دووبارە هەوڵ بدە';
      }
    } catch (_) {
      note = 'دابەزاندن تەواو نەبوو. شوێنی بەتاڵ لە مۆبایلەکەت بپشکنە';
    }
    busySurah = 0;
    progress = 0;
    notifyListeners();
    return ok;
  }

  Future<bool> startOne(int s) {
    if (all) return Future.value(false);
    _cancel = false;
    return downloadSurah(s);
  }

  /// only the surahs the user picked, from the reciter the user picked
  Future<void> downloadMany(List<int> surahs, String rec) async {
    if (busySurah != 0 || all || surahs.isEmpty) return;
    all = true;
    allDone = 0;
    allTotal = surahs.length;
    overall = 0;
    note = null;
    _cancel = false;
    notifyListeners();
    for (final s in surahs) {
      if (_cancel) break;
      if (!has(rec, s) && !await downloadSurah(s, rec)) break;
      allDone++;
      overall = allDone / allTotal;
      notifyListeners();
    }
    all = false;
    _cancel = false;
    notifyListeners();
  }

  void cancel() {
    _cancel = true;
    notifyListeners();
  }

  Future<void> deleteSurah(String rec, int s) async {
    try {
      final d = await _dir(rec);
      final p = _n3(s);
      for (final f in d.listSync()) {
        if (f is! File) continue;
        if (f.uri.pathSegments.last.startsWith(p)) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
    _have.remove('${slug(rec)}:$s');
    notifyListeners();
  }

  Future<void> deleteAll() async {
    try {
      final r = _root;
      if (r != null && r.existsSync()) await r.delete(recursive: true);
    } catch (_) {}
    _have.clear();
    notifyListeners();
  }
}

class AudioCtl extends ChangeNotifier {
  final AudioPlayer _p = AudioPlayer();
  int surah = 0;
  int ayah = 0;
  bool all = false;
  bool playing = false;
  bool error = false;
  bool correcting = false; // playing a coach correction (always Alafasy)
  bool lesson = false; // word-by-word lesson (LearnAyahPage) owns the player
  bool whole = false; // playing ONE file for the whole surah (no per-ayah tracking)
  bool previewing = false; // playing a muezzin sample from settings
  bool azkar = false; // playing the azkar audio (assets/audio/azkar.mp3)
  String azkarSet = ''; // 'm' morning / 'e' evening
  bool timed = false; // whole-surah file whose ayah start times are known
  List<int>? _starts; // start (ms) of every ayah inside the whole-surah file
  int _gen = 0; // bumped on every play()/stop() so a late answer is ignored
  String? _appId;
  int _base = 1;

  AudioCtl() {
    _p.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed) {
        if (!lesson) stop();
        return;
      }
      playing = s.playing;
      notifyListeners();
    });
    _p.currentIndexStream.listen((i) {
      if (i != null && surah != 0 && !whole) {
        ayah = _base + i;
        notifyListeners();
      }
    });
    _p.playbackEventStream.listen((_) {}, onError: (Object e, StackTrace st) {
      error = true;
      notifyListeners();
    });
    _p.positionStream.listen((pos) {
      final st = _starts;
      if (!whole || !timed || st == null || surah == 0) return;
      final ms = pos.inMilliseconds;
      var lo = 0, hi = st.length - 1, idx = 0;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        if (st[mid] <= ms + 250) {
          idx = mid;
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }
      if (ayah != idx + 1) {
        ayah = idx + 1;
        notifyListeners();
      }
    });
  }

  // ---------- ayah start times inside a whole-surah file (mp3quran) ----------
  List<dynamic>? _reads; // mp3quran reciters that have ayah timing
  final Map<String, int?> _readIdCache = {};
  final Map<String, List<double>> _rawTimings = {}; // 'read:surah' -> starts + lastEnd

  Future<String> _getText(String url) async {
    final req = await _http
        .getUrl(Uri.parse(url))
        .timeout(const Duration(seconds: 8));
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw StateError('http ${res.statusCode}');
    }
    return res.transform(utf8.decoder).join().timeout(const Duration(seconds: 15));
  }

  /// Arabic text without marks, with the letter variants folded together.
  static String _normAr(String t) {
    final b = StringBuffer();
    for (final c in t.runes) {
      if ((c >= 0x064B && c <= 0x065F) || c == 0x0640 || c == 0x0670) continue;
      switch (c) {
        case 0x0623:
        case 0x0625:
        case 0x0622:
        case 0x0671:
          b.writeCharCode(0x0627);
          break;
        case 0x0649:
        case 0x06CC:
          b.writeCharCode(0x064A);
          break;
        case 0x06A9:
          b.writeCharCode(0x0643);
          break;
        case 0x0629:
          b.writeCharCode(0x0647);
          break;
        default:
          b.writeCharCode(c);
      }
    }
    return b.toString();
  }

  /// Name parts that identify a whole-surah reciter in mp3quran's timing list.
  static List<List<String>> _timingKeys(String rec) {
    if (rec.contains('ahmad-ajmi')) return [['عجمي']];
    if (rec.contains('raad-kurdi')) return [['رعد', 'كردي']];
    if (rec.contains('peshawa-kurdi')) {
      return [['شاوا'], ['شهوا'], ['شاو', 'كردي']];
    }
    return const [];
  }

  Future<int?> _readId(String rec) async {
    if (_readIdCache.containsKey(rec)) return _readIdCache[rec];
    final keys = _timingKeys(rec);
    if (keys.isEmpty) return null;
    int? id;
    try {
      var reads = _reads;
      if (reads == null) {
        final body =
            jsonDecode(await _getText('https://mp3quran.net/api/v3/ayat_timing/reads'));
        if (body is List) {
          reads = body;
        } else if (body is Map) {
          for (final v in body.values) {
            if (v is List) {
              reads = v;
              break;
            }
          }
        }
        _reads = reads;
      }
      for (final r in reads ?? const <dynamic>[]) {
        if (r is! Map) continue;
        final name = _normAr('${r['name']}');
        if (keys.any((alt) => alt.every(name.contains))) {
          id = int.tryParse('${r['id']}');
          break;
        }
      }
    } catch (_) {
      return null; // network problem: do not remember it
    }
    _readIdCache[rec] = id;
    return id;
  }

  /// Exact ayah start times (ms) from mp3quran, or null when this reciter /
  /// recording has none (or they do not fit the file that is playing).
  Future<List<int>?> _timingFor(int s, Duration? dur, [String? rec]) async {
    try {
      final id = await _readId(rec ?? settings.rec);
      if (id == null) return null;
      final count = kSurahs[s - 1].count;
      final key = '$id:$s';
      var raw = _rawTimings[key];
      if (raw == null) {
        final body = jsonDecode(
            await _getText('https://mp3quran.net/api/v3/ayat_timing?surah=$s&read=$id'));
        List<dynamic>? rows;
        if (body is List) {
          rows = body;
        } else if (body is Map) {
          for (final v in body.values) {
            if (v is List) {
              rows = v;
              break;
            }
          }
        }
        if (rows == null) return null;
        final st = List<double?>.filled(count + 1, null);
        var lastEnd = 0.0;
        for (final r in rows) {
          if (r is! Map) continue;
          final n = int.tryParse('${r['ayah']}');
          final a = num.tryParse('${r['start_time']}');
          final e = num.tryParse('${r['end_time']}');
          if (e != null && e > lastEnd) lastEnd = e.toDouble();
          if (n == null || a == null || n < 1 || n > count) continue;
          st[n] = a.toDouble();
        }
        for (var i = 1; i <= count; i++) {
          if (st[i] == null) return null;
        }
        raw = [for (var i = 1; i <= count; i++) st[i]!, lastEnd];
        _rawTimings[key] = raw;
      }
      final lastEnd = raw[raw.length - 1];
      var scale = 1.0; // the API gives milliseconds; accept seconds as well
      if (dur != null && dur.inMilliseconds > 0 && lastEnd > 0) {
        final d = dur.inMilliseconds.toDouble();
        if ((lastEnd / d - 1).abs() < 0.15) {
          scale = 1;
        } else if ((lastEnd * 1000 / d - 1).abs() < 0.15) {
          scale = 1000;
        } else {
          return null; // timing belongs to a different recording
        }
      }
      return [for (var i = 0; i < count; i++) (raw[i] * scale).round()];
    } catch (_) {
      return null;
    }
  }

  /// Fallback when there is no timing: guess where each ayah starts from the
  /// number of letters (only used to jump near the chosen ayah).
  Future<List<int>?> _estimateStarts(int s, Duration? dur) async {
    if (dur == null || dur.inMilliseconds <= 0) return null;
    try {
      final list = await loadSurah(s);
      if (list.isEmpty) return null;
      final d = dur.inMilliseconds.toDouble();
      final lead = (s == 1 || s == 9) ? 0.0 : math.min(7000.0, d * 0.15);
      final ws = <double>[
        for (final a in list)
          a.ar.runes.where((c) => c >= 0x0621 && c <= 0x064A).length + 3.0
      ];
      final total = ws.fold<double>(0, (x, y) => x + y);
      final body = d - lead;
      var acc = 0.0;
      final out = <int>[];
      for (final w in ws) {
        out.add((lead + body * acc / total).round());
        acc += w;
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Used by [OfflineAudio]: ayah start times (ms) of the current reciter.
  Future<List<int>?> timingForSave(int s, String rec) =>
      _timingFor(s, null, rec);

  /// Used by [OfflineAudio]: the everyayah.com folder of a reciter.
  Future<String?> folderFor(String rec) => _folder(rec);

  String _url(String folder, int s, int a) =>
      'https://everyayah.com/data/$folder/${s.toString().padLeft(3, '0')}${a.toString().padLeft(3, '0')}.mp3';

  final Map<String, String> _folders = <String, String>{};

  /// The everyayah.com folder to use for a reciter. An entry can list several
  /// folders ("a|b|c"): the first one that really answers is used and
  /// remembered. null = none of them has audio.
  Future<String?> _folder(String rec) async {
    final hit = _folders[rec];
    if (hit != null) return hit;
    final list = rec.split('|');
    if (list.length == 1) return rec;
    for (final f in list) {
      try {
        final req = await _http
            .getUrl(Uri.parse('https://everyayah.com/data/$f/001001.mp3'))
            .timeout(const Duration(seconds: 10));
        req.headers.set('Range', 'bytes=0-0');
        final res = await req.close().timeout(const Duration(seconds: 10));
        await res.drain<void>();
        if (res.statusCode == 200 || res.statusCode == 206) {
          _folders[rec] = f;
          return f;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<void> play(int s, int a, {bool all = false}) async {
    azkar = false;
    surah = s;
    ayah = a;
    this.all = all;
    _base = a;
    error = false;
    correcting = false;
    whole = settings.rec.startsWith('S:');
    previewing = false;
    timed = false;
    _starts = null;
    final gen = ++_gen;
    notifyListeners();
    if (whole) {
      // ONE mp3 for the whole surah. The start time of the chosen ayah comes
      // from mp3quran's ayah timing, then the player jumps there.
      ayah = 0;
      this.all = true;
      try {
        final url = settings.rec
            .substring(2)
            .replaceAll('{S}', s.toString().padLeft(3, '0'));
        // saved in the app? then it plays with no internet at all
        final local = offline.wholeFile(settings.rec, s);
        final dur = await _p.setAudioSource(ConcatenatingAudioSource(children: [
          AudioSource.uri(
            local != null ? Uri.file(local) : Uri.parse(url),
            tag: MediaItem(
              id: '$s',
              title: kSurahs[s - 1].ar,
              artist: reciterName(),
            ),
          ),
        ])) ??
            _p.duration;
        if (gen != _gen) return;
        notifyListeners();
        if (a <= 1) {
          // from the beginning: start at once, learn the times meanwhile
          _p.play().catchError((Object _) {
            error = true;
            notifyListeners();
          });
        }
        var starts = local != null ? offline.savedTiming(settings.rec, s) : null;
        final fromDisk = starts != null;
        starts ??= await _timingFor(s, dur);
        if (gen != _gen) return;
        if (local != null && starts != null && !fromDisk) {
          offline.saveTiming(settings.rec, s, starts); // keep it for offline use
        }
        final exact = starts != null;
        starts ??= a > 1 ? await _estimateStarts(s, dur) : null;
        if (gen != _gen) return;
        if (starts != null && exact) {
          _starts = starts;
          timed = true;
          ayah = a > 1 ? a : 1;
        }
        if (a > 1 && starts != null && a <= starts.length) {
          await _p.seek(Duration(milliseconds: math.max(0, starts[a - 1] - 200)));
          if (gen != _gen) return;
        }
        notifyListeners();
        if (a > 1) {
          _p.play().catchError((Object _) {
            error = true;
            notifyListeners();
          });
        }
      } catch (_) {
        error = true;
        notifyListeners();
      }
      return;
    }
    if (a < 1) {
      a = 1; // switching from a whole-surah reciter
      ayah = 1;
      _base = 1;
    }
    try {
      final last = all ? kSurahs[s - 1].count : a;
      // when every ayah is saved in the app, no server is needed at all
      var needNet = false;
      for (var i = a; i <= last; i++) {
        if (offline.ayahFile(settings.rec, s, i) == null) {
          needNet = true;
          break;
        }
      }
      String? folder;
      if (needNet) {
        folder = await _folder(settings.rec);
        if (folder == null) {
          error = true; // this reciter has no audio on the server
          notifyListeners();
          return;
        }
      }
      AudioSource src(int i) {
        final f = offline.ayahFile(settings.rec, s, i);
        return AudioSource.uri(
          f != null ? Uri.file(f) : Uri.parse(_url(folder!, s, i)),
          tag: MediaItem(
            id: '$s:$i',
            title: '${kSurahs[s - 1].ar} • $i',
            artist: reciterName(),
          ),
        );
      }

      final items = <AudioSource>[for (var i = a; i <= last; i++) src(i)];
      await _p.setAudioSource(ConcatenatingAudioSource(children: items));
      _p.play().catchError((Object _) {
        error = true;
        notifyListeners();
      });
    } catch (_) {
      error = true;
      notifyListeners();
    }
  }

  /// One ayah in Mishary Alafasy's voice, used by the recitation coach.
  int corrMs = 0; // estimated length of the slice being replayed (0 = whole rest of the ayah)

  Future<void> playCorrection(int s, int a,
      {double from = 0, double to = 0}) async {
    corrMs = 0;
    azkar = false;
    whole = false;
    timed = false;
    _starts = null;
    _gen++;
    surah = s;
    ayah = a;
    all = false;
    _base = a;
    error = false;
    correcting = true;
    notifyListeners();
    try {
      var cached = _ayahCache['${s}_$a'];
      if (cached != null && !File(cached).existsSync()) {
        _ayahCache.remove('${s}_$a'); // the system cleaned it up: use the network
        cached = null;
      }
      if (cached == null) {
        final disk = '${Directory.systemTemp.path}/ay_${s}_$a.mp3';
        try {
          final f = File(disk); // complete files only (.part is renamed at the end)
          if (f.existsSync() && f.lengthSync() > 0) {
            cached = disk;
            _ayahCache['${s}_$a'] = disk;
          }
        } catch (_) {}
      }
      if (cached != null) _touch(cached);
      final tag = MediaItem(
        id: '$s:$a',
        title: '${kSurahs[s - 1].ar} • $a',
        artist: 'مشاری العفاسی',
      );
      // 1) bundled inside the app (works with no internet at all),
      // 2) already downloaded, 3) the network
      final bundled = await _bundledCoach(s, a);
      final dur = await _p.setAudioSource(ConcatenatingAudioSource(children: [
        bundled != null
            ? AudioSource.asset(bundled, tag: tag)
            : AudioSource.uri(
                cached != null ? Uri.file(cached) : Uri.parse(_coachUrl(s, a)),
                tag: tag,
              ),
      ]));
      // start a little before the wrong word (estimated from letter count)
      if (from > 0 && dur != null) {
        final ms = (dur.inMilliseconds * from).round() - 500;
        if (ms > 0) await _p.seek(Duration(milliseconds: ms));
      }
      // only the slice around the wrong word (estimated), not the whole ayah
      if (to > from && dur != null) {
        corrMs = ((to - from) * dur.inMilliseconds).round() + 1000;
      }
      _p.play().catchError((Object _) {
        error = true;
        notifyListeners();
      });
    } catch (_) {
      error = true;
      notifyListeners();
    }
  }

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..maxConnectionsPerHost = 6;

  // Coach voice (one ayah per file), downloaded ahead of time so a correction
  // starts at once from a local file instead of waiting for the network.
  final Map<String, String> _ayahCache = {}; // 's_a' -> local mp3 (oldest first)
  final Set<String> _ayahLoading = {};

  // Teacher's voice bundled in the app: assets/coach/SSSAAA.mp3 (surah + ayah,
  // 3 digits each). Missing files are fine: the app falls back to the cache and
  // then to the network. Answers are remembered, so each file is probed once.
  final Map<String, bool> _bundledHas = {};

  Future<String?> _bundledCoach(int s, int a) async {
    final path =
        'assets/coach/${s.toString().padLeft(3, '0')}${a.toString().padLeft(3, '0')}.mp3';
    final known = _bundledHas[path];
    if (known == false) return null;
    if (known == true) return path;
    try {
      await rootBundle.load(path);
      _bundledHas[path] = true;
      return path;
    } catch (_) {
      _bundledHas[path] = false;
      return null;
    }
  }

  String _coachUrl(int s, int a) =>
      'https://everyayah.com/data/$kCoachReciter/${s.toString().padLeft(3, '0')}${a.toString().padLeft(3, '0')}.mp3';

  bool _trimming = false; // one clean-up at a time
  final Set<String> _writing = {}; // files being downloaded right now

  /// Keeps the downloaded audio under [kAudioCacheMaxBytes]: the least recently
  /// used files go first, and anything older than [kAudioCacheMaxAge] goes
  /// anyway. Also removes files that earlier sessions or older app versions
  /// left in the temp folder. Files in [keepPaths] are never removed.
  Future<void> trimCache({Set<String> keepPaths = const {}}) async {
    if (_trimming) return;
    _trimming = true;
    try {
      final files = <_CachedFile>[];
      await for (final e in Directory.systemTemp.list()) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        // '.mp3.part' = a download that never finished (older session)
        final ours = (name.startsWith('ay_') || name.startsWith('w_')) &&
            (name.endsWith('.mp3') || name.endsWith('.mp3.part'));
        if (!ours) continue;
        final st = await e.stat();
        files.add(_CachedFile(e, st.size, st.modified));
      }
      files.sort((x, y) => x.time.compareTo(y.time)); // oldest first
      var total = 0;
      for (final f in files) {
        total += f.size;
      }
      final now = DateTime.now();
      for (final f in files) {
        final tooOld = now.difference(f.time) > kAudioCacheMaxAge;
        if (!tooOld && total <= kAudioCacheMaxBytes) break; // the rest is newer
        if (keepPaths.contains(f.file.path) || _writing.contains(f.file.path)) {
          continue;
        }
        try {
          await f.file.delete();
          total -= f.size;
        } catch (_) {}
        _ayahCache.removeWhere((_, p) => p == f.file.path);
      }
    } catch (_) {
    } finally {
      _trimming = false;
    }
  }

  /// Marks a cached file as just used, so it is the last one to be removed.
  Future<void> _touch(String path) async {
    try {
      await File(path).setLastModified(DateTime.now());
    } catch (_) {}
  }

  /// Downloads [url] into [path]. The data goes to a '.part' file first and is
  /// renamed only when complete, so a broken download never leaves a half file
  /// that could be played or that wastes space.
  Future<bool> _download(String url, String path) async {
    final part = File('$path.part');
    _writing.add(path);
    _writing.add(part.path);
    try {
      final req = await _http.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        return false;
      }
      await res.timeout(const Duration(seconds: 20)).pipe(part.openWrite());
      await part.rename(path);
      return true;
    } catch (_) {
      try {
        if (part.existsSync()) await part.delete();
      } catch (_) {}
      return false;
    } finally {
      _writing.remove(path);
      _writing.remove(part.path);
    }
  }

  Future<void> prefetchAyah(int s, int a) async {
    final key = '${s}_$a';
    if (_ayahCache.containsKey(key) || _ayahLoading.contains(key)) return;
    if (await _bundledCoach(s, a) != null) return;
    _ayahLoading.add(key);
    try {
      final path = '${Directory.systemTemp.path}/ay_$key.mp3';
      if (await _download(_coachUrl(s, a), path)) {
        _ayahCache[key] = path;
        await trimCache(keepPaths: {path});
      }
    } catch (_) {
    } finally {
      _ayahLoading.remove(key);
    }
  }

  /// Plays one lesson file and returns when it has finished. The file is kept
  /// in the temp cache ('w_' names are cleaned by trimCache). false = failed.
  /// Uses the app's ONE player (just_audio_background allows only one).
  Future<bool> lessonClip(
      String url, String name, String title, bool Function() alive) async {
    try {
      final path = '${Directory.systemTemp.path}/w_$name.mp3';
      final f = File(path);
      if (!f.existsSync() || f.lengthSync() == 0) {
        if (!await _download(url, path)) return false;
      }
      if (!alive()) return true;
      lesson = true;
      await _p.pause();
      await _p.setAudioSource(AudioSource.uri(Uri.file(path),
          tag: MediaItem(id: 'lesson_$name', title: title)));
      if (!alive()) return true;
      await _p.play(); // completes at the end of the file, or on stop
      return true;
    } catch (_) {
      return !alive();
    }
  }

  String reciterLabel() => correcting ? 'مشاری العفاسی • ڕاستکردنەوە' : reciterName();

  Future<void> toggle() async {
    if (_p.playing) {
      await _p.pause();
    } else {
      _p.play().catchError((Object _) {});
    }
  }

  void next() {
    if (whole) {
      final st = _starts;
      if (timed && st != null && ayah >= 1 && ayah < st.length) {
        ayah = ayah + 1;
        notifyListeners();
        _p.seek(Duration(milliseconds: st[ayah - 1]));
        return;
      }
      if (surah < 114) play(surah + 1, 1, all: true); // next surah
      return;
    }
    if (surah != 0 && ayah < kSurahs[surah - 1].count) {
      play(surah, ayah + 1, all: all);
    }
  }

  void prev() {
    if (whole) {
      final st = _starts;
      if (timed && st != null && ayah > 1 && ayah <= st.length) {
        ayah = ayah - 1;
        notifyListeners();
        _p.seek(Duration(milliseconds: ayah == 1 ? 0 : st[ayah - 1]));
        return;
      }
      if (surah > 1) play(surah - 1, 1, all: true); // previous surah
      return;
    }
    if (surah != 0 && ayah > 1) play(surah, ayah - 1, all: all);
  }

  Future<void> stop() async {
    _gen++;
    lesson = false;
    azkar = false;
    azkarSet = '';
    surah = 0;
    ayah = 0;
    all = false;
    whole = false;
    timed = false;
    _starts = null;
    previewing = false;
    playing = false;
    error = false;
    correcting = false;
    notifyListeners();
    try {
      await _p.stop();
    } catch (_) {}
  }

  /// Android package name (the main process is named after it).
  Future<String?> _pkg() async {
    if (_appId != null) return _appId;
    try {
      final b = await File('/proc/self/cmdline').readAsBytes();
      final end = b.indexOf(0);
      _appId = String.fromCharCodes(end < 0 ? b : b.sublist(0, end)).trim();
    } catch (_) {}
    return _appId;
  }

  /// The azkar recording is copied once from the app assets to a real file
  /// (the background player plays files most reliably).
  Future<String> _azkarFile() async {
    final f = File('${Directory.systemTemp.path}/azkar_peshawa.mp3');
    if (!f.existsSync() || f.lengthSync() < 1000000) {
      final d = await rootBundle.load('assets/audio/azkar.mp3');
      await f.writeAsBytes(
          d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes),
          flush: true);
    }
    return f.path;
  }

  /// Plays the azkar recording (the same file for morning 'm' and evening 'e').
  Future<void> playAzkar(String set) async {
    try {
      await _p.stop();
    } catch (_) {}
    surah = 0;
    ayah = 0;
    all = false;
    whole = false;
    timed = false;
    _starts = null;
    _gen++;
    correcting = false;
    previewing = false;
    error = false;
    azkar = true;
    azkarSet = set;
    notifyListeners();
    try {
      final path = await _azkarFile();
      await _p.setAudioSource(AudioSource.uri(
        Uri.file(path),
        tag: MediaItem(
          id: 'azkar_$set',
          title: set == 'm' ? 'زیکری بەیانیان' : 'زیکری ئێواران',
          artist: 'پێشەوا قادر الکردی',
        ),
      ));
      _p.play().catchError((Object _) {
        azkar = false;
        error = true;
        notifyListeners();
      });
    } catch (_) {
      azkar = false;
      error = true;
      notifyListeners();
    }
  }

  /// Plays the muezzin's file (res/raw/<raw>.mp3) so it can be heard in settings.
  Future<void> previewAdhan(String raw, String title) async {
    try {
      await _p.stop();
    } catch (_) {}
    azkar = false;
    surah = 0;
    ayah = 0;
    all = false;
    whole = false;
    timed = false;
    _starts = null;
    _gen++;
    correcting = false;
    error = false;
    previewing = true;
    notifyListeners();
    try {
      if (Platform.isIOS) {
        // iOS: the 30-second clip that is also used as the notification sound
        await _p.setAudioSource(AudioSource.asset(
          'assets/adhan_ios/$raw.wav',
          tag: MediaItem(id: 'adhan_$raw', title: title),
        ));
      } else {
        final pkg = await _pkg();
        if (pkg == null || pkg.isEmpty) throw StateError('no package name');
        await _p.setAudioSource(AudioSource.uri(
          Uri.parse('android.resource://$pkg/raw/$raw'),
          tag: MediaItem(id: 'adhan_$raw', title: title),
        ));
      }
      _p.play().catchError((Object _) {});
    } catch (_) {
      previewing = false;
      // fall back to a real notification with this muezzin's sound
      AdhanScheduler.testNow(raw: raw);
    }
  }
}

final AudioCtl audio = AudioCtl();

class PlayerBar extends StatelessWidget {
  final bool openSettings;
  const PlayerBar({super.key, this.openSettings = true});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([audio, settings]),
      builder: (context, _) {
        if (audio.surah == 0) return const SizedBox.shrink();
        final info = kSurahs[audio.surah - 1];
        return Material(
          color: _green,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: openSettings
                          ? () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                    builder: (_) => const SettingsPage()),
                              )
                          : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            audio.whole && !audio.timed
                                ? info.ar
                                : '${info.ar} • ئایەتی ${audio.ayah}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              fontFamilyFallback: _arFonts,
                            ),
                          ),
                          Text(
                            audio.error
                                ? 'دەنگەکە نەکرایەوە. ئینتەرنێت بپشکنە'
                                : audio.reciterLabel(),
                            style: const TextStyle(
                                color: Color(0xCCFFFFFF), fontSize: 12.5),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Row(
                      children: [
                        IconButton(
                          color: Colors.white,
                          onPressed: audio.prev,
                          icon: const Icon(Icons.skip_previous),
                        ),
                        IconButton(
                          color: Colors.white,
                          onPressed: audio.toggle,
                          icon: Icon(
                              audio.playing ? Icons.pause : Icons.play_arrow),
                        ),
                        IconButton(
                          color: Colors.white,
                          onPressed: audio.next,
                          icon: const Icon(Icons.skip_next),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    color: Colors.white,
                    onPressed: audio.stop,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PlayAllButton extends StatelessWidget {
  final int n;
  const _PlayAllButton(this.n);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final on = audio.surah == n && audio.all;
        return FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFF0C14B),
            foregroundColor: const Color(0xFF1B2A1F),
          ),
          onPressed: () => on ? audio.toggle() : audio.play(n, 1, all: true),
          icon: Icon(on && audio.playing ? Icons.pause : Icons.play_arrow),
          label: Text(on && audio.playing ? 'ڕاگرتن' : 'گوێگرتن'),
        );
      },
    );
  }
}

Future<bool> _askYesNo(BuildContext c, String msg, String yes) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      content: Text(msg, style: const TextStyle(height: 1.7)),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('نەخێر')),
        TextButton(
            onPressed: () => Navigator.of(ctx).pop(true), child: Text(yes)),
      ],
    ),
  );
  return r == true;
}

/// Save / remove ONE surah of the chosen reciter for listening with no internet.
class _OfflineButton extends StatelessWidget {
  final int n;
  const _OfflineButton(this.n);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([offline, settings]),
      builder: (context, _) {
        final rec = settings.rec;
        final saved = offline.has(rec, n);
        final busy = offline.busySurah == n;
        final blocked = offline.busySurah != 0 && !busy;
        final pct = (offline.progress * 100).round();
        final label = busy
            ? (pct > 0 ? 'ڕاگرتن $pct%' : 'ڕاگرتن...')
            : (saved ? 'بێ ئینتەرنێت ✓' : 'دابەزاندن');
        return OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: const BorderSide(color: Color(0x99FFFFFF)),
          ),
          onPressed: blocked
              ? null
              : () async {
                  if (busy) {
                    offline.cancel();
                    return;
                  }
                  if (saved) {
                    final yes = await _askYesNo(
                        context,
                        'ئەم سورەتە لە مۆبایلەکەت بسڕدرێتەوە؟ (دەتوانیت دووبارە دایبەزێنیت)',
                        'سڕینەوە');
                    if (yes) await offline.deleteSurah(rec, n);
                    return;
                  }
                  final ok = await offline.startOne(n);
                  if (!ok && offline.note != null && context.mounted) {
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text(offline.note!)));
                  }
                },
          icon: Icon(busy
              ? Icons.close
              : (saved ? Icons.download_done : Icons.download)),
          label: Text(label),
        );
      },
    );
  }
}

/// Settings: save every surah of the chosen reciter, or remove them all.
class _OfflineManager extends StatefulWidget {
  const _OfflineManager();

  @override
  State<_OfflineManager> createState() => _OfflineManagerState();
}

class _OfflineManagerState extends State<_OfflineManager> {
  final Set<int> _sel = <int>{};

  Widget _listRow(IconData icon, String title, String value, VoidCallback tap) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _lineColor(context)),
        ),
        child: ListTile(
          onTap: tap,
          leading: Icon(icon, color: _gold),
          title: Text(title,
              style: TextStyle(
                  fontWeight: FontWeight.bold, color: _inkColor(context))),
          subtitle: Text(value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: _mutedColor(context))),
          trailing: const Icon(Icons.expand_more),
        ),
      ),
    );
  }

  Future<void> _pickReciter() async {
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? _darkBg
          : _creamBg,
      clipBehavior: Clip.antiAlias,
      builder: (c) => _SheetPattern(child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
        children: [
          for (final r in allReciters())
            _RadioTile(
              label: r[1],
              on: settings.rec == r[0],
              onTap: () => Navigator.pop(c, r[0]),
            ),
        ],
      )),
    );
    if (id == null) return;
    settings.setRec(id);
    if (audio.surah != 0) audio.play(audio.surah, audio.ayah, all: audio.all);
  }

  Future<void> _pickSurahs() async {
    var q = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? _darkBg
          : _creamBg,
      clipBehavior: Clip.antiAlias,
      builder: (c) => _SheetPattern(child: StatefulBuilder(
        builder: (c, setSheet) {
          final items = kSurahs
              .where((s) =>
                  q.isEmpty ||
                  '${s.n}' == q ||
                  s.ar.contains(q) ||
                  s.en.toLowerCase().contains(q))
              .toList();
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    onChanged: (v) => setSheet(() => q = v.trim().toLowerCase()),
                    decoration: const InputDecoration(
                      hintText: 'گەڕان بە ناو یان ژمارە...',
                      prefixIcon: Icon(Icons.search),
                    ),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (c, i) {
                      final s = items[i];
                      final saved = offline.has(settings.rec, s.n);
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        child: Material(
                          color: _cardColor(c),
                          clipBehavior: Clip.antiAlias,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                                color: saved || _sel.contains(s.n) ? _gold : _lineColor(c)),
                          ),
                          child: CheckboxListTile(
                        activeColor: _gold,
                        side: const BorderSide(color: _gold, width: 2),
                        value: saved || _sel.contains(s.n),
                        title: Text('${s.n}. ${s.ar}',
                            style:
                                const TextStyle(fontFamilyFallback: _arFonts)),
                        subtitle: saved ? const Text('دابەزێنراوە ✓') : null,
                        onChanged: saved
                            ? null
                            : (v) => setSheet(() {
                                  if (v == true) {
                                    _sel.add(s.n);
                                  } else {
                                    _sel.remove(s.n);
                                  }
                                }),
                      ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: FilledButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('تەواو'),
                  ),
                ),
              ],
            ),
          );
        },
      )),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([offline, settings]),
      builder: (context, _) {
        final rec = settings.rec;
        final count = offline.countFor(rec);
        final running = offline.all;
        final todo = _sel.where((s) => !offline.has(rec, s)).toList()..sort();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _listRow(
                Icons.menu_book,
                'سورەتەکان',
                todo.isEmpty
                    ? 'سورەت هەڵبژێرە'
                    : todo.map((s) => kSurahs[s - 1].ar).join('، '),
                _pickSurahs),
            _listRow(Icons.record_voice_over, 'قارییەکان', reciterName(),
                _pickReciter),
            const SizedBox(height: 10),
            if (running) ...[
              LinearProgressIndicator(value: offline.overall),
              const SizedBox(height: 6),
              Text(
                  'دەدابەزێت... ${offline.allDone} لە ${offline.allTotal} سورەت',
                  style: TextStyle(color: _mutedColor(context))),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: offline.cancel,
                icon: const Icon(Icons.close),
                label: const Text('ڕاگرتن'),
              ),
            ] else
              FilledButton.icon(
                onPressed: todo.isEmpty || offline.busySurah != 0
                    ? null
                    : () => offline.downloadMany(todo, rec),
                icon: const Icon(Icons.download),
                label: Text(todo.isEmpty
                    ? 'دابەزاندن'
                    : 'دابەزاندنی ${todo.length} سورەت'),
              ),
            if (offline.note != null && !running) ...[
              const SizedBox(height: 8),
              Text(offline.note!,
                  style: const TextStyle(color: Color(0xFFB3261E))),
            ],
            const SizedBox(height: 14),
            Text('$count لە ١١٤ سورەتی ئەم قارییە دابەزێنراوە',
                textAlign: TextAlign.center,
                style: TextStyle(color: _mutedColor(context))),
            if (!running && count > 0)
              TextButton.icon(
                onPressed: () async {
                  final yes = await _askYesNo(
                      context,
                      'هەموو دەنگە دابەزێنراوەکان (هەموو قاریەکان) لە مۆبایلەکەت دەسڕێنەوە؟',
                      'سڕینەوە');
                  if (yes) await offline.deleteAll();
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('سڕینەوەی هەموو دابەزێنراوەکان'),
              ),
          ],
        );
      },
    );
  }
}

/// Settings: copy the record of the last reading (to send for tuning), or clear it.
/// ڕاپۆرتی مایک شاراوەیە. بۆ گەڕاندنەوەی: بیکە بە true.
const bool kShowRecLog = false;

class _RecLogCard extends StatelessWidget {
  const _RecLogCard();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(context),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _lineColor(context)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ئەپەکە ڕاپۆرتێکی کورت لە دوایین خوێندنەوەی مایک هەڵدەگرێت: چی بیستراوە و کام وشە ڕاست یان هەڵە دانراوە. دوای خوێندنەوەیەک، کۆپی بکە و بۆ باشترکردنی سیستەمەکە بینێرە. هیچ شتێک خۆکارانە ناگەیەنرێت.',
                style: TextStyle(
                    fontSize: 13, height: 1.7, color: _mutedColor(context)),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: recLog.dump()));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(
                                'ڕاپۆرت کۆپی کرا (${recLog.length} دێڕ). لە گفتوگۆکە paste ی بکە')));
                      }
                    },
                    icon: const Icon(Icons.copy),
                    label: const Text('کۆپیکردنی ڕاپۆرتی خوێندنەوە'),
                  ),
                  OutlinedButton.icon(
                    onPressed: recLog.clear,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('سڕینەوە'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------- settings page ----------
// ---------- About ----------

// Edit these to change the "About" page.
const String kAboutCity = 'سەیدسادق';
const String kAboutFacebook = 'https://www.facebook.com/share/1DDuQyYkkM/';
const String kAboutMap =
    'https://www.google.com/maps/search/?api=1&query=Said+Sadiq';
const String kAboutText =
    'لەپاش سوپاس و ستایشی خوای گەورە، و درود و سڵاو لەسەر گیانی پاکی پێغەمبەر (د.خ)، '
    'توانیم ئەم بەرنامەیە دروست بکەم، بۆ ئەوەی خزمەتێک بێت بە قورئانی پیرۆز، '
    'و خوێندنەوە و فێربوونی بۆ هەموو کەسێک ئاسانتر بکات.';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  Future<void> _openLink(BuildContext c, String url) async {
    final messenger = ScaffoldMessenger.of(c);
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!ok) {
      await Clipboard.setData(ClipboardData(text: url));
      messenger.showSnackBar(
          const SnackBar(content: Text('لینکەکە کۆپی کرا')));
    }
  }

  Widget _action(BuildContext c, IconData icon, String label, String url) {
    return Expanded(
      child: Material(
        color: const Color(0x22FFFFFF),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: Color(0x44FFFFFF)),
        ),
        child: InkWell(
          onTap: () => _openLink(c, url),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
            child: Column(
              children: [
                Icon(icon, color: Colors.white, size: 30),
                const SizedBox(height: 8),
                Text(label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 14)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext c, Widget child) {
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _cardColor(c),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFD3AC55), width: 1.5),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext c) {
    final sections = <(IconData, String, String)>[
      (Icons.menu_book, 'قورئانی پیرۆز',
          '١١٤ سوورەت، تەفسیر، دەنگی قاریەکان و دابەزاندنی، گەڕان و نیشانەکردن'),
      (Icons.mic, 'خوێندنەوە و فێرکردن',
          'پشکنینی خوێندنەوە بە مایکرۆفۆن، بە چەند ئاستێک'),
      (Icons.explore, 'قیبلەنما', 'دیاریکردنی ئاراستەی قیبلە'),
      (Icons.auto_awesome, 'زیکرەکان', 'زیکری بەیانیان و ئێواران'),
      (Icons.access_time_filled, 'کاتەکانی بانگ',
          'کاتی پێنج نوێژەکە، بانگدان و خشتەی مانگانە'),
      (Icons.school, 'تەجوید و فێرکردن',
          '${kTajweedLessons.length} وانە لەگەڵ تاقیکردنەوە'),
      (Icons.settings, 'ڕێکخستنەکان', 'هەڵبژاردنی قاری، بانگبێژ و تەفسیر'),
    ];
    return _PageScaffold(
      appBar: AppBar(title: const Text('دەربارە')),
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [Color(0xFF07296B), Color(0xFF0B5CB8)],
                  ),
                  border:
                      Border.all(color: const Color(0xFFD3AC55), width: 1.5),
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.menu_book, size: 46, color: _gold),
                    const SizedBox(height: 8),
                    const Text('قورئانی پیرۆز',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 24,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        _action(c, Icons.near_me, kAboutCity, kAboutMap),
                        const SizedBox(width: 12),
                        _action(c, Icons.facebook, 'فەیسبووک', kAboutFacebook),
                      ],
                    ),
                  ],
                ),
              ),
              _card(
                c,
                Text(kAboutText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 14.5, height: 1.9, color: _inkColor(c))),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 14, 4, 6),
                child: Text('بەش و تایبەتمەندییەکان',
                    style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
              ),
              for (final (icon, title, info) in sections)
                Container(
                  margin: const EdgeInsets.symmetric(vertical: 6),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _cardColor(c),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                        color: const Color(0xFFD3AC55), width: 1.5),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x33000B24),
                          blurRadius: 10,
                          offset: Offset(0, 4)),
                    ],
                  ),
                  child: IntrinsicHeight(
                    child: Row(
                      children: [
                        // icon box in the app's own blue
                        Center(
                          child: Container(
                            width: 60,
                            height: 60,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                begin: Alignment.topRight,
                                end: Alignment.bottomLeft,
                                colors: [Color(0xFF0B5CB8), Color(0xFF051C4E)],
                              ),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Icon(icon, size: 32, color: Colors.white),
                          ),
                        ),
                        const VerticalDivider(
                            width: 22,
                            thickness: 2,
                            indent: 6,
                            endIndent: 6,
                            color: Color(0xFF0B5CB8)),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title,
                                  style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                      color: _inkColor(c))),
                              const SizedBox(height: 4),
                              Text(info,
                                  style: TextStyle(
                                      fontSize: 14, color: _mutedColor(c))),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// One row per fard prayer: on = the Adhan sound, off = nothing.
  Widget _prayerRow(BuildContext c, int slot) {
    const idx = [0, 2, 3, 4, 5]; // PrayerDay.list positions
    final on = adhanPrefs.mode[slot] != 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(c),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _lineColor(c)),
        ),
        child: ListTile(
          leading: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0x26D9A21B),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(kPrayerIcons[idx[slot]], color: _gold),
          ),
          title: Text(
            kPrayerShort[idx[slot]],
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: _inkColor(c)),
          ),
          trailing: Switch(
            value: on,
            activeColor: _gold,
            onChanged: (v) async {
              await adhanPrefs.setMode(slot, v ? 3 : 0);
              if (v) await AdhanScheduler.ensurePermissions();
            },
          ),
          onTap: () async {
            await adhanPrefs.setMode(slot, on ? 0 : 3);
            if (!on) await AdhanScheduler.ensurePermissions();
          },
        ),
      ),
    );
  }

  void _select(String f) {
    settings.setRec(f);
    if (audio.surah != 0) audio.play(audio.surah, audio.ayah, all: audio.all);
  }

  Widget _head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 22, 4, 6),
        child: Text(
          t,
          style: const TextStyle(
              fontSize: 17, fontWeight: FontWeight.bold, color: _gold),
        ),
      );

  Widget _opt(BuildContext c, String label, bool on, VoidCallback tap,
      {Widget? trailing, bool arabic = false, String? sub}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(c),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: on ? _gold : _lineColor(c)),
        ),
        child: ListTile(
          onTap: tap,
          leading: Icon(
              on ? Icons.radio_button_checked : Icons.radio_button_off,
              color: _gold),
          title: Text(
            label,
            style: TextStyle(
              fontSize: arabic ? 19 : 16,
              color: _inkColor(c),
              fontFamilyFallback: _arFonts,
            ),
          ),
          subtitle: sub == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(sub,
                      style: TextStyle(
                          fontSize: 12.5, height: 1.6, color: _mutedColor(c))),
                ),
          trailing: trailing,
        ),
      ),
    );
  }

  /// A sub page opened from one of the settings cards.
  Future<void> _openSection(
      String title, List<Widget> Function(BuildContext) items) {
    return Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ListenableBuilder(
        listenable: Listenable.merge([settings, adhanPrefs]),
        builder: (c, _) => _PageScaffold(
          bottomNavigationBar: const PlayerBar(openSettings: false),
          appBar: AppBar(
              title: Text(title,
                  style: const TextStyle(fontWeight: FontWeight.bold))),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
                children: items(c),
              ),
            ),
          ),
        ),
      ),
    ));
  }

  void _openReciters() => _openSection(
      'قورئان خوێن',
      (c) => [
            for (final r in allReciters())
              _opt(
                c,
                r[1],
                settings.rec == r[0],
                () => _select(r[0]),
                arabic: true,
                trailing: settings.custom.any((x) => x[0] == r[0])
                    ? IconButton(
                        onPressed: () => settings.removeReciter(r[0]),
                        icon: const Icon(Icons.close),
                      )
                    : null,
              ),
          ]);

  Future<void> _openMuezzins() async {
    await _openSection(
        'بانگبێژ',
        (c) => [
              for (final m in kMuezzins)
                _opt(c, m[1], adhanPrefs.muezzin == m[0], () {
                  adhanPrefs.setMuezzin(m[0]);
                  audio.previewAdhan(m[0], m[1]); // hear it
                }, arabic: true),
              _head('ئاگادارکردنەوەی کاتەکانی بانگ'),
              for (var k = 0; k < 5; k++) _prayerRow(c, k),
              const _AdhanPermButton(),
            ]);
    if (audio.previewing) audio.stop(); // stop the muezzin sample
  }

  void _openTafsir() => _openSection(
      'تەفسیری قورئان',
      (c) => [
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _cardColor(c),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFFD3AC55), width: 1.5),
              ),
              child: Row(
                children: [
                  const Icon(Icons.touch_app, color: Color(0xFF0B5CB8)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('پەنجە بنێ بە ژمارەی ئایەتەکان بۆ بینینی تەفسیر',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: _inkColor(c))),
                  ),
                ],
              ),
            ),
            for (final t in kTrOptions)
              _opt(c, _trLabels[t] ?? '', settings.tr == t,
                  () => settings.setTr(t)),
          ]);

  void _openDownloads() => _openSection(
      'دابەزاندنی سورەتەکان', (c) => const [_OfflineManager()]);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([settings, adhanPrefs]),
      builder: (context, _) {
        return _PageScaffold(
          bottomNavigationBar: const PlayerBar(openSettings: false),
          appBar: AppBar(
            title: const Text('ڕێکخستنەکان',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 32),
                children: [
                  _CardGrid(children: [
                    _DashTile(
                      icon: Icons.record_voice_over,
                      title: 'قورئان خوێن',
                      subtitle: reciterName(),
                      onTap: _openReciters,
                    ),
                    _DashTile(
                      icon: Icons.campaign,
                      title: 'بانگبێژ',
                      subtitle: _muezzinName(adhanPrefs.muezzin),
                      onTap: _openMuezzins,
                    ),
                    _DashTile(
                      icon: Icons.auto_stories,
                      title: 'تەفسیر',
                      subtitle: 'تەفسیری قورئان',
                      onTap: _openTafsir,
                    ),
                    ListenableBuilder(
                      listenable: offline,
                      builder: (context, _) => _DashTile(
                        icon: Icons.download_for_offline,
                        title: 'دابەزاندنی سورەتەکان',
                        subtitle: offline.all
                            ? 'دەدابەزێت... ${(offline.overall * 100).round()}%'
                            : '${offline.countFor(settings.rec)} لە ١١٤ سورەت',
                        onTap: _openDownloads,
                      ),
                    ),
                  ]),
                  if (kShowRecLog) ...[
                    _head('ڕاپۆرتی خوێندنەوەی مایک'),
                    const _RecLogCard(),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Two-column grid of cards, same look as the dashboard.
class _CardGrid extends StatelessWidget {
  final List<Widget> children;
  const _CardGrid({required this.children});

  @override
  Widget build(BuildContext context) {
    final sc = (math.min(MediaQuery.of(context).size.width, 820.0) / 390)
        .clamp(0.85, 1.2)
        .toDouble();
    return GridView(
      padding: EdgeInsets.zero,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12 * sc,
        crossAxisSpacing: 12 * sc,
        mainAxisExtent: 142 * sc,
      ),
      children: children,
    );
  }
}

// ============================================================
//  Continue reading / bookmarks / search
// ============================================================
class _ContinueCard extends StatelessWidget {
  const _ContinueCard();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: settings.lastTick,
      builder: (context, _, __) {
        final s = settings.lastSurah;
        if (s < 1 || s > 114) return const SizedBox.shrink();
        final info = kSurahs[s - 1];
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Material(
            color: _green,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      SurahPage(number: s, initialAyah: settings.lastAyah),
                ),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    const Icon(Icons.menu_book, color: Color(0xFFF0C14B)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'بەردەوامبوون لە خوێندنەوە',
                            style: TextStyle(
                                color: Color(0xCCFFFFFF), fontSize: 12.5),
                          ),
                          Text(
                            '${info.ar} • ئایەتی ${settings.lastAyah}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.bold,
                              fontFamilyFallback: _arFonts,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.arrow_back, color: Colors.white),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class BookmarksPage extends StatelessWidget {
  const BookmarksPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final items = settings.marks.reversed.toList();
        return _PageScaffold(
          bottomNavigationBar: const PlayerBar(),
          appBar: AppBar(
            title: const Text('نیشانەکان',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          body: items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'هێشتا هیچ ئایەتێکت نیشان نەکردووە. لە ناو سوورەت، دوگمەی نیشانە لەسەر ئایەتێک دابگرە.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 15, height: 1.8, color: _mutedColor(context)),
                    ),
                  ),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _BookmarkTile(items[i]),
                    ),
                  ),
                ),
        );
      },
    );
  }
}

class _BookmarkTile extends StatelessWidget {
  final String k;
  const _BookmarkTile(this.k);

  @override
  Widget build(BuildContext context) {
    final parts = k.split(':');
    final s = (int.tryParse(parts[0]) ?? 1).clamp(1, 114).toInt();
    final a = int.tryParse(parts.length > 1 ? parts[1] : '1') ?? 1;
    final info = kSurahs[s - 1];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _lineColor(context)),
        ),
        child: InkWell(
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SurahPage(number: s, initialAyah: a),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            child: Row(
              children: [
                Expanded(
                  child: FutureBuilder<List<Ayah>>(
                    future: loadSurah(s),
                    builder: (context, snap) {
                      Ayah? ay;
                      final list = snap.data;
                      if (list != null) {
                        for (final x in list) {
                          if (x.n == a) ay = x;
                        }
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${info.ar} • ئایەتی $a',
                            style: const TextStyle(
                              fontSize: 18,
                              color: _gold,
                              fontWeight: FontWeight.bold,
                              fontFamilyFallback: _arFonts,
                            ),
                          ),
                          if (ay != null) ...[
                            const SizedBox(height: 6),
                            Text(
                              ay.ar,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textDirection: TextDirection.rtl,
                              style: TextStyle(
                                fontSize: 20,
                                height: 1.8,
                                color: _inkColor(context),
                                fontFamilyFallback: _arFonts,
                              ),
                            ),
                            if ((ay.puxt ?? '').isNotEmpty)
                              Text(
                                ay.puxt!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.6,
                                  color: _mutedColor(context),
                                ),
                              ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
                IconButton(
                  tooltip: 'سڕینەوە',
                  onPressed: () => settings.toggleMark(s, a),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------- search ----------
final RegExp _diac = RegExp('[\u064B-\u065F\u0670\u06D6-\u06ED\u0640]');
final RegExp _alefs = RegExp('[\u0622\u0623\u0625\u0671]');

String _norm(String s) {
  var t = s.replaceAll(_diac, '').replaceAll(_alefs, '\u0627');
  t = t
      .replaceAll('\u0649', '\u06CC')
      .replaceAll('\u064A', '\u06CC')
      .replaceAll('\u0643', '\u06A9')
      .replaceAll('\u0629', '\u0647')
      .replaceAll('\u06D5', '\u0647');
  return t.toLowerCase();
}

List<String> _buildIndex(Map<String, dynamic> all) {
  final out = <String>[];
  for (var n = 1; n <= 114; n++) {
    final l = all['$n'] as List<dynamic>;
    for (final e in l) {
      final m = e as Map<String, dynamic>;
      out.add(_norm(
          '${m['ar'] ?? ''} ${m['puxt'] ?? ''} ${m['asan'] ?? ''}'));
    }
  }
  return out;
}

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _c = TextEditingController();
  List<String> _index = [];
  final List<List<int>> _pos = [];
  List<List<int>> _res = [];
  bool _loading = true;
  String _q = '';
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _t?.cancel();
    _c.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final all = await loadAll();
    final idx = await compute(_buildIndex, all);
    for (var n = 1; n <= 114; n++) {
      final c = (all['$n'] as List<dynamic>).length;
      for (var i = 0; i < c; i++) {
        _pos.add([n, i]);
      }
    }
    if (!mounted) return;
    setState(() {
      _index = idx;
      _loading = false;
    });
    if (_c.text.trim().length >= 2) _run(_c.text);
  }

  void _onChanged(String v) {
    _t?.cancel();
    _t = Timer(const Duration(milliseconds: 300), () => _run(v));
  }

  void _run(String v) {
    final q = _norm(v.trim());
    final out = <List<int>>[];
    if (q.length >= 2) {
      for (var i = 0; i < _index.length && out.length < 80; i++) {
        if (_index[i].contains(q)) out.add(_pos[i]);
      }
    }
    setState(() {
      _q = q;
      _res = out;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final tr = settings.tr == Tr.none ? Tr.puxt : settings.tr;
        return _PageScaffold(
          bottomNavigationBar: const PlayerBar(),
          appBar: AppBar(
            title: const Text('گەڕان لە ئایەتەکان',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                    child: TextField(
                      controller: _c,
                      autofocus: true,
                      onChanged: _onChanged,
                      decoration: InputDecoration(
                        hintText: 'وشەیەک بنووسە (کوردی، عەرەبی، English)...',
                        prefixIcon: const Icon(Icons.search),
                        filled: true,
                        fillColor: _cardColor(context),
                        contentPadding: const EdgeInsets.symmetric(vertical: 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(color: _lineColor(context)),
                        ),
                      ),
                    ),
                  ),
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(28),
                      child: CircularProgressIndicator(),
                    )
                  else if (_q.length >= 2 && _res.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text('هیچ ئایەتێک نەدۆزرایەوە',
                          style: TextStyle(color: _mutedColor(context))),
                    )
                  else
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                        itemCount: _res.length,
                        itemBuilder: (context, i) {
                          final s = _res[i][0];
                          final ay = _ayahFrom(
                              (_all![ '$s' ] as List<dynamic>)[_res[i][1]]
                                  as Map<String, dynamic>);
                          final info = kSurahs[s - 1];
                          final t = ay.tr(tr) ?? '';
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Material(
                              color: _cardColor(context),
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                                side: BorderSide(color: _lineColor(context)),
                              ),
                              child: InkWell(
                                onTap: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => SurahPage(
                                        number: s, initialAyah: ay.n),
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${info.ar} • ئایەتی ${ay.n}',
                                        style: const TextStyle(
                                          fontSize: 17,
                                          color: _gold,
                                          fontWeight: FontWeight.bold,
                                          fontFamilyFallback: _arFonts,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        ay.ar,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textDirection: TextDirection.rtl,
                                        style: TextStyle(
                                          fontSize: 20,
                                          height: 1.8,
                                          color: _inkColor(context),
                                          fontFamilyFallback: _arFonts,
                                        ),
                                      ),
                                      if (t.isNotEmpty)
                                        Text(
                                          t,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis,
                                          textDirection: TextDirection.rtl,
                                          style: TextStyle(
                                            fontSize: 14,
                                            height: 1.6,
                                            color: _mutedColor(context),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ============================================================
//  Recitation coach (1/2) - pure logic: normalise, match, align
// ============================================================
const Map<int, int> _arFold = {
  0x0622: 0x0627, 0x0623: 0x0627, 0x0625: 0x0627, 0x0671: 0x0627, // آ أ إ ٱ -> ا
  0x0672: 0x0627, 0x0673: 0x0627,
  0x0649: 0x064A, 0x06CC: 0x064A, 0x0626: 0x064A, // ى ی ئ -> ي
  0x0624: 0x0648, // ؤ -> و
  0x0629: 0x0647, 0x06D5: 0x0647, // ة ە -> ه
  0x06A9: 0x0643, // ک -> ك
};
final RegExp _arStrip = RegExp(
    '[ؐ-ًؚ-ٰٟۖ-ۭـ࣓-ࣿ​-‏]');
final RegExp _arMatres = RegExp('[اوي]');

/// Letters only: no harakat / Quranic marks, alef-forms, ya-forms, hamza folded.
String _arNorm(String s) {
  final sb = StringBuffer();
  for (final r in s.replaceAll(_arStrip, '').runes) {
    if (r == 0x0621) continue; // standalone hamza
    final f = _arFold[r] ?? r;
    if (f >= 0x0621 && f <= 0x064A) sb.writeCharCode(f);
  }
  return sb.toString();
}

/// A recogniser writes a stretched sound as a run of letters (قاااالوا،
/// ممممم). That is only how long it was held, not another word: alef runs
/// shrink to one letter, و / ي and other letters from three in a row on to
/// one (و / ي) or two (the rest, a real doubled letter stays doubled).
String _deElong(String s) {
  final sb = StringBuffer();
  var i = 0;
  final r = s.runes.toList();
  while (i < r.length) {
    var j = i;
    while (j < r.length && r[j] == r[i]) {
      j++;
    }
    final n = j - i;
    final c = r[i];
    int keep = n;
    if (c == 0x0627) {
      keep = 1;
    } else if (n >= 3) {
      keep = (c == 0x0648 || c == 0x064A) ? 1 : 2;
    }
    for (var k = 0; k < keep; k++) {
      sb.writeCharCode(c);
    }
    i = j;
  }
  return sb.toString();
}

/// Skeleton for comparing CONNECTED recitation with the expected text: letters
/// only (no harakat), long-vowel letters (ا و ي) removed because a recogniser
/// spells them unreliably, and a doubled letter written once (shadda, merged
/// lam of al-). It has no spaces, so it does not matter where the recogniser
/// put (or forgot) a word boundary.
String _connSkel(String s) {
  final sb = StringBuffer();
  var last = -1;
  for (final r in _arNorm(s).replaceAll(_arMatres, '').runes) {
    if (r == last) continue;
    sb.writeCharCode(r);
    last = r;
  }
  return sb.toString();
}

/// Every letter of the whole Quran as one space-free chain (the same skeleton
/// the coach uses for the open surah), so the coach can tell WHICH surah and
/// ayah the reader is in, not only where inside the open surah. Built once in
/// the background from quran.json (a few surahs per step, the screen stays
/// smooth); until it is ready the coach simply searches the open surah.
class _QuranIndex {
  static _QuranIndex? ready;
  static Future<void>? _job;

  /// Every word of the Quran (letters only, long-vowel letters removed): tells
  /// a REAL Quran word (what the reader said instead) from recogniser noise.
  static Set<String>? vocab;

  /// Every word of the Quran exactly as the coach spells it (long vowels kept).
  static Set<String>? vocabFull;

  final Uint16List text; // the letters
  final Uint8List surahOf; // surah number of each letter
  final Int32List where; // ayah * 1024 + word inside the ayah (0-based)
  final Int32List _ends; // work row of the matcher, kept between calls
  final Int64List _peq = Int64List(0x50); // letter -> pattern mask

  _QuranIndex._(this.text, this.surahOf, this.where)
      : _ends = Int32List(text.length + 1);

  /// Starts building the index (once). Safe to call at every session.
  static void warmUp() {
    if (!kGlobalFinder || ready != null || _job != null) return;
    _job = _build().catchError((Object _) {
      _job = null; // try again at the next session
    });
  }

  static Future<void> _build() async {
    final all = await loadAll();
    final ws = RegExp(r'\s+');
    final letters = <int>[];
    final surahs = <int>[];
    final where = <int>[];
    final vocabSet = <String>{};
    final vocabFullSet = <String>{};
    for (var sn = 1; sn <= 114; sn++) {
      final list = all['$sn'] as List<dynamic>?;
      if (list == null) continue;
      for (final e in list) {
        final m = e as Map<String, dynamic>;
        final n = m['n'] as int;
        var wi = 0;
        for (final tok in (m['ar'] as String).split(ws)) {
          if (tok.isEmpty) continue;
          final w = _arNorm(tok);
          if (w.isEmpty) continue; // same words as the coach's own chain
          vocabSet.add(w.replaceAll(_arMatres, ''));
          vocabFullSet.add(w);
          for (final c in _connSkel(w).codeUnits) {
            letters.add(c);
            surahs.add(sn);
            where.add(n * 1024 + wi);
          }
          wi++;
        }
      }
      if (sn % 6 == 0) await Future<void>.delayed(Duration.zero);
    }
    vocab = vocabSet;
    vocabFull = vocabFullSet;
    ready = _QuranIndex._(Uint16List.fromList(letters),
        Uint8List.fromList(surahs), Int32List.fromList(where));
  }

  /// Best place of [pat] (a letter chain, at most 60 letters) in the whole
  /// Quran: [end index (exclusive), edits, edits of the best OTHER place], or
  /// null. The same bit-parallel approximate matcher as the open-surah search.
  List<int>? locate(String pat) {
    final n = pat.length;
    final m = text.length;
    if (n == 0 || m == 0 || n > 60) return null;
    final peq = _peq;
    for (var i = 0; i < peq.length; i++) {
      peq[i] = 0;
    }
    for (var i = 0; i < n; i++) {
      final c = pat.codeUnitAt(i) - 0x621;
      if (c >= 0 && c < peq.length) peq[c] |= 1 << i;
    }
    final mask = (1 << n) - 1;
    final high = 1 << (n - 1);
    var pv = mask;
    var mv = 0;
    var score = n;
    final ends = _ends;
    ends[0] = n;
    for (var j = 1; j <= m; j++) {
      final c = text[j - 1] - 0x621;
      final eq = (c >= 0 && c < peq.length) ? peq[c] : 0;
      final xv = eq | mv;
      final xh = ((((eq & pv) + pv) ^ pv) | eq) & mask;
      var ph = (mv | ~(xh | pv)) & mask;
      final mh = pv & xh;
      if ((ph & high) != 0) {
        score++;
      } else if ((mh & high) != 0) {
        score--;
      }
      ph = (ph << 1) & mask;
      pv = (((mh << 1) & mask) | ~(xv | ph)) & mask;
      mv = ph & xv;
      ends[j] = score;
    }
    var bj = 1;
    for (var j = 2; j <= m; j++) {
      if (ends[j] < ends[bj]) bj = j;
    }
    var other = n;
    for (var j = 1; j <= m; j++) {
      if ((j - bj).abs() > n + 2 && ends[j] < other) other = ends[j];
    }
    return [bj, ends[bj], other];
  }
}

/// [expected] (a skeleton) is inside [heard] (a skeleton). Exact on purpose;
/// the only slack is the first letter of a longer phrase, which recognisers
/// often lose when the reader joins it to the sound before (the ب of بِسْمِ).
bool _connContains(String heard, String expected, int level) {
  if (expected.length < 4) return false; // too short to prove anything
  if (heard.contains(expected)) return true;
  if (level >= 3) return false; // strict: exact only
  return expected.length >= 6 && heard.contains(expected.substring(1));
}

int _lev(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final c = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var v = cur[j - 1] + 1;
      if (prev[j] + 1 < v) v = prev[j] + 1;
      if (prev[j - 1] + c < v) v = prev[j - 1] + c;
      cur[j] = v;
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return prev[b.length];
}

double _sim(String a, String b) {
  final m = a.length > b.length ? a.length : b.length;
  if (m == 0) return 0;
  return 1 - _lev(a, b) / m;
}

/// Tolerant word comparison (speech recognisers spell Arabic differently
/// from the Uthmani script, e.g. العالمين / العلمين).
bool _sameWord(String h, String e, double thr) {
  if (h.isEmpty || e.isEmpty) return false;
  if (h == e) return true;
  final sh = h.replaceAll(_arMatres, '');
  final se = e.replaceAll(_arMatres, '');
  if (sh.length >= 2 && sh == se) return true;
  final m = h.length > e.length ? h.length : e.length;
  if (m <= 2) return false;
  if ((h.length - e.length).abs() > m * (1 - thr)) return false;
  return 1 - _lev(h, e) / m >= thr;
}

// ============================================================
//  Phonetic layer - Shamsi/Qamari assimilation + Wasl chaining
//  Pure Dart (no packages). kPhoneticLayer = false switches it off
//  everywhere, and the coach then behaves exactly as it did before.
//
//  1. Shamsi / Qamari: the lam of "al-" is not pronounced before a sun
//     letter and the sun letter is doubled instead:
//        ٱلرَّحْمَٰنِ  ->  "ar-rahman"  (not "al-rahman")
//     Before a moon letter the lam stays:  ٱلْحَمْدُ -> "al-hamd".
//     The vowelled text decides (bare lam + shadda on the next letter);
//     words like ٱلَّذِينَ / ٱلَّيْلِ, whose lam carries its own shadda,
//     are therefore never mistaken for a sun-letter article.
//  2. Wasl: the alef of wasl (ٱ) is silent when the word is joined to the
//     word before it, so the words are compared as one space-free chain:
//        بِسْمِ ٱللَّهِ  ->  "bismillah"
//  Words that come from a speech recogniser have no vowel marks, so the
//  same rules are applied there letter by letter (_forms).
// ============================================================
const bool kPhoneticLayer = true;

/// Pronunciation of one Quran word, derived from its vowelled (Uthmani) text.
class PhoneticWord {
  /// The original token, e.g. ٱلرَّحْمَٰنِ
  final String surface;

  /// Letters only, identical to _arNorm(surface).
  final String ortho;

  /// How the word sounds when it is said alone: the lam of al- before a sun
  /// letter is gone, letters with shadda are doubled, letters that are never
  /// pronounced (the alef after waw al-jama'a, the alef of wasl after a
  /// prefix such as و ب ف) are left out.  ٱلرَّحْمَٰنِ -> "اررحمن"
  final String sounded;

  /// Like [sounded], but only the doublings that normal Arabic spelling also
  /// shows (al- + sun letter, merged lam of الليل). This is the form that
  /// can be compared with recogniser text.
  final String spell;

  /// Starts with al- (possibly after a prefix letter).
  final bool hasArticle;

  /// The lam of al- is merged into the following sun letter.
  final bool assimilated;

  /// Starts with the alef of wasl: that alef is silent when the word is
  /// joined to the previous word.
  final bool waslStart;

  /// Ends with a long-vowel letter (ا و ي) that is shortened when the next
  /// word starts with the alef of wasl (فِى ٱلْأَرْضِ is said "fil ard").
  final bool endsWithMadd;

  /// Indexes into [ortho] of the letters that are never pronounced (the
  /// assimilated lam of al-, the wasl alef after a prefix).
  final Set<int> silent;

  PhoneticWord({
    required this.surface,
    required this.ortho,
    required this.sounded,
    required this.spell,
    required this.hasArticle,
    required this.assimilated,
    required this.waslStart,
    required this.endsWithMadd,
    required this.silent,
  });
}

class _Gl {
  final int base;
  final Set<int> marks = <int>{};
  _Gl(this.base);
}

class _Form {
  final String text;
  final bool article; // al- hypothesis of a word without prefix letter
  const _Form(this.text, this.article);
}

class QuranPhonetics {
  QuranPhonetics._();

  static const int _waslaAlef = 0x0671;
  static const int _lam = 0x0644;
  static const int _shadda = 0x0651;
  static const int _silentMark = 0x06DF; // small high zero: letter not read
  static const String _alefS = '\u0627';
  static const String _sun = 'تثدذرزسشصضطظلن';
  static const String _prefixChars = 'وفبكلت';
  static const Set<int> _prefixCodes = {
    0x0648, 0x0641, 0x0628, 0x0643, 0x0644, 0x062A, // و ف ب ك ل ت
  };
  // words whose first lam is part of the word itself (al-ladhi, at-ti):
  // the lam is doubled, it is NOT an assimilated article
  static const Set<String> _relative = {
    'الذي',
    'الذين',
    'التي',
    'الذان',
    'التان',
  };
  static const Set<int> _vowelMarks = {
    0x064B, 0x064C, 0x064D, 0x064E, 0x064F, 0x0650, 0x0651, 0x0652, 0x06DF,
  };
  static const Set<int> _tanween = {0x064B, 0x064C, 0x064D};

  static bool _isMark(int r) =>
      (r >= 0x0610 && r <= 0x061A) ||
      (r >= 0x064B && r <= 0x065F) ||
      r == 0x0670 ||
      (r >= 0x06D6 && r <= 0x06ED) ||
      r == 0x0640 ||
      (r >= 0x08D3 && r <= 0x08FF) ||
      (r >= 0x200B && r <= 0x200F);

  /// Folded letter code, or 0 when the character does not count
  /// (same rules as _arNorm).
  static int _letter(int r) {
    if (r == 0x0621) return 0;
    final f = _arFold[r] ?? r;
    return (f >= 0x0621 && f <= 0x064A) ? f : 0;
  }

  static bool _hasAny(Set<int> a, Set<int> b) {
    for (final x in b) {
      if (a.contains(x)) return true;
    }
    return false;
  }

  // ---------- 1. analysis of a vowelled word ----------

  /// Analyses one vowelled token (as it is written in quran.json).
  static PhoneticWord analyze(String token) {
    final gl = <_Gl>[];
    for (final r in token.runes) {
      if (_isMark(r)) {
        if (gl.isNotEmpty) gl.last.marks.add(r);
      } else {
        gl.add(_Gl(r));
      }
    }
    final n = gl.length;

    // al- at the start (after at most two prefix letters). In the Uthmani
    // script its alef is always the alef of wasl.
    var ai = -1;
    for (var i = 0; i < n && i <= 2; i++) {
      if (gl[i].base == _waslaAlef) {
        if (i + 1 < n && gl[i + 1].base == _lam) ai = i;
        break;
      }
      if (!_prefixCodes.contains(gl[i].base)) break;
    }

    final ortho = StringBuffer();
    final sounded = StringBuffer();
    final spell = StringBuffer();
    final silent = <int>{};
    var assimilated = false;
    var oi = 0;
    for (var k = 0; k < n; k++) {
      final g = gl[k];
      final f = _letter(g.base);
      if (f == 0) continue;
      final c = String.fromCharCode(f);
      ortho.write(c);
      final idx = oi;
      oi++;
      // bare lam of al- followed by a letter with shadda: sun letter, the
      // lam is not pronounced
      if (ai >= 0 &&
          k == ai + 1 &&
          g.marks.isEmpty &&
          k + 1 < n &&
          gl[k + 1].marks.contains(_shadda) &&
          _letter(gl[k + 1].base) != 0) {
        silent.add(idx);
        assimilated = true;
        continue;
      }
      // alef of wasl right after a prefix letter (وَٱلشَّمْسِ): never sounded
      if (ai > 0 && k == ai) {
        silent.add(idx);
        continue;
      }
      final dbl = g.marks.contains(_shadda);
      // the letter that carries the doubling of an al- merge: the sun letter
      // after the silent lam, or the lam of ٱلَّذِي / ٱلَّيْلِ
      final merged = ai >= 0 &&
          dbl &&
          ((k == ai + 1 && f == _lam) || (k == ai + 2 && assimilated));
      if (!g.marks.contains(_silentMark)) sounded.write(dbl ? c + c : c);
      spell.write(dbl && merged ? c + c : c);
    }

    var madd = false;
    var last = -1;
    for (var k = n - 1; k >= 0; k--) {
      if (_letter(gl[k].base) != 0) {
        last = k;
        break;
      }
    }
    if (last > 0) {
      final lf = _letter(gl[last].base);
      final m = gl[last].marks;
      final pm = gl[last - 1].marks;
      if ((lf == 0x0627 || lf == 0x0648 || lf == 0x064A) &&
          !_hasAny(m, _vowelMarks)) {
        final need = lf == 0x0627 ? 0x064E : (lf == 0x0648 ? 0x064F : 0x0650);
        madd = pm.contains(need) || (lf == 0x0627 && !_hasAny(pm, _tanween));
      }
    }

    return PhoneticWord(
      surface: token,
      ortho: ortho.toString(),
      sounded: sounded.toString(),
      spell: spell.toString(),
      hasArticle: ai >= 0,
      assimilated: assimilated,
      waslStart: n > 0 && gl[0].base == _waslaAlef,
      endsWithMadd: madd,
      silent: silent,
    );
  }

  // ---------- 2. chains (wasl: no spaces between words) ----------

  /// The words written as one string without spaces. The alef of wasl is
  /// dropped for every word that is joined to the one before it; with
  /// [sounded] (full pronunciation) a long vowel in front of it is shortened
  /// as well. [startOfUtterance] false means the first word is also joined
  /// to something the reader said before.
  static String chain(
    List<PhoneticWord> ws, {
    bool sounded = true,
    bool startOfUtterance = true,
    bool elideMadd = true,
  }) {
    final parts = <String>[];
    for (var i = 0; i < ws.length; i++) {
      var t = sounded ? ws[i].sounded : ws[i].spell;
      final joined = i > 0 || !startOfUtterance;
      if (joined && ws[i].waslStart && t.startsWith(_alefS)) {
        t = t.substring(1);
        if (sounded &&
            elideMadd &&
            i > 0 &&
            parts.isNotEmpty &&
            ws[i - 1].endsWithMadd &&
            parts.last.isNotEmpty) {
          parts[parts.length - 1] =
              parts.last.substring(0, parts.last.length - 1);
        }
      }
      parts.add(t);
    }
    return parts.join();
  }

  // ---------- 3. recogniser text (no vowel marks) ----------

  static final Map<String, List<_Form>> _formsCache = <String, List<_Form>>{};

  /// Possible pronunciations of a plain skeleton: [0] is the skeleton itself,
  /// [1] (when it looks like al- + noun) has the lam merged into a sun letter.
  static List<_Form> _forms(String sk) {
    final hit = _formsCache[sk];
    if (hit != null) return hit;
    if (_formsCache.length > 30000) _formsCache.clear();
    final out = <_Form>[_Form(sk, false)];
    var at = -1;
    for (var p = 0; p <= 2 && p + 1 < sk.length; p++) {
      if (p > 0 && !_prefixChars.contains(sk[p - 1])) break;
      if (sk[p] == _alefS && sk[p + 1] == '\u0644') {
        at = p;
        break;
      }
    }
    if (at >= 0) {
      final base = sk.substring(at);
      if (base.length >= 4) {
        final head = sk.substring(0, at) + (at == 0 ? _alefS : '');
        String text;
        if (_relative.contains(base)) {
          text = head + '\u0644\u0644' + base.substring(2);
        } else if (_sun.contains(base[2])) {
          text = head + base[2] + base[2] + base.substring(3);
        } else {
          text = head + base.substring(1);
        }
        out.add(_Form(text, at == 0));
      }
    }
    _formsCache[sk] = out;
    return out;
  }

  /// Extra word test used next to _sameWord: [h] (heard) and [e] (expected)
  /// are plain skeletons; [alts] are the expected word's own pronunciations
  /// taken from its vowelled text. True when they agree once al- is merged
  /// into the sun letter. The plain-with-plain case is left to _sameWord.
  static bool sameSpelling(String h, String e, double thr,
      [Iterable<String>? alts]) {
    final fh = _forms(h);
    final ce = <String>[];
    for (final f in _forms(e)) {
      ce.add(f.text);
    }
    if (alts != null) {
      for (final a in alts) {
        ce.add(a);
        final fa = _forms(a);
        for (var i = 1; i < fa.length; i++) {
          ce.add(fa[i].text);
        }
      }
    }
    for (var i = 0; i < fh.length; i++) {
      for (var j = 0; j < ce.length; j++) {
        if (i == 0 && j == 0) continue;
        if (fh[i].text == ce[j] || _sameWord(fh[i].text, ce[j], thr)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Every way the heard words can be written as one space-free chain.
  static List<String> heardChains(List<String> tokens) {
    var combos = <String>[''];
    for (var j = 0; j < tokens.length; j++) {
      final fs = <String>[];
      for (final f in _forms(tokens[j])) {
        var t = f.text;
        if (j > 0 && f.article && t.startsWith(_alefS)) t = t.substring(1);
        if (!fs.contains(t)) fs.add(t);
        if (j > 0 && t.length > 1 && t.startsWith(_alefS)) {
          final d = t.substring(1);
          if (!fs.contains(d)) fs.add(d);
        }
      }
      final next = <String>[];
      for (final c in combos) {
        for (final t in fs) {
          next.add(c + t);
        }
      }
      combos = next;
    }
    return combos;
  }

  /// The heard words (plain skeletons) and the expected words give exactly the
  /// same chain, wherever the recogniser put its spaces. Exact on purpose: a
  /// wrong word inside a long chain must never be averaged away.
  static bool chainEquals(List<String> heard, List<PhoneticWord> expected) {
    var e = chain(expected, sounded: false);
    if (e.startsWith(_alefS)) e = e.substring(1);
    if (e.length < 4) return false;
    for (final h in heardChains(heard)) {
      final hh = h.startsWith(_alefS) ? h.substring(1) : h;
      if (hh == e) return true;
    }
    return false;
  }
}

class AlignEvent {
  final int g; // global word index of the mistake
  final bool skipped; // true: word(s) left out, false: wrong word
  final String heard;
  final String expected; // normalised expected word
  const AlignEvent(this.g, this.skipped, this.heard, [this.expected = '']);
}

/// Which letters of the expected word were read wrongly (letter-by-letter).
class LetterDiff {
  final Set<int> bad; // indexes into the normalised expected word
  final List<String> notes; // Kurdish explanation, one line per letter
  const LetterDiff(this.bad, this.notes);
}

bool _isMatres(String ch) => ch == 'ا' || ch == 'و' || ch == 'ي';

/// true = easy / balanced levels also correct a letter that was replaced by a
/// look-alike one (علیهم heard as عليكم). false = the old forgiving behaviour.
const bool kLetterMixGuard = true;

/// true = strict check on the CONNECTED letter chain of the transcript (no word
/// boundaries needed): a prefix letter read as another one (يعلمون <- تعلمون) or
/// one other consonant inside a word turns the word red, at every level. The
/// recogniser joins words and the old word-by-word text check then could not
/// tell which word it heard, so the engine's "ok" stood. false = old behaviour.
const bool kChainGuard = true;

/// The reader said ANOTHER REAL WORD of the Quran in place of a word (عظيم for أليم).
/// See [_foreignWord].
const bool kForeignWordGuard = true;

/// A general judge for ANY word: the pronounced text of the word and its two
/// neighbours is aligned letter by letter with what the recogniser wrote, and the
/// cost counts the consonants that differ (long-vowel letters cost very little).
/// A word is only called wrong when the cost is high AND the neighbours were heard
/// well, so the cut is reliable. Measured on real readings: 0 false calls in 86 right
/// words, and it catches whole-word replacements (عظيم for أليم) and a lost prefix and
/// ending (آمنوا for يؤمنون).
const bool kAlignJudge = true;
const double kAlignFlag = 2.5; // a word the engine accepted
const double kAlignRed = 2.0; // a word the engine already marked red
const double kAlignAnchor = 0.6; // neighbours must be heard at least this well
const double kAlignAnchorRed = 1.2;

/// one letter of the pronounced phrase
class _PL {
  final int c;
  final int w; // which word of the phrase
  final bool soft; // long-vowel letter / silent alef: cheap to miss
  final int alt; // a second letter that is also right (ة heard as ت)
  const _PL(this.c, this.w, this.soft, this.alt);
}

const Map<int, int> _pronFold = {
  0x0622: 0x0627, 0x0623: 0x0627, 0x0625: 0x0627, 0x0671: 0x0627, // آ أ إ ٱ
  0x0672: 0x0627, 0x0673: 0x0627,
  0x0649: 0x064A, 0x06CC: 0x064A, 0x0626: 0x064A, // ى ی ئ
  0x0624: 0x0648, // ؤ
  0x0629: 0x0647, 0x06D5: 0x0647, // ة ە
  0x06A9: 0x0643, // ک
  0x06E5: 0x0648, 0x06E6: 0x064A, // long waw / ya written as small signs
  0x06BA: 0x0646, 0x06FE: 0x0645, // ghunna: nun / meem through the nose
};

/// true = easy / balanced levels flag a word when the reader said a DIFFERENT
/// letter in it (not only look-alike pairs): the word counts exactly as heard.
const bool kAnyLetterGuard = true;

/// true = «ال» heard where the text has none, or missing where it has one, is a
/// wrong word (الشمس / شمس): it changes the meaning in the Quran.
/// Set false if the recogniser drops the lam of a sun letter on a right reading.
const bool kStrictAl = true;

/// true = under the status line the app shows what the engine heard and what
/// the word check compared (expected <= heard). Set false once everything works.
const bool kShowHeard = false;

/// true = the heard word must be written EXACTLY like the text, long-vowel
/// letters (ا و ي) included (يؤمنون / يمنون, قال / قل). Set false to forgive a
/// long-vowel letter the recogniser spells differently.
const bool kExactSpelling = true;

/// true = a wrong word must be said right before the app goes on. A pause is
/// not a correction (no silent skipping), the teacher drills the single word
/// after the normal attempts, and the word only passes after [kHardCapFails]
/// failed attempts (a dead-end guard for a faulty engine / microphone).
/// Set kHardCapFails very high to never let a wrong word pass.
const bool kMustCorrect = true;
const int kHardCapFails = 3;

/// Levels 1-2: how many times the teacher corrects a word before it is passed.
const int kEasyCorrections = 2;

/// AYAH LOCK. The expected words and letters of the ayah are the only truth: a
/// word turns green and the position moves on ONLY when what the recogniser
/// really heard for that word is the same word, letter for letter (spelling
/// forms of the same sound count: al- merged into a sun letter, wasl, idgham).
/// Anything else (another letter, a near word, a missing or an extra letter, a
/// word not heard) stops the reader at once: red, the teacher says the word,
/// the reader says it again. Nothing is accepted "because the engine said so"
/// and no timer lets a word pass. Applies to every level.
/// If the engine gives NO transcript at all in a session the lock cannot judge
/// and the engine decides alone. [kLockWaitMs] = how long a confirmed word may
/// wait for its text before the reader is asked to say it again.
const bool kAyahLock = true;
const int kLockWaitMs = 2500;

/// true = a heard word that differs from the expected one by one or two
/// consonants (a near word: any other letter, a dropped or an added letter)
/// is a wrong word, not only a look-alike pair. Set false to go back to the
/// older, more forgiving behaviour.
const bool kNearWordGuard = true;

/// Tajweed judging (madd length, ghunna, ikhfa / idgham / iqlab / izhar, qalqala,
/// shadda, tanween, articulation point, lesson card ...) is ON ONLY for level 3
/// (قورس و ورد, for readers who know the Quran). Levels 1-2 never see it: there a
/// word counts when it is SAID right, letter for letter, exactly as before, and is
/// not held back for how long it is stretched.
/// Set [kTajweedLevel3] to false to switch tajweed off for every level again.
const bool kTajweedLevel3 = true;

/// true only while the strict level 3 is the chosen level (and the switch is on).
bool get _tajweedOn => kTajweedLevel3 && settings.coachLevel >= 3;

/// true = at levels 1-2 a two-letter word (إن ما لا من في ...) is not judged by
/// the transcript text (it is too short and often garbled): the engine decides.
/// Set false to judge them like every other word.
const bool kShortWordsFree = true;

/// The word without its «ال» (also after one prefix letter: وال فال بال كال لال).
String _dropAl(String x) {
  if (x.length > 3 && x.startsWith('ال')) return x.substring(2);
  if (x.length > 4 && 'وفبكل'.contains(x[0]) && x.startsWith('ال', 1)) {
    return x[0] + x.substring(3);
  }
  return x;
}

/// true = easy / balanced levels also correct a changed vowel (kasra heard as
/// damma: رَبِّهِمْ read as رَبِّهُمْ). The word turns red and only the wrong
/// harakah is marked.
const bool kVowelMixGuard = true;

const Map<int, String> _vowelNameKu = <int, String>{
  0x064E: 'فەتحە (ـَ)',
  0x064F: 'زەمە (ـُ)',
  0x0650: 'کەسرە (ـِ)',
};

/// Letters a reader really mixes up (not only the recogniser's spelling).
const List<String> _kMixGroups = [
  'هحخ', 'هك', 'سصث', 'تط', 'دض', 'ذزظ', 'ضظ', 'قك', 'عغ',
  'خغ', 'ثت', 'زس', 'ذد', 'صض', 'طد', 'قغ', 'زص', 'ثف',
];

bool _mixable(String a, String b) {
  if (a == b) return false;
  for (final g in _kMixGroups) {
    if (g.contains(a) && g.contains(b)) return true;
  }
  return false;
}

/// [heard] and [expected] are normalised words. When, ignoring ا و ي, they are
/// the same except for ONE letter replaced by a look-alike one, returns
/// [expected letter, heard letter]; otherwise null.
List<String>? _mixSlip(String heard, String expected, {bool any = false}) {
  if (!kLetterMixGuard) return null;
  final h = heard.replaceAll(_arMatres, '');
  final e = expected.replaceAll(_arMatres, '');
  if (e.length < 3 || h.length != e.length) return null;
  List<String>? hit;
  for (var i = 0; i < e.length; i++) {
    if (h[i] == e[i]) continue;
    if (hit != null) return null;
    // any = easy / balanced: ANY other consonant counts as a misread word
    // (idgham / iqlab on the last letter are left out by the caller)
    if (!_mixable(e[i], h[i]) && !any) return null;
    hit = [e[i], h[i]];
  }
  return hit;
}

/// Compares the heard word with the expected one letter by letter.
/// Long-vowel letters (ا و ي) are ignored because recognisers spell them
/// inconsistently.
LetterDiff _letterDiff(String heard, String expected, [Set<int>? silent]) {
  final n = expected.length;
  final m = heard.length;
  final d = List<List<int>>.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = 0; i <= n; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= m; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final c = expected[i - 1] == heard[j - 1] ? 0 : 1;
      var v = d[i - 1][j - 1] + c;
      if (d[i - 1][j] + 1 < v) v = d[i - 1][j] + 1;
      if (d[i][j - 1] + 1 < v) v = d[i][j - 1] + 1;
      d[i][j] = v;
    }
  }
  final bad = <int>{};
  final notes = <String>[];
  var i = n;
  var j = m;
  while (i > 0 || j > 0) {
    if (i > 0 &&
        j > 0 &&
        d[i][j] == d[i - 1][j - 1] + (expected[i - 1] == heard[j - 1] ? 0 : 1)) {
      if (expected[i - 1] != heard[j - 1] &&
          !_isMatres(expected[i - 1]) &&
          !_isMatres(heard[j - 1]) &&
          !(silent != null && silent.contains(i - 1))) {
        bad.add(i - 1);
        notes.add('پیتی «${expected[i - 1]}» وەک «${heard[j - 1]}» بیستراوە');
      }
      i--;
      j--;
    } else if (i > 0 && d[i][j] == d[i - 1][j] + 1) {
      if (!_isMatres(expected[i - 1]) &&
          !(silent != null && silent.contains(i - 1))) {
        bad.add(i - 1);
        notes.add('پیتی «${expected[i - 1]}» نەبیستراوە');
      }
      i--;
    } else {
      if (j > 0 && !_isMatres(heard[j - 1])) {
        notes.add('پیتی زیادەی «${heard[j - 1]}»');
      }
      j--;
    }
  }
  return LetterDiff(bad, notes.reversed.toList());
}

class _Cluster {
  String text;
  final int idx; // index into the normalised word, -1 = no letter
  _Cluster(this.text, this.idx);
}

/// Splits a vowelled Arabic word into letter + its marks, with the index the
/// letter has in _arNorm(word).
List<_Cluster> _clusters(String token) {
  final out = <_Cluster>[];
  var idx = 0;
  for (final r in token.runes) {
    final ch = String.fromCharCode(r);
    var contributes = false;
    if (!_arStrip.hasMatch(ch) && r != 0x0621) {
      final f = _arFold[r] ?? r;
      contributes = f >= 0x0621 && f <= 0x064A;
    }
    if (contributes || out.isEmpty) {
      out.add(_Cluster(ch, contributes ? idx : -1));
      if (contributes) idx++;
    } else {
      out.last.text += ch;
    }
  }
  return out;
}

// ---------- granular error marks: the exact letter / sign inside a word ----------
const int _kShadda = 0x0651;
bool _isSignRune(int r) => (r >= 0x064B && r <= 0x0653) || r == 0x0670;
bool _isVowelRune(int r) => r == 0x064E || r == 0x064F || r == 0x0650;
bool _isTanweenRune(int r) => r >= 0x064B && r <= 0x064D;
int _foldRune(int r) => _arFold[r] ?? r;

/// Key of one faulty glyph inside a word: position of its letter cluster and
/// the sign (a harakah, shaddah, tanween, madd sign), or 0 = the letter itself.
int _faultKey(int pos, int code) => pos * 0x10000 + code;

/// The signs (harakat, shaddah, tanween, madd signs) written on one cluster.
List<int> _signsOf(_Cluster c) {
  final out = <int>[];
  var first = true;
  for (final r in c.text.runes) {
    if (first) {
      first = false;
      continue;
    }
    if (_isSignRune(r)) out.add(r);
  }
  return out;
}

/// What kind of sign the engine's tajweed error is about (best effort: the
/// error maps are searched for the rule's name, Arabic or English).
Set<String> _faultKinds(List<dynamic>? errs) {
  final out = <String>{};
  if (errs == null) return out;
  final madd = RegExp(r'madd|(?<![\u0621-\u064A])ال?مد(?![\u0621-\u064A])');
  for (final e in errs) {
    final t = '$e'.toLowerCase();
    if (madd.hasMatch(t)) out.add('madd');
    if (t.contains('shadd') ||
        t.contains('tashdid') ||
        t.contains('ghunna') ||
        t.contains('idgham') ||
        t.contains('شدة') ||
        t.contains('تشديد') ||
        t.contains('غنة') ||
        t.contains('إدغام') ||
        t.contains('ادغام')) {
      out.add('shadda');
    }
    if (t.contains('tanw') || t.contains('تنوين') || t.contains('تنوین')) {
      out.add('tanween');
    }
  }
  return out;
}

/// Faulty glyphs of the expected word for the given kinds of error.
Set<int> _kindFaults(List<_Cluster> cl, Set<String> kinds) {
  final out = <int>{};
  if (kinds.isEmpty) return out;
  for (var p = 0; p < cl.length; p++) {
    final sg = _signsOf(cl[p]);
    if (kinds.contains('shadda') && sg.contains(_kShadda)) {
      out.add(_faultKey(p, _kShadda));
    }
    if (kinds.contains('tanween')) {
      for (final r in sg) {
        if (_isTanweenRune(r)) out.add(_faultKey(p, r));
      }
    }
    if (kinds.contains('madd')) {
      for (final r in sg) {
        if (r == 0x0653 || r == 0x0670) out.add(_faultKey(p, r));
      }
      // the long-vowel letter that carries the madd: ا after fatha,
      // و after damma, ي after kasra
      if (p > 0) {
        final base = _foldRune(cl[p].text.runes.first);
        final prev = _signsOf(cl[p - 1]);
        final carries = (base == 0x0627 && prev.contains(0x064E)) ||
            (base == 0x0648 && prev.contains(0x064F)) ||
            (base == 0x064A && prev.contains(0x0650));
        final plainLetter = !sg.any((r) => _isVowelRune(r) || r == _kShadda);
        if (carries && plainLetter) out.add(_faultKey(p, 0));
      }
    }
  }
  return out;
}

/// Where in [text] the pattern [pat] fits best (fewest edits): [start, end
/// (exclusive), edits]. Among equal fits the latest one wins: the word was
/// said just now.
List<int> _approxLocate(String text, String pat) {
  final n = pat.length;
  final m = text.length;
  if (n == 0 || m == 0) return [0, 0, n];
  var prev = List<int>.generate(n + 1, (i) => i);
  var cur = List<int>.filled(n + 1, 0); // cur[0] stays 0: free start
  var bestCost = prev[n];
  var bestEnd = 0;
  for (var j = 1; j <= m; j++) {
    final tj = text.codeUnitAt(j - 1);
    for (var i = 1; i <= n; i++) {
      final c = pat.codeUnitAt(i - 1) == tj ? 0 : 1;
      var v = prev[i - 1] + c;
      if (prev[i] + 1 < v) v = prev[i] + 1;
      if (cur[i - 1] + 1 < v) v = cur[i - 1] + 1;
      cur[i] = v;
    }
    if (cur[n] <= bestCost) {
      bestCost = cur[n];
      bestEnd = j;
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  if (bestEnd == 0) return [0, 0, n];
  // the start: run the same search backwards from the end
  final rp = String.fromCharCodes(pat.codeUnits.reversed);
  final rt = String.fromCharCodes(text.substring(0, bestEnd).codeUnits.reversed);
  for (var i = 0; i <= n; i++) {
    prev[i] = i;
    cur[i] = 0;
  }
  var len = bestEnd;
  for (var j = 1; j <= rt.length; j++) {
    final tj = rt.codeUnitAt(j - 1);
    for (var i = 1; i <= n; i++) {
      final c = rp.codeUnitAt(i - 1) == tj ? 0 : 1;
      var v = prev[i - 1] + c;
      if (prev[i] + 1 < v) v = prev[i] + 1;
      if (cur[i - 1] + 1 < v) v = cur[i - 1] + 1;
      cur[i] = v;
    }
    if (cur[n] == bestCost) {
      len = j;
      break;
    }
    final t = prev;
    prev = cur;
    cur = t;
  }
  return [bestEnd - len, bestEnd, bestCost];
}

/// Pairs (expected cluster, heard cluster) that carry the same letter.
List<List<int>> _alignClusters(List<_Cluster> e, List<_Cluster> h) {
  int base(_Cluster c) => _foldRune(c.text.runes.first);
  final n = e.length;
  final m = h.length;
  final d = List<List<int>>.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = 0; i <= n; i++) {
    d[i][0] = i;
  }
  for (var j = 0; j <= m; j++) {
    d[0][j] = j;
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final c = base(e[i - 1]) == base(h[j - 1]) ? 0 : 1;
      var v = d[i - 1][j - 1] + c;
      if (d[i - 1][j] + 1 < v) v = d[i - 1][j] + 1;
      if (d[i][j - 1] + 1 < v) v = d[i][j - 1] + 1;
      d[i][j] = v;
    }
  }
  final out = <List<int>>[];
  var i = n;
  var j = m;
  while (i > 0 && j > 0) {
    final same = base(e[i - 1]) == base(h[j - 1]);
    if (d[i][j] == d[i - 1][j - 1] + (same ? 0 : 1)) {
      if (same) out.add([i - 1, j - 1]);
      i--;
      j--;
    } else if (d[i][j] == d[i - 1][j] + 1) {
      i--;
    } else {
      j--;
    }
  }
  return out.reversed.toList();
}

/// The pieces of one letter cluster: the letter and each of its signs, with
/// only the faulty ones in red; the rest of the word keeps its normal colour.
List<TextSpan> _signSpans(_Cluster c, int p, Set<int> faults, TextStyle plain,
    TextStyle hot, Color host) {
  final runes = c.text.runes.toList();
  var markFault = false;
  for (var k = 1; k < runes.length; k++) {
    if (faults.contains(_faultKey(p, runes[k]))) markFault = true;
  }
  final letterFault = faults.contains(_faultKey(p, 0));
  final out = <TextSpan>[
    TextSpan(
      text: String.fromCharCode(runes[0]),
      style: letterFault
          ? hot.copyWith(backgroundColor: const Color(0x66E53935))
          // a tiny sign is hard to see: its letter gets a faint pointer
          : (markFault ? plain.copyWith(backgroundColor: host) : plain),
    ),
  ];
  for (var k = 1; k < runes.length; k++) {
    out.add(TextSpan(
      text: String.fromCharCode(runes[k]),
      style: faults.contains(_faultKey(p, runes[k]))
          ? hot.copyWith(fontWeight: FontWeight.normal)
          : plain,
    ));
  }
  return out;
}

/// Follows the reader through the flat list of expected words.
/// st[i]: 0 not read yet, 1 read correctly, 2 mistake.
class RecitationAligner {
  final List<String> words;
  final List<int> st;
  int cursor;
  bool locked = false;
  int level = 1; // 0 lenient, 1 normal, 2 strict
  int rev = 0; // bumps on every visible change
  int _hint;
  int _miss = 0;
  final List<String> _pending = [];
  final List<String> _recent = [];
  final List<String> _dropped = [];

  /// Pronunciation of [words] taken from the vowelled text (null: layer off).
  final List<PhoneticWord>? phon;
  final Map<String, List<String>> _alt;

  RecitationAligner(this.words, {int hint = 0, this.phon})
      : st = List<int>.filled(words.length, 0),
        cursor = hint,
        _hint = hint,
        _alt = _altMap(words, phon);

  /// skeleton -> pronunciations that differ from it (الليل for اليل)
  static Map<String, List<String>> _altMap(
      List<String> words, List<PhoneticWord>? ph) {
    final m = <String, List<String>>{};
    if (ph == null || ph.length != words.length) return m;
    for (var i = 0; i < words.length; i++) {
      final s = ph[i].spell;
      if (ph[i].ortho != words[i] || s == words[i]) continue;
      final l = m.putIfAbsent(words[i], () => <String>[]);
      if (!l.contains(s)) l.add(s);
    }
    return m;
  }

  bool get finished => cursor >= words.length;
  double get _thr =>
      level == 0 ? 0.6 : (level <= 2 ? 0.8 : 0.88);
  bool get _instant => level >= 3; // flag a wrong word without waiting
  bool _same(String h, String e) {
    if (_sameWord(h, e, _thr)) return true;
    if (!kPhoneticLayer) return false;
    return QuranPhonetics.sameSpelling(h, e, _thr, _alt[e]);
  }

  /// Easy / balanced forgive spelling noise, but not a letter replaced by a
  /// look-alike one (علیهم -> علیکم). Strict (3) is exact already.
  bool _sameStrict(String h, String e, [String nx = '']) {
    if (!_same(h, e)) return false;
    if (level >= 3 || h == e) return true;
    final alts = _alt[e];
    if (alts != null && alts.contains(h)) return true;
    if (_mixSlip(h, e) != null) return false;
    return !_nearConsonantSlip(h, e, nx);
  }

  /// [h] is only a NEAR word of [e]: one or two consonants are other letters,
  /// or dropped / added, although the recogniser's text is close enough for
  /// [_same]. Spelling noise (long vowels, al- merged into a sun letter, wasl)
  /// and a last letter changed by the next word (idgham / iqlab) are not slips.
  bool _nearConsonantSlip(String h, String e, String nx) {
    if (!kNearWordGuard) return false;
    final sh = h.replaceAll(_arMatres, '');
    final se = e.replaceAll(_arMatres, '');
    if (se.length < 3 || sh == se) return false;
    if (kPhoneticLayer &&
        QuranPhonetics.sameSpelling(h, e, 2.0, _alt[e])) {
      return false; // exactly the same sound, only written another way
    }
    if (nx.isNotEmpty &&
        'برلمنوي'.contains(nx[0]) &&
        sh.length == se.length &&
        sh.substring(0, sh.length - 1) == se.substring(0, se.length - 1)) {
      return false;
    }
    return _lev(sh, se) <= 2;
  }

  /// [heard words used, expected words covered] when the next heard words,
  /// read as one space-free chain, equal the next expected words.
  List<int>? _chainMatch() {
    final ph = phon;
    if (ph == null || ph.length != words.length) return null;
    for (var tot = 3; tot <= 6; tot++) {
      for (var k = 1; k <= 3; k++) {
        final m = tot - k;
        if (m < 1 || m > 3) continue;
        if (k > _pending.length || cursor + m > words.length) continue;
        if (QuranPhonetics.chainEquals(
            _pending.sublist(0, k), ph.sublist(cursor, cursor + m))) {
          return <int>[k, m];
        }
      }
    }
    return null;
  }

  /// Feed newly stable (already normalised) words. Returns the first mistake.
  AlignEvent? feed(List<String> heard, {required bool isFinal}) {
    _pending.addAll(heard);
    for (var guard = 0; guard < 8; guard++) {
      if (!locked) _locate();
      if (!locked) return null;
      final ev = _process(isFinal);
      if (ev != null) return ev;
      if (locked) return null;
    }
    return null;
  }

  /// Correct word heard in a still-changing partial result: accept at once.
  bool acceptTentative(String h) {
    if (!locked || _pending.isNotEmpty || cursor >= words.length) return false;
    if (!_sameStrict(h, words[cursor],
        cursor + 1 < words.length ? words[cursor + 1] : '')) {
      return false;
    }
    _ok(cursor);
    cursor++;
    rev++;
    _miss = 0;
    return true;
  }

  /// After a correction: user repeats the ayah [start, end).
  void rewindTo(int start, int end) {
    for (var k = start; k < end && k < st.length; k++) {
      if (st[k] != 2) st[k] = 0;
    }
    cursor = start;
    locked = true;
    _pending.clear();
    _recent.clear();
    _dropped.clear();
    _miss = 0;
    rev++;
  }

  void _ok(int i) {
    if (i >= 0 && i < st.length && st[i] != 1) {
      st[i] = 1;
      rev++;
    }
  }

  // --- find where in the surah the reader is (3 consecutive words) ---
  void _locate() {
    while (_pending.isNotEmpty && !locked) {
      _recent.add(_pending.removeAt(0));
      if (_recent.length > 3) _recent.removeAt(0);
      if (_recent.length < 3) continue;
      var best = -1;
      var bestScore = 1 << 30;
      for (var p = 0; p + 2 < words.length; p++) {
        if (_same(_recent[0], words[p]) &&
            _same(_recent[1], words[p + 1]) &&
            _same(_recent[2], words[p + 2])) {
          final score = p >= _hint ? p - _hint : (_hint - p) * 3;
          if (score < bestScore) {
            bestScore = score;
            best = p;
          }
        }
      }
      if (best >= 0) {
        _ok(best);
        _ok(best + 1);
        _ok(best + 2);
        cursor = best + 3;
        locked = true;
        _miss = 0;
        _recent.clear();
        _dropped.clear();
        rev++;
      }
    }
  }

  AlignEvent? _process(bool isFinal) {
    while (_pending.isNotEmpty && cursor < words.length) {
      final h = _pending[0];
      final e = words[cursor];
      final n = words.length;

      // 1. correct word
      if (_sameStrict(h, e, cursor + 1 < n ? words[cursor + 1] : '')) {
        _ok(cursor);
        cursor++;
        rev++;
        _pending.removeAt(0);
        _miss = 0;
        continue;
      }
      // 2. recogniser split one word in two (يا + أيها)
      if (_pending.length > 1 && _same(h + _pending[1], e)) {
        _ok(cursor);
        cursor++;
        rev++;
        _pending.removeRange(0, 2);
        _miss = 0;
        continue;
      }
      // 3. recogniser glued two words together
      if (cursor + 1 < n && _same(h, e + words[cursor + 1])) {
        _ok(cursor);
        _ok(cursor + 1);
        cursor += 2;
        rev++;
        _pending.removeAt(0);
        _miss = 0;
        continue;
      }

      // 3b. phonetic chain: the heard words and the expected words as one
      // space-free string (wasl alef dropped, al- merged into a sun letter)
      if (kPhoneticLayer && phon != null) {
        final c = _chainMatch();
        if (c != null) {
          for (var k = 0; k < c[1]; k++) {
            _ok(cursor + k);
          }
          cursor += c[1];
          rev++;
          _pending.removeRange(0, c[0]);
          _miss = 0;
          continue;
        }
      }

      // Need one more heard word to tell the cases below apart.
      if (_pending.length < 2 && !isFinal && !_instant) break;
      final next = _pending.length > 1 ? _pending[1] : null;
      // instant mode: h may only be the first half of a split word - wait
      if (_instant &&
          !isFinal &&
          next == null &&
          h.length >= 2 &&
          e.length > h.length &&
          (e.startsWith(h) || e.endsWith(h))) {
        break;
      }

      // 4. words skipped: h matches an expected word 1..3 ahead (+ confirmed)
      var skip = 0;
      for (var j = 1; j <= 3 && cursor + j < n; j++) {
        if (!_same(h, words[cursor + j])) continue;
        final confirmed = next == null ||
            cursor + j + 1 >= n ||
            _same(next, words[cursor + j + 1]);
        if (confirmed) {
          skip = j;
          break;
        }
      }
      if (skip > 0) {
        final flag = level == 1 || level == 2;
        final at = cursor;
        for (var k = 0; k < skip; k++) {
          st[at + k] = flag ? 2 : 1;
        }
        _ok(at + skip);
        cursor = at + skip + 1;
        rev++;
        _pending.removeAt(0);
        _miss = 0;
        if (flag) return AlignEvent(at, true, '', words[at]);
        continue;
      }

      // 5. wrong word: the next heard word is the expected word after it
      if (next != null && cursor + 1 < n && _same(next, words[cursor + 1])) {
        final at = cursor;
        st[at] = 2;
        cursor++;
        rev++;
        _pending.removeAt(0);
        _miss = 0;
        return AlignEvent(at, false, h, words[at]);
      }
      // 5b. last word of an utterance, clearly a mispronunciation of e
      if (next == null &&
          (isFinal || _instant) &&
          level >= 1 &&
          _sim(h, e) >= 0.4) {
        final at = cursor;
        st[at] = 2;
        cursor++;
        rev++;
        _pending.removeAt(0);
        _miss = 0;
        return AlignEvent(at, false, h, words[at]);
      }

      // 6. noise, or the reader jumped somewhere else
      _dropped.add(_pending.removeAt(0));
      if (_dropped.length > 3) _dropped.removeAt(0);
      if (++_miss >= 4) {
        locked = false;
        _hint = cursor;
        _recent
          ..clear()
          ..addAll(_dropped);
        _dropped.clear();
        _miss = 0;
        rev++;
        return null;
      }
    }
    return null;
  }
}

// ============================================================
//  Recitation coach (2/2) - microphone, correction audio, state
//  Listens while the toggle is ON, compares what you recite with the
//  ayah text, and plays the correct ayah (Alafasy) when you make a mistake.
// ============================================================
const String kCoachReciter = 'Alafasy_128kbps'; // مشاری العفاسی
// The three tiers (index 0 = level 1). All of them keep the same teacher:
// error detection, red word, 3-word window and the teacher's audio. They only
// differ in how strict the phonetic matching is.
const List<String> kCoachLevels = [
  'مامناوەند (پێشنیارکراو)',
  'قورس و ورد',
];
const List<String> kCoachLevelHints = [
  'هەموو وشە و پیتەکانی ئایەت لەگەڵ دەقی نووسراوی قورئان بەراورد دەکات. وشەی هەڵە، پیتی گۆڕاو، زیاد یان کەم، و حەرەکەی گۆڕاو دەگیرێن. تەجوید، ماوەی مەد، غوننە و قەڵقەلە ناپشکنرێن (ئەمانە تەنها لە ئاستی قورس و ورد دەپشکنرێن).',
  'بۆ ئەوانەی شارەزای قورئانن: هەموو شتەکانی ئاستی مامناوەند + توندترین بەراوردی وشە و پیت و حەرەکە، وە هەموو یاساکانی تەجوید دەپشکنرێن: ماوەی مەدەکان (طبیعی، متصل، منفصل، لازم، بدل، عارض، لین)، غوننە، ئیدغام، ئیخفا، ئیقلاب، ئیزهار، قەڵقەلە، شەدە و تەنوین. بۆ هەر هەڵەیەک وانەی تایبەتی خۆی نیشان دەدرێت.',
];

final GlobalKey<ScaffoldMessengerState> appMessenger =
    GlobalKey<ScaffoldMessengerState>();

/// A recited word further than this many words from the one the app expects
/// means the reader jumped to another place of the surah (free-flow).
const int kJumpWords = 12;

/// The microphone switches itself off when the engine processed no speech
/// for this long (saves battery and the engine's CPU).
const Duration kMicIdleTimeout = Duration(seconds: 60);

/// LIVE LAYER: a word the engine has just heard is shown at once in a light
/// blue ("heard now") while the ayah lock still checks it; the gold "next
/// word" marker moves on with the voice. It is only a picture: the verdict
/// (solid green / red + teacher) is still given by the lock, exactly as
/// before. A heard-now word disappears after this many ms without news.
const int kLiveHoldMs = 3000;

// ============================================================
//  Performance monitor: latency + frame metrics for the live coach.
//  Hot path = fixed ring buffers and one Stopwatch (no allocation per sample).
//  Show it on the phone: long-press the microphone dot in the coach panel.
// ============================================================
/// Nominal length of one audio processing cycle (one microphone chunk), ms.
const int kAudioCycleMs = 480;

/// false = no timing at all.
/// The coach finds the reader's place in the WHOLE Quran (surah + ayah), not
/// only inside the open surah. Set to false to go back to the old behaviour.
const bool kGlobalFinder = true;
const bool kPerfMonitor = true;

/// true = a full report goes to the log (logcat) every 15 s while coaching.
const bool kPerfLog = false;

class _PerfMetric {
  _PerfMetric(this.budgetUs);

  /// A sample above this counts as "over" (0 = no budget).
  final int budgetUs;
  final Int32List _ring = Int32List(64);
  final Int32List _scratch = Int32List(64);
  int _next = 0;
  int count = 0;
  int over = 0;
  int maxUs = 0;
  int sumUs = 0;

  void add(int us) {
    if (us < 0) us = 0;
    if (us > 0x7fffffff) us = 0x7fffffff;
    _ring[_next] = us;
    _next = (_next + 1) & 63;
    count++;
    sumUs += us;
    if (us > maxUs) maxUs = us;
    if (budgetUs > 0 && us > budgetUs) over++;
  }

  int get avgUs => count == 0 ? 0 : sumUs ~/ count;

  /// 95th percentile of the last 64 samples.
  int get p95Us {
    final n = count < 64 ? count : 64;
    if (n == 0) return 0;
    for (var i = 0; i < 64; i++) {
      _scratch[i] = i < n ? _ring[i] : 0x7fffffff;
    }
    _scratch.sort();
    return _scratch[((n - 1) * 95) ~/ 100];
  }

  void reset() {
    _next = 0;
    count = 0;
    over = 0;
    maxUs = 0;
    sumUs = 0;
  }
}

class PerfMonitor {
  PerfMonitor._();

  final Stopwatch _clock = Stopwatch()..start();

  /// Monotonic microseconds (no DateTime allocation).
  int now() => _clock.elapsedMicroseconds;

  // ---- the 480 ms audio cycle ----
  /// Time between two microphone chunks (late = more than 1.5 cycles).
  final _PerfMetric chunkGap = _PerfMetric(kAudioCycleMs * 1500);

  /// Time the UI isolate spends inside feedAudioChunk (> 8 ms steals a frame).
  final _PerfMetric feed = _PerfMetric(8000);

  /// The whole microphone callback of one chunk.
  final _PerfMetric cycle = _PerfMetric(8000);

  /// Time from the last fed chunk to a word event from the engine.
  final _PerfMetric lag = _PerfMetric(kAudioCycleMs * 1000);

  // ---- app side ----
  /// The app's handling of one word event (colouring, phonetic check ...).
  final _PerfMetric wordEv = _PerfMetric(8000);

  // ---- dynamic ayah re-anchoring across the surah ----
  /// A whole free-flow search + jump (only runs that really searched).
  final _PerfMetric reanchor = _PerfMetric(8000);

  /// Only the surah-wide letter search.
  final _PerfMetric locate = _PerfMetric(4000);

  /// Putting the engine back on a word (resetBuffer + setTargetSurah + jump).
  final _PerfMetric resync = _PerfMetric(8000);

  /// Listening started -> first position found.
  final _PerfMetric firstAnchor = _PerfMetric(0);

  // ---- UI ----
  /// Building the coloured text of one ayah.
  final _PerfMetric marksBuild = _PerfMetric(4000);
  final _PerfMetric frameBuild = _PerfMetric(16000);
  final _PerfMetric frameRaster = _PerfMetric(16000);

  late final List<_PerfMetric> _all = [
    chunkGap, feed, cycle, lag, wordEv, reanchor, locate, resync,
    firstAnchor, marksBuild, frameBuild, frameRaster,
  ];

  int chunks = 0;
  int fed = 0;
  int frames = 0;
  int slowFrames = 0; // frame took more than 16.7 ms
  int frozenFrames = 0; // frame took more than 700 ms
  int reanchorJumps = 0; // free-flow search moved the reader
  int engineAnchors = 0; // the engine's own re-anchor moved the reader
  int uiRebuilt = 0; // ayah texts rebuilt
  int uiSkipped = 0; // ayah texts left alone (nothing changed in them)
  int skelLen = 0; // letters of the surah the search runs over

  int _lastChunkUs = -1;
  int _lastFedUs = -1;
  int _listenUs = -1;
  int _lastHudUs = 0;
  int _lastLogUs = 0;
  bool hudOn = false;
  bool _framesOn = false;
  final ValueNotifier<String> hud = ValueNotifier<String>('');
  late final void Function(List<ui.FrameTiming>) _framesCb = _onFrames;

  void reset() {
    for (final m in _all) {
      m.reset();
    }
    chunks = 0;
    fed = 0;
    frames = 0;
    slowFrames = 0;
    frozenFrames = 0;
    reanchorJumps = 0;
    engineAnchors = 0;
    uiRebuilt = 0;
    uiSkipped = 0;
    _lastChunkUs = -1;
    _lastFedUs = -1;
    _listenUs = -1;
    _lastHudUs = now();
    _lastLogUs = _lastHudUs;
  }

  /// A coaching session starts.
  void start() {
    if (!kPerfMonitor) return;
    reset();
    if (!_framesOn) {
      WidgetsBinding.instance.addTimingsCallback(_framesCb);
      _framesOn = true;
    }
  }

  /// A coaching session ends.
  void stop() {
    if (!kPerfMonitor) return;
    if (_framesOn) {
      WidgetsBinding.instance.removeTimingsCallback(_framesCb);
      _framesOn = false;
    }
    if (kPerfLog && chunks > 0) debugPrint(report());
    hud.value = '';
  }

  void toggleHud() {
    hudOn = !hudOn;
    hud.value = hudOn ? summary() : '';
  }

  void markListening() => _listenUs = now();

  void resetChunkClock() {
    _lastChunkUs = -1;
    _lastFedUs = -1;
  }

  /// A microphone chunk arrived at [t].
  void noteChunk(int t) {
    if (!kPerfMonitor) return;
    chunks++;
    final last = _lastChunkUs;
    _lastChunkUs = t;
    if (last >= 0) {
      final gap = t - last;
      if (gap < 5000000) chunkGap.add(gap); // longer = mic was restarted
    }
    if (t - _lastHudUs >= 1000000) {
      _lastHudUs = t;
      if (hudOn) hud.value = summary();
    }
    if (kPerfLog && t - _lastLogUs >= 15000000) {
      _lastLogUs = t;
      debugPrint(report());
    }
  }

  /// The chunk that arrived at [t0] was fed to the engine between [t1] and [t2].
  void noteFed(int t0, int t1, int t2) {
    if (!kPerfMonitor) return;
    fed++;
    feed.add(t2 - t1);
    cycle.add(t2 - t0);
    _lastFedUs = t2;
  }

  void noteWordEvent(int t) {
    if (!kPerfMonitor) return;
    final f = _lastFedUs;
    if (f >= 0 && t - f < 5000000) lag.add(t - f);
  }

  void noteAnchor({required bool first, required bool byEngine, required bool moved}) {
    if (!kPerfMonitor) return;
    if (first && _listenUs >= 0) {
      firstAnchor.add(now() - _listenUs);
      _listenUs = -1;
    }
    if (byEngine && moved) engineAnchors++;
  }

  void _onFrames(List<ui.FrameTiming> timings) {
    for (final ft in timings) {
      frames++;
      frameBuild.add(ft.buildDuration.inMicroseconds);
      frameRaster.add(ft.rasterDuration.inMicroseconds);
      final total = ft.totalSpan.inMicroseconds;
      if (total > 16700) slowFrames++;
      if (total > 700000) frozenFrames++;
    }
  }

  static String _f1(int us) => (us / 1000).toStringAsFixed(1);
  static String _f0(int us) => (us / 1000).round().toString();

  /// Four short lines for the phone screen (shown by a long-press on the mic).
  String summary() {
    return 'cycle ${_f0(chunkGap.avgUs)}/${_f0(chunkGap.p95Us)}ms late ${chunkGap.over} n$chunks\n'
        'feed ${_f1(feed.avgUs)}/${_f1(feed.p95Us)}/${_f1(feed.maxUs)}ms >8:${feed.over} lag ${_f0(lag.avgUs)}ms\n'
        'word ${_f1(wordEv.avgUs)}/${_f1(wordEv.maxUs)} anch ${_f1(reanchor.maxUs)}($reanchorJumps/${reanchor.count}) loc ${_f1(locate.p95Us)}\n'
        'ui $uiRebuilt/${uiRebuilt + uiSkipped} mk ${_f1(marksBuild.p95Us)} jank $slowFrames/$frames b${_f1(frameBuild.p95Us)} r${_f1(frameRaster.p95Us)}';
  }

  /// Full report (avg / p95 / max in ms) for the log.
  String report() {
    final sb = StringBuffer(
        '[perf] cycle=${kAudioCycleMs}ms surah=$skelLen letters chunks=$chunks fed=$fed\n');
    void row(String name, _PerfMetric m) {
      sb.write('[perf] ${name.padRight(10)} n=${m.count} avg=${_f1(m.avgUs)} '
          'p95=${_f1(m.p95Us)} max=${_f1(m.maxUs)} over=${m.over}\n');
    }

    row('chunkGap', chunkGap);
    row('feed', feed);
    row('cycle', cycle);
    row('lag', lag);
    row('wordEv', wordEv);
    row('reanchor', reanchor);
    row('locate', locate);
    row('resync', resync);
    row('firstAnchor', firstAnchor);
    row('marksBuild', marksBuild);
    row('frameBuild', frameBuild);
    row('frameRaster', frameRaster);
    sb.write('[perf] frames=$frames slow=$slowFrames frozen=$frozenFrames '
        'jumps=$reanchorJumps engineAnchors=$engineAnchors '
        'uiRebuilt=$uiRebuilt uiSkipped=$uiSkipped');
    return sb.toString();
  }
}

final PerfMonitor perf = PerfMonitor._();

/// A short record of the last coaching session: what the engine heard, which words
/// it called right / wrong, and every flag and jump the app made. Settings has a
/// button that copies it, so a real reading can be examined and the rules tuned
/// from facts instead of guesses. Nothing is sent anywhere.
class RecLog {
  final List<String> _lines = <String>[];
  final Stopwatch _t = Stopwatch()..start();

  void add(String s) {
    _lines.add('${(_t.elapsedMilliseconds / 1000).toStringAsFixed(1)}s $s');
    if (_lines.length > 700) _lines.removeRange(0, 150);
  }

  void clear() => _lines.clear();
  int get length => _lines.length;

  String dump() {
    final sb = StringBuffer('QuranKurdish recitation log\n')
      ..writeln('level=${settings.coachLevel} speed=${settings.coachSpeed} '
          'tajweedBlocks=$_tajweedOn cycle=${kAudioCycleMs}ms');
    if (kPerfMonitor) sb.writeln(perf.report());
    sb.writeAll(_lines, '\n');
    return sb.toString();
  }
}

final RecLog recLog = RecLog();

String _logTail(String v) => v.length <= 70 ? v : '…${v.substring(v.length - 70)}';

final Map<String, List<_Cluster>> _clusterCache = <String, List<_Cluster>>{};

/// [_clusters] with a small cache: the same word is split again on every
/// redraw of a wrong word (regex + one String per rune). The cached lists are
/// never changed by the callers.
List<_Cluster> _clustersCached(String token) {
  if (token.length > 48) return _clusters(token);
  final hit = _clusterCache[token];
  if (hit != null) return hit;
  if (_clusterCache.length >= 256) _clusterCache.clear();
  final cl = _clusters(token);
  _clusterCache[token] = cl;
  return cl;
}

enum CoachState { off, starting, listening, paused, correcting }

class CoachMarks {
  final List<String> tokens;
  final List<int> marks; // 0 unread, 1 correct, 2 mistake, 3 current word, 4 tajweed slip, 5 guidance (context of a mistake)
  final Map<int, Set<int>> letters; // token index -> wrong letter indexes
  final Map<int, Set<int>> signs; // token index -> faulty glyph keys (see _faultKey)
  const CoachMarks(this.tokens, this.marks,
      [this.letters = const {}, this.signs = const {}]);
}

/// What the panel said about one wrong word, kept so that tapping the red
/// word later shows the same note again.
class _WordNote {
  final String message;
  final String tip;
  final int severity; // 1 minor (yellow), 2 major (red)
  final int lessonId;
  final String lessonLabel;
  const _WordNote(
      this.message, this.tip, this.severity, this.lessonId, this.lessonLabel);
}

class RecitationCoach extends ChangeNotifier with WidgetsBindingObserver {
  final stt.SpeechToText _stt = stt.SpeechToText();
  final ValueNotifier<String> heardText = ValueNotifier<String>('');

  /// What the word check compared last: expected word <= heard word.
  final ValueNotifier<String> judgeText = ValueNotifier<String>('');
  // what the transcript held at the moment the LAST word turned green
  final ValueNotifier<String> greenText = ValueNotifier<String>('');
  /// Live microphone level 0..1 and when it was set, plus the last time the
  /// recogniser heard words: they only drive the mic animation in the app bar.
  final ValueNotifier<double> micLevel = ValueNotifier<double>(0);
  DateTime micLevelAt = DateTime(2000);
  DateTime voiceAt = DateTime(2000);
  // LIVE LAYER (see kLiveHoldMs): the last word number the engine heard right
  // now, and when. -1 = nothing heard that is still waiting for its verdict.
  int _liveG = -1;
  DateTime _liveAt = DateTime(2000);
  Timer? _liveTimer;
  bool _ready = false;
  String? _locale;

  bool on = false;
  CoachState state = CoachState.off;
  String message = '';
  int surah = 0;

  List<Ayah> _ayahs = const [];
  List<List<String>> _tokens = const [];
  List<List<bool>> _isWord = const [];
  List<int> _starts = const [0];
  List<int> _wayah = const [];
  RecitationAligner? _al;

  int _consumed = 0;
  List<String> _lastHeard = const [];
  List<PhoneticWord> _phon = const <PhoneticWord>[];
  bool _flushed = true;
  String _lastFinal = '';
  DateTime _lastFinalAt = DateTime(2000);
  int _fails = 0;
  bool _correcting = false;
  bool _corrArmed = false;
  bool _wasLocked = false;
  Timer? _restart;
  Timer? _safety;
  Timer? _idle;
  Timer? _stall; // neural: reader did not continue after a correction
  int _stallN = 0; // how often the reader spoke but the engine matched nothing
  Timer? _posTimer; // saves the recitation position a moment after it changes
  Timer? _micWatch; // switches the microphone off after a minute without speech
  DateTime _lastSpeechAt = DateTime.now(); // last time the engine processed speech
  int _savedG = -1;
  bool _observing = false; // lifecycle observer stays on, to resume after a lock
  bool _resumeAfterBg = false; // the app was sent to the background mid-session
  List<Ayah>? _lastAyahs;
  // audio focus: a phone call or another app's audio pauses the session
  asn.AudioSession? _session;
  StreamSubscription<asn.AudioInterruptionEvent>? _intSub;
  StreamSubscription<void>? _noisySub;
  Timer? _intRetry;
  bool _interrupted = false;
  bool _resuming = false; // a resume is already running (event + retry timer)
  // free-flow: the reader may start at, or jump to, any ayah of the surah
  bool _anchored = false; // a word was confirmed: the position is known
  DateTime _lastGreenAt = DateTime(2000); // last word the engine confirmed
  DateTime _lastLocateAt = DateTime(2000);
  DateTime _lastGlobalAt = DateTime(2000); // last whole-Quran search
  bool _switching = false; // moving the session to another surah
  rq.QuranRepository? _nRepo;
  /// The reading page listens: the reader is in another surah (surah, ayah).
  void Function(int surah, int ayah)? onForeignSurah;
  String _skel = ''; // every word of the surah as one space-free letter chain
  List<int> _skelWord = const []; // chain index -> word number
  Uint16List _skelU16 = Uint16List(0); // the chain as code units (search)
  Int32List _locEnds = Int32List(1); // search result row, kept between calls
  final Int64List _peq = Int64List(0x50); // search: letter -> pattern mask
  String _heardSkelSrc = ''; // memo of _connSkel(transcript)
  String _heardSkel = '';
  Int32List _appToGlobal = Int32List(0); // app word number -> engine index
  bool _intDuringStart = false; // a call came while the engine was loading
  DateTime _lastChunkAt = DateTime(2000); // last audio chunk from the microphone
  DateTime _selfAudioUntil = DateTime(2000); // grace after our own teacher audio
  /// True while the teacher's own audio runs (or just ended). Android reports
  /// that as "audio focus lost", which is not a call and must not end the session.
  bool get _ownAudio =>
      _correcting ||
      audio.correcting ||
      DateTime.now().isBefore(_selfAudioUntil);
  // Contextual error window: previous word, wrong word, next word (global
  // word indexes inside one ayah). -1 = no window.
  int _ctxLo = -1, _ctxHi = -1, _ctxG = -1;
  // neural (offline acoustic model) mode
  bool _neural = false;
  rq.ReciteQuran? _nTracker;
  rq.AudioProcessor? _nMic;
  StreamSubscription<rq.WordMatchedEvent>? _nSub;
  StreamSubscription<String>? _nTrSub;
  String _dbgEv = ''; // last engine event / resync, shown under the status
  String _dbgTr = '';
  int _lastEvG = -1; // word the engine reported most recently (app word number)
  Timer? _verTimer;
  // A word the engine confirmed before the transcript has caught up with it is
  // held for a moment (easy / balanced) so it can be checked against what was
  // really said, instead of being accepted blind.
  rq.WordMatchedEvent? _pendEv;
  int _pendG = -1, _pendAi = -1;
  final List<rq.WordMatchedEvent> _holdQ = []; // events that came while a word is held
  Object? _pendFor; // the event whose wait started at _pendSince
  DateTime _pendSince = DateTime(2000);
  int _trCount = 0, _evCount = 0; // transcripts / word events of this session
  String _lockWhy = '';
  bool _lockNear = false;
  String _lockTok = ''; // the heard word that was compared (normalised)
  bool _lockLast = false; // ... and it is still the last, maybe unfinished, word
  Timer? _scanTimer;
  int _scanG = -1;
  String _scanTok = '';
  DateTime _scanSince = DateTime(2000);
  Timer? _pendTimer;
  bool _forceAccept = false; // second pass of a held word: decide now
  bool _judgeUnknown = false; // set by _misreadOf: the word was not heard yet
  int _verG = -1; // word just accepted, still watched for a late transcript
  DateTime _verAt = DateTime(2000);
  String _verWhy = ''; // the misread reason seen on the last late check
  DateTime _verWhyAt = DateTime(2000); // since when it has been the same
  // word whose last verdict rests on a letter the recogniser often mishears
  // (غ heard as خ ...): the reader is asked ONCE, then it passes
  int _doubtG = -1;
  final Map<int, rq.ContinuousQuranWord> _byGlobal = {};
  List<rq.ContinuousQuranWord> _nWords = const [];
  final Map<int, int> _wordFails = {}; // global word -> mistakes in a row
  int _wBase = 1; // is wordInAyah 0- or 1-based in the package
  DateTime _unmuteAt = DateTime(2000);
  final Map<int, Set<int>> _badLetters = {};
  final Map<int, Set<int>> _badSigns = {}; // word -> faulty glyphs (see _faultKey)
  // Lesson the reader should review for the last mistake (see TajweedBridge).
  // 0 = no lesson. Cleared when the word is read correctly or the coach stops.
  int guideLessonId = 0;
  String guideLabel = '';
  int _guideG = -1;
  // Teacher layer (see TajweedTeacher): red = major, yellow = minor error.
  final RecitationScorer scorer = RecitationScorer();
  final Set<int> _scoredWords = <int>{}; // each word costs points only once
  bool _voiceMissing = false; // the teacher's audio could not be played
  int teacherSeverity = 0; // 0 none, 1 minor (yellow), 2 major (red)
  String teacherTip = ''; // short "how to fix" sentence for the panel
  // Notes of the wrong words (global word index) and the one being re-shown
  // after the reader tapped a red word.
  final Map<int, _WordNote> _notes = {};
  _WordNote? review;
  Timer? _reviewTimer;

  /// The reader tapped token [tokenIdx] of ayah [ayahN]: when that word is
  /// still marked wrong (red / yellow), its note is shown again in the panel.
  bool showNoteAt(int surahNo, int ayahN, int tokenIdx) {
    final al = _al;
    if (!on || al == null || surah != surahNo || _correcting) return false;
    final ai = _ayahIndexOf(ayahN);
    if (ai < 0 || tokenIdx < 0 || tokenIdx >= _isWord[ai].length) return false;
    if (!_isWord[ai][tokenIdx]) return false;
    var wi = 0;
    for (var t = 0; t < tokenIdx; t++) {
      if (_isWord[ai][t]) wi++;
    }
    final g = _starts[ai] + wi;
    if (g < 0 || g >= al.st.length) return false;
    if (al.st[g] != 2 && al.st[g] != 4) return false;
    final n = _notes[g];
    if (n == null) return false;
    review = n;
    _reviewTimer?.cancel();
    _reviewTimer = Timer(const Duration(seconds: 12), clearReview);
    notifyListeners();
    return true;
  }

  void clearReview() {
    _reviewTimer?.cancel();
    _reviewTimer = null;
    if (review == null) return;
    review = null;
    notifyListeners();
  }
  int _micChunks = 0; // diagnostics: chunks the microphone produced
  int _fed = 0; // diagnostics: chunks given to the engine

  // ---------- public ----------
  /// Ayah number the reader is currently at (0 when idle).
  int get cursorAyah {
    final al = _al;
    if (al == null || _wayah.isEmpty) return 0;
    final g = al.cursor >= _wayah.length ? _wayah.length - 1 : al.cursor;
    return _ayahs[_wayah[g]].n;
  }

  /// Ayah to scroll to: only once the reader's place is known (otherwise the
  /// page would jump to ayah 1 when the mic is switched on).
  int get followAyah => _anchored ? cursorAyah : 0;

  /// The session always starts free (no forced resume position).
  Future<void> start(int surahNo, List<Ayah> ayahs) async {
    if (on) return;
    on = true;
    perf.start();
    _intDuringStart = false;
    scorer.clear();
    _scoredWords.clear();
    teacherSeverity = 0;
    teacherTip = '';
    surah = surahNo;
    _fails = 0;
    _lastAyahs = ayahs;
    _savedG = -1;
    // The screen must not dim or lock while the teacher listens.
    try {
      WakelockPlus.enable();
    } catch (_) {}
    // Free-flow: no forced resume position. The reader may start at any ayah
    // of the surah; the engine (auto re-anchor) and the position finder
    // (_tryFreeFlowJump) find the place by listening.
    _resetFreeFlow();
    _QuranIndex.warmUp(); // whole-Quran finder: ready within a moment
    _build(ayahs, 1, 0);
    _set(CoachState.starting, 'مایکرۆفۆن ئامادە دەکرێت...');
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
    audio.addListener(_onAudio);
    if (audio.surah != 0) await audio.stop(); // the mic must not hear the speaker
    _neural = true; // all three levels use the offline engine
    await _initSession(); // audio focus: calls pause the session safely
    audio.trimCache(); // keep the downloaded audio under its size limit
    final ok = _neural ? await _initNeural() : await _init();
    if (!on) return;
    if (!ok) {
      await stop(msg: message);
      return;
    }
    if (_intDuringStart) {
      // an interruption event arrived while loading. Opening the microphone
      // alone can raise one, so ask for the audio focus: only a real call
      // (focus refused) pauses; otherwise listening starts at once, no note.
      _intDuringStart = false;
      final got = await _reclaimFocus();
      if (!on) return;
      if (!got) {
        await _pauseForInterruption();
        return;
      }
      // the focus change may have cut the microphone input: open it again now
      // (the old pause did this after a few seconds, behind the note)
      final mic = await _restartMic();
      if (!on) return;
      if (!mic) {
        await _pauseForInterruption();
        return;
      }
      _unmuteAt = DateTime.now();
    }
    if (_neural) {
      perf.markListening();
      _prefetchAhead();
      _set(CoachState.listening, 'گوێم لێتە - لە هەر ئایەتێکەوە دەستپێبکە بخوێنە');
      _startMicWatch();
      return;
    }
    _startMicWatch();
    await _listen();
  }

  /// A new session never inherits the place of the previous one. The cursor is
  /// not put back on the old stopping point (that position is only kept for the
  /// "continue reading" card): the reader may start at ANY ayah, and the first
  /// heard words anchor the session there (_onNeuralWordImpl / _tryFreeFlowJump).
  void _resetFreeFlow() {
    _anchored = false;
    _liveG = -1;
    _lastGreenAt = DateTime.now();
    _lastLocateAt = DateTime(2000);
    _savedG = -1;
    _wordFails.clear();
    _badLetters.clear();
    _badSigns.clear();
    _ctxLo = _ctxHi = _ctxG = -1;
    _lastFinal = '';
    _lastFinalAt = DateTime(2000);
    _heardSkelSrc = '';
    _heardSkel = '';
    _dbgTr = '';
    _lastEvG = -1;
    _dbgEv = '';
    _unmuteAt = DateTime(2000);
    _stall?.cancel();
    _idle?.cancel();
    heardText.value = '';
  }

  /// The engine processed speech (a transcript or a word result): the
  /// inactivity clock starts again.
  void _noteSpeech() => _lastSpeechAt = DateTime.now();

  /// Switches the microphone off after [kMicIdleTimeout] without speech. The
  /// clock only runs while the microphone really listens: not while loading,
  /// during a correction, the teacher's own audio or a phone call.
  void _startMicWatch() {
    _lastSpeechAt = DateTime.now();
    _micWatch?.cancel();
    _micWatch = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!on) {
        _micWatch?.cancel();
        return;
      }
      final now = DateTime.now();
      if (state == CoachState.starting ||
          _correcting ||
          _interrupted ||
          audio.playing ||
          _ownAudio) {
        _lastSpeechAt = now;
        return;
      }
      if (now.difference(_lastSpeechAt) >= kMicIdleTimeout) {
        stop(msg: 'مایکرۆفۆن خۆکارانە کوژایەوە، چونکە ١ خولەک هیچ دەنگێک نەبیسترا.');
      }
    });
  }

  Future<void> stop({String msg = ''}) async {
    if (!on && state == CoachState.off) return;
    _flushPos(); // keep the exact ayah and word for the next session
    _posTimer?.cancel();
    _anchored = false;
    _intRetry?.cancel();
    _interrupted = false;
    _intDuringStart = false;
    try {
      WakelockPlus.disable();
    } catch (_) {}
    final wasCorrecting = _correcting;
    on = false;
    _liveG = -1;
    _liveTimer?.cancel();
    micLevel.value = 0;
    perf.stop();
    _correcting = false;
    _corrArmed = false;
    _restart?.cancel();
    _safety?.cancel();
    _idle?.cancel();
    _stall?.cancel();
    _micWatch?.cancel();
    _micWatch = null;
    _ctxLo = _ctxHi = _ctxG = -1;
    _badLetters.clear();
    _badSigns.clear();
    _notes.clear();
    review = null;
    _reviewTimer?.cancel();
    _reviewTimer = null;
    guideLessonId = 0;
    guideLabel = '';
    _guideG = -1;
    audio.removeListener(_onAudio);
    state = CoachState.off;
    message = '';
    heardText.value = '';
    _al = null;
    notifyListeners();
    try {
      await _stt.cancel();
    } catch (_) {}
    await _teardownNeural();
    if (wasCorrecting && audio.surah != 0) await audio.stop();
    await _releaseSession();
    if (msg.isNotEmpty) {
      appMessenger.currentState
          ?.showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  // ---------- audio focus: calls and other apps ----------
  /// Holds the audio focus while the teacher listens, so Android/iOS tell us
  /// when a call or another app takes the audio away.
  Future<void> _initSession() async {
    try {
      final s = await asn.AudioSession.instance;
      await s.configure(asn.AudioSessionConfiguration(
        avAudioSessionCategory: asn.AVAudioSessionCategory.playAndRecord,
        avAudioSessionCategoryOptions:
            asn.AVAudioSessionCategoryOptions.allowBluetooth |
                asn.AVAudioSessionCategoryOptions.defaultToSpeaker,
        androidAudioAttributes: const asn.AndroidAudioAttributes(
          contentType: asn.AndroidAudioContentType.speech,
          usage: asn.AndroidAudioUsage.media,
        ),
        androidAudioFocusGainType: asn.AndroidAudioFocusGainType.gain,
      ));
      await s.setActive(true);
      if (_session == null) {
        _session = s;
        _intSub = s.interruptionEventStream.listen(_onInterruption);
        _noisySub = s.becomingNoisyEventStream.listen((_) => _onRouteChange());
      }
    } catch (_) {
      // without audio focus the coach still works, it just cannot pause itself
    }
  }

  /// Takes the audio focus back after the teacher's audio. Refused during a
  /// real phone call (then false: the session waits for the call to end).
  Future<bool> _reclaimFocus() async {
    final s = _session;
    if (s == null) return true; // no audio session: nothing to check
    try {
      return await s.setActive(true);
    } catch (_) {
      return true;
    }
  }

  /// Gives the audio focus back (normal listening to the Quran afterwards).
  Future<void> _releaseSession() async {
    try {
      final s = _session;
      if (s == null) return;
      await s.setActive(false);
      await s.configure(asn.AudioSessionConfiguration.music());
    } catch (_) {}
  }

  void _onInterruption(asn.AudioInterruptionEvent e) {
    if (!on) return;
    if (state == CoachState.starting) {
      // the engine is still loading: remember the call, start() pauses as
      // soon as it is ready (the microphone must not open in a call)
      if (e.begin) {
        if (e.type != asn.AudioInterruptionType.duck) _intDuringStart = true;
      } else {
        _intDuringStart = false;
      }
      return;
    }
    if (e.begin) {
      if (e.type == asn.AudioInterruptionType.duck) return; // a short prompt
      // the teacher's own audio took the focus: only the microphone input is
      // muted meanwhile, the session goes on (_endCorrection checks the focus)
      if (_ownAudio) return;
      if (e.type == asn.AudioInterruptionType.unknown) {
        // the audio focus was taken for good (another app, a sound...):
        // never close the session and show nothing. Take the focus back and
        // open the microphone again, silently.
        _reclaimAfterFocusLoss();
        return;
      }
      _pauseForInterruption();
    } else {
      _resumeFromInterruption();
    }
  }

  bool _reclaiming = false;

  /// Silent recovery after the audio focus was lost for good: no message, the
  /// session stays on. If the focus is refused (a real call is going on) the
  /// normal pause starts and retries by itself until the call is over.
  Future<void> _reclaimAfterFocusLoss() async {
    if (_reclaiming) return;
    _reclaiming = true;
    try {
      await Future.delayed(const Duration(milliseconds: 400));
      if (!on || _interrupted || _correcting || _ownAudio) return;
      if (state == CoachState.starting) return;
      final got = await _reclaimFocus();
      if (!on || _interrupted || _correcting) return;
      if (!got) {
        await _pauseForInterruption();
        return;
      }
      await _restartMic();
      _unmuteAt = DateTime.now();
    } finally {
      _reclaiming = false;
    }
  }

  /// Headphones unplugged / Bluetooth changed: the microphone has another
  /// source now, so open it again.
  Future<void> _onRouteChange() async {
    if (!on || _interrupted || _correcting || state == CoachState.starting) {
      return;
    }
    await _restartMic();
    _unmuteAt = DateTime.now();
  }

  /// A call (or similar) started: close the microphone safely, keep the
  /// position, wait for the end.
  Future<void> _pauseForInterruption({String? msg}) async {
    if (_interrupted || !on) return;
    _interrupted = true;
    _flushPos();
    _stall?.cancel();
    _safety?.cancel();
    _idle?.cancel();
    _restart?.cancel();
    _correcting = false;
    _corrArmed = false;
    if (audio.surah != 0) {
      try {
        await audio.stop();
      } catch (_) {}
    }
    final old = _nMic;
    _nMic = null;
    if (old != null) {
      try {
        await (old as dynamic).stop();
      } catch (_) {}
      try {
        await (old as dynamic).dispose();
      } catch (_) {}
    }
    if (!on) return;
    _set(CoachState.paused,
        msg ?? 'وەستا - پەیوەندی تەلەفۆن یان دەنگێکی دیکە. کە تەواو بوو، خۆی بەردەوام دەبێت.');
    // the end event can get lost: ask for the audio focus again now and then
    _intRetry?.cancel();
    _intRetry = Timer.periodic(const Duration(seconds: 3), (_) => _tryResume());
  }

  Future<void> _tryResume() async {
    if (!on || !_interrupted) {
      _intRetry?.cancel();
      return;
    }
    var ok = false;
    try {
      final s = _session ?? await asn.AudioSession.instance;
      ok = await s.setActive(true);
    } catch (_) {}
    if (ok) await _resumeFromInterruption();
  }

  /// The call ended: microphone on again, engine back on the saved word.
  Future<void> _resumeFromInterruption() async {
    if (!_interrupted || !on || _resuming) return;
    _resuming = true;
    try {
      _set(CoachState.listening, 'ئامادەبە...');
      _resyncTracker();
      final ok = await _restartMic();
      if (!on) return;
      if (!ok) {
        // the call may still hold the microphone: stay paused, the retry
        // timer tries again in a few seconds
        _set(CoachState.paused, 'مایکرۆفۆن هێشتا ئامادە نییە - چاوەڕێ دەکەم...');
        return;
      }
      _interrupted = false;
      _intRetry?.cancel();
      _unmuteAt = DateTime.now();
      // before the reader's place is known the cursor is only the start of the
      // surah (الم): do not tell the reader to continue from there
      final ph = !_anchored ? '' : (_ctxLo >= 0 ? _ctxPhrase() : _cursorWord());
      _set(CoachState.listening,
          ph.isNotEmpty ? 'بەردەوام بە لە: «$ph»' : 'گوێم لێتە - دەستپێبکە بخوێنە');
    } finally {
      _resuming = false;
    }
  }

  /// Called when the reading page is closed.
  void detach(int surahNo) {
    _resumeAfterBg = false;
    if (on && surah == surahNo) scheduleMicrotask(() => stop());
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _trackPos();
  }

  /// Every change of the cursor schedules a save (one write per pause, not one
  /// per word).
  void _trackPos() {
    final al = _al;
    if (!on || al == null || _wayah.isEmpty || state == CoachState.starting) {
      return;
    }
    if (al.cursor == _savedG) return;
    _savedG = al.cursor;
    _posTimer?.cancel();
    _posTimer = Timer(const Duration(milliseconds: 600), _flushPos);
  }

  /// Writes the current ayah and word to the phone now.
  void _flushPos() {
    _posTimer?.cancel();
    final al = _al;
    if (al == null || _wayah.isEmpty || surah == 0) return;
    if (state == CoachState.starting) return;
    if (!_anchored) return; // nothing recited yet: keep the old position
    if (al.cursor >= _wayah.length) {
      settings.saveCoachPos(surah, 0, 0); // surah finished: nothing to resume
      return;
    }
    final g = al.cursor < 0 ? 0 : al.cursor;
    final ai = _wayah[g];
    settings.saveCoachPos(surah, _ayahs[ai].n, g - _starts[ai]);
  }

  /// Cheap fingerprint of everything [marksFor] would draw for one ayah
  /// (0 = drawn normally). It allocates nothing: an ayah's widget rebuilds only
  /// when this number changes, so a word confirmed in one ayah no longer
  /// re-lays-out every other ayah on screen.
  int markSignature(int surahNo, int ayahN) {
    final al = _al;
    if (!on || al == null || surah != surahNo || state == CoachState.starting) {
      return 0;
    }
    final ai = _ayahIndexOf(ayahN);
    if (ai < 0) return 0;
    final s = _starts[ai];
    final e = _starts[ai + 1];
    final cur = al.cursor;
    final live = _liveActive;
    final nxt = _nextG;
    var touched = (cur >= s && cur < e) ||
        (nxt >= s && nxt < e) ||
        (live && cur < e && _liveG >= s);
    var h = 17;
    for (var k = s; k < e; k++) {
      final st = al.st[k];
      if (st != 0) touched = true;
      var v = st;
      if (k == nxt) v += 8;
      if (live && st == 0 && k >= cur && k <= _liveG) v += 16384;
      if (_ctxLo >= 0 && k >= _ctxLo && k <= _ctxHi) v += k == _ctxG ? 32 : 16;
      final bl = _badLetters[k];
      if (bl != null && bl.isNotEmpty) v += 64 * _setSig(bl);
      final bs = _badSigns[k];
      if (bs != null && bs.isNotEmpty) v += 4096 * _setSig(bs);
      h = (h * 31 + v) & 0x3fffffff;
    }
    return touched ? (h | 0x40000000) : 0;
  }

  static int _setSig(Set<int> s) {
    var x = s.length;
    for (final r in s) {
      x = (x * 31 + r) & 0xffff;
    }
    return x + 1;
  }

  /// Per-word colours for one ayah (null = draw it normally).
  CoachMarks? marksFor(int surahNo, int ayahN) {
    final al = _al;
    if (!on || al == null || surah != surahNo || state == CoachState.starting) {
      return null;
    }
    final ai = _ayahIndexOf(ayahN);
    if (ai < 0) return null;
    final s = _starts[ai];
    final e = _starts[ai + 1];
    final cur = al.cursor;
    final live = _liveActive;
    final nxt = _nextG;
    var touched = (cur >= s && cur < e) ||
        (nxt >= s && nxt < e) ||
        (live && cur < e && _liveG >= s);
    if (!touched) {
      for (var k = s; k < e; k++) {
        if (al.st[k] != 0) {
          touched = true;
          break;
        }
      }
    }
    if (!touched) return null;
    final toks = _tokens[ai];
    final out = List<int>.filled(toks.length, 0);
    final letters = <int, Set<int>>{};
    final signs = <int, Set<int>>{};
    var wi = 0;
    for (var t = 0; t < toks.length; t++) {
      if (!_isWord[ai][t]) continue;
      final g = s + wi;
      wi++;
      // 3 = next word (gold), 6 = heard just now, waiting for its verdict
      out[t] = al.st[g] == 2
          ? 2
          : (al.st[g] == 4
              ? 4
              : (g == nxt
                  ? 3
                  : (live && al.st[g] == 0 && g >= cur && g <= _liveG
                      ? 6
                      : al.st[g])));
      if (al.st[g] == 2) {
        final bl = _badLetters[g];
        if (bl != null && bl.isNotEmpty) letters[t] = bl;
      }
      if (al.st[g] == 2 || al.st[g] == 4) {
        final bs = _badSigns[g];
        if (bs != null && bs.isNotEmpty) signs[t] = bs;
      }
      // contextual error window: the wrong word red, its neighbours in the
      // guidance colour, until each of them has been read again correctly
      if (_ctxLo >= 0 && g >= _ctxLo && g <= _ctxHi && al.st[g] != 1) {
        out[t] = g == _ctxG ? 2 : 5;
      }
    }
    return CoachMarks(toks, out, letters, signs);
  }

  // ---------- setup ----------
  void _set(CoachState s, String m) {
    state = s;
    message = m;
    _reviewTimer?.cancel();
    _reviewTimer = null;
    review = null;
    notifyListeners();
  }

  void _build(List<Ayah> ayahs, int hintAyah, [int hintWord = 0]) {
    _ayahs = ayahs;
    final tokens = <List<String>>[];
    final isWord = <List<bool>>[];
    final starts = <int>[];
    final wayah = <int>[];
    final words = <String>[];
    final phon = <PhoneticWord>[];
    for (var i = 0; i < ayahs.length; i++) {
      final toks = ayahs[i].ar.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
      final flags = <bool>[];
      starts.add(words.length);
      for (final t in toks) {
        final w = _arNorm(t);
        flags.add(w.isNotEmpty);
        if (w.isNotEmpty) {
          words.add(w);
          phon.add(QuranPhonetics.analyze(t));
          wayah.add(i);
        }
      }
      tokens.add(toks);
      isWord.add(flags);
    }
    starts.add(words.length);
    _tokens = tokens;
    _isWord = isWord;
    _starts = starts;
    _wayah = wayah;
    var hint = 0;
    for (var i = 0; i < ayahs.length; i++) {
      if (ayahs[i].n == hintAyah) {
        var w = hintWord;
        final span = starts[i + 1] - starts[i];
        if (w >= span) w = span - 1;
        if (w < 0) w = 0;
        hint = starts[i] + w;
      }
    }
    _phon = phon;
    // the whole surah as one space-free chain, for the free-flow finder
    final sk = StringBuffer();
    final skw = <int>[];
    for (var k = 0; k < words.length; k++) {
      final c = _connSkel(words[k]);
      for (var q = 0; q < c.length; q++) {
        skw.add(k);
      }
      sk.write(c);
    }
    _skel = sk.toString();
    _skelWord = Int32List.fromList(skw);
    _skelU16 = Uint16List.fromList(_skel.codeUnits);
    _locEnds = Int32List(_skelU16.length + 1);
    _appToGlobal = Int32List(0);
    perf.skelLen = _skelU16.length;
    final al = RecitationAligner(words,
        hint: hint, phon: kPhoneticLayer ? phon : null);
    al.level = settings.coachLevel;
    _al = al;
    _wasLocked = false;
    _consumed = 0;
    _lastHeard = const [];
    _flushed = true;
    _corrArmed = false;
    _correcting = false;
    _badLetters.clear();
    _badSigns.clear();
  }

  /// Words heard right now that wait for their verdict are still "live".
  bool get _liveActive {
    final al = _al;
    return al != null &&
        _liveG >= al.cursor &&
        !_correcting &&
        DateTime.now().difference(_liveAt).inMilliseconds < kLiveHoldMs;
  }

  /// The word the reader says next. While words heard just now wait for the
  /// lock, this is the word AFTER them, so the gold marker follows the voice.
  int get _nextG {
    final al = _al;
    if (al == null) return -1;
    if (_liveActive && _liveG + 1 < al.words.length) return _liveG + 1;
    return al.cursor;
  }

  /// The expected next word (as written in the Mushaf) for the coach panel:
  /// the app knows it before the reader says it.
  String get nextWordLabel {
    final al = _al;
    if (!on || al == null || !_anchored || _correcting) return '';
    final g = _nextG;
    if (g < 0 || g >= _wayah.length) return '';
    return _wordText(_wayah[g], g);
  }

  /// A raw engine result (before the lock / verification): show it live.
  void _noteLive(rq.WordMatchedEvent ev) {
    final al = _al;
    if (!on || !_neural || al == null || !_anchored) return;
    if (_correcting || _switching || _interrupted) return;
    if (DateTime.now().isBefore(_unmuteAt)) return; // stale result of a correction
    if (ev.isRed || (ev as dynamic).isNeutral == true) return;
    final w = _byGlobal[ev.wordId] ??
        (ev.wordId >= 0 && ev.wordId < _nWords.length
            ? _nWords[ev.wordId]
            : null);
    if (w == null) return;
    final ai = _ayahIndexOf(w.ayah);
    if (ai < 0) return;
    final count = _starts[ai + 1] - _starts[ai];
    if (count <= 0) return;
    var k = w.wordInAyah - _wBase;
    if (k < 0) k = 0;
    if (k >= count) k = count - 1;
    final g = _starts[ai] + k;
    // only a continuous reading is shown live (one word may be left out); a
    // far word is a jump and is handled by the engine logic below
    final base = _liveActive ? _liveG : al.cursor - 1;
    if (g < al.cursor || g > base + 2) return;
    _liveG = g;
    _liveAt = DateTime.now();
    _liveTimer?.cancel();
    _liveTimer = Timer(Duration(milliseconds: kLiveHoldMs + 80), () {
      if (on && _al != null) notifyListeners();
    });
    notifyListeners();
  }

  String _cursorWord() {
    final al = _al;
    if (al == null || al.cursor >= _wayah.length) return '';
    return _wordText(_wayah[al.cursor], al.cursor);
  }

  int _ayahIndexOf(int n) {
    if (n - 1 >= 0 && n - 1 < _ayahs.length && _ayahs[n - 1].n == n) return n - 1;
    for (var i = 0; i < _ayahs.length; i++) {
      if (_ayahs[i].n == n) return i;
    }
    return -1;
  }

  String _wordText(int ai, int g) {
    final target = g - _starts[ai];
    var wi = 0;
    for (var t = 0; t < _tokens[ai].length; t++) {
      if (!_isWord[ai][t]) continue;
      if (wi == target) return _tokens[ai][t];
      wi++;
    }
    return '';
  }

  Future<bool> _init() async {
    if (_ready && _locale != null) return true;
    try {
      _ready = await _stt.initialize(onStatus: _onStatus, onError: _onError);
    } catch (_) {
      _ready = false;
    }
    if (!_ready) {
      message = 'ڕێگەپێدانی مایکرۆفۆن نەدرا، یان ناسینەوەی دەنگ لەسەر ئەم مۆبایلە بەردەست نییە.';
      return false;
    }
    String? pick;
    try {
      final locs = await _stt.locales();
      for (final l in locs) {
        final id = l.localeId.replaceAll('_', '-').toLowerCase();
        if (id == 'ar-sa') {
          pick = l.localeId;
          break;
        }
      }
      if (pick == null) {
        for (final l in locs) {
          if (l.localeId.toLowerCase().startsWith('ar')) {
            pick = l.localeId;
            break;
          }
        }
      }
    } catch (_) {}
    // If the phone does not list Arabic, still try ar-SA: Google can often
    // recognise it online even when it is not in the locale list.
    pick ??= 'ar-SA';
    _locale = pick;
    return true;
  }

  // ---------- listening loop ----------
  String _listeningText() {
    final al = _al;
    if (al != null && al.locked) {
      return 'گوێم لێتە - ئایەتی $cursorAyah';
    }
    return 'دەگەڕێم بۆ شوێنی خوێندنەوەکەت... دەستپێبکە بخوێنە';
  }

  Future<void> _listen() async {
    if (!on || _correcting || _stt.isListening) return;
    if (audio.playing) {
      _set(CoachState.paused, 'گوێگرتن ڕاگیراوە تا دەنگەکە دەوەستێت');
      return;
    }
    _consumed = 0;
    _lastHeard = const [];
    _flushed = true;
    try {
      await _stt.listen(
        onResult: _onResult,
        localeId: _locale,
        listenFor: const Duration(minutes: 2),
        pauseFor: const Duration(seconds: 8),
        partialResults: true,
        cancelOnError: false,
      );
      if (on && !_correcting) _set(CoachState.listening, _listeningText());
    } catch (_) {
      _fails++;
      if (_fails >= 6) {
        await stop(msg: 'نەتوانرا گوێ لە دەنگ بگیرێت. مایکرۆفۆن و ئینتەرنێت بپشکنە.');
        return;
      }
      _scheduleRestart(const Duration(milliseconds: 800));
    }
  }

  void _scheduleRestart(Duration d) {
    _restart?.cancel();
    _restart = Timer(d, () {
      if (on && !_correcting && state != CoachState.starting) _listen();
    });
  }

  void _onStatus(String s) {
    if (!on || _correcting || _neural) return;
    if (s == 'done' || s == 'notListening' || s == 'doneNoResult') {
      _flushPending();
      if (on && !_correcting) _scheduleRestart(const Duration(milliseconds: 350));
    }
  }

  void _onError(SpeechRecognitionError e) {
    if (!on || _correcting || _neural) return;
    final m = e.errorMsg;
    if (m.contains('permission')) {
      stop(msg: 'ڕێگەپێدانی مایکرۆفۆن نەدراوە. لە ڕێکخستنەکانی مۆبایل بیدە بە ئەپەکە.');
      return;
    }
    if (m.contains('language')) {
      stop(msg: 'زمانی عەرەبی بۆ ناسینەوەی دەنگ بەردەست نییە.');
      return;
    }
    if (m != 'error_no_match' && m != 'error_speech_timeout') _fails++;
    if (_fails >= 6) {
      stop(msg: 'ناسینەوەی دەنگ کار ناکات. ئینتەرنێت بپشکنە و دووبارە هەوڵبدەرەوە.');
      return;
    }
    _flushPending();
    if (on && !_correcting) {
      _scheduleRestart(Duration(milliseconds: m == 'error_busy' ? 900 : 400));
    }
  }

  void _onResult(SpeechRecognitionResult r) {
    if (!on || _correcting || _al == null) return;
    _fails = 0;
    final text = r.recognizedWords.trim();
    if (r.finalResult) {
      final now = DateTime.now();
      if (text == _lastFinal && now.difference(_lastFinalAt) < const Duration(seconds: 2)) {
        return;
      }
      _lastFinal = text;
      _lastFinalAt = now;
    }
    heardText.value = text;
    if (text.isNotEmpty) {
      _noteSpeech();
      voiceAt = DateTime.now();
    }
    final words = text.isEmpty ? <String>[] : text.split(RegExp(r'\s+'));
    _lastHeard = words;
    _flushed = r.finalResult;
    _idle?.cancel();
    // The last word of a partial result may still change: wait for the next one.
    _consume(words, r.finalResult ? words.length : words.length - 1, r.finalResult);
    if (r.finalResult || words.isEmpty || !on || _correcting) return;
    // A correct last word is accepted at once (the word lights up while reading).
    final al = _al;
    if (al != null && _consumed == words.length - 1) {
      final w = _arNorm(words.last);
      if (w.isNotEmpty && al.acceptTentative(w)) {
        _consumed = words.length;
        if (al.finished) {
          stop(msg: _doneMsg);
          return;
        }
        notifyListeners();
      }
    }
    // The reader paused: the last word is settled, check it without waiting
    // for another word or the end of the session.
    final lvl = settings.coachLevel;
    if (lvl >= 1) {
      final ms = lvl == 2 ? 900 : 500;
      _idle = Timer(Duration(milliseconds: ms), () {
        if (!on || _correcting || _al == null || _lastHeard.isEmpty) return;
        _consume(_lastHeard, _lastHeard.length, false, idle: true);
      });
    }
  }

  /// Session ended without a final result: treat the last partial as final.
  void _flushPending() {
    _idle?.cancel();
    if (!_flushed && _lastHeard.isNotEmpty) {
      final w = _lastHeard;
      _lastHeard = const [];
      _flushed = true;
      _consume(w, w.length, true);
    }
    _consumed = 0;
  }

  void _consume(List<String> words, int stable, bool isFinal,
      {bool idle = false}) {
    final al = _al;
    if (al == null) return;
    al.level = settings.coachLevel;
    final fresh = <String>[];
    for (var i = _consumed; i < stable && i < words.length; i++) {
      final w = _arNorm(words[i]);
      if (w.isNotEmpty) fresh.add(w);
    }
    if (stable > _consumed) _consumed = stable;
    if (fresh.isEmpty && !isFinal) return;
    final before = al.rev;
    final ev = al.feed(fresh, isFinal: isFinal || idle);
    if (isFinal) _consumed = 0;
    _after(ev, before);
  }

  void _after(AlignEvent? ev, int revBefore) {
    final al = _al;
    if (al == null) return;
    if (al.finished) {
      stop(msg: _doneMsg);
      return;
    }
    if (ev != null) {
      _correct(ev);
      return;
    }
    if (al.locked != _wasLocked) {
      _wasLocked = al.locked;
      if (state == CoachState.listening) {
        message = _listeningText();
        notifyListeners();
        return;
      }
    }
    if (al.rev != revBefore) notifyListeners();
  }

  // ---------- neural engine (recite_quran: Zipformer CTC + tajweed) ----------
  /// Engine settings for the chosen level. The factories are used on purpose
  /// (the enum member names of MatchingStrictness are not known for sure).
  ///  1 easy     : forgiving matching, early commit, auto re-anchor
  ///  2 balanced : normal matching, early commit, auto re-anchor
  ///  3 strict   : strict matching, waits for the full vowel length (exact
  ///               madd / ghunna / shadda), auto re-anchor (slower threshold)
  rq.TrackerConfig _trackerConfig() {
    final speed = const [
      rq.RecitationSpeed.fast,
      rq.RecitationSpeed.normal,
      rq.RecitationSpeed.slow,
    ][settings.coachSpeed];
    switch (settings.coachLevel) {
      case 3:
        if (!_tajweedOn) {
          // text only (no madd / ghunna timing); early commit stays ON: no lag
          return rq.TrackerConfig.normal(
            speed: speed,
            enableEarlyMatching: true,
            enableAutoReanchor: true,
            reanchorStallThreshold: 30,
          );
        }
        return rq.TrackerConfig.strict(
          speed: speed,
          enableEarlyMatching: false,
          enableAutoReanchor: true, // free-flow: the reader may jump anywhere
          reanchorStallThreshold: 30,
        );
      default:
        return rq.TrackerConfig.normal(
          speed: speed,
          enableEarlyMatching: true,
          enableAutoReanchor: true,
          reanchorStallThreshold: 24,
        );
    }
  }

  /// How many corrections of the same word before the app lets it pass.
  int get _maxFails =>
      settings.coachLevel == 3 ? 5 : 3;

  Future<bool> _initNeural() async {
    // The offline engine never asks for the microphone itself, so after a
    // fresh install it fails with "PCM reader failed to initialize". The
    // speech_to_text plugin shows the Android permission dialog when it is
    // initialised, so do that first (its result is not needed here).
    try {
      await _init();
    } catch (_) {}
    try {
      final repo = rq.QuranRepository(rq.QuranMetadataService());
      _nRepo = repo;
      await repo.loadSurahAsync(surah);
      final tracker = rq.ReciteQuran(
        repository: repo,
        config: _trackerConfig(),
        isTajweed: true,
      );
      await tracker.initialize();
      tracker.setTargetSurah(surah);
      final words = repo.getSurahWords(surah);
      _byGlobal.clear();
      _nWords = words;
      _wordFails.clear();
      for (final w in words) {
        _byGlobal[w.globalIndex] = w;
      }
      _wBase = words.isEmpty ? 1 : words.first.wordInAyah;
      _buildGlobalMap();
      _nTracker = tracker;
      _nSub = tracker.onWordMatched.listen(_onNeuralWord);
      // resumed session: put the engine on the saved word (it starts at word 0)
      final al0 = _al;
      if (al0 != null && al0.cursor > 0) _resyncTracker();
      // what the engine hears + its last result, shown under the status line
      _dbgEv = '';
      _dbgTr = '';
      _lastEvG = -1;
      judgeText.value = '';
      _pendEv = null;
      _pendTimer?.cancel();
      _holdQ.clear();
      _pendFor = null;
      _scanTimer?.cancel();
      _scanG = -1;
      _trCount = 0;
      _evCount = 0;
      _nTrSub = tracker.onTranscript.listen((t) {
        if (!on || !_neural) return;
        if (t.trim().isNotEmpty) _trCount++;
        if (t.trim().isNotEmpty && t != _dbgTr) voiceAt = DateTime.now();
        // (room noise / other voices must not keep the mic on: only real
        // recitation matches, see _onNeuralWordImpl, restart the 1-minute clock)
        _dbgTr = t;
        heardText.value = '$_dbgEv  $_dbgTr';
        _reverify();
        _tryPending();
        _lockScan();
        _freeFlowCheck();
      });
      await _startMic();
      return true;
    } catch (e) {
      await _teardownNeural();
      message = 'مۆدێلی دەنگ بار نەبوو (فایلی مۆدێلەکە لەناو ئەپەکەدا نییە، یان مایکرۆفۆن ڕێگەپێدراو نییە): $e';
      return false;
    }
  }

  /// Loudness of one microphone chunk, 0..1 (-1 = unknown format). Samples a
  /// few hundred values only, so it costs almost nothing.
  double _chunkLevel(dynamic chunk) {
    try {
      double sum = 0;
      var cnt = 0;
      var peak = 0.0;
      if (chunk is Uint8List) {
        // 16-bit little-endian PCM bytes
        final n = chunk.length ~/ 2;
        if (n == 0) return 0.0;
        final step = n > 400 ? n ~/ 200 : 1;
        for (var i = 0; i < n; i += step) {
          var v = chunk[2 * i] | (chunk[2 * i + 1] << 8);
          if (v >= 32768) v -= 65536;
          final d = v / 32768.0;
          sum += d * d;
          cnt++;
          if (d.abs() > peak) peak = d.abs();
        }
        return cnt == 0 ? 0.0 : (math.sqrt(sum / cnt) * 8).clamp(0.0, 1.0).toDouble();
      }
      final list = chunk as List;
      final n = list.length;
      if (n == 0) return 0.0;
      final step = n > 400 ? n ~/ 200 : 1;
      for (var i = 0; i < n; i += step) {
        final v = (list[i] as num).toDouble();
        sum += v * v;
        cnt++;
        if (v.abs() > peak) peak = v.abs();
      }
      var rms = cnt == 0 ? 0.0 : math.sqrt(sum / cnt);
      if (peak > 1.5) rms /= 32768.0; // integer samples
      return (rms * 8).clamp(0.0, 1.0).toDouble();
    } catch (_) {
      return -1;
    }
  }

  Future<void> _startMic() async {
    final tr = _nTracker;
    if (tr == null) return;
    final mic = rq.AudioProcessor();
    _nMic = mic;
    perf.resetChunkClock();
    await mic.start(onChunk: (chunk, isFinal) {
      if (!identical(_nMic, mic)) return; // an old microphone: ignore
      final t0 = perf.now();
      perf.noteChunk(t0); // gap to the previous chunk = the audio cycle
      _micChunks++;
      final nowDt = DateTime.now(); // one clock read per chunk
      _lastChunkAt = nowDt;
      if (!on || !_neural || _correcting || audio.playing) return;
      if (nowDt.isBefore(_unmuteAt)) return;
      if (nowDt.difference(micLevelAt).inMilliseconds >= 70) {
        micLevelAt = nowDt;
        final lv = _chunkLevel(chunk);
        if (lv >= 0) micLevel.value = lv;
      }
      _fed++;
      final t1 = perf.now();
      tr.feedAudioChunk(chunk, isFinal: isFinal);
      perf.noteFed(t0, t1, perf.now());
    });
  }

  /// Playing the teacher's audio can leave the microphone stream dead on
  /// Android (audio focus). After every correction the microphone is closed
  /// and opened again, so the engine surely hears the re-read word.
  /// Returns false when the microphone could not be opened.
  Future<bool> _restartMic() async {
    final old = _nMic;
    _nMic = null;
    if (old != null) {
      try {
        await (old as dynamic).stop();
      } catch (_) {}
      try {
        await (old as dynamic).dispose();
      } catch (_) {}
    }
    if (!on || !_neural) return false;
    try {
      await _startMic();
      return true;
    } catch (_) {
      final bad = _nMic; // a microphone that never started
      _nMic = null;
      if (bad != null) {
        try {
          await (bad as dynamic).dispose();
        } catch (_) {}
      }
      _dbgEv = '$_dbgEv [مایک هەڵە]';
      heardText.value = '$_dbgEv  $_dbgTr';
      return false;
    }
  }

  /// app word number -> the package's global word index (-1 = no match),
  /// built once per session so a resync does not scan every word of the surah.
  void _buildGlobalMap() {
    final byKey = <int, int>{};
    for (final w in _nWords) {
      final key = w.ayah * 4096 + w.wordInAyah;
      if (!byKey.containsKey(key)) byKey[key] = w.globalIndex;
    }
    final out = Int32List(_wayah.length);
    for (var g = 0; g < _wayah.length; g++) {
      final ai = _wayah[g];
      final wi = g - _starts[ai] + _wBase;
      out[g] = byKey[_ayahs[ai].n * 4096 + wi] ?? -1;
    }
    _appToGlobal = out;
  }

  /// The package's global word index of the app's word number [g].
  int? _globalOf(int g) {
    if (g < 0 || g >= _wayah.length) return null;
    if (g < _appToGlobal.length) {
      final v = _appToGlobal[g];
      return v >= 0 ? v : null;
    }
    final ai = _wayah[g];
    final ayahN = _ayahs[ai].n;
    final wi = g - _starts[ai] + _wBase;
    for (final w in _nWords) {
      if (w.ayah == ayahN && w.wordInAyah == wi) return w.globalIndex;
    }
    return null;
  }

  /// After a correction the engine must wait for the word the reader has to
  /// say again (not the word after it): clear its audio buffer and put its
  /// tracking cursor back on that word.
  void _resyncTracker() {
    final t0 = perf.now();
    _resyncTrackerImpl();
    perf.resync.add(perf.now() - t0);
  }

  void _resyncTrackerImpl() {
    final tr = _nTracker;
    final al = _al;
    if (tr == null || al == null) return;
    _lastGreenAt = DateTime.now(); // the position finder waits a moment
    _liveG = -1;
    // with an error window the engine goes back to its first word, so the
    // reader says the whole short phrase again
    final target = _ctxLo >= 0 ? _ctxLo : al.cursor;
    final gi = _globalOf(target);
    if (gi == null) {
      _dbgEv = '[jump: ؟]';
      heardText.value = '$_dbgEv  $_dbgTr';
      return;
    }
    try {
      tr.resetBuffer();
      _dbgTr = ''; // old text must not vouch for words read after the correction
      tr.setTargetSurah(surah, startGlobalWord: gi, forceClear: true);
      tr.jumpToWord(gi);
      _dbgEv = '[jump #$gi]';
    } catch (e) {
      _dbgEv = '[jump هەڵە]';
    }
    heardText.value = '$_dbgEv  $_dbgTr';
  }

  /// Level 6: keep the next few words' audio ready on the phone.
  /// Keeps the teacher's audio of the current and the next ayah on the phone,
  /// so a correction can start with no network wait.
  void _prefetchAhead() {
    final al = _al;
    if (al == null || !_neural || _wayah.isEmpty) return;
    final g = al.cursor >= _wayah.length ? _wayah.length - 1 : al.cursor;
    if (g < 0) return;
    final ai = _wayah[g];
    // current + the next 3 ayahs: a small download (about 150 KB each), so the
    // teacher's voice is still there if the connection drops, with no load
    for (var k = 0; k <= 3 && ai + k < _ayahs.length; k++) {
      audio.prefetchAyah(surah, _ayahs[ai + k].n);
    }
  }

  Future<void> _teardownNeural() async {
    _scanTimer?.cancel();
    _holdQ.clear();
    final sub = _nSub;
    final trSub = _nTrSub;
    _nTrSub = null;
    try {
      await trSub?.cancel();
    } catch (_) {}
    final mic = _nMic;
    final tr = _nTracker;
    _nSub = null;
    _nMic = null;
    _nTracker = null;
    _neural = false;
    try {
      await sub?.cancel();
    } catch (_) {}
    // method names below are called dynamically so a different package
    // version cannot break the build
    if (mic != null) {
      try {
        await (mic as dynamic).stop();
      } catch (_) {}
      try {
        await (mic as dynamic).dispose();
      } catch (_) {}
    }
    if (tr != null) {
      try {
        await (tr as dynamic).dispose();
      } catch (_) {}
    }
  }

  void _onNeuralWord(rq.WordMatchedEvent ev) {
    final t0 = perf.now();
    perf.noteWordEvent(t0);
    try {
      final lw = _byGlobal[ev.wordId];
      if (lw != null) {
        final lai = _ayahIndexOf(lw.ayah);
        if (lai >= 0) {
          final lc = _starts[lai + 1] - _starts[lai];
          if (lc > 0) {
            var lk = lw.wordInAyah - _wBase;
            if (lk < 0) lk = 0;
            if (lk >= lc) lk = lc - 1;
            _lastEvG = _starts[lai] + lk;
          }
        }
      }
      recLog.add('EV #${ev.wordId} ${lw == null ? '?' : '${lw.ayah}:${lw.wordInAyah}'} '
          '${ev.isRed ? 'RED' : ((ev as dynamic).isNeutral == true ? 'skip' : 'ok')} '
          'cur=${_al?.cursor} | ${_logTail(_dbgTr)}');
      _noteLive(ev); // live picture first, then the (strict) verdict logic
      _onNeuralWordImpl(ev);
    } finally {
      perf.wordEv.add(perf.now() - t0);
    }
  }

  void _onNeuralWordImpl(rq.WordMatchedEvent ev) {
    final al = _al;
    if (!on || !_neural || al == null || _switching) return;
    if (!_forceAccept && _pendEv != null && !identical(_pendEv, ev)) {
      if (kAyahLock && !_correcting) {
        // the reader went on while the held word still waits for its text: the
        // new result waits too (in order); it is never allowed to overtake
        final waited = DateTime.now().difference(_pendSince).inMilliseconds;
        if (_lockCheck(_pendAi, _pendG) == 0 &&
            !(_trCount == 0 && _evCount >= 3) &&
            waited < kLockWaitMs) {
          _holdQ.add(ev);
          return;
        }
      }
      _resolvePending(); // decide the held word first
      if (_pendEv != null) {
        _holdQ.add(ev);
        return;
      }
      if (_correcting) return; // the held word was wrong: this result is stale
    }
    _evCount++;
    // wordId is the package's global word index; fall back to the list position
    // results that were still in the pipe when the correction ended
    if (!_correcting &&
        DateTime.now().isBefore(_unmuteAt)) {
      return;
    }
    _stall?.cancel(); // the engine heard something: no stall
    _stallN = 0;
    _noteSpeech(); // ... and the inactivity clock starts again
    voiceAt = DateTime.now();
    _dbgEv = '[#${ev.wordId} ${ev.isRed ? 'سوور' : ((ev as dynamic).isNeutral == true ? 'بازدان' : 'سەوز')}]';
    heardText.value = '$_dbgEv  $_dbgTr';
    final w = _byGlobal[ev.wordId] ??
        (ev.wordId >= 0 && ev.wordId < _nWords.length ? _nWords[ev.wordId] : null);
    if (w == null) return;
    final ai = _ayahIndexOf(w.ayah);
    if (ai < 0) return;
    final count = _starts[ai + 1] - _starts[ai];
    if (count <= 0) return;
    var k = w.wordInAyah - _wBase;
    if (k < 0) k = 0;
    if (k >= count) k = count - 1;
    final g = _starts[ai] + k;
    // A word the reader already got right is final: a late engine result for it
    // (within the last 3 words) must neither flag it nor pull the position back.
    if (!_correcting && g < al.cursor && g >= al.cursor - 3 && al.st[g] == 1) {
      return;
    }
    // Free-flow: the reader can be at any ayah. The first confirmed word of the
    // session, or one far from where the app expects the reader, moves the
    // position there instead of being judged. No verdict (red) is given for
    // words far from the expected place or before the place is known.
    if (!_correcting) {
      final far = g < al.cursor - 3 || g > al.cursor + kJumpWords;
      if (!_anchored || far) {
        if (ev.isRed || (ev as dynamic).isNeutral == true) return;
        _anchorAt(g, ai);
      }
      if (!ev.isRed) _lastGreenAt = DateTime.now();
    }
    // Disjoined letters (الم، المص، كهيعص، حم، عسق ...) are read by the NAMES of
    // the letters, stretched as the reader likes: no tajweed rule, no madd
    // length, no articulation point and no letter-by-letter text comparison
    // (the recogniser writes them as noise). Saying the letters is enough: the
    // word counts as soon as the engine has matched it.
    if (!_correcting && _isMuqatta(ai, g) && (ev as dynamic).isNeutral != true) {
      al.st[g] = 1;
      _wordFails.remove(g);
      _badLetters.remove(g);
      _badSigns.remove(g);
      _clearGuideAt(g);
      al.cursor = g + 1;
      al.rev++;
      _ctxDoneCheck();
      if (al.cursor >= al.words.length) {
        stop(msg: _doneMsg);
        return;
      }
      _prefetchAhead();
      notifyListeners();
      return;
    }
    final errs = (ev as dynamic).tajweedErrors as List<dynamic>?;
    // Tajweed slips: level 1 lets them pass, level 2 corrects the core rules,
    // level 3 everything (madd length, ghunna timing, qalqala ...). What the
    // lessons allow (madd arid 2/4/6, tanween when stopping ...) or what does
    // not apply to this word is dropped (TajweedBridge.judge).
    final verdict = _tajweedOn
        ? _judgeTajweed(ai, g, errs)
        : TajweedVerdict.none;
    final slip = verdict.flag;
    al.locked = true;
    final pos = w.wordInAyah - _wBase + 1;
    // The previous word of an error window is only the connecting word (it was
    // already read correctly): never flag it, just let the reader move on to
    // the wrong word.
    if (!_correcting &&
        _ctxG >= 0 &&
        g >= _ctxLo &&
        g < _ctxG &&
        (ev.isRed || slip)) {
      al.st[g] = 1;
      _wordFails.remove(g);
      _badLetters.remove(g);
      _badSigns.remove(g);
      _clearGuideAt(g);
      al.cursor = g + 1;
      al.rev++;
      _ctxDoneCheck();
      notifyListeners();
      return;
    }
    // Second opinion for a word the engine called wrong: when the reader
    // joins words (wasl, al- + sun letter) the engine's word-by-word alignment
    // can fail although the recitation is right. The transcript is compared
    // as one space-free chain with the expected words (QuranPhonetics).
    // "wrong" from the engine: the reader may just have jumped to another
    // ayah, so look in the whole surah before correcting
    if (ev.isRed && !_correcting && _tryFreeFlowJump()) return;
    if (ev.isRed && !_correcting && kPhoneticLayer) {
      final hi = _connectedSpan(ai, g); // a few microseconds of string work
      if (hi >= 0 && _chainJudge(ai, g, red: true) == null) {
        _acceptConnected(g, hi);
        return;
      }
    }
    if (ev.isRed || slip) {
      _flagNeural(ai, g, ev.isRed, slip ? verdict.detail : '', pos,
          errs: slip ? errs : null, verdict: verdict);
      return;
    }
    // AYAH LOCK: the engine found the word, but it only counts when the text
    // that was really heard for this place is exactly this word.
    if (kAyahLock && !_correcting && (ev as dynamic).isNeutral != true) {
      var lk = _lockCheck(ai, g);
      if (lk == 0 && _trCount == 0 && _evCount >= 3) {
        lk = 1; // the engine gives no text at all: it has to decide alone
      }
      if (lk == 0) {
        if (!identical(_pendFor, ev)) {
          _pendFor = ev;
          _pendSince = DateTime.now();
        }
        final waited = DateTime.now().difference(_pendSince).inMilliseconds;
        if (waited < kLockWaitMs) {
          _pendEv = ev; // wait for the text (checked again with every transcript)
          _pendG = g;
          _pendAi = ai;
          _pendTimer?.cancel();
          _pendTimer = Timer(const Duration(milliseconds: 250), _resolvePending);
          return;
        }
        if (settings.coachLevel <= 2) {
          // the recogniser's text is late or garbled: no proof either way. A
          // word the reader may have read right is NOT turned red for that
          // (only a text that shows a DIFFERENT word does).
          lk = 1;
        } else {
          lk = -1; // the text never showed this word
          _lockWhy = 'وشەی «${_wordText(ai, g)}» بە ڕوونی نەبیستراو';
        }
      }
      if (lk < 0) {
        _pendFor = null;
        _holdQ.clear();
        _flagNeural(ai, g, true, _lockWhy, pos);
        _badSigns.remove(g);
        return;
      }
      _pendFor = null;
    }
    // Easy / balanced: the engine confirmed the word, but the transcript shows
    // a changed vowel (kasra read as damma): the whole word turns red and the
    // teacher corrects it (names the heard and the right vowel, reads it again).
    if (!_correcting &&
        kVowelMixGuard &&
        settings.coachLevel >= 2 && // level 1 (removed): words and letters only; 2 and 3 judge harakat
        (ev as dynamic).isNeutral != true) {
      final vm = _vowelMixOf(ai, g);
      if (vm != null) {
        // the recogniser often mishears a short vowel: at levels 1-2 it is
        // corrected once, and if it comes again the word passes
        if (settings.coachLevel <= 2) _doubtG = g;
        _flagNeural(
            ai,
            g,
            true,
            'حەرەکەی «${_vowelNameKu[vm[2]] ?? ''}» بیستراوە، بەڵام دەبێت «${_vowelNameKu[vm[1]] ?? ''}» بێت',
            pos);
        _badSigns.remove(g); // the whole word is shown red (same as a wrong word)
        return;
      }
    }
    // Easy / balanced: the engine confirmed the word, but the transcript shows
    // one letter replaced by a look-alike one (علیهم heard as عليكم): the whole
    // word turns red and the teacher says it (same flow as a wrong word).
    if (!_correcting &&
        kLetterMixGuard &&
        settings.coachLevel <= 2 &&
        (ev as dynamic).isNeutral != true) {
      final why = _misreadOf(ai, g);
      if (why != null) {
        _flagNeural(ai, g, true, why, pos);
        _badSigns.remove(g); // the whole word is shown red
        return;
      }
      if (_judgeUnknown && !_forceAccept) {
        // the transcript has not caught up with this word yet: hold it for a
        // moment and decide when the text arrives (or after 0.6 s)
        _pendEv = ev;
        _pendG = g;
        _pendAi = ai;
        _pendTimer?.cancel();
        _pendTimer = Timer(const Duration(milliseconds: 600), _resolvePending);
        return;
      }
      final mix = _letterMixOf(ai, g);
      if (mix != null) {
        _flagNeural(ai, g, true, 'پیتی «${mix[0]}» وەک «${mix[1]}» بیستراوە', pos);
        _badSigns.remove(g); // the whole word is shown red
        return;
      }
    }
    if ((ev as dynamic).isNeutral == true) return;
    if (_correcting) return; // stale result that arrived after the mistake
    {
      // debug line: why did this word turn green? (kept after the correction)
      final trParts = _dbgTr.trim().isEmpty
          ? <String>[]
          : _dbgTr.trim().split(RegExp(r'\s+'));
      final tail = trParts.length > 3
          ? trParts.sublist(trParts.length - 3)
          : trParts;
      greenText.value =
          'سەوز کرا: «${al.words[g]}» | دەقی ئەو کاتە: ${tail.isEmpty ? '(هیچ دەق نەبوو)' : tail.join(' ')}';
    }
    al.st[g] = 1;
    _wordFails.remove(g);
    _badSigns.remove(g);
    _clearGuideAt(g);
    al.cursor = g + 1;
    al.rev++;
    if (settings.coachLevel <= 2 || kForeignWordGuard) {
      _verG = g; // the transcript may still be catching up with this word
      _verAt = DateTime.now();
      _verTimer?.cancel(); // look once more even if no new transcript comes
      _verTimer = Timer(const Duration(milliseconds: 700), _reverify);
    }
    // the old "continue from ..." line must not stay on screen once the reader
    // is reading on
    if (state == CoachState.listening && message.startsWith('بەردەوام بە لە')) {
      message = _listeningText();
    }
    _ctxDoneCheck();
    if (al.cursor >= al.words.length) {
      stop(msg: _doneMsg);
      return;
    }
    _prefetchAhead();
    notifyListeners();
  }

  // ---------- free-flow: find the reader's place in the whole surah ----------
  /// The first confirmed word (or a word far from the expected place): the
  /// reader's position is now there.
  void _anchorAt(int g, int ai) {
    recLog.add('ANCHOR word $g');
    final al = _al;
    if (al == null) return;
    final moved = al.cursor < g - 1 || al.cursor > g + 1;
    if (moved) _liveG = -1;
    if (moved && _anchored && g < al.cursor) _forgetAhead(g + 1, al.cursor);
    perf.noteAnchor(first: !_anchored, byEngine: true, moved: moved);
    _anchored = true;
    _stall?.cancel();
    _wordFails.clear();
    _badLetters.clear();
    _badSigns.clear();
    _ctxLo = _ctxHi = _ctxG = -1;
    if (moved) {
      al.cursor = g;
      al.rev++;
      _set(CoachState.listening,
          'ئایەتی ${_ayahs[ai].n} دۆزرایەوە - بەردەوام بە');
    }
  }

  /// Called whenever the engine's transcript changes. While the place is
  /// unknown (start of the session), or the engine has confirmed no word for a
  /// moment, the heard words are searched in the whole surah.
  void _freeFlowCheck() {
    if (!on || !_neural || _correcting || _interrupted || _al == null) return;
    if (state == CoachState.starting || _switching) return;
    final now = DateTime.now();
    // while the place is unknown (new session) look more often: re-anchor fast
    final gap = Duration(milliseconds: _anchored ? 350 : 250);
    if (now.difference(_lastLocateAt) < gap) {
      return;
    }
    if (_anchored &&
        now.difference(_lastGreenAt) < const Duration(milliseconds: 800)) {
      return;
    }
    _lastLocateAt = now;
    _tryFreeFlowJump();
  }

  /// The heard text as a letter chain. The transcript is the same string for
  /// many calls, and normalising it (regex + StringBuffer) is not free.
  String _heardSkelOf(String t) {
    if (t != _heardSkelSrc) {
      _heardSkelSrc = t;
      _heardSkel = _connSkel(t);
    }
    return _heardSkel;
  }

  /// Best place of [pat] (a letter chain) in the surah's chain:
  /// [end index (exclusive), edits, edits of the best OTHER place], or null.
  ///
  /// Bit-parallel approximate matching (Myers / Hyyro): the pattern (at most
  /// 60 letters) lives in one 64-bit integer, so one surah letter costs a
  /// dozen integer operations instead of a whole column of the edit table.
  /// The edit counts are exactly those of the plain table. Nothing is
  /// allocated: the result row is a buffer kept between calls.
  List<int>? _locateInSurah(String pat) {
    final text = _skelU16;
    final n = pat.length;
    final m = text.length;
    if (n == 0 || m == 0 || n > 60) return null;
    final t0 = perf.now();
    final peq = _peq;
    for (var i = 0; i < peq.length; i++) {
      peq[i] = 0;
    }
    for (var i = 0; i < n; i++) {
      final c = pat.codeUnitAt(i) - 0x621;
      if (c >= 0 && c < peq.length) peq[c] |= 1 << i;
    }
    final mask = (1 << n) - 1;
    final high = 1 << (n - 1);
    var pv = mask;
    var mv = 0;
    var score = n;
    final ends = _locEnds;
    ends[0] = n;
    for (var j = 1; j <= m; j++) {
      final c = text[j - 1] - 0x621;
      final eq = (c >= 0 && c < peq.length) ? peq[c] : 0;
      final xv = eq | mv;
      final xh = ((((eq & pv) + pv) ^ pv) | eq) & mask;
      var ph = (mv | ~(xh | pv)) & mask;
      final mh = pv & xh;
      if ((ph & high) != 0) {
        score++;
      } else if ((mh & high) != 0) {
        score--;
      }
      ph = (ph << 1) & mask;
      pv = (((mh << 1) & mask) | ~(xv | ph)) & mask;
      mv = ph & xv;
      ends[j] = score;
    }
    var bj = 1;
    for (var j = 2; j <= m; j++) {
      if (ends[j] < ends[bj]) bj = j;
    }
    var other = n;
    for (var j = 1; j <= m; j++) {
      if ((j - bj).abs() > n + 2 && ends[j] < other) other = ends[j];
    }
    perf.locate.add(perf.now() - t0);
    return [bj, ends[bj], other];
  }

  /// Looks for the last heard words in the whole surah. When they fit one
  /// place clearly (and only one), far from where the app expects the reader,
  /// the position (and the engine) move there. True when it moved.
  bool _tryFreeFlowJump() {
    final t0 = perf.now();
    final searches = perf.locate.count;
    final moved = _tryFreeFlowJumpImpl();
    if (perf.locate.count != searches) {
      // a real surah search ran: time the whole search + jump
      perf.reanchor.add(perf.now() - t0);
      if (moved) perf.reanchorJumps++;
    }
    return moved;
  }

  bool _tryFreeFlowJumpImpl() {
    final al = _al;
    if (al == null || _skel.isEmpty) return false;
    if (_switching) return false;
    final heard = _heardSkelOf(_dbgTr);
    if (heard.length < 10) return false; // too little to prove anything
    // Longest tail first (the surest). Right after a jump the long tail still holds
    // the OLD ayah, so shorter tails (only the new words) are tried next: the jump is
    // followed after 2-3 words, not after a whole new ayah.
    List<int>? r;
    var n = 0;
    final lens = <int>[heard.length < 28 ? heard.length : 28, 16, 10];
    for (var li = 0; li < lens.length; li++) {
      final len = lens[li];
      if (len > heard.length) continue;
      final rr = _locateInSurah(heard.substring(heard.length - len));
      if (rr == null) continue;
      final maxEdits = li == 0 ? len ~/ 4 : (len >= 16 ? 3 : 2);
      final minGap = li == 0 ? 3 : 4;
      if (rr[1] <= maxEdits && rr[2] - rr[1] >= minGap) {
        r = rr;
        n = len;
        break;
      }
    }
    if (r == null) {
      // unclear or not unique in this surah: look in the whole Quran
      return _tryGlobalJump(heard);
    }
    final endW = _skelWord[r[0] - 1];
    final st = r[0] - n;
    final startW = _skelWord[st < 0 ? 0 : st];
    // the place the app expects: normal reading, the engine follows it. Exception:
    // the reader skipped ahead and began a LATER ayah (not just a missing word):
    // follow at once, never wait for the ayahs that were left out.
    if (_anchored &&
        endW >= al.cursor - 3 &&
        endW <= al.cursor + kJumpWords) {
      final aheadAyah = startW > al.cursor + 1 && _starts.contains(startW);
      if (!aheadAyah) return false;
    }
    // the very beginning of the surah: the engine (waiting at word 0) handles it
    if (!_anchored && startW <= 1) return false;
    _jumpTo(startW, endW);
    return true;
  }

  /// The app word number of ayah [ayahN], word [w0] (0-based) in the open surah.
  int? _appWord(int ayahN, int w0) {
    final ai = _ayahIndexOf(ayahN);
    if (ai < 0) return null;
    var g = _starts[ai] + w0;
    if (g >= _starts[ai + 1]) g = _starts[ai + 1] - 1;
    return g;
  }

  /// The last heard letters, searched in the WHOLE Quran. A clear and unique
  /// place in this surah moves the position; in another surah the session
  /// moves to that surah (the microphone keeps listening).
  bool _tryGlobalJump(String heard) {
    final idx = _QuranIndex.ready;
    if (!kGlobalFinder || idx == null || _switching) return false;
    final now = DateTime.now();
    // a reader who is reading on normally is never moved to another surah
    if (_anchored && now.difference(_lastGreenAt) < const Duration(seconds: 3)) {
      return false;
    }
    if (now.difference(_lastGlobalAt) < const Duration(milliseconds: 500)) {
      return false;
    }
    _lastGlobalAt = now;
    if (heard.length < 14) return false;
    final tail = heard.length > 40 ? heard.substring(heard.length - 40) : heard;
    final r = idx.locate(tail);
    if (r == null) return false;
    final n = tail.length;
    if (r[1] > n ~/ 5 || r[2] - r[1] < 4) return false; // unclear or not unique
    final e = r[0] - 1;
    final st = r[0] - n < 0 ? 0 : r[0] - n;
    final sur = idx.surahOf[e];
    if (idx.surahOf[st] != sur) return false; // crosses two surahs: not clear
    final ea = idx.where[e] >> 10, ew = idx.where[e] & 1023;
    final sa = idx.where[st] >> 10, sw = idx.where[st] & 1023;
    if (sur == surah) {
      final al = _al;
      final startW = _appWord(sa, sw), endW = _appWord(ea, ew);
      if (al == null || startW == null || endW == null || endW < startW) {
        return false;
      }
      if (_anchored && endW >= al.cursor - 3 && endW <= al.cursor + kJumpWords) {
        return false; // the place the app already expects
      }
      if (!_anchored && startW <= 1) return false; // the engine handles the start
      _jumpTo(startW, endW);
      return true;
    }
    _switchSurah(sur, sa, sw, ea, ew);
    return true;
  }

  /// Moves the running session to another surah without stopping the
  /// microphone: new word chain, new engine target, then the heard words are
  /// marked and the engine waits for the next word. The reading page opens
  /// the new surah (onForeignSurah).
  Future<void> _switchSurah(int newS, int sa, int sw, int ea, int ew) async {
    final tr = _nTracker;
    final repo = _nRepo;
    if (_switching || !on || tr == null || repo == null) return;
    _switching = true;
    try {
      _set(CoachState.listening, 'سوورەتی ${kSurahs[newS - 1].ar} دۆزرایەوە...');
      final ayahs = await loadSurah(newS);
      await repo.loadSurahAsync(newS);
      if (!on || _nTracker != tr) return;
      surah = newS;
      _lastAyahs = ayahs;
      _build(ayahs, 1, 0); // new word chain and aligner for the new surah
      tr.setTargetSurah(newS);
      final words = repo.getSurahWords(newS);
      _byGlobal.clear();
      _nWords = words;
      _wordFails.clear();
      for (final w in words) {
        _byGlobal[w.globalIndex] = w;
      }
      _wBase = words.isEmpty ? 1 : words.first.wordInAyah;
      _buildGlobalMap();
      _anchored = false;
      final startW = _appWord(sa, sw), endW = _appWord(ea, ew);
      settings.setLast(newS, ea);
      onForeignSurah?.call(newS, ea); // the page shows the new surah
      if (startW != null && endW != null && endW >= startW) {
        _jumpTo(startW, endW);
      }
    } catch (_) {
      // the engine could not follow: the next search will try again
    } finally {
      _switching = false;
    }
  }

  /// The reader is at words [startW]..[endW] of the surah: mark them, put the
  /// cursor and the engine on the next word.
  /// The reader went BACK: the words after the new place (up to where the old
  /// cursor was) are not "read" any more, so the page shows the true position.
  void _forgetAhead(int from, int to) {
    final al = _al;
    if (al == null) return;
    for (var k = from; k <= to && k < al.st.length; k++) {
      if (k >= 0) al.st[k] = 0;
    }
  }

  void _jumpTo(int startW, int endW) {
    final al = _al;
    if (al == null) return;
    recLog.add('JUMP words $startW..$endW (cursor was ${al.cursor})');
    if (_anchored && endW + 1 < al.cursor) _forgetAhead(endW + 1, al.cursor);
    perf.noteAnchor(first: !_anchored, byEngine: false, moved: true);
    _anchored = true;
    _stall?.cancel();
    _wordFails.clear();
    _badLetters.clear();
    _badSigns.clear();
    _ctxLo = _ctxHi = _ctxG = -1;
    for (var k = startW; k <= endW && k < al.words.length; k++) {
      al.st[k] = 1;
    }
    al.cursor = endW + 1;
    al.locked = true;
    al.rev++;
    if (al.cursor >= al.words.length) {
      stop(msg: _doneMsg);
      return;
    }
    _resyncTracker(); // the engine now waits for the word after the heard ones
    _unmuteAt = DateTime.now().add(const Duration(milliseconds: 200));
    final ai = _wayah[al.cursor];
    _set(CoachState.listening,
        'ئایەتی ${_ayahs[ai].n} دۆزرایەوە - بەردەوام بە');
    _prefetchAhead();
  }

  /// The error window is finished once all its words are green again: live
  /// tracking simply carries on from there.
  void _ctxDoneCheck() {
    final al = _al;
    if (al == null || _ctxLo < 0) return;
    if (al.cursor > _ctxHi) {
      // the reader (and the engine) are already past the window
      for (var k = _ctxLo; k <= _ctxHi && k < al.words.length; k++) {
        if (al.st[k] == 0) al.st[k] = 1;
      }
      _ctxLo = _ctxHi = _ctxG = -1;
      return;
    }
    for (var k = _ctxLo; k <= _ctxHi && k < al.words.length; k++) {
      if (al.st[k] != 1) return;
    }
    _ctxLo = _ctxHi = _ctxG = -1;
  }

  /// The words of the error window as text (previous word, wrong word).
  String _ctxPhrase() {
    if (_ctxLo < 0 || _ctxLo >= _wayah.length) return '';
    final out = <String>[];
    for (var k = _ctxLo; k <= _ctxHi && k < _wayah.length; k++) {
      final t = _wordText(_wayah[k], k);
      if (t.isNotEmpty) out.add(t);
    }
    return out.join(' ');
  }

  /// The exact glyphs of word [g] that are wrong: a letter, a shaddah, a
  /// tanween, a harakah or a madd sign. Two sources, both only REFINE a word
  /// the engine already flagged (they never create a mistake):
  ///  1. the engine's tajweed error (madd / shaddah-ghunna / tanween),
  ///  2. the recogniser's vowelled text for this word, compared glyph by glyph.
  /// Empty = could not tell, so the whole word is shown as wrong.
  Set<int> _pinpointSigns(int ai, int g, List<dynamic>? errs) {
    final tok = _wordText(ai, g);
    if (tok.isEmpty) return <int>{};
    final cl = _clustersCached(tok);
    final out = <int>{};
    out.addAll(_kindFaults(cl, _faultKinds(errs)));
    final expNorm = _arNorm(tok);
    final heardNorm = _arNorm(_dbgTr);
    if (expNorm.length >= 2 && heardNorm.length >= 2) {
      final span = expNorm.length * 4 > 40 ? expNorm.length * 4 : 40;
      final from = heardNorm.length > span ? heardNorm.length - span : 0;
      final loc = _approxLocate(heardNorm.substring(from), expNorm);
      if (loc[2] <= expNorm.length ~/ 2) {
        final s0 = from + loc[0];
        final e0 = from + loc[1];
        // letters that differ (silent letters and long vowels are not blamed)
        final ld = _letterDiff(
            heardNorm.substring(s0, e0), expNorm, _silentOf(g, expNorm));
        final cap = expNorm.length ~/ 2 > 0 ? expNorm.length ~/ 2 : 1;
        if (ld.bad.isNotEmpty && ld.bad.length <= cap) {
          for (var p = 0; p < cl.length; p++) {
            if (cl[p].idx >= 0 && ld.bad.contains(cl[p].idx)) {
              out.add(_faultKey(p, 0));
            }
          }
        }
        // harakat / shaddah / tanween on letters both sides have
        final hc = _clusters(_dbgTr)
            .where((c) => c.idx >= s0 && c.idx < e0)
            .toList();
        for (final pr in _alignClusters(cl, hc)) {
          final p = pr[0];
          final es = _signsOf(cl[p]);
          final hs = _signsOf(hc[pr[1]]);
          final ev = es.where(_isVowelRune).toSet();
          final hv = hs.where(_isVowelRune).toSet();
          final et = es.where(_isTanweenRune).toSet();
          final ht = hs.where(_isTanweenRune).toSet();
          if (ev.isNotEmpty &&
              hv.isNotEmpty &&
              !(ev.length == hv.length && ev.containsAll(hv))) {
            for (final r in ev) {
              out.add(_faultKey(p, r)); // another vowel was heard
            }
          }
          // shadda (doubling / ghunna) and tanween are tajweed detail: only
          // the strict level 3 points at them, levels 1-2 never do
          if (settings.coachLevel >= 3 &&
              es.contains(_kShadda) &&
              !hs.contains(_kShadda) &&
              (hv.isNotEmpty || ht.isNotEmpty)) {
            out.add(_faultKey(p, _kShadda)); // the doubling was dropped
          }
          if (settings.coachLevel >= 3 &&
              et.isNotEmpty &&
              ht.isEmpty &&
              hv.isNotEmpty) {
            for (final r in et) {
              out.add(_faultKey(p, r)); // tanween read as a plain vowel
            }
          }
        }
      }
    }
    return out;
  }

  /// Letters of the words the engine already reported AFTER word [g] (same ayah).
  /// A verdict on word [g] can come late (the app waits for the text), and by then
  /// those words are at the END of the transcript, behind word [g]: the window that
  /// looks for word [g] must reach back over them. Without this the window held only
  /// the next words, and part of one of them (the ه of «هدى») was taken for the end
  /// of «فيه»: a right reading was turned red. When the reader repeats word [g] the
  /// last reported word is [g] itself, so nothing is added (the older copy stays out).
  int _lateLetters(int ai, int g) {
    if (_lastEvG <= g || ai < 0 || ai + 1 >= _starts.length) return 0;
    final end = _starts[ai + 1];
    var n = 0;
    for (var x = g + 1; x <= _lastEvG && x < end; x++) {
      n += _arNorm(_wordText(ai, x)).length;
    }
    return n > 30 ? 30 : n;
  }

  /// [cluster position, expected vowel, heard vowel] when the transcript holds
  /// word [g] with the same letters but ONE vowel changed (fatha / damma /
  /// kasra), else null. Only vowels both sides really have are compared.
  List<int>? _vowelMixOf(int ai, int g) {
    if (!kVowelMixGuard || _dbgTr.isEmpty) return null;
    final tok = _wordText(ai, g);
    if (tok.isEmpty) return null;
    final cl = _clustersCached(tok);
    final expNorm = _arNorm(tok);
    final heardNorm = _arNorm(_dbgTr);
    if (expNorm.length < 2 || heardNorm.length < 2) return null;
    final span = expNorm.length + 10 + _lateLetters(ai, g); // the end of the transcript (just said)
    final from = heardNorm.length > span ? heardNorm.length - span : 0;
    final loc = _approxLocate(heardNorm.substring(from), expNorm);
    if (loc[2] > 1) return null; // too different: a wrong word, not a vowel
    final s0 = from + loc[0];
    final e0 = from + loc[1];
    final hc =
        _clusters(_dbgTr).where((c) => c.idx >= s0 && c.idx < e0).toList();
    List<int>? hit;
    for (final pr in _alignClusters(cl, hc)) {
      final p = pr[0];
      final ev = _signsOf(cl[p]).where(_isVowelRune).toList();
      final hv = _signsOf(hc[pr[1]]).where(_isVowelRune).toList();
      if (ev.length != 1 || hv.length != 1 || ev.first == hv.first) continue;
      // levels 1-2: at the end of an ayah the reader stops (waqf), so the
      // vowel of the last letter is not pronounced and is not judged
      if (settings.coachLevel <= 2 && g == _starts[ai + 1] - 1 && p == cl.length - 1) {
        continue;
      }
      if (hit != null) return null; // several changes: let the normal flow judge
      hit = [p, ev.first, hv.first];
    }
    return hit;
  }

  /// [expected letter, heard letter] when the transcript holds word [g] with
  /// exactly one letter replaced by a look-alike one, else null.
  List<String>? _letterMixOf(int ai, int g) {
    if (_dbgTr.isEmpty) return null;
    final tok = _wordText(ai, g);
    if (tok.isEmpty) return null;
    final exp = _arNorm(tok);
    final heardNorm = _arNorm(_dbgTr);
    if (exp.length < 3 || heardNorm.length < 3) return null;
    // Only the END of the transcript: the word was said just now. A wide window
    // also held an earlier correct copy of the same word (علیهم twice in
    // الفاتحة) and the slip was judged "exact".
    final span = exp.length + 10 + _lateLetters(ai, g);
    final from = heardNorm.length > span ? heardNorm.length - span : 0;
    final loc = _approxLocate(heardNorm.substring(from), exp);
    if (loc[2] != 1) return null; // exact (fine) or too different to judge
    return _mixSlip(heardNorm.substring(from + loc[0], from + loc[1]), exp,
        any: kAnyLetterGuard);
  }

  /// Level- and context-aware verdict on the engine's tajweed errors of word [g].
  TajweedVerdict _judgeTajweed(int ai, int g, List<dynamic>? errs) {
    if (errs == null || errs.isEmpty) return TajweedVerdict.none;
    final end = _starts[ai + 1];
    return TajweedBridge.judge(
      errs,
      word: _wordText(ai, g),
      next: g + 1 < end ? _wordText(ai, g + 1) : '',
      atWaqf: g == end - 1,
      level: settings.coachLevel,
    );
  }

  /// Remembers which lesson explains the mistake in word [g]: first from the
  /// engine's tajweed error, else from the exact glyphs marked red.
  void _setGuide(int ai, int g, TajweedVerdict? v, Set<int> signs) {
    var id = v?.lessonId ?? 0;
    if (id == 0 && signs.isNotEmpty) {
      final end = _starts[ai + 1];
      id = TajweedBridge.lessonForGlyphs(
          signs, _wordText(ai, g), g + 1 < end ? _wordText(ai, g + 1) : '',
          g == end - 1);
    }
    _setGuideId(id, g);
  }

  void _setGuideId(int id, int g) {
    final ls = id == 0 ? null : tajweedLessonById(id);
    guideLessonId = ls == null ? 0 : id;
    guideLabel = ls == null ? '' : ls.titleKu;
    _guideG = g;
  }

  /// The word [g] (or a later one) was read correctly: the hint is done.
  void _clearGuideAt(int g) {
    if (guideLessonId != 0 && g >= _guideG) {
      guideLessonId = 0;
      guideLabel = '';
      _guideG = -1;
    }
  }

  /// Levels 1-2: letters that sound alike (ذ ز ظ ض / س ث ص / ت ط / ه ح).
  static String _soundFold(String x) => x
      .replaceAll(RegExp('[زظض]'), 'ذ')
      .replaceAll(RegExp('[ثص]'), 'س')
      .replaceAll('ط', 'ت')
      .replaceAll('ح', 'ه');

  /// The word was just heard with every letter in place; only a letter that
  /// sounds alike (ذلك / زالك) or a long alef is written differently.
  /// A skipped, added or other letter (علیهم / علیکم) is still wrong.
  bool _soundsRight(int g) {
    final al = _al;
    if (al == null || _dbgTr.trim().isEmpty) return false;
    final vocab = _QuranIndex.vocabFull ?? _surahVocab(false);
    final exp = <String>[
      al.words[g],
      if (g > 0) al.words[g - 1] + al.words[g], // heard joined (لایومنون)
    ];
    final heard = _dbgTr
        .trim()
        .split(RegExp(r'\s+'))
        .map((t) => _deElong(_arNorm(t)))
        .where((t) => t.isNotEmpty)
        .toList();
    for (final t in heard.reversed.take(2)) {
      for (final e in exp) {
        final a = _soundFold(t), b = _soundFold(e);
        if (a == b) return true;
        // the long alef may be written or not, unless that makes another word
        if (!vocab.contains(t) &&
            a.replaceAll('ا', '') == b.replaceAll('ا', '')) {
          return true;
        }
      }
    }
    return false;
  }

  /// Turns word [g] green and goes on to the next one.
  void _passWord(int g) {
    final al = _al;
    if (al == null) return;
    al.st[g] = 1;
    al.cursor = g + 1;
    al.rev++;
    _wordFails.remove(g);
    _badSigns.remove(g);
    _clearGuideAt(g);
    _ctxLo = _ctxHi = _ctxG = -1;
    _doubtG = -1;
    _verG = -1;
    if (al.cursor >= al.words.length) {
      stop(msg: _doneMsg);
      return;
    }
    _resyncTracker();
    _set(CoachState.listening, 'بەردەوام بە');
    notifyListeners();
  }

  /// Shows word [g] as wrong and starts the teacher-style correction.
  void _flagNeural(int ai, int g, bool wrongWord, String detail, int pos,
      {List<dynamic>? errs, TajweedVerdict? verdict}) {
    final al = _al;
    if (al == null) return;
    recLog.add('FLAG ayahIdx=$ai g=$g pos=$pos wrongWord=$wrongWord "$detail" | ${_logTail(_dbgTr)}');
    // the word before the wrong one is only the connecting word of the
    // correction window (it was read right): it is never turned red
    if (!_correcting && _ctxG >= 0 && g >= _ctxLo && g < _ctxG) return;
    _liveG = -1; // a verdict is given: the live picture is over
    // levels 1-2 forgive sound-alike letters (harakah mistakes are not touched)
    if (wrongWord &&
        !_correcting &&
        settings.coachLevel <= 2 &&
        !detail.startsWith('حەرەکەی') &&
        _soundsRight(g)) {
      _passWord(g);
      return;
    }
    // only the faulty letter / sign turns red (empty: the whole word does)
    final signs = _pinpointSigns(ai, g, errs);
    if (signs.isEmpty) {
      _badSigns.remove(g);
    } else {
      _badSigns[g] = signs;
    }
    // Levels 1-2 judge WORDS and LETTERS only: a wrong / unheard word is not a
    // tajweed slip, so no tajweed lesson card is attached to it (level 3 and a
    // real tajweed verdict keep the lesson).
    final tajweedFlag = verdict != null && verdict.flag;
    final showTajweed = _tajweedOn && (tajweedFlag || settings.coachLevel >= 3);
    if (showTajweed) {
      _setGuide(ai, g, verdict, signs);
    } else {
      _setGuideId(0, g);
    }
    al.st[g] = wrongWord ? 2 : 4;
    al.cursor = g;
    al.rev++;
    if (_correcting) {
      notifyListeners();
    } else {
      // exact, teacher-style hint: which letter / shaddah / tanween / madd
      final end = _starts[ai + 1];
      final w0 = _wordText(ai, g);
      final nx = g + 1 < end ? _wordText(ai, g + 1) : '';
      final atEnd = g == end - 1;
      var hint = showTajweed
          ? TajweedExplainer.explain(
              word: w0, signs: signs, next: nx, atWaqf: atEnd)
          : '';
      if (hint.isEmpty && verdict != null && verdict.flag) {
        hint = TajweedExplainer.kindHint(
            verdict.kind, verdict.dir, w0, nx, atEnd);
      }
      // levels 1-2: "very different" is the least certain verdict: asked once
      if (settings.coachLevel <= 2 && detail.endsWith('زۆر جیاوازە')) _doubtG = g;
      _teacherJudge(verdict, wrongWord, w0, g);
      _correctNeural(ai, g, wrongWord, hint.isNotEmpty ? hint : detail, pos);
    }
  }

  /// Classifies the mistake (red = major, yellow = minor), keeps the short
  /// teacher tip for the panel and counts the points once per word.
  /// A wrong word is always major; a tajweed slip is minor, because the
  /// engine cannot tell whether the meaning changed.
  void _teacherJudge(TajweedVerdict? v, bool wrongWord, String word, int g) {
    final TeacherFeedback fb;
    if (wrongWord || v == null || !v.flag) {
      fb = TajweedTeacher.feedback(
          kind: 'other', word: word, attempt: _wordFails[g] ?? 0, escalate: true);
    } else {
      fb = TajweedTeacher.feedback(
          kind: v.kind.name,
          dir: v.dir.name,
          word: word,
          attempt: _wordFails[g] ?? 0,
          forceMinor: true);
    }
    teacherSeverity = fb.severity == ErrSeverity.jali ? 2 : 1;
    teacherTip = fb.tip;
    if (_scoredWords.add(g)) scorer.add(fb);
  }

  /// Closing message: the score is shown only when there were mistakes.
  String get _doneMsg => scorer.items.isEmpty
      ? 'ماشاءاللە! سوورەتەکەت تەواو کرد.'
      : 'ماشاءاللە! سوورەتەکەت تەواو کرد.\n${scorer.summaryKu}';

  // ---------- strict word check on the connected letter chain ----------
  /// Imperfect-verb prefix read as another one: يعلمون <- تعلمون / نعلمون.
  /// The skeleton used elsewhere drops ي (a long-vowel letter), so for it
  /// «علمن» was found inside «تعلمن» and the word counted as right.
  /// Returns the message for the teacher, or null.
  String? _prefixSlip(int g) {
    final al = _al;
    if (al == null || g < 0 || g >= al.words.length) return null;
    final w = _deElong(_arNorm(al.words[g]));
    if (w.length < 4 || !'يتن'.contains(w[0])) return null;
    final restC = w.substring(1).replaceAll(_arMatres, '');
    if (restC.length < 3) return null;
    final h = _deElong(_arNorm(_dbgTr));
    final span = w.length + 14;
    final tail = h.length > span ? h.substring(h.length - span) : h;
    if (tail.length < w.length) return null;
    final mid = restC.split('').join('[اوي]*');
    // said right (the recogniser may spell the long vowels as it likes)
    if (RegExp('${w[0]}[اوي]*$mid').hasMatch(tail)) return null;
    final prev = g > 0 ? _deElong(_arNorm(al.words[g - 1])) : '';
    final pl = prev.isEmpty ? '' : prev[prev.length - 1];
    for (final m in RegExp('([يتنا])[اوي]*$mid').allMatches(tail)) {
      final a = m.group(1)!;
      // the same letter as the end of the word before: may belong to that word
      if (a == w[0] || a == pl) continue;
      return 'پیتی «${w[0]}» وەک «$a» بیستراوە';
    }
    // the ending may be lost too (يؤمنون said as آمنوا): the stem (without its last
    // letter) must then stand right after the word before, behind a DIFFERENT first
    // letter, never behind its own. The word before anchors the place, because a
    // short stem such as «من» is everywhere.
    final prevC = prev.replaceAll(_arMatres, '');
    if (prevC.isNotEmpty) {
      final lastC = prevC[prevC.length - 1];
      final stem = restC.substring(0, restC.length - 1).split('').join('[اوي]*');
      if (!RegExp('${w[0]}[اوي]*$stem').hasMatch(tail)) {
        String? said;
        for (final m in RegExp('$lastC(.{0,2})$stem').allMatches(tail)) {
          final between = m.group(1)!;
          if (between.contains(w[0])) return null; // its own first letter: said right
          if (said == null && between.isNotEmpty) {
            final x = between[between.length - 1];
            if ('تنا'.contains(x) && x != pl) said = x;
          }
        }
        if (said != null) return 'پیتی «${w[0]}» وەک «$said» بیستراوە';
      }
    }
    return null;
  }

  /// Judges word [g] on the transcript as ONE letter chain (consonants only,
  /// no spaces), anchored by the words before it (and the words after it): the
  /// end of the chain must line up with them perfectly. Then
  ///  - one other consonant in word [g]            -> misread,
  ///  - one consonant left out / added in word [g] -> misread, but only once
  ///    the next word has started (so the word is surely finished).
  /// Uncertain cases (word still being said, noise, very short words) return
  /// null: the other checks decide.
  /// What the recogniser wrote, as plain letters: ghunna signs and the small waw / ya
  /// become ن م و ي, a run of the same ghunna sign is one sound, everything else that
  /// is not a letter is dropped, long runs are shortened.
  String _pronHeard(String t) {
    final sb = StringBuffer();
    var prev = -1;
    for (final r in t.runes) {
      if ((r == 0x06BA || r == 0x06FE) && r == prev) continue;
      prev = r;
      final f = _pronFold[r] ?? r;
      if (f == 0x0621) continue;
      if (f >= 0x0621 && f <= 0x064A) sb.writeCharCode(f);
    }
    return _deElong(sb.toString());
  }

  /// The letters of word [k] as it sounds (lam of al- gone, shadda doubled).
  List<_PL> _pronLetters(int k, int wi) {
    final ph = _phon;
    String s;
    var taa = false;
    var tan = false;
    if (ph != null && k < ph.length) {
      s = _deElong(ph[k].sounded);
      final rs = ph[k].surface.runes.toList();
      if (rs.isNotEmpty && rs.last >= 0x064B && rs.last <= 0x064D) tan = true;
      for (var q = rs.length - 1; q >= 0; q--) {
        final r = rs[q];
        if ((r >= 0x0621 && r <= 0x064A) || r == 0x0671) {
          taa = r == 0x0629;
          break;
        }
      }
    } else {
      s = _deElong(_arNorm(_al!.words[k]));
    }
    final out = <_PL>[];
    for (var q = 0; q < s.length; q++) {
      final c = s.codeUnitAt(q);
      final isM = c == 0x0627 || c == 0x0648 || c == 0x064A;
      final soft = (isM && q > 0) || (q == 0 && c == 0x0627);
      final alt = (taa && c == 0x0647 && q == s.length - 1) ? 0x062A : 0;
      out.add(_PL(c, wi, soft, alt));
    }
    if (tan) out.add(_PL(0x0646, wi, true, 0)); // the written nun of tanween
    return out;
  }

  /// Letter-by-letter cost of the words [lo..hi] against the END of the transcript,
  /// one number per word (about: how many consonants differ).
  List<double>? _alignCosts(int lo, int hi) {
    if (_al == null || _dbgTr.isEmpty || hi < lo) return null;
    final e = <_PL>[];
    for (var k = lo; k <= hi; k++) {
      e.addAll(_pronLetters(k, k - lo));
    }
    final n = e.length;
    if (n < 3) return null;
    var h = _pronHeard(_dbgTr);
    final take = n + 10;
    if (h.length > take) h = h.substring(h.length - take);
    final m = h.length;
    if (m < 3) return null;
    bool isM(int c) => c == 0x0627 || c == 0x0648 || c == 0x064A;
    double del(_PL x) => x.soft ? 0.3 : 1.0;
    double sub(_PL x, int c) {
      if (x.c == c || (x.alt != 0 && x.alt == c)) return 0.0;
      if (x.soft && isM(c)) return 0.3;
      return 1.0;
    }

    double ins(int c, bool bnd) {
      if (isM(c)) return 0.12;
      if (c == 0x0646 && bnd) return 0.3; // tanween nun between two words
      return 1.0;
    }

    const inf = 1e9;
    final dp = List.generate(n + 1, (_) => List<double>.filled(m + 1, inf));
    final bk = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var j = 0; j <= m; j++) {
      dp[0][j] = 0;
    }
    for (var i = 1; i <= n; i++) {
      dp[i][0] = dp[i - 1][0] + del(e[i - 1]);
      bk[i][0] = 3;
      for (var j = 1; j <= m; j++) {
        final bnd = i < n && e[i].w != e[i - 1].w;
        final hc = h.codeUnitAt(j - 1);
        var best = dp[i - 1][j - 1] + sub(e[i - 1], hc);
        var b = 1;
        final vi = dp[i][j - 1] + ins(hc, bnd);
        if (vi < best) {
          best = vi;
          b = 2;
        }
        final vd = dp[i - 1][j] + del(e[i - 1]);
        if (vd < best) {
          best = vd;
          b = 3;
        }
        dp[i][j] = best;
        bk[i][j] = b;
      }
    }
    // the phrase ends at the end of the transcript, give or take a few letters
    var je = m;
    var bestEnd = dp[n][m];
    for (var j = m - 6 > 0 ? m - 6 : 0; j < m; j++) {
      final v = dp[n][j] + 0.05 * (m - j);
      if (v < bestEnd) {
        bestEnd = v;
        je = j;
      }
    }
    final cost = List<double>.filled(hi - lo + 1, 0.0);
    var i = n;
    var j = je;
    while (i > 0) {
      final b = bk[i][j];
      final x = e[i - 1];
      if (b == 1 && j > 0) {
        cost[x.w] += sub(x, h.codeUnitAt(j - 1));
        i--;
        j--;
      } else if (b == 2 && j > 0) {
        final bnd = i < n && e[i].w != e[i - 1].w;
        cost[x.w] += ins(h.codeUnitAt(j - 1), bnd); // an extra letter after a word is ITS
        j--;
      } else {
        cost[x.w] += del(x);
        i--;
      }
    }
    return cost;
  }

  /// Is word [g] clearly NOT what was heard? (see [kAlignJudge]) [red]: the engine
  /// already doubts the word, so less proof is needed.
  String? _alignJudge(int ai, int g, bool red) {
    final al = _al;
    if (al == null || ai < 0 || ai + 1 >= _starts.length || g >= al.words.length) {
      return null;
    }
    final a0 = _starts[ai];
    final a1 = _starts[ai + 1];
    final lo = g - 1 >= a0 ? g - 1 : g;
    final hi = g + 1 < a1 ? g + 1 : g;
    if (lo == g && hi == g) return null; // no neighbour to lean on
    // levels 1-2: a short neighbour (the لا of لا يؤمنون) is too weak to lean
    // on and caused false errors; the other word checks still judge the word
    if (settings.coachLevel <= 2) {
      var anchor = 0;
      for (var k = lo; k <= hi; k++) {
        if (k != g) anchor += al.words[k].length;
      }
      if (anchor < 4) return null;
    }
    final c = _alignCosts(lo, hi);
    if (c == null) return null;
    if (c[g - lo] < (red ? kAlignRed : kAlignFlag)) return null;
    final limit = red ? kAlignAnchorRed : kAlignAnchor;
    for (var k = lo; k <= hi; k++) {
      if (k != g && c[k - lo] > limit) return null; // not heard well around it
    }
    return 'وشەی «${_wordText(ai, g)}» بە دروستی نەبیستراوە، لەگەڵ دەقی ئایەت زۆر جیاوازە';
  }

  /// The reader said ANOTHER REAL WORD of the Quran in place of word [g] (عظيم instead
  /// of أليم). The ordinary chain check below only sees small slips (at most 2 edits,
  /// words of 3+ letters), so a whole different word with a similar ending passed.
  /// Here the heard chain is cut between the word BEFORE and the word AFTER (both must
  /// be heard exactly, so the cut is reliable) and we ask: is what lies in between a
  /// different word that really exists in the Quran, and clearly unlike word [g]?
  /// Recogniser noise is rarely a whole real word, and sounds that merge words
  /// (idgham, lam of al-, tanween nun) are allowed for.
  String? _foreignWord(int ai, int g) {
    final al = _al;
    if (al == null || ai < 0 || ai + 1 >= _starts.length) return null;
    if (g >= al.words.length) return null;
    final a0 = _starts[ai];
    final a1 = _starts[ai + 1];
    if (g <= a0 || g + 1 >= a1) return null; // a word before AND after, in the ayah
    final eSk = _connSkel(al.words[g]);
    if (eSk.isEmpty) return null;
    var prevSk = _connSkel(al.words[g - 1]);
    if (prevSk.length < 3 && g - 2 >= a0) {
      prevSk = _connSkel(al.words[g - 2] + al.words[g - 1]);
    }
    final nextSk = _connSkel(al.words[g + 1]);
    if (prevSk.length < 2 || nextSk.length < 2) return null;
    final pA = prevSk.length > 4 ? prevSk.substring(prevSk.length - 4) : prevSk;
    final nA = nextSk.length > 3 ? nextSk.substring(0, 3) : nextSk;
    final heard = _heardSkelOf(_dbgTr);
    final tail = heard.length > 40 ? heard.substring(heard.length - 40) : heard;
    final vocab = _QuranIndex.vocab ?? _surahVocab(true);
    var pe = tail.lastIndexOf(pA);
    while (pe >= 0) {
      final from = pe + pA.length;
      for (var idx = from + 1; idx <= from + 12 && idx + nA.length <= tail.length; idx++) {
        if (!tail.startsWith(nA, idx)) continue;
        // the first place where the next word begins closes the segment
        var seg = tail.substring(from, idx);
        if (seg.length < 3) break;
        // tanween: the written nun of the word before may stand in front
        if (!vocab.contains(seg) && seg.startsWith('ن') && vocab.contains(seg.substring(1))) {
          seg = seg.substring(1);
        }
        if (seg.length < 3 || !vocab.contains(seg)) break; // not a real word: noise
        if (seg == eSk) return null; // said right
        if (eSk.startsWith('ل') && seg == eSk.substring(1)) return null; // lam of al-
        if (_lev(seg, eSk) < 2) return null; // one letter: the ordinary guards judge it
        return 'وشەیەکی تر بیستراوە (نزیک لە «$seg»)، بەڵام دەبێت «${_wordText(ai, g)}» بێت';
      }
      if (pe == 0) break;
      pe = tail.lastIndexOf(pA, pe - 1);
    }
    return null;
  }

  String? _chainJudge(int ai, int g, {bool red = false}) {
    if (!kChainGuard) return null;
    if (_doubtG == g) _doubtG = -1; // judged afresh below
    final al = _al;
    if (al == null || g < 0 || g >= al.words.length || _dbgTr.trim().isEmpty) {
      return null;
    }
    final ps = _prefixSlip(g);
    if (ps != null) return ps;
    if (kForeignWordGuard) {
      final fw = _foreignWord(ai, g);
      if (fw != null) return fw;
    }
    if (kAlignJudge) {
      final aj = _alignJudge(ai, g, red);
      if (aj != null) return aj;
    }
    final a0 = (ai >= 0 && ai < _starts.length) ? _starts[ai] : 0;
    final a1 = (ai >= 0 && ai + 1 < _starts.length)
        ? _starts[ai + 1]
        : al.words.length; // end of the ayah (exclusive)
    var prevJ = '';
    for (var k = g - 1; k >= a0 && k >= g - 2; k--) {
      prevJ = al.words[k] + prevJ;
    }
    final prevE0 = _connSkel(prevJ);
    final noPrev = prevE0.length < 2; // first word of the ayah
    final prevE = noPrev
        ? ''
        : (prevE0.length > 6 ? prevE0.substring(prevE0.length - 6) : prevE0);
    final full = _connSkel(prevJ + al.words[g]);
    if (full.length <= prevE0.length) return null;
    final e = full.substring(prevE0.length);
    if (e.length < 3) return null;
    // the first letters of the next words (inside the ayah): proof that word
    // [g] is finished
    var nxt = '';
    if (g + 1 < a1) {
      final nj = al.words[g + 1] + (g + 2 < a1 ? al.words[g + 2] : '');
      final f2 = _connSkel(prevJ + al.words[g] + nj);
      if (f2.length > full.length) {
        nxt = f2.substring(full.length);
        if (nxt.length > 3) nxt = nxt.substring(0, 3);
        if (nxt.length < 2) nxt = '';
      }
    }
    if (noPrev && (nxt.isEmpty || e.length < 4)) return null;
    final p = prevE + e + nxt;
    final n = p.length;
    final heard = _heardSkelOf(_dbgTr);
    final text =
        heard.length > n + 8 ? heard.substring(heard.length - (n + 8)) : heard;
    final m = text.length;
    if (m < n - 2) return null;
    const inf = 1 << 20;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, inf));
    final bk = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var j = 0; j <= m; j++) {
      dp[0][j] = 0; // the chain may start anywhere
    }
    for (var i = 1; i <= n; i++) {
      dp[i][0] = i;
      bk[i][0] = 3;
      for (var j = 1; j <= m; j++) {
        var best = dp[i - 1][j - 1] +
            (p.codeUnitAt(i - 1) == text.codeUnitAt(j - 1) ? 0 : 1);
        var b = 1; // letter against letter
        if (dp[i][j - 1] + 1 < best) {
          best = dp[i][j - 1] + 1;
          b = 2; // extra heard letter
        }
        if (dp[i - 1][j] + 1 < best) {
          best = dp[i - 1][j] + 1;
          b = 3; // expected letter not heard
        }
        dp[i][j] = best;
        bk[i][j] = b;
      }
    }
    var je = 0;
    for (var j = 1; j <= m; j++) {
      if (dp[n][j] <= dp[n][je]) je = j;
    }
    if (dp[n][je] > 2) return null; // too different: noise / another place
    final st = List<String>.filled(n, '');
    final ins = List<int>.filled(n + 1, 0);
    var i = n, j = je;
    while (i > 0) {
      final b = bk[i][j];
      if (b == 1) {
        st[i - 1] = p[i - 1] == text[j - 1] ? 'm' : text[j - 1];
        i--;
        j--;
      } else if (b == 2) {
        ins[i]++;
        j--;
      } else {
        st[i - 1] = 'd';
        i--;
      }
    }
    final p0 = prevE.length;
    final c1 = p0 + e.length;
    for (var x = 0; x < p0; x++) {
      if (st[x] != 'm') return null; // the anchor before is not perfect
    }
    for (var x = 1; x < p0; x++) {
      if (ins[x] > 0) return null;
    }
    var nextOk = true;
    for (var x = c1; x < n; x++) {
      if (st[x] != 'm') nextOk = false;
    }
    if (noPrev && !nextOk) return null;
    var subs = 0, extra = 0, subAt = -1;
    final dels = <int>[];
    String gotE = '', gotH = '';
    for (var x = p0; x < c1; x++) {
      if (st[x] == 'd') {
        dels.add(x - p0);
      } else if (st[x] != 'm') {
        subs++;
        subAt = x - p0;
        gotE = e[x - p0];
        gotH = st[x];
      }
    }
    for (var x = p0 + 1; x <= c1 && x <= n; x++) {
      extra += ins[x];
    }
    final nx = g + 1 < al.words.length ? al.words[g + 1] : '';
    final wText = _wordText(ai, g);
    if (subs == 1 && dels.isEmpty && extra == 0) {
      // last letter changed by the next word (idgham / iqlab)
      if (subAt == e.length - 1 && nx.isNotEmpty && 'برلمنوي'.contains(nx[0])) {
        return null;
      }
      if (_mixable(gotE, gotH)) _doubtG = g;
      return 'پیتی «$gotE» وەک «$gotH» بیستراوە';
    }
    // a letter left out / added: only when the next word has surely started
    if (nxt.isNotEmpty && nextOk && e.length >= 4 && subs == 0) {
      if (dels.length == 1 && extra == 0) {
        final x = dels[0];
        final wn = _deElong(_arNorm(al.words[g]));
        // lam of al- before a sun letter is not pronounced
        if (x == 0 && RegExp('^[وفبك]?ال').hasMatch(wn)) return null;
        // nun that merges into the next word (idgham / iqlab)
        if (x == e.length - 1 &&
            e[x] == 'ن' &&
            nx.isNotEmpty &&
            'يرملنوب'.contains(nx[0])) {
          return null;
        }
        return 'پیتێک لە وشەی «$wText» کەم بیستراوە';
      }
      if (extra == 1 && dels.isEmpty) {
        return 'پیتێکی زیادە لە وشەی «$wText» بیستراوە';
      }
    }
    return null;
  }

  /// The word the reader REALLY said (easy / balanced). It is found by place:
  /// every word of the transcript's end is given to the expected word it is
  /// nearest to (neighbours included), so a similar word next to it, or an
  /// earlier correct copy of the same word, is never taken for it. Then:
  ///  - a different REAL Quran word (علیکم for علیهم)  -> misread, red;
  ///  - the same word with one other consonant          -> misread, red;
  ///  - only spelling (long vowels, al- merged)         -> fine.
  /// Returns the message for the teacher, or null when the word is fine or
  /// cannot be judged (the engine's answer then stands).
  String? _misreadOf(int ai, int g) {
    _judgeUnknown = false;
    if (_doubtG == g) _doubtG = -1; // judged afresh below
    final al = _al;
    if (al == null || g < 0 || g >= al.words.length) return null;
    if (_dbgTr.isEmpty) {
      _judgeUnknown = true;
      judgeText.value = 'ئاست ${settings.coachLevel} | «${al.words[g]}» ⇐ (هێشتا دەق نییە)';
      return null;
    }
    final exp = al.words[g];
    if (exp.length < 2) return null;
    if (kShortWordsFree && settings.coachLevel <= 2 && exp.length <= 2) return null;
    final raw = <String>[];
    final toks = <String>[];
    for (final t in _dbgTr.split(RegExp(r'\s+'))) {
      final n = _deElong(_arNorm(t));
      if (n.isEmpty) continue;
      raw.add(t);
      toks.add(n);
    }
    if (toks.isEmpty) return null;
    // The end of the transcript is lined up IN ORDER with the expected words
    // around [g] (cheapest total letter difference, like diff / alignment), so
    // each heard word gets the expected word of its own place: a similar word
    // next to it, or an earlier copy of the same word, cannot be mistaken for it.
    final nT = toks.length > 8 ? 8 : toks.length;
    final t0 = toks.length - nT;
    final lo = g - 5 < 0 ? 0 : g - 5;
    final hi = g + 4 >= al.words.length ? al.words.length - 1 : g + 4;
    final nW = hi - lo + 1;
    // dp[i][j]: best cost of lining up heard words 0..i with expected words 0..j
    // (words before the first heard one are free: the tail starts anywhere)
    final dp = List.generate(nT + 1, (_) => List<int>.filled(nW + 1, 0));
    final how = List.generate(nT + 1, (_) => List<int>.filled(nW + 1, 0));
    for (var i = 1; i <= nT; i++) {
      dp[i][0] = dp[i - 1][0] + 2 * toks[t0 + i - 1].length;
      how[i][0] = 2;
    }
    for (var i = 1; i <= nT; i++) {
      final t = toks[t0 + i - 1];
      for (var j = 1; j <= nW; j++) {
        final w = al.words[lo + j - 1];
        var best = dp[i - 1][j - 1] + 2 * _lev(t, w); // heard word i = expected j
        var h = 1;
        final skipHeard = dp[i - 1][j] + 2 * t.length; // noise
        if (skipHeard < best) {
          best = skipHeard;
          h = 2;
        }
        final skipWord = dp[i][j - 1] + w.length; // expected word not said
        if (skipWord < best) {
          best = skipWord;
          h = 3;
        }
        dp[i][j] = best;
        how[i][j] = h;
      }
    }
    var bj = 0; // words after the last heard one are free (not read yet)
    for (var j = 1; j <= nW; j++) {
      if (dp[nT][j] < dp[nT][bj]) bj = j;
    }
    var i = nT, j = bj;
    int tokAtG = -1;
    while (i > 0) {
      final h = j == 0 ? 2 : how[i][j];
      if (h == 1) {
        if (lo + j - 1 == g) tokAtG = t0 + i - 1;
        i--;
        j--;
      } else if (h == 2) {
        i--;
      } else {
        j--;
      }
    }
    if (tokAtG < 0) {
      _judgeUnknown = true;
      judgeText.value = 'ئاست ${settings.coachLevel} | «$exp» ⇐ ؟ (هێشتا نەبیستراوە)';
      return null; // not heard yet / cannot be told
    }
    final t = toks[tokAtG];
    judgeText.value = 'ئاست ${settings.coachLevel} | «$exp» ⇐ «$t»';
    if (t == exp) return null;
    final fullV = _QuranIndex.vocabFull ?? _surahVocab(false);
    final real = fullV.contains(t); // a real word of the Quran, spelled as is
    // the last heard word may still be being said (early commit): only the
    // start of the word so far. Judged again when the next word arrives.
    if (tokAtG == toks.length - 1 && exp.startsWith(t)) {
      _judgeUnknown = true; // still being said
      return null;
    }
    final st = t.replaceAll(_arMatres, '');
    final se = exp.replaceAll(_arMatres, '');
    // last letter changed by the next word (idgham / iqlab)
    final nx = g + 1 < al.words.length ? al.words[g + 1] : '';
    if (!real &&
        st != se &&
        nx.isNotEmpty &&
        'برلمنوي'.contains(nx[0]) &&
        st.length == se.length &&
        st.isNotEmpty &&
        st.substring(0, st.length - 1) == se.substring(0, se.length - 1)) {
      return null;
    }
    final String shown = raw[tokAtG];
    final String bad =
        'وشەی «$shown» بیستراوە، بەڵام دەبێت «${_wordText(ai, g)}» بێت';
    // 1. what the reader said is ANOTHER real word of the Quran (آمنوا for
    //    يؤمنون, علیکم for علیهم ...): wrong, however different it looks
    // 0. «ال» added or left out changes the meaning of the word (الشمس / شمس)
    if (kStrictAl) {
      final de = _dropAl(exp);
      if (de.isNotEmpty && _dropAl(t) == de) {
        final w = _wordText(ai, g);
        return de != exp
            ? 'پیتەکانی «ال» لە وشەی «$w» کەم بیستراون'
            : 'پیتەکانی «ال» لە وشەی «$w» زیادە بیستراون';
      }
    }
    if (real) return bad;
    final d = _lev(t, exp);
    if (d > (exp.length >= 7 ? 4 : 3)) return null; // too far: noise
    // only long-vowel letters (ا و ي) differ: the writing is not the same
    // (levels 1-2: a long-vowel letter the recogniser spells differently, like
    // ذالك for ذلك, is the same word read right: only level 3 is that exact)
    if (st == se) {
      return (kExactSpelling && settings.coachLevel >= 3) ? bad : null;
    }
    // 2. letters only, no long vowels, is a real word of the Quran
    final v = _QuranIndex.vocab ?? _surahVocab(true);
    if (st.isNotEmpty && v.contains(st)) return bad;
    // 3. the same word with ONE other consonant
    final sub = _mixSlip(t, exp, any: kAnyLetterGuard);
    if (sub != null) {
      if (_mixable(sub[0], sub[1])) _doubtG = g; // the recogniser's usual mix-up
      return 'پیتی «${sub[0]}» وەک «${sub[1]}» بیستراوە';
    }
    // 4. the same word with ONE consonant added or left out
    // (levels 1-2: the recogniser often cuts the END of a word, ويقم for
    // ويقيمون: that is not a misread)
    if (settings.coachLevel <= 2 &&
        st.length >= 2 &&
        st.length < se.length &&
        se.startsWith(st)) {
      return null;
    }
    if (se.length >= 3 && st.length != se.length && _lev(st, se) == 1) {
      return st.length > se.length
          ? 'پیتێکی زیادە لە وشەی «${_wordText(ai, g)}» بیستراوە'
          : 'پیتێک لە وشەی «${_wordText(ai, g)}» کەم بیستراوە';
    }
    // 5. a near word: two consonants differ (other letters, or one other and
    //    one added / left out) while the rest is the word itself
    if (kNearWordGuard && se.length >= 4 && st != se && _lev(st, se) <= 2) {
      return bad;
    }
    return null;
  }

  Set<String>? _svFull, _svSkel; // words of the open surah (fallback list)
  Object? _svFor;
  Set<String> _surahVocab(bool skeleton) {
    final al = _al;
    if (al == null) return <String>{};
    if (!identical(_svFor, al)) {
      _svFor = al;
      _svFull = {for (final w in al.words) w};
      _svSkel = {for (final w in al.words) w.replaceAll(_arMatres, '')};
    }
    return (skeleton ? _svSkel : _svFull)!;
  }

  /// Decide a held word now: the text arrived, the reader went on, or 0.6 s
  /// passed. It goes through the normal checks again (a misread word turns
  /// red); if the word still cannot be judged it is accepted as the engine said.
  void _resolvePending() {
    final pe = _pendEv;
    _pendTimer?.cancel();
    _pendEv = null;
    if (pe == null || !on || _correcting) return;
    _forceAccept = true;
    try {
      _onNeuralWordImpl(pe);
    } finally {
      _forceAccept = false;
    }
    _drainHold();
  }

  static const Set<String> _kMuqatta = {
    'الم', 'المص', 'الر', 'المر', 'كهيعص', 'طه', 'طسم', 'طس', 'يس', 'ص', 'حم',
    'عسق', 'ق', 'ن',
  };

  /// [g] is the opening word of an ayah that is made of disjoined letters.
  bool _isMuqatta(int ai, int g) {
    final al = _al;
    if (al == null || ai < 0 || ai >= _starts.length - 1) return false;
    if (g != _starts[ai] || g < 0 || g >= al.words.length) return false;
    final w = al.words[g].replaceAll(RegExp(r'[^\u0621-\u064A]'), '');
    return _kMuqatta.contains(w);
  }

  /// The expected ayah is known before a word is read, so the text that is
  /// heard is compared with it WHILE the reader speaks, not only when the
  /// engine reports a word: if the reader is at word [cursor] and the heard
  /// word there is a near variant of it (another letter, a letter more or
  /// less, another real word), he is stopped at once, even if the engine gives
  /// no result for this word. A word that is still being said must show the
  /// same wrong text for 0.4 s first (a half-heard word changes).
  void _lockScan() {
    if (!kAyahLock || !on || !_neural || _correcting || _pendEv != null) return;
    final al = _al;
    if (al == null || !_anchored || _trCount == 0) return;
    if (DateTime.now().isBefore(_unmuteAt)) return;
    final g = al.cursor;
    if (g < 0 || g >= al.words.length || g >= _wayah.length) return;
    final ai = _wayah[g];
    if (_isMuqatta(ai, g)) return; // letters read by name: not compared
    final lk = _lockCheck(ai, g);
    if (lk >= 0 || !_lockNear) {
      _scanG = -1; // fine, not heard yet, or too unlike to be a sure misread
      return;
    }
    final now = DateTime.now();
    if (_scanG != g || _scanTok != _lockTok) {
      _scanG = g;
      _scanTok = _lockTok;
      _scanSince = now;
    }
    if (_lockLast && now.difference(_scanSince).inMilliseconds < 400) {
      _scanTimer?.cancel();
      _scanTimer = Timer(const Duration(milliseconds: 450), _lockScan);
      return;
    }
    _scanG = -1;
    _holdQ.clear();
    _flagNeural(ai, g, true, _lockWhy, g - _starts[ai] + 1);
    _badSigns.remove(g);
  }

  /// Results that waited behind a held word are handled now, in order.
  void _drainHold() {
    while (_holdQ.isNotEmpty && _pendEv == null && on && !_correcting) {
      final e = _holdQ.removeAt(0);
      _onNeuralWordImpl(e);
    }
    if (_correcting || !on) _holdQ.clear();
  }

  /// Is the word at [g] really what the recogniser heard there?
  /// 1 = yes, letter for letter (or the same sound written another way);
  /// -1 = no (the reason is in [_lockWhy]); 0 = not heard yet / cannot tell.
  int _lockCheck(int ai, int g) {
    final r = _lockRaw(ai, g);
    if (r == 1 || !kPhoneticLayer) return r;
    // one chain for a joined reading (wasl, al- + sun letter): only when the
    // heard word is NOT a near variant of this word (that is a misread)
    if ((r == 0 || !_lockNear) && _connectedSpan(ai, g, exact: true) >= 0) {
      return 1;
    }
    return r;
  }

  int _lockRaw(int ai, int g) {
    _lockWhy = '';
    _lockNear = false;
    _lockTok = '';
    _lockLast = false;
    final al = _al;
    if (al == null || g < 0 || g >= al.words.length) return 1;
    final exp = al.words[g];
    if (exp.length < 2) return 1; // one letter (و ب ف ل): text cannot tell
    // two-letter words (إن ما لا من في) are too short for the text to judge:
    // levels 1-2 leave them to the engine
    if (kShortWordsFree && settings.coachLevel <= 2 && exp.length <= 2) return 1;
    if (_dbgTr.trim().isEmpty) {
      judgeText.value = '«$exp» ⇐ (هێشتا دەق نییە)';
      return 0;
    }
    // strict check on the connected letter chain: a changed prefix letter
    // (يعلمون <- تعلمون) or one other consonant. Runs before the word-by-word
    // text check, which cannot tell the words apart when the recogniser joins them.
    final cj = _chainJudge(ai, g);
    if (cj != null) {
      _lockWhy = cj;
      _lockNear = true; // a sure misread: the joined-reading rescue must not clear it
      _lockTok = cj;
      _lockLast = true; // must stay the same for 0.4 s before the reader is stopped
      judgeText.value = '«$exp» ⇐ $cj';
      return -1;
    }
    final raw = <String>[];
    final toks = <String>[];
    for (final t in _dbgTr.split(RegExp(r'\s+'))) {
      final n = _deElong(_arNorm(t));
      if (n.isEmpty) continue;
      raw.add(t);
      toks.add(n);
    }
    if (toks.isEmpty) return 0;
    // heard words lined up IN ORDER with the expected words around [g]
    final nT = toks.length > 8 ? 8 : toks.length;
    final t0 = toks.length - nT;
    final lo = g - 5 < 0 ? 0 : g - 5;
    final hi = g + 4 >= al.words.length ? al.words.length - 1 : g + 4;
    final nW = hi - lo + 1;
    final dp = List.generate(nT + 1, (_) => List<int>.filled(nW + 1, 0));
    final how = List.generate(nT + 1, (_) => List<int>.filled(nW + 1, 0));
    for (var i = 1; i <= nT; i++) {
      dp[i][0] = dp[i - 1][0] + 2 * toks[t0 + i - 1].length;
      how[i][0] = 2;
    }
    for (var i = 1; i <= nT; i++) {
      final t = toks[t0 + i - 1];
      for (var j = 1; j <= nW; j++) {
        final w = al.words[lo + j - 1];
        var best = dp[i - 1][j - 1] + 2 * _lev(t, w);
        var h = 1;
        final skipHeard = dp[i - 1][j] + 2 * t.length;
        if (skipHeard < best) {
          best = skipHeard;
          h = 2;
        }
        final skipWord = dp[i][j - 1] + w.length;
        if (skipWord < best) {
          best = skipWord;
          h = 3;
        }
        dp[i][j] = best;
        how[i][j] = h;
      }
    }
    var bj = 0;
    for (var j = 1; j <= nW; j++) {
      if (dp[nT][j] < dp[nT][bj]) bj = j;
    }
    var i = nT, j = bj;
    var tokAtG = -1;
    final lined = List<int>.filled(nT, -1); // expected word of each heard word
    while (i > 0) {
      final h = j == 0 ? 2 : how[i][j];
      if (h == 1) {
        lined[i - 1] = lo + j - 1;
        if (lo + j - 1 == g) tokAtG = t0 + i - 1;
        i--;
        j--;
      } else if (h == 2) {
        i--;
      } else {
        j--;
      }
    }
    if (tokAtG < 0) {
      judgeText.value = '«$exp» ⇐ ؟ (هێشتا نەبیستراوە)';
      return 0;
    }
    final t = toks[tokAtG];
    judgeText.value = '«$exp» ⇐ «$t»';
    _lockTok = t;
    _lockLast = tokAtG == toks.length - 1;
    final nx = g + 1 < al.words.length ? al.words[g + 1] : '';
    final st = t.replaceAll(_arMatres, '');
    final se = exp.replaceAll(_arMatres, '');
    var same = t == exp || (kPhoneticLayer && QuranPhonetics.sameSpelling(t, exp, 2.0));
    // last letter changed by the next word (idgham / iqlab)
    if (!same &&
        nx.isNotEmpty &&
        'برلمنوي'.contains(nx[0]) &&
        st.isNotEmpty &&
        st.length == se.length &&
        st.substring(0, st.length - 1) == se.substring(0, se.length - 1)) {
      same = true;
    }
    // levels 1-2: only a long-vowel letter (ا و ي) differs, and what was heard is
    // not ANOTHER real Quran word (قال / قل): same word, just spelled differently
    if (!same &&
        settings.coachLevel <= 2 &&
        st.length >= 2 &&
        st == se &&
        !(_QuranIndex.vocabFull ?? _surahVocab(false)).contains(t)) {
      same = true;
    }
    if (same) return 1;
    // the last heard word may still be being said
    if (tokAtG == toks.length - 1 && exp.startsWith(t)) return 0;
    _lockNear = _lev(t, exp) * 2 <= exp.length + 1;
    final why = _misreadOf(ai, g);
    _judgeUnknown = false;
    // levels 1-2: a heard text that is only garbled (extra / missing letters, a
    // stretched madd written as noise: ذالكلك for ذلك) and is NOT a known misread
    // (another real word, one other letter ...) does not count against the
    // reader: the engine confirmed the word, so it stands. Level 3 stays exact.
    if (why == null && settings.coachLevel <= 2) return 1;
    _lockWhy = why ??
        'وشەی «${raw[tokAtG]}» بیستراوە، بەڵام دەبێت «${_wordText(ai, g)}» بێت';
    return -1;
  }

  /// A new transcript came: if the held word is in it now, decide at once.
  void _tryPending() {
    if (_pendEv == null || _pendG < 0) return;
    if (kAyahLock) {
      if (_lockCheck(_pendAi, _pendG) != 0) _resolvePending();
      return;
    }
    final why = _misreadOf(_pendAi, _pendG);
    if (why != null || !_judgeUnknown) _resolvePending();
  }

  /// The engine can confirm a word before the transcript has the word in it.
  /// For a moment after each accepted word (easy / balanced) every new
  /// transcript is checked again; a misread word then turns red like any other.
  void _reverify() {
    final g = _verG;
    final al = _al;
    if (g < 0 || al == null || _correcting || !kLetterMixGuard || !on) return;
    if (g >= _wayah.length ||
        DateTime.now().difference(_verAt).inMilliseconds > 4000 ||
        al.st[g] != 1) {
      _verG = -1;
      return;
    }
    final ai = _wayah[g];
    if (al.cursor > g + 2) {
      // The reader is already some words further on (fast reading). Only the sure
      // "another real word" check may still speak, and it does not wait: the word
      // before and the word after were both heard exactly.
      if (!kForeignWordGuard || al.cursor > g + 5) {
        _verG = -1;
        return;
      }
      final fw = _foreignWord(ai, g);
      if (fw != null) {
        _verWhy = '';
        _verG = -1;
        _flagNeural(ai, g, true, fw, g - _starts[ai] + 1);
        _badSigns.remove(g);
        return;
      }
      _verTimer?.cancel();
      _verTimer = Timer(const Duration(milliseconds: 400), _reverify);
      return;
    }
    // PROOF: the word is in the transcript, letter for letter. A word that was
    // read right stays green for good: a later garbled transcript must not
    // turn it red again.
    if (_prefixSlip(g) == null &&
        _chainJudge(ai, g) == null &&
        _connectedSpan(ai, g, exact: true) >= 0) {
      _verG = -1;
      _verWhy = '';
      return;
    }
    final why = _misreadOf(ai, g) ?? _chainJudge(ai, g);
    if (why == null) {
      _verWhy = '';
      return; // keep watching until the moment is over
    }
    // one bad transcript is not enough (a recogniser often writes a word wrong
    // once and right a moment later): the same verdict must stay for 0.5 s
    final now = DateTime.now();
    if (_verWhy != why) {
      _verWhy = why;
      _verWhyAt = now;
    }
    if (now.difference(_verWhyAt).inMilliseconds < 500) {
      _verTimer?.cancel();
      _verTimer = Timer(const Duration(milliseconds: 550), _reverify);
      return;
    }
    _verWhy = '';
    _verG = -1;
    _flagNeural(ai, g, true, why, g - _starts[ai] + 1);
    _badSigns.remove(g);
  }

  /// Last word index (inclusive) of a connected phrase around word [g] that the
  /// recogniser's text confirms, or -1. Smallest phrases first; each contains
  /// [g], stays inside the ayah, and is long enough to prove something.
  int _connectedSpan(int ai, int g, {bool exact = false}) {
    if (!kPhoneticLayer || ai < 0 || ai + 1 >= _starts.length) return -1;
    final heard = _heardSkelOf(_dbgTr);
    if (heard.length < 4) return -1;
    final a0 = _starts[ai];
    final a1 = _starts[ai + 1] - 1;
    for (var size = 1; size <= 5; size++) {
      for (var lo = g - size + 1; lo <= g; lo++) {
        final hi = lo + size - 1;
        if (lo < a0 || hi > a1 || hi >= _phon.length) continue;
        final ws = _phon.sublist(lo, hi + 1);
        // spelled as pronounced: wasl alef dropped, lam of al- merged
        final joined = _connSkel(
            QuranPhonetics.chain(ws, sounded: false, startOfUtterance: lo == a0));
        // plain letters, in case the recogniser writes al- unmerged
        final plain = _connSkel(ws.map((p) => p.ortho).join());
        final lv = exact ? 3 : settings.coachLevel;
        if (_connTail(heard, joined, lv, size) ||
            _connTail(heard, plain, lv, size)) {
          return hi;
        }
      }
    }
    return -1;
  }

  /// [cand] is at the END of the transcript (it was said just now). Searching
  /// the whole transcript let an earlier copy of the same word, or letters
  /// across a word boundary, prove a misread word right. A single word is
  /// matched exactly (no first-letter slack).
  bool _connTail(String heard, String cand, int lv, int size) {
    if (cand.isEmpty) return false;
    final keep = cand.length + 8;
    final h = heard.length > keep ? heard.substring(heard.length - keep) : heard;
    return _connContains(h, cand, size == 1 ? 3 : lv);
  }

  /// The connected phrase g..hi was read correctly: green, move on.
  void _acceptConnected(int g, int hi) {
    final al = _al;
    if (al == null) return;
    // A phrase accepted as one piece must not hide a word said wrongly (يؤمنون said as
    // آمنوا, على said as عليهم): the two sure checks look at every word of it first.
    if (kForeignWordGuard) {
      for (var k = g; k <= hi && k < al.words.length && k < _wayah.length; k++) {
        final why = _prefixSlip(k) ??
            _foreignWord(_wayah[k], k) ??
            _alignJudge(_wayah[k], k, false);
        if (why == null) continue;
        for (var j = g; j < k; j++) {
          al.st[j] = 1;
          _wordFails.remove(j);
          _badLetters.remove(j);
          _badSigns.remove(j);
          _clearGuideAt(j);
        }
        if (al.cursor < k) al.cursor = k;
        al.rev++;
        _flagNeural(_wayah[k], k, true, why, k - _starts[_wayah[k]] + 1);
        return;
      }
    }
    for (var k = g; k <= hi && k < al.words.length; k++) {
      al.st[k] = 1;
      _wordFails.remove(k);
      _badLetters.remove(k);
      _badSigns.remove(k);
      _clearGuideAt(k);
    }
    if (hi + 1 > al.cursor) al.cursor = hi + 1;
    al.rev++;
    _ctxDoneCheck();
    _stall?.cancel();
    _lastGreenAt = DateTime.now();
    if (al.cursor >= al.words.length) {
      stop(msg: _doneMsg);
      return;
    }
    _prefetchAhead();
    notifyListeners();
  }

  /// Teacher-style correction: the previous word and the wrong word are said
  /// connected at once. The window never grows backwards: a word the reader
  /// already got right is not judged or re-flagged again.
  Future<void> _correctNeural(
      int ai, int g, bool wrongWord, String detail, int pos) async {
    final al = _al;
    if (al == null) return;
    final ayah = _ayahs[ai];
    final bad = _wordText(ai, g);
    // a verdict that rests on a letter the recogniser often mishears (غ / خ,
    // ح / ه, س / ص ...): asked once; if it comes again the word passes as read
    if (_doubtG == g && (_wordFails[g] ?? 0) >= 1) {
      _passWord(g);
      return;
    }
    // levels 1-2: corrected twice and still not right -> count it and go on
    if (settings.coachLevel <= 2 && (_wordFails[g] ?? 0) >= kEasyCorrections) {
      _passWord(g);
      return;
    }
    if ((_wordFails[g] ?? 0) >= (kMustCorrect ? kHardCapFails : _maxFails)) {
      // corrected often enough: stop blocking, mark it and carry on
      _wordFails.remove(g);
      _ctxLo = _ctxHi = _ctxG = -1;
      al.st[g] = 4;
      al.cursor = g + 1;
      al.rev++;
      if (al.cursor >= al.words.length) {
        stop(msg: _doneMsg);
        return;
      }
      _set(CoachState.listening,
          'بەردەوام بە - وشەی «$bad» دواتر دووبارە بکەرەوە');
      return;
    }
    // live tracking is paused (_correcting) and the microphone is not fed
    _correcting = true;
    _corrArmed = false;
    _holdQ.clear();
    _pendEv = null;
    _pendFor = null;
    _pendTimer?.cancel();
    final fails = (_wordFails[g] ?? 0) + 1;
    _wordFails[g] = fails;
    // Contextual error window: ONLY the previous word and the wrong word (kept
    // inside the ayah). The previous word is just the connecting word (it was
    // already right and is never judged again); the teacher says exactly this
    // phrase, connected, and the reader says it again from its first word.
    // after the normal attempts the teacher drills ONLY the wrong word
    final drill = kMustCorrect && fails > _maxFails;
    final lo = drill ? g : (g - 1 < _starts[ai] ? _starts[ai] : g - 1);
    final hi = g;
    _ctxLo = lo;
    _ctxHi = hi;
    _ctxG = g;
    for (var k = lo; k <= hi; k++) {
      if (k != g) al.st[k] = 0; // neighbours are shown as guidance until re-read
    }
    var before = 0;
    var through = 0;
    var total = 0;
    for (var k = _starts[ai]; k < _starts[ai + 1]; k++) {
      final n = al.words[k].length + 1;
      total += n;
      if (k < lo) before += n;
      if (k <= hi) through += n;
    }
    final from = total > 0 ? before / total : 0.0;
    final to = total > 0 ? through / total : 0.0;
    al.cursor = lo; // _resyncTracker puts the engine back on this word
    al.rev++;
    heardText.value = '';
    final phrase = _ctxPhrase();
    _notes[g] = _WordNote(
      wrongWord
          ? 'هەڵە لە وشەی «$bad»${detail.isEmpty ? '' : ' - $detail'}'
          : 'هەڵەی تەجوید لە وشەی «$bad»${detail.isEmpty ? '' : ' ($detail)'}',
      teacherTip,
      teacherSeverity,
      guideLessonId,
      guideLabel,
    );
    _set(
      CoachState.correcting,
      wrongWord
          ? 'هەڵە لە وشەی «$bad»${detail.isEmpty ? '' : ' - $detail'} - گوێبگرە: «$phrase»'
          : 'هەڵەی تەجوید لە وشەی «$bad»${detail.isEmpty ? '' : ' ($detail)'} - گوێبگرە: «$phrase»',
    );
    _safety?.cancel();
    _safety = Timer(const Duration(seconds: 6), _endCorrection); // never a long dead wait
    // always the connected ayah recording (never isolated word clips, which
    // sound chopped: "bismi ... Allah"), only the 3-word slice
    final f = audio.playCorrection(surah, ayah.n, from: from, to: to);
    _corrArmed = true;
    await f;
    if (_correcting && audio.corrMs > 0) {
      _safety?.cancel();
      _safety = Timer(Duration(milliseconds: audio.corrMs), _endCorrection);
    }
  }

  // ---------- correction ----------
  /// Letters of word [g] that are never pronounced (lam of al- before a sun
  /// letter): they must not be reported as "not heard".
  Set<int>? _silentOf(int g, String expected) {
    if (!kPhoneticLayer || g < 0 || g >= _phon.length) return null;
    final p = _phon[g];
    return (p.ortho == expected && p.silent.isNotEmpty) ? p.silent : null;
  }

  Future<void> _correct(AlignEvent ev) async {
    final al = _al;
    if (al == null) return;
    final ai = _wayah[ev.g];
    final ayah = _ayahs[ai];
    final bad = _wordText(ai, ev.g);
    _correcting = true;
    _corrArmed = false;
    _restart?.cancel();
    _idle?.cancel();
    // which letters were wrong (shown in red inside the word)
    var detail = '';
    if (!ev.skipped && ev.heard.isNotEmpty && ev.expected.isNotEmpty) {
      final ld =
          _letterDiff(ev.heard, ev.expected, _silentOf(ev.g, ev.expected));
      if (ld.bad.isNotEmpty) _badLetters[ev.g] = ld.bad;
      if (ld.notes.isNotEmpty) detail = ' (${ld.notes.take(2).join(' • ')})';
      if (ld.bad.isNotEmpty) {
        final tip = TajweedExplainer.letterTipAt(ev.expected, ld.bad.first);
        if (tip.isNotEmpty) detail = '$detail - $tip';
      }
    }
    // a wrong letter is a makhraj mistake (lesson 17); a skipped word has none
    final lb = _badLetters[ev.g];
    _setGuideId(lb != null && lb.isNotEmpty ? 17 : 0, ev.g);
    _teacherJudge(null, true, bad, ev.g);
    // normal levels: repeat the whole ayah. letter-by-letter level: repeat
    // only from two words before the mistake, and play the audio from there.
    final letterMode = settings.coachLevel >= 3;
    var resume = _starts[ai];
    var from = 0.0;
    if (letterMode) {
      resume = ev.g - 2 < _starts[ai] ? _starts[ai] : ev.g - 2;
      var before = 0;
      var total = 0;
      for (var k = _starts[ai]; k < _starts[ai + 1]; k++) {
        final w = al.words[k].length + 1;
        total += w;
        if (k < resume) before += w;
      }
      if (total > 0) from = before / total;
    }
    al.rewindTo(resume, _starts[ai + 1]);
    _wasLocked = true;
    heardText.value = '';
    _notes[ev.g] = _WordNote(
      ev.skipped
          ? 'وشەیەک بەجێماوە لە ئایەتی ${ayah.n}'
          : 'هەڵە لە وشەی «$bad»$detail - ئایەتی ${ayah.n}',
      teacherTip,
      teacherSeverity,
      guideLessonId,
      guideLabel,
    );
    _set(
      CoachState.correcting,
      ev.skipped
          ? 'وشەیەک بەجێماوە لە ئایەتی ${ayah.n}. گوێبگرە و دووبارە بکەرەوە'
          : 'هەڵە لە وشەی «$bad»$detail - ئایەتی ${ayah.n}. گوێبگرە و دووبارە بکەرەوە',
    );
    try {
      await _stt.cancel();
    } catch (_) {}
    if (!on || !_correcting) return;
    _safety?.cancel();
    _safety = Timer(const Duration(seconds: 40), _endCorrection);
    final f = audio.playCorrection(surah, ayah.n, from: from);
    _corrArmed = true; // playCorrection has already registered the new ayah
    await f;
  }

  Future<void> _endCorrection() async {
    if (!_correcting) return;
    _correcting = false;
    _corrArmed = false;
    _safety?.cancel();
    if (audio.surah != 0) await audio.stop();
    if (!on) return;
    _selfAudioUntil = DateTime.now().add(const Duration(seconds: 2));
    if (_neural) {
      // Android reports our own teacher audio as "focus lost": take the focus
      // back. During a real call this is refused: wait for the call instead.
      if (!await _reclaimFocus()) {
        if (on) await _pauseForInterruption();
        return;
      }
      if (!on) return;
      _resyncTracker();
      // The reader sees at once that it is their turn (no silent screen while
      // the microphone is re-opened); the engine is live a moment later.
      final sw = Stopwatch()..start();
      final ph0 = _ctxLo >= 0 ? _ctxPhrase() : '';
      if (ph0.isNotEmpty) {
        _set(
            CoachState.listening,
            _voiceMissing
                ? 'دەنگی مامۆستا بێ ئینتەرنێت بەردەست نییە. ${teacherTip.isEmpty ? '' : '$teacherTip '}خۆت بیخوێنەوە: «$ph0»'
                : 'ئامادەبە: «$ph0»');
      }
      _voiceMissing = false;
      // The microphone stayed open (its input was only muted while the teacher
      // spoke), so listening starts at once. It is closed and opened again only
      // when it stopped delivering audio.
      final alive = _nMic != null &&
          DateTime.now().difference(_lastChunkAt) <
              const Duration(milliseconds: 700);
      if (alive) {
        _unmuteAt = DateTime.now().add(const Duration(milliseconds: 150));
        // the stream can die right at the end of the teacher's audio: check
        Timer(const Duration(milliseconds: 900), () {
          if (!on || !_neural || _correcting || _interrupted) return;
          if (DateTime.now().difference(_lastChunkAt) >
              const Duration(milliseconds: 600)) {
            _restartMic();
          }
        });
      } else {
        final ok = await _restartMic();
        if (!on) return;
        if (!ok) {
          // never leave a dead microphone behind a "listening" status: wait
          // and try again by itself
          await _pauseForInterruption(
              msg: 'مایکرۆفۆن ئامادە نەبوو - خۆی دووبارە هەوڵ دەداتەوە...');
          return;
        }
        _unmuteAt = DateTime.now();
      }
      _dbgEv = '$_dbgEv [⏱ ${sw.elapsedMilliseconds}ms]'; // mic re-open time
      heardText.value = '$_dbgEv  $_dbgTr';
      // diagnostics: 2 s later show whether audio reaches the engine
      final c0 = _micChunks;
      final f0 = _fed;
      Timer(const Duration(seconds: 2), () {
        if (!on || !_neural) return;
        _dbgEv = '${_dbgEv.split(' [مایک').first} [مایک +${_micChunks - c0} / نێردرا +${_fed - f0}]';
        heardText.value = '$_dbgEv  $_dbgTr';
      });
      _prefetchAhead();
      // If the engine gives no word after the correction, the word is NOT
      // skipped (see _onStall): the reader is asked again and the engine is
      // re-synced. Engine results still win when they come.
      _stall?.cancel();
      _stallN = 0;
      final pin = _al?.cursor ?? -1;
      _stall = Timer(const Duration(seconds: 5), () => _onStall(pin));
      final ph = _ctxLo >= 0 ? _ctxPhrase() : '';
      final w = _cursorWord();
      _set(
          CoachState.listening,
          ph.isNotEmpty
              ? 'ئێستا ئەم دەستەواژەیە دووبارە بکەرەوە: «$ph»'
              : (w.isNotEmpty
                  ? 'ئامادەبە، لە وشەی «$w» دەست پێبکەوە...'
                  : 'گوێم لێتە'));
      return;
    }
    final cw = settings.coachLevel >= 3 ? _cursorWord() : '';
    _set(
        CoachState.paused,
        cw.isNotEmpty
            ? 'ئامادەبە، لە وشەی «$cw» دەست پێبکەوە...'
            : 'ئامادەبە، ئایەتی $cursorAyah دووبارە بکەرەوە...');
    _scheduleRestart(const Duration(milliseconds: 700));
  }

  /// The engine gave no word after a correction. A pause is NOT a correction:
  /// the word is never skipped because the reader hesitates. The transcript is
  /// looked at once; otherwise the reader is asked again (and the engine is
  /// re-synced while he is silent). Only a long dead end, where he IS speaking
  /// but the engine matches nothing, lets the word pass.
  void _onStall(int pin) {
    final a = _al;
    if (!on || _correcting || a == null || a.cursor != pin) return;
    if (pin + 1 >= a.words.length) return;
    if (kMustCorrect) {
      final ai = pin < _wayah.length ? _wayah[pin] : -1;
      if (ai >= 0) {
        final hi = _connectedSpan(ai, pin);
        if (hi >= 0) {
          _acceptConnected(pin, hi);
          return;
        }
      }
      final now = DateTime.now();
      final speaking = now.difference(voiceAt) < const Duration(seconds: 6);
      if (speaking) _stallN++;
      if (_stallN < 4) {
        if (!speaking) _resyncTracker();
        final ph = _ctxLo >= 0 ? _ctxPhrase() : _cursorWord();
        _set(CoachState.listening,
            ph.isEmpty ? 'گوێم لێتە - بەردەوام بخوێنە' : 'ئێستا بیخوێنەوە: «$ph»');
        _stall = Timer(const Duration(seconds: 5), () => _onStall(pin));
        return;
      }
    }
    _wordFails.remove(pin);
    _ctxLo = _ctxHi = _ctxG = -1;
    a.cursor = pin + 1;
    a.rev++;
    _prefetchAhead();
    _set(CoachState.listening, 'گوێم لێتە - بەردەوام بخوێنە');
  }

  void _onAudio() {
    if (!on) return;
    if (_correcting) {
      if (_corrArmed && (audio.surah == 0 || audio.error)) {
        if (audio.error) _voiceMissing = true; // no network and not downloaded
        _endCorrection();
      }
      return;
    }
    if (_neural) return;
    if (audio.playing) {
      if (state == CoachState.listening) {
        _restart?.cancel();
        _set(CoachState.paused, 'گوێگرتن ڕاگیراوە تا دەنگەکە دەوەستێت');
        _stt.cancel();
      }
    } else if (state == CoachState.paused) {
      _scheduleRestart(const Duration(milliseconds: 500));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (on && s == AppLifecycleState.paused && state != CoachState.starting) {
      // Android takes the microphone away in the background: stop cleanly
      // (the position is saved) and carry on from there when the app is back.
      _resumeAfterBg = true;
      stop(msg: 'گوێگرتن وەستا. کە گەڕایتەوە، لە هەمان شوێن بەردەوام دەبێت.');
    } else if (s == AppLifecycleState.resumed && _resumeAfterBg && !on) {
      _resumeAfterBg = false;
      final ay = _lastAyahs;
      final sn = surah;
      if (ay != null && sn > 0) start(sn, ay); // free session, no forced position
    }
  }
}

final RecitationCoach coach = RecitationCoach();

// ---------- UI: toggle (next to the Settings icon) ----------
class _CoachToggle extends StatelessWidget {
  final VoidCallback onTurnOn;
  const _CoachToggle({required this.onTurnOn});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: coach,
      builder: (context, _) {
        final sw = Tooltip(
          message: 'ڕاستکردنەوەی خوێندنەوە بە دەنگ',
          child: SizedBox(
            width: 50,
            child: FittedBox(
              child: Switch(
                value: coach.on,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (v) {
                  if (v) {
                    onTurnOn();
                  } else {
                    coach.stop();
                  }
                },
                thumbIcon: WidgetStateProperty.resolveWith<Icon?>(
                  (states) => states.contains(WidgetState.selected)
                      ? const Icon(Icons.mic, size: 16, color: Colors.white)
                      : const Icon(Icons.mic_off, size: 16, color: Color(0xFF6B6A5E)),
                ),
                thumbColor: WidgetStateProperty.resolveWith<Color?>(
                  (states) => states.contains(WidgetState.selected)
                      ? _green
                      : Colors.white,
                ),
                trackColor: WidgetStateProperty.resolveWith<Color?>(
                  (states) => states.contains(WidgetState.selected)
                      ? _gold
                      : const Color(0x66FFFFFF),
                ),
                trackOutlineColor:
                    const WidgetStatePropertyAll<Color>(Colors.transparent),
              ),
            ),
          ),
        );
        // live sound bars next to the switch while the microphone is on
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (coach.on) const _MicWave(),
            sw,
          ],
        );
      },
    );
  }
}

/// Small equaliser next to the mic switch: the bars follow the real
/// microphone level, so the reader sees that the app is hearing the voice.
/// Quiet = slow breathing dots, voice = bars dancing with the loudness.
class _MicWave extends StatefulWidget {
  const _MicWave();

  @override
  State<_MicWave> createState() => _MicWaveState();
}

class _MicWaveState extends State<_MicWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat();
  double _sm = 0; // smoothed level

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final now = DateTime.now();
        var target = 0.0;
        if (coach.state == CoachState.listening) {
          if (now.difference(coach.micLevelAt).inMilliseconds < 600) {
            target = coach.micLevel.value;
          }
          if (now.difference(coach.voiceAt).inMilliseconds < 1500 &&
              target < 0.45) {
            target = 0.45; // the engine hears words: surely voice
          }
        }
        _sm += (target - _sm) * 0.35;
        final voiced = _sm > 0.12;
        final t = _c.value;
        const n = 5;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: SizedBox(
            width: 28,
            height: 26,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var i = 0; i < n; i++)
                  Container(
                    width: 3.5,
                    height: voiced
                        ? 4 +
                            20 *
                                _sm.clamp(0.0, 1.0) *
                                (0.35 +
                                    0.65 *
                                        (0.5 +
                                            0.5 *
                                                math.sin(
                                                    2 * math.pi * (t * 2 + i * 0.23))))
                        : 4 + 2.5 * (0.5 + 0.5 * math.sin(2 * math.pi * (t + i * 0.2))),
                    margin: const EdgeInsets.symmetric(horizontal: 1.2),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      color: voiced
                          ? const Color(0xFFFFE08A)
                          : Colors.white.withAlpha(150),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---------- UI: status panel above the player bar ----------
class _CoachPanel extends StatelessWidget {
  const _CoachPanel();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([coach, audio]),
      builder: (context, _) {
        if (!coach.on) return const SizedBox.shrink();
        final st = coach.state;
        final rv = coach.review; // a tapped red word: its note again
        final bad = rv != null || st == CoachState.correcting;
        final minor =
            bad && (rv != null ? rv.severity : coach.teacherSeverity) == 1;
        final shownMsg = rv?.message ?? coach.message;
        final shownTip = rv != null ? rv.tip : coach.teacherTip;
        final shownLesson = rv != null ? rv.lessonId : coach.guideLessonId;
        final shownLabel = rv != null ? rv.lessonLabel : coach.guideLabel;
        final accent = bad
            ? (minor ? const Color(0xFFF9A825) : const Color(0xFFD32F2F))
            : _green;
        // dark amber for the text (yellow is unreadable on a light card)
        final textAccent = minor ? const Color(0xFF9A6700) : accent;
        return Material(
          color: _cardColor(context),
          child: SafeArea(
            top: false,
            bottom: audio.surah == 0,
            child: Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: accent, width: 2)),
              ),
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
              child: Row(
                children: [
                  // long-press: show / hide the performance numbers
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onLongPress: perf.toggleHud,
                    child: _MicDot(
                      active: st == CoachState.listening,
                      color: accent,
                      icon: rv != null
                          ? Icons.info_outline
                          : bad
                          ? Icons.volume_up
                          : (st == CoachState.paused ? Icons.mic_off : Icons.mic),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          shownMsg,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            color: bad ? textAccent : _inkColor(context),
                          ),
                        ),
                        if (!bad && st == CoachState.listening)
                          Builder(builder: (context) {
                            final nw = coach.nextWordLabel;
                            if (nw.isEmpty) return const SizedBox.shrink();
                            return Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text.rich(
                                TextSpan(children: [
                                  TextSpan(
                                    text: 'ئامادەم، وشەی داهاتوو: ',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: _mutedColor(context),
                                    ),
                                  ),
                                  TextSpan(
                                    text: nw,
                                    style: TextStyle(
                                      fontSize: 19,
                                      height: 1.5,
                                      color: _gold,
                                      fontFamily: _quranFont,
                                      fontFamilyFallback: _arFonts,
                                    ),
                                  ),
                                ]),
                                textDirection: TextDirection.rtl,
                              ),
                            );
                          }),
                        if (kShowHeard)
                          ValueListenableBuilder<String>(
                            valueListenable: coach.heardText,
                            builder: (context, h, _) =>
                                ValueListenableBuilder<String>(
                              valueListenable: coach.judgeText,
                              builder: (context, j, _) => Text(
                                'بیستراو: $h\nبەراورد: $j',
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.3,
                                  color: _mutedColor(context),
                                ),
                              ),
                            ),
                          ),
                        if (kShowHeard)
                          ValueListenableBuilder<String>(
                            valueListenable: coach.greenText,
                            builder: (context, gt, _) => gt.isEmpty
                                ? const SizedBox.shrink()
                                : Text(
                                    gt,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      height: 1.3,
                                      color: _mutedColor(context),
                                    ),
                                  ),
                          ),
                        if (bad && shownTip.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              shownTip,
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                color: _mutedColor(context),
                              ),
                            ),
                          ),
                        if (shownLesson != 0)
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 30),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              alignment: AlignmentDirectional.centerStart,
                              foregroundColor: _green,
                            ),
                            icon: const Icon(Icons.menu_book, size: 18),
                            label: Text(
                              'وانەی $shownLesson ببینەوە: $shownLabel',
                              style: const TextStyle(
                                  fontSize: 13.5, fontWeight: FontWeight.bold),
                            ),
                            onPressed: () {
                              final id = shownLesson;
                              final nav = Navigator.of(context);
                              // the microphone is closed while the lesson is open
                              coach.stop(
                                  msg:
                                      'گوێگرتن وەستا بۆ پێداچوونەوەی وانە. دووبارە دەستی پێبکەرەوە.');
                              nav.push(MaterialPageRoute<void>(
                                  builder: (_) =>
                                      TajweedLessonsScreen(initialLessonId: id)));
                            },
                          ),
                        ValueListenableBuilder<String>(
                          valueListenable: perf.hud,
                          builder: (context, v, _) => v.isEmpty
                              ? const SizedBox.shrink()
                              : Text(
                                  v,
                                  maxLines: 4,
                                  softWrap: false,
                                  overflow: TextOverflow.clip,
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.25,
                                    fontFamily: 'monospace',
                                    color: _mutedColor(context),
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MicDot extends StatefulWidget {
  final bool active;
  final Color color;
  final IconData icon;
  const _MicDot({required this.active, required this.color, required this.icon});

  @override
  State<_MicDot> createState() => _MicDotState();
}

class _MicDotState extends State<_MicDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_MicDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.active) {
      if (!_c.isAnimating) _c.repeat(reverse: true);
    } else {
      _c.stop();
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final t = _c.value;
        return Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.color,
            boxShadow: widget.active
                ? [
                    BoxShadow(
                      color: const Color(0x661E7A3E),
                      blurRadius: 4 + 8 * t,
                      spreadRadius: 1 + 4 * t,
                    ),
                  ]
                : const [],
          ),
          child: Icon(widget.icon, color: Colors.white, size: 22),
        );
      },
    );
  }
}

// ---------- UI: Arabic text of one ayah (coloured while the coach is on) ----------
// Rebuilds only when the fingerprint of ITS OWN words changes (see
// RecitationCoach.markSignature), not on every coach notification.
class _AyahArabic extends StatefulWidget {
  final Ayah a;
  final int surah;
  const _AyahArabic(this.a, this.surah);

  @override
  State<_AyahArabic> createState() => _AyahArabicState();
}

class _AyahArabicState extends State<_AyahArabic> {
  int _sig = 0;

  @override
  void initState() {
    super.initState();
    _sig = coach.markSignature(widget.surah, widget.a.n);
    coach.addListener(_onCoach);
  }

  @override
  void didUpdateWidget(_AyahArabic old) {
    super.didUpdateWidget(old);
    _sig = coach.markSignature(widget.surah, widget.a.n);
  }

  @override
  void dispose() {
    coach.removeListener(_onCoach);
    super.dispose();
  }

  void _onCoach() {
    if (!mounted) return;
    final s = coach.markSignature(widget.surah, widget.a.n);
    if (s == _sig) {
      perf.uiSkipped++;
      return;
    }
    _sig = s;
    perf.uiRebuilt++;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t0 = perf.now();
    final w = _content(context);
    perf.marksBuild.add(perf.now() - t0);
    return w;
  }

  Widget _content(BuildContext context) {
    final a = widget.a;
    final base = TextStyle(
      fontSize: settings.arabicSize,
      height: 2.0,
      color: _inkColor(context),
      fontFamily: _quranFont,
      fontFamilyFallback: _arFonts,
    );
    final m = coach.marksFor(widget.surah, a.n);
    if (m == null) {
      return Text(
        a.ar,
        textDirection: TextDirection.rtl,
        textAlign: TextAlign.start,
        style: base,
      );
    }
    final dark = _isDark(context);
    final okColor = dark ? const Color(0xFF6FD08C) : _green;
    final badColor = dark ? const Color(0xFFFF7B7B) : const Color(0xFFD32F2F);
    // every style is made once per build and shared by all words
    final ink = TextStyle(color: _inkColor(context));
    final okStyle = TextStyle(color: okColor);
    final badStyle =
        TextStyle(color: badColor, backgroundColor: const Color(0x33E53935));
    const curStyle =
        TextStyle(color: _gold, backgroundColor: Color(0x33D9A21B));
    // heard just now, the ayah lock is still checking it (light blue: no verdict yet)
    const liveStyle = TextStyle(backgroundColor: Color(0x3342A5F5));
    // tajweed slip (word right, rule wrong)
    const slipStyle =
        TextStyle(color: Color(0xFFEF8F00), backgroundColor: Color(0x44EF8F00));
    // guidance: the words around a mistake, to be read again
    final guideStyle = TextStyle(
      color: dark ? const Color(0xFF4DB6AC) : const Color(0xFF00796B),
      backgroundColor: const Color(0x2200897B),
    );
    final hot = TextStyle(color: badColor, fontWeight: FontWeight.bold);
    final hotLetter = TextStyle(
      color: badColor,
      fontWeight: FontWeight.bold,
      backgroundColor: const Color(0x66E53935),
    );
    // neighbouring words with the same style are joined into one run
    final spans = <TextSpan>[];
    final run = StringBuffer();
    TextStyle? runStyle;
    void flush() {
      if (run.isEmpty) return;
      spans.add(TextSpan(text: run.toString(), style: runStyle));
      run.clear();
    }

    for (var i = 0; i < m.tokens.length; i++) {
      final last = i == m.tokens.length - 1;
      final mark = m.marks[i];
      final wrong = m.letters[i];
      final sg = m.signs[i];
      if ((mark == 2 || mark == 4) && sg != null && sg.isNotEmpty) {
        // granular: only the faulty letter / sign is red
        flush();
        final cl = _clustersCached(m.tokens[i]);
        spans.add(TextSpan(children: [
          for (var p = 0; p < cl.length; p++)
            ..._signSpans(cl[p], p, sg, ink, hot, const Color(0x44E53935)),
          if (!last) const TextSpan(text: ' '),
        ]));
        continue;
      }
      if (mark == 2 && wrong != null && wrong.isNotEmpty) {
        flush();
        final cl = _clustersCached(m.tokens[i]);
        spans.add(TextSpan(children: [
          for (final c in cl)
            TextSpan(text: c.text, style: wrong.contains(c.idx) ? hotLetter : ink),
          if (!last) const TextSpan(text: ' '),
        ]));
        continue;
      }
      TextStyle? s;
      switch (mark) {
        case 1:
          s = okStyle;
          break;
        case 2:
          s = badStyle;
          break;
        case 3:
          s = curStyle;
          break;
        case 4:
          s = slipStyle;
          break;
        case 5:
          s = guideStyle;
          break;
        case 6:
          s = liveStyle;
          break;
      }
      if (run.isNotEmpty && !identical(s, runStyle)) flush();
      runStyle = s;
      run.write(m.tokens[i]);
      if (!last) run.write(' ');
    }
    flush();
    return Text.rich(
      TextSpan(style: base, children: spans),
      textDirection: TextDirection.rtl,
      textAlign: TextAlign.start,
    );
  }
}

// ============================================================
//  Mushaf pages: 604 pages like the printed Madani Mushaf.
//  Page starts and hizb starts come from Tanzil's quran-data.js
//  (pairs of surah, ayah; the last page entry is a sentinel).
// ============================================================
const List<int> _kPg = [
  1, 1, 2, 1, 2, 6, 2, 17, 2, 25, 2, 30, 2, 38, 2, 49, 2, 58, 2, 62,
  2, 70, 2, 77, 2, 84, 2, 89, 2, 94, 2, 102, 2, 106, 2, 113, 2, 120, 2, 127,
  2, 135, 2, 142, 2, 146, 2, 154, 2, 164, 2, 170, 2, 177, 2, 182, 2, 187, 2, 191,
  2, 197, 2, 203, 2, 211, 2, 216, 2, 220, 2, 225, 2, 231, 2, 234, 2, 238, 2, 246,
  2, 249, 2, 253, 2, 257, 2, 260, 2, 265, 2, 270, 2, 275, 2, 282, 2, 283, 3, 1,
  3, 10, 3, 16, 3, 23, 3, 30, 3, 38, 3, 46, 3, 53, 3, 62, 3, 71, 3, 78,
  3, 84, 3, 92, 3, 101, 3, 109, 3, 116, 3, 122, 3, 133, 3, 141, 3, 149, 3, 154,
  3, 158, 3, 166, 3, 174, 3, 181, 3, 187, 3, 195, 4, 1, 4, 7, 4, 12, 4, 15,
  4, 20, 4, 24, 4, 27, 4, 34, 4, 38, 4, 45, 4, 52, 4, 60, 4, 66, 4, 75,
  4, 80, 4, 87, 4, 92, 4, 95, 4, 102, 4, 106, 4, 114, 4, 122, 4, 128, 4, 135,
  4, 141, 4, 148, 4, 155, 4, 163, 4, 171, 4, 176, 5, 3, 5, 6, 5, 10, 5, 14,
  5, 18, 5, 24, 5, 32, 5, 37, 5, 42, 5, 46, 5, 51, 5, 58, 5, 65, 5, 71,
  5, 77, 5, 83, 5, 90, 5, 96, 5, 104, 5, 109, 5, 114, 6, 1, 6, 9, 6, 19,
  6, 28, 6, 36, 6, 45, 6, 53, 6, 60, 6, 69, 6, 74, 6, 82, 6, 91, 6, 95,
  6, 102, 6, 111, 6, 119, 6, 125, 6, 132, 6, 138, 6, 143, 6, 147, 6, 152, 6, 158,
  7, 1, 7, 12, 7, 23, 7, 31, 7, 38, 7, 44, 7, 52, 7, 58, 7, 68, 7, 74,
  7, 82, 7, 88, 7, 96, 7, 105, 7, 121, 7, 131, 7, 138, 7, 144, 7, 150, 7, 156,
  7, 160, 7, 164, 7, 171, 7, 179, 7, 188, 7, 196, 8, 1, 8, 9, 8, 17, 8, 26,
  8, 34, 8, 41, 8, 46, 8, 53, 8, 62, 8, 70, 9, 1, 9, 7, 9, 14, 9, 21,
  9, 27, 9, 32, 9, 37, 9, 41, 9, 48, 9, 55, 9, 62, 9, 69, 9, 73, 9, 80,
  9, 87, 9, 94, 9, 100, 9, 107, 9, 112, 9, 118, 9, 123, 10, 1, 10, 7, 10, 15,
  10, 21, 10, 26, 10, 34, 10, 43, 10, 54, 10, 62, 10, 71, 10, 79, 10, 89, 10, 98,
  10, 107, 11, 6, 11, 13, 11, 20, 11, 29, 11, 38, 11, 46, 11, 54, 11, 63, 11, 72,
  11, 82, 11, 89, 11, 98, 11, 109, 11, 118, 12, 5, 12, 15, 12, 23, 12, 31, 12, 38,
  12, 44, 12, 53, 12, 64, 12, 70, 12, 79, 12, 87, 12, 96, 12, 104, 13, 1, 13, 6,
  13, 14, 13, 19, 13, 29, 13, 35, 13, 43, 14, 6, 14, 11, 14, 19, 14, 25, 14, 34,
  14, 43, 15, 1, 15, 16, 15, 32, 15, 52, 15, 71, 15, 91, 16, 7, 16, 15, 16, 27,
  16, 35, 16, 43, 16, 55, 16, 65, 16, 73, 16, 80, 16, 88, 16, 94, 16, 103, 16, 111,
  16, 119, 17, 1, 17, 8, 17, 18, 17, 28, 17, 39, 17, 50, 17, 59, 17, 67, 17, 76,
  17, 87, 17, 97, 17, 105, 18, 5, 18, 16, 18, 21, 18, 28, 18, 35, 18, 46, 18, 54,
  18, 62, 18, 75, 18, 84, 18, 98, 19, 1, 19, 12, 19, 26, 19, 39, 19, 52, 19, 65,
  19, 77, 19, 96, 20, 13, 20, 38, 20, 52, 20, 65, 20, 77, 20, 88, 20, 99, 20, 114,
  20, 126, 21, 1, 21, 11, 21, 25, 21, 36, 21, 45, 21, 58, 21, 73, 21, 82, 21, 91,
  21, 102, 22, 1, 22, 6, 22, 16, 22, 24, 22, 31, 22, 39, 22, 47, 22, 56, 22, 65,
  22, 73, 23, 1, 23, 18, 23, 28, 23, 43, 23, 60, 23, 75, 23, 90, 23, 105, 24, 1,
  24, 11, 24, 21, 24, 28, 24, 32, 24, 37, 24, 44, 24, 54, 24, 59, 24, 62, 25, 3,
  25, 12, 25, 21, 25, 33, 25, 44, 25, 56, 25, 68, 26, 1, 26, 20, 26, 40, 26, 61,
  26, 84, 26, 112, 26, 137, 26, 160, 26, 184, 26, 207, 27, 1, 27, 14, 27, 23, 27, 36,
  27, 45, 27, 56, 27, 64, 27, 77, 27, 89, 28, 6, 28, 14, 28, 22, 28, 29, 28, 36,
  28, 44, 28, 51, 28, 60, 28, 71, 28, 78, 28, 85, 29, 7, 29, 15, 29, 24, 29, 31,
  29, 39, 29, 46, 29, 53, 29, 64, 30, 6, 30, 16, 30, 25, 30, 33, 30, 42, 30, 51,
  31, 1, 31, 12, 31, 20, 31, 29, 32, 1, 32, 12, 32, 21, 33, 1, 33, 7, 33, 16,
  33, 23, 33, 31, 33, 36, 33, 44, 33, 51, 33, 55, 33, 63, 34, 1, 34, 8, 34, 15,
  34, 23, 34, 32, 34, 40, 34, 49, 35, 4, 35, 12, 35, 19, 35, 31, 35, 39, 35, 45,
  36, 13, 36, 28, 36, 41, 36, 55, 36, 71, 37, 1, 37, 25, 37, 52, 37, 77, 37, 103,
  37, 127, 37, 154, 38, 1, 38, 17, 38, 27, 38, 43, 38, 62, 38, 84, 39, 6, 39, 11,
  39, 22, 39, 32, 39, 41, 39, 48, 39, 57, 39, 68, 39, 75, 40, 8, 40, 17, 40, 26,
  40, 34, 40, 41, 40, 50, 40, 59, 40, 67, 40, 78, 41, 1, 41, 12, 41, 21, 41, 30,
  41, 39, 41, 47, 42, 1, 42, 11, 42, 16, 42, 23, 42, 32, 42, 45, 42, 52, 43, 11,
  43, 23, 43, 34, 43, 48, 43, 61, 43, 74, 44, 1, 44, 19, 44, 40, 45, 1, 45, 14,
  45, 23, 45, 33, 46, 6, 46, 15, 46, 21, 46, 29, 47, 1, 47, 12, 47, 20, 47, 30,
  48, 1, 48, 10, 48, 16, 48, 24, 48, 29, 49, 5, 49, 12, 50, 1, 50, 16, 50, 36,
  51, 7, 51, 31, 51, 52, 52, 15, 52, 32, 53, 1, 53, 27, 53, 45, 54, 7, 54, 28,
  54, 50, 55, 17, 55, 41, 55, 68, 56, 17, 56, 51, 56, 77, 57, 4, 57, 12, 57, 19,
  57, 25, 58, 1, 58, 7, 58, 12, 58, 22, 59, 4, 59, 10, 59, 17, 60, 1, 60, 6,
  60, 12, 61, 6, 62, 1, 62, 9, 63, 5, 64, 1, 64, 10, 65, 1, 65, 6, 66, 1,
  66, 8, 67, 1, 67, 13, 67, 27, 68, 16, 68, 43, 69, 9, 69, 35, 70, 11, 70, 40,
  71, 11, 72, 1, 72, 14, 73, 1, 73, 20, 74, 18, 74, 48, 75, 20, 76, 6, 76, 26,
  77, 20, 78, 1, 78, 31, 79, 16, 80, 1, 81, 1, 82, 1, 83, 7, 83, 35, 85, 1,
  86, 1, 87, 16, 89, 1, 89, 24, 91, 1, 92, 15, 95, 1, 97, 1, 98, 8, 100, 10,
  103, 1, 106, 1, 109, 1, 112, 1, 115, 1,
];

const List<int> _kHizbStart = [
  1, 1, 2, 75, 2, 142, 2, 203, 2, 253, 3, 15, 3, 93, 3, 171, 4, 24, 4, 88,
  4, 148, 5, 27, 5, 82, 6, 36, 6, 111, 7, 1, 7, 88, 7, 171, 8, 41, 9, 34,
  9, 93, 10, 26, 11, 6, 11, 84, 12, 53, 13, 19, 15, 1, 16, 51, 17, 1, 17, 99,
  18, 75, 20, 1, 21, 1, 22, 1, 23, 1, 24, 21, 25, 21, 26, 111, 27, 56, 28, 51,
  29, 46, 31, 22, 33, 31, 34, 24, 36, 28, 37, 145, 39, 32, 40, 41, 41, 47, 43, 24,
  46, 1, 48, 18, 51, 31, 55, 1, 58, 1, 62, 1, 67, 1, 72, 1, 78, 1, 87, 1,
];

int _pgS(int p) => _kPg[(p - 1) * 2];
int _pgA(int p) => _kPg[(p - 1) * 2 + 1];

/// Page (1..604) that holds ayah [a] of surah [s].
int _pageOf(int s, int a) {
  var lo = 1;
  var hi = 604;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    final ps = _pgS(mid);
    final pa = _pgA(mid);
    if (ps < s || (ps == s && pa <= a)) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// Hizb (1..60) that holds ayah [a] of surah [s].
int _hizbOf(int s, int a) {
  var h = 1;
  for (var i = 0; i < 60; i++) {
    final hs = _kHizbStart[i * 2];
    final ha = _kHizbStart[i * 2 + 1];
    if (hs < s || (hs == s && ha <= a)) {
      h = i + 1;
    } else {
      break;
    }
  }
  return h;
}

String _arDigits(int n) {
  const d = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
  final b = StringBuffer();
  for (final c in '$n'.codeUnits) {
    b.write(d[c - 48]);
  }
  return b.toString();
}

// ---------- colours of the recitation coach, per word ----------
class _MarkSt {
  final TextStyle ink, ok, bad, cur, slip, guide, hot, hotLetter, live;
  const _MarkSt(this.ink, this.ok, this.bad, this.cur, this.slip, this.guide,
      this.hot, this.hotLetter, this.live);

  factory _MarkSt.of(BuildContext context) {
    final dark = _isDark(context);
    final okColor = dark ? const Color(0xFF6FD08C) : _green;
    final badColor = dark ? const Color(0xFFFF7B7B) : const Color(0xFFD32F2F);
    return _MarkSt(
      TextStyle(color: _inkColor(context)),
      TextStyle(color: okColor),
      TextStyle(color: badColor, backgroundColor: const Color(0x33E53935)),
      const TextStyle(color: _gold, backgroundColor: Color(0x33D9A21B)),
      const TextStyle(
          color: Color(0xFFEF8F00), backgroundColor: Color(0x44EF8F00)),
      TextStyle(
        color: dark ? const Color(0xFF4DB6AC) : const Color(0xFF00796B),
        backgroundColor: const Color(0x2200897B),
      ),
      TextStyle(color: badColor, fontWeight: FontWeight.bold),
      TextStyle(
        color: badColor,
        fontWeight: FontWeight.bold,
        backgroundColor: const Color(0x66E53935),
      ),
      const TextStyle(backgroundColor: Color(0x3342A5F5)), // heard now (no verdict yet)
    );
  }
}

// ---------- the page widget ----------
// ============================================================
//  Madani Mushaf pages drawn with the King Fahd Complex page fonts
//  (QCF V1): every page has its own font (p001..p604) and the lines are
//  exactly the lines of the printed Mushaf.
//  Files (made by fetch_qcf.py during the build):
//    assets/quran_pages.json   page -> rows -> words (glyph code, ayah, ...)
//    assets/qcf/pNNN.ttf       the 604 page fonts
//  If anything is missing the page shows a retry button.
// ============================================================
// ---------- Mushaf page background: soft colours + a thin gold frame ----------
class _PageBg {
  final Color top; // light mode: colour in the middle of the page
  final Color edge; // light mode: colour at the edges
  final Color frame; // light mode: ornament colour
  final Color dTop, dEdge, dFrame; // the same three for dark mode
  const _PageBg(
      this.top, this.edge, this.frame, this.dTop, this.dEdge, this.dFrame);
}

/// پاشبنەمای لاپەڕەی قورئان هەمیشە ئاسمانی کاڵە.
const _PageBg _skyBg = _PageBg(
    Color(0xFFF7FAFD), Color(0xFFE2ECF5), Color(0xFF9DB1C6),
    Color(0xFF16202A), Color(0xFF0E151C), Color(0xFF6F8498));

_PageBg _pageBgOf() => _skyBg;

/// Colour at the edge of the page (also used behind the status bar).
Color _pageBaseColor(BuildContext c) =>
    _isDark(c) ? _pageBgOf().dEdge : _pageBgOf().edge;

class _FramePainter extends CustomPainter {
  final Color c;
  const _FramePainter(this.c);

  @override
  void paint(Canvas canvas, Size s) {
    if (s.width < 60 || s.height < 60) return;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = c;
    final thin = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.7
      ..color = c.withAlpha(150);
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = c;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(4, 4, s.width - 8, s.height - 8),
          const Radius.circular(12)),
      line,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(8, 8, s.width - 16, s.height - 16),
          const Radius.circular(8)),
      thin,
    );
    void diamond(double x, double y, double r) {
      final p = Path()
        ..moveTo(x, y - r)
        ..lineTo(x + r, y)
        ..lineTo(x, y + r)
        ..lineTo(x - r, y)
        ..close();
      canvas.drawPath(p, fill);
    }

    for (final x in <double>[6, s.width - 6]) {
      for (final y in <double>[6, s.height - 6]) {
        diamond(x, y, 4.5);
      }
    }
    diamond(s.width / 2, 4, 3.5);
    diamond(s.width / 2, s.height - 4, 3.5);
    diamond(4, s.height / 2, 3.5);
    diamond(s.width - 4, s.height / 2, 3.5);
  }

  @override
  bool shouldRepaint(covariant _FramePainter old) => old.c != c;
}

// ---------- surah banner like the printed Mushaf ----------
// gold frame, the surah name in the middle, number of ayahs on the left and
// Makki / Madani on the right.
class _BannerPainter extends CustomPainter {
  final Color frame, fill, fill2;
  const _BannerPainter(this.frame, this.fill, this.fill2);

  @override
  void paint(Canvas canvas, Size s) {
    if (s.width < 80 || s.height < 20) return;
    final box = RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, 1.5, s.width - 3, s.height - 3),
        Radius.circular(s.height * 0.22));
    canvas.drawRRect(
      box,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [fill, fill2],
        ).createShader(Offset.zero & s),
    );
    canvas.drawRRect(
      box,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = frame,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(5, 5, s.width - 10, s.height - 10),
          Radius.circular(s.height * 0.16)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = frame.withAlpha(170),
    );
    final dot = Paint()..color = frame;
    void diamond(double x, double y, double r) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - r)
          ..lineTo(x + r, y)
          ..lineTo(x, y + r)
          ..lineTo(x - r, y)
          ..close(),
        dot,
      );
    }

    for (final x in <double>[7, s.width - 7]) {
      for (final y in <double>[7, s.height - 7]) {
        diamond(x, y, 3.4);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BannerPainter o) =>
      o.frame != frame || o.fill != fill || o.fill2 != fill2;
}

class _SurahBanner extends StatelessWidget {
  final int surah;
  final double height;
  const _SurahBanner(this.surah, this.height);

  @override
  Widget build(BuildContext context) {
    final info = kSurahs[surah - 1];
    final dark = _isDark(context);
    final frame = dark ? const Color(0xFF9C8445) : const Color(0xFFC49A3A);
    final fill = dark ? const Color(0xFF2B2616) : const Color(0xFFF9F0CF);
    final fill2 = dark ? const Color(0xFF211D11) : const Color(0xFFF3E5B6);
    final deep = dark ? const Color(0xFFD9B968) : const Color(0xFF8A6A1F);
    final pillW = height * 1.5;

    Widget pill(String t) {
      return SizedBox(
        width: pillW,
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: dark ? const Color(0x33D9A21B) : const Color(0x66F1D98A),
            border: Border.all(color: frame, width: 1),
            borderRadius: BorderRadius.circular(height * 0.28),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                t,
                textDirection: TextDirection.rtl,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontSize: height * 0.25,
                  height: 1.2,
                  color: deep,
                  fontWeight: FontWeight.w600,
                  fontFamily: _quranFont,
                  fontFamilyFallback: _arFonts,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _BannerPainter(frame, fill, fill2),
        child: Padding(
          padding: EdgeInsets.symmetric(
              horizontal: height * 0.24, vertical: height * 0.15),
          child: Row(
            textDirection: TextDirection.rtl,
            children: [
              pill(info.makki ? 'مَكِّيَّة' : 'مَدَنِيَّة'),
              Expanded(
                child: Center(
                  // The title is a picture of the name drawn with the Elgharib
                  // surah-name font (assets/surah/NNN.png, one per surah). A
                  // picture looks the same on every phone, whatever text
                  // engine or system language it uses.
                  child: UnconstrainedBox(
                    child: Image.asset(
                      'assets/surah/${surah.toString().padLeft(3, '0')}.png',
                      width: height * 700 / 280,
                      height: height * 300 / 280,
                      color: _inkColor(context),
                      colorBlendMode: BlendMode.srcIn,
                      filterQuality: FilterQuality.high,
                      gaplessPlayback: true,
                      errorBuilder: (c, e, st) => Text(
                        'سُورَةُ ${info.ar}',
                        textDirection: TextDirection.rtl,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontSize: height * 0.64,
                          height: 1.25,
                          color: _inkColor(context),
                          fontFamily: _quranFont,
                          fontFamilyFallback: _arFonts,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              pill('آيَاتُهَا ${_arDigits(info.count)}'),
            ],
          ),
        ),
      ),
    );
  }
}

const double _kQGap = 0.10; // smallest word gap (x font size)

class _QWord {
  final String code;
  final int s;
  final int a;
  final int pos; // 1-based position inside the ayah
  final bool end; // the numbered circle that closes the ayah
  const _QWord(this.code, this.s, this.a, this.pos, this.end);
}

class _QRow {
  final int kind; // 0 text line, 1 surah banner, 2 bismillah
  final int surah;
  final List<_QWord> words;
  const _QRow(this.kind, this.surah, this.words);
}

class _QPageData {
  final int page;
  final int slots; // 15 lines (8 on the first two pages)
  final List<_QRow> rows;
  const _QPageData(this.page, this.slots, this.rows);
}

Map<String, dynamic> _qcfDecode(String src) =>
    jsonDecode(src) as Map<String, dynamic>;

class _QcfStore {
  static Future<Map<String, dynamic>?>? _raw;
  static final Map<int, _QPageData> _pages = <int, _QPageData>{};
  static final Map<int, Future<bool>> _fonts = <int, Future<bool>>{};
  static final Map<int, bool> _fontOk = <int, bool>{};
  static List<String> bism = const <String>[];

  static String _num(int p) => p.toString().padLeft(3, '0');
  static String family(int p) => 'QCF1_P${_num(p)}';

  static Future<Map<String, dynamic>?> _load() {
    return _raw ??= () async {
      try {
        final src = await rootBundle.loadString('assets/quran_pages.json');
        final m = await compute(_qcfDecode, src);
        final b = m['bism'];
        if (b is List) bism = <String>[for (final x in b) x as String];
        return m;
      } catch (e) {
        debugPrint('qcf data: $e');
        return null;
      }
    }();
  }

  static Future<_QPageData?> page(int p) async {
    final hit = _pages[p];
    if (hit != null) return hit;
    final m = await _load();
    if (m == null) return null;
    try {
      final list = m['pages'] as List<dynamic>;
      final pg = list[p - 1] as Map<String, dynamic>;
      final rows = <_QRow>[];
      for (final r in pg['rows'] as List<dynamic>) {
        final rr = r as List<dynamic>;
        final ws = <_QWord>[];
        for (final w in rr[2] as List<dynamic>) {
          final x = w as List<dynamic>;
          ws.add(_QWord(x[0] as String, x[1] as int, x[2] as int, x[3] as int,
              (x[4] as int) == 1));
        }
        rows.add(_QRow(rr[0] as int, rr[1] as int, ws));
      }
      final d = _QPageData(p, pg['slots'] as int, rows);
      _pages[p] = d;
      return d;
    } catch (e) {
      debugPrint('qcf page $p: $e');
      return null;
    }
  }

  static Future<bool> font(int p) {
    return _fonts[p] ??= () async {
      try {
        final loader = FontLoader(family(p));
        loader.addFont(rootBundle.load('assets/qcf/p${_num(p)}.ttf'));
        await loader.load();
        _fontOk[p] = true;
        return true;
      } catch (e) {
        debugPrint('qcf font $p: $e');
        _fontOk[p] = false;
        return false;
      }
    }();
  }

  // calligraphic font for the surah names (assets/fonts/surah_name.ttf)
  static bool surahFontReady = false;
  static Future<bool>? _sf;

  static Future<bool> surahFont() {
    return _sf ??= () async {
      try {
        final loader = FontLoader('SurahName');
        loader.addFont(rootBundle.load('assets/fonts/surah_name.ttf'));
        await loader.load();
        surahFontReady = true;
        return true;
      } catch (e) {
        debugPrint('surah font: $e');
        return false;
      }
    }();
  }

  // ---- Smooth page turning --------------------------------------------
  // A page is drawn by ONE CustomPainter from words that were laid out
  // once (at size 100) and are only scaled when painted. So turning pages
  // never lays out text, and loading a font (which makes Flutter re-layout
  // every Text widget) does not touch the Mushaf pages at all.
  static _QPageData? pageSync(int p) => _pages[p];
  static bool fontReady(int p) => _fontOk[p] == true;

  static Color ink = const Color(0xFF1B1B16);
  static bool busy = false; // the reader is being dragged right now
  static final Map<int, _QGlyphs> _glyphs = <int, _QGlyphs>{};

  static TextStyle _style(int page, Color c) => TextStyle(
        fontFamily: family(page),
        fontSize: _kProbe,
        height: 1.0,
        color: c,
      );

  static TextPainter word(int page, String code, Color c) {
    return TextPainter(
      text: TextSpan(text: code, style: _style(page, c)),
      textDirection: TextDirection.rtl,
    )..layout();
  }

  static void _put(int p, _QGlyphs g) {
    _glyphs.remove(p);
    _glyphs[p] = g;
    while (_glyphs.length > 18) {
      _glyphs.remove(_glyphs.keys.first);
    }
  }

  static _QGlyphs glyphs(_QPageData d, Color c) {
    final hit = _glyphs.remove(d.page);
    if (hit != null && hit.ink == c.hashCode) {
      _glyphs[d.page] = hit;
      return hit;
    }
    final tps = <List<TextPainter>>[];
    final wd = <List<double>>[];
    for (final r in d.rows) {
      final a = <TextPainter>[];
      final b = <double>[];
      if (r.kind == 0) {
        for (final x in r.words) {
          final tp = word(d.page, x.code, c);
          a.add(tp);
          b.add(tp.width);
        }
      }
      tps.add(a);
      wd.add(b);
    }
    final g = _QGlyphs(tps, wd, c.hashCode);
    _put(d.page, g);
    return g;
  }

  static final List<int> _queue = <int>[];
  static bool _running = false;

  static void prefetch(int center) {
    // pages far from where the reader is now are no longer needed
    _queue.removeWhere((q) => (q - center).abs() > 6);
    for (final p in <int>[
      center + 1,
      center - 1,
      center + 2,
      center + 3,
      center - 2,
      center + 4
    ]) {
      if (p < 1 || p > 604 || _queue.contains(p)) continue;
      if (_glyphs.containsKey(p) && fontReady(p)) continue;
      _queue.add(p);
    }
    if (!_running) {
      _running = true;
      _drain();
    }
  }

  static Future<void> _idle() async {
    for (var t = 0; busy && t < 30; t++) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    await Future<void>.delayed(Duration.zero);
  }

  static Future<void> _drain() async {
    try {
      while (_queue.isNotEmpty) {
        await _idle();
        final p = _queue.removeAt(0);
        final d = await page(p);
        if (d == null) continue;
        await _idle();
        if (!await font(p)) continue;
        if (d.rows.any((r) => r.kind == 2)) await font(1);
        if (!_glyphs.containsKey(p)) {
          final c = ink;
          final tps = <List<TextPainter>>[];
          final wd = <List<double>>[];
          var n = 0;
          for (final r in d.rows) {
            final a = <TextPainter>[];
            final b = <double>[];
            if (r.kind == 0) {
              for (final x in r.words) {
                final tp = word(p, x.code, c);
                a.add(tp);
                b.add(tp.width);
              }
              if (++n % 3 == 0) await _idle(); // a few rows per frame
            }
            tps.add(a);
            wd.add(b);
          }
          _put(p, _QGlyphs(tps, wd, c.hashCode));
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    } catch (e) {
      debugPrint('qcf prefetch: $e');
    } finally {
      _running = false;
    }
  }
}

const double _kProbe = 100.0; // size the words are laid out at

class _QGlyphs {
  final List<List<TextPainter>> tps; // per row, per word
  final List<List<double>> wd; // widths at _kProbe
  final int ink;
  const _QGlyphs(this.tps, this.wd, this.ink);
}

class _QGeom {
  final _QGlyphs g;
  final double w, h, f, pitch, y0;
  final List<List<double>> left; // x of every word (RTL, measured from left)
  final List<List<double>> ww; // width of every word
  const _QGeom(this.g, this.w, this.h, this.f, this.pitch, this.y0, this.left,
      this.ww);
}

/// Font size = the biggest at which the widest line still fits the width.
/// Full lines are justified, short ones are centred.
_QGeom _qGeom(_QPageData d, _QGlyphs g, double w, double h) {
  // 15 lines per page (pages 1-2 are drawn on the same grid). A page that
  // starts a surah may hold more rows (banner + bismillah + text), so the
  // grid grows to fit them: nothing is ever pushed off the screen.
  final slots = math.max(d.slots <= 8 ? 15 : d.slots, d.rows.length);
  final pitch = h / slots;
  final need = <double>[];
  var f = double.infinity;
  for (var i = 0; i < d.rows.length; i++) {
    final ws = g.wd[i];
    if (ws.isEmpty) {
      need.add(0);
      continue;
    }
    var sum = 0.0;
    for (final x in ws) {
      sum += x;
    }
    final n = sum / _kProbe + (ws.length - 1) * _kQGap;
    need.add(n);
    f = math.min(f, w * 0.995 / n);
  }
  if (!f.isFinite) f = pitch * 0.6;
  if (d.slots <= 8) f *= 0.68; // the first two pages are shorter lines
  f = math.min(f, pitch * 0.98);
  final k = f / _kProbe;
  final y0 = (h - d.rows.length * pitch) / 2;
  final left = <List<double>>[];
  final ww = <List<double>>[];
  for (var i = 0; i < d.rows.length; i++) {
    final ws = g.wd[i];
    final sw = <double>[for (final x in ws) x * k];
    final xs = List<double>.filled(ws.length, 0);
    if (ws.isNotEmpty) {
      var sum = 0.0;
      for (final x in sw) {
        sum += x;
      }
      final just = d.slots > 8 && need[i] * f >= 0.82 * w;
      double gap;
      double right;
      if (just) {
        gap = ws.length > 1 ? (w - sum) / (ws.length - 1) : 0;
        right = w;
      } else {
        gap = f * 0.25;
        right = (w + sum + gap * (ws.length - 1)) / 2;
      }
      for (var j = 0; j < ws.length; j++) {
        right -= sw[j];
        xs[j] = right;
        right -= gap;
      }
    }
    left.add(xs);
    ww.add(sw);
  }
  return _QGeom(g, w, h, f, pitch, y0, left, ww);
}

class _QWStyle {
  final Color? bg;
  final TextPainter? tp; // the word in another colour (laid out at _kProbe)
  const _QWStyle(this.bg, this.tp);
}

class _QPagePainter extends CustomPainter {
  final _QGeom geom;
  final List<List<_QWStyle?>> styles;
  final int key;
  const _QPagePainter(this.geom, this.styles, this.key);

  @override
  void paint(Canvas canvas, Size size) {
    final g = geom.g;
    final k = geom.f / _kProbe;
    for (var i = 0; i < g.tps.length; i++) {
      final tps = g.tps[i];
      if (tps.isEmpty) continue;
      final rowTop = geom.y0 + i * geom.pitch;
      final top = rowTop + (geom.pitch - geom.f) / 2;
      for (var j = 0; j < tps.length; j++) {
        final st = styles[i][j];
        final l = geom.left[i][j];
        final bg = st?.bg;
        if (bg != null) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(l - 1.5, rowTop + geom.pitch * 0.1,
                  geom.ww[i][j] + 3, geom.pitch * 0.8),
              const Radius.circular(6),
            ),
            Paint()..color = bg,
          );
        }
        final tp = st?.tp ?? tps[j];
        canvas.save();
        canvas.translate(l, top);
        canvas.scale(k);
        tp.paint(canvas, Offset.zero);
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QPagePainter old) =>
      old.geom != geom || old.key != key;
}

/// Quick, light page turning: a stiffer spring than the default, so the page
/// settles fast after a swipe or a fling (no floaty / slow feeling, no bounce).
class _SnappyPagePhysics extends PageScrollPhysics {
  const _SnappyPagePhysics({super.parent});

  @override
  _SnappyPagePhysics applyTo(ScrollPhysics? ancestor) =>
      _SnappyPagePhysics(parent: buildParent(ancestor));

  @override
  SpringDescription get spring =>
      const SpringDescription(mass: 0.4, stiffness: 220, damping: 21);
}

class _MushafPage extends StatefulWidget {
  final int page;
  final int surah; // the surah this reader was opened for (coach / marks)
  const _MushafPage({super.key, required this.page, required this.surah});

  @override
  State<_MushafPage> createState() => _MushafPageQState();
}

class _MushafPageQState extends State<_MushafPage> {
  _QPageData? _d;
  bool _fail = false;
  bool _bismFont = false;
  bool _prefDone = false;
  List<int> _own = const <int>[];
  int _sig = 0;
  int _active = 0; // surah * 1000 + ayah being played, if it is on this page
  _QGlyphs? _glyphs;
  _QGeom? _geom;
  final Map<int, TextPainter> _col = <int, TextPainter>{};

  @override
  void initState() {
    super.initState();
    // pages that were prepared in advance appear at once (no spinner)
    final d = _QcfStore.pageSync(widget.page);
    if (d != null && _QcfStore.fontReady(widget.page)) {
      final needB = d.rows.any((r) => r.kind == 2);
      if (!needB || (_QcfStore.fontReady(1) && _QcfStore.bism.isNotEmpty)) {
        _prepare(d, needB);
      }
    }
    if (_d == null) _init();
    if (!_QcfStore.surahFontReady) {
      _QcfStore.surahFont().then((ok) {
        if (ok && mounted) setState(() {});
      });
    }
    coach.addListener(_onCoach);
    audio.addListener(_onAudio);
    wordLesson.addListener(_onLesson);
  }

  @override
  void dispose() {
    coach.removeListener(_onCoach);
    audio.removeListener(_onAudio);
    wordLesson.removeListener(_onLesson);
    super.dispose();
  }

  void _prepare(_QPageData d, bool bismOk) {
    final own = <int>[];
    for (final r in d.rows) {
      for (final x in r.words) {
        if (x.end && x.s == widget.surah) own.add(x.a);
      }
    }
    _d = d;
    _own = own;
    _bismFont = bismOk;
    _sig = _signature();
    _active = _activeKey();
  }

  Future<void> _init() async {
    final d = await _QcfStore.page(widget.page);
    var ok = d != null;
    var bismOk = false;
    if (d != null) {
      ok = await _QcfStore.font(widget.page);
      if (ok && d.rows.any((r) => r.kind == 2)) {
        bismOk = await _QcfStore.font(1) && _QcfStore.bism.isNotEmpty;
      }
    }
    if (!mounted) return;
    if (!ok || d == null) {
      setState(() => _fail = true);
      return;
    }
    setState(() => _prepare(d, bismOk));
  }

  int _signature() {
    var h = 17;
    for (final n in _own) {
      h = (h * 31 + coach.markSignature(widget.surah, n)) & 0x3fffffff;
    }
    return h;
  }

  int _activeKey() {
    if (audio.correcting || audio.surah == 0 || audio.ayah == 0) return 0;
    final s = audio.surah;
    final a = audio.ayah;
    final p = widget.page;
    final ps = _pgS(p);
    final pa = _pgA(p);
    final es = _pgS(p + 1);
    final ea = _pgA(p + 1);
    final afterStart = s > ps || (s == ps && a >= pa);
    final beforeEnd = s < es || (s == es && a < ea);
    return (afterStart && beforeEnd) ? s * 1000 + a : 0;
  }

  void _onCoach() {
    if (!mounted || _d == null) return;
    final s = _signature();
    if (s == _sig) {
      perf.uiSkipped++;
      return;
    }
    _sig = s;
    perf.uiRebuilt++;
    setState(() {});
  }

  void _onAudio() {
    if (!mounted || _d == null) return;
    final k = _activeKey();
    if (k == _active) return;
    _active = k;
    setState(() {});
  }

  void _onLesson() {
    if (mounted && _d != null) setState(() {});
  }

  Future<void> _openAyah(int s, int a) async {
    final list = await loadSurah(s);
    if (!mounted || a < 1 || a > list.length) return;
    // ignore: use_build_context_synchronously
    _showAyahSheet(context, s, list[a - 1]);
  }

  @override
  Widget build(BuildContext context) {
    if (_fail) {
      // the page font / data could not be loaded: say so and let the reader retry
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('پەڕەکە نەکرایەوە'),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () {
                setState(() => _fail = false);
                _init();
              },
              child: const Text('دووبارە'),
            ),
          ],
        ),
      );
    }
    final d = _d;
    if (d == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return LayoutBuilder(builder: (context, c) {
      const hpad = 18.0;
      const headH = 34.0;
      const footH = 34.0;
      final w = c.maxWidth - hpad * 2;
      final h = c.maxHeight - headH - footH - 8;
      if (w < 60 || h < 120) return const SizedBox.shrink();
      final ink = _inkColor(context);
      _QcfStore.ink = ink;
      var g = _glyphs;
      if (g == null || g.ink != ink.hashCode) {
        g = _QcfStore.glyphs(d, ink);
        _glyphs = g;
        _col.clear();
      }
      var geom = _geom;
      if (geom == null ||
          !identical(geom.g, g) ||
          (geom.w - w).abs() > 0.5 ||
          (geom.h - h).abs() > 0.5) {
        geom = _qGeom(d, g, w, h);
        _geom = geom;
      }
      if (!_prefDone) {
        _prefDone = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _QcfStore.prefetch(widget.page);
        });
      }
      final bg = _pageBgOf();
      final dark = _isDark(context);
      return SizedBox(
        width: c.maxWidth,
        height: c.maxHeight,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              radius: 1.15,
              colors: [dark ? bg.dTop : bg.top, dark ? bg.dEdge : bg.edge],
            ),
          ),
          child: CustomPaint(
            painter: _FramePainter(dark ? bg.dFrame : bg.frame),
            child: Column(
              children: [
                SizedBox(height: headH, child: _header(context, hpad)),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: hpad),
                    child: Align(
                      alignment: Alignment.center,
                      child: _body(context, d, g, geom, ink),
                    ),
                  ),
                ),
                SizedBox(height: footH, child: _footer(context)),
              ],
            ),
          ),
        ),
      );
    });
  }

  Widget _header(BuildContext context, double hpad) {
    final p = widget.page;
    final s = _pgS(p);
    final hizb = _hizbOf(s, _pgA(p));
    final juz = (hizb + 1) >> 1;
    final st = TextStyle(
      fontSize: 14.5,
      color: _isDark(context) ? _gold : const Color(0xFF8A6A1F),
      fontFamilyFallback: _arFonts,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: hpad),
      child: Row(
        textDirection: TextDirection.rtl,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text('سُورَةُ ${kSurahs[s - 1].ar}', style: st),
          Text('الجُزْءُ ${_arDigits(juz)} • الحِزْبُ ${_arDigits(hizb)}',
              style: st),
        ],
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final bar = Container(width: 20, height: 1.6, color: _gold);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        bar,
        const SizedBox(width: 8),
        Text(
          _arDigits(widget.page),
          style: const TextStyle(
              fontSize: 15, color: _gold, fontWeight: FontWeight.bold),
        ),
        const SizedBox(width: 8),
        bar,
      ],
    );
  }

  /// Tap on a red / yellow word: the note about it is shown again below.
  void _tapWord(Offset p, _QPageData d, _QGeom geom) {
    final i = ((p.dy - geom.y0) / geom.pitch).floor();
    if (i < 0 || i >= d.rows.length || d.rows[i].kind != 0) return;
    final r = d.rows[i];
    for (var j = 0; j < r.words.length; j++) {
      final l = geom.left[i][j];
      if (p.dx >= l - 3 && p.dx <= l + geom.ww[i][j] + 3) {
        final x = r.words[j];
        if (x.end) return;
        if (wordLesson.on) {
          wordLesson.tapWord(x.s, x.a, x.pos); // the teacher reads this word
          return;
        }
        coach.showNoteAt(x.s, x.a, x.pos - 1);
        return;
      }
    }
  }

  void _longPress(Offset p, _QPageData d, _QGeom geom) {
    final i = ((p.dy - geom.y0) / geom.pitch).floor();
    if (i < 0 || i >= d.rows.length || d.rows[i].kind != 0) return;
    final r = d.rows[i];
    for (var j = 0; j < r.words.length; j++) {
      final l = geom.left[i][j];
      if (p.dx >= l - 3 && p.dx <= l + geom.ww[i][j] + 3) {
        _openAyah(r.words[j].s, r.words[j].a);
        return;
      }
    }
  }

  Widget _body(BuildContext context, _QPageData d, _QGlyphs g, _QGeom geom,
      Color ink) {
    final st = _MarkSt.of(context);
    final memo = <int, CoachMarks?>{};
    final styles = <List<_QWStyle?>>[];
    final over = <Widget>[];
    var key = 7;

    for (var i = 0; i < d.rows.length; i++) {
      final r = d.rows[i];
      final rowTop = geom.y0 + i * geom.pitch;
      final rs = <_QWStyle?>[];
      if (r.kind == 0) {
        for (var j = 0; j < r.words.length; j++) {
          final x = r.words[j];
          Color? bgc;
          Color? fgc;
          if (x.s * 1000 + x.a == _active) bgc = const Color(0x33D9A21B);
          if (!x.end && x.s == widget.surah) {
            CoachMarks? m;
            if (memo.containsKey(x.a)) {
              m = memo[x.a];
            } else {
              m = coach.marksFor(x.s, x.a);
              memo[x.a] = m;
            }
            final wi = x.pos - 1;
            if (m != null && wi >= 0 && wi < m.marks.length) {
              TextStyle? ms;
              switch (m.marks[wi]) {
                case 1:
                  ms = st.ok;
                  break;
                case 2:
                  ms = st.bad;
                  break;
                case 3:
                  ms = st.cur;
                  break;
                case 4:
                  ms = st.slip;
                  break;
                case 5:
                  ms = st.guide;
                  break;
                case 6:
                  ms = st.live;
                  break;
              }
              if (ms != null) {
                fgc = ms.color;
                bgc = ms.backgroundColor ?? bgc;
              }
            }
          }
          if (wordLesson.on &&
              !x.end &&
              x.s == wordLesson.s &&
              x.a == wordLesson.a) {
            if (wordLesson.whole) {
              bgc = const Color(0x6681C784); // the whole ayah is being read
              fgc = const Color(0xFF2E7D32);
            } else if (wordLesson.seen.contains(x.pos)) {
              bgc = x.pos == wordLesson.cur
                  ? const Color(0x8081C784)
                  : const Color(0x4081C784);
              fgc = const Color(0xFF2E7D32);
            }
          }
          if (x.end) {
            if (settings.isMarked(x.s, x.a)) bgc = const Color(0x44D9A21B);
            // tap on the numbered circle: play / bookmark / translation
            over.add(Positioned(
              left: geom.left[i][j] - 4,
              top: rowTop + geom.pitch * 0.05,
              width: geom.ww[i][j] + 8,
              height: geom.pitch * 0.9,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openAyah(x.s, x.a),
              ),
            ));
          }
          if (bgc == null && fgc == null) {
            rs.add(null);
            continue;
          }
          TextPainter? tp;
          if (fgc != null) {
            final ck = Object.hash(i, j, fgc.hashCode);
            tp = _col[ck];
            if (tp == null) {
              tp = _QcfStore.word(d.page, x.code, fgc);
              _col[ck] = tp;
            }
          }
          rs.add(_QWStyle(bgc, tp));
          key = (key * 31 + (bgc?.hashCode ?? 0)) & 0x3fffffff;
          key = (key * 31 + (fgc?.hashCode ?? 0) + i * 131 + j) & 0x3fffffff;
        }
      } else if (r.kind == 1) {
        final bh = math.min(geom.pitch * 0.94, 50.0);
        over.add(Positioned(
          left: 0,
          top: rowTop,
          width: geom.w,
          height: geom.pitch,
          child: Center(child: _SurahBanner(r.surah, bh)),
        ));
      } else {
        final f = geom.f;
        final Widget line;
        if (_bismFont && _QcfStore.bism.isNotEmpty) {
          final b = TextStyle(
              fontFamily: _QcfStore.family(1),
              fontSize: f * 1.15,
              height: 1.0,
              color: ink);
          line = Row(
            mainAxisSize: MainAxisSize.min,
            textDirection: TextDirection.rtl,
            children: [
              for (var k = 0; k < _QcfStore.bism.length; k++) ...[
                if (k > 0) SizedBox(width: f * 0.3),
                Text(
                  _QcfStore.bism[k],
                  style: b,
                  textDirection: TextDirection.rtl,
                  textScaler: TextScaler.noScaling,
                  softWrap: false,
                ),
              ],
            ],
          );
        } else {
          line = Text(
            'بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ',
            textDirection: TextDirection.rtl,
            style: TextStyle(
              fontSize: f,
              height: 1.0,
              color: ink,
              fontFamily: _quranFont,
              fontFamilyFallback: _arFonts,
            ),
          );
        }
        over.add(Positioned(
          left: 0,
          top: rowTop,
          width: geom.w,
          height: geom.pitch,
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: line),
          ),
        ));
      }
      styles.add(rs);
    }

    return SizedBox(
      width: geom.w,
      height: geom.h,
      child: Stack(
        children: [
          GestureDetector(
            onTapUp: (e) => _tapWord(e.localPosition, d, geom),
            onLongPressStart: (e) => _longPress(e.localPosition, d, geom),
            child: CustomPaint(
              size: Size(geom.w, geom.h),
              isComplex: true,
              painter: _QPagePainter(geom, styles, key),
            ),
          ),
          ...over,
        ],
      ),
    );
  }
}

void _showAyahSheet(BuildContext context, int surah, Ayah a) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      return SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([audio, settings]),
          builder: (ctx, _) {
            final active = audio.surah == surah && audio.ayah == a.n;
            final tr = a.tr(settings.tr);
            return ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.7),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _Badge(a.n, size: 34),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${kSurahs[surah - 1].ar} • ئایەتی ${a.n}',
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          tooltip: 'نیشانەکردن',
                          onPressed: () => settings.toggleMark(surah, a.n),
                          icon: Icon(
                            settings.isMarked(surah, a.n)
                                ? Icons.bookmark
                                : Icons.bookmark_border,
                            color: _gold,
                            size: 30,
                          ),
                        ),
                        IconButton(
                          tooltip: 'گوێگرتن',
                          onPressed: () =>
                              active ? audio.toggle() : audio.play(surah, a.n),
                          icon: Icon(
                            active && audio.playing
                                ? Icons.pause_circle
                                : Icons.play_circle,
                            color: _gold,
                            size: 40,
                          ),
                        ),
                      ],
                    ),
                    const Divider(height: 22),
                    Text(
                      a.ar,
                      textAlign: TextAlign.center,
                      textDirection: TextDirection.rtl,
                      style: TextStyle(
                        fontSize: 26,
                        height: 2.0,
                        color: _inkColor(ctx),
                        fontFamily: _quranFont,
                        fontFamilyFallback: _arFonts,
                      ),
                    ),
                    if (settings.tr != Tr.none) ...[
                      const Divider(height: 22),
                      Text(
                        (tr == null || tr.isEmpty)
                            ? '(ئەم وەرگێڕانە بۆ ئەم ئایەتە بەردەست نییە)'
                            : tr,
                        textDirection: TextDirection.rtl,
                        style: TextStyle(
                          fontSize: (settings.arabicSize * 0.6)
                              .clamp(14.0, 24.0)
                              .toDouble(),
                          height: 1.7,
                          color: _mutedColor(ctx),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

// ============================================================
//  Dashboard (home screen) with 5 cards
//  1 قوُڕئانی پیرۆز   2 مایک و لیڤڵەکان   3 قیبلەنما
//  4 زیکرەکان          5 کاتەکانی بانگ
// ============================================================
String _two(int n) => n < 10 ? '0$n' : '$n';
String _hm(DateTime? t) => t == null ? '--:--' : '${_two(t.hour)}:${_two(t.minute)}';

String _hms(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  return '${_two(s ~/ 3600)}:${_two((s % 3600) ~/ 60)}:${_two(s % 60)}';
}

const List<String> _lvShort = ['سووک', 'مامناوەند', 'قورس'];

// ---------- places (offline list, no GPS permission needed) ----------
class PrayCity {
  final String ku;
  final double lat;
  final double lng;

  /// true = times follow the Kurdistan Awqaf timetables (see PrayerCalc).
  final bool awqaf;

  // Awqaf calibration, in minutes, added to the astronomical sunrise / noon /
  // Asr / sunset. The "s*" values are the extra minutes in mid-summer.
  final double dRise, dNoon, dAsr, dSet;
  final double sRise, sNoon, sAsr, sSet;

  // Fajr = sunrise - fajrGap, Isha = sunset + ishaGap (minutes, winter value;
  // sFajr / sIsha = extra minutes in mid-summer).
  final double fajrGap, ishaGap, sFajr, sIsha;

  /// Fixed UTC offset of the city (Iraq / Kurdistan = Asia/Baghdad = UTC+3, no
  /// DST). null = follow the phone's own time zone.
  final double? tz;

  const PrayCity(
    this.ku,
    this.lat,
    this.lng, {
    this.awqaf = false,
    this.dRise = 0,
    this.dNoon = 6,
    this.dAsr = 0.7,
    this.dSet = 8,
    this.sRise = 0,
    this.sNoon = 0,
    this.sAsr = 0,
    this.sSet = 0,
    this.fajrGap = 82,
    this.ishaGap = 76,
    this.sFajr = 4,
    this.sIsha = 4,
    this.tz,
  });
}

// Kurdistan Region cities only (Awqaf timetable). The first four are measured
// against the official timetables; the others borrow the default Awqaf
// calibration until their real days are added (assets/prayer_times.json).
// Coordinates of the newer towns are approximate: they only matter for days
// that are missing from the timetable (the engine fallback).
final List<PrayCity> kPrayCities = [
  // --- measured against the official Awqaf timetables ---
  PrayCity('هەولێر', 36.1912, 44.0092,
      awqaf: true,
      dRise: 5, dNoon: 8, dAsr: 3, dSet: 4.5,
      sRise: 6, sNoon: 3, sAsr: 8,
      fajrGap: 85, ishaGap: 75, sFajr: 15, sIsha: 0),
  PrayCity('سلێمانی', 35.5613, 45.4308, awqaf: true),
  PrayCity('دهۆک', 36.8672, 42.9989, awqaf: true),
  PrayCity('کەرکووک', 35.4681, 44.3922,
      awqaf: true,
      dRise: -3, dNoon: 5, dAsr: 3.5, dSet: 6, fajrGap: 83),
  PrayCity('هەڵەبجە', 35.1778, 45.9861, awqaf: true),
  PrayCity('شارەزور', 35.3500, 45.7500, awqaf: true),
  PrayCity('سەیدسادق', 35.3600, 45.8850, awqaf: true),
  PrayCity('پێنجوێن', 35.6200, 45.9500, awqaf: true),
  PrayCity('عەربەت', 35.4450, 45.5700, awqaf: true),
  PrayCity('ڕانیە', 36.2547, 44.8836,
      awqaf: true, dNoon: 7, dAsr: 2.5, dSet: 9),
  PrayCity('زاخۆ', 37.1439, 42.6872, awqaf: true),
  PrayCity('کەلار', 34.6275, 45.3197, awqaf: true),
  PrayCity('دەربەندیخان', 35.1100, 45.6967, awqaf: true),
  PrayCity('کفری', 34.6867, 44.9667, awqaf: true),
  PrayCity('بازیان', 35.5800, 45.1000, awqaf: true),
  PrayCity('چەمچەماڵ', 35.5292, 44.8325, awqaf: true),
  PrayCity('دوکان', 35.9500, 44.9833, awqaf: true),
  PrayCity('قەڵادزێ', 36.1833, 45.1333, awqaf: true),
  PrayCity('کۆیە', 36.0833, 44.6333, awqaf: true),
  PrayCity('سۆران', 36.6500, 44.5333, awqaf: true),
];

/// Chosen city + Asr school, kept on the phone.
class LocPrefs extends ChangeNotifier {
  int city = 0;
  bool hanafi = false; // Kurds are mostly Shafi'i: Asr when shadow = 1x

  /// Fine-tuning in whole minutes for each time (fajr, sunrise, dhuhr, asr,
  /// maghrib, isha), -30..+30. Added on top of every time (official or
  /// calculated) so the app can be matched to the local mosque timetable.
  final List<int> offset = List<int>.filled(6, 0);
  bool get hasOffsets => offset.any((e) => e != 0);
  bool _loaded = false;
  Timer? _midnight;

  PrayCity get c => kPrayCities[city];

  /// Fires a few seconds after every midnight so each screen that listens to
  /// locPrefs re-reads DateTime.now() and shows the new day's times without
  /// an app restart (the 1 s / 30 s timers do the same; this is the guarantee).
  void _armMidnight() {
    _midnight?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1, 0, 0, 5);
    _midnight = Timer(next.difference(now), () {
      notifyListeners();
      _armMidnight();
    });
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    _armMidnight();
    try {
      final p = await SharedPreferences.getInstance();
      final name = p.getString('pcityName');
      final idx =
          name == null ? -1 : kPrayCities.indexWhere((e) => e.ku == name);
      city = idx < 0 ? 0 : idx;
      hanafi = false; // Shafi'i only: the Asr toggle was removed from the screen
      for (var i = 0; i < 6; i++) {
        offset[i] = (p.getInt('poff$i') ?? 0).clamp(-30, 30).toInt();
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setCity(int i) async {
    city = i.clamp(0, kPrayCities.length - 1).toInt();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('pcityName', kPrayCities[city].ku);
    } catch (_) {}
  }

  Future<void> setOffset(int i, int minutes) async {
    offset[i] = minutes.clamp(-30, 30).toInt();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('poff$i', offset[i]);
    } catch (_) {}
  }

  Future<void> resetOffsets() async {
    for (var i = 0; i < 6; i++) {
      offset[i] = 0;
    }
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      for (var i = 0; i < 6; i++) {
        await p.remove('poff$i');
      }
    } catch (_) {}
  }

}

final LocPrefs locPrefs = LocPrefs();

Future<void> _pickCity(BuildContext context) async {
  final i = await showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.of(ctx).size.height * 0.7,
      child: ListView.builder(
        itemCount: kPrayCities.length,
        itemBuilder: (ctx, i) => ListTile(
          leading: Icon(
            i == locPrefs.city ? Icons.radio_button_checked : Icons.location_city,
            color: _gold,
          ),
          title: Text(kPrayCities[i].ku, style: const TextStyle(fontSize: 18)),
          onTap: () => Navigator.of(ctx).pop(i),
        ),
      ),
    ),
  );
  if (i != null) locPrefs.setCity(i);
}

// ---------- Qibla maths ----------
// Kaaba (centre of the Masjid al-Haram) and the WGS84 ellipsoid.
const double _kaabaLat = 21.422487;
const double _kaabaLng = 39.826206;
const double _wgsA = 6378137.0;
const double _wgsF = 1 / 298.257223563;
const double _wgsB = 6356752.314245;

/// Shortest path (geodesic) from a place to the Kaaba on the WGS84 ellipsoid
/// (Vincenty inverse). Returns [true bearing in degrees from true north,
/// distance in metres]. More exact than the spherical formula (which can be
/// off by ~0.1-0.2 degrees at this distance).
List<double> _geodesicToKaaba(double lat, double lng) {
  const rad = math.pi / 180;
  final l = (_kaabaLng - lng) * rad;
  final u1 = math.atan((1 - _wgsF) * math.tan(lat * rad));
  final u2 = math.atan((1 - _wgsF) * math.tan(_kaabaLat * rad));
  final sinU1 = math.sin(u1), cosU1 = math.cos(u1);
  final sinU2 = math.sin(u2), cosU2 = math.cos(u2);
  var lambda = l;
  var sinSigma = 0.0, cosSigma = 0.0, sigma = 0.0;
  var cos2Alpha = 0.0, cos2SigmaM = 0.0;
  var ok = false;
  for (var i = 0; i < 100; i++) {
    final sinL = math.sin(lambda), cosL = math.cos(lambda);
    final x = cosU2 * sinL;
    final y = cosU1 * sinU2 - sinU1 * cosU2 * cosL;
    sinSigma = math.sqrt(x * x + y * y);
    if (sinSigma == 0) return [0.0, 0.0]; // standing on the Kaaba
    cosSigma = sinU1 * sinU2 + cosU1 * cosU2 * cosL;
    sigma = math.atan2(sinSigma, cosSigma);
    final sinAlpha = cosU1 * cosU2 * sinL / sinSigma;
    cos2Alpha = 1 - sinAlpha * sinAlpha;
    cos2SigmaM = cos2Alpha == 0 ? 0.0 : cosSigma - 2 * sinU1 * sinU2 / cos2Alpha;
    final c = _wgsF / 16 * cos2Alpha * (4 + _wgsF * (4 - 3 * cos2Alpha));
    final prev = lambda;
    lambda = l +
        (1 - c) *
            _wgsF *
            sinAlpha *
            (sigma +
                c *
                    sinSigma *
                    (cos2SigmaM +
                        c * cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM)));
    if ((lambda - prev).abs() < 1e-12) {
      ok = true;
      break;
    }
  }
  if (!ok) {
    // spherical fallback (never expected for places this close)
    final p1 = lat * rad, p2 = _kaabaLat * rad, dl = l;
    final br = math.atan2(math.sin(dl),
        math.cos(p1) * math.tan(p2) - math.sin(p1) * math.cos(dl));
    final dLat = p2 - p1;
    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
    return [
      (br / rad + 360) % 360,
      2 * 6371000.0 * math.atan2(math.sqrt(h), math.sqrt(1 - h)),
    ];
  }
  final uSq = cos2Alpha * (_wgsA * _wgsA - _wgsB * _wgsB) / (_wgsB * _wgsB);
  final bigA =
      1 + uSq / 16384 * (4096 + uSq * (-768 + uSq * (320 - 175 * uSq)));
  final bigB = uSq / 1024 * (256 + uSq * (-128 + uSq * (74 - 47 * uSq)));
  final dSigma = bigB *
      sinSigma *
      (cos2SigmaM +
          bigB /
              4 *
              (cosSigma * (-1 + 2 * cos2SigmaM * cos2SigmaM) -
                  bigB /
                      6 *
                      cos2SigmaM *
                      (-3 + 4 * sinSigma * sinSigma) *
                      (-3 + 4 * cos2SigmaM * cos2SigmaM)));
  final meters = _wgsB * bigA * (sigma - dSigma);
  final a1 = math.atan2(cosU2 * math.sin(lambda),
      cosU1 * sinU2 - sinU1 * cosU2 * math.cos(lambda));
  return [(a1 / rad + 360) % 360, meters];
}

/// Qibla direction in degrees clockwise from TRUE north.
double qiblaBearing(double lat, double lng) => _geodesicToKaaba(lat, lng)[0];

/// Distance to the Kaaba in kilometres.
double distanceToKaaba(double lat, double lng) =>
    _geodesicToKaaba(lat, lng)[1] / 1000;

/// Magnetic declination in degrees (+ = magnetic north lies EAST of true
/// north) for the Kurdistan Region and the area around it (lat 33-38, lng
/// 41-48), including the yearly drift (~+0.12 deg/yr). The phone's compass
/// points to MAGNETIC north, the Qibla bearing is from TRUE north, so this
/// value must be added to the compass heading. Accuracy about +-0.7 deg
/// (the model itself changes only ~0.5 deg over the whole region).
double magneticDeclination(double lat, double lng, DateTime when) {
  final year = when.year + (when.month - 1) / 12.0;
  return 5.9 +
      0.10 * (lat - 35.8) -
      0.10 * (lng - 44.5) +
      0.12 * (year - 2026.0);
}

/// Same as [magneticDeclination], but null outside the area the model is
/// valid for (Kurdistan Region and its surroundings). Outside it the value
/// would be a guess, so the compass must not claim to be exact there.
double? magneticDeclinationOrNull(double lat, double lng, DateTime when) {
  if (lat < 32 || lat > 39 || lng < 40 || lng > 49) return null;
  return magneticDeclination(lat, lng, when);
}

// ---------- prayer times maths (works offline) ----------
const List<String> kPrayerNames = [
  'بەیانی (فەجر)',
  'خۆرهەڵات',
  'نیوەڕۆ (ظوهر)',
  'عەسر',
  'ئێوارە (مەغریب)',
  'خەوتنان (عیشا)',
];
const List<String> kPrayerShort = [
  'بەیانی',
  'خۆرهەڵات',
  'نیوەڕۆ',
  'عەسر',
  'ئێوارە',
  'خەوتنان',
];
const List<IconData> kPrayerIcons = [
  Icons.nights_stay,
  Icons.wb_twilight,
  Icons.wb_sunny,
  Icons.wb_sunny_outlined,
  Icons.wb_twilight,
  Icons.bedtime,
];

class PrayerDay {
  final DateTime? fajr, sunrise, dhuhr, asr, maghrib, isha;
  const PrayerDay(
      this.fajr, this.sunrise, this.dhuhr, this.asr, this.maghrib, this.isha);
  List<DateTime?> get list => [fajr, sunrise, dhuhr, asr, maghrib, isha];
}

class NextPrayer {
  final int index;
  final DateTime time;
  const NextPrayer(this.index, this.time);
}

/// Official Awqaf schedule, one table per city.
///   city name (PrayCity.ku) -> { 'MM-DD' -> [fajr, sunrise, dhuhr, asr, maghrib, isha] }
/// Times are 24h 'HH:MM' (Asia/Baghdad clock). A day found here is shown exactly as written (no
/// calculation, no drift); in Hanafi mode only Asr is moved. A day that is missing falls back to the calibrated
/// engine in PrayerCalc, so the app always works, even with an empty table.
/// The key has no year: one table serves every year (29 Feb has no entry
/// unless you add '02-29', so it uses the engine).
///
/// IMPORTANT: only days copied from the official Awqaf timetables belong
/// here. The days below are the ones I could verify (29/10/2026 from the
/// Awqaf app photos; the other days from the published Awqaf timetables).
/// Cities with an empty table use the engine until their days are added.
final Map<String, Map<String, List<String>>> kAwqafSchedule = {
  'سلێمانی': {
    '06-01': ['03:18', '04:44', '12:02', '15:46', '19:16', '20:36'],
    '06-02': ['03:18', '04:44', '12:02', '15:46', '19:17', '20:37'],
    '06-03': ['03:17', '04:43', '12:03', '15:46', '19:17', '20:37'],
    '06-05': ['03:17', '04:43', '12:03', '15:46', '19:19', '20:39'],
    '06-06': ['03:17', '04:43', '12:03', '15:47', '19:19', '20:39'],
    '06-07': ['03:17', '04:43', '12:03', '15:47', '19:20', '20:40'],
    '06-08': ['03:16', '04:42', '12:03', '15:47', '19:20', '20:40'],
    '10-27': ['04:54', '06:16', '11:48', '14:45', '17:17', '18:33'],
    '10-29': ['04:55', '06:17', '11:48', '14:44', '17:15', '18:31'],
  },
  'سەیدسادق': {
    '10-29': ['04:53', '06:15', '11:46', '14:42', '17:13', '18:29'],
  },
  'هەولێر': {
    '06-01': ['03:18', '04:59', '12:13', '16:03', '19:20', '20:35'],
    '06-02': ['03:18', '04:59', '12:13', '16:03', '19:20', '20:35'],
    '06-03': ['03:17', '04:58', '12:13', '16:03', '19:21', '20:36'],
    '06-05': ['03:17', '04:58', '12:13', '16:04', '19:21', '20:36'],
    '06-06': ['03:17', '04:57', '12:14', '16:04', '19:22', '20:37'],
    '06-07': ['03:17', '04:57', '12:14', '16:04', '19:22', '20:37'],
    '06-08': ['03:16', '04:57', '12:14', '16:04', '19:23', '20:38'],
    '10-02': ['04:36', '06:05', '12:04', '15:17', '17:53', '19:08'],
    '10-03': ['04:37', '06:06', '12:03', '15:16', '17:51', '19:06'],
    '10-04': ['04:38', '06:06', '12:03', '15:14', '17:49', '19:04'],
    '10-05': ['04:38', '06:07', '12:03', '15:13', '17:47', '19:02'],
    '10-06': ['04:39', '06:07', '12:01', '15:12', '17:45', '19:00'],
    '10-07': ['04:40', '06:08', '12:01', '15:12', '17:44', '18:59'],
    '10-27': ['05:02', '06:27', '11:56', '14:52', '17:18', '18:33'],
  },
  'کەرکووک': {
    '02-03': ['05:34', '06:57', '12:21', '15:14', '17:38', '18:54'],
    '02-10': ['05:28', '06:51', '12:22', '15:19', '17:45', '19:01'],
    '02-11': ['05:27', '06:50', '12:22', '15:20', '17:46', '19:02'],
  },
  'ڕانیە': {
    '03-01': ['05:09', '06:31', '12:20', '15:28', '18:04', '19:20'],
    '03-02': ['05:07', '06:29', '12:19', '15:29', '18:05', '19:21'],
    '03-03': ['05:06', '06:28', '12:19', '15:29', '18:06', '19:22'],
    '03-06': ['05:02', '06:24', '12:18', '15:31', '18:09', '19:25'],
    '03-07': ['05:01', '06:23', '12:18', '15:31', '18:10', '19:26'],
    '03-08': ['05:00', '06:22', '12:18', '15:32', '18:11', '19:27'],
    '03-09': ['04:59', '06:21', '12:18', '15:32', '18:12', '19:28'],
    '03-11': ['04:56', '06:17', '12:17', '15:33', '18:13', '19:29'],
    '03-12': ['04:55', '06:16', '12:17', '15:34', '18:14', '19:30'],
  },
  // No verified Awqaf days yet: these use the engine until you add days.
  // (Halabja: full year added; its sunrise column is calculated, the rest is from the timetable.)
  'دهۆک': {},
  'هەڵەبجە': {
    '01-01': ['05:36', '07:05', '12:05', '14:39', '17:00', '18:17'],
    '01-02': ['05:36', '07:05', '12:05', '14:40', '17:01', '18:18'],
    '01-03': ['05:36', '07:05', '12:06', '14:41', '17:02', '18:19'],
    '01-04': ['05:36', '07:05', '12:06', '14:42', '17:02', '18:19'],
    '01-05': ['05:36', '07:05', '12:07', '14:43', '17:03', '18:20'],
    '01-06': ['05:36', '07:05', '12:07', '14:43', '17:04', '18:21'],
    '01-07': ['05:36', '07:05', '12:08', '14:44', '17:05', '18:22'],
    '01-08': ['05:37', '07:05', '12:08', '14:45', '17:06', '18:23'],
    '01-09': ['05:37', '07:05', '12:08', '14:46', '17:07', '18:24'],
    '01-10': ['05:37', '07:05', '12:09', '14:47', '17:08', '18:25'],
    '01-11': ['05:37', '07:05', '12:09', '14:48', '17:09', '18:26'],
    '01-12': ['05:38', '07:05', '12:10', '14:48', '17:10', '18:27'],
    '01-13': ['05:38', '07:04', '12:10', '14:49', '17:10', '18:28'],
    '01-14': ['05:38', '07:04', '12:10', '14:50', '17:11', '18:29'],
    '01-15': ['05:38', '07:04', '12:10', '14:51', '17:12', '18:30'],
    '01-16': ['05:39', '07:04', '12:11', '14:52', '17:13', '18:31'],
    '01-17': ['05:39', '07:03', '12:11', '14:53', '17:14', '18:32'],
    '01-18': ['05:39', '07:03', '12:12', '14:54', '17:15', '18:33'],
    '01-19': ['05:40', '07:03', '12:12', '14:55', '17:16', '18:34'],
    '01-20': ['05:40', '07:02', '12:12', '14:56', '17:17', '18:35'],
    '01-21': ['05:39', '07:02', '12:13', '14:56', '17:18', '18:36'],
    '01-22': ['05:39', '07:01', '12:13', '14:57', '17:19', '18:37'],
    '01-23': ['05:38', '07:01', '12:13', '14:58', '17:20', '18:38'],
    '01-24': ['05:38', '07:00', '12:14', '14:59', '17:21', '18:39'],
    '01-25': ['05:37', '07:00', '12:14', '15:00', '17:22', '18:40'],
    '01-26': ['05:36', '06:59', '12:14', '15:01', '17:23', '18:41'],
    '01-27': ['05:35', '06:59', '12:14', '15:02', '17:24', '18:42'],
    '01-28': ['05:35', '06:58', '12:14', '15:03', '17:25', '18:42'],
    '01-29': ['05:34', '06:57', '12:15', '15:04', '17:27', '18:43'],
    '01-30': ['05:34', '06:57', '12:15', '15:04', '17:28', '18:44'],
    '01-31': ['05:33', '06:56', '12:15', '15:05', '17:29', '18:45'],
    '02-01': ['05:32', '06:55', '12:15', '15:06', '17:30', '18:45'],
    '02-02': ['05:31', '06:54', '12:15', '15:07', '17:31', '18:46'],
    '02-03': ['05:31', '06:54', '12:15', '15:08', '17:32', '18:47'],
    '02-04': ['05:30', '06:53', '12:15', '15:09', '17:33', '18:48'],
    '02-05': ['05:29', '06:52', '12:15', '15:09', '17:34', '18:49'],
    '02-06': ['05:28', '06:51', '12:15', '15:10', '17:35', '18:50'],
    '02-07': ['05:27', '06:50', '12:15', '15:11', '17:36', '18:50'],
    '02-08': ['05:26', '06:49', '12:15', '15:12', '17:37', '18:51'],
    '02-09': ['05:25', '06:48', '12:15', '15:13', '17:38', '18:52'],
    '02-10': ['05:25', '06:47', '12:15', '15:14', '17:39', '18:53'],
    '02-11': ['05:24', '06:46', '12:15', '15:14', '17:40', '18:54'],
    '02-12': ['05:23', '06:45', '12:15', '15:15', '17:41', '18:55'],
    '02-13': ['05:22', '06:44', '12:15', '15:16', '17:42', '18:56'],
    '02-14': ['05:21', '06:43', '12:15', '15:17', '17:43', '18:57'],
    '02-15': ['05:20', '06:42', '12:15', '15:17', '17:44', '18:58'],
    '02-16': ['05:19', '06:41', '12:15', '15:18', '17:45', '18:59'],
    '02-17': ['05:18', '06:40', '12:15', '15:19', '17:46', '19:00'],
    '02-18': ['05:16', '06:39', '12:15', '15:19', '17:47', '19:01'],
    '02-19': ['05:15', '06:38', '12:15', '15:20', '17:48', '19:02'],
    '02-20': ['05:13', '06:37', '12:15', '15:21', '17:49', '19:03'],
    '02-21': ['05:12', '06:35', '12:15', '15:22', '17:50', '19:04'],
    '02-22': ['05:11', '06:34', '12:15', '15:22', '17:51', '19:04'],
    '02-23': ['05:09', '06:33', '12:15', '15:23', '17:52', '19:05'],
    '02-24': ['05:08', '06:32', '12:15', '15:23', '17:53', '19:06'],
    '02-25': ['05:06', '06:31', '12:14', '15:24', '17:54', '19:07'],
    '02-26': ['05:05', '06:29', '12:14', '15:25', '17:55', '19:08'],
    '02-27': ['05:04', '06:28', '12:14', '15:25', '17:56', '19:09'],
    '02-28': ['05:03', '06:27', '12:14', '15:26', '17:57', '19:10'],
    '02-29': ['05:02', '06:27', '12:14', '15:26', '17:57', '19:10'],
    '03-01': ['05:02', '06:26', '12:14', '15:26', '17:57', '19:10'],
    '03-02': ['05:01', '06:24', '12:14', '15:27', '17:58', '19:11'],
    '03-03': ['04:59', '06:23', '12:13', '15:27', '17:59', '19:12'],
    '03-04': ['04:58', '06:22', '12:13', '15:28', '18:00', '19:12'],
    '03-05': ['04:57', '06:20', '12:13', '15:28', '18:00', '19:13'],
    '03-06': ['04:55', '06:19', '12:13', '15:29', '18:01', '19:14'],
    '03-07': ['04:54', '06:18', '12:13', '15:29', '18:02', '19:15'],
    '03-08': ['04:53', '06:16', '12:12', '15:30', '18:03', '19:15'],
    '03-09': ['04:51', '06:15', '12:12', '15:30', '18:04', '19:16'],
    '03-10': ['04:50', '06:14', '12:12', '15:31', '18:05', '19:17'],
    '03-11': ['04:49', '06:12', '12:11', '15:31', '18:06', '19:18'],
    '03-12': ['04:48', '06:11', '12:11', '15:32', '18:07', '19:18'],
    '03-13': ['04:47', '06:10', '12:11', '15:32', '18:08', '19:19'],
    '03-14': ['04:46', '06:08', '12:11', '15:33', '18:09', '19:20'],
    '03-15': ['04:44', '06:07', '12:10', '15:33', '18:10', '19:21'],
    '03-16': ['04:43', '06:05', '12:10', '15:33', '18:10', '19:22'],
    '03-17': ['04:41', '06:04', '12:10', '15:34', '18:11', '19:22'],
    '03-18': ['04:40', '06:03', '12:10', '15:34', '18:12', '19:23'],
    '03-19': ['04:39', '06:01', '12:09', '15:34', '18:13', '19:24'],
    '03-20': ['04:37', '06:00', '12:09', '15:35', '18:14', '19:25'],
    '03-21': ['04:35', '05:58', '12:09', '15:35', '18:15', '19:26'],
    '03-22': ['04:34', '05:57', '12:08', '15:35', '18:15', '19:27'],
    '03-23': ['04:33', '05:56', '12:08', '15:36', '18:16', '19:27'],
    '03-24': ['04:31', '05:54', '12:08', '15:36', '18:17', '19:28'],
    '03-25': ['04:30', '05:53', '12:08', '15:36', '18:18', '19:29'],
    '03-26': ['04:29', '05:51', '12:07', '15:36', '18:19', '19:30'],
    '03-27': ['04:28', '05:50', '12:07', '15:37', '18:19', '19:30'],
    '03-28': ['04:27', '05:48', '12:07', '15:37', '18:20', '19:31'],
    '03-29': ['04:25', '05:47', '12:06', '15:37', '18:21', '19:32'],
    '03-30': ['04:23', '05:46', '12:06', '15:37', '18:22', '19:33'],
    '03-31': ['04:22', '05:44', '12:06', '15:38', '18:23', '19:33'],
    '04-01': ['04:21', '05:43', '12:05', '15:38', '18:23', '19:34'],
    '04-02': ['04:20', '05:41', '12:05', '15:38', '18:24', '19:35'],
    '04-03': ['04:18', '05:40', '12:05', '15:38', '18:25', '19:35'],
    '04-04': ['04:17', '05:39', '12:05', '15:38', '18:26', '19:36'],
    '04-05': ['04:15', '05:37', '12:04', '15:39', '18:27', '19:37'],
    '04-06': ['04:14', '05:36', '12:04', '15:39', '18:28', '19:38'],
    '04-07': ['04:13', '05:35', '12:04', '15:39', '18:28', '19:39'],
    '04-08': ['04:11', '05:33', '12:03', '15:39', '18:29', '19:40'],
    '04-09': ['04:10', '05:32', '12:03', '15:39', '18:30', '19:40'],
    '04-10': ['04:08', '05:30', '12:03', '15:39', '18:31', '19:41'],
    '04-11': ['04:07', '05:29', '12:03', '15:40', '18:32', '19:42'],
    '04-12': ['04:05', '05:28', '12:02', '15:40', '18:32', '19:43'],
    '04-13': ['04:04', '05:27', '12:02', '15:40', '18:33', '19:44'],
    '04-14': ['04:02', '05:25', '12:02', '15:40', '18:34', '19:44'],
    '04-15': ['04:01', '05:24', '12:02', '15:40', '18:35', '19:45'],
    '04-16': ['04:00', '05:23', '12:01', '15:40', '18:36', '19:46'],
    '04-17': ['03:59', '05:21', '12:01', '15:41', '18:37', '19:47'],
    '04-18': ['03:58', '05:20', '12:01', '15:41', '18:37', '19:48'],
    '04-19': ['03:56', '05:19', '12:01', '15:41', '18:38', '19:49'],
    '04-20': ['03:55', '05:18', '12:01', '15:41', '18:39', '19:49'],
    '04-21': ['03:53', '05:16', '12:00', '15:41', '18:40', '19:50'],
    '04-22': ['03:53', '05:15', '12:00', '15:41', '18:41', '19:51'],
    '04-23': ['03:50', '05:14', '12:00', '15:41', '18:42', '19:52'],
    '04-24': ['03:49', '05:13', '12:00', '15:41', '18:42', '19:53'],
    '04-25': ['03:48', '05:12', '12:00', '15:42', '18:43', '19:54'],
    '04-26': ['03:45', '05:10', '11:59', '15:42', '18:44', '19:54'],
    '04-27': ['03:44', '05:09', '11:59', '15:42', '18:45', '19:55'],
    '04-28': ['03:43', '05:08', '11:59', '15:42', '18:46', '19:56'],
    '04-29': ['03:41', '05:07', '11:59', '15:42', '18:47', '19:57'],
    '04-30': ['03:40', '05:06', '11:59', '15:42', '18:48', '19:57'],
    '05-01': ['03:39', '05:05', '11:59', '15:42', '18:48', '19:58'],
    '05-02': ['03:38', '05:04', '11:59', '15:42', '18:49', '19:59'],
    '05-03': ['03:37', '05:03', '11:58', '15:42', '18:50', '20:00'],
    '05-04': ['03:36', '05:02', '11:58', '15:42', '18:51', '20:01'],
    '05-05': ['03:35', '05:01', '11:58', '15:43', '18:52', '20:02'],
    '05-06': ['03:34', '05:00', '11:58', '15:43', '18:53', '20:03'],
    '05-07': ['03:33', '04:59', '11:58', '15:43', '18:53', '20:03'],
    '05-08': ['03:32', '04:58', '11:58', '15:43', '18:54', '20:04'],
    '05-09': ['03:31', '04:57', '11:58', '15:43', '18:55', '20:05'],
    '05-10': ['03:31', '04:56', '11:58', '15:43', '18:56', '20:06'],
    '05-11': ['03:30', '04:55', '11:58', '15:43', '18:57', '20:07'],
    '05-12': ['03:29', '04:54', '11:58', '15:43', '18:58', '20:08'],
    '05-13': ['03:28', '04:54', '11:58', '15:44', '18:58', '20:09'],
    '05-14': ['03:27', '04:53', '11:58', '15:44', '18:59', '20:10'],
    '05-15': ['03:26', '04:52', '11:58', '15:44', '19:00', '20:11'],
    '05-16': ['03:25', '04:51', '11:58', '15:44', '19:00', '20:12'],
    '05-17': ['03:24', '04:51', '11:58', '15:44', '19:01', '20:13'],
    '05-18': ['03:23', '04:50', '11:58', '15:44', '19:02', '20:14'],
    '05-19': ['03:22', '04:49', '11:58', '15:44', '19:03', '20:15'],
    '05-20': ['03:21', '04:49', '11:58', '15:45', '19:04', '20:15'],
    '05-21': ['03:20', '04:48', '11:58', '15:45', '19:05', '20:17'],
    '05-22': ['03:20', '04:47', '11:58', '15:45', '19:05', '20:18'],
    '05-23': ['03:19', '04:47', '11:58', '15:45', '19:04', '20:19'],
    '05-24': ['03:18', '04:46', '11:58', '15:45', '19:07', '20:20'],
    '05-25': ['03:17', '04:46', '11:58', '15:45', '19:08', '20:21'],
    '05-26': ['03:16', '04:45', '11:58', '15:45', '19:08', '20:22'],
    '05-27': ['03:16', '04:45', '11:58', '15:46', '19:09', '20:23'],
    '05-28': ['03:15', '04:44', '11:59', '15:46', '19:10', '20:24'],
    '05-29': ['03:15', '04:44', '11:59', '15:46', '19:10', '20:25'],
    '05-30': ['03:14', '04:44', '11:59', '15:46', '19:11', '20:26'],
    '05-31': ['03:14', '04:43', '11:59', '15:46', '19:12', '20:27'],
    '06-01': ['03:14', '04:43', '11:59', '15:47', '19:12', '20:28'],
    '06-02': ['03:13', '04:43', '11:59', '15:47', '19:13', '20:29'],
    '06-03': ['03:13', '04:42', '12:00', '15:47', '19:14', '20:29'],
    '06-04': ['03:13', '04:42', '12:00', '15:47', '19:14', '20:30'],
    '06-05': ['03:13', '04:42', '12:00', '15:47', '19:15', '20:31'],
    '06-06': ['03:12', '04:42', '12:00', '15:48', '19:15', '20:32'],
    '06-07': ['03:12', '04:41', '12:00', '15:48', '19:16', '20:32'],
    '06-08': ['03:12', '04:41', '12:00', '15:48', '19:16', '20:33'],
    '06-09': ['03:12', '04:41', '12:01', '15:48', '19:17', '20:34'],
    '06-10': ['03:12', '04:41', '12:01', '15:48', '19:17', '20:35'],
    '06-11': ['03:11', '04:41', '12:01', '15:49', '19:18', '20:36'],
    '06-12': ['03:11', '04:41', '12:01', '15:49', '19:18', '20:36'],
    '06-13': ['03:11', '04:41', '12:01', '15:49', '19:19', '20:37'],
    '06-14': ['03:11', '04:41', '12:02', '15:49', '19:19', '20:37'],
    '06-15': ['03:11', '04:41', '12:02', '15:49', '19:20', '20:37'],
    '06-16': ['03:11', '04:41', '12:02', '15:50', '19:20', '20:37'],
    '06-17': ['03:11', '04:41', '12:02', '15:50', '19:20', '20:38'],
    '06-18': ['03:11', '04:41', '12:02', '15:50', '19:20', '20:38'],
    '06-19': ['03:11', '04:42', '12:03', '15:50', '19:21', '20:38'],
    '06-20': ['03:11', '04:42', '12:03', '15:51', '19:21', '20:38'],
    '06-21': ['03:12', '04:42', '12:03', '15:51', '19:21', '20:38'],
    '06-22': ['03:12', '04:42', '12:03', '15:51', '19:21', '20:39'],
    '06-23': ['03:12', '04:42', '12:03', '15:51', '19:22', '20:39'],
    '06-24': ['03:13', '04:43', '12:04', '15:51', '19:22', '20:39'],
    '06-25': ['03:13', '04:43', '12:04', '15:52', '19:22', '20:39'],
    '06-26': ['03:14', '04:43', '12:04', '15:52', '19:22', '20:39'],
    '06-27': ['03:14', '04:44', '12:04', '15:52', '19:22', '20:39'],
    '06-28': ['03:14', '04:44', '12:05', '15:52', '19:22', '20:39'],
    '06-29': ['03:15', '04:44', '12:05', '15:53', '19:22', '20:39'],
    '06-30': ['03:15', '04:45', '12:05', '15:53', '19:22', '20:39'],
    '07-01': ['03:15', '04:45', '12:05', '15:53', '19:21', '20:39'],
    '07-02': ['03:16', '04:46', '12:05', '15:53', '19:21', '20:39'],
    '07-03': ['03:16', '04:46', '12:05', '15:53', '19:21', '20:38'],
    '07-04': ['03:17', '04:47', '12:06', '15:53', '19:21', '20:38'],
    '07-05': ['03:17', '04:47', '12:06', '15:53', '19:21', '20:38'],
    '07-06': ['03:18', '04:48', '12:06', '15:54', '19:20', '20:38'],
    '07-07': ['03:18', '04:48', '12:06', '15:54', '19:20', '20:37'],
    '07-08': ['03:19', '04:49', '12:06', '15:54', '19:20', '20:37'],
    '07-09': ['03:19', '04:49', '12:06', '15:54', '19:20', '20:37'],
    '07-10': ['03:20', '04:50', '12:06', '15:54', '19:19', '20:36'],
    '07-11': ['03:21', '04:51', '12:07', '15:54', '19:19', '20:36'],
    '07-12': ['03:21', '04:51', '12:07', '15:54', '19:20', '20:36'],
    '07-13': ['03:22', '04:52', '12:07', '15:54', '19:19', '20:35'],
    '07-14': ['03:22', '04:52', '12:07', '15:54', '19:19', '20:35'],
    '07-15': ['03:23', '04:53', '12:07', '15:55', '19:18', '20:34'],
    '07-16': ['03:24', '04:54', '12:07', '15:55', '19:18', '20:34'],
    '07-17': ['03:25', '04:54', '12:07', '15:55', '19:17', '20:33'],
    '07-18': ['03:26', '04:55', '12:07', '15:55', '19:17', '20:32'],
    '07-19': ['03:27', '04:56', '12:08', '15:55', '19:16', '20:31'],
    '07-20': ['03:27', '04:56', '12:08', '15:55', '19:16', '20:30'],
    '07-21': ['03:28', '04:57', '12:08', '15:54', '19:15', '20:30'],
    '07-22': ['03:29', '04:58', '12:08', '15:54', '19:14', '20:30'],
    '07-23': ['03:30', '04:59', '12:08', '15:54', '19:14', '20:29'],
    '07-24': ['03:31', '04:59', '12:08', '15:54', '19:13', '20:29'],
    '07-25': ['03:32', '05:00', '12:08', '15:54', '19:12', '20:28'],
    '07-26': ['03:33', '05:01', '12:08', '15:54', '19:12', '20:28'],
    '07-27': ['03:34', '05:01', '12:08', '15:54', '19:11', '20:27'],
    '07-28': ['03:35', '05:02', '12:08', '15:54', '19:10', '20:27'],
    '07-29': ['03:36', '05:03', '12:08', '15:54', '19:09', '20:26'],
    '07-30': ['03:37', '05:04', '12:08', '15:53', '19:08', '20:25'],
    '07-31': ['03:38', '05:04', '12:07', '15:53', '19:07', '20:24'],
    '08-01': ['03:39', '05:05', '12:07', '15:53', '19:06', '20:23'],
    '08-02': ['03:40', '05:06', '12:07', '15:53', '19:05', '20:22'],
    '08-03': ['03:40', '05:07', '12:07', '15:53', '19:04', '20:21'],
    '08-04': ['03:41', '05:07', '12:07', '15:52', '19:03', '20:20'],
    '08-05': ['03:41', '05:08', '12:07', '15:52', '19:02', '20:19'],
    '08-06': ['03:42', '05:09', '12:07', '15:51', '19:01', '20:18'],
    '08-07': ['03:43', '05:10', '12:07', '15:51', '19:00', '20:17'],
    '08-08': ['03:44', '05:10', '12:07', '15:51', '18:59', '20:16'],
    '08-09': ['03:45', '05:11', '12:07', '15:51', '18:58', '20:15'],
    '08-10': ['03:46', '05:12', '12:06', '15:50', '18:57', '20:14'],
    '08-11': ['03:47', '05:13', '12:06', '15:50', '18:56', '20:13'],
    '08-12': ['03:48', '05:14', '12:06', '15:50', '18:55', '20:12'],
    '08-13': ['03:49', '05:14', '12:06', '15:49', '18:54', '20:11'],
    '08-14': ['03:50', '05:15', '12:06', '15:49', '18:53', '20:10'],
    '08-15': ['03:51', '05:16', '12:06', '15:48', '18:52', '20:09'],
    '08-16': ['03:52', '05:17', '12:05', '15:48', '18:50', '20:08'],
    '08-17': ['03:52', '05:17', '12:05', '15:47', '18:48', '20:07'],
    '08-18': ['03:53', '05:18', '12:05', '15:47', '18:48', '20:06'],
    '08-19': ['03:54', '05:19', '12:05', '15:46', '18:47', '20:05'],
    '08-20': ['03:55', '05:20', '12:04', '15:46', '18:46', '20:04'],
    '08-21': ['03:55', '05:20', '12:04', '15:45', '18:44', '20:03'],
    '08-22': ['03:56', '05:21', '12:04', '15:45', '18:43', '20:02'],
    '08-23': ['03:57', '05:22', '12:04', '15:44', '18:42', '20:01'],
    '08-24': ['03:58', '05:23', '12:03', '15:44', '18:40', '20:00'],
    '08-25': ['03:59', '05:23', '12:03', '15:43', '18:39', '19:59'],
    '08-26': ['04:00', '05:24', '12:03', '15:42', '18:38', '19:56'],
    '08-27': ['04:01', '05:25', '12:03', '15:42', '18:36', '19:54'],
    '08-28': ['04:02', '05:26', '12:02', '15:41', '18:35', '19:53'],
    '08-29': ['04:03', '05:26', '12:02', '15:40', '18:34', '19:52'],
    '08-30': ['04:03', '05:27', '12:02', '15:40', '18:32', '19:50'],
    '08-31': ['04:04', '05:28', '12:01', '15:39', '18:31', '19:48'],
    '09-01': ['04:05', '05:29', '12:01', '15:38', '18:30', '19:46'],
    '09-02': ['04:05', '05:29', '12:01', '15:37', '18:28', '19:44'],
    '09-03': ['04:06', '05:30', '12:00', '15:37', '18:27', '19:42'],
    '09-04': ['04:07', '05:31', '12:00', '15:36', '18:25', '19:40'],
    '09-05': ['04:08', '05:32', '12:00', '15:35', '18:24', '19:38'],
    '09-06': ['04:08', '05:32', '11:59', '15:34', '18:23', '19:36'],
    '09-07': ['04:09', '05:33', '11:59', '15:34', '18:21', '19:35'],
    '09-08': ['04:10', '05:34', '11:59', '15:33', '18:20', '19:33'],
    '09-09': ['04:11', '05:34', '11:58', '15:32', '18:18', '19:31'],
    '09-10': ['04:12', '05:35', '11:58', '15:31', '18:17', '19:29'],
    '09-11': ['04:13', '05:36', '11:58', '15:30', '18:15', '19:28'],
    '09-12': ['04:14', '05:37', '11:57', '15:29', '18:14', '19:27'],
    '09-13': ['04:15', '05:37', '11:57', '15:28', '18:13', '19:25'],
    '09-14': ['04:15', '05:38', '11:57', '15:28', '18:11', '19:23'],
    '09-15': ['04:16', '05:39', '11:56', '15:27', '18:10', '19:22'],
    '09-16': ['04:17', '05:40', '11:56', '15:26', '18:08', '19:22'],
    '09-17': ['04:18', '05:40', '11:56', '15:25', '18:07', '19:20'],
    '09-18': ['04:18', '05:41', '11:55', '15:24', '18:05', '19:18'],
    '09-19': ['04:19', '05:42', '11:55', '15:23', '18:04', '19:16'],
    '09-20': ['04:20', '05:43', '11:55', '15:22', '18:02', '19:15'],
    '09-21': ['04:21', '05:43', '11:54', '15:21', '18:01', '19:13'],
    '09-22': ['04:21', '05:44', '11:54', '15:20', '18:00', '19:11'],
    '09-23': ['04:22', '05:45', '11:54', '15:19', '17:58', '19:09'],
    '09-24': ['04:23', '05:46', '11:53', '15:18', '17:57', '19:08'],
    '09-25': ['04:24', '05:46', '11:53', '15:17', '17:55', '19:07'],
    '09-26': ['04:24', '05:47', '11:53', '15:16', '17:54', '19:06'],
    '09-27': ['04:25', '05:48', '11:52', '15:15', '17:52', '19:05'],
    '09-28': ['04:26', '05:49', '11:52', '15:14', '17:51', '19:04'],
    '09-29': ['04:27', '05:49', '11:52', '15:13', '17:50', '19:02'],
    '09-30': ['04:27', '05:50', '11:51', '15:12', '17:48', '19:01'],
    '10-01': ['04:28', '05:51', '11:51', '15:11', '17:47', '19:00'],
    '10-02': ['04:29', '05:52', '11:51', '15:10', '17:45', '18:59'],
    '10-03': ['04:29', '05:52', '11:50', '15:09', '17:44', '18:58'],
    '10-04': ['04:30', '05:53', '11:50', '15:08', '17:42', '18:56'],
    '10-05': ['04:31', '05:54', '11:50', '15:07', '17:41', '18:54'],
    '10-06': ['04:32', '05:55', '11:49', '15:06', '17:40', '18:52'],
    '10-07': ['04:33', '05:56', '11:49', '15:05', '17:38', '18:50'],
    '10-08': ['04:34', '05:56', '11:49', '15:04', '17:37', '18:48'],
    '10-09': ['04:35', '05:57', '11:48', '15:03', '17:35', '18:47'],
    '10-10': ['04:36', '05:58', '11:48', '15:02', '17:34', '18:45'],
    '10-11': ['04:37', '05:59', '11:48', '15:01', '17:33', '18:43'],
    '10-12': ['04:38', '06:00', '11:48', '15:00', '17:31', '18:41'],
    '10-13': ['04:38', '06:00', '11:47', '14:58', '17:30', '18:39'],
    '10-14': ['04:39', '06:01', '11:47', '14:57', '17:29', '18:38'],
    '10-15': ['04:39', '06:02', '11:47', '14:57', '17:27', '18:36'],
    '10-16': ['04:40', '06:03', '11:47', '14:56', '17:26', '18:34'],
    '10-17': ['04:41', '06:04', '11:46', '14:55', '17:25', '18:32'],
    '10-18': ['04:42', '06:05', '11:46', '14:54', '17:24', '18:30'],
    '10-19': ['04:43', '06:06', '11:46', '14:53', '17:22', '18:29'],
    '10-20': ['04:44', '06:06', '11:46', '14:53', '17:21', '18:28'],
    '10-21': ['04:45', '06:07', '11:46', '14:52', '17:20', '18:27'],
    '10-22': ['04:45', '06:08', '11:46', '14:51', '17:19', '18:26'],
    '10-23': ['04:46', '06:09', '11:46', '14:50', '17:17', '18:25'],
    '10-24': ['04:47', '06:10', '11:45', '14:49', '17:16', '18:24'],
    '10-25': ['04:47', '06:11', '11:45', '14:48', '17:15', '18:24'],
    '10-26': ['04:48', '06:12', '11:45', '14:47', '17:14', '18:23'],
    '10-27': ['04:49', '06:13', '11:45', '14:46', '17:13', '18:22'],
    '10-28': ['04:50', '06:14', '11:45', '14:45', '17:12', '18:21'],
    '10-29': ['04:51', '06:14', '11:45', '14:45', '17:10', '18:21'],
    '10-30': ['04:52', '06:15', '11:45', '14:44', '17:09', '18:20'],
    '10-31': ['04:53', '06:16', '11:45', '14:43', '17:08', '18:19'],
    '11-01': ['04:54', '06:17', '11:45', '14:42', '17:07', '18:18'],
    '11-02': ['04:55', '06:18', '11:45', '14:42', '17:06', '18:18'],
    '11-03': ['04:56', '06:19', '11:45', '14:41', '17:05', '18:17'],
    '11-04': ['04:57', '06:20', '11:45', '14:40', '17:05', '18:17'],
    '11-05': ['04:58', '06:21', '11:45', '14:39', '17:04', '18:16'],
    '11-06': ['04:59', '06:22', '11:45', '14:39', '17:03', '18:15'],
    '11-07': ['05:00', '06:23', '11:45', '14:38', '17:02', '18:14'],
    '11-08': ['05:01', '06:24', '11:45', '14:37', '17:01', '18:14'],
    '11-09': ['05:02', '06:25', '11:45', '14:37', '17:00', '18:13'],
    '11-10': ['05:03', '06:26', '11:45', '14:36', '16:59', '18:12'],
    '11-11': ['05:04', '06:27', '11:45', '14:35', '16:58', '18:12'],
    '11-12': ['05:05', '06:28', '11:45', '14:35', '16:58', '18:11'],
    '11-13': ['05:06', '06:29', '11:45', '14:34', '16:57', '18:10'],
    '11-14': ['05:07', '06:30', '11:45', '14:34', '16:56', '18:10'],
    '11-15': ['05:08', '06:31', '11:46', '14:33', '16:56', '18:09'],
    '11-16': ['05:09', '06:32', '11:46', '14:33', '16:55', '18:08'],
    '11-17': ['05:10', '06:33', '11:46', '14:32', '16:54', '18:07'],
    '11-18': ['05:11', '06:34', '11:46', '14:32', '16:54', '18:07'],
    '11-19': ['05:12', '06:35', '11:46', '14:31', '16:53', '18:06'],
    '11-20': ['05:13', '06:36', '11:47', '14:31', '16:53', '18:06'],
    '11-21': ['05:14', '06:37', '11:47', '14:31', '16:52', '18:06'],
    '11-22': ['05:15', '06:38', '11:47', '14:30', '16:52', '18:05'],
    '11-23': ['05:16', '06:39', '11:47', '14:30', '16:51', '18:05'],
    '11-24': ['05:16', '06:40', '11:48', '14:30', '16:51', '18:05'],
    '11-25': ['05:17', '06:41', '11:48', '14:30', '16:51', '18:05'],
    '11-26': ['05:18', '06:41', '11:48', '14:29', '16:50', '18:06'],
    '11-27': ['05:18', '06:42', '11:49', '14:29', '16:50', '18:06'],
    '11-28': ['05:19', '06:43', '11:49', '14:29', '16:50', '18:06'],
    '11-29': ['05:19', '06:44', '11:49', '14:29', '16:49', '18:06'],
    '11-30': ['05:20', '06:45', '11:50', '14:29', '16:49', '18:07'],
    '12-01': ['05:20', '06:46', '11:50', '14:29', '16:49', '18:07'],
    '12-02': ['05:21', '06:47', '11:50', '14:28', '16:49', '18:07'],
    '12-03': ['05:21', '06:48', '11:51', '14:28', '16:49', '18:07'],
    '12-04': ['05:22', '06:49', '11:51', '14:28', '16:49', '18:07'],
    '12-05': ['05:23', '06:49', '11:51', '14:28', '16:49', '18:07'],
    '12-06': ['05:23', '06:50', '11:52', '14:29', '16:49', '18:07'],
    '12-07': ['05:24', '06:51', '11:52', '14:29', '16:49', '18:08'],
    '12-08': ['05:25', '06:52', '11:53', '14:29', '16:49', '18:08'],
    '12-09': ['05:26', '06:53', '11:53', '14:29', '16:49', '18:08'],
    '12-10': ['05:27', '06:54', '11:54', '14:29', '16:49', '18:08'],
    '12-11': ['05:27', '06:54', '11:54', '14:29', '16:49', '18:08'],
    '12-12': ['05:28', '06:55', '11:55', '14:30', '16:50', '18:08'],
    '12-13': ['05:29', '06:56', '11:55', '14:30', '16:50', '18:08'],
    '12-14': ['05:30', '06:56', '11:56', '14:30', '16:50', '18:08'],
    '12-15': ['05:31', '06:57', '11:56', '14:31', '16:50', '18:09'],
    '12-16': ['05:32', '06:58', '11:57', '14:31', '16:51', '18:09'],
    '12-17': ['05:33', '06:58', '11:57', '14:32', '16:51', '18:09'],
    '12-18': ['05:34', '06:59', '11:58', '14:32', '16:51', '18:09'],
    '12-19': ['05:34', '06:59', '11:58', '14:33', '16:52', '18:09'],
    '12-20': ['05:35', '07:00', '11:59', '14:33', '16:52', '18:09'],
    '12-21': ['05:35', '07:01', '11:59', '14:33', '16:53', '18:09'],
    '12-22': ['05:35', '07:01', '12:00', '14:34', '16:53', '18:10'],
    '12-23': ['05:35', '07:02', '12:00', '14:34', '16:54', '18:10'],
    '12-24': ['05:35', '07:02', '12:01', '14:35', '16:54', '18:11'],
    '12-25': ['05:35', '07:02', '12:01', '14:35', '16:55', '18:11'],
    '12-26': ['05:35', '07:03', '12:02', '14:36', '16:55', '18:12'],
    '12-27': ['05:35', '07:03', '12:02', '14:36', '16:56', '18:13'],
    '12-28': ['05:36', '07:03', '12:03', '14:37', '16:57', '18:14'],
    '12-29': ['05:36', '07:04', '12:03', '14:38', '16:58', '18:15'],
    '12-30': ['05:36', '07:04', '12:04', '14:38', '16:58', '18:16'],
    '12-31': ['05:36', '07:04', '12:04', '14:39', '16:59', '18:17'],
  },
  'کەلار': {},
  'سۆران': {},
  'زاخۆ': {},
};

/// Timetables that live in a data file instead of in the code.
/// assets/prayer_times.json (copied to the app root by build.yml):
///   {"cities": {"<city>": {"lat": 36.19, "lng": 44.0,
///                          "days": {"MM-DD": [fajr, sunrise, dhuhr, asr, maghrib, isha]}}}}
/// Days are merged into kAwqafSchedule; a city that is not in kPrayCities yet
/// is added to the picker. A missing or broken file changes nothing (the
/// built-in tables and the engine keep working). Call once, before
/// locPrefs.ensureLoaded().
class PrayerData {
  static bool loaded = false;
  static int cities = 0, days = 0, skipped = 0;

  static bool _ok(List<String> v) {
    if (v.length != 6) return false;
    for (var i = 0; i < 6; i++) {
      if (!PrayerCalc._hhmm.hasMatch(v[i])) return false;
      if (i > 0 && v[i].compareTo(v[i - 1]) <= 0) return false; // must increase
    }
    return true;
  }

  static Future<void> load() async {
    try {
      final raw = await rootBundle.loadString('prayer_times.json');
      final root = jsonDecode(raw) as Map<String, dynamic>;
      final all = (root['cities'] as Map<String, dynamic>?) ?? const {};
      for (final e in all.entries) {
        final v = e.value as Map<String, dynamic>;
        final src = (v['days'] as Map<String, dynamic>?) ?? const {};
        final table = kAwqafSchedule.putIfAbsent(e.key, () => <String, List<String>>{});
        for (final d in src.entries) {
          final row = (d.value as List<dynamic>).map((x) => x.toString()).toList();
          if (_ok(row)) {
            table[d.key] = row;
            days++;
          } else {
            skipped++;
          }
        }
        if (!kPrayCities.any((c) => c.ku == e.key)) {
          kPrayCities.add(
              PrayCity(e.key, (v['lat'] as num?)?.toDouble() ?? 35.5,
                  (v['lng'] as num?)?.toDouble() ?? 44.5,
                  awqaf: true));
        }
        cities++;
      }
      loaded = true;
      debugPrint('prayer_times.json: $cities cities, $days days, $skipped skipped');
    } catch (e) {
      debugPrint('prayer_times.json not used: $e');
    }
  }
}

class PrayerCalc {
  static const double fajrAngle = 18; // Muslim World League
  static const double ishaAngle = 17;

  static double _rad(double d) => d * math.pi / 180;
  static double _deg(double r) => r * 180 / math.pi;
  static double _fix(double a, double b) {
    final r = a - b * (a / b).floorToDouble();
    return r < 0 ? r + b : r;
  }

  static double _julian(int y, int m, int d) {
    var yy = y;
    var mm = m;
    if (mm <= 2) {
      yy -= 1;
      mm += 12;
    }
    final a = (yy / 100).floor();
    final b = 2 - a + (a / 4).floor();
    return (365.25 * (yy + 4716)).floorToDouble() +
        (30.6001 * (mm + 1)).floorToDouble() +
        d +
        b -
        1524.5;
  }

  /// [declination in degrees, equation of time in hours]
  static List<double> _sun(double jd) {
    final d = jd - 2451545.0;
    final g = _fix(357.529 + 0.98560028 * d, 360);
    final q = _fix(280.459 + 0.98564736 * d, 360);
    final l = _fix(
        q + 1.915 * math.sin(_rad(g)) + 0.020 * math.sin(_rad(2 * g)), 360);
    final e = 23.439 - 0.00000036 * d;
    var ra = _deg(math.atan2(
            math.cos(_rad(e)) * math.sin(_rad(l)), math.cos(_rad(l)))) /
        15;
    ra = _fix(ra, 24);
    var eqt = q / 15 - ra;
    eqt = _fix(eqt + 12, 24) - 12;
    final decl = _deg(math.asin(math.sin(_rad(e)) * math.sin(_rad(l))));
    return [decl, eqt];
  }

  /// hours the sun needs to go from noon to [angle] degrees below the horizon
  static double? _angleTime(double angle, double decl, double lat) {
    final x = (-math.sin(_rad(angle)) -
            math.sin(_rad(decl)) * math.sin(_rad(lat))) /
        (math.cos(_rad(decl)) * math.cos(_rad(lat)));
    if (x.isNaN || x < -1 || x > 1) return null;
    return _deg(math.acos(x)) / 15;
  }

  /// [mins] after midnight on [date], read on the city's clock. With a fixed
  /// zone (Asia/Baghdad) the result is the right instant even when the phone is
  /// set to another zone; otherwise it is the phone's own wall clock.
  static DateTime _mk(DateTime date, int mins, double? fixedTz) {
    final off = fixedTz == null ? null : (fixedTz * 60).round();
    if (off == null || off == date.timeZoneOffset.inMinutes) {
      return DateTime(date.year, date.month, date.day)
          .add(Duration(minutes: mins));
    }
    return DateTime.utc(date.year, date.month, date.day)
        .add(Duration(minutes: mins - off))
        .toLocal();
  }

  /// The day's times, with the user's minute adjustments (locPrefs.offset)
  /// added. Everything in the app (card, monthly page, next prayer, Adhan
  /// alarms) goes through here.
  static PrayerDay compute(PrayCity c, DateTime date,
      {bool hanafi = false, double? tzHours}) {
    final d = _compute(c, date, hanafi: hanafi, tzHours: tzHours);
    if (!locPrefs.hasOffsets) return d;
    final o = locPrefs.offset;
    DateTime? sh(DateTime? t, int i) =>
        (t == null || o[i] == 0) ? t : t.add(Duration(minutes: o[i]));
    return PrayerDay(sh(d.fajr, 0), sh(d.sunrise, 1), sh(d.dhuhr, 2),
        sh(d.asr, 3), sh(d.maghrib, 4), sh(d.isha, 5));
  }

  /// The raw times (official day or calibrated engine), no user adjustment.
  static PrayerDay _compute(PrayCity c, DateTime date,
      {bool hanafi = false, double? tzHours, bool ignoreSchedule = false}) {
    // Kurdistan / Iraq always use Asia/Baghdad (UTC+3), whatever the phone says.
    final fixedTz = tzHours == null ? (c.tz ?? (c.awqaf ? 3.0 : null)) : null;
    final exact = ignoreSchedule ? null : _fromSchedule(c, date, fixedTz);
    if (exact != null && !hanafi) return exact;
    if (exact != null) {
      // Hanafi: the official day stays for every prayer; only Asr moves, by the
      // engine's own Hanafi-minus-Shafi'i difference.
      final s = _compute(c, date, tzHours: tzHours, ignoreSchedule: true);
      final h = _compute(c, date, hanafi: true, tzHours: tzHours, ignoreSchedule: true);
      final sa = s.asr, ha = h.asr, ea = exact.asr;
      if (sa == null || ha == null || ea == null) return exact;
      return PrayerDay(exact.fajr, exact.sunrise, exact.dhuhr,
          ea.add(ha.difference(sa)), exact.maghrib, exact.isha);
    }
    final tz = tzHours ?? fixedTz ?? date.timeZoneOffset.inMinutes / 60.0;
    final jd = _julian(date.year, date.month, date.day) - c.lng / (15 * 24);
    final s = _sun(jd + 0.5);
    final decl = s[0];
    final eqt = s[1];
    final noon = 12 + tz - c.lng / 15 - eqt;

    double? before(double angle) {
      final t = _angleTime(angle, decl, c.lat);
      return t == null ? null : noon - t;
    }

    double? after(double angle) {
      final t = _angleTime(angle, decl, c.lat);
      return t == null ? null : noon + t;
    }

    final factor = hanafi ? 2.0 : 1.0;
    final asrAngle = -_deg(
        math.atan(1 / (factor + math.tan(_rad((c.lat - decl).abs())))));

    DateTime? at(double? h) {
      if (h == null || h.isNaN) return null;
      final mins = (_fix(h, 24) * 60).round();
      return _mk(date, mins, fixedTz);
    }

    final sunrise = before(0.833);
    final sunset = after(0.833);
    final asr = after(asrAngle);

    // ---- Kurdistan Awqaf timetable ----
    // The Awqaf tables are not a pure astronomical result: noon, sunset and
    // Asr carry a few extra minutes, and Fajr / Isha are a (nearly) fixed
    // number of minutes before sunrise / after sunset. The numbers per city
    // were measured against the official tables.
    if (c.awqaf && sunrise != null && sunset != null && asr != null) {
      // 0 in winter ... 1 in mid-summer (day length 12h -> 14.5h)
      final summer = ((sunset - sunrise - 12) / 2.5).clamp(0.0, 1.0).toDouble();
      double m(double base, double summerExtra) => (base + summer * summerExtra) / 60;

      final riseA = sunrise + m(c.dRise, c.sRise);
      final noonA = noon + m(c.dNoon, c.sNoon);
      final asrA = asr + m(c.dAsr, c.sAsr);
      final setA = sunset + m(c.dSet, c.sSet);
      return PrayerDay(
        at(riseA - m(c.fajrGap, c.sFajr)),
        at(riseA),
        at(noonA),
        at(asrA),
        at(setA),
        at(setA + m(c.ishaGap, c.sIsha)),
      );
    }

    // ---- plain astronomical (Muslim World League) ----
    return PrayerDay(
      at(before(fajrAngle)),
      at(sunrise),
      at(noon),
      at(asr),
      at(sunset),
      at(after(ishaAngle)),
    );
  }

  static final RegExp _hhmm = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

  /// The exact Awqaf day from [kAwqafSchedule], or null (-> engine).
  static PrayerDay? _fromSchedule(PrayCity c, DateTime date, double? fixedTz) {
    final row = kAwqafSchedule[c.ku]?['${_two(date.month)}-${_two(date.day)}'];
    if (row == null || row.length != 6) return null;
    final out = <DateTime>[];
    for (final v in row) {
      if (!_hhmm.hasMatch(v)) return null; // malformed entry: use the engine
      out.add(_mk(date, int.parse(v.substring(0, 2)) * 60 + int.parse(v.substring(3, 5)),
          fixedTz));
    }
    return PrayerDay(out[0], out[1], out[2], out[3], out[4], out[5]);
  }

  /// true when [date] comes from the official Awqaf table for this city.
  static bool isOfficial(PrayCity c, DateTime date) =>
      kAwqafSchedule[c.ku]?['${_two(date.month)}-${_two(date.day)}']?.length == 6;

  static NextPrayer next(PrayCity c, DateTime now, {bool hanafi = false}) {
    final today = compute(c, now, hanafi: hanafi).list;
    for (final i in const [0, 2, 3, 4, 5]) {
      final t = today[i];
      if (t != null && t.isAfter(now)) return NextPrayer(i, t);
    }
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final tm = compute(c, tomorrow, hanafi: hanafi).list;
    return NextPrayer(0, tm[0] ?? tomorrow.add(const Duration(hours: 5)));
  }
}

// ---------- the dashboard ----------
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    locPrefs.ensureLoaded();
    tajProgress.ensureLoaded();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _open(Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([settings, locPrefs, tajProgress]),
      builder: (context, _) {
        final city = locPrefs.c;
        final now = DateTime.now();
        final next = PrayerCalc.next(city, now, hanafi: locPrefs.hanafi);
        final bearing = qiblaBearing(city.lat, city.lng);
        final lv = (settings.coachLevel - 1).clamp(0, 2).toInt();
        final dark = _isDark(context);
        final s = (math.min(MediaQuery.of(context).size.width, 820.0) / 390)
            .clamp(0.85, 1.2)
            .toDouble();
        // the blues of the opening screen
        final pageTop = dark ? _darkBg : const Color(0xFF051C4E);
        final pageMid = dark ? _darkBg : const Color(0xFF07296B);
        final pageBottom = dark ? _darkBg : const Color(0xFF0B5CB8);
        return _PageScaffold(
          bottomNavigationBar: const PlayerBar(),
          appBar: AppBar(
            backgroundColor: dark ? null : pageTop,
            foregroundColor: dark ? null : Colors.white,
            surfaceTintColor: Colors.transparent,
            leading: PopupMenuButton<int>(
              tooltip: 'مێنیو',
              icon: const Icon(Icons.menu),
              onSelected: (v) {
                if (v == 0) {
                  _open(const SearchPage());
                } else if (v == 1) {
                  _open(const BookmarksPage());
                } else {
                  settings.toggleDark();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem<int>(value: 0, child: Text('گەڕان لە ئایەتەکان')),
                PopupMenuItem<int>(value: 1, child: Text('نیشانەکان')),
                PopupMenuItem<int>(value: 2, child: Text('تاریک / ڕووناک')),
              ],
            ),
            title: const Text(
              'قورئانی پیرۆز',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          body: Column(
            children: [
              // fixed banner: edge-to-edge, glued to the green app bar, it does
              // NOT scroll. The photo itself is untouched; only a thin cream
              // edge (gold line + diamond) lies over its bottom rim.
              Stack(
                children: [
                  const _DashBanner(),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 26 * s,
                    child: CustomPaint(painter: _DashEdgePainter(pageTop)),
                  ),
                ],
              ),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [pageTop, pageMid, pageBottom],
                    ),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _StarLatticePainter(
                                color: dark
                                    ? const Color(0xFF6FA8D6)
                                    : const Color(0xFFE8C45A),
                                alpha: dark ? 0.04 : 0.07),
                          ),
                        ),
                      ),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 820),
                          child: CustomScrollView(
                            slivers: [
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                      18 * s, 6 * s, 18 * s, 8 * s),
                                  child: Row(
                                    children: [
                                      Text(
                                        'بەشەکانی پرۆگرام:',
                                        style: TextStyle(
                                          fontSize: 19 * s,
                                          fontWeight: FontWeight.bold,
                                          color: dark
                                              ? _inkColor(context)
                                              : Colors.white,
                                        ),
                                      ),
                                      SizedBox(width: 10 * s),
                                      Expanded(
                                        child: SizedBox(
                                          height: 16 * s,
                                          child: const CustomPaint(
                                              painter:
                                                  _DashOrnamentLinePainter()),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.fromLTRB(
                                      14 * s, 6 * s, 14 * s, 18 * s),
                                  child: GridView(
                                    padding: EdgeInsets.zero,
                                    shrinkWrap: true,
                                    physics:
                                        const NeverScrollableScrollPhysics(),
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: 2,
                                      mainAxisSpacing: 12 * s,
                                      crossAxisSpacing: 12 * s,
                                      mainAxisExtent: 142 * s,
                                    ),
                                    children: [
                        // 1) Quran
                        _DashTile(
                          icon: Icons.menu_book,
                          title: 'قورئانی پیرۆز',
                          subtitle: '١١٤ سوورەت',
                          onTap: () => _open(const SurahListPage()),
                        ),
                        // 2) Microphone & levels
                        _DashTile(
                          icon: Icons.mic,
                          title: 'خوێندنەوە و فێرکردن',
                          subtitle: 'ئاست: ${_lvShort[lv]}',
                          onTap: () => _open(const MicLevelsPage()),
                        ),
                        // 3) Qibla
                        _DashTile(
                          icon: Icons.explore,
                          title: 'قیبلەنما',
                          subtitle: '${city.ku} • ${bearing.round()}°',
                          onTap: () => _open(const QiblaPage()),
                        ),
                        // 4) Azkar
                        _DashTile(
                          icon: Icons.auto_awesome,
                          title: 'زیکرەکان',
                          subtitle: 'بەیانیان و ئێواران',
                          onTap: () => _open(const AzkarPage()),
                        ),
                        // 5) Prayer times
                        _DashTile(
                          icon: Icons.access_time_filled,
                          title: 'کاتەکانی بانگ',
                          subtitle:
                              '${kPrayerShort[next.index]} ${_hm(next.time)}',
                          onTap: () => _open(const PrayerTimesPage()),
                        ),
                        // 6) Tajweed & teaching
                        _DashTile(
                          icon: Icons.school,
                          title: 'تەجوید و فێرکردن',
                          subtitle:
                              '${tajProgress.read.length}/${kTajweedLessons.length} وانە خوێندراوەتەوە',
                          onTap: () => _open(const TajweedLessonsScreen()),
                        ),
                        // 7) Settings
                        _DashTile(
                          icon: Icons.settings,
                          title: 'ڕێکخستنەکان',
                          subtitle: 'قاری، بانگبێژ و تەفسیر',
                          onTap: () => _open(const SettingsPage()),
                        ),
                        // 8) About
                        _DashTile(
                          icon: Icons.info,
                          title: 'دەربارە',
                          subtitle: 'دروستکەری بەرنامە',
                          onTap: () => _open(const AboutPage()),
                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ============================================================
//  تەجوید و فێرکردن - offline Tajweed curriculum (29 lessons)
// ============================================================

/// Font list for the Quranic examples. If you bundle a Uthmani Quran font
/// (e.g. KFGQPC Uthmanic Hafs), put its family name FIRST in this list.
/// Must match the `family:` name of the font in pubspec.yaml. If the font is
/// not bundled yet, Flutter silently falls back to the _arFonts list.
const String _uthmaniFont = _quranFont;
const List<String> _tajQuranFonts = [_uthmaniFont, ..._arFonts];

class TajweedExample {
  final String text; // Uthmani Arabic
  final String ref; // 'surah:ayah' (empty when it is just a word)
  final String note; // Kurdish note
  const TajweedExample(this.text, {this.ref = '', this.note = ''});
}

class TajweedLesson {
  final int id;
  final String titleKu;
  final String titleAr;
  final String summary;
  final List<String> rules;
  final List<TajweedExample> examples;

  /// true = the rules are shown as 1, 2, 3 ... (when their order matters)
  final bool numberedRules;

  /// which video of the teacher's playlist this lesson follows ('' = none)
  final String video;

  /// common mistakes of readers in this rule (shown in a red box)
  final List<String> mistakes;
  const TajweedLesson({
    required this.id,
    required this.titleKu,
    required this.titleAr,
    required this.summary,
    required this.rules,
    required this.examples,
    this.numberedRules = false,
    this.video = '',
    this.mistakes = const <String>[],
  });
}

/// The lessons follow the playlist "پوختەی زانستی تجوید 2025" by
/// Sardar Nasr Al-Kurdi (lessons 1-22, same numbers as the videos).
/// Lessons 23-24 are extra (not in the playlist): waqf and lahn.
/// kind -> lesson mapping of the coach: see TajweedBridge._lessonOf.
const List<TajweedLesson> kTajweedLessons = [
  // ------------------------------------------------------------------ 1
  TajweedLesson(
    id: 1,
    titleKu: 'ئیستعاذە و بەسمەلە',
    titleAr: 'الاستعاذة والبسملة',
    video: 'ڤیدیۆی ١ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئیستعاذە واتە پەنا گرتن بە خودا لە شەیتان، پێش دەستپێکردنی خوێندنەوە. بەسمەلە واتە وتنی «بسم الله الرحمن الرحيم». ئەم وانەیە فێرت دەکات لە سەرەتای خوێندنەوە و لە نێوان سوورەتەکاندا چۆن ئەمانە بخوێنیتەوە.',
    numberedRules: true,
    rules: [
      'ئیستعاذە: «أعوذ بالله من الشيطان الرجيم». پێش خوێندنەوەی قورئان دەوترێت. سوننەتە، واتە باشە بیڵێیت بەڵام واجب نییە.',
      'بەسمەلە ئایەتێکی سوورەتی فاتیحەیە و لە سەرەتای هەموو سوورەتێک دێت، تەنها سوورەتی التوبە نەبێت کە بەسمەلەی نییە.',
      'لە سەرەتای سوورەتێک (دوای ئیستعاذە) چوار شێوە دروستە:\n• هەموویان لە یەکتر جیا بکەیتەوە: ئیستعاذە، وەستان، بەسمەلە، وەستان، سەرەتای سوورەت.\n• هەموویان بە یەک هەناسە بخوێنیتەوە.\n• ئیستعاذە جیا بکەیتەوە، بەسمەلە بە سەرەتای سوورەتەوە ببەستیتەوە.\n• ئیستعاذە بە بەسمەلەوە ببەستیتەوە، پاشان بوەستیت پێش سەرەتای سوورەت.',
      'لە نێوان دوو سوورەت (کۆتایی سوورەتی پێشوو + بەسمەلە + سەرەتای سوورەتی نوێ) سێ شێوە دروستە: هەمووی جیا بکەیتەوە؛ هەمووی بە یەک هەناسە بخوێنیتەوە؛ یان کۆتایی سوورەتی پێشوو جیا بکەیتەوە و بەسمەلە بە سوورەتی نوێوە ببەستیتەوە.',
      'شێوەی چوارەم هەڵەیە: کۆتایی سوورەتی پێشوو بە بەسمەلەوە ببەستیتەوە و لەسەر بەسمەلە بوەستیت، چونکە وا دەردەکەوێت بەسمەلە کۆتایی سوورەتی پێشووە.',
      'لە نێوان الأنفال و التوبە بەسمەلە نییە. سێ شێوە هەیە: بوەستیت، سەکتە بکەیت (وەستانێکی زۆر کورت بێ هەناسەدان)، یان بێ بەسمەلە بەیەکەوە ببەستیتەوە.',
    ],
    mistakes: [
      'خوێندنی بەسمەلە لە سەرەتای سوورەتی التوبە.',
      'بەستنەوەی کۆتایی سوورەتی پێشوو بە بەسمەلەوە و وەستان لەسەر بەسمەلە.',
    ],
    examples: [
      TajweedExample('أَعُوذُ بِٱللَّهِ مِنَ ٱلشَّيْطَـٰنِ ٱلرَّجِيمِ',
          note: 'ئیستعاذە'),
      TajweedExample('بِسْمِ ٱللَّهِ ٱلرَّحْمَـٰنِ ٱلرَّحِيمِ',
          ref: '1:1', note: 'بەسمەلە'),
    ],
  ),
  // ------------------------------------------------------------------ 2
  TajweedLesson(
    id: 2,
    titleKu: 'ئیدغام (چوونە ناو یەک)',
    titleAr: 'الإدغام',
    video: 'ڤیدیۆی ٢ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'پێش دەستپێکردن، ئەم وشانە لە زۆربەی وانەکاندا دووبارە دەبنەوە:\n• ساکن: پیتێک کە نیشانەی «ْ»ی لەسەرە و بزوێنی نییە.\n• بزوێن: فەتحە (ـَ دەنگی «ە»)، کەسرە (ـِ دەنگی «ی»ی کورت)، زەمە (ـُ دەنگی «و»ی کورت). پیتێک کە یەکێکیانی هەبێت پێی دەڵێین بزوێنراو.\n• تەنوین: دوو فەتحە (ـً)، دوو کەسرە (ـٍ) یان دوو زەمە (ـٌ) لە کۆتایی وشە؛ دەنگی «ن» دەدەن.\n• غوننە: دەنگێکی نەرم کە لە لووتەوە دەردەچێت.\n• شەدە (ـّ): پیتەکە دوو جار دەخوێنرێتەوە.\n• حەرەکە: پێوەری ماوەی دەنگ؛ یەک حەرەکە بەقەد یەک جووڵەی پەنجە (داخستن یان کردنەوە) دەخایەنێت.\n\nنوونی ساکن (نْ) و تەنوین چوار حوکمیان هەیە: ئیدغام، ئیزهار، ئیقلاب، ئیخفا. حوکمەکە بەپێی پیتی دوای نوون یان تەنوین دیاری دەکرێت. ئیدغام واتە نوونەکە یان تەنوینەکە دەچێتە ناو پیتی دواتر و دوو پیتەکە دەبنە یەک پیتی شەددار.',
    numberedRules: true,
    rules: [
      'پیتەکانی ئیدغام شەشن و لە وشەی «يرملون» کۆکراونەتەوە: ي ر م ل و ن.',
      'ئیدغام لەگەڵ غوننە: چوار پیتی «ينمو» (ي ن م و). غوننەکە دوو حەرەکە دەخایەنێت. لە ن و م ئیدغامەکە تەواوە. لە ی و و نوونەکە نامێنێت بەڵام دەنگی غوننەکەی دەمێنێتەوە.',
      'ئیدغام بێ غوننە: ل و ر. نوونەکە بە تەواوی دەچێتە ناو پیتەکە، غوننە نییە و پیتەکە شەددار دەبێت.',
      'مەرج: نوون یان تەنوین لە کۆتایی وشەی یەکەم بێت و پیتی ئیدغام لە سەرەتای وشەی دواتر بێت.',
      'ئەگەر نوون و پیتی ئیدغام لە یەک وشەدا بن، ئیدغام ناکرێت و نوونەکە ڕوون دەخوێنرێتەوە (ئیزهاری موتڵەق، واتە ڕوونکردنەوەی بێ مەرج)، وەک: دُنْيَا، بُنْيَان، صِنْوَان، قِنْوَان.',
      'لە ڕیوایەتی حەفسدا لە دوو شوێن نوونی ساکن ڕوون دەخوێنرێتەوە (ئیزهار)، نەک ئیدغام: لە «يسٓ ۞ وَٱلْقُرْءَانِ» (٣٦:١-٢) و «نٓ ۞ وَٱلْقَلَمِ» (٦٨:١).',
    ],
    mistakes: [
      'ئیدغامکردن لە یەک وشەدا (لە «ٱلدُّنْيَا» نابێت ئیدغام بکرێت).',
      'نەکردنی غوننە لە چوار پیتی ی ن م و.',
      'کردنی غوننە لەگەڵ ل و ر (نابێت غوننە بکرێت).',
    ],
    examples: [
      TajweedExample('مَن يَعْمَلْ',
          ref: '99:7', note: 'ن + ی: ئیدغام لەگەڵ غوننە'),
      TajweedExample('مِن وَالٍ',
          ref: '13:11', note: 'ن + و: ئیدغام لەگەڵ غوننە'),
      TajweedExample('يَوْمَئِذٍ يَصْدُرُ',
          ref: '99:6', note: 'تەنوین + ی: ئیدغام لەگەڵ غوننە'),
      TajweedExample('مِن لَّدُنْ',
          ref: '18:2', note: 'ن + ل: ئیدغام بێ غوننە'),
      TajweedExample('مِّن رَّبِّهِمْ',
          ref: '2:5', note: 'ن + ر: ئیدغام بێ غوننە'),
      TajweedExample('ٱلدُّنْيَا',
          note: 'ئیدغام نییە: نوون و ی لە یەک وشەدان'),
    ],
  ),
  // ------------------------------------------------------------------ 3
  TajweedLesson(
    id: 3,
    titleKu: 'ئیزهار (ڕوونکردنەوە)',
    titleAr: 'الإظهار',
    video: 'ڤیدیۆی ٣ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئیزهار واتە ڕوونکردنەوە. نوونی ساکن یان تەنوین بە ڕوونی و بێ شاردنەوە لە شوێنی خۆیەوە دەخوێنرێتەوە، کاتێک یەکێک لە پیتەکانی قورگ دێتە دوایان. هۆکارەکەی ئەوەیە پیتەکانی قورگ لە شوێنی دەرچوونی نوون زۆر دوورن.',
    numberedRules: true,
    rules: [
      'پیتەکانی ئیزهار شەشن و هەموویان پیتی قورگن: ء ه ع ح غ خ.',
      'نوونەکە بە ڕوونی دەخوێنرێتەوە، بێ ئەوەی دەنگی لووت (غوننە) زیاد بکەیت و بێ ئەوەی بچێتە ناو پیتی دواتر.',
      'هەم لە نێوان دوو وشە ڕوو دەدات (مِنْ هَادٍ) و هەم لە یەک وشەدا (أَنْعَمْتَ).',
    ],
    mistakes: [
      'درێژکردنەوەی دەنگی لووت لە نوونەکەدا (ئەمە ئیخفایە، نەک ئیزهار).',
      'تێکەڵکردنی نوونەکە لەگەڵ پیتی دوای.',
    ],
    examples: [
      TajweedExample('مَنْ ءَامَنَ', ref: '2:62', note: 'ن + ء'),
      TajweedExample('يَنْـَٔوْنَ', ref: '6:26', note: 'ن + ء لە یەک وشەدا'),
      TajweedExample('مِنْ هَادٍ', ref: '13:33', note: 'ن + ه'),
      TajweedExample('أَنْعَمْتَ', ref: '1:7', note: 'ن + ع'),
      TajweedExample('مِنْ غِلٍّ', ref: '7:43', note: 'ن + غ'),
      TajweedExample('سَمِيعٌ عَلِيمٌ', note: 'تەنوین + ع'),
    ],
  ),
  // ------------------------------------------------------------------ 4
  TajweedLesson(
    id: 4,
    titleKu: 'ئیقلاب (گۆڕین)',
    titleAr: 'الإقلاب',
    video: 'ڤیدیۆی ٤ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئیقلاب واتە گۆڕین. نوونی ساکن یان تەنوین دەگۆڕێت بۆ دەنگی «م»ێکی شاراوە لەگەڵ غوننە (دەنگی لووت)، کاتێک پیتی «ب» دێتە دوایان.',
    numberedRules: true,
    rules: [
      'ئیقلاب تەنها یەک پیتی هەیە: ب.',
      'نوون یان تەنوینەکە دەگۆڕدرێت بۆ «م» و دەنگی لووتی (غوننە) دوو حەرەکە دەخایەنێت. لە قورئاندا میمێکی بچووک (ۢ) وەک نیشانە لەسەر نوونەکە دادەنرێت.',
      'لێوەکان بە سووکی دەگەنە یەک، نەک بە توندی.',
      'هەم لە یەک وشەدا (أَنۢبِئْهُم) و هەم لە نێوان دوو وشەدا ڕوو دەدات.',
    ],
    mistakes: [
      'خوێندنەوەی نوونەکە وەک نوون (دەبێت بگۆڕدرێت بۆ «م»).',
      'بە توندی گوشینی لێوەکان و نەکردنی غوننە.',
    ],
    examples: [
      TajweedExample('مِنۢ بَعْدِ', note: 'دەخوێنرێتەوە: مِمْ بَعْدِ'),
      TajweedExample('أَنۢبِئْهُم', ref: '2:33', note: 'ن + ب لە یەک وشەدا'),
      TajweedExample('خَبِيرٌۢ بَصِيرٌ', note: 'تەنوین + ب'),
    ],
  ),
  // ------------------------------------------------------------------ 5
  TajweedLesson(
    id: 5,
    titleKu: 'ئیخفا (شاردنەوە)',
    titleAr: 'الإخفاء الحقيقي',
    video: 'ڤیدیۆی ٥ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئیخفا واتە شاردنەوە. نوونی ساکن یان تەنوین نیوەچڵ دەخوێنرێتەوە، لەگەڵ دەنگی لووت (غوننە): نە وەک ئیزهار تەواو ڕوونە و نە وەک ئیدغام دەچێتە ناو پیتی دواتر. نووکی زمان ناگاتە شوێنی نوون (ڕەگی ددانە پێشەوەکانی سەرەوە).',
    numberedRules: true,
    rules: [
      'پیتەکانی ئیخفا پازدەن، واتە ئەو پیتانەی لە ئیزهار و ئیدغام و ئیقلاب دا نین: ص ذ ث ك ج ش ق س د ط ز ف ت ض ظ.',
      'چۆنیەتی: نوونەکە بە تەواوی ناخوێنرێتەوە، تەنها دەنگی لووتەکەی (غوننە) دەمێنێتەوە و دوو حەرەکە دەخایەنێت. لە هەمان کاتدا زمان بۆ خوێندنی پیتی دواتر ئامادە دەبێت.',
      'ئیخفا لە دوای ط د ت بەهێزترە چونکە شوێنی دەرچوونیان لە نوون نزیکترە؛ لە دوای ق ك لاوازترە چونکە دوورترن.',
      'هەم لە یەک وشەدا (أَنفُسُكُمْ) و هەم لە نێوان دوو وشەدا ڕوو دەدات.',
    ],
    mistakes: [
      'نوونەکە بە تەواوی و ڕوون دەخوێنرێتەوە، وەک ئیزهار.',
      'کورتکردنەوەی دەنگی لووت (غوننە) لە ئیخفا.',
    ],
    examples: [
      TajweedExample('مِن صَلْصَـٰلٍ', ref: '15:26', note: 'ن + ص'),
      TajweedExample('أَنفُسُكُمْ', note: 'ن + ف لە یەک وشەدا'),
      TajweedExample('رِزْقًا كَرِيمًا', ref: '33:31', note: 'تەنوین + ك'),
    ],
  ),
  // ------------------------------------------------------------------ 6
  TajweedLesson(
    id: 6,
    titleKu: 'ئیخفای شەفەوی و ئیزهاری شەفەوی (میمی ساکن)',
    titleAr: 'الإخفاء الشفوي والإظهار الشفوي',
    video: 'ڤیدیۆی ٦ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئەمە حوکمەکانی میمی ساکنە (مْ). «شەفەوی» واتە پەیوەندیدار بە لێوەکان، چونکە میم بە لێوەکان دەردەچێت. سێ حوکمی هەیە: ئیخفای شەفەوی (کاتێک «ب» دێت)، ئیدغامی مثلین (کاتێک «م» دێت، وانەی ٨) و ئیزهاری شەفەوی (لەگەڵ هەموو پیتەکانی تر).',
    numberedRules: true,
    rules: [
      'ئیخفای شەفەوی: میمی ساکن + ب. میمەکە نیوەچڵ و لەگەڵ دەنگی لووت (دوو حەرەکە) دەخوێنرێتەوە، و لێوەکان بە سووکی دەگەنە یەک.',
      'ئیزهاری شەفەوی: میمی ساکن + هەموو پیتەکان جگە لە ب و م. میمەکە ڕوون و بێ دەنگی لووتی زیادە دەخوێنرێتەوە.',
      'ئاگاداربە کاتێک میمی ساکن دێتە پێش «و» یان «ف»: میمەکە ڕوون بخوێنەوە و مەیشارەوە، چونکە شوێنی دەرچوونیان لە میم نزیکە و بە ئاسانی دەشاردرێتەوە.',
      'میمی ساکن + م: ئیدغامی مثلین (وانەی ٨).',
    ],
    mistakes: [
      'بە توندی گوشینی لێوەکان لە ئیخفای شەفەوی.',
      'شاردنەوەی میم پێش «و» و «ف» (دەبێت ڕوون بخوێنرێتەوە).',
    ],
    examples: [
      TajweedExample('تَرْمِيهِم بِحِجَارَةٍ', ref: '105:4', note: 'ئیخفای شەفەوی'),
      TajweedExample('وَمَن يَعْتَصِم بِٱللَّهِ',
          ref: '3:101', note: 'ئیخفای شەفەوی'),
      TajweedExample('أَمْ لَمْ تُنذِرْهُمْ', ref: '2:6', note: 'ئیزهاری شەفەوی (م + ل)'),
      TajweedExample('عَلَيْهِمْ دَآئِرَةُ ٱلسَّوْءِ',
          ref: '48:6', note: 'ئیزهاری شەفەوی (م + د)'),
    ],
  ),
  // ------------------------------------------------------------------ 7
  TajweedLesson(
    id: 7,
    titleKu: 'حوکمەکانی ڕاء (قورس و تەنک)',
    titleAr: 'أحكام الراء',
    video: 'ڤیدیۆی ٧ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'پیتی «ر» هەندێک جار قورس (تفخیم: دەنگی پڕ و ئەستوور) و هەندێک جار تەنک (ترقیق: دەنگی ڕوون و ناسک) دەخوێنرێتەوە، بەپێی بزوێنی خۆی و پیتی پێش و دوای.',
    rules: [
      'قورس: کاتێک ڕا فەتحە یان زەمەی هەبێت (رَبِّ، رُسُل).',
      'قورس: ڕای ساکن دوای فەتحە یان زەمە (يَرْجِعُونَ، قُرْءَان).',
      'قورس: ڕای ساکن دوای کەسرەیەک کە ڕەسەن نییە و تەنها بۆ دەستپێکردنی وشەکە هاتووە (کەسرەی هەمزەی وەسڵ، وەک ٱرْتَابُوا).',
      'قورس: ڕای ساکن دوای کەسرەی ڕەسەن لە هەمان وشەدا، ئەگەر یەکێک لە پیتە قورسەکان (خ ص ض غ ط ق ظ) بەدوایدا بێت (مِرْصَادًا). تەنها لە «فِرْقٍ» هەردوو شێوە دروستە.',
      'تەنک: کاتێک ڕا کەسرەی هەبێت (رِجَال).',
      'تەنک: ڕای ساکن دوای کەسرەی ڕەسەن، ئەگەر پیتی قورس بەدوایدا نەبێت (فِرْعَوْنَ).',
      'لە کاتی وەستاندا: ڕا تەنک دەخوێنرێتەوە ئەگەر دوای یای ساکن یان کەسرە بێت (قَدِير، سِحْر).',
    ],
    mistakes: [
      'قورسکردنی ڕای تەنک (وەک فِرْعَوْنَ و رِجَال).',
      'تەنککردنی ڕای قورس (وەک رَبِّ و مِرْصَادًا).',
    ],
    examples: [
      TajweedExample('رَبِّ', note: 'قورس: فەتحە'),
      TajweedExample('مِرْصَادًا', ref: '78:21', note: 'قورس: ر + ص'),
      TajweedExample('فِرْعَوْنَ', note: 'تەنک: ڕای ساکن دوای کەسرە'),
      TajweedExample('رِجَالٌ', note: 'تەنک: کەسرە'),
      TajweedExample('قَدِيرٌ', note: 'تەنک لە وەستان'),
    ],
  ),
  // ------------------------------------------------------------------ 8
  TajweedLesson(
    id: 8,
    titleKu: 'ئیدغامی مثلین (دوو پیتی وەک یەک)',
    titleAr: 'الإدغام المتماثلين',
    video: 'ڤیدیۆی ٨ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'مثلین واتە دوو پیتی هاوشێوە (ب+ب، م+م، ت+ت) کە لە شوێنی دەرچوون و شێوەی دەنگدا وەک یەکن. ئەگەر یەکەمیان ساکن بێت و دووەمیان لە وشەی دواتر بێت، یەکەمیان دەچێتە ناو دووەمیان و دەبنە یەک پیتی شەددار.',
    numberedRules: true,
    rules: [
      'مثلینی صغیر (بچووک): پیتی یەکەم ساکنە و دووەم بزوێنراوە. ئیدغامکردن واجبە.',
      'مثلینی کبیر (گەورە): هەردووکیان بزوێنراون. ئیدغام نییە و بە ئاسایی دەخوێنرێتەوە (جگە لە چەند وشەیەکی دیاریکراو).',
      'کاتێک میم دەچێتە ناو میم، یان نوون دەچێتە ناو نوون، غوننەی دوو حەرەکەی هەیە.',
      'ئەگەر پیتی یەکەم پیتی مەد بێت (وەک فِي يَوْمٍ، ءَامَنُوا وَعَمِلُوا) ئیدغام ناکرێت، بۆ ئەوەی مەدەکە نەفەوتێت.',
    ],
    mistakes: [
      'نەکردنی ئیدغام لە مثلینی صغیر (ڕوون خوێندنەوەی).',
      'ئیدغامکردنی پیتی مەد لە پیتێکی وەک خۆی (وەک «فِي يَوْمٍ»).',
    ],
    examples: [
      TajweedExample('إِذ ذَّهَبَ', ref: '21:87', note: 'ذ + ذ'),
      TajweedExample('رَبِحَت تِّجَـٰرَتُهُمْ', ref: '2:16', note: 'ت + ت'),
      TajweedExample('لَهُم مَّا يَشَآءُونَ', note: 'م + م: غوننە'),
    ],
  ),
  // ------------------------------------------------------------------ 9
  TajweedLesson(
    id: 9,
    titleKu: 'ئیدغامی متجانسین و متقاربین (پیتی هاوشوێن و نزیک)',
    titleAr: 'الإدغام المتجانسين والمتقاربين',
    video: 'ڤیدیۆی ٩ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'متجانسین دوو پیتن کە شوێنی دەرچوونیان یەکە بەڵام شێوەی دەنگیان جیاوازە. متقاربین دوو پیتن کە شوێنی دەرچوونیان یان شێوەی دەنگیان نزیکە. ئەگەر یەکەمیان ساکن بێت و دووەمیان لە وشەی دواتر بێت، دەچنە ناو یەک (ئیدغام دەکرێن).',
    numberedRules: true,
    rules: [
      'متجانسین (هاوشوێن): ت + د، د + ت، ت + ط، ط + ت، ذ + ظ، ث + ذ، ب + م. پیتی یەکەم دەچێتە ناو دووەم.',
      'متقاربین (نزیک): ل + ر و ق + ك. پیتی یەکەم دەچێتە ناو دووەم.',
      'لە ب + م ئیدغامەکە لەگەڵ غوننەیە (ب دەبێتە م).',
      'ئەمانە ئیدغامی صغیرن (پیتی یەکەم ساکنە) و واجبن. ئەگەر پیتی یەکەم بزوێنراو بێت ئیدغام نییە.',
    ],
    mistakes: [
      'نەکردنی ئیدغام لە قَد تَّبَيَّنَ و قُل رَّبِّ.',
      'نەکردنی غوننە لە ب + م.',
    ],
    examples: [
      TajweedExample('قَد تَّبَيَّنَ', ref: '2:256', note: 'د + ت'),
      TajweedExample('وَدَّت طَّآئِفَةٌ', ref: '3:69', note: 'ت + ط'),
      TajweedExample('إِذ ظَّلَمُوٓا۟', ref: '4:64', note: 'ذ + ظ'),
      TajweedExample('يَلْهَث ذَّٰلِكَ', ref: '7:176', note: 'ث + ذ'),
      TajweedExample('ٱرْكَب مَّعَنَا', ref: '11:42', note: 'ب + م: غوننە'),
      TajweedExample('قُل رَّبِّ', ref: '23:93', note: 'ل + ر'),
      TajweedExample('أَلَمْ نَخْلُقكُّم', ref: '77:20', note: 'ق + ك'),
    ],
  ),
  // ----------------------------------------------------------------- 10
  TajweedLesson(
    id: 10,
    titleKu: 'حەوت جۆرەکەی ئەلیف',
    titleAr: 'الألفات السبع',
    video: 'ڤیدیۆی ١٠ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئەلیف لە قورئاندا حەوت جۆرە و هەر جۆرێک ڕێسای خۆی هەیە: هەندێکیان دەخوێنرێنەوە و هەندێکیان تەنها دەنووسرێن.',
    numberedRules: true,
    rules: [
      'ئەلیفی مەد (قَالَ): دەنگەکە دوو حەرەکە درێژ دەکرێتەوە.',
      'هەمزەی قطع (أَنْعَمْتَ): هەمزەیەکە کە هەمیشە دەخوێنرێتەوە، چ لە سەرەتا و چ لە ناوەڕاست. («قطع» واتە بڕین، چونکە لە وشەی پێشوو جیا دەبێتەوە.)',
      'هەمزەی وەسڵ (ٱلْحَمْدُ): ئەلیفێکی سەرەتای وشەیە کە تەنها لە سەرەتای خوێندنەوە دەخوێنرێتەوە، و کاتێک وشەکە بە وشەی پێشوو دەبەستیتەوە نایخوێنیتەوە (وانەی ١٣).',
      'ئەلیفی بچووکی سەر پیت (ٰ) (ٱلرَّحْمَـٰنِ): ئەلیفێکی بچووکە لەسەر پیتەکە نووسراوە و دوو حەرەکە درێژ دەکرێتەوە.',
      'ئەلیفی نووسراوی ناخوێندراو دوای «و»ی کۆمەڵ (ءَامَنُوا۟): دەنووسرێت بەڵام نایخوێنرێتەوە، بە بازنەی بچووک (۟) نیشان کراوە.',
      'ئەلیفی تەنوینی فەتح (عَلِيمًا): ئەگەر بوەستیت دەبێتە ئەلیفی مەد (عَلِيمَا)؛ ئەگەر بەردەوام بیت نایخوێنیتەوە.',
      'ئەلیفی ئیتلاق (ٱلرَّسُولَا۠): ئەلیفێکە لە کۆتایی چەند وشەیەکی دیاریکراو. ئەگەر بوەستیت دەخوێنرێتەوە؛ ئەگەر بەردەوام بیت نایخوێنرێتەوە.',
    ],
    mistakes: [
      'خوێندنەوەی ئەلیفی نووسراوی دوای «و»ی کۆمەڵ (ءَامَنُوا۟).',
      'خوێندنەوەی هەمزەی وەسڵ لە ناوەڕاستی خوێندنەوە.',
    ],
    examples: [
      TajweedExample('قَالَ', note: 'ئەلیفی مەد'),
      TajweedExample('أَنْعَمْتَ', ref: '1:7', note: 'هەمزەی قطع'),
      TajweedExample('ٱلْحَمْدُ', ref: '1:2', note: 'هەمزەی وەسڵ'),
      TajweedExample('ٱلرَّحْمَـٰنِ', ref: '1:3', note: 'ئەلیفی بچووکی سەر پیت'),
      TajweedExample('ءَامَنُوا۟', ref: '2:14', note: 'ئەلیفی دوای واو: نایخوێنرێت'),
      TajweedExample('ٱلرَّسُولَا۠', ref: '33:66', note: 'ئەلیفی ئیتلاق'),
    ],
  ),
  // ----------------------------------------------------------------- 11
  TajweedLesson(
    id: 11,
    titleKu: 'لامی شەمسی و قەمەری (لامی «ال»)',
    titleAr: 'لام الشمسي والقمري',
    video: 'ڤیدیۆی ١١ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'لامی «ال» لە سەرەتای ناوەکان دوو حاڵەتی هەیە. ئەگەر پیتی دوای لام یەکێک بێت لە ١٤ پیتی قەمەری، لامەکە ڕوون دەخوێنرێتەوە. ئەگەر یەکێک بێت لە ١٤ پیتی شەمسی، لامەکە نایخوێنرێتەوە و دەچێتە ناو پیتی دوای. (شەمسی لە «شەمس» = خۆر و قەمەری لە «قەمەر» = مانگ؛ ناوی نموونەی هەریەکەیانە.)',
    numberedRules: true,
    rules: [
      'لامی قەمەری: ١٤ پیتە لە ڕستەی «ابغ حجك وخف عقيمه» کۆکراونەتەوە: ا ب غ ح ج ك و خ ف ع ق ي م ه. لامەکە ساکنە و ڕوون دەخوێنرێتەوە.',
      'لامی شەمسی: ١٤ پیتەکەی تر، کە لە ڕستەی «طب ثم صل رحما تفز ضف ذا نعم دع سوء ظن زر شريفا للكرم» کۆکراونەتەوە: ت ث د ذ ر ز س ش ص ض ط ظ ل ن. لامەکە نایخوێنرێتەوە و پیتی دوای شەددار دەبێت.',
      'لە نووسینی قورئاندا: لەسەر لامی قەمەری نیشانەی ساکن (ْ) دانراوە؛ لەسەر پیتی شەمسی شەدە (ـّ) دانراوە.',
    ],
    mistakes: [
      'خوێندنی لام لە پیتی شەمسی (ٱلشَّمْس نابێت «ئەلشەمس» بێت، دەبێت «ئەششەمس» بێت).',
      'نەخوێندنی لام لە پیتی قەمەری (ٱلْقَمَر).',
    ],
    examples: [
      TajweedExample('ٱلْقَمَرُ', note: 'قەمەری: لام ڕوون'),
      TajweedExample('ٱلْبَيْتُ', note: 'قەمەری: لام ڕوون'),
      TajweedExample('ٱلشَّمْسُ', note: 'شەمسی: لام ناخوێنرێت، ش شەددارە'),
      TajweedExample('ٱلرَّحْمَـٰنُ', note: 'شەمسی: لام ناخوێنرێت، ر شەددارە'),
    ],
  ),
  // ----------------------------------------------------------------- 12
  TajweedLesson(
    id: 12,
    titleKu: 'لامی «الله» (قورس یان تەنک)',
    titleAr: 'لام لفظ الجلالة',
    video: 'ڤیدیۆی ١٢ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'لامی ناوی گەورەی «الله» بەپێی بزوێنی پیتی پێش خۆی، قورس (دەنگی پڕ و ئەستوور) یان تەنک (دەنگی ڕوون و ناسک) دەخوێنرێتەوە.',
    rules: [
      'قورس: ئەگەر پیتی پێش لام فەتحە یان زەمەی هەبێت (رَسُولُ ٱللَّهِ، قَالَ ٱللَّهُ).',
      'تەنک: ئەگەر پیتی پێش لام کەسرەی هەبێت (بِسْمِ ٱللَّهِ).',
      'لە سەرەتای خوێندنەوە: لامی «ٱللَّهُ» قورسە.',
      'ئەم ڕێسایە تەنها بۆ ناوی «الله»یە، نەک هەموو لامێک.',
    ],
    mistakes: [
      'تەنککردنی لام دوای فەتحە و زەمە.',
      'قورسکردنی لام دوای کەسرە.',
    ],
    examples: [
      TajweedExample('قَالَ ٱللَّهُ', ref: '3:55', note: 'قورس'),
      TajweedExample('رَسُولُ ٱللَّهِ', note: 'قورس'),
      TajweedExample('بِسْمِ ٱللَّهِ', ref: '1:1', note: 'تەنک'),
    ],
  ),
  // ----------------------------------------------------------------- 13
  TajweedLesson(
    id: 13,
    titleKu: 'هەمزەی وەسڵ (هەمزەی بەستنەوە)',
    titleAr: 'همزة الوصل',
    video: 'ڤیدیۆی ١٣ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'هەمزەی وەسڵ تەنها لە سەرەتای خوێندنەوە دەخوێنرێتەوە؛ ئەگەر وشەکە بە وشەی پێشوو ببەستیتەوە نایخوێنیتەوە. هەمزەی قطع هەمیشە دەخوێنرێتەوە.',
    numberedRules: true,
    rules: [
      'شوێنەکانی: «ال»؛ فەرمانی فرمانە سێ پیتییەکان (ٱقْرَأْ = بخوێنە)؛ فرمانی ڕابردووی پێنج و شەش پیتی (ٱنطَلَقَ، ٱسْتَغْفَرَ)؛ و چەند ناوێک: ٱسْم، ٱبْن، ٱبْنَة، ٱمْرُؤ، ٱمْرَأَة، ٱثْنَان، ٱثْنَتَان.',
      'لە «ال» بە فەتحە دەست پێدەکەیت (ٱلْحَمْدُ).',
      'لە ناوەکان (ٱسْم) بە کەسرە دەست پێدەکەیت.',
      'لە فرمانەکاندا سەیری پیتی سێیەمی فرمانەکە بکە (هەمزەکە بە یەکەم بژمێرە): ئەگەر زەمەی هەبوو بە زەمە دەست پێدەکەیت (ٱقْتُلُوا)، ئەگەر نا بە کەسرە (ٱهْدِنَا، ٱقْرَأْ).',
      'هەمزەی قطع هەمیشە دەخوێنرێتەوە (أَنزَلَ، أَنْعَمْتَ).',
    ],
    mistakes: [
      'خوێندنی هەمزەی وەسڵ لە ناوەڕاستی ڕستە (کاتێک بە وشەی پێشوو دەبەستیتەوە).',
      'دەستپێکردن بە زەمە لە ٱهْدِنَا (دەبێت بە کەسرە بێت).',
    ],
    examples: [
      TajweedExample('ٱهْدِنَا', ref: '1:6', note: 'دەستپێک بە کەسرە'),
      TajweedExample('ٱقْرَأْ', ref: '96:1', note: 'دەستپێک بە کەسرە'),
      TajweedExample('ٱقْتُلُوا۟ يُوسُفَ', ref: '12:9', note: 'دەستپێک بە زەمە'),
      TajweedExample('ٱلْحَمْدُ', ref: '1:2', note: 'دەستپێک بە فەتحە'),
      TajweedExample('أَنْعَمْتَ', ref: '1:7', note: 'هەمزەی قطع'),
    ],
  ),
  // ----------------------------------------------------------------- 14
  TajweedLesson(
    id: 14,
    titleKu: 'کۆبوونەوەی دوو ساکن بەهۆی تەنوینەوە',
    titleAr: 'التقاء الساكنين بسبب التنوين',
    video: 'ڤیدیۆی ١٤ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'تەنوین لە ڕاستیدا نوونێکی ساکنە (دەنگی «ن»). ئەگەر وشەی دواتر بە هەمزەی وەسڵ دەست پێبکات، لە کاتی بەستنەوەدا دوو پیتی ساکن (بێ بزوێن) دەکەونە تەنیشت یەک. بۆ ئەوەی دەنگەکە بخوێنرێتەوە، یەکێکیان دەبزوێنرێت.',
    numberedRules: true,
    rules: [
      'نوونی تەنوین بە کەسرە دەبزوێت: «أَحَدٌ ٱللَّهُ» دەخوێنرێتەوە «أَحَدُنِ ٱللَّهُ».',
      'نوونی «مِنْ» پێش «ال» بە فەتحە دەبزوێت (مِنَ ٱلْجِنَّةِ)، بەڵام پێش هەمزەی وەسڵی تر بە کەسرە (مَنِ ٱسْتَطَاعَ).',
      '«و»ی کۆمەڵ بە زەمە دەبزوێت (ٱشْتَرَوُا۟ ٱلضَّلَـٰلَةَ).',
      'میمی کۆ (ـهِمْ، ـكُمْ، ـتُمْ) پێش هەمزەی وەسڵ بە زەمە دەبزوێت (جَعَلَ لَكُمُ ٱلْأَرْضَ).',
      'هەر ساکنێکی ڕاستەقینەی تر پێش هەمزەی وەسڵ بە کەسرە دەبزوێت (قُلِ ٱللَّهُمَّ، أَنِ ٱعْبُدُوا).',
      'ئەمە تەنها لە کاتی بەستنەوەدایە؛ ئەگەر بوەستیت ئەم کێشەیە نامێنێت.',
    ],
    mistakes: [
      'نەبزواندنی نوونی تەنوین کاتێک پێش هەمزەی وەسڵ دێت.',
      'نەبزواندنی نوونی «مِنْ» پێش هەمزەی وەسڵ.',
    ],
    examples: [
      TajweedExample('أَحَدٌ ٱللَّهُ',
          ref: '112:1-2', note: 'دەخوێنرێتەوە: أَحَدُنِ ٱللَّهُ'),
      TajweedExample('مَنِ ٱسْتَطَاعَ', ref: '3:97', note: 'نوون بە کەسرە'),
      TajweedExample('مِنَ ٱلْجِنَّةِ وَٱلنَّاسِ',
          ref: '114:6', note: 'نوون بە فەتحە پێش «ال»'),
    ],
  ),
  // ----------------------------------------------------------------- 15
  TajweedLesson(
    id: 15,
    titleKu: 'مەدی ئەسڵی (سروشتی)',
    titleAr: 'المد الأصلي',
    video: 'ڤیدیۆی ١٥ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'مەد واتە درێژکردنەوەی دەنگی پیتێکی نەرم (ا، و، ی). مەدی ئەسڵی ئەو درێژکردنەوە ئاساییەیە کە هیچ هۆکارێکی تری نییە جگە لە خودی پیتی مەدەکە: نە هەمزە و نە ساکن لە پاش پیتی مەدەکە نایەت.',
    numberedRules: true,
    rules: [
      'پیتەکانی مەد سێن: ئەلیف (دوای فەتحە)، واو (ساکن، دوای زەمە)، یاء (ساکن، دوای کەسرە). لە وشەی «نُوحِيهَا» کۆکراونەتەوە.',
      'ماوەی مەدەکە دوو حەرەکەیە، نە کەمتر و نە زیاتر. یەک حەرەکە بەقەد یەک جووڵەی پەنجەیە، واتە دوو حەرەکە بەقەد دوو جووڵەی پەنجە.',
      'پێی دەوترێت «ئەسڵی» (بنەڕەتی)، چونکە بنەمای هەموو مەدەکانی ترە.',
      'مەدی سیلەی سوغرا: «ه»ی جێناوی (ـهُ / ـهِ) کە لە نێوان دوو پیتی بزوێنراودایە و هەمزەی بەدوادا نایەت، دوو حەرەکە درێژ دەکرێتەوە (لَهُۥ مَا).',
      'دوو دەرچووی ناودار لە ڕیوایەتی حەفسدا: لە «فِيهِۦ مُهَانًا» (٢٥:٦٩) سیلە هەیە سەرەڕای ئەوەی پیتی پێشی ساکنە؛ و لە «يَرْضَهُ لَكُمْ» (٣٩:٧) سیلە نییە.',
    ],
    mistakes: [
      'کورتکردنەوەی مەدی ئەسڵی لە دوو حەرەکە.',
      'درێژکردنەوەی بۆ زیاتر لە دوو حەرەکە (وەک مەدی متصل).',
    ],
    examples: [
      TajweedExample('قَالَ', note: 'مەد بە ئەلیف'),
      TajweedExample('يَقُولُ', note: 'مەد بە واو'),
      TajweedExample('قِيلَ', ref: '2:11', note: 'مەد بە یاء'),
      TajweedExample('لَّهُۥ مَا فِى ٱلسَّمَـٰوَٰتِ',
          ref: '2:255', note: 'مەدی سیلەی سوغرا'),
    ],
  ),
  // ----------------------------------------------------------------- 16
  TajweedLesson(
    id: 16,
    titleKu: 'مەدی لاوەکی بەهۆی هەمزە و ساکنەوە',
    titleAr: 'المد الفرعي بسبب الهمزة والسكون',
    video: 'ڤیدیۆی ١٦ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'مەدی لاوەکی (فەرعی) ئەو مەدەیە کە دەنگەکە لە دوو حەرەکە زیاتر درێژ دەکرێتەوە، بەهۆی هەمزە یان پیتێکی ساکنەوە لە پاش (یان پێش) پیتی مەد.',
    numberedRules: true,
    rules: [
      'بەهۆی هەمزەوە:\n• متصل (بەیەکەوەبەستراو): مەد و هەمزە لە یەک وشەدان (جَآءَ). واجبە، ٤ یان ٥ حەرەکە.\n• منفصل (جیابووەوە): مەد لە کۆتایی وشەیەکە و هەمزە لە سەرەتای وشەی دواتر (بِمَآ أُنزِلَ). جایزە، ٤ یان ٥ حەرەکە.\n• بەدەل (جێگرەوە): هەمزە پێش پیتی مەد دێت (ءَامَنُوا۟). تەنها دوو حەرەکە.',
      'بەهۆی ساکنەوە:\n• لازم (پێویست): دوای پیتی مەد ساکنێکی ڕەسەن یان شەدە دێت (ٱلضَّآلِّينَ). واجبە، ٦ حەرەکە. چوار جۆرە: کەلیمی موسەقەل (لە وشەدا، لەگەڵ شەدە: ٱلضَّآلِّينَ)، کەلیمی موخەففەف (لە وشەدا، بێ شەدە: ءَآلْـَٔـٰنَ)، حەرفی موسەقەل و حەرفی موخەففەف (لە پیتە بڕاوەکانی سەرەتای سوورەتەکان وەک الٓمٓ).\n• عارض (کاتی): ساکن لە کاتی وەستاندا دروست دەبێت (نَسْتَعِينُ). ٢ یان ٤ یان ٦ حەرەکە.\n• لین (نەرم): واو یان یاءی ساکن دوای فەتحە، لە کاتی وەستاندا (خَوْفٍ). ٢ یان ٤ یان ٦ حەرەکە.',
      'ئەگەر بەردەوام بیت و نەوەستیت، مەدی عارض و لین نامێنن.',
      'ئەگەر دوو هۆکاری مەد پێکەوە کۆبوونەوە، بەهێزترینیان جێبەجێ دەکرێت. ڕیزبەندی لە بەهێزترەوە: لازم، متصل، عارض، منفصل، بەدەل.',
      'مەدی سیلەی کوبرا: «ه»ی جێناو (ـهُ / ـهِ) کە لە نێوان دوو پیتی بزوێنراو بێت و هەمزە بەدوایدا بێت، وەک مەدی منفصل ٤ یان ٥ حەرەکە دەکێشرێت (مَالَهُۥٓ أَخْلَدَهُۥ).',
      'ڕێژەی مەدەکان: ٤ یان ٥ باوترین ڕێژەیە بۆ متصل و منفصل (لە هەندێک ڕێگەی ترەوە ٦یش دروستە). هەر ڕێژەیەک هەڵبژێریت، لە هەموو خوێندنەوەکەدا هەمان بپارێزە؛ مەدی لازم هەمیشە ٦ حەرەکەیە.',
    ],
    mistakes: [
      'کورتکردنەوەی مەدی متصل یان لازم.',
      'درێژکردنەوەی مەدی عارض لە ناوەڕاستی ئایەت کاتێک نەوەستاویت.',
      'خوێندنەوەی مەدی لازم کەمتر لە شەش حەرەکە.',
    ],
    examples: [
      TajweedExample('سَوَآءٌ', ref: '2:6', note: 'متصل'),
      TajweedExample('بِمَآ أُنزِلَ', ref: '2:4', note: 'منفصل'),
      TajweedExample('ءَامَنُوا۟', ref: '2:14', note: 'بەدەل'),
      TajweedExample('ٱلضَّآلِّينَ', ref: '1:7', note: 'لازمی کەلیمی موسەقەل (شەدە لە وشەدا)'),
      TajweedExample('ٱلْحَآقَّةُ', ref: '69:1', note: 'لازمی کەلیمی موسەقەل (شەدە لە وشەدا)'),
      TajweedExample('ءَآلْـَٔـٰنَ', ref: '10:51', note: 'لازمی کەلیمی موخەففەف (ساکن لە وشەدا)'),
      TajweedExample('الٓمٓ', ref: '2:1', note: 'لازمی حەرفی: لام شەش حەرەکە'),
      TajweedExample('نَسْتَعِينُ', ref: '1:5', note: 'عارض لە کاتی وەستان'),
      TajweedExample('خَوْفٍ', ref: '106:4', note: 'لین'),
      TajweedExample('مَالَهُۥٓ أَخْلَدَهُۥ', ref: '104:3', note: 'سیلەی کوبرا'),
    ],
  ),
  // ----------------------------------------------------------------- 17
  TajweedLesson(
    id: 17,
    titleKu: 'مەخرەجی پیتەکان (١): پێشەکی، بۆشایی دەم، لێوەکان، لووت',
    titleAr: 'مخارج الحروف (الجوف والشفتان والخيشوم)',
    video:
        'ڤیدیۆی ١٧ی پلەیلیستەکەی مامۆستا سەردار (ناونیشانەکەی لە سکرینشۆتەکەدا تەواو نەبوو)',
    summary:
        'مەخرەج واتە شوێنی دەرچوونی دەنگی پیتەکە. پیتەکانی عەرەبی لە ١٧ شوێنی تایبەتەوە دەردەچن، کە لە ٥ ناوچەی گشتی کۆکراونەتەوە: جەوف (بۆشایی دەم و قورگ) ١ شوێن، قورگ ٣ شوێن، زمان ١٠ شوێن، لێوەکان ٢ شوێن، خەیشوم (لووت) ١ شوێن.',
    numberedRules: true,
    rules: [
      'بۆ دۆزینەوەی مەخرەجی پیتێک: پیتەکە ساکن بکە و هەمزەیەکی پێش بخە (أَبْ، أَتْ، أَقْ)، پاشان ببینە دەنگەکە لە کوێ دەوەستێت.',
      'جەوف (بۆشایی دەم و قورگ): سێ پیتی مەد، واتە ئەلیف و واو و یاء (کاتێک مەدن). شوێنێکی دیاریکراویان نییە؛ دەنگەکە لەگەڵ هەناسە دەڕوات تا کۆتایی دێت.',
      'لێوەکان دوو مەخرەجن: «ف» لە ناوەوەی لێوی خوارەوە و سەری ددانە پێشەوەکانی سەرەوە. «ب م و» لە هەردوو لێوەکانەوە: «ب» بە ناوەوەی تەڕی لێوەکان، «م» بە بەشی وشکی لێوەکان، و «و» بە خڕکردنەوەی لێوەکان بێ ئەوەی بیانگوشیت.',
      'خەیشوم (لووت): مەخرەجی غوننەیە (لە ن و م ی شەددار، ئیخفا، ئیقلاب و ئیدغام لەگەڵ غوننە).',
    ],
    mistakes: [
      'تێکەڵکردنی ب و م: ب دەنگێکی لێوییە، م لەگەڵ دەنگی لووت دەخوێنرێتەوە.',
      'بە توندی گوشینی لێوەکان لە «و».',
    ],
    examples: [
      TajweedExample('قَالَ', note: 'جەوف: ئەلیفی مەد'),
      TajweedExample('يَقُولُ', note: 'جەوف: واوی مەد'),
      TajweedExample('بِسْمِ', ref: '1:1', note: 'ب و م: لێوەکان'),
      TajweedExample('ٱلْحَمْدُ', ref: '1:2', note: 'م: لێوەکان'),
      TajweedExample('فَ', note: 'ف: لێوی خوارەوە و ددانەکانی سەرەوە'),
    ],
  ),
  // ----------------------------------------------------------------- 18
  TajweedLesson(
    id: 18,
    titleKu: 'مەخرەجی پیتەکان (٢): زمان',
    titleAr: 'مخارج الحروف (اللسان)',
    video: 'ڤیدیۆی ١٨ و ١٩ (هەردووکیان یەک ڤیدیۆن)',
    summary:
        'زمان دە شوێنی دەرچوونی هەیە و ١٨ پیتی لێوە دەردەچن. لە قووڵترینیەوە (کۆتایی زمان) بۆ نووکی زمان ڕیز دەکرێن.',
    numberedRules: true,
    rules: [
      'کۆتایی زمان لەگەڵ ئاسمانی نەرمی دەم (بەشی نەرمی سەرەوەی ناوەوەی دەم، نزیک قورگ): ق.',
      'کۆتایی زمان، کەمێک بەرەو دەم لە ق: ك.',
      'ناوەڕاستی زمان لەگەڵ ئاسمانی ڕەقی دەم: ج ش ي.',
      'لای زمان (بەزۆری لای چەپ) لەگەڵ ددانە ئاشەکان (ددانە پشتەوەکانی سەرەوە): ض.',
      'لای زمان، نزیک نووکەکەی، لەگەڵ ددانە پێشەوەکان: ل.',
      'نووکی زمان لەگەڵ ڕەگی ددانە پێشەوەکانی سەرەوە: ن؛ و ڕ کەمێک بەرەو ناوەوەتر.',
      'نووکی زمان لەگەڵ ڕەگی ددانە پێشەوەکانی سەرەوە: ط د ت (دەنگی ط لەوان قورستر و پڕترە).',
      'نووکی زمان لەگەڵ سەری ددانە پێشەوەکانی خوارەوە (دەنگی فیکەئامێز): ص س ز.',
      'نووکی زمان لەگەڵ سەری ددانە پێشەوەکانی سەرەوە: ظ ذ ث.',
    ],
    mistakes: [
      'ض بخوێنرێتەوە وەک ظ یان د.',
      'ق بخوێنرێتەوە وەک ك.',
      'ص بخوێنرێتەوە وەک س.',
      'ط بخوێنرێتەوە وەک ت.',
    ],
    examples: [
      TajweedExample('قُلْ', ref: '112:1', note: 'ق: کۆتایی زمان'),
      TajweedExample('ٱلصِّرَٰطَ', ref: '1:6', note: 'ص و ط: نووکی زمان'),
      TajweedExample('ٱلضَّآلِّينَ', ref: '1:7', note: 'ض: لای زمان'),
      TajweedExample('وَٱلشَّمْسِ', ref: '91:1', note: 'ش: ناوەڕاستی زمان'),
    ],
  ),
  // ----------------------------------------------------------------- 19
  TajweedLesson(
    id: 19,
    titleKu: 'مەخرەجی پیتەکان (٣): قورگ',
    titleAr: 'مخارج الحروف (الحلق)',
    video: 'ڤیدیۆی ١٨ و ١٩ (هەردووکیان یەک ڤیدیۆن)',
    summary:
        'قورگ سێ شوێنی دەرچوونی هەیە و شەش پیتی لێ دەردەچێت.',
    numberedRules: true,
    rules: [
      'کۆتایی قورگ (دوورترین بەش لە دەم): ء ه.',
      'ناوەڕاستی قورگ: ع ح.',
      'سەرەوەی قورگ (نزیکترین بەش لە دەم): غ خ.',
      'ئەم شەش پیتە هەمان پیتەکانی ئیزهارن (وانەی ٣).',
    ],
    mistakes: [
      'ع بخوێنرێتەوە وەک ء.',
      'ح بخوێنرێتەوە وەک ه.',
      'خ بخوێنرێتەوە وەک ه یان غ.',
    ],
    examples: [
      TajweedExample('ٱلْعَـٰلَمِينَ', ref: '1:2', note: 'ع: ناوەڕاستی قورگ'),
      TajweedExample('ٱلْحَمْدُ', ref: '1:2', note: 'ح: ناوەڕاستی قورگ'),
      TajweedExample('أَعُوذُ', note: 'ء: کۆتایی قورگ'),
      TajweedExample('ٱلْمَغْضُوبِ', ref: '1:7', note: 'غ: سەرەوەی قورگ'),
    ],
  ),
  // ----------------------------------------------------------------- 20
  TajweedLesson(
    id: 20,
    titleKu: 'سیفاتی پیتەکان (١): جووتە دژەکان، بەشی یەکەم',
    titleAr: 'صفات الحروف (التي لها ضد): الهمس والجهر والشدة والرخاوة',
    video: 'ڤیدیۆی ٢٠ و ٢١ (هەردووکیان یەک ڤیدیۆن)',
    summary:
        'سیفەت واتە تایبەتمەندیی دەنگی پیتەکە، کە دەنگەکە چۆن لە شوێنی دەرچوونی خۆیەوە دەردەچێت (بە هێز یان بە نەرمی). پێنج جووتە سیفەتی دژبەیەک هەیە (هەر جووتێک دوو شتی پێچەوانەی یەکە). ئەم بەشە دوو جووتی یەکەم دەگرێتەوە.',
    numberedRules: true,
    rules: [
      'هەمس (دەنگ لاوازە و هەناسەی لەگەڵ دەڕوات) دژی جەهر (دەنگ بەهێزە و هەناسە ڕادەگیرێت). پیتەکانی هەمس دەن و لە ڕستەی «فَحَثَّهُ شَخْصٌ سَكَتَ» کۆکراونەتەوە. ١٨ پیتەکەی تر جەهرن.',
      'شدة (توندی: دەنگ لە شوێنی دەرچوونی ڕادەگیرێت) دژی ڕخاوە (نەرمی: دەنگ بەردەوام دەڕوات). پیتەکانی شدة هەشتن و لە «أَجِدُ قَطٍ بَكَتْ» کۆکراونەتەوە. باقیان ڕخاوەن.',
      'لە نێوان شدة و ڕخاوە بەینییە (ناوەند): پیتەکانی «لِنْ عُمَرْ» (ل ن ع م ر)، کە نە تەواو توندن و نە تەواو نەرم.',
    ],
    mistakes: [
      'ح و ه وەک یەک بخوێندرێنەوە: هەردووکیان هەمسن بەڵام شوێنی دەرچوونیان جیاوازە.',
      'نەگرتنەوەی دەنگ لە پیتەکانی شدة (وەک ب و ت).',
    ],
    examples: [
      TajweedExample('نَسْتَعِينُ', ref: '1:5', note: 'ت و س: هەمس'),
      TajweedExample('ٱلصِّرَٰطَ', ref: '1:6', note: 'ط: شدة و جەهر'),
      TajweedExample('ٱلْحَمْدُ', ref: '1:2', note: 'ح: هەمس'),
    ],
  ),
  // ----------------------------------------------------------------- 21
  TajweedLesson(
    id: 21,
    titleKu: 'سیفاتی پیتەکان (٢): جووتە دژەکان، بەشی دووەم',
    titleAr: 'صفات الحروف (التي لها ضد): الاستعلاء والإطباق والإذلاق',
    video: 'ڤیدیۆی ٢٠ و ٢١ (هەردووکیان یەک ڤیدیۆن)',
    summary:
        'ئەم بەشە سێ جووتە سیفەتی تر دەگرێتەوە. ئەمانە دیاری دەکەن کام پیت قورس (تفخیم: دەنگی پڕ و ئەستوور) و کام تەنکە (ترقیق: دەنگی ڕوون و ناسک).',
    numberedRules: true,
    rules: [
      'استعلاء (بەرزبوونەوە: زمان بەرز دەبێتەوە بۆ ئاسمانی دەم و پیتەکە قورس دەبێت) دژی استفال (نزمبوونەوە: زمان نزم دەبێت و پیتەکە تەنکە). پیتەکانی استعلاء حەوتن و لە «خُصَّ ضَغْطٍ قِظْ» کۆکراونەتەوە (خ ص ض غ ط ق ظ). ٢١ پیتەکەی تر استفالن.',
      'ئیتباق (لکان: زمان بە ئاسمانی دەمەوە دەلکێت) دژی ئینفیتاح (کراوەیی: زمان نالکێت و دەم دەکرێتەوە). پیتەکانی ئیتباق چوارن: ص ض ط ظ. ئەمانە قورسترین پیتەکانن.',
      'ئیزڵاق (سووکی و خێرایی) دژی ئیسمات (قورسی). پیتەکانی ئیزڵاق شەشن و لە «فَرَّ مِنْ لُبّ» کۆکراونەتەوە (ف ر م ن ل ب).',
      'ڕیزبەندیی قورسیی پیتەکانی استعلاء بەپێی بزوێنەکەیان، لە قورسترەوە: فەتحەی هەبێت و ئەلیفی بەدوادا بێت (قَالَ)، پاشان فەتحەی تەنها، پاشان زەمە، پاشان ساکن، و لاوازترینیان کەسرەیە.',
    ],
    mistakes: [
      'تەنککردنی پیتە قورسەکان: ص وەک س، ض وەک د، ط وەک ت، ظ وەک ز، ق وەک ك.',
      'قورسکردنی پیتی تەنک.',
    ],
    examples: [
      TajweedExample('ٱلصِّرَٰطَ', ref: '1:6', note: 'ص و ط: ئیتباق و قورس'),
      TajweedExample('ٱلْمَغْضُوبِ', ref: '1:7', note: 'غ و ض: استعلاء'),
      TajweedExample('قَالَ', note: 'ق: قورس، ئەلیفیش قورس دەبێت'),
    ],
  ),
  // ----------------------------------------------------------------- 22
  TajweedLesson(
    id: 22,
    titleKu: 'سیفاتی بێ دژ و غوننە',
    titleAr: 'صفات الحروف (التي لا ضد لها)',
    video: 'ڤیدیۆی ٢٢ی پلەیلیستەکەی مامۆستا سەردار',
    summary:
        'ئەم حەوت سیفەتە دژیان نییە (جووتی پێچەوانەیان نییە). هەر پیتێک یەک یان چەند سیفەتی تێدایە. لەم وانەیەدا غوننە (دەنگی لووت)یش ڕوون دەکرێتەوە، کە سیفەتێکی تایبەتی ن و مە.',
    numberedRules: true,
    rules: [
      'صفیر (فیکە): ص ز س. دەنگێکی فیکەئامێزیان هەیە.',
      'قەڵقەلە (لەرینەوەی دەنگ): کاتێک ئەم پیتانە ساکن دەبن دەنگەکە کەمێک دەلەرێتەوە: ق ط ب ج د، لە ڕستەی «قُطْبُ جَدٍّ» کۆکراونەتەوە. قەڵقەلەی بچووک (صغرى): ساکن لە ناوەڕاستی وشەدا (يَطْمَعُونَ). قەڵقەلەی گەورە (کبرى): لە کۆتایی وشە، کاتێک دەوەستیت (ٱلْفَلَقِ، أَحَدْ).',
      'لین (نەرمی): واو و یاءی ساکن دوای فەتحە (خَوْف، بَيْت).',
      'ئینحراف (لادان): ل و ر لە شوێنی خۆیانەوە دەنگەکەیان بەرەو لای زمان یان پشتی زمان دەڕوات.',
      'تکریر (دووبارەبوونەوە): ر لەرینەوەی هەیە، بەڵام نابێت زیاد لە پێویست دووبارە بکرێتەوە.',
      'تفشی (بڵاوبوونەوە): ش، هەوا لە دەمدا بڵاو دەبێتەوە.',
      'ئیستتاڵە (درێژبوونەوە): ض، دەنگەکە لە لای زمانەوە درێژ دەبێتەوە.',
      'غوننە: دەنگێکی لووتییە لە ن و م. بەهێزترین کاتی لە ن و م ی شەددار (إِنَّ، ثُمَّ)، لە ئیدغام لەگەڵ غوننە و ئیخفا و ئیقلابدا؛ لاوازتر لە ئیزهار و لە ن و م ی بزوێنراودا. ماوەی غوننە دوو حەرەکەیە.',
    ],
    mistakes: [
      'نەکردنی قەڵقەلە لە ساکنی ق ط ب ج د.',
      'زیادەڕۆیی لە قەڵقەلە یان لە تکریری ڕ.',
      'نەکردنی غوننە لە ن و م ی شەددار.',
    ],
    examples: [
      TajweedExample('ٱلصَّـٰبِرِينَ', ref: '2:153', note: 'صفیر لە ص'),
      TajweedExample('يَطْمَعُونَ', note: 'قەڵقەلەی بچووک لە ط'),
      TajweedExample('قُلْ أَعُوذُ بِرَبِّ ٱلْفَلَقِ',
          ref: '113:1', note: 'قەڵقەلەی گەورە لە ق (لە وەستاندا)'),
      TajweedExample('ٱلْيَوْمَ', note: 'لین لە واو'),
      TajweedExample('وَٱلشَّمْسِ', ref: '91:1', note: 'تفشی لە ش'),
      TajweedExample('إِنَّ', note: 'غوننە لە ن ی شەددار'),
    ],
  ),
  // ----------------------------------------------------------------- 23
  TajweedLesson(
    id: 23,
    titleKu: 'وەستان و دەستپێکردنەوە (زیادە)',
    titleAr: 'الوقف والابتداء',
    video: 'وانەی زیادە: لە پلەیلیستەکەی مامۆستا سەردار نییە',
    summary:
        'وەستان بۆ هەناسەدانە و دەبێت لە شوێنێک بێت کە واتا تێک نەچێت؛ دەستپێکردنەوەش دەبێت لە شوێنێکەوە بێت کە واتای ڕاست بدات.',
    numberedRules: true,
    rules: [
      'چۆن دەوەستیت: پیتی کۆتایی ساکن دەکەیت (بێ بزوێن). تەنوینی فەتح دەبێتە ئەلیف (عَلِيمًا ← عَلِيمَا)، تەنوینی زەمە و کەسرە لادەچن (عَلِيمٌ ← عَلِيمْ).',
      'تای خڕ (ة: ئەو تایەی لە کۆتایی وشە دێت و دوو خاڵی لەسەرە) لە کاتی وەستاندا دەبێتە «ه» (جَنَّةٌ ← جَنَّهْ) و لە کاتی بەردەوامبووندا «ت». تای کراوە (ت) لە هەموو حاڵەتێکدا «ت»ە (رَحْمَتُ ← رَحْمَتْ).',
      'وەستانی تەواو (تام): واتا و ڕستە تەواوە و هیچ پەیوەندییەکی بە وشەکانی دوای خۆیەوە نییە.',
      'وەستانی کافی: ڕستەکە تەواوە بەڵام لە ڕووی واتاوە هێشتا بە دوای خۆیەوە پەیوەستە.',
      'وەستانی حەسەن: واتایەکی باشی هەیە بەڵام لە ڕووی ڕێزمانەوە بە دوای خۆیەوە بەستراوە. دەتوانیت لەسەری بوەستیت بەڵام لە دوایەوە دەست پێناکەیتەوە.',
      'وەستانی قەبیح (ناشیرین): واتا دەشێوێنێت (وەک وەستان لەسەر «لَا» بەتەنها). نابێت، مەگەر بە ناچاری (وەک هەناسە بڕان).',
      'نیشانەکانی مصحف: م = پێویستە بوەستیت؛ لا = مەوەستە؛ ج = ڕێگەپێدراوە (هەردوو شێوە دروستە)؛ قلى = وەستان باشترە؛ صلى = بەردەوامبوون باشترە.',
      'نیشانەی ۛ (موعانەقە: سێ خاڵ) کە لە دوو شوێنی نزیک یەک دێت: لە یەکێکیان دەوەستیت نەک هەردووکیان.',
      'شێوەکانی وەستان لەسەر پیتی بزوێنراو: سکوون (ساکنکردنی تەواو، باوترینە)؛ ڕەوم (بەشێک لە حەرەکەی زەمە یان کەسرە بە دەنگێکی زۆر لاواز دەمێنێتەوە، بۆ فەتحە نییە)؛ ئیشمام (تەنها بۆ زەمە: لێوەکان خڕ دەکەیتەوە بێ دەنگ).',
      'سەکتە (وەستانێکی زۆر کورت بێ هەناسەدان) لە ڕیوایەتی حەفسدا لە چوار شوێن هەیە: «عِوَجًا ۜ قَيِّمًا» (١٨:١-٢)، «مَّرْقَدِنَا ۜ هَـٰذَا» (٣٦:٥٢)، «مَنْ ۜ رَاقٍ» (٧٥:٢٧)، «بَلْ ۜ رَانَ» (٨٣:١٤).',
    ],
    mistakes: [
      'وەستان لەسەر پیتی بزوێنراو بێ ساکنکردنی.',
      'وەستان لە شوێنێک کە واتا دەشێوێنێت.',
    ],
    examples: [
      TajweedExample('ذَٰلِكَ ٱلْكِتَـٰبُ لَا رَيْبَ ۛ فِيهِ ۛ هُدًى لِّلْمُتَّقِينَ',
          ref: '2:2', note: 'موعانەقە: لە یەکێکیان بوەستە'),
      TajweedExample('جَنَّةٍ عَرْضُهَا', ref: '57:21', note: 'ة: لە وەستان «ه»'),
      TajweedExample('رَحْمَتُ ٱللَّهِ', ref: '11:73', note: 'ت: لە وەستانیش «ت»'),
    ],
  ),
  // ----------------------------------------------------------------- 24
  TajweedLesson(
    id: 24,
    titleKu: 'هەڵەکانی خوێندنەوە و ئاداب (زیادە)',
    titleAr: 'اللحن الجلي والخفي وآداب التلاوة',
    video: 'وانەی زیادە: لە پلەیلیستەکەی مامۆستا سەردار نییە',
    summary:
        'لەحن واتە هەڵە لە خوێندنەوەی قورئاندا. دوو جۆرە: ئاشکرا (جەلی) و شاراوە (خەفی).',
    rules: [
      'لەحنی جەلی (هەڵەی ئاشکرا): گۆڕینی پیت یان بزوێنێک بە شێوەیەک کە واتا بگۆڕێت، وەک خوێندنەوەی ع وەک ء. خوێندنەوەکە دەشێوێنێت.',
      'لەحنی خەفی (هەڵەی شاراوە): هەڵەیەکی ورد کە واتا ناگۆڕێت، وەک نەکردنی غوننە، کورتکردنی مەد، یان قورسکردنی پیتی تەنک.',
      'وشە تایبەتییەکانی ڕیوایەتی حەفس: ئیمالە لە «مَجْرَىٰهَا» (١١:٤١)؛ ئیشمام لە «تَأْمَنَّا» (١٢:١١)؛ تەسهیلی هەمزەی دووەم لە «ءَاعْجَمِىٌّ» (٤١:٤٤)؛ و «بَصْطَةً» (٧:٦٩) و «ٱلْمُصَيْطِرُونَ» (٥٢:٣٧) بە پیتی «ص» دەخوێنرێن.',
      'ئاداب (ڕێزگرتن): بە دەنگی ئارام و ڕوون بخوێنە، بە تەرتیل (هێواش و ڕێک) و بێ پەلە، لە شوێنێکی پاک و بە دڵی ئامادە.',
      'تەجوید بە مامۆستایەکی شارەزا و گوێگرتن لێی وەردەگیرێت. ئەم وانانە و مایکی ئەپەکە تەنها یارمەتیدەرن.',
    ],
    mistakes: [
      'حەدسکردنی وشە بێ ئەوەی ڕاستەوخۆ لە مصحفەکە بیخوێنیتەوە.',
      'پشت بەستن بە ئەپەکە بێ ئەوەی بۆ مامۆستا بخوێنیتەوە.',
    ],
    examples: [
      TajweedExample('ٱلْعَـٰلَمِينَ', ref: '1:2', note: 'ع نابێت وەک ء بخوێندرێتەوە'),
      TajweedExample('ٱلصِّرَٰطَ', ref: '1:6', note: 'ص نابێت وەک س بخوێندرێتەوە'),
    ],
  ),
];

/// Which Tajweed lessons the user has opened, kept on the phone (offline).
// ============================================================
//  Tajweed bridge: Recitation coach <-> Tajweed lessons
//
//  1. Strictness by coach level (kCoachLevels):
//       level 1  tajweed slips are ignored (only wrong words are corrected)
//       level 2  the core rules are checked (madd lazim / muttasil / badal /
//                asli, ghunna, idgham, ikhfa, iqlab, shadda, tanween); fine
//                details (qalqala, tafkhim, ra, lam of Allah, jaiz madds and
//                every "too long" remark: madd / ghunna) are not reported
//       level 3  everything the engine reports is checked: madd length,
//                ghunna timing, qalqala, ...
//  2. Context-aware: an engine report is dropped when the lessons say the
//     reading is allowed or the rule does not apply to this word:
//       - madd arid / lin (lesson 16): 2, 4 or 6 counts are all correct
//         (only a lost madd, "too short", is a mistake)
//       - tanween at the end of an ayah is dropped when stopping (lesson 23)
//       - idgham needs a noon / tanween at the END of a word and a letter of
//         (ي ر م ل و ن) at the start of the next word (lesson 2): never
//         inside one word (ٱلدُّنْيَا), never when stopping
//       - qalqala needs a sakin qalqala letter (lesson 22), shadda needs a
//         shadda, tanween needs a tanween
//  3. Lesson mapping: every reported error is mapped to the lesson that
//     teaches it (see _lessonOf), using the real ids of kTajweedLessons
//     1..24 (1..22 = the teacher's playlist, 23..24 = waqf and lahn).
//
//  The engine (package recite_quran) does the acoustic measuring. Its error
//  maps are classified by keywords (Arabic / English). Set kTajweedDebug to
//  see the raw errors in the log and extend the keyword lists if needed.
// ============================================================
const bool kTajweedDebug = false;

enum TajweedKind {
  maddAsli,
  maddMuttasil,
  maddMunfasil,
  maddBadal,
  maddLazim,
  maddArid,
  maddLin,
  maddOther,
  ghunna,
  izhar,
  idgham,
  iqlab,
  ikhfa,
  qalqala,
  shadda,
  tanween,
  tafkhim,
  raa,
  lamJalala,
  lamTarif,
  waqf,
  hamzaWasl,
  other,
}

enum TajweedDir { unknown, tooShort, tooLong }

class TajweedFinding {
  final TajweedKind kind;
  final TajweedDir dir;
  final int lessonId; // 0 = no lesson
  final bool flag; // true: the coach reports it
  final String why; // for the log
  const TajweedFinding(this.kind, this.dir, this.lessonId, this.flag, this.why);
}

class TajweedVerdict {
  final bool flag; // at least one finding must be reported
  final int lessonId; // lesson of the first reported finding (else first finding)
  final String detail; // Kurdish text for the coach message
  final TajweedKind kind; // kind of the first reported finding
  final TajweedDir dir; // too short / too long / unknown
  const TajweedVerdict(this.flag, this.lessonId, this.detail,
      [this.kind = TajweedKind.other, this.dir = TajweedDir.unknown]);
  static const TajweedVerdict none = TajweedVerdict(false, 0, '');
}

class _TajCls {
  final TajweedKind kind;
  final TajweedDir dir;
  const _TajCls(this.kind, this.dir);
}

/// The lesson with this id (null when it does not exist).
TajweedLesson? tajweedLessonById(int id) {
  for (final l in kTajweedLessons) {
    if (l.id == id) return l;
  }
  return null;
}

class TajweedBridge {
  TajweedBridge._();

  /// kind -> lesson id of kTajweedLessons
  static const Map<TajweedKind, int> _lessonOf = <TajweedKind, int>{
    TajweedKind.maddAsli: 15,
    TajweedKind.maddMuttasil: 16,
    TajweedKind.maddMunfasil: 16,
    TajweedKind.maddBadal: 16,
    TajweedKind.maddLazim: 16,
    TajweedKind.maddArid: 16,
    TajweedKind.maddLin: 16,
    TajweedKind.maddOther: 15,
    TajweedKind.ghunna: 22,
    TajweedKind.izhar: 3,
    TajweedKind.idgham: 2,
    TajweedKind.iqlab: 4,
    TajweedKind.ikhfa: 5,
    TajweedKind.qalqala: 22,
    TajweedKind.shadda: 22, // refined by the word (_shaddaLesson)
    TajweedKind.tanween: 3, // refined by the next word (nunLesson)
    TajweedKind.tafkhim: 21,
    TajweedKind.raa: 7,
    TajweedKind.lamJalala: 12,
    TajweedKind.lamTarif: 11,
    TajweedKind.waqf: 23,
    TajweedKind.hamzaWasl: 13,
    TajweedKind.other: 24, // lahn: lesson of reading mistakes
  };

  static const Map<TajweedKind, String> _label = <TajweedKind, String>{
    TajweedKind.maddAsli: 'مەددی سروشتی',
    TajweedKind.maddMuttasil: 'مەددی متصل',
    TajweedKind.maddMunfasil: 'مەددی منفصل',
    TajweedKind.maddBadal: 'مەددی بەدەل',
    TajweedKind.maddLazim: 'مەددی لازم',
    TajweedKind.maddArid: 'مەددی عارض',
    TajweedKind.maddLin: 'مەددی لین',
    TajweedKind.maddOther: 'مەد',
    TajweedKind.ghunna: 'غوننە',
    TajweedKind.izhar: 'ئیزهار',
    TajweedKind.idgham: 'ئیدغام',
    TajweedKind.iqlab: 'ئیقلاب',
    TajweedKind.ikhfa: 'ئیخفا',
    TajweedKind.qalqala: 'قەڵقەلە',
    TajweedKind.shadda: 'شەدە',
    TajweedKind.tanween: 'تەنوین',
    TajweedKind.tafkhim: 'قورس و تەنک',
    TajweedKind.raa: 'حوکمی ڕاء',
    TajweedKind.lamJalala: 'لامی «الله»',
    TajweedKind.lamTarif: 'لامی تەعریف',
    TajweedKind.waqf: 'وەستان',
    TajweedKind.hamzaWasl: 'هەمزەی وەسڵ',
    TajweedKind.other: 'هەڵەی تەجوید',
  };

  /// The heavy rules: the only tajweed slips the balanced level (2) corrects.
  /// Everything else (ghunna, ikhfa, izhar, qalqala, short madds ...) is for
  /// level 3.
  static const Set<TajweedKind> _heavy = <TajweedKind>{
    TajweedKind.maddMuttasil,
    TajweedKind.shadda,
  };

  /// Strongest cause first (lesson 16: the stronger madd wins).
  static const List<TajweedKind> _rank = <TajweedKind>[
    TajweedKind.maddLazim,
    TajweedKind.maddMuttasil,
    TajweedKind.maddArid,
    TajweedKind.maddMunfasil,
    TajweedKind.maddBadal,
    TajweedKind.maddAsli,
  ];

  static const List<int> _idghamLetters = <int>[
    0x064A, 0x0631, 0x0645, 0x0644, 0x0648, 0x0646, // ي ر م ل و ن
  ];
  static const List<int> _izharLetters = <int>[
    0x0621, 0x0622, 0x0623, 0x0625, 0x0647, 0x0639, 0x062D, 0x063A, 0x062E,
  ];

  static final RegExp _maddRe = RegExp(
      r'madd|elongat|prolong|(?<![\u0621-\u064A])ال?مد(?![\u0621-\u064A])');
  static final RegExp _linRe = RegExp(r'\bleen\b|\blin\b');
  static final RegExp _shortRe = RegExp(
      r'\bshort|underheld|defect|insufficient|missing|omitted|not\s+(?:enough|held|extended|prolonged)|قصير|قصر|ناقص|نقص|عدم|لم يمد');
  static final RegExp _longRe = RegExp(
      r'\blong|overheld|surplus|excess|too much|over[-\s]?(?:extend|prolong)|طويل|زائد|زياده|اطال|مبالغ');

  // ---------------------------------------------------------------
  //  1. engine error -> kind + direction
  // ---------------------------------------------------------------
  static String _blob(dynamic e) {
    final sb = StringBuffer();
    void add(dynamic v, int depth) {
      if (v == null || depth > 4) return;
      if (v is Map) {
        v.forEach((k, x) {
          if (x == true) {
            sb.write(' ');
            sb.write(k);
          }
          add(x, depth + 1);
        });
      } else if (v is Iterable) {
        for (final x in v) {
          add(x, depth + 1);
        }
      } else if (v is! bool) {
        sb.write(' ');
        sb.write(v);
      }
    }

    add(e, 0);
    if (e is! Map && e is! Iterable && e is! String) {
      try {
        add((e as dynamic).toJson(), 0);
      } catch (_) {}
    }
    return sb.toString().toLowerCase();
  }

  static _TajCls classify(dynamic err) {
    final t = _blob(err);
    final a = t
        .replaceAll(_arStrip, '')
        .replaceAll(RegExp('[أإآٱ]'), 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه');
    bool has(List<String> keys) {
      for (final k in keys) {
        if (t.contains(k) || a.contains(k)) return true;
      }
      return false;
    }

    final sh = _shortRe.hasMatch(t) || _shortRe.hasMatch(a);
    final lg = _longRe.hasMatch(t) || _longRe.hasMatch(a);
    // The engine states it directly (TajweedDurationStatus: valid = 0,
    // underheld = 1, overheld = 2, sent as an index or as a name). That is
    // more reliable than keywords, and an index has no keyword at all.
    TajweedDir? direct;
    if (err is Map) {
      final ds = err['durationStatus'] ?? err['durationStatusIndex'];
      if (ds is int) {
        direct = ds == 1
            ? TajweedDir.tooShort
            : (ds == 2 ? TajweedDir.tooLong : null);
      } else if (ds is String) {
        final n = ds.toLowerCase();
        if (n.contains('under') || n.contains('defect')) {
          direct = TajweedDir.tooShort;
        } else if (n.contains('over') || n.contains('surplus')) {
          direct = TajweedDir.tooLong;
        }
      }
    }
    final dir = direct ??
        (sh == lg
            ? TajweedDir.unknown
            : (sh ? TajweedDir.tooShort : TajweedDir.tooLong));

    TajweedKind k = TajweedKind.other;
    if (has(const ['qalqal', 'قلقل'])) {
      k = TajweedKind.qalqala;
    } else if (has(const ['lazim', 'لازم'])) {
      k = TajweedKind.maddLazim;
    } else if (has(const ['muttasil', 'متصل'])) {
      k = TajweedKind.maddMuttasil;
    } else if (has(const ['munfasil', 'منفصل'])) {
      k = TajweedKind.maddMunfasil;
    } else if (has(const ['badal', 'بدل'])) {
      k = TajweedKind.maddBadal;
    } else if (has(const ['arid', 'عارض'])) {
      k = TajweedKind.maddArid;
    } else if (_linRe.hasMatch(t) || a.contains('لين')) {
      k = TajweedKind.maddLin;
    } else if (has(const ['asli', 'natural', 'tabii', 'اصلي', 'طبيعي'])) {
      k = TajweedKind.maddAsli;
    } else if (_maddRe.hasMatch(t) || _maddRe.hasMatch(a)) {
      k = TajweedKind.maddOther;
    } else if (has(const ['iqlab', 'اقلاب'])) {
      k = TajweedKind.iqlab;
    } else if (has(const ['ikhfa', 'اخفاء'])) {
      k = TajweedKind.ikhfa;
    } else if (has(const ['idgham', 'ادغام'])) {
      k = TajweedKind.idgham;
    } else if (has(const ['izhar', 'اظهار'])) {
      k = TajweedKind.izhar;
    } else if (has(const ['ghunn', 'غنه', 'nasal'])) {
      k = TajweedKind.ghunna;
    } else if (has(const ['shadd', 'tashdid', 'شده', 'تشديد'])) {
      k = TajweedKind.shadda;
    } else if (has(const ['tanw', 'تنوين', 'تنوین'])) {
      k = TajweedKind.tanween;
    } else if (has(const ['tafkh', 'tarqiq', 'تفخيم', 'ترقيق'])) {
      k = TajweedKind.tafkhim;
    } else if (has(const ['shams', 'qamar', 'شمسي', 'قمري'])) {
      k = TajweedKind.lamTarif;
    } else if (has(const ['waqf', 'وقف'])) {
      k = TajweedKind.waqf;
    } else if (has(const ['wasl', 'وصل'])) {
      k = TajweedKind.hamzaWasl;
    }
    return _TajCls(k, dir);
  }

  static bool _isMadd(TajweedKind k) =>
      k == TajweedKind.maddAsli ||
      k == TajweedKind.maddMuttasil ||
      k == TajweedKind.maddMunfasil ||
      k == TajweedKind.maddBadal ||
      k == TajweedKind.maddLazim ||
      k == TajweedKind.maddArid ||
      k == TajweedKind.maddLin ||
      k == TajweedKind.maddOther;

  // ---------------------------------------------------------------
  //  2. what the vowelled text of the word says (the lessons' rules)
  // ---------------------------------------------------------------
  static bool _has(_Cluster c, int code) {
    var first = true;
    for (final r in c.text.runes) {
      if (first) {
        first = false;
        continue;
      }
      if (r == code) return true;
    }
    return false;
  }

  static int _raw(_Cluster c) => c.text.runes.first;
  static int _base(_Cluster c) => _foldRune(c.text.runes.first);
  static bool _isSakin(_Cluster c) => _has(c, 0x0652) || _has(c, 0x06E1);
  static bool _hasTanween(_Cluster c) =>
      _has(c, 0x064B) || _has(c, 0x064C) || _has(c, 0x064D);
  static bool _hasVowel(_Cluster c) =>
      _has(c, 0x064E) || _has(c, 0x064F) || _has(c, 0x0650);
  static bool _isHamza(int r) =>
      r == 0x0621 ||
      r == 0x0622 ||
      r == 0x0623 ||
      r == 0x0624 ||
      r == 0x0625 ||
      r == 0x0626;

  /// The cluster [i] is (or carries) a long-vowel letter: alef after fatha,
  /// waw after damma, ya after kasra, a letter with a dagger alef, or آ.
  static bool _carrier(List<_Cluster> cl, int i) {
    final c = cl[i];
    final raw = _raw(c);
    if (_has(c, 0x0670)) return true;
    if (raw == 0x0622) return true;
    if (i == 0 || raw == 0x0671) return false;
    if (_hasVowel(c) || _has(c, _kShadda) || _hasTanween(c)) return false;
    final f = _foldRune(raw);
    final prev = cl[i - 1];
    if (f == 0x0627) return _has(prev, 0x064E);
    if (f == 0x0648) return _has(prev, 0x064F);
    if (f == 0x064A) {
      return _has(prev, 0x0650) ||
          ((raw == 0x0649 || raw == 0x06CC) && _has(prev, 0x064E));
    }
    return false;
  }

  static int _firstRaw(String s) {
    for (final r in s.runes) {
      if (_arStrip.hasMatch(String.fromCharCode(r))) continue;
      return r;
    }
    return 0;
  }

  /// Which madd the word contains (the strongest one), from its own text.
  /// [next] = next word of the ayah ('' = none), [atWaqf] = last word of an ayah.
  static TajweedKind maddKind(List<_Cluster> cl, String next, bool atWaqf) {
    final found = <TajweedKind>{};
    for (var i = 0; i < cl.length; i++) {
      if (!_carrier(cl, i)) continue;
      if (_has(cl[i], 0x0621)) {
        // a hamza written right after the madd letter (جَآءَ): same word
        found.add(TajweedKind.maddMuttasil);
        continue;
      }
      if (i + 1 < cl.length) {
        final nx = cl[i + 1];
        if (_isHamza(_raw(nx))) {
          found.add(TajweedKind.maddMuttasil);
          continue;
        }
        if (_has(nx, _kShadda) || _isSakin(nx)) {
          found.add(TajweedKind.maddLazim);
          continue;
        }
        if (atWaqf && i + 2 == cl.length) {
          found.add(TajweedKind.maddArid);
          continue;
        }
      } else if (next.isNotEmpty && _isHamza(_firstRaw(next))) {
        found.add(TajweedKind.maddMunfasil);
        continue;
      }
      if ((i > 0 &&
              (_isHamza(_raw(cl[i - 1])) || _has(cl[i - 1], 0x0621))) ||
          (i == 0 && _raw(cl[i]) == 0x0622)) {
        found.add(TajweedKind.maddBadal);
        continue;
      }
      found.add(TajweedKind.maddAsli);
    }
    for (final k in _rank) {
      if (found.contains(k)) return k;
    }
    // disconnected letters at the start of a surah (الٓمٓ): madd lazim harfi
    if (cl.length <= 3 && cl.any((c) => _has(c, 0x0653))) {
      return TajweedKind.maddLazim;
    }
    if (atWaqf && cl.length >= 3) {
      final i = cl.length - 2;
      final f = _base(cl[i]);
      if ((f == 0x0648 || f == 0x064A) &&
          _isSakin(cl[i]) &&
          _has(cl[i - 1], 0x064E)) {
        return TajweedKind.maddLin;
      }
    }
    return TajweedKind.maddOther;
  }

  /// Lesson of the noon-sakin / tanween / meem-sakin rule that applies to
  /// this word (its end, then its inside); 0 = the text does not say.
  static int nunLesson(List<_Cluster> cl, String next) {
    if (cl.isEmpty) return 0;
    final last = cl.last;
    final lb = _base(last);
    final plain = !(_hasVowel(last) || _has(last, _kShadda) || _hasTanween(last));
    var tanween = _hasTanween(last);
    if (!tanween && cl.length >= 2 && lb == 0x0627 && _has(cl[cl.length - 2], 0x064B)) {
      tanween = true; // fathatan written on the letter before the alef
    }
    final nunSakin = lb == 0x0646 && plain;
    final mimSakin = lb == 0x0645 && plain;
    if (next.isNotEmpty && (tanween || nunSakin || mimSakin)) {
      final r = _firstRaw(next);
      if (r != 0 && r != 0x0671) {
        final f = _foldRune(r);
        if (mimSakin) {
          if (f == 0x0628) return 9; // ikhfa shafawi
          if (f == 0x0645) return 21; // two meems meet
          return 10; // izhar shafawi
        }
        if (_izharLetters.contains(r)) return 5;
        if (_idghamLetters.contains(f)) return 6;
        if (f == 0x0628) return 7;
        return 8;
      }
      return 0;
    }
    // inside the word: izhar / iqlab / ikhfa (never idgham)
    for (var i = 0; i + 1 < cl.length; i++) {
      final c = cl[i];
      if (_base(c) != 0x0646) continue;
      if (_hasVowel(c) || _has(c, _kShadda) || _hasTanween(c)) continue;
      final r = _raw(cl[i + 1]);
      final f = _foldRune(r);
      if (_izharLetters.contains(r) || _idghamLetters.contains(f)) return 5;
      if (f == 0x0628) return 7;
      return 8;
    }
    return 0;
  }

  /// Lesson for a doubled letter: after a madd letter 14, noon / meem 11,
  /// lam of al- before a sun letter 20, any other doubled letter 21.
  static int _shaddaLesson(List<_Cluster> cl) {
    for (var i = 1; i < cl.length; i++) {
      // a madd letter before the doubled letter wins (ٱلضَّآلِّينَ)
      if (_has(cl[i], _kShadda) && _carrier(cl, i - 1)) return 14;
    }
    for (var i = 0; i < cl.length; i++) {
      if (!_has(cl[i], _kShadda)) continue;
      final f = _base(cl[i]);
      if (f == 0x0646 || f == 0x0645) return 11;
      if (i >= 2 &&
          _base(cl[i - 1]) == 0x0644 &&
          _foldRune(_raw(cl[i - 2])) == 0x0627) {
        return 20;
      }
      return 21;
    }
    return 0;
  }

  static bool _hasQalqala(List<_Cluster> cl, bool atWaqf) {
    const q = <int>[0x0642, 0x0637, 0x0628, 0x062C, 0x062F]; // ق ط ب ج د
    for (var i = 0; i < cl.length; i++) {
      if (!q.contains(_base(cl[i]))) continue;
      if (_isSakin(cl[i]) || (atWaqf && i == cl.length - 1)) return true;
    }
    return false;
  }

  static bool _hasNunMim(List<_Cluster> cl, {bool stopping = false}) {
    for (final c in cl) {
      final b = _base(c);
      if (stopping) {
        // stopping on a word: its tanween is dropped (fathatan -> alif), so the
        // noon / tanween rules (izhar, ikhfa, ghunna) can only come from a noon or
        // meem INSIDE the word that is sakin or doubled
        if ((b == 0x0646 || b == 0x0645) && (_isSakin(c) || _has(c, _kShadda))) {
          return true;
        }
        continue;
      }
      if (b == 0x0646 || b == 0x0645 || _hasTanween(c)) return true;
    }
    return false;
  }

  /// Does the engine's claim make sense for this word? (the lessons' rules)
  static bool _fits(
      TajweedKind k, List<_Cluster> cl, String next, bool atWaqf) {
    if (cl.isEmpty) return true;
    switch (k) {
      case TajweedKind.qalqala:
        return _hasQalqala(cl, atWaqf);
      case TajweedKind.shadda:
        return cl.any((c) => _has(c, _kShadda));
      case TajweedKind.tanween:
        return cl.any(_hasTanween) ||
            (cl.length >= 2 && _has(cl[cl.length - 2], 0x064B));
      case TajweedKind.izhar:
        {
          // izhar of the throat letters (6) or izhar shafawi (10)
          final l = nunLesson(cl, next);
          return l == 5 ||
              l == 10 ||
              (l == 0 && _hasNunMim(cl, stopping: atWaqf));
        }
      case TajweedKind.ikhfa:
        {
          // ikhfa of the 15 letters (8) or ikhfa shafawi (9)
          final l = nunLesson(cl, next);
          return l == 8 ||
              l == 9 ||
              (l == 0 && _hasNunMim(cl, stopping: atWaqf));
        }
      case TajweedKind.ghunna:
        {
          // a doubled noon / meem always has ghunna
          if (cl.any((c) =>
              (_base(c) == 0x0646 || _base(c) == 0x0645) && _has(c, _kShadda))) {
            return true;
          }
          final l = nunLesson(cl, next);
          if (l == 6) {
            // idgham: ghunna only before ي ن م و (never before ل ر)
            final f = _foldRune(_firstRaw(next));
            return f == 0x064A || f == 0x0646 || f == 0x0645 || f == 0x0648;
          }
          // iqlab (7), ikhfa (8), ikhfa shafawi (9), two meems (21)
          if (l == 7 || l == 8 || l == 9 || l == 21) return true;
          // izhar (5, 10) has no ghunna
          if (l == 5 || l == 10) return false;
          return _hasNunMim(cl, stopping: atWaqf);
        }
      case TajweedKind.idgham:
        {
          if (next.isEmpty) return false; // stopping: nothing to merge with
          final l = nunLesson(cl, next);
          return l == 6 || (l == 0 && _hasNunMim(cl));
        }
      case TajweedKind.iqlab:
        {
          if (next.isEmpty) return false;
          final l = nunLesson(cl, next);
          return l == 7 || (l == 0 && _hasNunMim(cl));
        }
      default:
        return true;
    }
  }

  /// Is the reading allowed by the lessons although the engine complains?
  static bool _permissible(TajweedKind k, TajweedDir d, bool atWaqf) {
    switch (k) {
      case TajweedKind.maddArid:
      case TajweedKind.maddLin:
        return d != TajweedDir.tooShort; // 2, 4 or 6 counts are all correct
      case TajweedKind.tanween:
        return atWaqf; // the tanween is dropped when stopping
      default:
        return false;
    }
  }

  /// nunLesson() rule code (5 izhar, 6 idgham, 7 iqlab, 8 ikhfa, 9 ikhfa
  /// shafawi, 10 izhar shafawi, 21 mithlayn) -> lesson id of kTajweedLessons.
  static int _nunLessonId(int code) {
    switch (code) {
      case 5:
        return 3;
      case 6:
        return 2;
      case 7:
        return 4;
      case 8:
        return 5;
      case 9:
      case 10:
        return 6;
      case 21:
        return 8;
      default:
        return 0;
    }
  }

  /// _shaddaLesson() code (14 madd + shaddah, 11 noon / meem, 20 lam of al-,
  /// 21 other doubled letter) -> lesson id of kTajweedLessons.
  static int _shaddaLessonId(int code) {
    switch (code) {
      case 14:
        return 16;
      case 11:
        return 22;
      case 20:
        return 11;
      case 21:
        return 8;
      default:
        return 0;
    }
  }

  static int _lessonFor(TajweedKind k, List<_Cluster> cl, String next) {
    switch (k) {
      case TajweedKind.tanween:
        {
          final l = _nunLessonId(nunLesson(cl, next));
          return l != 0 ? l : 3;
        }
      case TajweedKind.shadda:
        {
          final l = _shaddaLessonId(_shaddaLesson(cl));
          return l != 0 ? l : 22;
        }
      case TajweedKind.idgham:
      case TajweedKind.ikhfa:
      case TajweedKind.izhar:
      case TajweedKind.iqlab:
        {
          final l = _nunLessonId(nunLesson(cl, next));
          return l != 0 ? l : (_lessonOf[k] ?? 0);
        }
      default:
        return _lessonOf[k] ?? 0;
    }
  }

  // ---------------------------------------------------------------
  //  3. the verdict of the coach
  // ---------------------------------------------------------------
  /// [errs] = tajweedErrors of the engine for [word]. [level] = settings.coachLevel.
  static TajweedVerdict judge(List<dynamic>? errs,
      {required String word,
      String next = '',
      bool atWaqf = false,
      required int level}) {
    if (errs == null || errs.isEmpty) return TajweedVerdict.none;
    final cl = word.isEmpty ? <_Cluster>[] : _clustersCached(word);
    final out = <TajweedFinding>[];
    final seen = <String>{};
    for (final e in errs) {
      if (kTajweedDebug) debugPrint('[tajweed] engine error: $e');
      final c = classify(e);
      var kind = c.kind;
      // The word's own text decides WHICH madd it is (except arid / lin,
      // which depend on a stop the engine heard).
      if (_isMadd(kind) &&
          kind != TajweedKind.maddArid &&
          kind != TajweedKind.maddLin &&
          cl.isNotEmpty) {
        final tk = maddKind(cl, next, atWaqf);
        if (tk != TajweedKind.maddOther) kind = tk;
      }
      if (!seen.add('${kind.index}_${c.dir.index}')) continue;
      final lesson = _lessonFor(kind, cl, next);
      var flag = true;
      var why = 'reported by the engine';
      if (!_fits(kind, cl, next, atWaqf)) {
        flag = false;
        why = 'the rule does not apply to this word (lesson $lesson)';
      } else if (_permissible(kind, c.dir, atWaqf)) {
        flag = false;
        why = 'allowed by lesson $lesson';
      } else if (level == 2 &&
          (!_heavy.contains(kind) || c.dir == TajweedDir.tooLong)) {
        flag = false;
        why = 'level 2: only the heavy rules are corrected (all from level 3)';
      }
      if (kTajweedDebug) {
        debugPrint(
            '[tajweed]   -> ${kind.name} ${c.dir.name} lesson $lesson flag=$flag ($why)');
      }
      out.add(TajweedFinding(kind, c.dir, lesson, flag, why));
    }
    if (out.isEmpty) return TajweedVerdict.none;
    final flagged = out.where((f) => f.flag).toList();
    final first = flagged.isNotEmpty ? flagged.first : out.first;
    var detail = '';
    if (flagged.isNotEmpty) {
      final parts = <String>[];
      for (final f in flagged.take(2)) {
        final d = f.dir == TajweedDir.tooShort
            ? ' (کورتە)'
            : (f.dir == TajweedDir.tooLong ? ' (زۆر درێژە)' : '');
        parts.add('${_label[f.kind] ?? 'هەڵەی تەجوید'}$d');
      }
      detail = parts.join(' • ');
      if (first.lessonId != 0) detail = '$detail • وانەی ${first.lessonId}';
    }
    return TajweedVerdict(
        flagged.isNotEmpty, first.lessonId, detail, first.kind, first.dir);
  }

  /// Lesson for the exact glyphs the coach marked red in a word (a wrong
  /// word the engine gave no tajweed error for): madd sign, shadda, tanween,
  /// a vowel (lahn) or a letter (makhraj). 0 = none.
  static int lessonForGlyphs(
      Iterable<int> faults, String word, String next, bool atWaqf) {
    if (word.isEmpty) return 0;
    final cl = _clustersCached(word);
    var madd = false, shad = false, tan = false, vow = false, letter = false;
    for (final key in faults) {
      final code = key & 0xFFFF;
      final pos = key >> 16;
      if (code == _kShadda) {
        shad = true;
      } else if (_isTanweenRune(code)) {
        tan = true;
      } else if (code == 0x0653 || code == 0x0670) {
        madd = true;
      } else if (_isVowelRune(code)) {
        vow = true;
      } else if (code == 0) {
        if (pos >= 0 && pos < cl.length && _carrier(cl, pos)) {
          madd = true;
        } else {
          letter = true;
        }
      }
    }
    if (madd) return _lessonOf[maddKind(cl, next, atWaqf)] ?? 15;
    if (shad) {
      final l = _shaddaLessonId(_shaddaLesson(cl));
      return l != 0 ? l : 22;
    }
    if (tan) {
      final l = _nunLessonId(nunLesson(cl, next));
      return l != 0 ? l : 3;
    }
    if (vow) return 24;
    if (letter) return 17;
    return 0;
  }
}

// ============================================================
//  Tajweed explainer: tells the reader EXACTLY what went wrong
//  ("the shaddah of ل was forgotten", "the tanween of this word ...").
//  For a wrong letter it also says where the letter is pronounced and
//  which letter it is usually confused with (kLetterInfo, all 28 letters
//  + hamza). Used by RecitationCoach (_flagNeural / _correct).
// ============================================================
class _LetterInfo {
  final String name; // Kurdish name of the letter
  final String makhraj; // where it is pronounced
  final String sifa; // its main characteristics
  final String mix; // letters it is usually confused with ('' = none)
  final String tip; // how to tell them apart
  const _LetterInfo(this.name, this.makhraj, this.sifa,
      [this.mix = '', this.tip = '']);
}

const Map<int, _LetterInfo> kLetterInfo = <int, _LetterInfo>{
  0x0621: _LetterInfo('هەمزە', 'کۆتایی قوڕگ (ئەقصای حەلق)',
      'دەنگدار و توند، لەناکاو دەردەچێت', 'ع',
      'هەمزە لەناکاو و بێ گوشار دەردەچێت، عەین بە گوشاری قوڕگی ناوەڕاست'),
  0x0627: _LetterInfo('ئەلیف', 'بۆشایی دەم و قوڕگ (جەوف)',
      'پیتی مەدە، نەرم و کێشراو'),
  0x0628: _LetterInfo('بێ', 'دوو لێو بە تەڕی بەیەکەوە',
      'دەنگدار، توند، قەلقەلە', 'م',
      'ب لێوەکان دەبەستێت و دەیانکاتەوە، م غوننەی لووتی لەگەڵە'),
  0x062A: _LetterInfo('تێ', 'سەری زمان و ڕەگی ددانە پێشەوەکانی سەرەوە',
      'بێ دەنگ، توند، تەنک', 'ط', 'ت تەنکە، ط قورس و قەلقەلەیە'),
  0x062B: _LetterInfo('سێ', 'سەری زمان و سەری ددانە پێشەوەکانی سەرەوە',
      'بێ دەنگ، نەرم، تەنک', 'س',
      'ث زمان بە نەرمی دێتە دەرەوەی ددانەکان، س زمان لە پشت ددانەکانە'),
  0x062C: _LetterInfo('جیم', 'ناوەڕاستی زمان و ئاسمانی دەم',
      'دەنگدار، توند، قەلقەلە', 'ش',
      'ج دەنگدارە و قەلقەلەی هەیە، ش نەرمە و بڵاودەبێتەوە'),
  0x062D: _LetterInfo('حێ', 'ناوەڕاستی قوڕگ', 'بێ دەنگ، نەرم، تەنک', 'ه',
      'ح لە ناوەڕاستی قوڕگ بە گوشار دەردەچێت، ه لە کۆتایی قوڕگ بە ئاسانی'),
  0x062E: _LetterInfo('خێ', 'سەرەوەی قوڕگ (ئەدنای حەلق)',
      'بێ دەنگ، نەرم، قورس', 'غ', 'خ بێ دەنگە (هەمس)، غ دەنگدارە (جەهر)'),
  0x062F: _LetterInfo('دال', 'سەری زمان و ڕەگی ددانە پێشەوەکانی سەرەوە',
      'دەنگدار، توند، قەلقەلە، تەنک', 'ض',
      'د تەنکە، ض قورسە و لە لای زمانەوە دەردەچێت'),
  0x0630: _LetterInfo('زاڵ', 'سەری زمان و سەری ددانە پێشەوەکانی سەرەوە',
      'دەنگدار، نەرم، تەنک', 'ز',
      'ذ سەری زمان لەنێوان ددانەکانە، ز ددانەکان لێک نزیکن و فیکەی هەیە'),
  0x0631: _LetterInfo('ڕێ', 'سەری زمان (کەمێک لە نوون قووڵتر)',
      'دەنگدار، لەرزۆک (تکریر)، قورس یان تەنک بەپێی ڕێسا', 'ل',
      'ر زمان دەلەرێتەوە، ل لای زمان دەبزوێت'),
  0x0632: _LetterInfo('زێ', 'سەری زمان و سەری ددانە پێشەوەکانی خوارەوە',
      'دەنگدار، فیکە (صفیر)', 'ذ',
      'ز فیکەی هەیە و زمان لە ددان نادات'),
  0x0633: _LetterInfo('سین', 'سەری زمان و سەری ددانە پێشەوەکانی خوارەوە',
      'بێ دەنگ، فیکە، تەنک', 'ص', 'س تەنکە، ص قورس و پڕە'),
  0x0634: _LetterInfo('شین', 'ناوەڕاستی زمان و ئاسمانی دەم',
      'بێ دەنگ، نەرم، بڵاوبوونەوە (تفشی)', 'ج',
      'ش بڵاودەبێتەوە و قەلقەلەی نییە'),
  0x0635: _LetterInfo('سواد', 'سەری زمان و سەری ددانە پێشەوەکانی خوارەوە',
      'بێ دەنگ، فیکە، قورس', 'س', 'ص دەبێت قورس و پڕ بخوێنرێت'),
  0x0636: _LetterInfo('زواد', 'لای زمان و ددانە ڕەنگەکان (حافة اللسان)',
      'دەنگدار، قورس، درێژبوونەوە (استطالة)', 'د ظ',
      'ض لە لای زمانەوە دەردەچێت، ظ لە سەری زمانەوە لەگەڵ ددان'),
  0x0637: _LetterInfo('تواء', 'سەری زمان و ڕەگی ددانە پێشەوەکانی سەرەوە',
      'دەنگدار، توند، قورس، قەلقەلە', 'ت',
      'ط قورس و قەلقەلەیە، ت تەنکە'),
  0x0638: _LetterInfo('زواء', 'سەری زمان و سەری ددانە پێشەوەکانی سەرەوە',
      'دەنگدار، نەرم، قورس', 'ض ذ',
      'ظ سەری زمانە لەگەڵ ددان و قورسە، ذ تەنکە'),
  0x0639: _LetterInfo('عەین', 'ناوەڕاستی قوڕگ',
      'دەنگدار، نێوان توندی و نەرمی', 'ء ح',
      'ع دەنگێکی قوڕگیی گوشراوە و دەنگدارە'),
  0x063A: _LetterInfo('غەین', 'سەرەوەی قوڕگ', 'دەنگدار، نەرم، قورس', 'خ',
      'غ دەنگدارە، خ بێ دەنگە'),
  0x0641: _LetterInfo('فێ', 'ددانە پێشەوەکانی سەرەوە و ناوەڕاستی لێوی خوارەوە',
      'بێ دەنگ، نەرم'),
  0x0642: _LetterInfo('قاف', 'کۆتایی زمان و ئاسمانی نەرمی دەم',
      'دەنگدار، توند، قورس، قەلقەلە', 'ك',
      'ق قورس و قووڵە و قەلقەلەی هەیە، ك تەنک و بێ دەنگە'),
  0x0643: _LetterInfo('کاف', 'کۆتایی زمان، کەمێک لە قاف نزیکتر بە دەمەوە',
      'بێ دەنگ، توند، تەنک', 'ق', 'ك تەنکە و قەلقەلەی نییە'),
  0x0644: _LetterInfo('لام', 'لای زمان نزیک سەری',
      'دەنگدار، نەرم (لامی «الله» دوای فەتحە/زەمە قورس دەبێت)', 'ر',
      'ل لای زمان دەبزوێت، ر زمان دەلەرێتەوە'),
  0x0645: _LetterInfo('میم', 'دوو لێو، غوننە لە لووتەوە',
      'دەنگدار، غوننە', 'ب',
      'م بە لووت دەگوزەرێت و لێوەکان تەواو دەبەسترێن'),
  0x0646: _LetterInfo('نوون', 'سەری زمان و ڕەگی ددانەکانی پێشەوە، غوننە لە لووتەوە',
      'دەنگدار، غوننە'),
  0x0647: _LetterInfo('هێ', 'کۆتایی قوڕگ', 'بێ دەنگ، نەرم', 'ح',
      'ه لە کۆتایی قوڕگەوە بە هەناسەی ئاسایی دەردەچێت'),
  0x0648: _LetterInfo('واو', 'دوو لێو (بازنەیی)، یان بۆشایی دەم کاتێک مەدە',
      'دەنگدار، نەرم'),
  0x064A: _LetterInfo('یێ', 'ناوەڕاستی زمان و ئاسمانی دەم، یان بۆشایی دەم کاتێک مەدە',
      'دەنگدار، نەرم'),
};

class TajweedExplainer {
  TajweedExplainer._();

  /// Folds letter variants onto the key used in kLetterInfo.
  static int _key(int r) {
    switch (r) {
      case 0x0622:
      case 0x0623:
      case 0x0624:
      case 0x0625:
      case 0x0626:
        return 0x0621;
      case 0x0629:
        return 0x062A;
      case 0x0649:
      case 0x06CC:
        return 0x064A;
      case 0x0671:
        return 0x0627;
      case 0x06A9:
        return 0x0643;
      default:
        return r;
    }
  }

  static const Map<int, String> _vowelName = <int, String>{
    0x064E: 'فەتحە (ـَ)',
    0x064F: 'زەمە (ـُ)',
    0x0650: 'کەسرە (ـِ)',
  };

  static const Map<int, String> _tanweenName = <int, String>{
    0x064B: 'تەنوینی فەتح (ـً)',
    0x064C: 'تەنوینی زەم (ـٌ)',
    0x064D: 'تەنوینی کەسرە (ـٍ)',
  };

  /// What the reader must do with a noon sakin / tanween (lesson id of the rule).
  static String _nunRule(int lesson) {
    switch (lesson) {
      case 5:
        return 'ئیزهار (ڕوون و بێ غوننە)';
      case 6:
        return 'ئیدغام (بچێتە ناو پیتی دواتر)';
      case 7:
        return 'ئیقلاب (بکرێتە میمی شاراوە)';
      case 8:
        return 'ئیخفا (بە غوننەوە بشاردرێتەوە)';
      case 9:
        return 'ئیخفای شەفەوی';
      case 10:
        return 'ئیزهاری شەفەوی';
      case 21:
        return 'ئیدغامی مثلین';
      default:
        return '';
    }
  }

  static String _maddName(TajweedKind k) {
    switch (k) {
      case TajweedKind.maddAsli:
        return 'مەدی سروشتی: ٢ حەرەکە درێژ بکە';
      case TajweedKind.maddMuttasil:
        return 'مەدی متصل (هەمزە لە هەمان وشەدایە): ٤ یان ٥ حەرەکە';
      case TajweedKind.maddMunfasil:
        return 'مەدی منفصل (هەمزە لە وشەی دواتر): ٤ یان ٥ حەرەکە';
      case TajweedKind.maddBadal:
        return 'مەدی بەدەل: ٢ حەرەکە';
      case TajweedKind.maddLazim:
        return 'مەدی لازم: ٦ حەرەکە';
      case TajweedKind.maddArid:
        return 'مەدی عارض بۆ وەستان: ٢ یان ٤ یان ٦ حەرەکە';
      case TajweedKind.maddLin:
        return 'مەدی لین لە وەستاندا: ٢ یان ٤ یان ٦ حەرەکە';
      default:
        return 'مەدەکە دەبێت لانی کەم ٢ حەرەکە درێژ بکرێت';
    }
  }

  /// Where a letter is pronounced and what it is confused with.
  static String letterHint(int r) {
    final i = kLetterInfo[_key(r)];
    final ch = String.fromCharCode(r);
    if (i == null) return 'پیتی «$ch» ڕاست دەرنەچووە';
    final b = StringBuffer(
        'پیتی «$ch» (${i.name}) ڕاست دەرنەچووە - مەخرەج: ${i.makhraj}');
    if (i.mix.isNotEmpty) {
      b.write(' • زۆر تێکەڵ دەکرێت لەگەڵ «${i.mix.replaceAll(' ', ' / ')}»: ${i.tip}');
    }
    return b.toString();
  }

  /// Makhraj tip for the letter at [idx] of the normalised expected word.
  static String letterTipAt(String normExpected, int idx) {
    if (idx < 0 || idx >= normExpected.length) return '';
    final r = normExpected.codeUnitAt(idx);
    final i = kLetterInfo[_key(r)];
    if (i == null) return '';
    final ch = String.fromCharCode(r);
    final b = StringBuffer('مەخرەجی «$ch»: ${i.makhraj}');
    if (i.mix.isNotEmpty) b.write(' • ${i.tip}');
    return b.toString();
  }

  /// Exact hint from the faulty glyphs of a word ([signs] = _faultKey values:
  /// position of the letter cluster + the sign, or 0 = the letter itself).
  /// '' = could not tell.
  static String explain({
    required String word,
    required Set<int> signs,
    String next = '',
    bool atWaqf = false,
  }) {
    if (word.isEmpty || signs.isEmpty) return '';
    final cl = _clustersCached(word);
    final keys = signs.toList()..sort();
    final out = <String>[];
    final seen = <String>{};
    for (final key in keys) {
      final code = key & 0xFFFF;
      final pos = key >> 16;
      if (pos < 0 || pos >= cl.length) continue;
      final r = cl[pos].text.runes.first;
      final ch = String.fromCharCode(r);
      var tag = '';
      var msg = '';
      if (code == _kShadda) {
        tag = 'shadda';
        msg = 'شەدەی پیتی «$ch» لەبیرچووە - دەبێت دووجار بخوێنرێتەوە';
        final f = _foldRune(r);
        if (f == 0x0646 || f == 0x0645) msg += ' و غوننەکەی ٢ حەرەکە بێت';
      } else if (_isTanweenRune(code)) {
        tag = 'tanween';
        msg =
            '${_tanweenName[code] ?? 'تەنوین'} لەسەر «$ch» ڕاست نەخوێندراوەتەوە - دەبێت لە کۆتاییدا دەنگی «ن»ی ساکن هەبێت';
        final l = next.isEmpty ? 0 : TajweedBridge.nunLesson(cl, next);
        final rl = _nunRule(l);
        if (rl.isNotEmpty) msg += '، لەگەڵ وشەی دواتر: $rl';
      } else if (code == 0x0653 ||
          code == 0x0670 ||
          (code == 0 && TajweedBridge._carrier(cl, pos))) {
        tag = 'madd';
        final k = TajweedBridge.maddKind(cl, next, atWaqf);
        msg = 'مەدی «$ch» کورت خوێندراوەتەوە - ${_maddName(k)}';
      } else if (_isVowelRune(code)) {
        tag = 'vowel';
        msg =
            'حەرەکەی پیتی «$ch» هەڵەیە - دەبوایە ${_vowelName[code] ?? 'حەرەکەی ڕاست'} بوایە';
      } else if (code == 0) {
        tag = 'letter';
        msg = letterHint(r);
      }
      if (msg.isEmpty) continue;
      if (!seen.add('$tag')) continue; // one line per kind of mistake
      out.add(msg);
      if (out.length >= 2) break;
    }
    return out.join(' • ');
  }

  /// Hint from the engine's own tajweed finding (when no exact glyph is known).
  static String kindHint(
      TajweedKind k, TajweedDir d, String word, String next, bool atWaqf) {
    if (word.isEmpty) return '';
    final cl = _clustersCached(word);
    final dirTxt = d == TajweedDir.tooShort
        ? 'کورتە'
        : (d == TajweedDir.tooLong ? 'زۆر درێژە' : '');
    final pre = dirTxt.isEmpty ? '' : '($dirTxt) ';
    switch (k) {
      case TajweedKind.maddAsli:
      case TajweedKind.maddMuttasil:
      case TajweedKind.maddMunfasil:
      case TajweedKind.maddBadal:
      case TajweedKind.maddLazim:
      case TajweedKind.maddArid:
      case TajweedKind.maddLin:
      case TajweedKind.maddOther:
        return 'مەدەکە $pre- ${_maddName(k)}';
      case TajweedKind.qalqala:
        {
          const q = <int>[0x0642, 0x0637, 0x0628, 0x062C, 0x062F];
          for (var i = 0; i < cl.length; i++) {
            final b = _foldRune(cl[i].text.runes.first);
            final sk = TajweedBridge._isSakin(cl[i]) ||
                (atWaqf && i == cl.length - 1);
            if (q.contains(b) && sk) {
              return 'قەڵقەلەی پیتی «${String.fromCharCode(cl[i].text.runes.first)}» نەبیسترا - دوای ساکنبوون دەبێت دەنگێکی لێدانەوەی کورت هەبێت';
            }
          }
          return 'قەڵقەلە: پیتەکانی ق ط ب ج د کاتێک ساکن دەبن دەبێت دەنگی لێدانەوە هەبێت';
        }
      case TajweedKind.ghunna:
        return 'غوننە $pre- لە «ن» و «م»ی شەددار دەبێت ٢ حەرەکە بە لووت بخوێنرێت';
      case TajweedKind.izhar:
      case TajweedKind.idgham:
      case TajweedKind.iqlab:
      case TajweedKind.ikhfa:
        {
          final l = next.isEmpty ? 0 : TajweedBridge.nunLesson(cl, next);
          final rl = _nunRule(l);
          return rl.isEmpty
              ? 'ڕێسای نوونی ساکن و تەنوین لەم وشەیەدا ڕاست نەخوێندراوەتەوە'
              : 'نوونی ساکن/تەنوین لەگەڵ وشەی «$next»: $rl';
        }
      case TajweedKind.shadda:
        return 'شەدە لەم وشەیەدا ڕاست نەخوێندراوەتەوە - پیتی شەددار دەبێت دووجار بخوێنرێتەوە';
      case TajweedKind.tanween:
        return 'تەنوینەکە ڕاست نەخوێندراوەتەوە - دەبێت دەنگی «ن»ی ساکن لە کۆتاییدا هەبێت';
      case TajweedKind.tafkhim:
        return 'پیتە قورسەکان (خ ص ض غ ط ق ظ) دەبێت قورس و پڕ بخوێنرێن، پیتەکانی دیکە تەنک';
      case TajweedKind.raa:
        return 'ڕاء: قورس یان تەنک دەخوێنرێتەوە بەپێی حەرەکەی خۆی و پیتی پێشی';
      case TajweedKind.lamJalala:
        return 'لامی «الله»: دوای فەتحە و زەمە قورس، دوای کەسرە تەنک';
      case TajweedKind.lamTarif:
        return 'لامی «ال»: پێش پیتی خۆر (شەمسی) نابیسترێت و ئیدغام دەکرێت، پێش پیتی مانگ (قەمەری) ڕوون دەخوێنرێت';
      case TajweedKind.waqf:
        return 'لە وەستاندا حەرەکەی کۆتایی لادەچێت و پیتەکە ساکن دەبێت';
      case TajweedKind.hamzaWasl:
        return 'هەمزەی وەسڵ لە ناوەڕاستی ڕستە نابیسترێت، تەنها لە دەستپێکردندا دەخوێنرێتەوە';
      default:
        return '';
    }
  }
}

class TajweedProgress extends ChangeNotifier {
  final Set<int> read = <int>{};
  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      read
        ..clear()
        ..addAll((p.getStringList('tajRead2') ?? const <String>[])
            .map(int.tryParse)
            .whereType<int>());
      notifyListeners();
    } catch (_) {}
  }

  bool isRead(int id) => read.contains(id);

  Future<void> markRead(int id) async {
    if (!read.add(id)) return;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList('tajRead2', read.map((e) => '$e').toList());
    } catch (_) {}
  }

  Future<void> reset() async {
    read.clear();
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove('tajRead2');
    } catch (_) {}
  }
}

final TajweedProgress tajProgress = TajweedProgress();

class TajweedLessonsScreen extends StatefulWidget {
  /// Opens the screen at this lesson (expanded and marked as read), e.g. the
  /// lesson the Recitation coach points to. 0 = the normal list.
  final int initialLessonId;
  const TajweedLessonsScreen({super.key, this.initialLessonId = 0});

  @override
  State<TajweedLessonsScreen> createState() => _TajweedLessonsScreenState();
}

class _TajweedLessonsScreenState extends State<TajweedLessonsScreen> {
  @override
  void initState() {
    super.initState();
    tajProgress.ensureLoaded().then((_) {
      if (widget.initialLessonId != 0) {
        tajProgress.markRead(widget.initialLessonId);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final startAt = kTajweedLessons
        .indexWhere((l) => l.id == widget.initialLessonId);
    return ListenableBuilder(
      listenable: tajProgress,
      builder: (context, _) {
        final done = tajProgress.read.length;
        final total = kTajweedLessons.length;
        return _PageScaffold(
          appBar: AppBar(
            title: const Text('تەجوید و فێرکردن',
                style: TextStyle(fontWeight: FontWeight.bold)),
            actions: [
              if (done > 0)
                IconButton(
                  tooltip: 'سفرکردنەوەی پێشکەوتن',
                  icon: const Icon(Icons.restart_alt),
                  onPressed: () => tajProgress.reset(),
                ),
            ],
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ScrollablePositionedList.builder(
                initialScrollIndex: startAt >= 0 ? startAt + 2 : 0,
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                itemCount: total + 2,
                itemBuilder: (context, i) {
                  if (i == 0) return _TajProgressCard(done: done, total: total);
                  if (i == 1) return const _TajQuizBanner();
                  final lesson = kTajweedLessons[i - 2];
                  return _TajLessonCard(
                    lesson: lesson,
                    isRead: tajProgress.isRead(lesson.id),
                    initiallyExpanded: lesson.id == widget.initialLessonId,
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TajProgressCard extends StatelessWidget {
  final int done;
  final int total;
  const _TajProgressCard({required this.done, required this.total});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _lineColor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.school, color: _green),
              const SizedBox(width: 8),
              Expanded(
                child: Text('پێشکەوتنی تۆ',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _inkColor(context))),
              ),
              Text('$done / $total',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: _mutedColor(context))),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : done / total,
              minHeight: 8,
              color: _green,
              backgroundColor: _lineColor(context),
            ),
          ),
          const SizedBox(height: 8),
          Text('هەر وانەیەک کە بیکەیتەوە وەک خوێندراو دیاری دەکرێت. هەموو وانەکان بێ ئینتەرنێت کار دەکەن.',
              style: TextStyle(
                  fontSize: 12.5, height: 1.6, color: _mutedColor(context))),
        ],
      ),
    );
  }
}

class _TajQuizBanner extends StatelessWidget {
  const _TajQuizBanner();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: const Color(0xFFB5552B),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const TajweedQuizPage())),
          child: const Padding(
            padding: EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(Icons.quiz, color: Colors.white, size: 40),
                SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('تاقیکردنەوە',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.bold)),
                      SizedBox(height: 2),
                      Text('٨ پرسیار لەسەر حوکمەکانی تەجوید',
                          style: TextStyle(color: Colors.white70, fontSize: 13)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_left, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TajLessonCard extends StatelessWidget {
  final TajweedLesson lesson;
  final bool isRead;
  final bool initiallyExpanded;
  const _TajLessonCard(
      {required this.lesson,
      this.isRead = false,
      this.initiallyExpanded = false});

  @override
  Widget build(BuildContext context) {
    final ink = _inkColor(context);
    final muted = _mutedColor(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: _cardColor(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: _lineColor(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey<int>(lesson.id),
          initiallyExpanded: initiallyExpanded,
          onExpansionChanged: (open) {
            if (open) tajProgress.markRead(lesson.id);
          },
          leading: CircleAvatar(
            backgroundColor: isRead ? _green : _green.withAlpha(30),
            child: isRead
                ? const Icon(Icons.check, color: Colors.white, size: 20)
                : Text('${lesson.id}',
                    style: const TextStyle(
                        color: _green, fontWeight: FontWeight.bold)),
          ),
          title: Text('وانەی ${lesson.id}: ${lesson.titleKu}',
              style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.bold, color: ink)),
          subtitle: Text(lesson.titleAr,
              style: TextStyle(
                  fontSize: 15, color: muted, fontFamilyFallback: _arFonts)),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(lesson.summary,
                style: TextStyle(fontSize: 15, height: 1.8, color: ink)),
            if (lesson.video.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2, left: 6),
                    child: Icon(Icons.ondemand_video, size: 16, color: _gold),
                  ),
                  Expanded(
                    child: Text(lesson.video,
                        style: TextStyle(
                            fontSize: 12.5, height: 1.5, color: muted)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            for (final r in lesson.rules)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (lesson.numberedRules)
                      Container(
                        width: 24,
                        height: 24,
                        margin: const EdgeInsets.only(top: 4, left: 8),
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(
                            color: _gold, shape: BoxShape.circle),
                        child: Text('${lesson.rules.indexOf(r) + 1}',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Colors.white)),
                      )
                    else
                      const Padding(
                        padding: EdgeInsets.only(top: 8, left: 8),
                        child: Icon(Icons.circle, size: 7, color: _gold),
                      ),
                    Expanded(
                      child: Text(r,
                          style: TextStyle(
                              fontSize: 14.5, height: 1.75, color: ink)),
                    ),
                  ],
                ),
              ),
            if (lesson.mistakes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFE53935).withAlpha(18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('هەڵەی باو:',
                        style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                            color: ink)),
                    for (final m in lesson.mistakes)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text('• $m',
                            style: TextStyle(
                                fontSize: 14, height: 1.7, color: ink)),
                      ),
                  ],
                ),
              ),
            ],
            if (lesson.examples.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('نموونە:',
                  style: TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold, color: ink)),
              for (final e in lesson.examples)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _green.withAlpha(16),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Directionality(
                        textDirection: TextDirection.rtl,
                        child: SizedBox(
                          width: double.infinity,
                          child: Text(e.text,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 26,
                                  height: 2.0,
                                  color: ink,
                                  fontFamily: _uthmaniFont,
                                  fontFamilyFallback: _tajQuranFonts)),
                        ),
                      ),
                      if (e.ref.isNotEmpty || e.note.isNotEmpty)
                        Text(
                          [
                            if (e.ref.isNotEmpty) '(${e.ref})',
                            if (e.note.isNotEmpty) e.note,
                          ].join('  •  '),
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: muted),
                        ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TajQ {
  final String phrase;
  final String answer;
  const _TajQ(this.phrase, this.answer);
}

const List<_TajQ> _kTajQuiz = [
  _TajQ('مِنْ قَبْلُ', 'إخفاء'),
  _TajQ('مِنْ هَادٍ', 'إظهار'),
  _TajQ('مِنْ بَعْدِ', 'إقلاب'),
  _TajQ('مَنْ يَقُولُ', 'إدغام'),
  _TajQ('جَاءَ', 'مد متصل'),
  _TajQ('الضَّالِّينَ', 'مد لازم'),
  _TajQ('يَقْطَعُونَ', 'قلقلة'),
  _TajQ('إِنَّ', 'غنة'),
];

const List<String> _kTajChoices = [
  'إظهار', 'إدغام', 'إقلاب', 'إخفاء', 'مد متصل', 'مد لازم', 'قلقلة', 'غنة',
];

class TajweedQuizPage extends StatefulWidget {
  const TajweedQuizPage({super.key});

  @override
  State<TajweedQuizPage> createState() => _TajweedQuizPageState();
}

class _TajweedQuizPageState extends State<TajweedQuizPage> {
  int _i = 0;
  int _score = 0;
  String? _picked;
  late List<List<String>> _options;

  @override
  void initState() {
    super.initState();
    _shuffle();
  }

  void _shuffle() {
    final rnd = math.Random();
    _options = [
      for (final q in _kTajQuiz)
        ([
          q.answer,
          ...(_kTajChoices.where((c) => c != q.answer).toList()..shuffle(rnd))
              .take(3),
        ]..shuffle(rnd)),
    ];
    _i = 0;
    _score = 0;
    _picked = null;
  }

  void _pick(String v) {
    if (_picked != null) return;
    setState(() {
      _picked = v;
      if (v == _kTajQuiz[_i].answer) _score++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final done = _i >= _kTajQuiz.length;
    return _PageScaffold(
      appBar: AppBar(
        title: const Text('تاقیکردنەوەی تەجوید',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: done ? _result(context) : _question(context),
          ),
        ),
      ),
    );
  }

  Widget _result(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.emoji_events, size: 72, color: _gold),
        const SizedBox(height: 12),
        Text('$_score / ${_kTajQuiz.length}',
            style: TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.bold,
                color: _inkColor(context))),
        const SizedBox(height: 6),
        Text(
          _score == _kTajQuiz.length
              ? 'ماشاءالله، هەموو وەڵامەکانت ڕاستن'
              : 'باشە، وانەکان دووبارە بخوێنەرەوە و هەوڵبدەرەوە',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, color: _mutedColor(context)),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () => setState(_shuffle),
          icon: const Icon(Icons.refresh),
          label: const Text('دووبارە'),
        ),
      ],
    );
  }

  Widget _question(BuildContext context) {
    final q = _kTajQuiz[_i];
    final opts = _options[_i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LinearProgressIndicator(value: (_i + 1) / _kTajQuiz.length),
        const SizedBox(height: 8),
        Text('پرسیاری ${_i + 1} لە ${_kTajQuiz.length}',
            textAlign: TextAlign.center,
            style: TextStyle(color: _mutedColor(context))),
        const SizedBox(height: 18),
        Text('ئەم نموونەیە کام حوکمی تجویدە؟',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16, color: _inkColor(context))),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 22),
          decoration: BoxDecoration(
            color: _cardColor(context),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _lineColor(context)),
          ),
          child: Text(q.phrase,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 32,
                  color: _inkColor(context),
                  fontFamilyFallback: _arFonts)),
        ),
        const SizedBox(height: 16),
        for (final o in opts)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                backgroundColor: _picked == null
                    ? null
                    : o == q.answer
                        ? const Color(0x331E7A3E)
                        : o == _picked
                            ? const Color(0x33C0392B)
                            : null,
              ),
              onPressed: () => _pick(o),
              child: Text(o,
                  style: TextStyle(
                      fontSize: 19,
                      color: _inkColor(context),
                      fontFamilyFallback: _arFonts)),
            ),
          ),
        const Spacer(),
        if (_picked != null)
          FilledButton(
            onPressed: () => setState(() {
              _i++;
              _picked = null;
            }),
            child: Text(_i + 1 == _kTajQuiz.length ? 'ئەنجام' : 'دواتر'),
          ),
      ],
    );
  }
}

/// Top banner: the city photo (assets/banner.jpg), full width, no padding,
/// no rounded corners, glued to the app bar. The box uses the photo's own
/// ratio (1392x748), so nothing is cropped.
class _DashBanner extends StatelessWidget {
  const _DashBanner();

  // Brightness / colour boost so the flag stands out.
  // Raise the first number on each row (1.18) for stronger colour, and the
  // last number (14) for more light.
  static const List<double> _boost = <double>[
    1.18, 0, 0, 0, 14, //
    0, 1.18, 0, 0, 14, //
    0, 0, 1.18, 0, 14, //
    0, 0, 0, 1, 0, //
  ];

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: AspectRatio(
        aspectRatio: 1392 / 748,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColorFiltered(
              colorFilter: const ColorFilter.matrix(_boost),
              child: Image.asset(
                'assets/banner.jpg',
                fit: BoxFit.cover, // ratio is identical, so no part is cut
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, __, ___) => const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF17394F), Color(0xFF1E7A3E)],
                    ),
                  ),
                ),
              ),
            ),
            // very soft light glow ONLY behind the Bismillah (top-start
            // corner), so the dark calligraphy reads well on the sky
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: AlignmentDirectional.topStart,
                  radius: 0.95,
                  colors: [Color(0x44FFFFFF), Color(0x00FFFFFF)],
                ),
              ),
            ),
            const Positioned.fill(
              child: Padding(
                padding: EdgeInsets.fromLTRB(22, 16, 22, 10),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_BismillahCalli()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Calligraphic Bismillah of the home banner (design 1 of Ahmed Al-Ghareeb's
/// Bismillah font). It is drawn as a vector path, so it needs no font file,
/// no pubspec entry and no ligature shaping: it looks the same on every phone.
const Color _kBismillahInk = _darkBg; // the app's dark colour

class _BismillahCalli extends StatelessWidget {
  const _BismillahCalli();

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width * 0.52;
    return SizedBox(
      width: w,
      child: const AspectRatio(
        aspectRatio: _kBismillahW / _kBismillahH,
        child: RepaintBoundary(
          child: CustomPaint(painter: _BismillahPainter()),
        ),
      ),
    );
  }
}

class _BismillahPainter extends CustomPainter {
  const _BismillahPainter();

  static final Path _path = _parseSvgPath(_kBismillahPath);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / _kBismillahW);
    canvas.drawPath(
      _path,
      Paint()
        ..color = _kBismillahInk
        ..isAntiAlias = true,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Minimal SVG path reader: absolute M L H V Q Z only (what the data below uses).
Path _parseSvgPath(String d) {
  final path = Path();
  final tok = RegExp(r'[MLQHVZ]|-?\d+(?:\.\d+)?')
      .allMatches(d)
      .map((m) => m[0]!)
      .toList();
  var i = 0;
  var cmd = 'M';
  var cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0;
  double n() => double.parse(tok[i++]);
  while (i < tok.length) {
    final t = tok[i];
    if (t == 'M' || t == 'L' || t == 'Q' || t == 'H' || t == 'V' || t == 'Z') {
      cmd = t;
      i++;
      if (cmd == 'Z') {
        path.close();
        cx = sx;
        cy = sy;
        continue;
      }
    }
    switch (cmd) {
      case 'M':
        cx = n();
        cy = n();
        sx = cx;
        sy = cy;
        path.moveTo(cx, cy);
        cmd = 'L'; // extra pairs after M are lines
        break;
      case 'L':
        cx = n();
        cy = n();
        path.lineTo(cx, cy);
        break;
      case 'H':
        cx = n();
        path.lineTo(cx, cy);
        break;
      case 'V':
        cy = n();
        path.lineTo(cx, cy);
        break;
      case 'Q':
        final x1 = n(), y1 = n();
        cx = n();
        cy = n();
        path.quadraticBezierTo(x1, y1, cx, cy);
        break;
      default:
        i++; // unknown token: skip, never loop forever
    }
  }
  return path;
}

/// One card of the dashboard: cream card, thin gold line, lace corners and an
/// emerald star badge with a gold icon (same look as the prayer-times cards).
class _DashTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _DashTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = _isDark(context);
    final s = (math.min(MediaQuery.of(context).size.width, 820.0) / 390)
        .clamp(0.85, 1.2)
        .toDouble();
    final ink = dark ? _inkColor(context) : _prInk;
    final muted = dark ? _mutedColor(context) : _prMuted;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22 * s),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF22302A), Color(0xFF1B2620)]
              : const [Color(0xFFFFFDF6), _prCream],
        ),
        border: Border.all(
            color: _prGold.withAlpha(dark ? 130 : 205), width: 1.4),
        boxShadow: const [
          BoxShadow(
              color: Color(0x2E000000), blurRadius: 9, offset: Offset(0, 4)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(22 * s),
          onTap: onTap,
          child: Stack(
            children: [
              const Positioned.fill(
                child: CustomPaint(painter: _DashLacePainter()),
              ),
              Padding(
                padding: EdgeInsets.all(10 * s),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 64 * s,
                        height: 64 * s,
                        child: CustomPaint(
                          painter: const _DashStarPainter(),
                          child: Center(
                            child: Icon(icon,
                                size: 31 * s, color: _prGoldLight),
                          ),
                        ),
                      ),
                      SizedBox(height: 8 * s),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          title,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 17 * s,
                            fontWeight: FontWeight.bold,
                            color: ink,
                          ),
                        ),
                      ),
                      SizedBox(height: 2 * s),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          subtitle,
                          maxLines: 1,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5 * s, color: muted),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Faint gold eight-pointed-star lattice (page background and footer).
class _StarLatticePainter extends CustomPainter {
  final Color color;
  final double alpha; // 0..1
  const _StarLatticePainter({required this.color, required this.alpha});

  static void draw(Canvas canvas, Rect area, Color color, double alpha) {
    const step = 46.0;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = color.withAlpha((alpha * 255).round());
    for (var row = 0; area.top + row * step < area.bottom + step; row++) {
      final cy = area.top + row * step + step / 2;
      for (var col = 0; area.left + col * step < area.right + step; col++) {
        final cx = area.left + col * step + (row.isOdd ? step / 2 : 0.0);
        const r = step * 0.46;
        for (final off in const [0.0, math.pi / 4]) {
          final path = Path();
          for (var k = 0; k < 4; k++) {
            final ang = off + k * math.pi / 2 + math.pi / 4;
            final x = cx + r * math.cos(ang);
            final y = cy + r * math.sin(ang);
            if (k == 0) {
              path.moveTo(x, y);
            } else {
              path.lineTo(x, y);
            }
          }
          path.close();
          canvas.drawPath(path, p);
        }
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) =>
      draw(canvas, Offset.zero & size, color, alpha);

  @override
  bool shouldRepaint(covariant _StarLatticePainter old) =>
      old.color != color || old.alpha != alpha;
}

/// Emerald eight-pointed badge with a double gold outline (behind tile icons).
class _DashStarPainter extends CustomPainter {
  const _DashStarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final big = size.width / 2 - 1;
    Path star(double scale) {
      final path = Path();
      for (var k = 0; k < 16; k++) {
        final ang = k * math.pi / 8;
        final r = (k.isEven ? big : big * 0.84) * scale;
        final pt = c + Offset(math.cos(ang), math.sin(ang)) * r;
        if (k == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      return path..close();
    }

    canvas.drawShadow(star(1), const Color(0xFF000000), 3, false);
    canvas.drawPath(
      star(1),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF16664B), _prEmerald],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      star(1),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.7
        ..color = _prGold,
    );
    canvas.drawPath(
      star(0.86),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7
        ..color = _prGold.withAlpha(120),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Gold lace in the two top corners of a tile.
class _DashLacePainter extends CustomPainter {
  const _DashLacePainter();

  @override
  void paint(Canvas canvas, Size size) {
    void corner() {
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;
      const n = 6;
      for (var i = 0; i < n; i++) {
        for (var j = 0; j < n; j++) {
          if (i + j >= n) continue;
          final a = (1 - (i + j) / n) * 0.5;
          p.color = _prGold.withAlpha((a * 255).round());
          final cx = 10.0 + i * 9;
          final cy = 10.0 + j * 9;
          canvas.drawPath(
            Path()
              ..moveTo(cx, cy - 5)
              ..lineTo(cx + 5, cy)
              ..lineTo(cx, cy + 5)
              ..lineTo(cx - 5, cy)
              ..close(),
            p,
          );
        }
      }
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    corner();
    canvas.translate(size.width, 0);
    canvas.scale(-1, 1);
    corner();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Cream ogee edge laid over the very bottom rim of the city photo
/// (gold line + emerald diamond). The photo itself is not changed.
class _DashEdgePainter extends CustomPainter {
  final Color bg;
  const _DashEdgePainter(this.bg);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final edge = Path()
      ..moveTo(0, h * 0.72)
      ..cubicTo(w * 0.20, h * 0.74, w * 0.34, h * 0.60, w * 0.42, h * 0.36)
      ..cubicTo(w * 0.46, h * 0.24, w * 0.48, h * 0.10, w * 0.5, 0)
      ..cubicTo(w * 0.52, h * 0.10, w * 0.54, h * 0.24, w * 0.58, h * 0.36)
      ..cubicTo(w * 0.66, h * 0.60, w * 0.80, h * 0.74, w, h * 0.72);
    final fill = Path.from(edge)
      ..lineTo(w, h + 1)
      ..lineTo(0, h + 1)
      ..close();
    canvas.drawPath(fill, Paint()..color = bg);
    canvas.drawPath(
      edge,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..shader = const LinearGradient(
          colors: [_prGoldLight, _prGold, _prGoldLight, _prGold, _prGoldLight],
        ).createShader(Offset.zero & size),
    );
    final c = Offset(w / 2, h * 0.56);
    final d = Path()
      ..moveTo(c.dx, c.dy - h * 0.42)
      ..lineTo(c.dx + h * 0.55, c.dy)
      ..lineTo(c.dx, c.dy + h * 0.42)
      ..lineTo(c.dx - h * 0.55, c.dy)
      ..close();
    canvas.drawPath(d, Paint()..color = _prEmerald);
    canvas.drawPath(
      d,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = _prGold,
    );
  }

  @override
  bool shouldRepaint(covariant _DashEdgePainter old) => old.bg != bg;
}

/// Gold line with a small diamond, next to the section title.
class _DashOrnamentLinePainter extends CustomPainter {
  const _DashOrnamentLinePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    canvas.drawLine(
      Offset(0, y),
      Offset(size.width, y),
      Paint()
        ..strokeWidth = 1.3
        ..shader = LinearGradient(
          colors: [_prGold.withAlpha(0), _prGold],
        ).createShader(Offset.zero & size),
    );
    final c = Offset(size.width * 0.62, y);
    final r = size.height * 0.34;
    canvas.drawPath(
      Path()
        ..moveTo(c.dx, c.dy - r)
        ..lineTo(c.dx + r, c.dy)
        ..lineTo(c.dx, c.dy + r)
        ..lineTo(c.dx - r, c.dy)
        ..close(),
      Paint()..color = _prGold,
    );
    for (final dx in const [-1.0, 1.0]) {
      canvas.drawCircle(c + Offset(dx * r * 2.2, 0), r * 0.32, Paint()..color = _prGold);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ---------- shared small widgets for the new pages ----------
class _RadioTile extends StatelessWidget {
  final String label;
  final String? sub;
  final bool on;
  final VoidCallback onTap;
  const _RadioTile({
    required this.label,
    required this.on,
    required this.onTap,
    this.sub,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: _cardColor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: on ? _gold : _lineColor(context)),
        ),
        child: ListTile(
          onTap: onTap,
          leading: Icon(
            on ? Icons.radio_button_checked : Icons.radio_button_off,
            color: _gold,
          ),
          title: Text(label, style: TextStyle(fontSize: 16, color: _inkColor(context))),
          subtitle: sub == null
              ? null
              : Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    sub!,
                    style: TextStyle(fontSize: 12.5, height: 1.6, color: _mutedColor(context)),
                  ),
                ),
        ),
      ),
    );
  }
}

Future<int?> _pickSurah(BuildContext context) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.of(ctx).size.height * 0.7,
      child: ListView.builder(
        itemCount: kSurahs.length,
        itemBuilder: (ctx, i) {
          final s = kSurahs[i];
          return ListTile(
            leading: _Badge(s.n),
            title: Text(
              s.ar,
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                fontFamilyFallback: _arFonts,
              ),
            ),
            subtitle: Text(s.en, textDirection: TextDirection.ltr),
            onTap: () => Navigator.of(ctx).pop(s.n),
          );
        },
      ),
    ),
  );
}

// ============================================================
//  2) Microphone & levels  (guide + difficulty + start the teacher)
// ============================================================
class MicLevelsPage extends StatefulWidget {
  const MicLevelsPage({super.key});

  @override
  State<MicLevelsPage> createState() => _MicLevelsPageState();
}

class _MicLevelsPageState extends State<MicLevelsPage> {
  late int _surah;

  @override
  void initState() {
    super.initState();
    if (settings.coachSurah >= 1 && settings.coachSurah <= 114) {
      _surah = settings.coachSurah;
    } else if (settings.lastSurah >= 1 && settings.lastSurah <= 114) {
      _surah = settings.lastSurah;
    } else {
      _surah = 1;
    }
  }

  Future<void> _choose() async {
    final n = await _pickSurah(context);
    if (n != null && mounted) setState(() => _surah = n);
  }

  // Opens the surah and switches the smart teacher (RecitationCoach) on.
  void _start() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SurahPage(number: _surah, autoCoach: true),
      ),
    );
  }

  /// Information + surah choice + start button.
  void _openStarter(
      String title, String info, String action, VoidCallback start,
      {bool options = false}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => StatefulBuilder(
        builder: (c, refresh) => _PageScaffold(
          appBar: AppBar(
              title: Text(title,
                  style: const TextStyle(fontWeight: FontWeight.bold))),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Text(info,
                      style: TextStyle(
                          fontSize: 16, height: 1.9, color: _inkColor(c))),
                  const SizedBox(height: 20),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await _choose();
                      if (c.mounted) refresh(() {});
                    },
                    icon: const Icon(Icons.menu_book),
                    label: Text('سوورەتی ${kSurahs[_surah - 1].ar}',
                        style: const TextStyle(
                            fontSize: 20, fontFamilyFallback: _arFonts)),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _gold,
                      side: const BorderSide(color: _gold, width: 1.6),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: start,
                    icon: const Icon(Icons.mic),
                    label: Text(action,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    style: FilledButton.styleFrom(
                      backgroundColor: _green,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                  if (options)
                    ListenableBuilder(
                        listenable: settings,
                        builder: (_, __) => _coachOptions()),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
  }

  /// Accuracy level + reading speed, shown inside the smart teacher page.
  Widget _coachOptions() {
    const speeds = [
      'خێرا - حدر (مەد 2 دەنگ)',
      'ناوەند - تدویر (مەد 4 دەنگ)',
      'خاو - تحقیق (مەد 5 تا 6 دەنگ)'
    ];
    Widget head(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 22, 4, 6),
          child: Text(t,
              style: const TextStyle(
                  fontSize: 17, fontWeight: FontWeight.bold, color: _gold)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head('ئاستی وردی'),
        for (var i = 0; i < kCoachLevels.length; i++)
          _RadioTile(
            label: kCoachLevels[i],
            on: settings.coachLevel == i + 2,
            onTap: () => settings.setCoachLevel(i + 2),
          ),
        head('خێرایی خوێندنەوە'),
        for (var i = 0; i < speeds.length; i++)
          _RadioTile(
            label: speeds[i],
            on: settings.coachSpeed == i,
            onTap: () => settings.setCoachSpeed(i),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        return _PageScaffold(
          appBar: AppBar(
            title: const Text('خوێندنەوە و فێرکردن',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 24),
                children: [
                  _CardGrid(children: [
                    _DashTile(
                      icon: Icons.school,
                      title: 'خوێندنەوە وشە بە وشە',
                      subtitle: 'لەگەڵ مامۆستا',
                      onTap: () => _openStarter(
                          'خوێندنەوە وشە بە وشە',
                          'مامۆستا هەر وشەیەک بەتەنیا دەخوێنێتەوە، پاشان ئایەتەکە بەسەر یەکەوە.',
                          'دەستپێکردنی خوێندنەوە',
                          () => _openLesson(context, _surah, 1)),
                    ),
                    _DashTile(
                      icon: Icons.mic,
                      title: 'مامۆستای زیرەک',
                      subtitle: 'خوێندنەوە و ڕاستکردنەوە',
                      onTap: () => _openStarter(
                          'مامۆستای زیرەکی قورئان',
                          'بخوێنە، مامۆستا گوێت لێ دەگرێت و کاتێک هەڵە بکەیت یەکسەر ڕاستت دەکاتەوە.',
                          'دەستپێکردنی مامۆستا',
                          _start,
                          options: true),
                    ),
                    _DashTile(
                      icon: Icons.info_outline,
                      title: 'زانیاریەکان',
                      subtitle: 'چۆن کار دەکات',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const _CoachInfoPage()),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ============================================================
//  3) Qibla compass
// ============================================================
class QiblaPage extends StatefulWidget {
  const QiblaPage({super.key});

  @override
  State<QiblaPage> createState() => _QiblaPageState();
}

enum _GpsState { waiting, gps, denied, deniedForever, off, error }

class _QiblaPageState extends State<QiblaPage> with WidgetsBindingObserver {
  StreamSubscription<fc.CompassEvent>? _sub;
  StreamSubscription<geo.Position>? _gpsSub;
  double? _heading; // TRUE heading: degrees clockwise from true north
  bool _noSensor = false;
  bool _poor = false; // sensor says it is not calibrated / not reliable
  bool _aligned = false; // facing the Qibla (with hysteresis, no flicker)

  // Phone position (GPS). Used only on this page, never stored or sent.
  _GpsState _gps = _GpsState.waiting;
  double? _gpsLat, _gpsLng, _gpsAcc; // acc = metres
  bool get _hasGps => _gps == _GpsState.gps && _gpsLat != null && _gpsLng != null;

  // Qibla bearing + declination for the position in use, calculated only when
  // that position changes. Without a GPS fix the chosen city is the position.
  double? _calcLat, _calcLng;
  double _q = 0;
  double? _decl; // null = outside the area the declination model is valid for

  void _ensureCalc(PrayCity c) {
    final lat = _hasGps ? _gpsLat! : c.lat;
    final lng = _hasGps ? _gpsLng! : c.lng;
    if (_calcLat == lat && _calcLng == lng) return;
    _calcLat = lat;
    _calcLng = lng;
    _q = qiblaBearing(lat, lng);
    _decl = magneticDeclinationOrNull(lat, lng, DateTime.now());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    locPrefs.ensureLoaded();
    try {
      final stream = fc.FlutterCompass.events;
      if (stream == null) {
        _noSensor = true;
      } else {
        _sub = stream.listen(_onCompass, onError: (Object _) {
          if (mounted) setState(() => _noSensor = true);
        });
      }
    } catch (_) {
      _noSensor = true;
    }
    _startGps();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _gpsSub?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Back from the phone settings (GPS switched on / permission granted).
    if (s == AppLifecycleState.resumed &&
        (_gps == _GpsState.off ||
            _gps == _GpsState.deniedForever ||
            _gps == _GpsState.error)) {
      _startGps();
    }
  }

  void _setGps(_GpsState s) {
    if (!mounted) return;
    setState(() {
      _gps = s;
      if (s != _GpsState.gps) {
        _gpsLat = null;
        _gpsLng = null;
        _gpsAcc = null;
      }
    });
  }

  Future<void> _startGps() async {
    await _gpsSub?.cancel();
    _gpsSub = null;
    if (!mounted) return;
    if (_gps != _GpsState.gps) _setGps(_GpsState.waiting);
    try {
      if (!await geo.Geolocator.isLocationServiceEnabled()) {
        _setGps(_GpsState.off);
        return;
      }
      var perm = await geo.Geolocator.checkPermission();
      if (perm == geo.LocationPermission.denied) {
        perm = await geo.Geolocator.requestPermission();
      }
      if (perm == geo.LocationPermission.deniedForever) {
        _setGps(_GpsState.deniedForever);
        return;
      }
      if (perm == geo.LocationPermission.denied ||
          perm == geo.LocationPermission.unableToDetermine) {
        _setGps(_GpsState.denied);
        return;
      }
      if (!mounted) return;
      // A new reading arrives after every 20 m of walking; the first one as
      // soon as the phone has a fix.
      _gpsSub = geo.Geolocator.getPositionStream(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
          distanceFilter: 20,
        ),
      ).listen(_onPosition, onError: (Object _) {
        _setGps(_GpsState.error);
      });
    } catch (_) {
      _setGps(_GpsState.error);
    }
  }

  void _onPosition(geo.Position p) {
    if (!mounted) return;
    // A reading worse than 5 km (cell-tower guess) is not trusted: the chosen
    // city stays in use until a better one arrives.
    if (p.accuracy > 5000 ||
        p.latitude.abs() > 90 ||
        p.longitude.abs() > 180) {
      return;
    }
    setState(() {
      _gps = _GpsState.gps;
      _gpsLat = p.latitude;
      _gpsLng = p.longitude;
      _gpsAcc = p.accuracy;
    });
  }

  Future<void> _onLocationTap() async {
    try {
      if (_gps == _GpsState.deniedForever) {
        await geo.Geolocator.openAppSettings();
      } else if (_gps == _GpsState.off) {
        await geo.Geolocator.openLocationSettings();
      } else {
        await _startGps();
      }
    } catch (_) {}
  }

  void _onCompass(fc.CompassEvent e) {
    if (!mounted) return;
    final raw = e.heading;
    if (raw == null) {
      if (_heading == null) setState(() => _noSensor = true);
      return;
    }
    // Heading accuracy when the plugin reports it (iOS: degrees, -1 = invalid).
    // Read dynamically so an older plugin version without it still works.
    var poor = false;
    try {
      final a = (e as dynamic).accuracy;
      if (a is num && (a < 0 || a > 30)) poor = true;
    } catch (_) {}
    _ensureCalc(locPrefs.c);
    // The sensor gives MAGNETIC north; the Qibla bearing is from TRUE north.
    final decl = _decl;
    final trueHeading = ((raw + (decl ?? 0)) % 360 + 360) % 360;
    var v = trueHeading;
    final old = _heading;
    if (old != null) {
      // Adaptive smoothing on the circle: steady when still, quick when the
      // phone really turns.
      final d = ((v - old + 540) % 360) - 180;
      final k = (d.abs() / 25).clamp(0.2, 0.7).toDouble();
      v = (old + d * k + 360) % 360;
    }
    final diff = ((_q - v + 540) % 360) - 180;
    final ad = diff.abs();
    // Enter at 3 degrees, leave at 5: the green state does not flicker.
    // Never green when the declination is unknown (outside the supported area).
    final aligned = !poor && decl != null && (_aligned ? ad <= 5 : ad <= 3);
    setState(() {
      _heading = v;
      _noSensor = false;
      _poor = poor;
      _aligned = aligned;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: locPrefs,
      builder: (context, _) {
        final c = locPrefs.c;
        _ensureCalc(c);
        final q = _q;
        final km = distanceToKaaba(_calcLat!, _calcLng!);
        final h = _heading;
        final decl = _decl;
        final diff = h == null ? null : (((q - h + 540) % 360) - 180);
        final aligned = _aligned && decl != null && diff != null && diff.abs() <= 5;
        final color = aligned ? const Color(0xFF2E9E50) : _gold;

        String status;
        if (h == null && _noSensor) {
          status =
              'ئەم مۆبایلە سێنسەری کۆمپاسی نییە یان کار ناکات. ئاڕاستەی قیبلە بە ڕێژەی باکووری ڕاستەقینە: ${q.round()}°';
        } else if (h == null) {
          status = 'چاوەڕێی سێنسەری کۆمپاس...';
        } else if (_poor) {
          status =
              'کۆمپاسەکە ورد نییە. مۆبایلەکە بە شێوەی ٨ لە هەوادا بجوڵێنە و لە ئاسن و مەگنەت دووری بخەرەوە، پاشان دووبارە تاقی بکەرەوە.';
        } else if (aligned) {
          status = 'ڕووت لە قیبلەیە ✓';
        } else {
          final side = diff! > 0 ? 'بۆ ڕاست' : 'بۆ چەپ';
          status =
              'مۆبایلەکە $side بسوڕێنە تا نیشانەی مزگەوت دەگاتە سەرەوە (${diff.abs().round()}° ماوە)';
          if (decl == null) {
            status =
                'ئاگاداری: ئەم شوێنە لە دەرەوەی ناوچەی کوردستانە و لادانی مەگنەتی نەزانراوە، بۆیە کۆمپاسەکە ڕەنگە چەند پلەیەک هەڵە بێت.\n$status';
          }
        }
        final dec = decl == null
            ? '؟'
            : '${decl >= 0 ? '+' : ''}${decl.toStringAsFixed(1)}°';

        // Where the phone is: GPS if available, otherwise the chosen city.
        final String locTitle;
        final String locSub;
        if (_hasGps) {
          locTitle = 'شوێنی ئێستای تۆ (GPS)';
          locSub = 'ورديی نزیکەی ${(_gpsAcc ?? 0).round()} مەتر';
        } else {
          locTitle = c.ku;
          switch (_gps) {
            case _GpsState.denied:
              locSub =
                  'مۆڵەتی شوێن نەدراوە، شاری هەڵبژێردراو بەکاردێت. کرتە بکە بۆ دووبارە داواکردن';
            case _GpsState.deniedForever:
              locSub =
                  'مۆڵەتی شوێن داخراوە، شاری هەڵبژێردراو بەکاردێت. کرتە بکە بۆ کردنەوەی ڕێکخستنەکان';
            case _GpsState.off:
              locSub =
                  'GPS کوژاوەتەوە، شاری هەڵبژێردراو بەکاردێت. کرتە بکە بۆ کردنەوەی ڕێکخستنەکان';
            case _GpsState.error:
              locSub =
                  'GPS کار ناکات، شاری هەڵبژێردراو بەکاردێت. کرتە بکە بۆ دووبارە تاقیکردنەوە';
            default:
              locSub = 'چاوەڕێی GPS... هەتا ئەو کاتە شاری هەڵبژێردراو بەکاردێت';
          }
        }

        return _PageScaffold(
          appBar: AppBar(
            title: const Text('قیبلەنما', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
                children: [
                  Material(
                    color: _cardColor(context),
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                          color: _hasGps
                              ? const Color(0xFF2E9E50)
                              : _lineColor(context)),
                    ),
                    child: ListTile(
                      onTap: _hasGps ? null : _onLocationTap,
                      leading: Icon(
                          _hasGps ? Icons.my_location : Icons.location_on,
                          color: _hasGps ? const Color(0xFF2E9E50) : _gold),
                      title: Text(locTitle,
                          style: TextStyle(fontSize: 17, color: _inkColor(context))),
                      subtitle: Text(locSub, style: const TextStyle(fontSize: 12.5)),
                      // the city is still the fallback (and drives prayer times)
                      trailing: IconButton(
                        tooltip: 'گۆڕینی شار',
                        icon: const Icon(Icons.location_city),
                        onPressed: () => _pickCity(context),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Center(
                    // keeps the whole dial visible on narrow screens
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: 320,
                        height: 320,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            // The dial turns against the heading, so N always
                            // points to TRUE north and the mosque marker sits
                            // on the Qibla bearing.
                            Transform.rotate(
                              angle: -(h ?? 0) * math.pi / 180,
                              child: SizedBox(
                                width: 320,
                                height: 320,
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    CustomPaint(
                                      size: const Size(320, 320),
                                      painter: _DialPainter(
                                        _lineColor(context),
                                        _mutedColor(context),
                                        _gold,
                                      ),
                                    ),
                                    Transform.rotate(
                                      angle: q * math.pi / 180,
                                      child: SizedBox(
                                        width: 320,
                                        height: 320,
                                        child: Align(
                                          alignment: Alignment.topCenter,
                                          child: Padding(
                                            padding: const EdgeInsets.only(top: 2),
                                            child: Container(
                                              width: 40,
                                              height: 40,
                                              decoration: BoxDecoration(
                                                color: color,
                                                shape: BoxShape.circle,
                                              ),
                                              child: const Icon(Icons.mosque,
                                                  color: Colors.white, size: 22),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // Fixed needle = top of the phone. Only drawn when
                            // a real heading exists: without the sensor it
                            // would point at a made-up direction.
                            if (h != null)
                              Icon(Icons.navigation, size: 72, color: color),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    status,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: aligned ? 20 : 15,
                      fontWeight: FontWeight.bold,
                      height: 1.6,
                      color: aligned
                          ? const Color(0xFF2E9E50)
                          : (_poor || decl == null
                              ? const Color(0xFFC0392B)
                              : _inkColor(context)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(child: _InfoBox('ئاڕاستەی قیبلە', '${q.round()}°')),
                      const SizedBox(width: 10),
                      Expanded(child: _InfoBox('دووری تا مەککە', '${km.round()} کم')),
                      const SizedBox(width: 10),
                      Expanded(child: _InfoBox('لادانی مەگنەتی', dec)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'ئاڕاستەی قیبلە لە شوێنی ڕاستەقینەی مۆبایلەکەتەوە (GPS) هەژمار دەکرێت و لە باکووری ڕاستەقینەوە دەپێورێت، و لادانی مەگنەتی (کۆمپاسی مۆبایل باکووری مەگنەتی نیشان دەدات) چاک دەکرێتەوە. شوێنەکەت هیچ شوێنێک ناپارێزرێت و نانێردرێت. بۆ ئەنجامی باشتر مۆبایلەکە تەخت بگرە و لە ئاسن و ئامێری مەگنەتی دووری بخەرەوە. ئەگەر کۆمپاسەکە ڕاست نەبوو، مۆبایلەکە بە شێوەی ٨ لە هەوادا بجوڵێنە.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, height: 1.7, color: _mutedColor(context)),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _InfoBox extends StatelessWidget {
  final String label;
  final String value;
  const _InfoBox(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _lineColor(context)),
      ),
      child: Column(
        children: [
          Text(label, style: TextStyle(fontSize: 12.5, color: _mutedColor(context))),
          const SizedBox(height: 4),
          Text(
            value,
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: _gold),
          ),
        ],
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  final Color line;
  final Color ink;
  final Color gold;
  const _DialPainter(this.line, this.ink, this.gold);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    const r = 112.0;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = line,
    );
    final tick = Paint()
      ..strokeWidth = 1.5
      ..color = line;
    for (var i = 0; i < 72; i++) {
      final a = i * 5 * math.pi / 180;
      final len = i % 18 == 0 ? 16.0 : (i % 6 == 0 ? 11.0 : 6.0);
      final p1 = Offset(c.dx + (r - len) * math.sin(a), c.dy - (r - len) * math.cos(a));
      final p2 = Offset(c.dx + r * math.sin(a), c.dy - r * math.cos(a));
      canvas.drawLine(p1, p2, tick);
    }
    void letter(String t, double deg, Color col, double fs) {
      final tp = TextPainter(
        text: TextSpan(
          text: t,
          style: TextStyle(color: col, fontSize: fs, fontWeight: FontWeight.bold),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final a = deg * math.pi / 180;
      tp.paint(
        canvas,
        Offset(
          c.dx + 86 * math.sin(a) - tp.width / 2,
          c.dy - 86 * math.cos(a) - tp.height / 2,
        ),
      );
    }

    letter('N', 0, gold, 20);
    letter('E', 90, ink, 15);
    letter('S', 180, ink, 15);
    letter('W', 270, ink, 15);
  }

  @override
  bool shouldRepaint(covariant _DialPainter old) =>
      old.line != line || old.ink != ink || old.gold != gold;
}

// ============================================================
//  4) Azkar (morning / evening) with counters
// ============================================================
class _Dhikr {
  final String id;
  final int count;
  final String ku;
  final String? ar; // own text
  final int surah; // 0 = use [ar]; otherwise the text comes from quran.json
  final int from;
  final int to; // 0 = until the end of the surah
  const _Dhikr(this.id, this.count, this.ku,
      {this.ar, this.surah = 0, this.from = 1, this.to = 0});
}

const String _azMulkM =
    'أَصْبَحْنَا وَأَصْبَحَ الْمُلْكُ لِلَّهِ، وَالْحَمْدُ لِلَّهِ، لَا إِلَٰهَ إِلَّا اللَّهُ وَحْدَهُ لَا شَرِيكَ لَهُ، لَهُ الْمُلْكُ وَلَهُ الْحَمْدُ وَهُوَ عَلَىٰ كُلِّ شَيْءٍ قَدِيرٌ. رَبِّ أَسْأَلُكَ خَيْرَ مَا فِي هَٰذَا الْيَوْمِ وَخَيْرَ مَا بَعْدَهُ، وَأَعُوذُ بِكَ مِنْ شَرِّ مَا فِي هَٰذَا الْيَوْمِ وَشَرِّ مَا بَعْدَهُ. رَبِّ أَعُوذُ بِكَ مِنَ الْكَسَلِ وَسُوءِ الْكِبَرِ. رَبِّ أَعُوذُ بِكَ مِنْ عَذَابٍ فِي النَّارِ وَعَذَابٍ فِي الْقَبْرِ';
const String _azMulkE =
    'أَمْسَيْنَا وَأَمْسَى الْمُلْكُ لِلَّهِ، وَالْحَمْدُ لِلَّهِ، لَا إِلَٰهَ إِلَّا اللَّهُ وَحْدَهُ لَا شَرِيكَ لَهُ، لَهُ الْمُلْكُ وَلَهُ الْحَمْدُ وَهُوَ عَلَىٰ كُلِّ شَيْءٍ قَدِيرٌ. رَبِّ أَسْأَلُكَ خَيْرَ مَا فِي هَٰذِهِ اللَّيْلَةِ وَخَيْرَ مَا بَعْدَهَا، وَأَعُوذُ بِكَ مِنْ شَرِّ مَا فِي هَٰذِهِ اللَّيْلَةِ وَشَرِّ مَا بَعْدَهَا. رَبِّ أَعُوذُ بِكَ مِنَ الْكَسَلِ وَسُوءِ الْكِبَرِ. رَبِّ أَعُوذُ بِكَ مِنْ عَذَابٍ فِي النَّارِ وَعَذَابٍ فِي الْقَبْرِ';
const String _azBikaM =
    'اللَّهُمَّ بِكَ أَصْبَحْنَا، وَبِكَ أَمْسَيْنَا، وَبِكَ نَحْيَا، وَبِكَ نَمُوتُ، وَإِلَيْكَ النُّشُورُ';
const String _azBikaE =
    'اللَّهُمَّ بِكَ أَمْسَيْنَا، وَبِكَ أَصْبَحْنَا، وَبِكَ نَحْيَا، وَبِكَ نَمُوتُ، وَإِلَيْكَ الْمَصِيرُ';
const String _azIstighfar =
    'اللَّهُمَّ أَنْتَ رَبِّي لَا إِلَٰهَ إِلَّا أَنْتَ، خَلَقْتَنِي وَأَنَا عَبْدُكَ، وَأَنَا عَلَىٰ عَهْدِكَ وَوَعْدِكَ مَا اسْتَطَعْتُ، أَعُوذُ بِكَ مِنْ شَرِّ مَا صَنَعْتُ، أَبُوءُ لَكَ بِنِعْمَتِكَ عَلَيَّ، وَأَبُوءُ بِذَنْبِي فَاغْفِرْ لِي فَإِنَّهُ لَا يَغْفِرُ الذُّنُوبَ إِلَّا أَنْتَ';
const String _azBismillah =
    'بِسْمِ اللَّهِ الَّذِي لَا يَضُرُّ مَعَ اسْمِهِ شَيْءٌ فِي الْأَرْضِ وَلَا فِي السَّمَاءِ وَهُوَ السَّمِيعُ الْعَلِيمُ';
const String _azRadiytu =
    'رَضِيتُ بِاللَّهِ رَبًّا، وَبِالْإِسْلَامِ دِينًا، وَبِمُحَمَّدٍ نَبِيًّا';
const String _azHasbi =
    'حَسْبِيَ اللَّهُ لَا إِلَٰهَ إِلَّا هُوَ عَلَيْهِ تَوَكَّلْتُ وَهُوَ رَبُّ الْعَرْشِ الْعَظِيمِ';
const String _azTasbih = 'سُبْحَانَ اللَّهِ وَبِحَمْدِهِ';
const String _azTahlil =
    'لَا إِلَٰهَ إِلَّا اللَّهُ وَحْدَهُ لَا شَرِيكَ لَهُ، لَهُ الْمُلْكُ وَلَهُ الْحَمْدُ وَهُوَ عَلَىٰ كُلِّ شَيْءٍ قَدِيرٌ';
const String _azSalawat = 'اللَّهُمَّ صَلِّ وَسَلِّمْ عَلَىٰ نَبِيِّنَا مُحَمَّدٍ';
const String _azIstighfar100 = 'أَسْتَغْفِرُ اللَّهَ وَأَتُوبُ إِلَيْهِ';
const String _azKalimat = 'أَعُوذُ بِكَلِمَاتِ اللَّهِ التَّامَّاتِ مِنْ شَرِّ مَا خَلَقَ';
const String _azHayy =
    'يَا حَيُّ يَا قَيُّومُ بِرَحْمَتِكَ أَسْتَغِيثُ، أَصْلِحْ لِي شَأْنِي كُلَّهُ، وَلَا تَكِلْنِي إِلَىٰ نَفْسِي طَرْفَةَ عَيْنٍ';

const String _kuBismillah =
    'بە ناوی ئەو خوایەی کە لەگەڵ ناوی ئەودا هیچ شتێک زیان ناگەیەنێت، نە لە زەوی و نە لە ئاسمان، و ئەو بیسەر و زانایە.';
const String _kuRadiytu =
    'ڕازیم بە خوا وەک پەروەردگار، بە ئیسلام وەک ئایین، و بە موحەممەد (د.خ) وەک پێغەمبەر.';
const String _kuHasbi =
    'خوا بەسە بۆم، جگە لەو هیچ پەرستراوێک نییە، پشتم بەو بەستووە و ئەو پەروەردگاری عەرشی مەزنە.';

const List<_Dhikr> _azMorning = [
  _Dhikr('kursi', 1, 'ئایەتولکورسی (بەقەرە، ئایەتی ٢٥٥)', surah: 2, from: 255, to: 255),
  _Dhikr('ikhlas', 3, 'سورەتی ئیخلاس', surah: 112),
  _Dhikr('falaq', 3, 'سورەتی فەلەق', surah: 113),
  _Dhikr('nas', 3, 'سورەتی ناس', surah: 114),
  _Dhikr('mulk', 1,
      'بەیانیمان کرد و هەموو پاشایەتییەک هی خوایە. خوایە، چاکەی ئەم ڕۆژە و دوای ئەویشت لێ دەخوازم و پەنا دەگرم بە تۆ لە خراپەی ئەم ڕۆژە و دوای ئەویش.',
      ar: _azMulkM),
  _Dhikr('bika', 1,
      'خوایە، بە تۆ بەیانیمان کرد و بە تۆ ئێوارەمان کرد، بە تۆ دەژین و بە تۆ دەمرین و بۆ لای تۆیە زیندووبوونەوە.',
      ar: _azBikaM),
  _Dhikr('istighfar', 1,
      'خوایە، تۆ پەروەردگاری منی و جگە لە تۆ هیچ پەرستراوێک نییە. منت دروستکردووە و من بەندەی تۆم و تا توانام لەسەر پەیمانی تۆم. پەنات پێ دەگرم لە خراپەی ئەوەی کردوومە. دان بە نیعمەتی تۆدا دەنێم و دان بە گوناهی خۆمدا دەنێم، کەواتە ببورە، چونکە جگە لە تۆ کەس گوناه نابورێت.',
      ar: _azIstighfar),
  _Dhikr('bismillah', 3, _kuBismillah, ar: _azBismillah),
  _Dhikr('radiytu', 3, _kuRadiytu, ar: _azRadiytu),
  _Dhikr('hayy', 1,
      'ئەی زیندووی هەمیشەیی، ئەی پایەدار، بە ڕەحمەتی تۆ هاوار دەکەم. هەموو کارەکانم ڕێکبخە و بۆ چاوتروکانێکیش من مەسپێرە بە خۆم.',
      ar: _azHayy),
  _Dhikr('hasbi', 7, _kuHasbi, ar: _azHasbi),
  _Dhikr('tahlil', 10,
      'هیچ پەرستراوێک نییە جگە لە خوای تاک و تەنیا، هاوبەشی نییە. پاشایەتی هی ئەو و ستایش هی ئەوە و ئەو بەسەر هەموو شتێکدا تواناداره.',
      ar: _azTahlil),
  _Dhikr('tasbih', 100, 'پاکی بۆ خوا و سوپاسی هەر بۆ ئەو.', ar: _azTasbih),
  _Dhikr('istighfar100', 100, 'داوای لێبوردن لە خوا دەکەم و تۆبە دەکەم بۆی.',
      ar: _azIstighfar100),
  _Dhikr('salawat', 10, 'خوایە، ڕەحمەت و سڵاو بنێرە بۆ پێغەمبەرمان موحەممەد.',
      ar: _azSalawat),
];

const List<_Dhikr> _azEvening = [
  _Dhikr('kursi', 1, 'ئایەتولکورسی (بەقەرە، ئایەتی ٢٥٥)', surah: 2, from: 255, to: 255),
  _Dhikr('ikhlas', 3, 'سورەتی ئیخلاس', surah: 112),
  _Dhikr('falaq', 3, 'سورەتی فەلەق', surah: 113),
  _Dhikr('nas', 3, 'سورەتی ناس', surah: 114),
  _Dhikr('mulk', 1,
      'ئێوارەمان کرد و هەموو پاشایەتییەک هی خوایە. خوایە، چاکەی ئەم شەوە و دوای ئەویشت لێ دەخوازم و پەنا دەگرم بە تۆ لە خراپەی ئەم شەوە و دوای ئەویش.',
      ar: _azMulkE),
  _Dhikr('bika', 1,
      'خوایە، بە تۆ ئێوارەمان کرد و بە تۆ بەیانیمان کرد، بە تۆ دەژین و بە تۆ دەمرین و بۆ لای تۆیە گەڕانەوە.',
      ar: _azBikaE),
  _Dhikr('istighfar', 1,
      'خوایە، تۆ پەروەردگاری منی و جگە لە تۆ هیچ پەرستراوێک نییە. منت دروستکردووە و من بەندەی تۆم و تا توانام لەسەر پەیمانی تۆم. پەنات پێ دەگرم لە خراپەی ئەوەی کردوومە. دان بە نیعمەتی تۆدا دەنێم و دان بە گوناهی خۆمدا دەنێم، کەواتە ببورە، چونکە جگە لە تۆ کەس گوناه نابورێت.',
      ar: _azIstighfar),
  _Dhikr('bismillah', 3, _kuBismillah, ar: _azBismillah),
  _Dhikr('radiytu', 3, _kuRadiytu, ar: _azRadiytu),
  _Dhikr('kalimat', 3, 'پەنا دەگرم بە وشە تەواوەکانی خوا لە خراپەی ئەوەی دروستی کردووە.',
      ar: _azKalimat),
  _Dhikr('hayy', 1,
      'ئەی زیندووی هەمیشەیی، ئەی پایەدار، بە ڕەحمەتی تۆ هاوار دەکەم. هەموو کارەکانم ڕێکبخە و بۆ چاوتروکانێکیش من مەسپێرە بە خۆم.',
      ar: _azHayy),
  _Dhikr('hasbi', 7, _kuHasbi, ar: _azHasbi),
  _Dhikr('tahlil', 10,
      'هیچ پەرستراوێک نییە جگە لە خوای تاک و تەنیا، هاوبەشی نییە. پاشایەتی هی ئەو و ستایش هی ئەوە و ئەو بەسەر هەموو شتێکدا تواناداره.',
      ar: _azTahlil),
  _Dhikr('tasbih', 100, 'پاکی بۆ خوا و سوپاسی هەر بۆ ئەو.', ar: _azTasbih),
  _Dhikr('istighfar100', 100, 'داوای لێبوردن لە خوا دەکەم و تۆبە دەکەم بۆی.',
      ar: _azIstighfar100),
  _Dhikr('salawat', 10, 'خوایە، ڕەحمەت و سڵاو بنێرە بۆ پێغەمبەرمان موحەممەد.',
      ar: _azSalawat),
];

/// Quran-based azkar take their text from quran.json (loaded once).
final Map<String, String> _azQuran = <String, String>{};
final ValueNotifier<int> _azQuranTick = ValueNotifier<int>(0);

/// Counters of today; they start from zero again every new day.
class AzkarStore extends ChangeNotifier {
  String _day = '';
  Map<String, int> done = <String, int>{};
  bool _loaded = false;

  static String _today() {
    final n = DateTime.now();
    return '${n.year}-${_two(n.month)}-${_two(n.day)}';
  }

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      final day = p.getString('azDay') ?? '';
      if (day == _today()) {
        final s = p.getString('azDone');
        if (s != null) {
          final m = jsonDecode(s) as Map<String, dynamic>;
          done = m.map((k, v) => MapEntry(k, (v as num).toInt()));
        }
      }
      _day = _today();
      notifyListeners();
    } catch (_) {
      _day = _today();
    }
  }

  int taps(String key) => done[key] ?? 0;

  void tap(String key, int max) {
    if (_day != _today()) {
      _day = _today();
      done = <String, int>{};
    }
    final v = taps(key);
    if (v >= max) return;
    done[key] = v + 1;
    notifyListeners();
    _save();
  }

  void reset(String key) {
    done.remove(key);
    notifyListeners();
    _save();
  }

  void resetSet(String prefix) {
    done.removeWhere((k, _) => k.startsWith('$prefix:'));
    notifyListeners();
    _save();
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('azDay', _day);
      await p.setString('azDone', jsonEncode(done));
    } catch (_) {}
  }
}

final AzkarStore azkarStore = AzkarStore();

/// On/off switches of the automatic azkar audio (one per set).
class AzkarPrefs extends ChangeNotifier {
  bool morning = false;
  bool evening = false;

  bool on(String set) => set == 'm' ? morning : evening;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      morning = p.getBool('azAutoM') ?? false;
      evening = p.getBool('azAutoE') ?? false;
    } catch (_) {}
  }

  Future<void> setOn(String set, bool v) async {
    if (set == 'm') {
      morning = v;
    } else {
      evening = v;
    }
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(set == 'm' ? 'azAutoM' : 'azAutoE', v);
    } catch (_) {}
  }
}

final AzkarPrefs azkarPrefs = AzkarPrefs();

/// Starts the azkar audio by itself at azkar time:
///   morning = 15 minutes after sunrise, evening = 45 minutes after Asr
/// (the times of the prayer card, with the user's minute adjustments).
/// - app running: a timer starts the audio at that moment;
/// - app closed: a notification arrives at that moment and tapping it starts
///   the audio (Android does not let a closed app start playing by itself).
class AzkarAuto {
  static const int morningDelayMin = 15; // after sunrise
  static const int eveningDelayMin = 45; // after Asr
  static const int _nBase = 7500; // notification ids 7500 .. 7500 + _nDays * 2
  // Android: 30 x 2 = 60 alarms. iOS keeps at most 64 pending notifications in total
  // (adhan + azkar together), so there: 8 x 2 = 16 (refilled whenever the app is opened).
  static int get _nDays => Platform.isIOS ? 8 : 30;
  static Timer? _debounce;
  static Timer? _timer;
  static DateTime _lastStart = DateTime.fromMillisecondsSinceEpoch(0);

  /// When the azkar of [set] ('m' / 'e') start on the day of [date].
  static DateTime? timeOn(String set, DateTime date) {
    final day =
        PrayerCalc.compute(locPrefs.c, date, hanafi: locPrefs.hanafi).list;
    final t = set == 'm' ? day[1] : day[3]; // sunrise / Asr
    if (t == null) return null;
    return t.add(Duration(minutes: set == 'm' ? morningDelayMin : eveningDelayMin));
  }

  /// The next start of [set] (today or one of the next days), or null.
  static DateTime? nextTime(String set) {
    final now = DateTime.now();
    for (var d = 0; d < 3; d++) {
      final t = timeOn(set, DateTime(now.year, now.month, now.day + d));
      if (t != null && t.isAfter(now)) return t;
    }
    return null;
  }

  static void scheduleSoon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 1), () {
      _arm();
      _notify();
    });
  }

  /// In-app timer for the soonest switched-on set.
  static void _arm() {
    _timer?.cancel();
    _timer = null;
    String? best;
    DateTime? bestT;
    for (final set in const ['m', 'e']) {
      if (!azkarPrefs.on(set)) continue;
      final t = nextTime(set);
      if (t != null && (bestT == null || t.isBefore(bestT))) {
        best = set;
        bestT = t;
      }
    }
    if (best == null || bestT == null) return;
    final set = best;
    _timer = Timer(bestT.difference(DateTime.now()), () {
      if (azkarPrefs.on(set)) start(set);
      scheduleSoon(); // arm the next one
    });
  }

  /// Notifications for the next days, so a closed app still reminds.
  static Future<void> _notify() async {
    if (!AdhanScheduler._ready) return;
    try {
      final plugin = AdhanScheduler._plugin;
      final keep = <int>{};
      Future<void> dropStale() async {
        final pend = await plugin.pendingNotificationRequests();
        for (final r in pend) {
          if (r.id >= _nBase && r.id < _nBase + _nDays * 2 && !keep.contains(r.id)) {
            await plugin.cancel(r.id);
          }
        }
      }
      if (!azkarPrefs.morning && !azkarPrefs.evening) {
        await dropStale();
        return;
      }
      final exact =
          await AdhanScheduler._android?.canScheduleExactNotifications() ??
              false;
      final now = DateTime.now();
      for (var d = 0; d < _nDays; d++) {
        final date = DateTime(now.year, now.month, now.day + d);
        for (var k = 0; k < 2; k++) {
          final set = k == 0 ? 'm' : 'e';
          if (!azkarPrefs.on(set)) continue;
          final t = timeOn(set, date);
          if (t == null || !t.isAfter(now)) continue;
          await plugin.zonedSchedule(
            _nBase + d * 2 + k,
            set == 'm' ? 'کاتی زیکری بەیانیان' : 'کاتی زیکری ئێواران',
            'دایبگرە بۆ خوێندنەوەی زیکرەکان بە دەنگ',
            tzl.TZDateTime.from(t, tzl.UTC),
            const fln.NotificationDetails(
              android: fln.AndroidNotificationDetails(
                'azkar_v1',
                'زیکرەکان',
                channelDescription: 'کاتی زیکری بەیانیان و ئێواران',
                importance: fln.Importance.high,
                priority: fln.Priority.high,
                category: fln.AndroidNotificationCategory.reminder,
              ),
              iOS: fln.DarwinNotificationDetails(
                presentAlert: true,
                presentSound: true,
              ),
            ),
            androidScheduleMode: exact
                ? fln.AndroidScheduleMode.exactAllowWhileIdle
                : fln.AndroidScheduleMode.inexactAllowWhileIdle,
            uiLocalNotificationDateInterpretation:
                fln.UILocalNotificationDateInterpretation.absoluteTime,
            payload: 'azkar:$set',
          );
          keep.add(_nBase + d * 2 + k);
        }
      }
      await dropStale();
    } catch (e) {
      debugPrint('Azkar schedule failed: $e');
    }
  }

  static void onNotification(String? payload) {
    if (payload == null || !payload.startsWith('azkar:')) return;
    final set = payload.substring(6);
    if (set == 'm' || set == 'e') start(set);
  }

  /// Starts the audio (ignored when it is already playing this set).
  static void start(String set) {
    final now = DateTime.now();
    if (now.difference(_lastStart).inSeconds < 30) return;
    if (audio.azkar && audio.azkarSet == set) return;
    _lastStart = now;
    audio.playAzkar(set);
  }
}

class AzkarPage extends StatefulWidget {
  const AzkarPage({super.key});

  @override
  State<AzkarPage> createState() => _AzkarPageState();
}

class _AzkarPageState extends State<AzkarPage> {
  @override
  void initState() {
    super.initState();
    azkarStore.ensureLoaded();
    _loadQuran();
  }

  Future<void> _loadQuran() async {
    for (final d in [..._azMorning, ..._azEvening]) {
      if (d.surah == 0 || _azQuran.containsKey(d.id)) continue;
      try {
        final list = await loadSurah(d.surah);
        final parts = <String>[];
        for (final a in list) {
          if (a.n >= d.from && (d.to == 0 || a.n <= d.to)) parts.add(a.ar);
        }
        _azQuran[d.id] = parts.join(' ');
        _azQuranTick.value++;
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      initialIndex: DateTime.now().hour < 15 ? 0 : 1,
      child: _PageScaffold(
        appBar: AppBar(
          title: const Text('زیکرەکان', style: TextStyle(fontWeight: FontWeight.bold)),
          actions: [
            Builder(
              builder: (ctx) => IconButton(
                tooltip: 'سفرکردنەوەی ژمێرەرەکانی ئەم بەشە',
                icon: const Icon(Icons.restart_alt),
                onPressed: () {
                  final i = DefaultTabController.of(ctx).index;
                  azkarStore.resetSet(i == 0 ? 'm' : 'e');
                },
              ),
            ),
          ],
          bottom: const TabBar(
            labelColor: Colors.white,
            unselectedLabelColor: Color(0xB3FFFFFF),
            indicatorColor: _gold,
            tabs: [Tab(text: 'بەیانیان'), Tab(text: 'ئێواران')],
          ),
        ),
        body: const TabBarView(
          children: [
            _AzkarList(setKey: 'm', items: _azMorning),
            _AzkarList(setKey: 'e', items: _azEvening),
          ],
        ),
      ),
    );
  }
}

class _AzkarList extends StatelessWidget {
  final String setKey;
  final List<_Dhikr> items;
  const _AzkarList({required this.setKey, required this.items});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(
          [azkarStore, settings, _azQuranTick, azkarPrefs, audio]),
      builder: (context, _) => _body(context),
    );
  }

  Widget _body(BuildContext context) {
    var done = 0;
    for (final d in items) {
      if (azkarStore.taps('$setKey:${d.id}') >= d.count) done++;
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
          children: [
            _AzkarAutoCard(setKey: setKey),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _cardColor(context),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _lineColor(context)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$done / ${items.length} زیکر تەواو بوون',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                      color: _inkColor(context),
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: items.isEmpty ? 0 : done / items.length,
                      minHeight: 8,
                      color: _gold,
                      backgroundColor: _lineColor(context),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'بۆ ژماردن لەسەر کارتەکە دابگرە. بۆ سفرکردنەوەی یەک زیکر، بەردەوام دایبگرە.',
                    style: TextStyle(fontSize: 12, color: _mutedColor(context)),
                  ),
                ],
              ),
            ),
            for (final d in items) _DhikrCard(setKey: setKey, d: d),
          ],
        ),
      ),
    );
  }
}

class _AzkarAutoCard extends StatelessWidget {
  final String setKey;
  const _AzkarAutoCard({required this.setKey});

  @override
  Widget build(BuildContext context) {
    final on = azkarPrefs.on(setKey);
    final next = on ? AzkarAuto.nextTime(setKey) : null;
    final active = audio.azkar && audio.azkarSet == setKey;
    final rule = setKey == 'm'
        ? '${AzkarAuto.morningDelayMin} خولەک دوای خۆرهەڵاتن'
        : '${AzkarAuto.eveningDelayMin} خولەک دوای نوێژی عەسر';
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: on ? _gold : _lineColor(context)),
      ),
      child: Row(
        children: [
          Switch(
            value: on,
            onChanged: (v) async {
              await azkarPrefs.setOn(setKey, v);
              if (v) await AdhanScheduler.ensurePermissions();
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'خوێندنەوەی خۆکار بە دەنگ',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: _inkColor(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  on && next != null
                      ? '$rule \u2022 داهاتوو: ${_hm(next)}'
                      : rule,
                  style: TextStyle(fontSize: 12, color: _mutedColor(context)),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: active ? 'وەستاندن' : 'ئێستا بیخوێنەرەوە',
            icon: Icon(active ? Icons.stop_circle : Icons.play_circle,
                color: _gold, size: 32),
            onPressed: () =>
                active ? audio.stop() : audio.playAzkar(setKey),
          ),
        ],
      ),
    );
  }
}

class _DhikrCard extends StatelessWidget {
  final String setKey;
  final _Dhikr d;
  const _DhikrCard({required this.setKey, required this.d});

  @override
  Widget build(BuildContext context) {
    final key = '$setKey:${d.id}';
    final taps = azkarStore.taps(key);
    final finished = taps >= d.count;
    final left = (d.count - taps).clamp(0, d.count).toInt();
    final text = d.surah == 0 ? (d.ar ?? '') : (_azQuran[d.id] ?? '');
    final size = settings.arabicSize.clamp(20, 34).toDouble();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Material(
        color: _cardColor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: finished ? _green : _lineColor(context),
            width: finished ? 1.8 : 1,
          ),
        ),
        child: InkWell(
          onTap: finished ? null : () => azkarStore.tap(key, d.count),
          onLongPress: () => azkarStore.reset(key),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (text.isNotEmpty)
                  Text(
                    text,
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.rtl,
                    style: TextStyle(
                      fontSize: size,
                      height: 1.9,
                      color: _inkColor(context),
                      fontFamilyFallback: _arFonts,
                    ),
                  )
                else
                  const SizedBox(
                    height: 32,
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  d.ku,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, height: 1.7, color: _mutedColor(context)),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: finished ? _green : _gold.withAlpha(45),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            finished ? Icons.check_circle : Icons.touch_app,
                            size: 18,
                            color: finished ? Colors.white : _gold,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            finished ? 'تەواو بوو' : 'ماوە: $left',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: finished ? Colors.white : _gold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '$taps / ${d.count}',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _inkColor(context),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================
//  5) Prayer times
// ============================================================
// ============================================================
//  Adhan notifications (Android) - uses PrayerCalc, like the card
// ============================================================

/// Per prayer (fajr, dhuhr, asr, maghrib, isha):
/// 0 = off, 1 = silent notification, 2 = notification + phone sound,
/// 3 = Adhan sound (res/raw/adhan.mp3).
/// Muezzins. [0] = the Android raw resource (android/app/src/main/res/raw/<name>.mp3,
/// lower-case letters, digits and _ only), [1] = the name shown in settings.
/// A muezzin whose mp3 is not in res/raw plays silently, so add the file before releasing.
const List<List<String>> kMuezzins = [
  ['adhan_qatami', 'ناصر القطامی'],
  ['adhan_alafasy', 'مشاری العفاسی'],
  ['adhan_zahrani', 'منصور الزهرانی'],
  ['adhan_nafees', 'أحمد النفيس'],
  ['adhan_islam', 'ئیسلام صبحی'],
  ['adhan_raad', 'ڕەعد محمد کوردی'],
  ['adhan_ramazan', 'مامۆستا ڕەمەزان شکور'],
  ['adhan_fattah', 'عبدالرحمن فتاح'],
  ['adhan_omar', 'عمر عبدالله'],
  ['adhan_barzanji', 'مامۆستا عبدالحمید بەرزنجی'],
  ['adhan_yaqub', 'یعقوب محمد'],
  ['adhan_wadee', 'ودیع الیمنی'],
  ['adhan_mala_muhammad', 'مەلا محمد (سلێمانی)'],
];

String _muezzinName(String raw) {
  for (final m in kMuezzins) {
    if (m[0] == raw) return m[1];
  }
  return kMuezzins.first[1];
}

String _muezzinChannel(String raw) => 'adhan_sound_${raw}_v1';

class AdhanPrefs extends ChangeNotifier {
  final List<int> mode = [0, 0, 0, 0, 0];
  String muezzin = kMuezzins.first[0];

  Future<void> setMuezzin(String raw) async {
    muezzin = raw;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('adhanMuezzin', raw);
    } catch (_) {}
  }

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final mz = p.getString('adhanMuezzin') ?? kMuezzins.first[0];
      muezzin = kMuezzins.any((m) => m[0] == mz) ? mz : kMuezzins.first[0];
      for (var i = 0; i < 5; i++) {
        mode[i] = (p.getInt('adhanMode$i') ?? 0).clamp(0, 3).toInt();
      }
    } catch (_) {}
  }

  Future<void> setMode(int slot, int v) async {
    mode[slot] = v;
    notifyListeners();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('adhanMode$slot', v);
    } catch (_) {}
  }
}

final AdhanPrefs adhanPrefs = AdhanPrefs();

IconData _adhanIcon(int mode) {
  switch (mode) {
    case 1:
      return Icons.notifications_none;
    case 2:
      return Icons.notifications_active;
    case 3:
      return Icons.volume_up;
    default:
      return Icons.notifications_off_outlined;
  }
}

Future<void> _pickAdhanMode(BuildContext context, int slot) async {
  const labels = [
    'کوژاوە',
    'ئاگادارکردنەوەی بێدەنگ',
    'ئاگادارکردنەوە + دەنگی مۆبایل',
    'دەنگی بانگ',
  ];
  final name = kPrayerShort[const [0, 2, 3, 4, 5][slot]];
  final v = await showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('بانگی $name',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          for (var m = 0; m < 4; m++)
            ListTile(
              leading: Icon(_adhanIcon(m), color: _gold),
              title: Text(labels[m]),
              trailing: adhanPrefs.mode[slot] == m
                  ? const Icon(Icons.check, color: _green)
                  : null,
              onTap: () => Navigator.of(ctx).pop(m),
            ),
        ],
      ),
    ),
  );
  if (v == null) return;
  await adhanPrefs.setMode(slot, v);
  if (v != 0) await AdhanScheduler.ensurePermissions();
}

class _AdhanLifecycle with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // date / time zone / settings may have changed while the app was away
    if (state == AppLifecycleState.resumed) {
      AdhanScheduler.scheduleSoon();
      AzkarAuto.scheduleSoon();
    }
  }
}

class _AdhanPermButton extends StatelessWidget {
  const _AdhanPermButton();

  @override
  Widget build(BuildContext c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonal(
            onPressed: () => AdhanScheduler.ensurePermissions(),
            child: const Text('ڕێگەپێدان'),
          ),
          FilledButton.tonal(
            onPressed: () async {
              await AdhanScheduler.testIn1Min();
              if (c.mounted) {
                ScaffoldMessenger.of(c).showSnackBar(const SnackBar(
                    content: Text(
                        'دوای ١ خولەک بانگ دێت. ئەپەکە دابخە و چاوەڕێبە.')));
              }
            },
            child: const Text('تاقیکردنەوە دوای ١ خولەک'),
          ),
          FilledButton.tonal(
            onPressed: () async {
              final r = await AdhanScheduler.diagnose();
              if (!c.mounted) return;
              showDialog<void>(
                context: c,
                builder: (_) => AlertDialog(
                  title: const Text('پشکنینی بانگ'),
                  content: SingleChildScrollView(
                    child: Directionality(
                        textDirection: TextDirection.rtl, child: SelectableText(r)),
                  ),
                ),
              );
            },
            child: const Text('پشکنین'),
          ),
        ],
      ),
    );
  }
}

const int _kAdhanRefreshId = 7777001;

/// Runs by itself every 12 hours through Android's alarm manager, also when the app
/// is closed (and again after a phone restart): it refills the 60-day window of adhan
/// and azkar alarms. So the adhan keeps coming for months even if the app is never opened.
@pragma('vm:entry-point')
Future<void> adhanBackgroundRefresh() async {
  try {
    try { DartPluginRegistrant.ensureInitialized(); } catch (_) {}
    // this isolate can stay alive for days: drop its cached settings. If that
    // fails we stop here and leave the alarms already set untouched.
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await PrayerData.load();
    locPrefs._loaded = false;
    try { await locPrefs.ensureLoaded(); } catch (_) {}
    try { await adhanPrefs.load(); } catch (_) {}
    try { await azkarPrefs.load(); } catch (_) {}
    await AdhanScheduler.init(background: true);
    if (!AdhanScheduler._ready) return;
    await AdhanScheduler._reschedule();
    await AzkarAuto._notify();
  } catch (e) {
    debugPrint('adhan background refresh failed: $e');
  }
}

Future<void> _registerAdhanRefresh() async {
  if (!Platform.isAndroid) return;
  try {
    await AndroidAlarmManager.initialize();
    await AndroidAlarmManager.periodic(
      const Duration(hours: 12),
      _kAdhanRefreshId,
      adhanBackgroundRefresh,
      wakeup: true,
      rescheduleOnReboot: true,
    );
  } catch (e) {
    debugPrint('adhan refresh alarm failed: $e');
  }
}

class AdhanScheduler {
  static final fln.FlutterLocalNotificationsPlugin _plugin =
      fln.FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static bool _busy = false;
  static bool _again = false;
  static Timer? _debounce;
  static String lastError = '';

  static const int _base = 7000; // notification ids 7000 .. 7000 + _days * 5
  // Android: 60 x 5 = 300 alarms (Android allows 500 per app).
  // iOS: only 64 pending notifications in total (adhan + azkar), so 8 x 5 = 40; the window
  // is refilled every time the app is opened.
  static int get _days => Platform.isIOS ? 8 : 60;
  static const List<int> _idx = [0, 2, 3, 4, 5]; // PrayerDay.list positions
  static const Duration _lateGrace = Duration(hours: 2);

  /// First notification id of a calendar date (its 5 prayers are first .. first + 4).
  static int _firstId(DateTime date) {
    final epochDay =
        DateTime.utc(date.year, date.month, date.day).millisecondsSinceEpoch ~/
            Duration.millisecondsPerDay;
    return _base + (epochDay % _days) * 5;
  }
  static const List<String> _chIds = [
    'adhan_silent_v1',
    'adhan_default_v1',
    'adhan_sound_v1',
  ];

  static fln.AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          fln.AndroidFlutterLocalNotificationsPlugin>();

  static fln.IOSFlutterLocalNotificationsPlugin? get _ios =>
      _plugin.resolvePlatformSpecificImplementation<
          fln.IOSFlutterLocalNotificationsPlugin>();

  /// iOS plays a custom notification sound by file name (max 30 s, wav / caf / aiff).
  static String _iosSound(String raw) => '$raw.wav';

  /// iOS looks for custom notification sounds in the app's Library/Sounds folder, so
  /// the 30-second muezzin clips (assets/adhan_ios/<name>.wav, made by the build) are
  /// copied there once. A muezzin without a clip just plays the phone's own sound.
  static Future<void> _prepareIosSounds() async {
    if (!Platform.isIOS) return;
    try {
      final lib = await getLibraryDirectory();
      final dir = Directory('${lib.path}/Sounds');
      await dir.create(recursive: true);
      for (final m in kMuezzins) {
        final f = File('${dir.path}/${_iosSound(m[0])}');
        if (f.existsSync() && f.lengthSync() > 1000) continue;
        try {
          final d = await rootBundle.load('assets/adhan_ios/${_iosSound(m[0])}');
          await f.writeAsBytes(
              d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes),
              flush: true);
        } catch (_) {}
      }
    } catch (e) {
      lastError = 'ios sounds: $e';
    }
  }

  static Future<void> init({bool background = false}) async {
    if (_ready || !(Platform.isAndroid || Platform.isIOS)) return;
    try {
      tzdata.initializeTimeZones();
      await _plugin.initialize(
        const fln.InitializationSettings(
          android: fln.AndroidInitializationSettings('@mipmap/ic_launcher'),
          // the permission is asked later (ensurePermissions), not at start-up
          iOS: fln.DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        // tapping the azkar notification starts the azkar audio
        onDidReceiveNotificationResponse: (fln.NotificationResponse r) =>
            AzkarAuto.onNotification(r.payload),
      );
      final a = _android;
      if (a != null) {
        await a.createNotificationChannel(const fln.AndroidNotificationChannel(
          'azkar_v1',
          'زیکرەکان',
          description: 'کاتی زیکری بەیانیان و ئێواران',
          importance: fln.Importance.high,
        ));
        await a.createNotificationChannel(const fln.AndroidNotificationChannel(
          'adhan_silent_v1',
          'بانگ (بێدەنگ)',
          description: 'کاتی نوێژ، بێ دەنگ',
          importance: fln.Importance.high,
          playSound: false,
          enableVibration: false,
        ));
        await a.createNotificationChannel(const fln.AndroidNotificationChannel(
          'adhan_default_v1',
          'بانگ (دەنگی مۆبایل)',
          description: 'کاتی نوێژ، بە دەنگی ئاسایی مۆبایل',
          importance: fln.Importance.high,
        ));
        // one channel per muezzin: an Android channel's sound cannot be changed later
        for (final m in kMuezzins) {
          await a.createNotificationChannel(fln.AndroidNotificationChannel(
            _muezzinChannel(m[0]),
            'بانگ • ${m[1]}',
            description: 'کاتی نوێژ، بە دەنگی بانگ',
            importance: fln.Importance.max,
            sound: fln.RawResourceAndroidNotificationSound(m[0]),
            audioAttributesUsage: fln.AudioAttributesUsage.alarm,
          ));
        }
      }
      await _prepareIosSounds();
      _ready = true;
      if (background) return; // background refresh: no UI, nothing was tapped
      // the app was started by tapping the azkar notification
      try {
        final d = await _plugin.getNotificationAppLaunchDetails();
        if (d?.didNotificationLaunchApp == true) {
          final payload = d!.notificationResponse?.payload;
          Future<void>.delayed(
              const Duration(seconds: 2), () => AzkarAuto.onNotification(payload));
        }
      } catch (_) {}
    } catch (e) {
      lastError = 'init: $e';
      debugPrint('Adhan init failed: $e');
    }
  }

  static fln.NotificationDetails _soundDetails(String raw) =>
      fln.NotificationDetails(
        android: fln.AndroidNotificationDetails(
          _muezzinChannel(raw),
          'بانگ',
          channelDescription: 'کاتی نوێژ',
          importance: fln.Importance.max,
          priority: fln.Priority.high,
          sound: fln.RawResourceAndroidNotificationSound(raw),
          category: fln.AndroidNotificationCategory.alarm,
          audioAttributesUsage: fln.AudioAttributesUsage.alarm,
        ),
        iOS: fln.DarwinNotificationDetails(
          presentAlert: true,
          presentSound: true,
          sound: _iosSound(raw),
        ),
      );

  /// Shows a notification right now with the chosen muezzin.
  static Future<void> testNow({String? raw}) async {
    if (!_ready) await init();
    try {
      final r = raw ?? adhanPrefs.muezzin;
      await _plugin.show(6990, 'تاقیکردنەوەی بانگ', _muezzinName(r),
          _soundDetails(r));
    } catch (e) {
      lastError = 'test: $e';
    }
  }

  /// Schedules a real adhan notification 60 s from now through the SAME path
  /// as the daily prayers (alarm + channel + sound). Close the app and wait.
  static Future<void> testIn1Min() async {
    if (!_ready) await init();
    final raw = adhanPrefs.muezzin;
    final t = DateTime.now().add(const Duration(seconds: 60));
    final exact = await _android?.canScheduleExactNotifications() ?? false;
    try {
      await _plugin.zonedSchedule(
        6991,
        'تاقیکردنەوەی بانگ (١ خولەک)',
        _muezzinName(raw),
        tzl.TZDateTime.from(t, tzl.UTC),
        _soundDetails(raw),
        androidScheduleMode: exact
            ? fln.AndroidScheduleMode.exactAllowWhileIdle
            : fln.AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            fln.UILocalNotificationDateInterpretation.absoluteTime,
      );
    } catch (e) {
      lastError = 'test1min: $e';
    }
  }

  /// A plain-text report of everything that decides whether the adhan fires.
  static Future<String> diagnose() async {
    final b = StringBuffer();
    try {
      if (!_ready) await init();
      final a = _android;
      b.writeln('init: ${_ready ? "OK" : "FAILED"}');
      bool? en = await a?.areNotificationsEnabled();
      if (en == null) {
        try {
          en = (await _ios?.checkPermissions())?.isEnabled;
        } catch (_) {}
      }
      b.writeln('ئاگادارکردنەوە ڕێگەپێدراوە: ${en == true ? "بەڵێ" : "نەخێر !!"}');
      final ex = await a?.canScheduleExactNotifications();
      b.writeln('ئەلارمی ورد (exact): ${(ex == true || Platform.isIOS) ? "بەڵێ" : "نەخێر !!"}');
      b.writeln('مۆدی ٥ بانگەکە: ${adhanPrefs.mode.join(",")}');
      b.writeln('بانگچی: ${adhanPrefs.muezzin}');
      final pend = await _plugin.pendingNotificationRequests();
      final mine =
          pend.where((r) => r.id >= _base && r.id < _base + _days * 5).length;
      b.writeln('ئاگادارکردنەوەی دانراو: $mine');
      final list = pend
          .where((r) => r.id >= _base && r.id < _base + _days * 5)
          .toList()
        ..sort((x, y) {
          final today = _firstId(DateTime.now());
          final span = _days * 5;
          return ((x.id - today + span) % span)
              .compareTo((y.id - today + span) % span);
        });
      for (final r in list.take(3)) {
        b.writeln('  #${r.id}: ${r.title} | ${r.body}');
      }
      final now = DateTime.now();
      b.writeln('کاتی ئێستا: ${_hm(now)}  (${now.timeZoneName})');
      final chs = await a?.getNotificationChannels();
      if (chs != null) {
        for (final ch in chs) {
          if (ch.id == _muezzinChannel(adhanPrefs.muezzin) ||
              _chIds.contains(ch.id)) {
            b.writeln('channel ${ch.id}: importance=${ch.importance.value}'
                '${ch.importance == fln.Importance.none ? "  (داخراوە !!)" : ""}');
          }
        }
      }
    } catch (e) {
      b.writeln('diagnose error: $e');
    }
    b.writeln('کۆتا هەڵە: ${lastError.isEmpty ? "-" : lastError}');
    return b.toString();
  }

  /// Only the notification permission (no settings screen is opened).
  static Future<void> ensureNotificationPermission() async {
    try {
      if (!_ready) await init();
      final ios = _ios;
      if (ios != null) {
        final st = await ios.checkPermissions();
        if (st?.isEnabled != true) {
          await ios.requestPermissions(alert: true, badge: false, sound: true);
        }
        return;
      }
      final a = _android;
      if (a == null) return;
      if (!(await a.areNotificationsEnabled() ?? true)) {
        await a.requestNotificationsPermission();
      }
    } catch (e) {
      lastError = 'perm: $e';
    }
  }

  /// Notification permission (Android 13+) and exact alarms (Android 12+).
  static Future<bool> ensurePermissions() async {
    if (!_ready) await init();
    final ios = _ios;
    if (_ready && ios != null) {
      var granted = true;
      try {
        granted = await ios.requestPermissions(
                alert: true, badge: false, sound: true) ??
            false;
      } catch (e) {
        debugPrint('Adhan permissions failed: $e');
      }
      scheduleSoon();
      return granted;
    }
    final a = _android;
    if (!_ready || a == null) return false;
    var ok = true;
    try {
      ok = await a.requestNotificationsPermission() ?? true;
      if (!(await a.canScheduleExactNotifications() ?? false)) {
        await a.requestExactAlarmsPermission();
      }
    } catch (e) {
      debugPrint('Adhan permissions failed: $e');
    }
    scheduleSoon();
    return ok;
  }

  /// Rebuilds all alarms a second from now (many changes arrive together).
  static void scheduleSoon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 1), () {
      _run();
    });
  }

  static Future<void> _run() async {
    if (!_ready) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      do {
        _again = false;
        await _reschedule();
      } while (_again);
    } catch (e) {
      lastError = 'schedule: $e';
      debugPrint('Adhan schedule failed: $e');
    } finally {
      _busy = false;
    }
  }

  static Future<void> _reschedule() async {
    final exact = await _android?.canScheduleExactNotifications() ?? false;
    final sm = exact
        ? fln.AndroidScheduleMode.exactAllowWhileIdle
        : fln.AndroidScheduleMode.inexactAllowWhileIdle;
    if (!exact && Platform.isAndroid) {
      lastError = 'exact alarms NOT allowed (adhan can be late/missed)';
    }
    // Every slot is (re)scheduled under its own id, which REPLACES the old alarm, so
    // there is never a moment without alarms even when the foreground app and the
    // background refresh run together. Only ids that are no longer wanted are cancelled.
    final keep = <int>{};
    final c = locPrefs.c;
    final hanafi = locPrefs.hanafi;
    final now = DateTime.now();
    for (var d = 0; d < _days; d++) {
      final date = DateTime(now.year, now.month, now.day + d);
      final first = _firstId(date); // the same date always gets the same ids
      List<DateTime?> day;
      try {
        day = PrayerCalc.compute(c, date, hanafi: hanafi).list;
      } catch (e) {
        lastError = 'compute: $e';
        // keep what is already set for this day
        for (var k = 0; k < 5; k++) {
          if (adhanPrefs.mode[k] != 0) keep.add(first + k);
        }
        continue;
      }
      for (var k = 0; k < 5; k++) {
        final m = adhanPrefs.mode[k];
        final t = day[_idx[k]];
        if (m == 0 || t == null) continue;
        final id = first + k;
        if (!t.isAfter(now)) {
          // Android may still be about to deliver it: do not cancel it
          if (now.difference(t) < _lateGrace) keep.add(id);
          continue;
        }
        // wanted: even if re-setting fails, the old alarm must survive
        keep.add(id);
        final name = kPrayerShort[_idx[k]];
        Future<void> go(fln.AndroidScheduleMode mode) => _plugin.zonedSchedule(
          id,
          'کاتی نوێژی $name',
          '${c.ku} \u2022 ${_hm(t)}',
          tzl.TZDateTime.from(t, tzl.UTC), // an exact instant, zone-proof
          fln.NotificationDetails(
            android: fln.AndroidNotificationDetails(
              m == 3 ? _muezzinChannel(adhanPrefs.muezzin) : _chIds[m - 1],
              'بانگ',
              channelDescription: 'کاتی نوێژ',
              importance: m == 3 ? fln.Importance.max : fln.Importance.high,
              priority: fln.Priority.high,
              playSound: m != 1,
              sound: m == 3
                  ? fln.RawResourceAndroidNotificationSound(adhanPrefs.muezzin)
                  : null,
              enableVibration: m != 1,
              category: m == 3
                  ? fln.AndroidNotificationCategory.alarm
                  : fln.AndroidNotificationCategory.reminder,
              audioAttributesUsage: m == 3
                  ? fln.AudioAttributesUsage.alarm
                  : fln.AudioAttributesUsage.notification,
            ),
            iOS: fln.DarwinNotificationDetails(
              presentAlert: true,
              presentSound: m != 1,
              sound: m == 3 ? _iosSound(adhanPrefs.muezzin) : null,
            ),
          ),
          androidScheduleMode: mode,
          uiLocalNotificationDateInterpretation:
              fln.UILocalNotificationDateInterpretation.absoluteTime,
        );
        try {
          await go(sm);
        } catch (e) {
          // exact alarms refused -> still schedule (inexact) instead of losing everything
          try {
            await go(fln.AndroidScheduleMode.inexactAllowWhileIdle);
          } catch (e2) {
            lastError = 'schedule: $e2';
          }
        }
      }
    }
    try {
      final pend = await _plugin.pendingNotificationRequests();
      for (final r in pend) {
        if (r.id >= _base && r.id < _base + _days * 5 && !keep.contains(r.id)) {
          await _plugin.cancel(r.id);
        }
      }
    } catch (e) {
      lastError = 'cleanup: $e';
    }
  }
}

/// Bottom sheet: move each prayer time earlier / later by whole minutes.
Future<void> _editPrayerOffsets(BuildContext context) {
  String lbl(int v) => v == 0 ? '0' : (v > 0 ? '+$v' : '$v');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: locPrefs,
      builder: (ctx, _) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('ڕێکخستنی خولەکەکان',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: _inkColor(ctx))),
              const SizedBox(height: 6),
              Text(
                'هەر کاتێک بە خولەک پێش یان دوا بخە (لە -٣٠ تا +٣٠) بۆ ئەوەی لەگەڵ ڕۆژمێری مزگەوتی ناوچەکەت یەک بگرێتەوە. بانگی ئاگادارکەرەوەکانیش هەمان گۆڕانکاری وەردەگرن.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5, height: 1.7, color: _mutedColor(ctx)),
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < 6; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(kPrayerIcons[i], color: _gold, size: 22),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(kPrayerShort[i],
                            style: TextStyle(
                                fontSize: 16, color: _inkColor(ctx))),
                      ),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              onPressed: locPrefs.offset[i] <= -30
                                  ? null
                                  : () => locPrefs.setOffset(
                                      i, locPrefs.offset[i] - 1),
                              icon: const Icon(Icons.remove_circle_outline),
                            ),
                            SizedBox(
                              width: 48,
                              child: Text(
                                lbl(locPrefs.offset[i]),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: locPrefs.offset[i] == 0
                                      ? _inkColor(ctx)
                                      : _gold,
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: locPrefs.offset[i] >= 30
                                  ? null
                                  : () => locPrefs.setOffset(
                                      i, locPrefs.offset[i] + 1),
                              icon: const Icon(Icons.add_circle_outline),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 6),
              TextButton.icon(
                onPressed: locPrefs.hasOffsets ? locPrefs.resetOffsets : null,
                icon: const Icon(Icons.restart_alt),
                label: const Text('گەڕاندنەوە بۆ بنەڕەت'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// ============================================================
//  Prayer Times screen - dark emerald / gold Islamic design.
//  UI only: every number comes from PrayerCalc / locPrefs / adhanPrefs
//  exactly as before (same calculations, same city / Adhan / offset
//  actions, same 1-second countdown). Nothing here is a fixed time.
// ============================================================
const Color _prEmerald = Color(0xFF0A3A2C);
const Color _prEmeraldMid = Color(0xFF0F5640);
const Color _prCream = Color(0xFFFBF6E8);
const Color _prCreamDeep = Color(0xFFF3EBD6);
const Color _prGold = Color(0xFFC9972B);
const Color _prGoldDark = Color(0xFF9A6B0F);
const Color _prGoldLight = Color(0xFFF3D98A);
const Color _prInk = Color(0xFF0B3B2D);
const Color _prMuted = Color(0xFF5F6F65);

/// One consistent icon family for the six rows (dawn, sunrise, noon, afternoon,
/// sunset, night).
const List<IconData> _prIcons = [
  Icons.wb_twilight_rounded,
  Icons.wb_sunny_rounded,
  Icons.light_mode_rounded,
  Icons.wb_sunny_outlined,
  Icons.nights_stay_rounded,
  Icons.nightlight_round,
];

/// Emerald page background that melts into cream, with a faint gold star
/// lattice at the top and gold corner ornaments at the bottom.
class _PrayBackdrop extends StatelessWidget {
  const _PrayBackdrop();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                _prEmerald,
                _prEmeraldMid,
                Color(0xFFE6E2CC),
                _prCream,
                _prCreamDeep,
              ],
              stops: [0.0, 0.22, 0.46, 0.62, 1.0],
            ),
          ),
        ),
        const RepaintBoundary(
          child: CustomPaint(painter: _PrayPatternPainter()),
        ),
        const IgnorePointer(
          child: Align(
            alignment: Alignment.bottomLeft,
            child: SizedBox(
              width: 92,
              height: 92,
              child: CustomPaint(painter: _PrayCornerPainter()),
            ),
          ),
        ),
        IgnorePointer(
          child: Align(
            alignment: Alignment.bottomRight,
            child: Transform.scale(
              scaleX: -1,
              child: const SizedBox(
                width: 92,
                height: 92,
                child: CustomPaint(painter: _PrayCornerPainter()),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Eight-pointed star lattice (two overlapping squares), fading out downwards.
class _PrayPatternPainter extends CustomPainter {
  const _PrayPatternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const step = 46.0;
    final fadeH = size.height * 0.5;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (var row = 0; row * step < fadeH; row++) {
      final cy = row * step + step / 2;
      final a = (1 - cy / fadeH).clamp(0.0, 1.0) * 0.17;
      p.color = const Color(0xFFE8C45A).withAlpha((a * 255).round());
      for (var col = 0; col * step < size.width + step; col++) {
        final cx = col * step + (row.isOdd ? step / 2 : 0.0);
        const r = step * 0.46;
        for (final off in const [0.0, math.pi / 4]) {
          final path = Path();
          for (var k = 0; k < 4; k++) {
            final ang = off + k * math.pi / 2 + math.pi / 4;
            final x = cx + r * math.cos(ang);
            final y = cy + r * math.sin(ang);
            if (k == 0) {
              path.moveTo(x, y);
            } else {
              path.lineTo(x, y);
            }
          }
          path.close();
          canvas.drawPath(path, p);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Gold concentric rings in a bottom corner (the widget is mirrored for the
/// other side).
class _PrayCornerPainter extends CustomPainter {
  const _PrayCornerPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(0, size.height);
    final p = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < 5; i++) {
      p.strokeWidth = i.isEven ? 1.6 : 0.9;
      p.color = _prGold.withAlpha(150 - i * 22);
      canvas.drawCircle(c, 18.0 + i * 15, p);
    }
    final star = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = _prGold.withAlpha(170);
    for (final off in const [0.0, math.pi / 4]) {
      final path = Path();
      for (var k = 0; k < 4; k++) {
        final ang = off + k * math.pi / 2;
        final pt = c + Offset(math.cos(ang), math.sin(ang)) * 30;
        if (k == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      path.close();
      canvas.drawPath(path, star);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Hanging golden lantern with a warm glow.
class _PrayLanternPainter extends CustomPainter {
  const _PrayLanternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height, cx = w / 2;
    final glowC = Offset(cx, h * 0.52);
    canvas.drawCircle(
      glowC,
      w * 1.0,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0x66FFD76A), Color(0x00FFD76A)],
        ).createShader(Rect.fromCircle(center: glowC, radius: w * 1.0)),
    );
    final line = Paint()
      ..color = _prGoldLight.withAlpha(210)
      ..strokeWidth = 1.4;
    canvas.drawLine(Offset(cx, 0), Offset(cx, h * 0.16), line);
    final goldFill = Paint()
      ..shader = const LinearGradient(
        colors: [Color(0xFFF6DB84), Color(0xFFC9972B), Color(0xFFF6DB84)],
      ).createShader(Rect.fromLTWH(0, 0, w, h));
    final cap = Path()
      ..moveTo(cx - w * 0.10, h * 0.16)
      ..lineTo(cx + w * 0.10, h * 0.16)
      ..lineTo(cx + w * 0.28, h * 0.27)
      ..lineTo(cx - w * 0.28, h * 0.27)
      ..close();
    canvas.drawPath(cap, goldFill);
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.10, h * 0.27, w * 0.80, h * 0.50),
      Radius.circular(w * 0.22),
    );
    canvas.drawRRect(
      body,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFFFFE9A8), Color(0xFFFFC94A), Color(0xFFFFE9A8)],
        ).createShader(body.outerRect),
    );
    final frame = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..color = _prGold;
    canvas.drawRRect(body, frame);
    canvas.drawLine(Offset(cx - w * 0.17, h * 0.29),
        Offset(cx - w * 0.17, h * 0.75), frame..strokeWidth = 1.0);
    canvas.drawLine(Offset(cx + w * 0.17, h * 0.29),
        Offset(cx + w * 0.17, h * 0.75), frame);
    final cone = Path()
      ..moveTo(w * 0.18, h * 0.77)
      ..lineTo(w * 0.82, h * 0.77)
      ..lineTo(cx, h * 0.93)
      ..close();
    canvas.drawPath(cone, goldFill);
    canvas.drawCircle(Offset(cx, h * 0.955), w * 0.07, goldFill);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Cream ogee-arch panel with a double gold outline (holds the countdown).
class _PrayArchPainter extends CustomPainter {
  const _PrayArchPainter();

  static Path _arch(Rect r) {
    final w = r.width, h = r.height;
    double x(double f) => r.left + w * f;
    double y(double f) => r.top + h * f;
    return Path()
      ..moveTo(x(0), y(1))
      ..lineTo(x(0), y(0.50))
      ..quadraticBezierTo(x(0), y(0.34), x(0.14), y(0.31))
      ..cubicTo(x(0.30), y(0.28), x(0.42), y(0.16), x(0.5), y(0))
      ..cubicTo(x(0.58), y(0.16), x(0.70), y(0.28), x(0.86), y(0.31))
      ..quadraticBezierTo(x(1), y(0.34), x(1), y(0.50))
      ..lineTo(x(1), y(1))
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final outer = Offset.zero & size;
    final path = _arch(outer.deflate(2));
    canvas.drawShadow(path, const Color(0xFF000000), 8, false);
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFFBEF), _prCream, _prCreamDeep],
        ).createShader(outer),
    );
    final gold = Paint()
      ..style = PaintingStyle.stroke
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [_prGoldLight, _prGold, _prGoldLight],
      ).createShader(outer);
    canvas.drawPath(path, gold..strokeWidth = 2.6);
    canvas.drawPath(_arch(outer.deflate(7)), gold..strokeWidth = 0.9);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Eight-pointed rosette behind every prayer icon.
class _PrayStarPainter extends CustomPainter {
  const _PrayStarPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final big = size.width / 2 - 0.5;
    final small = big * 0.84;
    final path = Path();
    for (var k = 0; k < 16; k++) {
      final ang = k * math.pi / 8;
      final r = k.isEven ? big : small;
      final pt = c + Offset(math.cos(ang), math.sin(ang)) * r;
      if (k == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF6DA), Color(0xFFF6E3A6)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = _prGold.withAlpha(140),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class PrayerTimesPage extends StatefulWidget {
  const PrayerTimesPage({super.key});

  @override
  State<PrayerTimesPage> createState() => _PrayerTimesPageState();
}

class _PrayerTimesPageState extends State<PrayerTimesPage> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    locPrefs.ensureLoaded();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  // ---------- small building blocks ----------

  /// Cream card with a thin gold line and a soft shadow. [next] = golden
  /// highlight for the upcoming prayer.
  BoxDecoration _cardDeco(double s, {bool next = false, double radius = 20}) {
    return BoxDecoration(
      borderRadius: BorderRadius.circular(radius * s),
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: next
            ? const [Color(0xFFFFF3CE), Color(0xFFF7DE92)]
            : const [Color(0xFFFFFDF6), _prCream],
      ),
      border: Border.all(
        color: next ? _prGold : _prGold.withAlpha(95),
        width: next ? 1.8 : 1.0,
      ),
      boxShadow: [
        BoxShadow(
          color: next ? _prGold.withAlpha(90) : const Color(0x26000000),
          blurRadius: next ? 12 : 8,
          offset: const Offset(0, 3),
        ),
      ],
    );
  }

  Widget _chip(double s, String text, {required bool upcoming}) {
    final border = upcoming ? _prGold : const Color(0xFF2E9E62);
    return Container(
      margin: EdgeInsetsDirectional.only(start: 8 * s),
      padding: EdgeInsets.symmetric(horizontal: 9 * s, vertical: 2.5 * s),
      decoration: BoxDecoration(
        color: upcoming ? const Color(0xFFFFF9E6) : const Color(0xFFDDF1E5),
        borderRadius: BorderRadius.circular(14 * s),
        border: Border.all(color: border, width: 1.2),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5 * s,
          fontWeight: FontWeight.bold,
          color: upcoming ? _prGoldDark : const Color(0xFF1B6E43),
        ),
      ),
    );
  }

  Widget _lantern(double s) => Expanded(
        flex: 13,
        child: Transform.translate(
          offset: Offset(0, -8 * s), // lantern a little higher
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 34 * s,
              height: 92 * s,
              child: const CustomPaint(painter: _PrayLanternPainter()),
            ),
          ),
        ),
      );

  Widget _goldLine(double s) => Expanded(
        child: Container(
          height: 1.2,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [_prGold.withAlpha(0), _prGold, _prGold.withAlpha(0)],
            ),
          ),
        ),
      );

  /// Lanterns + cream arch panel: next prayer, countdown and progress.
  Widget _hero(double s, NextPrayer next, DateTime now, double progress,
      int prevIndex, DateTime? prevTime) {
    final h = 190.0 * s;
    return SizedBox(
      height: h - 16 * s, // arch is lifted 16dp, so the strip under it is cut
      child: OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: h,
        maxHeight: h,
        child: SizedBox(
      height: h,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _lantern(s),
          Expanded(
            flex: 74,
            child: Transform.translate(
              offset: Offset(0, -16 * s), // <- how much higher the arch card sits (dp)
              child: SizedBox(
              height: h,
              child: CustomPaint(
              painter: const _PrayArchPainter(),
              child: Padding(
                padding: EdgeInsets.fromLTRB(12 * s, h * 0.27, 12 * s, 10 * s),
                child: LayoutBuilder(
                  builder: (context, cons) => FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.topCenter,
                    child: SizedBox(
                      width: cons.maxWidth,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('نوێژی داهاتوو',
                              style: TextStyle(
                                  fontSize: 11.5 * s, color: _prMuted)),
                          Row(
                            children: [
                              _goldLine(s),
                              SizedBox(width: 8 * s),
                              Text(
                                kPrayerShort[next.index],
                                style: TextStyle(
                                  fontSize: 21 * s,
                                  fontWeight: FontWeight.bold,
                                  color: _prGoldDark,
                                ),
                              ),
                              SizedBox(width: 8 * s),
                              _goldLine(s),
                            ],
                          ),
                          Text(
                            _hms(next.time.difference(now)),
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                              fontSize: 46 * s,
                              height: 1.15,
                              fontWeight: FontWeight.bold,
                              color: _prInk,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                          SizedBox(height: 4 * s),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: LinearProgressIndicator(
                              value: progress,
                              minHeight: 6 * s,
                              backgroundColor: _prGold.withAlpha(60),
                              valueColor:
                                  const AlwaysStoppedAnimation<Color>(_prGold),
                            ),
                          ),
                          SizedBox(height: 4 * s),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '${kPrayerShort[prevIndex]}  ${_hm(prevTime)}',
                                style: TextStyle(
                                    fontSize: 12 * s, color: _prMuted),
                              ),
                              Text(
                                '${kPrayerShort[next.index]}  ${_hm(next.time)}',
                                style: TextStyle(
                                    fontSize: 12 * s, color: _prMuted),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ),
            ),
          ),
          _lantern(s),
        ],
      ),
        ),
      ),
    );
  }

  /// The five fard prayers in one row; the upcoming one on a golden tile.
  Widget _summary(double s, List<DateTime?> day, NextPrayer next) {
    const idx = [0, 2, 3, 4, 5];
    final cells = <Widget>[];
    for (var n = 0; n < idx.length; n++) {
      final i = idx[n];
      final on = i == next.index;
      if (n > 0) {
        cells.add(Container(
            width: 1, height: 36 * s, color: _prGold.withAlpha(70)));
      }
      cells.add(
        Expanded(
          child: Container(
            padding: EdgeInsets.symmetric(vertical: 8 * s, horizontal: 2 * s),
            decoration: on
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(16 * s),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFFFF1C4), Color(0xFFF5D98A)],
                    ),
                  )
                : null,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_prIcons[i],
                    size: 24 * s, color: on ? _prGoldDark : _prInk),
                SizedBox(height: 3 * s),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    kPrayerShort[i],
                    style: TextStyle(
                        fontSize: 13 * s,
                        fontWeight: FontWeight.w600,
                        color: _prInk),
                  ),
                ),
                SizedBox(height: 2 * s),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _hm(day[i]),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: 17 * s,
                      fontWeight: FontWeight.bold,
                      color: on ? _prGoldDark : _prInk,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Container(
      padding: EdgeInsets.symmetric(vertical: 6 * s, horizontal: 6 * s),
      decoration: _cardDeco(s, radius: 24),
      child: Row(children: cells),
    );
  }

  Widget _cityCard(double s, PrayCity c) {
    return Container(
      decoration: _cardDeco(s, radius: 18),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18 * s),
          onTap: () => _pickCity(context),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 8 * s),
            child: Row(
              children: [
                Container(
                  width: 36 * s,
                  height: 36 * s,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [_prEmeraldMid, _prEmerald],
                    ),
                  ),
                  child: Icon(Icons.location_on_rounded,
                      size: 20 * s, color: _prGoldLight),
                ),
                SizedBox(width: 12 * s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('شار',
                          style:
                              TextStyle(fontSize: 11.5 * s, color: _prMuted)),
                      Text(
                        c.ku,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 17 * s,
                            fontWeight: FontWeight.bold,
                            color: _prInk),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.expand_more_rounded, size: 26 * s, color: _prInk),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _prayRow(double s, int i, DateTime? time, bool isNext, bool isCur) {
    final slot = i == 0 ? 0 : i - 1; // adhanPrefs slot, same as before
    final mode = i == 1 ? 0 : adhanPrefs.mode[slot];
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 3 * s),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 14 * s, vertical: 11 * s),
        decoration: _cardDeco(s, next: isNext, radius: 24),
        child: Row(
          children: [
            SizedBox(
              width: 42 * s,
              height: 42 * s,
              child: CustomPaint(
                painter: const _PrayStarPainter(),
                child: Center(
                  child: Icon(_prIcons[i],
                      size: 23 * s, color: isNext ? _prGoldDark : _prGold),
                ),
              ),
            ),
            SizedBox(width: 10 * s),
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      kPrayerNames[i],
                      style: TextStyle(
                        fontSize: 17 * s,
                        fontWeight: isNext ? FontWeight.bold : FontWeight.w600,
                        color: _prInk,
                      ),
                    ),
                    if (isNext)
                      _chip(s, 'بانگی داهاتوو', upcoming: true)
                    else if (isCur)
                      _chip(s, 'ئێستا', upcoming: false),
                  ],
                ),
              ),
            ),
            SizedBox(width: 6 * s),
            Text(
              _hm(time),
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontSize: 23 * s,
                fontWeight: FontWeight.bold,
                color: _prInk,
              ),
            ),
            SizedBox(width: 8 * s),
            if (i != 1)
              InkResponse(
                onTap: () => _pickAdhanMode(context, slot),
                child: Container(
                  width: 46 * s,
                  height: 38 * s,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(19 * s),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [_prEmeraldMid, _prEmerald],
                    ),
                  ),
                  child: Icon(
                    _adhanIcon(mode),
                    size: 22 * s,
                    color: mode == 0
                        ? _prGoldLight.withAlpha(120)
                        : _prGoldLight,
                  ),
                ),
              )
            else
              SizedBox(width: 46 * s),
          ],
        ),
      ),
    );
  }

  /// Dark emerald pill: monthly timetable (calendar + title) and the minute
  /// adjustment sheet (gear).
  Widget _monthlyBar(double s) {
    Widget divider() => Container(
        width: 1, height: 28 * s, color: _prGold.withAlpha(150));
    return Container(
      height: 58 * s,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(32 * s),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0E4D3A), _prEmerald],
        ),
        border: Border.all(color: _prGold, width: 1.3),
        boxShadow: const [
          BoxShadow(
              color: Color(0x40000000), blurRadius: 10, offset: Offset(0, 4)),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(32 * s),
        child: Material(
          color: Colors.transparent,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                        builder: (_) => const PrayerMonthPage()),
                  ),
                  child: SizedBox(
                    height: double.infinity,
                    child: Row(
                      children: [
                        SizedBox(width: 20 * s),
                        Icon(Icons.calendar_month_rounded,
                            size: 27 * s, color: _prGoldLight),
                        SizedBox(width: 14 * s),
                        divider(),
                        Expanded(
                          child: Center(
                            child: Text(
                              'کاتەکانی مانگانە',
                              style: TextStyle(
                                fontSize: 17 * s,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              divider(),
              Tooltip(
                message: 'ڕێکخستنی خولەکەکان',
                child: InkWell(
                  onTap: () => _editPrayerOffsets(context),
                  child: SizedBox(
                    width: 64 * s,
                    height: double.infinity,
                    child: Center(
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(Icons.settings_rounded,
                              size: 27 * s, color: _prGoldLight),
                          if (locPrefs.hasOffsets)
                            Positioned(
                              top: -1,
                              right: -1,
                              child: Container(
                                width: 9 * s,
                                height: 9 * s,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: const Color(0xFF4CD08A),
                                  border: Border.all(
                                      color: _prEmerald, width: 1.2),
                                ),
                              ),
                            ),
                        ],
                      ),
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([locPrefs, adhanPrefs]),
      builder: (context, _) {
        final now = DateTime.now();
        final c = locPrefs.c;
        final day = PrayerCalc.compute(c, now, hanafi: locPrefs.hanafi).list;
        final next = PrayerCalc.next(c, now, hanafi: locPrefs.hanafi);
        // Previous prayer point, for the progress bar (prayer -> next prayer).
        final int prevIndex;
        if (next.index == 0) {
          prevIndex = 5;
        } else if (next.index == 2) {
          final sr = day[1];
          prevIndex = (sr != null && !now.isBefore(sr)) ? 1 : 0;
        } else {
          prevIndex = next.index - 1;
        }
        final DateTime? prevTime = next.index == 0
            ? PrayerCalc.compute(
                c,
                DateTime(next.time.year, next.time.month, next.time.day - 1),
                hanafi: locPrefs.hanafi,
              ).isha
            : day[prevIndex];
        var progress = 0.0;
        if (prevTime != null) {
          final total = next.time.difference(prevTime).inSeconds;
          if (total > 0) {
            progress = (now.difference(prevTime).inSeconds / total)
                .clamp(0.0, 1.0)
                .toDouble();
          }
        }
        var cur = -1; // the prayer whose time is running now
        if (next.index == 0) {
          cur = 5;
        } else {
          for (var k = 0; k < 6; k++) {
            final t = day[k];
            if (t != null && !t.isAfter(now)) cur = k;
          }
          if (cur == 1) cur = -1; // after sunrise: no prayer time is running
        }

        // Responsive scale: 1.0 on a ~390 dp phone, smaller / larger on other
        // widths. Content never gets wider than 560 dp (tablets). On a short
        // screen the scale is also reduced so the hero, summary, city card and
        // all six prayer cards (down to Isha) and the monthly bar are visible without scrolling.
        const appBarH = 48.0;
        const fitH = 905.0; // height of those blocks (incl. monthly bar) at scale 1.0
        final mq = MediaQuery.of(context);
        final cw = math.min(mq.size.width, 560.0);
        final listTop = mq.padding.top + appBarH + 2;
        final widthS = cw / 390;
        final heightS =
            (mq.size.height - listTop - mq.padding.bottom - 6) / fitH;
        final s = math.min(widthS, heightS).clamp(0.7, 1.25).toDouble();

        return _PageScaffold(
          extendBodyBehindAppBar: true,
          backgroundColor: _prCream,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            toolbarHeight: appBarH,
            foregroundColor: Colors.white,
            systemOverlayStyle: SystemUiOverlayStyle.light,
          ),
          body: Stack(
            fit: StackFit.expand,
            children: [
              const _PrayBackdrop(),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: ListView(
                    padding:
                        EdgeInsets.fromLTRB(14 * s, listTop, 14 * s, 10 * s),
                    children: [
                      _hero(s, next, now, progress, prevIndex, prevTime),
                      SizedBox(height: 6 * s),
                      _summary(s, day, next),
                      SizedBox(height: 6 * s),
                      _cityCard(s, c),
                      SizedBox(height: 4 * s),
                      for (var i = 0; i < 6; i++)
                        _prayRow(s, i, day[i], i == next.index, i == cur),
                      SizedBox(height: 8 * s),
                      _monthlyBar(s),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ============================================================
//  Monthly prayer timetable (same engine / same data as the card)
// ============================================================
const List<String> _kMonthsKu = [
  'کانوونی دووەم', 'شوبات', 'ئازار', 'نیسان', 'ئایار', 'حوزەیران',
  'تەمموز', 'ئاب', 'ئەیلوول', 'تشرینی یەکەم', 'تشرینی دووەم', 'کانوونی یەکەم',
];

class PrayerMonthPage extends StatefulWidget {
  const PrayerMonthPage({super.key});

  @override
  State<PrayerMonthPage> createState() => _PrayerMonthPageState();
}

class _PrayerMonthPageState extends State<PrayerMonthPage> {
  late DateTime _m;

  @override
  void initState() {
    super.initState();
    final n = DateTime.now();
    _m = DateTime(n.year, n.month, 1);
  }

  void _go(int d) => setState(() => _m = DateTime(_m.year, _m.month + d, 1));

  @override
  Widget build(BuildContext context) {
    final c = locPrefs.c;
    final hanafi = locPrefs.hanafi;
    final today = DateTime.now();
    final days = DateTime(_m.year, _m.month + 1, 0).day;
    TextStyle cell(bool bold, Color col) => TextStyle(
          fontSize: 12.5,
          fontWeight: bold ? FontWeight.bold : FontWeight.normal,
          color: col,
        );

    final rows = <Widget>[];
    for (var i = 1; i <= days; i++) {
      final d = DateTime(_m.year, _m.month, i);
      final t = PrayerCalc.compute(c, d, hanafi: hanafi).list;
      final isToday =
          d.year == today.year && d.month == today.month && d.day == today.day;
      final official = PrayerCalc.isOfficial(c, d);
      rows.add(Container(
        margin: const EdgeInsets.symmetric(vertical: 2),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        decoration: BoxDecoration(
          color: official ? _gold.withAlpha(30) : _cardColor(context),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isToday ? _gold : _lineColor(context),
            width: isToday ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text('$i',
                  textAlign: TextAlign.center,
                  style: cell(true, _inkColor(context))),
            ),
            for (final x in t)
              Expanded(
                child: Text(
                  _hm(x),
                  textAlign: TextAlign.center,
                  textDirection: TextDirection.ltr,
                  style: cell(false, _inkColor(context)),
                ),
              ),
          ],
        ),
      ));
    }

    return _PageScaffold(
      appBar: AppBar(
        title: const Text('کاتەکانی مانگانە',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        onPressed: () => _go(-1),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Column(
                        children: [
                          Text(
                            '${_kMonthsKu[_m.month - 1]} ${_m.year}',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: _inkColor(context),
                            ),
                          ),
                          Text(c.ku,
                              style: TextStyle(
                                  fontSize: 13, color: _mutedColor(context))),
                        ],
                      ),
                      IconButton(
                        onPressed: () => _go(1),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Row(
                  children: [
                    const SizedBox(width: 34),
                    for (final n in kPrayerShort)
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(n,
                              style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.bold,
                                  color: _gold)),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                  children: [
                    ...rows,
                    const SizedBox(height: 10),
                    Text(
                      c.awqaf
                          ? 'ڕۆژە ڕەنگکراوەکان لە خشتەی ڕەسمی ئەوقافەوە وەرگیراون؛ ڕۆژەکانی تر هەژمار دەکرێن و لەوانەیە چەند خولەکێک جیاواز بن.'
                          : 'هەموو کاتەکان بە ژمێریاری ئەستێرەناسی هەژمار دەکرێن و لەوانەیە چەند خولەکێک لەگەڵ ڕۆژمێری فەرمی جیاواز بن.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 12, height: 1.7, color: _mutedColor(context)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
//  مامۆستای مزگەوت - Tajweed Teacher layer
//  Severity (red = major / yellow = minor), points, and the Kurdish
//  "why + how to fix" feedback. It never changes WHAT the engine detects;
//  it only classifies and explains. Rule sources: the book
//  «زانستی تەجوید» (Sirwan Hamed) and kTajweedLessons above.
//  Duration judging (judgeDuration) is ready for when the audio layer can
//  measure madd / ghunna in milliseconds; speech-to-text alone cannot.
// ============================================================
// ---------------------------------------------------------------
//  1. Basic types
// ---------------------------------------------------------------

/// جلی = major (red). خفی = minor (yellow).
enum ErrSeverity { jali, khafi }

enum ErrDir { unknown, tooShort, tooLong }

/// Accepts TajweedDir.name from the coach.
ErrDir _parseErrDir(String s) {
  switch (s) {
    case 'tooShort':
      return ErrDir.tooShort;
    case 'tooLong':
      return ErrDir.tooLong;
    default:
      return ErrDir.unknown;
  }
}

/// The four modules of the curriculum.
enum TeacherModule { makharij, sifat, nunMim, madd }

extension TeacherModuleX on TeacherModule {
  String get titleKu => const <String>[
        'مەخرەجی پیتەکان',
        'سیفاتی پیتەکان',
        'حوکمەکانی نوونی ساکن، تەنوین و میمی ساکن',
        'مەدەکان و حوکمەکانیان',
      ][index];
}

const int kJaliPenalty = 15; // every major error
const int kStartScore = 100;

// ---------------------------------------------------------------
//  2. The rule table (key = TajweedKind.name of main.dart)
// ---------------------------------------------------------------

class TeacherRule {
  final TeacherModule module;
  final int lessonId; // kTajweedLessons id
  final String labelKu;
  final String labelAr;

  /// Expected length in harakat (0 = the rule has no length).
  final int minHarakat;
  final int maxHarakat;

  /// Points taken for a minor error (a major error always takes kJaliPenalty).
  final int penalty;

  /// true = a slip in this rule is always a major error.
  final bool alwaysJali;
  final String why; // why the rule exists
  final String fix; // how to fix it (general)
  final String shortFix; // when it was too short
  final String longFix; // when it was too long

  const TeacherRule({
    required this.module,
    required this.lessonId,
    required this.labelKu,
    required this.labelAr,
    this.minHarakat = 0,
    this.maxHarakat = 0,
    this.penalty = 3,
    this.alwaysJali = false,
    required this.why,
    required this.fix,
    this.shortFix = '',
    this.longFix = '',
  });

}

const Map<String, TeacherRule> kTeacherRules = <String, TeacherRule>{
  // ------------------------------ Module 4: madd
  'maddAsli': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 15,
    labelKu: 'مەددی سروشتی',
    labelAr: 'المد الطبيعي',
    minHarakat: 2,
    maxHarakat: 2,
    penalty: 3,
    why: 'پیتی مەد (ا، و، ی) دەبێت دوو حەرەکە بخایەنێت، نە کەمتر نە زیاتر.',
    fix: 'بە ئارامی بژمێرە «یەک، دوو» و لەسەر دووەم دەنگەکە ببڕە.',
    shortFix: 'مەدەکە کورت بوو؛ دەنگی پیتی مەد بخایەنە تا دوو حەرەکە تەواو بێت.',
    longFix: 'مەدەکە لە دوو حەرەکە زیاتر ڕۆیشت؛ لێرە تەنها دوو حەرەکە پێویستە.',
  ),
  'maddMuttasil': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی متصل',
    labelAr: 'المد المتصل',
    minHarakat: 4,
    maxHarakat: 5,
    penalty: 5,
    why: 'مەد و هەمزە لە یەک وشەدان؛ ئەم مەدە واجبە و دەبێت ٤ یان ٥ حەرەکە بکێشرێت.',
    fix: 'لە سەرەتای مەدەکە دەست بە ژماردن بکە و بگەیە ٤ یان ٥ پێش ئەوەی بگەیتە هەمزەکە.',
    shortFix: 'مەددی متصل کورت بوو؛ ئەمە واجبە، با بگەیەنین بە ٤ یان ٥ حەرەکە.',
    longFix: 'مەدەکە زۆر درێژ چوو؛ ٤ یان ٥ حەرەکە باوترینە (لە هەندێک ڕێگەدا تا ٦) و لەسەر یەک ڕێژە بەردەوام بە.',
  ),
  'maddMunfasil': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی منفصل',
    labelAr: 'المد المنفصل',
    minHarakat: 4,
    maxHarakat: 5,
    penalty: 3,
    why: 'مەد لە کۆتایی وشەیەک و هەمزە لە سەرەتای وشەی دواتر؛ ٤ یان ٥ حەرەکە.',
    fix: 'مەدەکە هەمان درێژی مەددی متصل بدە و لە هەموو خوێندنەوەکەدا وەک یەک بیپارێزە.',
    shortFix: 'مەدی منفصل کورت بوو؛ بیگەیەنە ٤ یان ٥ حەرەکە.',
    longFix: 'مەدەکە زۆر درێژ بوو؛ ٤ یان ٥ حەرەکە باوترینە (لە هەندێک ڕێگەدا تا ٦)، لەوە زیاتر مەیکێشە.',
  ),
  'maddBadal': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی بەدەل',
    labelAr: 'مد البدل',
    minHarakat: 2,
    maxHarakat: 2,
    penalty: 3,
    why: 'هەمزە پێش پیتی مەد دێت (وەک ءَامَنُوا)؛ ئەمە دوو حەرەکەیە.',
    fix: 'هەمزەکە ڕوون بخوێنەوە و پیتی مەد تەنها دوو حەرەکە بخایەنە.',
    shortFix: 'پیتی مەد لێرە کورت بوو؛ دوو حەرەکەی تەواوی بدەرێ.',
    longFix: 'لێرە تەنها دوو حەرەکە دەبێت، درێژتر مەیکێشە.',
  ),
  'maddLazim': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی لازم',
    labelAr: 'المد اللازم',
    minHarakat: 6,
    maxHarakat: 6,
    penalty: 5,
    why: 'دوای پیتی مەد ساکنێکی ڕەسەن یان شەدە دێت؛ ئەمە واجبە و شەش حەرەکەیە.',
    fix: 'شەش حەرەکە بژمێرە و لە هەموو شوێنێکی ئاوادا هەمان درێژی بپارێزە.',
    shortFix: 'مەددی لازم لە شەش حەرەکە کەمتر بوو؛ دەنگەکە تا شەش بخایەنە.',
    longFix: 'مەدەکە لە شەش حەرەکە زیاتر چوو؛ شەش حەرەکە بەسە.',
  ),
  'maddArid': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی عارض',
    labelAr: 'المد العارض للسكون',
    minHarakat: 2,
    maxHarakat: 6,
    penalty: 2,
    why: 'کاتێک لەسەر کۆتایی وشە دەوەستیت مەدەکە دەتوانێت ٢، ٤ یان ٦ حەرەکە بێت.',
    fix: 'یەکێک لەو سێ ڕێژەیە هەڵبژێرە و لە هەموو وەستانەکاندا هەمانی بەکاربهێنە.',
    shortFix: 'لە کاتی وەستان مەدەکە لە دوو حەرەکە کەمتر بوو.',
    longFix: 'مەدەکە لە شەش حەرەکە زیاتر چوو.',
  ),
  'maddLin': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 16,
    labelKu: 'مەددی لین',
    labelAr: 'مد اللين',
    minHarakat: 2,
    maxHarakat: 6,
    penalty: 2,
    why: 'واو یان یای ساکن دوای فەتحە، لە کاتی وەستاندا: ٢، ٤ یان ٦ حەرەکە.',
    fix: 'بە نەرمی و بێ توندی بیخوێنەوە و ڕێژەی هەڵبژێردراو بپارێزە.',
    shortFix: 'مەددی لین زۆر کورت بوو.',
    longFix: 'مەددی لین زۆر درێژ بوو.',
  ),
  'maddOther': TeacherRule(
    module: TeacherModule.madd,
    lessonId: 15,
    labelKu: 'مەد',
    labelAr: 'المد',
    minHarakat: 2,
    maxHarakat: 6,
    penalty: 2,
    why: 'درێژی ئەم مەدە لەگەڵ حوکمەکەی ناگونجێت.',
    fix: 'دووبارە گوێ لە مامۆستا بگرە و لەگەڵی بیخوێنەوە.',
    shortFix: 'مەدەکە کورتە.',
    longFix: 'مەدەکە درێژە.',
  ),

  // ------------------------------ Module 3: noon / tanween / meem
  'izhar': TeacherRule(
    module: TeacherModule.nunMim,
    lessonId: 3,
    labelKu: 'ئیزهار',
    labelAr: 'الإظهار',
    penalty: 3,
    why: 'دوای پیتی قورگ، نوون یان تەنوین دەبێت ڕوون و بێ غوننە بخوێنرێتەوە.',
    fix: 'نوونەکە لە مەخرەجی خۆیەوە ڕوون بڵێ، بێ ئەوەی لە لووتەوە بیکێشیت و بێ ئەوەی بچێتە ناو پیتی دواتر.',
  ),
  'idgham': TeacherRule(
    module: TeacherModule.nunMim,
    lessonId: 2,
    labelKu: 'ئیدغام',
    labelAr: 'الإدغام',
    penalty: 4,
    why: 'لە پیتەکانی «يرملون»، نوون یان تەنوین دەچێتە ناو پیتی دواتر و دەبنە یەک پیتی شەددار.',
    fix: 'لە «ینمو» غوننە بکە (دوو حەرەکە)، لە «ل» و «ر» غوننە مەکە.',
    shortFix: 'غوننەی ئیدغامەکە کورت بوو؛ دوو حەرەکە بیخایەنە.',
    longFix: 'ئەگەر پیتەکە «ل» یان «ر»ە غوننە نابێت؛ ئەگەر «ی ن م و»ە غوننە تەنها دوو حەرەکەیە.',
  ),
  'iqlab': TeacherRule(
    module: TeacherModule.nunMim,
    lessonId: 4,
    labelKu: 'ئیقلاب',
    labelAr: 'الإقلاب',
    minHarakat: 2,
    maxHarakat: 2,
    penalty: 4,
    why: 'دوای پیتی «ب»، نوون یان تەنوین دەگۆڕێت بە میمێکی شاراوە بە غوننە.',
    fix: 'لێوەکانت بە نەرمی لەسەر یەک دابنێ، میمەکە بە غوننەوە دوو حەرەکە بخایەنە و ئینجا «ب» بڵێ.',
    shortFix: 'غوننەی ئیقلاب کورت بوو؛ دوو حەرەکە بیخایەنە.',
  ),
  'ikhfa': TeacherRule(
    module: TeacherModule.nunMim,
    lessonId: 5,
    labelKu: 'ئیخفا',
    labelAr: 'الإخفاء',
    minHarakat: 2,
    maxHarakat: 2,
    penalty: 4,
    why: 'نوونەکە نە ڕوون دەخوێنرێتەوە نە دەچێتە ناو پیتەکە، بەڵکو بە غوننەوە دەشاردرێتەوە.',
    fix: 'زمانت لە شوێنی نوون جیا بکەوە و لە پیتی دواتر نزیکی بکەرەوە، دواتر دوو حەرەکە غوننە بکە.',
    shortFix: 'غوننەی ئیخفا کورت بوو؛ دوو حەرەکە بیخایەنە.',
    longFix: 'ئیخفا لێرە لە غوننەی دوو حەرەکە درێژتر نابێت.',
  ),
  'tanween': TeacherRule(
    module: TeacherModule.nunMim,
    lessonId: 3,
    labelKu: 'تەنوین',
    labelAr: 'التنوين',
    penalty: 3,
    why: 'تەنوین نوونێکی ساکنە لە کۆتایی وشە و حوکمی نوونی ساکنی هەیە.',
    fix: 'سەیری پیتی دوای تەنوین بکە: قورگ = ئیزهار، يرملون = ئیدغام، ب = ئیقلاب، ئەوانی تر = ئیخفا.',
  ),

  // ------------------------------ Module 2: sifat
  'ghunna': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 22,
    labelKu: 'غوننە',
    labelAr: 'الغنة',
    minHarakat: 2,
    maxHarakat: 2,
    penalty: 4,
    why: 'لە نوون و میمی شەددار غوننە (دەنگی لووتی) دەبێت دوو حەرەکە بخایەنێت.',
    fix: 'دەنگەکە لە لووتەوە بەرز بکەرەوە و بە قەد دوو حەرەکە ڕایبگرە.',
    shortFix: 'غوننەکە کورت بوو؛ با کەمێک درێژتر بیکەین بۆ دوو حەرەکە.',
    longFix: 'غوننەکە لە دوو حەرەکە زیاتر چوو.',
  ),
  'qalqala': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 22,
    labelKu: 'قەڵقەلە',
    labelAr: 'القلقلة',
    penalty: 2,
    why: 'پیتەکانی «قطب جد» کاتێک ساکن دەبن، دەنگێکی لەرەیی (ڕەنگدانەوە) دەدەن.',
    fix: 'ساکنەکە بە توندی دابخە و دواتر بە کەمێک ڕەنگدانەوە دەنگەکەی بەرەڵا بکە.',
    shortFix: 'قەڵقەلەکە نەبیسترا؛ لەرینەوەی بچووک بخەرە دوای ساکنەکە.',
    longFix: 'قەڵقەلەکە زۆر بوو؛ تەنها لەرینەوەیەکی سووک بەسە.',
  ),
  'shadda': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 22,
    labelKu: 'شەدە',
    labelAr: 'التشديد',
    penalty: 5,
    why: 'پیتی شەددار دوو پیتە: یەکەمیان ساکن و دووەمیان بزوێن.',
    fix: 'پیتەکە بە هێز دووجار بڵێ: لەسەر یەکەم بوەستە و لەسەر دووەم بجووڵێ.',
    shortFix: 'شەدەکە کەم بوو؛ پیتەکە دووجار بدەرێ.',
  ),
  'tafkhim': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 21,
    labelKu: 'قورس و تەنک',
    labelAr: 'التفخيم والترقيق',
    penalty: 3,
    why: 'پیتەکانی «خص ضغط قظ» هەمیشە قورس دەخوێنرێن و پیتە تەنکەکان تەنک.',
    fix: 'بۆ پیتی قورس پشتی زمانت بەرز بکەرەوە بۆ سەرەوە و دەنگەکە پڕ و گەورە بکە.',
    shortFix: 'ئەم پیتە قورسە بەڵام تەنک خوێندرایەوە.',
    longFix: 'ئەم پیتە تەنکە بەڵام قورس خوێندرایەوە.',
  ),
  'raa': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 7,
    labelKu: 'حوکمی ڕاء',
    labelAr: 'أحكام الراء',
    penalty: 3,
    why: 'ڕاء بەپێی حەرەکەی خۆی و ئەوەی دەوروبەری قورس یان تەنک دەبێت.',
    fix: 'سەیری حەرەکەی ڕاء بکە: فەتحە/زەمە زۆرجار قورس و کەسرە تەنک (چەند حاڵەتی تایبەتیش هەیە، وانەی ٧ ببینەوە).',
  ),
  'lamJalala': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 12,
    labelKu: 'لامی «الله»',
    labelAr: 'لام الجلالة',
    penalty: 3,
    why: 'لامی «الله» دوای فەتحە یان زەمە قورسە و دوای کەسرە تەنکە.',
    fix: 'سەیری ئەو پیتە بکە کە پێش «الله» دێت و لەسەر ئەو بنەمایە لامەکە بگۆڕە.',
  ),
  'lamTarif': TeacherRule(
    module: TeacherModule.sifat,
    lessonId: 11,
    labelKu: 'لامی تەعریف',
    labelAr: 'لام التعريف',
    penalty: 3,
    why: 'لامی «ال» لەگەڵ پیتی شەمسی ئیدغام دەکرێت و لەگەڵ پیتی قەمەری ڕوون دەخوێنرێتەوە.',
    fix: 'ئەگەر پیتی دوای لام شەمسییە لام مەخوێنەوە و پیتەکە شەددار بکە.',
  ),

  // ------------------------------ Writing / stopping rules
  'waqf': TeacherRule(
    module: TeacherModule.makharij,
    lessonId: 23,
    labelKu: 'وەستان',
    labelAr: 'الوقف',
    penalty: 2,
    why: 'لە وەستاندا حەرەکە لادەبرێت و کۆتایی وشە ساکن دەخوێنرێتەوە.',
    fix: 'لە وەستاندا: حەرەکە و تەنوینی زەمە/کەسرە لادەبرێت و پیتەکە ساکن دەبێت؛ تەنوینی فەتحە دەبێتە ئەلیفی درێژ (مەدی عیوەز، دوو حەرەکە)؛ تای گرد (ة) دەبێتە «هـ».',
  ),
  'hamzaWasl': TeacherRule(
    module: TeacherModule.makharij,
    lessonId: 13,
    labelKu: 'هەمزەی وەسڵ',
    labelAr: 'همزة الوصل',
    penalty: 2,
    why: 'هەمزەی وەسڵ تەنها لە سەرەتای خوێندنەوە دەخوێنرێت و لە ناوەڕاستدا دەکەوێت.',
    fix: 'ئەگەر لە ناوەڕاستی ئایەت پێش ئەو وشەیە هاتی، بێ هەمزە بیخوێنەوە.',
  ),

  // ------------------------------ Letter / vowel mistakes (lahn jali)
  'other': TeacherRule(
    module: TeacherModule.makharij,
    lessonId: 24,
    labelKu: 'هەڵەی خوێندنەوە',
    labelAr: 'اللحن',
    alwaysJali: true,
    why: 'وشەکە وەک خۆی نەخوێندرایەوە؛ ڕەنگە پیتێک یان حەرەکەیەک گۆڕدرابێت و ئەمە دەتوانێت واتا بگۆڕێت.',
    fix: 'گوێ لە خوێندنەوەی ڕاست بگرە و وشەکە دووبارە بکەرەوە.',
  ),
};

// ---------------------------------------------------------------
//  3. Teacher feedback
// ---------------------------------------------------------------

class TeacherFeedback {
  final ErrSeverity severity;
  final TeacherModule module;
  final String title; // short label, e.g. «مەددی متصل (کورتە)»
  final String message; // the full teacher message (Kurdish)
  final String tip; // one short sentence for the coach panel
  final int lessonId;
  final int penalty;
  final bool mustRepeat; // true for every major error

  const TeacherFeedback({
    required this.severity,
    required this.module,
    required this.title,
    required this.message,
    required this.tip,
    required this.lessonId,
    required this.penalty,
    required this.mustRepeat,
  });

}

const List<String> _kMinorOpeners = <String>[
  'ماشاءاللە، خوێندنەوەت خۆشە، تەنها وردەکارییەکی بچووک ماوە.',
  'زۆر باشە، بەردەوام بە؛ با ئەم شوێنە کەمێک جوانتر بکەین.',
  'بارەکاللا لێت، دەنگت ڕێکە و تەنها یەک تێبینیم هەیە.',
];

const List<String> _kMajorOpeners = <String>[
  'خوێندنەوەت خۆشە، بەڵام لێرەدا با پێکەوە ڕاستی بکەینەوە.',
  'دڵت پێ خۆش بێت، هەموومان فێر دەبین؛ ئەم وشەیە با دووبارە بیخوێنینەوە.',
  'ماندوو مەبە، تەنها ئەم شوێنە ماوە؛ با بە ئارامی دووبارەی بکەینەوە.',
];

class TajweedTeacher {
  TajweedTeacher._();

  /// [kind] = TajweedKind.name, [dir] = TajweedDir.name (from TajweedVerdict).
  /// [attempt] rotates the opening sentence, so the teacher does not repeat
  /// himself. [escalate] makes a normally minor slip a major one.
  static TeacherFeedback feedback({
    required String kind,
    String dir = 'unknown',
    String word = '',
    int attempt = 0,
    bool escalate = false,
    bool forceMinor = false, // the cause is uncertain: never call it major
  }) {
    final r = kTeacherRules[kind] ?? kTeacherRules['other']!;
    final d = _parseErrDir(dir);
    final jali = escalate || (r.alwaysJali && !forceMinor);
    final severity = jali ? ErrSeverity.jali : ErrSeverity.khafi;

    final fixText = d == ErrDir.tooShort && r.shortFix.isNotEmpty
        ? r.shortFix
        : (d == ErrDir.tooLong && r.longFix.isNotEmpty ? r.longFix : r.fix);

    final dirTag = d == ErrDir.tooShort
        ? ' (کورتە)'
        : (d == ErrDir.tooLong ? ' (زۆر درێژە)' : '');

    final openers = jali ? _kMajorOpeners : _kMinorOpeners;
    final sb = StringBuffer()
      ..write(openers[attempt.abs() % openers.length])
      ..write('\n');
    if (word.isNotEmpty) sb.write('وشە: «$word»\n');
    sb
      ..write(r.why)
      ..write('\n')
      ..write(fixText);
    if (jali) sb.write('\nتکایە جارێکی تر بیخوێنەوە.');
    sb.write('\n(وانەی ${r.lessonId})');

    return TeacherFeedback(
      severity: severity,
      module: r.module,
      title: '${r.labelKu}$dirTag',
      message: sb.toString(),
      tip: fixText,
      lessonId: r.lessonId,
      penalty: jali ? kJaliPenalty : r.penalty,
      mustRepeat: jali,
    );
  }

}

// ---------------------------------------------------------------
//  5. Scoring of one recitation (an ayah, a page, a session)
// ---------------------------------------------------------------

class RecitationScorer {
  final List<TeacherFeedback> items = <TeacherFeedback>[];

  void add(TeacherFeedback f) => items.add(f);
  void clear() => items.clear();

  int get majorCount =>
      items.where((f) => f.severity == ErrSeverity.jali).length;
  int get minorCount =>
      items.where((f) => f.severity == ErrSeverity.khafi).length;

  int get score {
    var s = kStartScore;
    for (final f in items) {
      s -= f.penalty;
    }
    return s < 0 ? 0 : s;
  }

  /// Any major error means: repeat before moving on.
  bool get mustRepeat => items.any((f) => f.mustRepeat);

  /// Points lost per module (shows the reader what to study).
  Map<TeacherModule, int> get lossByModule {
    final m = <TeacherModule, int>{};
    for (final f in items) {
      m[f.module] = (m[f.module] ?? 0) + f.penalty;
    }
    return m;
  }

  /// The module that cost most points, null when the reading was clean.
  TeacherModule? get weakestModule {
    TeacherModule? best;
    var bestLoss = 0;
    lossByModule.forEach((k, v) {
      if (v > bestLoss) {
        bestLoss = v;
        best = k;
      }
    });
    return best;
  }

  String get summaryKu {
    if (items.isEmpty) {
      return 'ماشاءاللە! خوێندنەوەکەت بێ هەڵە بوو. خوا بەرەکەتی بخاتە سەر.';
    }
    final sb = StringBuffer('نمرە: $score / $kStartScore');
    if (majorCount > 0) {
      sb.write('\n$majorCount هەڵەی سوور؛ پێویستە دووبارە بکرێتەوە.');
    }
    if (minorCount > 0) {
      sb.write('\n$minorCount تێبینیی زەرد؛ بۆ جوانتر کردنی تەجوید.');
    }
    final w = weakestModule;
    if (w != null) {
      sb.write('\nپێشنیار: وانەکانی «${w.titleKu}» دووبارە بکەرەوە.');
    }
    return sb.toString();
  }
}

// ---------------------------------------------------------------
//  Bismillah outline (vector data of the home banner calligraphy)
// ---------------------------------------------------------------
const double _kBismillahW = 2128;
const double _kBismillahH = 404;
const String _kBismillahPath =
    'M1312 52Q1312 56 1312 64Q1313 72 1314 84Q1314 95 1316 109Q1316 121 1317 134Q1317 136 1318 138'
    'Q1318 153 1320 169Q1320 185 1322 200Q1322 204 1322 207Q1323 219 1324 230Q1325 243 1326 255'
    'Q1326 267 1327 275V276Q1327 284 1327 288Q1327 298 1326 305Q1326 312 1326 316Q1325 322 1325 325'
    'Q1325 328 1326 328Q1326 328 1328 326Q1329 324 1331 318Q1332 317 1333 315Q1333 314 1334 312'
    'Q1336 308 1338 301Q1339 294 1340 283Q1342 272 1342 257Q1342 254 1342 248V247Q1341 244 1341 241'
    'Q1341 236 1340 230Q1340 220 1339 207Q1338 198 1338 188L1338 182Q1336 169 1336 157V154'
    'Q1334 140 1333 127Q1332 114 1332 103Q1330 91 1330 82V81Q1330 73 1329 68Q1329 62 1329 62'
    'Q1329 60 1329 59Q1330 59 1330 60Q1339 70 1342 70Q1344 70 1342 62Q1342 61 1342 60Q1341 58 1340 55'
    'Q1339 54 1339 54Q1338 50 1336 44Q1334 41 1333 37Q1332 34 1331 32Q1329 26 1326 20Q1326 18 1325 16'
    'Q1324 12 1322 10Q1321 5 1320 4Q1319 1 1318 1Q1318 1 1316 4Q1316 4 1316 5Q1315 6 1314 8'
    'Q1313 12 1312 16L1311 17Q1310 21 1309 24Q1308 28 1308 28Q1308 30 1309 32L1310 32Q1310 34 1311 37'
    'Q1312 39 1312 43Q1312 46 1312 52ZM1053 48Q1053 51 1053 59Q1054 66 1054 76Q1055 87 1056 99'
    'Q1057 110 1058 122Q1058 124 1058 126Q1060 140 1060 154Q1062 169 1062 182Q1063 186 1063 189'
    'Q1064 200 1064 209Q1065 220 1066 229Q1066 230 1066 232Q1067 243 1068 251Q1068 258 1068 262'
    'Q1068 271 1068 278L1066 288Q1066 293 1066 296Q1066 299 1066 299Q1067 299 1069 297Q1070 295 1072 290'
    'Q1072 289 1074 286Q1074 286 1075 285Q1076 281 1078 274Q1080 268 1081 258Q1083 248 1083 234'
    'Q1083 232 1082 227Q1082 226 1082 225V222Q1082 216 1081 209Q1081 200 1080 189L1079 173L1078 165'
    'L1077 148L1076 140Q1075 128 1074 116Q1073 104 1072 94Q1072 83 1071 75Q1070 67 1070 62'
    'Q1070 57 1070 56Q1070 54 1070 54Q1070 54 1071 54Q1080 64 1082 64Q1085 64 1083 56Q1082 56 1082 54'
    'Q1082 53 1080 50Q1079 46 1076 40Q1075 37 1074 33Q1073 31 1072 29Q1070 23 1068 18Q1066 16 1066 14'
    'Q1064 12 1063 9Q1062 4 1061 3Q1060 1 1059 1Q1058 1 1057 3Q1057 4 1056 4Q1056 6 1055 7'
    'Q1054 11 1052 14Q1051 18 1050 22Q1048 25 1048 26Q1049 27 1050 28Q1050 29 1050 30Q1051 32 1052 34'
    'Q1052 36 1052 39Q1053 42 1053 48ZM804 220Q806 224 806 225Q805 226 801 226Q799 226 796 226'
    'Q793 225 789 223Q785 221 780 218Q776 214 771 208Q768 205 769 204Q770 203 774 204Q779 205 784 206'
    'Q788 208 792 210Q796 213 799 215Q802 218 804 220ZM542 52Q542 56 543 64Q543 72 544 84L546 109'
    'Q546 121 548 134Q548 136 548 138Q549 153 550 169Q551 185 552 200L552 206Q554 218 554 230'
    'Q555 243 556 255Q556 267 557 275V276Q557 284 557 288Q557 298 557 305Q556 312 556 316Q555 322 555 325'
    'Q555 328 556 328Q557 328 558 326Q560 324 562 318Q562 317 563 315Q564 314 564 312Q566 308 568 301'
    'Q570 294 571 283Q572 272 572 257Q572 254 572 248V247Q572 240 571 230Q570 220 569 207Q568 198 568 188'
    'Q568 184 568 182Q567 169 566 157Q566 156 566 154Q565 140 564 127Q563 114 562 103Q561 91 560 82V81'
    'Q560 73 559 68Q559 62 559 62Q559 60 559 59Q560 59 560 60Q569 70 572 70Q575 70 572 62L572 60'
    'Q571 58 570 55Q570 54 570 54Q568 50 566 44L563 37Q562 34 562 32Q559 26 557 20L555 15Q554 12 553 10'
    'Q551 5 550 4Q549 1 548 1Q548 1 546 4Q546 4 546 5Q546 6 545 8Q544 12 542 16Q542 16 542 17'
    'Q540 20 539 24Q538 28 538 28L540 32Q540 32 540 32Q541 34 541 37Q542 39 542 43Q542 46 542 52Z'
    'M2064 335Q2064 335 2065 336Q2066 336 2069 338Q2072 340 2076 343Q2080 346 2082 347Q2083 348 2083 348'
    'Q2085 349 2086 350Q2087 351 2088 351Q2089 352 2090 350Q2091 348 2093 345Q2095 342 2096 338'
    'Q2098 335 2099 332Q2100 330 2100 329Q2100 328 2099 327Q2097 326 2094 324L2093 322Q2091 321 2089 320'
    'Q2086 318 2084 316L2083 316Q2080 314 2078 313Q2076 312 2076 312Q2075 312 2074 314L2064 333'
    'Q2064 335 2064 335ZM606 241Q606 241 607 242Q608 242 611 244Q614 246 616 248Q617 249 618 249'
    'Q621 251 624 253L625 254Q627 256 628 256Q629 257 630 257Q631 258 632 256Q633 254 635 251'
    'Q637 248 638 244Q640 241 641 238Q642 236 642 235Q642 234 640 233Q639 232 636 230Q636 229 636 229'
    'Q634 227 631 226Q628 224 626 222Q626 222 625 222Q622 220 620 219Q618 218 618 218Q617 218 616 220'
    'L606 240Q605 241 606 241ZM2036 390Q2036 391 2034 393Q2034 395 2033 398Q2032 400 2031 404'
    'Q2034 402 2042 399Q2050 396 2059 392Q2060 392 2060 392Q2070 388 2081 384Q2092 380 2101 377'
    'Q2110 374 2115 372L2116 371Q2119 370 2121 369Q2123 368 2123 368Q2124 368 2125 366Q2126 364 2128 360'
    'Q2128 358 2128 358Q2128 357 2125 358Q2124 358 2119 360Q2118 360 2118 361Q2115 362 2111 363'
    'Q2108 364 2103 366Q2100 367 2098 368Q2092 370 2085 372Q2075 376 2065 380Q2057 382 2050 385'
    'Q2049 385 2048 386Q2040 389 2036 390ZM1984 134Q1984 131 1980 129Q1976 127 1970 126Q1964 125 1957 125'
    'Q1949 124 1942 124Q1934 124 1929 125Q1924 125 1920 126Q1918 127 1916 129Q1914 130 1912 133L1904 147'
    'Q1902 150 1902 151Q1902 152 1904 152Q1906 152 1910 152Q1914 152 1922 152Q1935 152 1942 152'
    'Q1950 153 1953 154Q1957 154 1958 156Q1959 156 1958 158Q1956 159 1952 161Q1949 164 1944 166'
    'Q1942 167 1940 168L1934 171Q1929 174 1924 177Q1919 180 1915 182Q1910 184 1908 186Q1906 188 1905 189'
    'Q1904 190 1904 190Q1904 190 1905 190Q1907 190 1910 188L1917 187Q1921 186 1925 184Q1928 184 1932 182'
    'Q1933 182 1934 182L1942 179Q1946 178 1949 176Q1952 175 1953 174Q1958 170 1964 164Q1970 158 1974 152'
    'Q1978 146 1981 140Q1984 136 1984 134ZM1392 378Q1391 379 1390 381Q1390 383 1389 386Q1388 388 1387 392'
    'Q1390 390 1398 387Q1406 384 1416 380Q1426 376 1437 372Q1448 368 1457 365Q1464 362 1470 360'
    'Q1471 359 1472 359Q1475 358 1477 357Q1478 356 1479 356Q1480 356 1481 354Q1482 352 1483 348'
    'Q1484 346 1484 346Q1483 345 1481 346Q1480 346 1474 348Q1471 350 1467 351Q1463 352 1459 354'
    'Q1456 355 1452 356Q1446 358 1441 360Q1431 364 1421 367Q1414 370 1407 373L1404 374Q1396 376 1392 378Z'
    'M1197 124Q1197 121 1196 119Q1196 117 1194 114V114Q1194 111 1192 109Q1191 106 1190 104'
    'Q1190 101 1189 98V98Q1189 96 1189 95Q1188 94 1188 94Q1188 94 1186 96Q1185 98 1184 100'
    'Q1184 102 1184 104Q1184 106 1185 109Q1186 112 1186 115Q1188 118 1189 122Q1191 124 1192 127'
    'Q1192 129 1190 130Q1188 131 1187 131Q1183 131 1180 128Q1177 124 1177 118Q1177 117 1176 113'
    'Q1176 109 1175 105Q1174 101 1173 98Q1172 96 1172 96Q1171 96 1170 97Q1170 98 1169 99'
    'Q1168 100 1168 102Q1168 103 1168 104Q1168 105 1168 108L1169 109Q1169 111 1169 112Q1170 113 1170 114'
    'Q1170 116 1170 118Q1171 120 1171 122Q1171 125 1170 127Q1169 129 1168 131Q1166 132 1164 134'
    'Q1162 134 1160 134Q1158 134 1157 133Q1156 132 1155 130Q1154 128 1153 126Q1153 123 1153 121'
    'Q1153 120 1153 118Q1153 118 1153 118Q1154 118 1154 116Q1154 116 1154 114Q1154 112 1154 109'
    'Q1154 106 1154 103Q1154 101 1152 101Q1152 101 1150 102Q1149 103 1148 105Q1146 106 1145 108'
    'Q1144 110 1144 113Q1144 114 1144 115Q1145 116 1146 116Q1147 116 1147 116H1148Q1148 117 1148 118V130'
    'Q1148 139 1151 143Q1155 147 1158 147Q1162 147 1165 145Q1168 144 1169 141Q1171 138 1172 136'
    'Q1173 134 1173 132Q1174 133 1175 135Q1176 137 1177 139Q1178 141 1180 142Q1182 144 1186 144'
    'Q1188 144 1191 141Q1193 139 1194 136Q1196 132 1196 129Q1197 126 1197 124ZM861 208Q860 208 859 210'
    'Q858 212 858 215Q856 218 856 222Q859 220 867 216Q875 213 884 209Q895 205 906 202Q916 198 926 194'
    'Q934 191 940 189L940 188Q944 187 946 186Q947 186 948 185Q948 185 949 183Q950 181 952 177'
    'Q953 175 952 175Q952 175 949 175Q948 176 943 178Q942 178 942 178Q939 179 936 180L928 183L921 186'
    'Q916 188 910 190Q900 193 890 197Q882 200 876 202Q874 202 872 203Q865 206 861 208ZM1024 378'
    'Q1024 378 1023 380Q1022 382 1022 384Q1020 388 1020 391Q1023 389 1031 386Q1038 383 1047 379L1048 379'
    'Q1059 375 1070 371Q1080 367 1090 364Q1098 361 1104 358L1104 358Q1108 357 1109 356Q1111 356 1112 355'
    'Q1112 354 1113 352L1116 347Q1117 345 1116 345Q1116 344 1113 345Q1112 346 1106 348Q1103 349 1100 350'
    'Q1096 352 1092 353Q1090 354 1087 354Q1081 357 1073 359Q1063 363 1054 366Q1044 370 1036 373'
    'Q1029 376 1024 378ZM942 248Q942 246 942 244Q941 242 940 240Q939 237 938 234Q937 232 936 229'
    'Q935 226 935 224V223Q934 221 934 220Q934 219 934 219Q933 220 932 222Q930 223 930 225Q929 228 929 230'
    'Q929 232 930 234Q931 237 932 240Q933 244 935 247Q936 250 938 252V252Q938 254 936 255Q934 256 932 256'
    'Q929 256 926 253Q923 249 923 244Q923 242 922 238Q921 234 920 230Q920 226 919 224Q918 221 917 221'
    'Q916 221 916 222Q915 223 915 224L914 227Q913 228 913 229Q913 230 914 232L914 234Q914 236 915 238V238'
    'L916 243Q916 245 916 247Q916 250 916 252Q914 254 913 256Q911 258 910 259Q908 260 906 260'
    'Q904 260 902 258Q901 257 900 255Q900 253 899 251Q898 248 898 246Q898 245 899 244V243Q899 242 899 242'
    'Q899 240 900 239Q900 238 900 234Q900 231 900 228Q899 226 898 226Q897 226 896 227Q894 228 893 230'
    'Q891 232 890 233Q890 236 890 238Q890 240 890 240Q890 241 891 241Q892 241 892 241H893Q893 242 893 243'
    'V255Q893 264 897 268Q900 272 904 272Q908 272 910 270Q913 268 915 266Q916 264 918 261Q918 258 919 257'
    'Q919 258 920 260Q921 262 922 264Q924 266 926 268Q928 269 931 269Q934 269 936 266Q938 264 940 260'
    'Q941 258 942 254Q942 251 942 248ZM912 9Q912 7 909 5Q906 3 900 2Q895 2 888 1Q882 1 876 1Q869 1 864 1'
    'Q860 2 856 2Q854 3 852 5Q850 6 849 8L842 21Q840 23 840 24Q840 25 842 25Q844 25 848 25Q852 24 858 24'
    'Q869 24 876 25Q882 26 885 26Q889 27 890 28Q890 29 889 30Q888 31 884 33Q881 35 877 37Q876 38 874 39'
    'Q872 40 868 42Q864 44 860 47Q855 49 852 51Q848 53 846 55Q842 58 842 58Q842 58 843 58Q844 58 848 57'
    'Q850 56 853 56Q857 54 861 54Q864 52 867 52L868 51Q872 50 876 49Q879 48 881 46Q884 46 885 45'
    'Q890 41 895 36Q900 30 904 25Q908 20 910 15Q912 11 912 9ZM602 189Q602 190 601 192Q600 194 599 197'
    'Q598 200 597 204Q600 202 608 199Q616 196 626 192Q636 188 648 183L671 174L677 172Q686 169 694 166'
    'Q705 162 713 159Q713 159 714 159Q714 159 714 159Q722 156 727 154Q730 153 731 152Q733 151 733 151'
    'Q734 150 735 148Q736 146 738 142Q739 140 738 139Q738 139 735 140Q735 140 734 140Q732 141 729 142'
    'Q726 143 724 144Q720 145 715 147Q714 148 712 148Q706 151 697 154Q687 158 676 162Q671 163 666 165'
    'Q660 168 653 170Q651 171 649 172Q640 174 632 178Q629 179 626 180Q620 182 614 184Q607 187 602 189Z'
    'M658 148Q663 138 664 127Q666 110 663 97Q661 85 656 76Q652 68 646 62Q641 57 637 54L635 53'
    'Q635 53 634 54L629 63Q628 65 628 65Q628 66 630 67Q632 70 638 74Q643 80 648 88Q653 96 656 108'
    'Q660 119 658 134Q657 138 656 142Q655 144 655 147Q654 149 654 151Q654 153 654 153Q655 154 656 153'
    'Q657 152 658 148ZM670 383Q669 383 667 385Q666 387 665 390Q664 392 662 396Q666 394 674 392'
    'Q682 390 693 388Q703 386 715 384Q726 382 735 380Q744 378 749 377Q750 377 752 376Q755 376 756 376'
    'Q758 375 758 374Q760 374 761 372Q762 371 764 368Q766 366 765 365Q765 365 762 365L754 366'
    'Q752 367 748 368L740 369Q736 370 732 371Q726 372 720 373Q710 375 700 377Q692 378 685 380L682 380'
    'Q674 382 670 383ZM443 110Q443 108 442 104Q441 102 440 99Q440 98 440 98Q438 96 437 92L435 86'
    'Q434 83 434 80V79Q433 77 433 75Q433 74 432 74Q432 74 430 77Q428 79 428 82Q427 84 427 87'
    'Q427 89 428 92Q429 96 430 100Q432 104 434 108L437 114V114Q437 116 435 118Q432 120 431 120'
    'Q426 120 422 115Q419 111 419 104Q419 102 418 97Q417 92 416 88Q415 83 414 80Q413 76 412 76'
    'Q411 76 411 78Q410 79 409 80Q408 82 408 84Q408 85 408 86Q408 88 408 90Q408 92 409 93Q409 95 410 97'
    'Q410 97 410 98Q410 100 411 103Q411 106 411 108Q411 112 410 114Q409 117 407 119Q405 121 403 122'
    'Q400 123 398 123Q396 123 394 122Q393 120 392 118Q390 115 390 112Q390 110 390 108Q390 105 390 104V104'
    'Q390 102 390 101Q390 100 391 98Q391 96 391 93Q391 88 391 86Q390 83 388 83Q388 83 386 84'
    'Q384 85 383 87Q381 89 380 92Q378 94 378 97Q378 99 379 100Q380 100 381 101Q382 101 382 101L383 101'
    'Q383 102 383 103V118Q383 128 388 134Q392 138 396 138Q401 138 404 136Q408 134 410 131Q411 128 412 125'
    'Q414 122 414 120Q415 122 416 124Q417 126 418 129Q420 131 423 133Q425 134 429 134Q433 134 435 132'
    'Q438 128 440 125Q442 120 442 116Q443 112 443 110ZM337 273Q336 273 335 275Q334 278 334 280'
    'Q332 283 332 286Q335 284 343 281Q350 278 360 274Q360 274 361 274Q371 270 382 266Q392 262 402 259'
    'Q410 256 416 254Q416 254 417 253Q420 252 422 251Q424 251 424 250Q424 250 426 248Q426 246 428 242'
    'Q429 240 428 240Q428 240 426 240Q424 241 419 242L418 243Q415 244 412 245Q408 246 404 248'
    'Q401 249 398 250Q392 252 386 255Q376 258 366 262Q358 265 350 268Q350 268 348 268Q341 271 337 273Z'
    'M97 382Q96 383 95 385Q94 388 93 390Q92 393 91 397Q94 395 100 393Q106 390 114 387Q116 386 119 385'
    'Q124 383 130 381Q136 379 140 378Q143 376 146 376Q153 373 158 371Q163 369 164 368Q164 368 166 366'
    'Q167 364 168 360Q169 358 169 357Q168 357 166 358Q165 358 162 359Q161 360 160 360Q159 360 159 360'
    'Q154 362 148 364L134 368Q127 371 120 374Q118 374 116 375Q110 377 106 378Q100 380 97 382ZM224 368'
    'Q223 367 220 364Q220 364 220 363Q218 361 216 359Q213 356 211 355Q209 353 208 353Q208 352 206 354'
    'Q204 355 202 356Q199 358 196 360Q194 362 192 363Q191 364 190 364Q188 366 186 368Q184 370 184 370'
    'Q184 371 186 372L200 388Q202 390 202 389Q203 388 204 387Q205 387 206 386Q207 385 209 384L211 382'
    'Q214 380 217 378Q217 378 217 378Q220 376 222 374L238 390Q238 391 239 390Q240 390 244 387'
    'Q247 385 250 382Q251 382 251 382Q253 381 254 380Q256 378 258 377Q260 376 261 374Q262 374 262 374'
    'Q264 373 262 371Q261 369 258 366Q257 366 256 365Q255 363 253 362Q250 359 248 357Q246 355 246 354'
    'Q245 354 242 356Q240 357 237 360Q234 362 230 364Q227 366 224 368ZM1120 71Q1119 71 1118 74'
    'Q1116 76 1116 80Q1114 83 1113 87Q1117 85 1126 82Q1134 78 1145 74L1169 64L1195 55L1202 52'
    'Q1211 49 1220 46Q1232 41 1240 38H1241Q1242 38 1242 38Q1251 34 1256 32Q1259 30 1261 30'
    'Q1262 29 1263 29Q1264 28 1265 26L1268 19Q1269 16 1269 16Q1268 16 1265 17Q1265 17 1264 18L1258 19'
    'Q1256 20 1252 21Q1249 23 1244 24L1240 26Q1232 28 1223 32Q1212 36 1200 40Q1195 42 1190 44L1175 50'
    'Q1172 50 1170 51Q1160 55 1152 58Q1148 59 1145 61Q1138 63 1133 65Q1124 68 1120 71ZM998 286'
    'Q1006 276 1012 263Q1016 251 1018 239Q1020 227 1020 219Q1020 213 1019 200Q1019 196 1019 192'
    'Q1018 182 1017 168Q1016 151 1014 132L1012 98Q1011 91 1011 86Q1010 78 1010 71Q1009 60 1009 59'
    'Q1009 57 1009 56Q1009 56 1010 57Q1019 66 1022 66Q1024 67 1022 58Q1021 56 1018 48Q1016 43 1014 38'
    'L1011 31Q1008 22 1004 14Q1001 7 1000 4Q999 2 998 2Q997 2 996 4Q996 5 995 6Q995 7 994 9V9'
    'Q993 12 992 16Q991 17 990 18Q990 21 989 23Q988 27 988 28L990 32Q990 33 991 36Q992 38 992 41'
    'Q992 44 992 50Q992 57 993 72Q994 87 996 107Q996 118 997 131Q998 139 998 147Q1000 168 1002 187'
    'Q1003 206 1004 221Q1005 236 1005 242Q1005 255 997 263Q989 272 975 276Q961 281 948 287'
    'Q935 292 924 299Q912 306 902 313Q891 320 882 330Q880 334 876 338Q872 343 868 348Q864 354 859 359'
    'Q853 364 848 368Q842 373 835 375Q828 378 821 378Q816 378 812 376Q807 374 805 370Q802 366 800 362'
    'Q799 357 799 351Q799 342 802 332Q804 322 807 313Q810 304 813 296Q816 287 818 282Q820 277 818 277'
    'Q817 277 814 281Q812 286 808 293Q805 301 801 311Q797 320 794 332Q792 342 792 354Q792 364 795 373'
    'Q798 382 803 388Q808 394 815 398Q822 401 830 401Q838 401 843 399Q849 396 854 392Q860 387 865 381'
    'Q870 375 876 367Q882 360 890 352Q899 344 910 335Q914 331 923 327Q931 322 941 318Q950 314 959 309'
    'Q967 306 972 304L975 302Q989 297 998 286ZM195 257Q194 255 192 252Q191 250 190 248Q190 246 190 245'
    'Q190 242 192 238Q193 234 196 231L202 224Q205 220 208 218Q211 215 214 213Q217 212 219 212'
    'Q222 212 224 215Q225 218 227 223L232 233Q235 238 240 243Q245 248 252 251Q259 254 270 254'
    'Q281 254 293 251Q305 248 317 242Q330 237 343 231Q356 225 370 220Q384 215 398 212Q414 208 429 208'
    'Q434 208 439 209Q441 209 442 209Q445 210 448 210Q451 210 453 210Q454 210 456 210Q459 211 462 211'
    'Q464 211 465 210Q466 210 466 208L477 189Q479 186 478 186Q478 185 475 185Q474 185 470 184'
    'Q465 184 459 183Q453 182 447 181Q446 181 444 180Q443 180 442 180L428 178Q420 176 413 175'
    'Q405 174 400 172Q394 171 385 168Q376 166 367 163Q358 160 348 157L339 154Q335 152 332 151L324 149'
    'L320 147Q315 146 314 146Q311 146 305 146H304Q298 146 292 147Q287 147 282 148Q281 148 280 148'
    'Q274 148 273 148Q270 149 270 150Q269 150 267 153L258 171Q256 175 256 176Q256 178 261 178'
    'Q265 179 268 179H270Q273 179 276 179Q277 179 278 180Q281 180 285 180Q287 180 290 180Q294 180 299 181'
    'Q299 181 300 181H302Q303 181 304 181L305 180L306 179Q308 176 309 176Q310 176 312 176Q313 177 317 178'
    'Q318 178 319 179Q322 180 326 181Q331 183 338 184Q342 186 345 187L349 188L353 189Q356 190 360 191'
    'Q365 193 368 194L355 199Q348 202 342 204Q329 210 316 214Q303 219 292 222Q280 224 270 224'
    'Q261 224 255 221Q249 218 245 213Q241 208 238 203Q236 198 234 193Q232 188 230 185Q228 182 224 182'
    'Q219 182 212 186Q205 192 198 200Q192 209 186 221Q181 234 180 248Q180 251 180 255Q180 258 181 260'
    'Q182 264 183 266L184 269Q184 269 184 270Q184 272 185 273Q186 274 186 275Q186 276 186 276'
    'Q183 276 175 278Q167 280 156 286Q144 292 130 301Q115 310 98 325Q86 336 77 344Q69 351 62 356'
    'Q54 362 47 365Q39 368 29 368Q19 368 13 360Q8 353 8 341Q8 332 10 323Q12 313 15 303Q18 294 22 285'
    'Q24 277 26 272Q28 267 27 267Q25 266 23 271Q20 276 16 283Q13 291 9 300Q5 310 2 322Q0 333 0 344'
    'Q0 354 3 363Q6 372 12 378Q17 384 24 388Q30 391 38 391Q46 391 53 388Q61 385 69 378Q77 372 88 362'
    'Q99 353 115 340Q130 328 143 321Q156 314 165 310Q174 306 181 306Q188 304 192 304Q203 304 212 307'
    'Q222 308 232 314Q236 316 237 316Q238 316 239 314L242 294Q243 290 242 289Q241 287 237 285'
    'Q229 283 222 279Q215 275 210 272Q205 268 201 265Q198 262 197 260L196 260Q196 259 195 257ZM652 13'
    'Q652 14 650 16Q648 17 645 18Q642 20 638 20Q634 21 630 20Q634 16 639 13Q643 10 647 10Q649 10 651 11'
    'Q652 12 652 13ZM603 37Q606 37 608 36Q611 35 612 33Q614 32 615 30Q616 28 617 26Q618 28 619 29'
    'Q621 30 622 30Q621 33 621 35Q620 37 621 38Q621 38 622 36Q623 35 625 31Q633 31 640 30Q646 28 650 25'
    'Q654 22 656 18Q658 14 658 9Q658 4 656 2Q653 1 651 1Q648 1 644 2Q641 4 638 8Q635 10 632 14'
    'Q629 17 626 20Q624 19 622 17Q620 15 618 12Q617 10 616 7Q615 4 614 2Q614 2 613 2Q613 2 612 4'
    'Q610 8 610 9Q610 10 610 13Q611 16 613 20Q613 22 612 24Q610 25 605 25Q602 25 601 25Q600 24 598 24'
    'Q598 23 597 23Q596 22 595 22Q594 22 592 24Q590 25 587 28Q585 30 583 33Q582 36 582 39Q582 41 582 42'
    'Q582 42 584 40Q587 37 589 36Q592 34 594 34Q596 34 596 35Q597 35 598 36Q598 36 600 37Q600 37 603 37Z'
    'M1172 12Q1172 13 1170 15Q1168 16 1165 17Q1162 19 1158 20Q1154 20 1151 20Q1155 16 1159 13'
    'Q1163 10 1167 10Q1170 10 1171 10Q1172 11 1172 12ZM1124 36Q1127 36 1129 35Q1131 34 1133 32'
    'Q1134 31 1136 29Q1136 27 1137 25Q1138 27 1140 28Q1141 29 1142 30Q1142 33 1141 34Q1141 36 1141 37'
    'Q1142 37 1143 36Q1144 34 1146 30Q1154 30 1160 29Q1166 27 1170 24Q1174 21 1177 17Q1179 13 1179 8'
    'Q1179 4 1176 2Q1174 0 1171 0Q1168 0 1165 2Q1162 4 1158 7Q1155 10 1152 13Q1149 16 1147 19'
    'Q1144 18 1142 16Q1140 14 1138 12Q1137 9 1136 6Q1135 4 1134 2Q1134 1 1134 1Q1133 2 1132 4'
    'Q1130 8 1130 8Q1130 9 1131 12Q1132 15 1133 20Q1134 21 1132 23Q1130 24 1125 24Q1122 24 1121 24'
    'Q1120 24 1119 23Q1118 22 1118 22Q1117 22 1116 22Q1114 22 1112 23Q1110 24 1108 27Q1105 29 1104 32'
    'Q1102 35 1102 38Q1102 40 1102 41Q1102 41 1104 40Q1107 36 1110 35Q1112 34 1114 34Q1116 34 1117 34'
    'Q1117 34 1118 35Q1119 36 1120 36Q1121 36 1124 36ZM1438 26Q1438 26 1436 28Q1434 29 1430 30'
    'Q1428 32 1424 32Q1420 33 1416 32Q1420 29 1424 26Q1429 22 1433 22Q1435 22 1436 23Q1438 24 1438 26Z'
    'M1389 49Q1392 49 1394 48Q1397 47 1398 46Q1400 44 1401 42Q1402 40 1403 38Q1404 40 1405 41'
    'Q1407 42 1408 42Q1407 46 1407 48Q1406 49 1407 50Q1407 50 1408 49Q1409 47 1411 44Q1419 44 1425 42'
    'Q1432 40 1436 37Q1440 34 1442 30Q1444 26 1444 21Q1444 17 1442 15Q1439 13 1436 13Q1434 13 1430 15'
    'Q1427 17 1424 20Q1421 22 1418 26Q1415 29 1412 32Q1409 31 1407 29Q1405 27 1404 24Q1402 22 1402 19'
    'Q1401 16 1400 14Q1400 14 1399 14Q1398 14 1398 16Q1396 20 1396 22Q1396 22 1396 25Q1397 28 1399 32'
    'Q1399 34 1398 36Q1396 37 1391 37Q1388 37 1387 37Q1385 36 1384 36Q1384 36 1383 35Q1382 34 1381 34'
    'Q1380 34 1378 36Q1375 37 1373 40Q1371 42 1369 45Q1368 48 1368 51Q1368 54 1368 54Q1368 54 1370 53'
    'Q1372 50 1375 48Q1377 47 1380 47Q1382 47 1382 47Q1383 48 1384 48Q1384 48 1385 49Q1386 49 1389 49Z'
    'M1256 132Q1260 124 1260 114Q1262 102 1260 93Q1257 84 1253 77Q1249 70 1245 65Q1240 60 1236 58'
    'Q1236 57 1235 57Q1235 57 1234 58L1230 66Q1229 68 1229 68Q1229 68 1230 70Q1232 71 1234 73'
    'Q1237 76 1240 79Q1243 82 1246 86Q1248 91 1250 96Q1253 101 1254 107Q1255 113 1255 120'
    'Q1254 124 1254 127Q1253 129 1252 131Q1252 134 1252 135Q1252 136 1252 137Q1252 138 1253 136'
    'Q1254 136 1256 132ZM754 16Q754 14 753 11Q752 8 751 6Q750 4 747 2Q745 1 741 1Q736 1 733 3Q730 5 728 8'
    'Q726 10 724 14Q723 17 722 20Q721 25 722 25Q722 26 726 23Q728 22 730 21Q733 20 736 21Q738 21 740 23'
    'Q742 25 742 30Q742 33 740 38Q737 43 733 48Q729 53 725 58Q720 62 717 66Q714 69 713 71Q712 72 712 73'
    'Q712 73 714 72Q716 71 719 68Q727 63 733 56Q740 50 744 42Q748 36 751 29Q754 22 754 16ZM150 204'
    'Q150 206 150 206Q150 207 148 207Q146 206 144 206Q142 206 140 205Q138 205 137 204Q135 204 134 204'
    'Q134 202 136 200Q138 199 139 198Q140 198 142 198Q143 199 145 200Q146 200 148 202Q149 203 150 204Z'
    'M125 203Q124 207 124 212Q123 218 122 222Q121 224 120 226Q119 229 116 234Q114 238 108 244'
    'Q104 251 96 260Q84 272 72 282Q60 292 49 303Q46 305 45 307Q44 308 44 308Q44 309 45 308Q47 308 50 306'
    'Q52 305 55 303Q58 301 62 298Q66 296 70 294Q74 291 77 289Q80 287 83 285Q85 284 86 284Q86 283 91 280'
    'Q96 276 102 269Q108 263 114 254Q120 246 124 236Q124 234 125 231Q126 228 126 224Q127 221 127 218'
    'Q128 214 128 213Q130 214 132 215Q136 217 139 218Q143 219 146 219Q150 219 152 218Q153 218 154 216'
    'Q154 215 155 213Q156 210 156 208Q156 206 156 204Q155 200 153 196Q151 192 148 189Q145 187 142 186'
    'Q139 185 136 186Q135 186 133 188Q132 190 131 192Q130 195 129 197Q128 200 128 201Q128 201 127 201'
    'Q125 201 125 203ZM239 6Q238 6 238 8Q236 9 236 11Q234 12 234 14Q233 16 233 16Q233 17 234 18'
    'Q235 19 236 20Q237 22 239 22Q240 23 241 23Q242 23 242 23Q243 23 243 22Q243 22 244 22Q244 22 245 22'
    'Q245 22 246 24Q248 26 249 29Q250 32 251 36Q253 40 254 44Q255 48 256 51Q256 54 256 55Q256 57 257 57'
    'Q258 57 260 54Q260 54 261 51Q262 48 263 42Q264 35 266 30Q267 24 268 20Q269 16 270 14Q272 12 273 12'
    'Q274 12 275 13Q276 14 276 15Q277 16 278 16Q278 17 279 17Q280 17 280 16Q281 15 282 14Q282 13 282 12'
    'Q282 10 282 10Q282 10 282 8Q281 6 280 5Q279 4 278 3Q276 2 275 2Q274 2 273 2Q272 3 271 4Q270 5 268 7'
    'Q266 9 266 12Q264 15 264 19Q263 23 262 27Q261 32 261 36Q260 39 260 41Q259 43 259 43Q258 43 258 41'
    'Q257 35 255 29Q253 23 251 18Q248 13 245 10Q242 6 239 6ZM14 132Q14 132 12 134Q11 136 10 138'
    'Q8 140 7 142Q6 144 6 145Q6 146 8 148Q8 150 10 151Q12 153 14 154Q16 155 17 155Q19 155 20 155'
    'Q20 154 20 154Q20 154 20 153Q21 153 22 153Q23 153 24 156Q26 159 28 163Q30 168 32 173Q33 179 35 184'
    'Q36 189 37 193Q38 197 38 198Q38 202 40 202Q41 202 43 198Q43 198 45 194Q46 189 48 180Q50 171 51 164'
    'Q53 156 54 151Q56 146 58 143Q59 140 61 140Q63 140 64 141Q65 142 66 143Q67 145 68 146Q69 147 70 147'
    'Q71 147 72 145Q72 144 73 142Q74 141 74 139Q74 138 74 137Q74 136 73 134Q72 132 71 130Q70 128 68 127'
    'Q66 126 64 126Q63 126 62 126Q60 127 58 128Q56 130 54 133Q52 136 51 140Q50 143 48 149Q47 155 46 161'
    'Q45 167 44 172Q44 177 42 180Q42 182 42 182Q41 182 41 180Q40 172 37 163Q34 155 30 148Q27 141 23 136'
    'Q18 132 14 132ZM56 20Q56 16 55 13Q54 10 53 8Q51 5 48 4Q46 2 42 2Q36 2 32 4Q28 6 26 10Q24 13 22 17'
    'Q20 20 20 24Q18 30 19 30Q19 30 20 30Q22 29 24 28Q26 26 29 25Q32 24 35 25Q38 26 40 28Q42 30 42 35'
    'Q42 39 40 45Q37 50 32 56Q28 61 23 67Q18 72 14 77Q10 80 9 82Q8 84 8 85Q8 85 10 84Q12 82 16 80'
    'Q25 73 32 66Q40 58 45 50Q50 42 53 34Q56 26 56 20ZM446 24Q448 20 447 20Q446 19 443 20Q442 21 434 23'
    'Q427 26 414 29Q402 33 385 38Q369 43 350 49Q332 54 312 60Q293 67 274 72Q256 78 239 84Q222 89 209 93'
    'Q196 98 188 100Q179 104 178 104Q174 107 170 111Q166 115 162 120Q158 125 156 130Q154 135 154 139'
    'Q154 144 156 147Q158 150 162 153Q166 155 170 157Q174 158 177 160Q179 160 180 160Q181 160 182 160'
    'Q182 159 182 157Q183 155 183 152Q183 146 183 145Q183 144 182 143Q178 142 174 140Q170 138 166 135'
    'Q164 134 162 132Q161 131 162 130Q163 128 166 126Q170 124 178 120Q184 118 198 112Q212 107 232 101'
    'Q252 94 274 87Q297 80 320 73Q342 66 364 59Q385 53 402 48Q418 42 428 39Q434 38 436 37Q439 36 439 36'
    'Q440 35 441 33Q442 30 446 24ZM154 58Q153 60 152 62Q151 64 150 66Q148 68 146 69Q145 70 143 70'
    'Q138 70 136 66Q134 60 134 54Q134 48 135 42Q136 36 138 31Q139 25 141 20Q142 16 144 12Q146 5 146 4'
    'Q146 3 144 5Q143 7 141 11Q140 14 137 19Q135 25 132 33Q130 40 128 49Q126 58 126 66Q126 70 127 74'
    'Q128 77 129 80Q131 83 133 85Q136 88 139 88Q142 88 144 85Q147 82 150 78Q152 74 154 69Q155 64 156 58'
    'Q156 56 156 56Q155 56 154 58ZM980 345Q980 342 979 340Q979 337 978 335Q976 333 974 332'
    'Q972 330 968 330Q964 330 960 332Q957 334 955 337Q953 340 952 343Q950 346 950 348Q949 354 949 354'
    'Q950 354 954 352Q955 351 958 350Q960 349 963 350Q965 350 967 352Q969 354 969 358Q969 361 966 366'
    'Q964 370 960 375Q956 380 952 384Q948 389 945 392Q940 398 940 399Q940 400 947 395Q954 390 960 383'
    'Q966 377 971 370Q975 364 978 357Q980 351 980 345ZM434 354Q434 352 434 350Q433 348 432 346'
    'Q431 344 429 343Q427 342 424 342Q420 342 418 344Q415 345 413 348Q412 350 411 352Q410 355 409 357'
    'Q408 361 409 362Q409 362 412 360Q414 359 416 358Q418 358 420 358Q422 358 423 360Q425 362 425 365'
    'Q425 368 423 372Q421 376 418 379Q415 383 411 387Q408 391 405 394Q400 398 401 399Q401 400 407 396'
    'Q413 391 418 386Q423 381 426 375Q430 370 432 364Q434 359 434 354ZM760 294Q760 291 760 288'
    'Q759 286 758 284Q756 282 754 280Q752 279 748 279Q744 279 740 281Q737 282 735 285Q733 288 732 291'
    'Q731 294 730 297Q729 302 730 302Q730 303 734 300Q735 299 738 298Q740 298 743 298Q746 298 747 300'
    'Q749 302 749 306Q749 310 746 315Q744 319 740 324Q737 328 732 333Q728 338 725 342Q720 347 720 348'
    'Q720 349 727 344Q734 338 741 332Q747 326 751 319Q755 312 758 306Q760 299 760 294ZM1435 167'
    'Q1434 169 1432 172Q1430 175 1428 178Q1426 181 1424 183Q1421 184 1418 184Q1412 184 1409 177'
    'Q1406 170 1406 161Q1406 152 1408 144Q1409 135 1411 128Q1414 120 1416 113Q1418 106 1420 101'
    'Q1423 91 1423 90Q1423 89 1421 91Q1420 94 1416 100Q1414 103 1411 111Q1407 120 1404 130'
    'Q1400 142 1398 154Q1395 166 1395 178Q1395 183 1396 189Q1397 194 1399 198Q1402 203 1405 206'
    'Q1408 208 1413 208Q1417 208 1421 205Q1425 201 1428 195Q1432 189 1434 182Q1436 174 1438 167'
    'Q1438 164 1437 164Q1436 164 1435 167ZM1209 360Q1208 358 1206 356Q1205 353 1202 352Q1201 350 1198 348'
    'Q1196 347 1194 346Q1192 345 1191 344Q1190 344 1188 344Q1187 344 1186 345Q1186 345 1185 346'
    'Q1184 347 1184 349Q1184 351 1184 354Q1183 356 1183 358Q1182 361 1182 363Q1182 366 1184 368'
    'Q1187 369 1191 370Q1189 372 1187 374Q1184 376 1182 378Q1180 380 1178 381Q1176 382 1174 384'
    'Q1173 384 1172 386Q1171 387 1170 389Q1170 390 1169 392Q1169 394 1170 395Q1170 397 1172 398'
    'Q1174 399 1178 399Q1182 399 1186 398Q1190 397 1194 396Q1197 394 1199 393Q1202 392 1202 392'
    'Q1205 390 1206 389Q1206 389 1206 389Q1208 388 1208 388Q1208 387 1208 387Q1207 387 1206 388H1206'
    'Q1203 388 1198 390Q1194 391 1187 392Q1182 392 1179 392Q1175 392 1174 391Q1172 391 1172 390'
    'Q1172 389 1174 388Q1178 386 1180 385Q1183 383 1186 381Q1188 379 1190 376Q1192 374 1194 370'
    'Q1194 370 1194 370Q1195 370 1196 371Q1198 371 1199 371H1200Q1201 372 1202 372Q1203 372 1204 372'
    'Q1205 372 1206 370Q1207 369 1208 367Q1208 365 1209 363Q1209 361 1209 360ZM1205 364Q1206 365 1205 365'
    'Q1205 366 1205 365L1200 365Q1198 364 1197 364Q1196 364 1196 364Q1196 363 1197 361Q1197 358 1197 356'
    'Q1198 357 1200 358Q1201 358 1202 360Q1203 361 1204 362Q1205 363 1205 364ZM1193 364Q1192 364 1191 363'
    'H1190Q1189 363 1188 362Q1186 362 1186 361Q1185 360 1185 360Q1185 360 1186 358Q1186 358 1187 357'
    'Q1188 356 1189 355Q1190 355 1190 355Q1191 355 1192 356Q1193 357 1193 358Q1194 359 1194 361'
    'Q1194 362 1193 364ZM1278 322Q1284 319 1288 314Q1292 309 1294 303Q1297 297 1298 291Q1299 286 1300 280'
    'Q1300 276 1300 272Q1300 265 1298 258Q1297 250 1295 243Q1293 236 1291 229Q1290 227 1290 226'
    'Q1288 221 1286 216Q1283 208 1281 201L1280 200Q1278 193 1278 190Q1277 189 1278 188Q1278 188 1279 188'
    'Q1284 192 1287 193Q1290 194 1291 193Q1291 192 1290 190Q1290 187 1288 184Q1286 182 1284 178'
    'Q1281 174 1278 169Q1277 168 1276 167Q1274 164 1272 160Q1269 156 1268 155Q1265 151 1264 151'
    'Q1262 151 1261 155Q1260 157 1259 160Q1259 160 1259 161Q1258 164 1257 166Q1256 168 1256 170'
    'Q1255 172 1254 174Q1256 176 1257 178Q1258 180 1259 182Q1259 184 1260 187Q1260 189 1260 192'
    'Q1260 194 1261 198Q1262 202 1263 208Q1264 214 1266 221Q1268 228 1270 235Q1273 244 1277 251L1277 252'
    'Q1280 258 1283 264Q1286 270 1288 274Q1290 279 1290 282Q1290 284 1288 286Q1286 288 1283 290'
    'Q1281 292 1277 293Q1273 294 1268 294Q1258 294 1250 290Q1243 285 1238 278Q1234 270 1230 260'
    'Q1228 251 1226 242Q1224 232 1223 222Q1222 212 1220 202Q1218 192 1216 182Q1213 171 1208 161'
    'Q1206 158 1206 157Q1205 156 1204 156Q1204 156 1202 160Q1202 162 1200 166Q1200 168 1199 170'
    'Q1198 172 1198 175Q1197 179 1196 183Q1196 187 1196 188Q1196 188 1196 190Q1196 191 1197 193'
    'Q1199 198 1201 206Q1204 215 1205 227Q1207 239 1207 254Q1207 262 1205 270Q1202 279 1197 286'
    'Q1191 293 1182 298Q1172 302 1158 302Q1144 302 1136 291Q1128 280 1128 261Q1128 255 1129 247'
    'Q1130 239 1132 230Q1133 224 1134 218Q1134 215 1135 213Q1136 204 1137 197Q1138 190 1137 186'
    'Q1136 182 1132 182Q1129 182 1126 186Q1122 189 1118 194Q1115 200 1112 206Q1108 213 1106 220'
    'Q1103 229 1100 239Q1098 249 1096 258Q1094 268 1091 276Q1089 285 1086 291Q1084 298 1080 301'
    'Q1076 305 1072 305Q1064 305 1060 300Q1056 296 1054 289Q1052 281 1051 272Q1050 263 1050 254'
    'Q1050 251 1050 248Q1050 244 1051 240Q1052 236 1052 232V232Q1052 228 1053 225Q1054 221 1054 218'
    'Q1054 216 1053 216Q1052 216 1051 218Q1050 220 1049 224Q1047 232 1045 242Q1044 251 1044 262'
    'Q1044 273 1045 285Q1047 296 1051 306Q1055 315 1062 321Q1068 327 1077 327Q1078 327 1081 326'
    'Q1083 324 1086 322Q1089 319 1091 315Q1094 310 1096 305Q1099 296 1101 284L1107 261Q1110 250 1112 240'
    'Q1115 230 1119 224Q1121 220 1122 219Q1124 218 1124 218Q1125 218 1124 220Q1124 222 1123 227'
    'Q1122 230 1121 235Q1120 240 1119 247Q1118 253 1118 260Q1117 267 1117 274Q1117 276 1117 282'
    'Q1118 287 1119 294Q1120 300 1123 307Q1126 314 1130 319Q1135 325 1142 328Q1149 332 1160 332'
    'Q1172 332 1182 326Q1192 320 1199 311Q1205 302 1209 291Q1213 280 1214 270Q1215 275 1217 281'
    'Q1219 288 1222 294Q1224 300 1228 306Q1232 311 1237 316Q1242 320 1249 323Q1254 325 1260 326'
    'Q1260 326 1260 326Q1257 337 1257 348Q1257 359 1260 368Q1263 376 1268 382Q1274 389 1280 392'
    'Q1288 396 1294 396Q1303 396 1310 392Q1318 389 1326 383Q1334 377 1342 369Q1350 360 1358 350'
    'Q1367 340 1377 330Q1387 318 1398 308Q1409 298 1419 292Q1430 286 1440 283Q1449 280 1457 279'
    'Q1465 278 1471 278Q1476 278 1480 282Q1484 285 1484 290Q1486 295 1488 300Q1489 306 1492 310'
    'Q1496 316 1500 320Q1506 325 1513 329Q1517 331 1519 332Q1521 333 1522 332Q1523 332 1524 331'
    'Q1525 330 1526 328Q1526 326 1527 322Q1528 318 1529 314Q1529 310 1529 307Q1529 304 1529 302H1530'
    'Q1530 302 1531 302Q1532 303 1533 303Q1534 304 1535 304Q1555 312 1581 316Q1608 320 1639 320'
    'Q1672 320 1706 316Q1739 313 1770 306Q1802 299 1832 289Q1862 279 1889 265Q1893 262 1894 263'
    'Q1895 264 1895 267Q1895 272 1896 278Q1897 283 1900 289Q1904 294 1910 297Q1917 300 1928 300'
    'Q1935 300 1942 298Q1948 296 1954 292Q1959 289 1964 284Q1968 280 1972 276Q1976 272 1978 269L1981 265'
    'Q1982 262 1983 262Q1983 262 1983 265Q1986 280 1993 288Q2000 296 2012 296Q2024 296 2034 287'
    'Q2042 279 2049 262Q2050 260 2050 260Q2050 260 2051 262Q2054 270 2058 276Q2061 281 2065 285'
    'Q2070 288 2074 289Q2079 291 2084 291Q2090 291 2096 288Q2101 285 2104 280Q2109 276 2111 270'
    'Q2114 264 2116 258Q2118 252 2118 248Q2119 242 2119 239Q2119 232 2118 224Q2116 216 2114 210'
    'Q2112 202 2110 196Q2109 193 2108 190L2106 183Q2102 175 2100 167Q2098 160 2097 156Q2096 156 2097 155'
    'Q2097 155 2098 155Q2104 159 2107 160Q2110 160 2110 159Q2111 158 2110 156Q2109 154 2107 151'
    'Q2106 148 2103 144Q2100 140 2097 136Q2094 131 2091 127Q2091 127 2090 126Q2088 123 2087 121'
    'Q2084 117 2083 118Q2082 118 2080 121Q2080 123 2078 127Q2078 130 2076 133L2075 136L2074 140'
    'Q2076 143 2076 145Q2078 146 2078 149Q2079 151 2079 153Q2079 156 2080 158Q2080 160 2080 164'
    'Q2081 168 2082 174Q2084 180 2086 187Q2087 194 2090 202Q2093 210 2096 217Q2100 224 2102 231'
    'Q2106 236 2108 241Q2110 245 2110 248Q2109 250 2107 252Q2105 255 2102 256Q2099 258 2094 260'
    'Q2090 261 2084 261V260Q2078 260 2074 258Q2069 256 2066 252Q2063 249 2062 244Q2060 238 2062 232'
    'Q2062 229 2062 228Q2061 226 2060 226Q2059 226 2058 227Q2056 228 2056 230Q2052 237 2048 243'
    'Q2043 250 2038 254Q2032 260 2026 262Q2020 265 2013 265Q2008 265 2004 262Q2001 260 1998 256'
    'Q1996 253 1995 250Q1994 246 1994 245Q1994 243 1995 240Q1996 238 1996 236Q1998 231 1996 231'
    'Q1994 230 1992 232H1992Q1990 234 1988 237Q1986 240 1984 243Q1980 246 1977 250Q1974 253 1969 257'
    'Q1961 263 1952 267Q1942 270 1934 270Q1927 270 1920 268Q1914 266 1910 262Q1906 258 1904 252'
    'Q1904 246 1906 238Q1908 234 1906 234Q1903 234 1898 236Q1884 243 1868 250Q1850 257 1830 263'
    'Q1811 269 1788 274Q1767 279 1744 282Q1720 286 1696 288Q1672 290 1649 290Q1639 290 1628 289'
    'Q1616 288 1605 288Q1594 286 1583 285Q1572 283 1563 282Q1553 280 1546 278Q1539 276 1535 274'
    'Q1528 270 1522 268Q1516 264 1512 261Q1507 258 1503 255Q1499 252 1495 248Q1492 245 1490 246'
    'Q1488 247 1488 251L1485 251Q1484 251 1484 251L1481 250Q1480 250 1479 250Q1476 250 1473 250'
    'Q1461 250 1450 252Q1439 254 1428 260Q1417 265 1406 273Q1395 282 1382 293Q1374 300 1366 310L1350 327'
    'Q1342 336 1334 344Q1327 352 1319 358Q1310 365 1302 369Q1294 372 1286 372Q1281 372 1276 370'
    'Q1272 368 1270 365Q1267 361 1266 356Q1264 352 1264 346Q1264 337 1266 327L1267 326Q1273 325 1278 322Z'
    'M451 315Q451 322 452 329Q452 336 455 342Q459 352 464 362Q470 372 480 380Q488 388 501 393'
    'Q514 398 533 398Q555 398 576 391Q598 384 617 374Q636 364 652 352Q668 341 678 331Q687 322 690 304'
    'Q694 287 694 257Q694 258 696 258Q696 258 699 258Q700 258 701 258Q709 258 715 256Q722 253 727 249'
    'Q732 244 736 239Q740 234 743 229Q746 224 748 220Q750 215 752 212Q754 222 760 231Q765 239 772 245'
    'Q779 251 786 254Q793 258 798 258Q804 258 810 254Q814 250 818 245Q822 240 824 234Q826 228 826 223'
    'Q826 212 821 201Q816 190 802 180L812 176Q817 174 821 172Q828 169 837 166Q845 163 851 161'
    'Q863 158 874 154L896 149Q907 146 916 145Q924 143 930 143H970Q972 143 972 143Q974 142 975 140L984 123'
    'Q985 120 984 120Q984 119 982 118Q978 118 970 116Q961 115 950 114Q938 112 928 110Q916 109 908 108'
    'Q902 106 893 103Q884 100 874 98Q865 94 857 92Q855 91 854 91Q849 89 844 88Q840 86 836 85'
    'Q828 82 822 80Q821 80 820 80Q816 78 816 78Q814 78 808 78H805Q800 79 795 79Q791 80 787 80'
    'Q785 80 782 80Q776 80 775 81Q773 81 771 83Q769 85 768 86L759 105Q756 112 762 112Q764 112 769 113'
    'Q772 113 775 113Q778 114 780 114Q786 114 791 114H792Q798 114 800 115Q805 115 805 115Q806 115 808 113'
    'Q808 112 810 111Q811 110 812 110Q814 110 817 111Q820 112 824 112Q829 114 838 117Q848 119 856 122'
    'L871 126Q875 127 880 128Q866 131 853 136Q842 138 828 143Q814 148 802 153Q789 158 781 163'
    'Q773 167 768 170Q764 174 763 176Q762 178 762 181Q761 180 760 180Q758 180 757 181Q756 182 754 184'
    'Q753 186 751 190Q749 194 746 198Q743 203 739 208Q734 214 729 218Q724 222 716 225Q710 228 701 228V228'
    'Q695 228 692 226Q688 225 686 223Q684 220 682 218Q682 216 681 214Q680 213 680 212Q678 208 676 208'
    'Q675 207 674 211Q674 211 673 211Q673 212 672 215L672 217L670 222Q669 225 669 228Q668 232 668 232'
    'Q668 233 668 235Q669 237 671 240L672 242Q673 245 675 250Q678 257 680 264Q682 271 683 279'
    'Q685 287 685 294Q683 297 677 304Q670 310 660 318Q649 327 635 336Q621 344 604 351Q588 358 570 363'
    'Q552 368 532 368Q510 368 496 360Q481 353 472 342Q464 332 460 320Q458 310 457 302Q458 302 459 302'
    'Q460 301 462 300Q476 295 485 284Q493 273 498 261Q504 249 505 237Q507 224 507 217Q507 211 506 197'
    'Q506 194 506 190Q505 179 504 166Q503 149 501 130Q500 112 499 96Q498 90 498 86Q497 76 497 69'
    'Q496 58 496 57Q496 55 496 55Q496 54 497 55Q506 64 509 64Q511 65 509 57Q508 54 505 46L503 41'
    'Q500 36 498 30Q494 21 491 13Q488 5 487 3Q486 1 485 1Q484 1 483 3H483Q482 4 481 7Q481 8 481 8'
    'Q480 11 478 14Q478 16 478 17Q477 20 476 22Q474 25 474 26L477 30Q477 32 478 34Q478 36 479 40'
    'Q479 42 479 48Q479 55 480 70Q481 86 482 105Q482 107 483 108Q484 126 486 145Q486 149 486 153'
    'Q488 170 489 185Q490 204 491 219Q492 234 492 240Q492 252 484 261Q476 270 462 274Q448 279 435 284'
    'Q422 290 411 296Q399 303 388 310Q378 318 370 328Q367 331 363 336Q359 341 355 346Q350 351 346 356'
    'Q340 362 334 366Q328 370 322 373Q315 375 308 375Q302 375 298 374Q294 371 292 368Q289 364 288 359'
    'Q286 355 286 348Q286 340 288 330Q291 320 294 310Q297 301 300 293Q303 285 305 280Q307 274 306 274'
    'Q304 274 301 279L296 291Q292 298 288 308Q284 318 281 329Q279 340 279 351Q279 362 282 370'
    'Q285 379 290 385Q296 392 302 395Q310 399 316 399Q324 399 330 396Q336 394 341 389Q346 385 352 379'
    'Q357 372 363 365Q370 358 378 349Q386 341 397 332Q402 328 410 324Q418 320 428 316Q437 311 446 307'
    'L451 305Q451 310 451 315Z';

// ============================================================
//  Word-by-word lesson: the teacher reads every word alone,
//  then the whole ayah joined, with tajweed.
//  Words: audio.qurancdn.com (quran.com word by word)
//  Whole ayah: Al-Husary (everyayah.com)
// ============================================================
void _openLesson(BuildContext context, int surah, int ayah) {
  if (coach.on) coach.stop(); // the mic must not hear the teacher
  audio.stop();
  Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => LearnAyahPage(surah: surah, ayah: ayah)));
}

const List<Color> _wordColors = [
  Color(0xFF26A69A),
  Color(0xFFD9A21B),
  Color(0xFF7E57C2),
  Color(0xFFEC6A8C),
  Color(0xFF42A5F5),
];

class LearnAyahPage extends StatefulWidget {
  final int surah;
  final int ayah;
  const LearnAyahPage({super.key, required this.surah, required this.ayah});

  @override
  State<LearnAyahPage> createState() => _LearnAyahPageState();
}

class _LearnAyahPageState extends State<LearnAyahPage> {
  List<Ayah> _ayahs = const [];
  late int _n = widget.ayah;
  int _word = -1; // highlighted word
  bool _wholeAyah = false;
  bool _running = false;
  bool _myTurn = false;
  bool _repeat = true; // pause after each reading so the student repeats
  int _run = 0; // a new number cancels the previous lesson
  String _status = 'دوگمەی دەستپێکردن دابگرە';

  @override
  void initState() {
    super.initState();
    loadSurah(widget.surah).then((a) {
      if (mounted) setState(() => _ayahs = a);
    });
  }

  @override
  void dispose() {
    _run++;
    Future.microtask(audio.stop);
    super.dispose();
  }

  List<String> get _words {
    if (_ayahs.isEmpty) return const [];
    var w = _ayahs[_n - 1]
        .ar
        .split(RegExp(r'\s+'))
        .where((t) => _arNorm(t).isNotEmpty)
        .toList();
    // some texts keep the bismillah inside ayah 1: it is not part of the lesson
    if (_n == 1 &&
        widget.surah != 1 &&
        widget.surah != 9 &&
        w.length > 4 &&
        _arNorm(w[0]) == 'بسم') {
      w = w.sublist(4);
    }
    return w;
  }

  String _n3(int v) => v.toString().padLeft(3, '0');

  void _stop() {
    _run++;
    audio.stop();
    setState(() {
      _running = false;
      _myTurn = false;
      _wholeAyah = false;
      _word = -1;
      _status = 'ڕاگیرا';
    });
  }

  /// One reading by the teacher, then (optionally) a silence for the student.
  Future<bool> _say(int run, {int word = -1}) async {
    bool alive() => mounted && run == _run;
    final whole = word < 0;
    final id = '${_n3(widget.surah)}${_n3(_n)}';
    setState(() {
      _word = word;
      _wholeAyah = whole;
      _myTurn = false;
      _status = whole ? 'ئایەتەکە بەسەر یەکەوە' : 'گوێ بگرە';
    });
    final clock = Stopwatch()..start();
    final ok = await audio.lessonClip(
        whole
            ? 'https://everyayah.com/data/Husary_128kbps/$id.mp3'
            : 'https://audio.qurancdn.com/wbw/${_n3(widget.surah)}_${_n3(_n)}_${_n3(word + 1)}.mp3',
        whole ? 'husary_$id' : 'wbw_${id}_${word + 1}',
        '${kSurahs[widget.surah - 1].ar} • $_n',
        alive);
    if (!alive()) return false;
    if (!ok) {
      _stop();
      setState(() => _status = 'دەنگەکە نەهات. ئینتەرنێت بپشکنە');
      return false;
    }
    if (_repeat) {
      final ms = clock.elapsedMilliseconds.clamp(900, 20000).toInt() + 500;
      setState(() {
        _myTurn = true;
        _status = 'ئێستا تۆ بیخوێنەوە 🎤';
      });
      await Future<void>.delayed(Duration(milliseconds: ms));
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    return alive();
  }

  Future<void> _start() async {
    final run = ++_run;
    setState(() => _running = true);
    final count = _words.length;
    for (var i = 0; i < count; i++) {
      if (!await _say(run, word: i)) return;
    }
    if (!await _say(run)) return;
    setState(() {
      _running = false;
      _myTurn = false;
      _wholeAyah = false;
      _word = -1;
      _status = 'ئافەرین! ✓';
    });
  }

  /// Button 1: the teacher reads the whole ayah joined.
  Future<void> _readAyah() async {
    final run = ++_run;
    setState(() => _running = true);
    if (!await _say(run)) return;
    setState(() {
      _running = false;
      _myTurn = false;
      _wholeAyah = false;
      _status = 'ئافەرین! ✓';
    });
  }

  Future<void> _tapWord(int i) async {
    final run = ++_run;
    setState(() => _running = true);
    if (!await _say(run, word: i)) return;
    setState(() {
      _running = false;
      _myTurn = false;
      _status = 'وشەیەکی تر هەڵبژێرە';
    });
  }

  Future<void> _pickAyah() async {
    if (_ayahs.isEmpty) return;
    final n = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Text(
                '${kSurahs[widget.surah - 1].ar} • ${_ayahs.length} ئایەت',
                style: const TextStyle(
                    fontSize: 18, fontWeight: FontWeight.bold, color: _gold),
              ),
            ),
            Expanded(
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 5,
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 1.35,
                ),
                itemCount: _ayahs.length,
                itemBuilder: (_, i) {
                  final on = i + 1 == _n;
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => Navigator.of(ctx).pop(i + 1),
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: on ? _gold.withAlpha(50) : _cardColor(ctx),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: on ? _gold : _lineColor(ctx),
                            width: on ? 2 : 1),
                      ),
                      child: Text('${i + 1}',
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight:
                                  on ? FontWeight.bold : FontWeight.w500,
                              color: on ? _gold : _inkColor(ctx))),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (n != null && n != _n && mounted) _go(n);
  }

  void _go(int to) {
    _run++;
    audio.stop();
    settings.setLast(widget.surah, to);
    setState(() {
      _n = to;
      _word = -1;
      _wholeAyah = false;
      _running = false;
      _myTurn = false;
      _status = 'دوگمەی دەستپێکردن دابگرە';
    });
  }

  Widget _wordBox(int i, String text) {
    final color = _wordColors[i % _wordColors.length];
    final on = _wholeAyah || _word == i;
    return GestureDetector(
      onTap: () => _tapWord(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
        decoration: BoxDecoration(
          color: on ? color.withOpacity(0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: on ? color : Colors.transparent, width: 2),
        ),
        child: IntrinsicWidth(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontFamily: _quranFont,
                      fontSize: settings.arabicSize + 6,
                      height: 1.9,
                      color: _inkColor(context))),
              Container(
                height: 5,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(3)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final words = _words;
    final info = kSurahs[widget.surah - 1];
    return _PageScaffold(
      appBar: AppBar(
        title: InkWell(
          onTap: _pickAyah,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: Text('${info.ar} • ئایەتی $_n')),
                const Icon(Icons.arrow_drop_down),
              ],
            ),
          ),
        ),
      ),
      body: _ayahs.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
                  decoration: BoxDecoration(
                    color: _cardColor(context),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _lineColor(context)),
                  ),
                  child: Wrap(
                    textDirection: TextDirection.rtl,
                    alignment: WrapAlignment.center,
                    spacing: 6,
                    runSpacing: 12,
                    children: [
                      for (var i = 0; i < words.length; i++)
                        _wordBox(i, words[i]),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(_status,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _myTurn ? _gold : _inkColor(context))),
                const SizedBox(height: 8),
                Text(_ayahs[_n - 1].puxt ?? '',
                    textAlign: TextAlign.center,
                    style: TextStyle(height: 1.7, color: _mutedColor(context))),
                const SizedBox(height: 14),
                if (_running)
                  FilledButton.icon(
                    onPressed: _stop,
                    icon: const Icon(Icons.stop),
                    label: const Text('ڕاگرتن'),
                  )
                else ...[
                  FilledButton.icon(
                    onPressed: _readAyah,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('خوێندنەوەی ئایەت'),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _start,
                    icon: const Icon(Icons.mic),
                    label: const Text('خوێندنەوەی وشە بە وشە'),
                    style: FilledButton.styleFrom(
                        backgroundColor: _gold, foregroundColor: Colors.black),
                  ),
                ],
                SwitchListTile(
                  title: const Text('وەستان بۆ دووبارەکردنەوەی قوتابی'),
                  value: _repeat,
                  onChanged: (v) => setState(() => _repeat = v),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    OutlinedButton(
                      onPressed: _n > 1 ? () => _go(_n - 1) : null,
                      child: const Text('ئایەتی پێشوو'),
                    ),
                    OutlinedButton(
                      onPressed: _n < _ayahs.length ? () => _go(_n + 1) : null,
                      child: const Text('ئایەتی دواتر'),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

// ============================================================
//  Lesson mode on the Mushaf page: tap a word, its colour changes and the
//  teacher reads it alone; the button reads the whole ayah joined.
// ============================================================
String _pad3(int v) => v.toString().padLeft(3, '0');

class _WordLesson extends ChangeNotifier {
  bool on = false;
  bool whole = false; // the whole ayah is being read
  int s = 0, a = 0, cur = 0; // ayah of the last tapped word, word being read
  final Set<int> seen = <int>{}; // words of that ayah already tapped
  int _run = 0;

  void toggle() => on ? off() : _on();

  void _on() {
    on = true;
    _reset();
    audio.stop(); // the lesson owns the player
    notifyListeners();
  }

  void off({bool quiet = false}) {
    if (!on) return;
    on = false;
    _run++;
    _reset();
    Future.microtask(audio.stop);
    if (!quiet) notifyListeners();
  }

  void _reset() {
    whole = false;
    s = a = cur = 0;
    seen.clear();
  }

  Future<void> tapWord(int ws, int wa, int pos) async {
    if (ws != s || wa != a) seen.clear(); // a new ayah starts clean
    s = ws;
    a = wa;
    cur = pos;
    whole = false;
    seen.add(pos);
    final run = ++_run;
    notifyListeners();
    final id = '${_pad3(ws)}${_pad3(wa)}';
    await audio.lessonClip(
        'https://audio.qurancdn.com/wbw/${_pad3(ws)}_${_pad3(wa)}_${_pad3(pos)}.mp3',
        'wbw_${id}_$pos',
        '${kSurahs[ws - 1].ar} • $wa',
        () => on && run == _run);
    if (on && run == _run) {
      cur = 0;
      notifyListeners();
    }
  }

  /// The teacher reads the whole ayah of the last tapped word, joined.
  Future<void> readAyah() async {
    if (s == 0) return;
    whole = true;
    cur = 0;
    final run = ++_run;
    notifyListeners();
    final id = '${_pad3(s)}${_pad3(a)}';
    await audio.lessonClip('https://everyayah.com/data/Husary_128kbps/$id.mp3',
        'husary_$id', '${kSurahs[s - 1].ar} • $a', () => on && run == _run);
    if (on && run == _run) {
      whole = false;
      notifyListeners();
    }
  }
}

final _WordLesson wordLesson = _WordLesson();

class _LessonBar extends StatelessWidget {
  const _LessonBar();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: wordLesson,
      builder: (context, _) {
        if (!wordLesson.on) return const SizedBox.shrink();
        final has = wordLesson.s != 0;
        return Material(
          color: _cardColor(context),
          elevation: 8,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'داخستن',
                    onPressed: wordLesson.off,
                    icon: const Icon(Icons.close),
                  ),
                  Expanded(
                    child: Text(
                      has
                          ? 'ئایەتی ${wordLesson.a}'
                          : 'پەنجە بنێ بە وشەیەکدا، مامۆستا دەیخوێنێتەوە',
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.bold,
                          color: _inkColor(context)),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: has ? wordLesson.readAyah : null,
                    icon: Icon(wordLesson.whole
                        ? Icons.volume_up
                        : Icons.play_arrow),
                    label: const Text('ئایەتەکە بەسەر یەکەوە'),
                    style: FilledButton.styleFrom(backgroundColor: _green),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ============================================================
//  Information page of "خوێندنەوە و فێرکردن"
// ============================================================
class _CoachInfoPage extends StatelessWidget {
  const _CoachInfoPage();

  static const Color _ok = Color(0xFF43A047);

  Widget _card(BuildContext context, IconData icon, String title,
      List<Widget> kids) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardColor(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _lineColor(context)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                    color: _gold.withAlpha(40), shape: BoxShape.circle),
                child: Icon(icon, color: _gold, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(title,
                    style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: _gold)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Divider(color: _lineColor(context), height: 1),
          const SizedBox(height: 10),
          ...kids,
        ],
      ),
    );
  }

  Widget _step(BuildContext context, IconData icon, String title, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: _gold.withAlpha(30), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: _gold, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.bold,
                        color: _inkColor(context))),
                const SizedBox(height: 3),
                Text(text,
                    style: TextStyle(
                        fontSize: 13.5, height: 1.8, color: _mutedColor(context))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _point(BuildContext context, bool yes, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(yes ? Icons.check_circle : Icons.remove_circle_outline,
                size: 18, color: yes ? _ok : _mutedColor(context)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(
                    fontSize: 13.5, height: 1.75, color: _inkColor(context))),
          ),
        ],
      ),
    );
  }

  Widget _level(BuildContext context, Color accent, String title,
      List<Widget> points) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accent.withAlpha(22),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withAlpha(120)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 15.5, fontWeight: FontWeight.bold, color: accent)),
          const SizedBox(height: 6),
          ...points,
        ],
      ),
    );
  }

  Widget _speed(BuildContext context, IconData icon, String title, String madd) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Icon(icon, color: _gold, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title,
                style: TextStyle(fontSize: 15, color: _inkColor(context))),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
                color: _gold.withAlpha(35), borderRadius: BorderRadius.circular(20)),
            child: Text(madd,
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.bold, color: _gold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _PageScaffold(
      appBar: AppBar(
        title: const Text('زانیاریەکان',
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 28),
            children: [
              _card(context, Icons.help_outline, 'بەشی مامۆستای زیرەک چۆن کار دەکات؟', [
                _step(
                  context,
                  Icons.shuffle,
                  'خوێندنەوەی ئازاد',
                  'لە هەر ئایەتێکی سوورەتەکەوە دەست بە خوێندن بکە. مامۆستا بە گوێگرتن خۆی شوێنەکەت دەدۆزێتەوە و دەتبات بۆ ئەو ئایەتە، پێویست ناکات بە دەست بگەڕێیت.',
                ),
                _step(
                  context,
                  Icons.bolt,
                  'وەڵامی دەنگیی دەستبەجێ',
                  'کاتێک وشەیەک هەڵە دەخوێنیت، ئەو وشەیە سوور دەبێت و مامۆستا یەکسەر دەنگی ڕاستی دەڵێتەوە (وشەی پێش، هەڵە و دوای). تۆش دووبارەی دەکەیتەوە و بەردەوام دەبیت.',
                ),
                _step(
                  context,
                  Icons.timer_off,
                  'کوژانەوەی خۆکار',
                  'ئەگەر ١ خولەک هیچ دەنگێک نەبیسترێت، مایکرۆفۆن خۆی دەکوژێتەوە بۆ پاراستنی باتری.',
                ),
              ]),
              _card(context, Icons.tune, 'ئاستی وردی', [
                _level(context, _ok, kCoachLevels[0], [
                  _point(context, true,
                      'هەموو وشە و پیتەکانی ئایەت لەگەڵ دەقی نووسراوی قورئان بەراورد دەکات.'),
                  _point(context, true,
                      'وشەی هەڵە، پیتی گۆڕاو، زیاد یان کەم، و حەرەکەی گۆڕاو دەگیرێن.'),
                  _point(context, false,
                      'تەجوید، ماوەی مەد، غوننە و قەڵقەلە ناپشکنرێن (ئەمانە تەنها لە ئاستی قورس و ورد دەپشکنرێن).'),
                ]),
                _level(context, _gold, kCoachLevels[1], [
                  _point(context, true,
                      'بۆ ئەوانەی شارەزای قورئانن: هەموو شتەکانی ئاستی مامناوەند.'),
                  _point(context, true,
                      'توندترین بەراوردی وشە و پیت و حەرەکە.'),
                  _point(context, true,
                      'هەموو یاساکانی تەجوید دەپشکنرێن: ماوەی مەدەکان (طبیعی، متصل، منفصل، لازم، بدل، عارض، لین)، غوننە، ئیدغام، ئیخفا، ئیقلاب، ئیزهار، قەڵقەلە، شەدە و تەنوین.'),
                  _point(context, true,
                      'بۆ هەر هەڵەیەک وانەی تایبەتی خۆی نیشان دەدرێت.'),
                ]),
              ]),
              _card(context, Icons.speed, 'خێرایی خوێندنەوە', [
                Text(
                  'دیاری دەکات مەدەکان چەند درێژ بن. ئەگەر بە خێرایی دەخوێنیت (حدر) مەدی کورت وەک هەڵە نابینرێت، و ئەگەر بە خاوی (تحقیق) مەدی درێژ وەک هەڵە نابینرێت.',
                  style: TextStyle(
                      fontSize: 13.5, height: 1.8, color: _mutedColor(context)),
                ),
                const SizedBox(height: 8),
                _speed(context, Icons.flash_on, 'خێرا - حدر', 'مەد 2 دەنگ'),
                _speed(context, Icons.av_timer, 'ناوەند - تدویر', 'مەد 4 دەنگ'),
                _speed(context, Icons.hourglass_bottom, 'خاو - تحقیق',
                    'مەد 5 تا 6 دەنگ'),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

// opening screen pictures (WebP, base64): no pubspec entry needed
const String _kSplashBadge =
    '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'
    'kzyAyAAAAA==';

