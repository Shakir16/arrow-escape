import 'dart:math';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ===================== ADMOB IDS =====================
// Debug builds (flutter run) use Google's TEST ids, so you never risk your
// account by clicking live ads. Release builds use your live ids.
// App ID (goes in AndroidManifest.xml): ca-app-pub-5695827901392727~7462562086
class AdIds {
  static const banner = kDebugMode
      ? 'ca-app-pub-3940256099942544/6300978111'
      : 'ca-app-pub-5695827901392727/9497873493';
  static const rewarded = kDebugMode
      ? 'ca-app-pub-3940256099942544/5224354917'
      : 'ca-app-pub-5695827901392727/6165345177';
  static const interstitial = kDebugMode
      ? 'ca-app-pub-3940256099942544/1033173712'
      : 'ca-app-pub-5695827901392727/4803950011';
}

// Show an interstitial after every Nth cleared level.
const interstitialEvery = 3;
// =====================================================

const _dx = [0, 1, 0, -1]; // up, right, down, left
const _dy = [-1, 0, 1, 0];
const maxLives = 5;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MobileAds.instance.initialize();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const MaterialApp(debugShowCheckedModeBanner: false, home: Game()));
}

class Arrow {
  final List<Point<int>> cells; // tail -> head
  final int dir;
  final Color color;
  bool gone = false;
  double exit = -1, shake = 0;
  Arrow(this.cells, this.dir, this.color);
  Point<int> get head => cells.last;
}

/// Solvable by construction: an arrow is only placed where it does not sit on
/// the flight path of any earlier arrow, so clearing in placement order works.
List<Arrow> generate(int level, int n) {
  final r = Random(level * 7919 + 13);
  final out = <Arrow>[];
  final occ = <Point<int>>{}, rays = <Point<int>>{};
  final target = (n * n * min(0.66, 0.5 + level * 0.01)).round();
  var filled = 0;
  for (var t = 0; t < 8000 && filled < target; t++) {
    final d = r.nextInt(4), len = 2 + r.nextInt(3);
    final hx = r.nextInt(n), hy = r.nextInt(n);
    final cells = [
      for (var k = len - 1; k >= 0; k--)
        Point<int>(hx - _dx[d] * k, hy - _dy[d] * k)
    ];
    bool bad(Point<int> p) =>
        p.x < 0 || p.y < 0 || p.x >= n || p.y >= n || occ.contains(p) || rays.contains(p);
    if (cells.any(bad)) continue;
    final ray = <Point<int>>[];
    var x = hx + _dx[d], y = hy + _dy[d];
    while (x >= 0 && y >= 0 && x < n && y < n) {
      ray.add(Point(x, y));
      x += _dx[d];
      y += _dy[d];
    }
    final hue = ((out.length * 47 + level * 13) % 360).toDouble();
    out.add(Arrow(cells, d, HSVColor.fromAHSV(1, hue, .55, 1).toColor()));
    occ.addAll(cells);
    rays.addAll(ray);
    filled += len;
  }
  return out;
}

class Game extends StatefulWidget {
  const Game({super.key});
  @override
  State<Game> createState() => _GameState();
}

class _GameState extends State<Game> with SingleTickerProviderStateMixin {
  int level = 1, lives = 3, n = 7;
  List<Arrow> arrows = [];
  bool won = false;
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  RewardedAd? _rewarded;
  InterstitialAd? _inter;
  BannerAd? _banner;
  bool _bannerReady = false;

  bool get lost => lives <= 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick)..start();
    SharedPreferences.getInstance().then((p) => _start(p.getInt('level') ?? 1));
    _loadRewarded();
    _loadInterstitial();
    _banner = BannerAd(
      adUnitId: AdIds.banner,
      size: AdSize.banner,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) => setState(() => _bannerReady = true),
        onAdFailedToLoad: (ad, e) => ad.dispose(),
      ),
    )..load();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _banner?.dispose();
    _rewarded?.dispose();
    _inter?.dispose();
    super.dispose();
  }

  // ---------- Interstitial ad: every few levels ----------
  void _loadInterstitial() {
    InterstitialAd.load(
      adUnitId: AdIds.interstitial,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) => _inter = ad,
        onAdFailedToLoad: (e) => _inter = null,
      ),
    );
  }

  void _nextLevel() {
    final ad = _inter;
    if (level % interstitialEvery != 0 || ad == null) {
      _start(level + 1);
      return;
    }
    _inter = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose();
        _loadInterstitial();
        _start(level + 1);
      },
      onAdFailedToShowFullScreenContent: (a, e) {
        a.dispose();
        _loadInterstitial();
        _start(level + 1);
      },
    );
    ad.show();
  }

  void _start(int lv) => setState(() {
        level = lv;
        lives = 3;
        won = false;
        n = min(10, 7 + (lv - 1) ~/ 3);
        arrows = generate(lv, n);
      });

  void _tick(Duration d) {
    final double dt = ((d - _last).inMicroseconds / 1e6).clamp(0.0, 0.05).toDouble();
    _last = d;
    var active = false;
    for (final a in arrows) {
      if (a.exit >= 0) {
        a.exit += dt * 1.6;
        if (a.exit >= 1) a.exit = -1;
        active = true;
      }
      if (a.shake > 0) {
        a.shake = max(0.0, a.shake - dt * 3);
        active = true;
      }
    }
    if (active) setState(() {});
  }

  bool _blocked(Arrow a) {
    var x = a.head.x + _dx[a.dir], y = a.head.y + _dy[a.dir];
    while (x >= 0 && y >= 0 && x < n && y < n) {
      final p = Point(x, y);
      if (arrows.any((o) => !o.gone && o != a && o.cells.contains(p))) return true;
      x += _dx[a.dir];
      y += _dy[a.dir];
    }
    return false;
  }

  void _tap(Offset pos, double cell) {
    if (lost || won) return;
    final p = Point((pos.dx / cell).floor(), (pos.dy / cell).floor());
    Arrow? hit;
    for (final a in arrows) {
      if (!a.gone && a.cells.contains(p)) hit = a;
    }
    if (hit == null) return;
    if (_blocked(hit)) {
      HapticFeedback.heavyImpact();
      setState(() {
        hit!.shake = 1;
        lives--;
      });
    } else {
      HapticFeedback.lightImpact();
      setState(() {
        hit!.gone = true;
        hit.exit = 0;
      });
      if (arrows.every((a) => a.gone)) {
        SharedPreferences.getInstance().then((p) => p.setInt('level', level + 1));
        Future.delayed(const Duration(milliseconds: 700), () {
          if (mounted) setState(() => won = true);
        });
      }
    }
  }

  // ---------- Rewarded ad: +1 life ----------
  void _loadRewarded() {
    RewardedAd.load(
      adUnitId: AdIds.rewarded,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) => _rewarded = ad,
        onAdFailedToLoad: (e) => _rewarded = null,
      ),
    );
  }

  void _watchAd() {
    final ad = _rewarded;
    if (ad == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Ad not ready yet, try again in a moment')));
      _loadRewarded();
      return;
    }
    _rewarded = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose();
        _loadRewarded();
      },
      onAdFailedToShowFullScreenContent: (a, e) {
        a.dispose();
        _loadRewarded();
      },
    );
    ad.show(onUserEarnedReward: (_, __) => setState(() => lives = min(maxLives, lives + 1)));
  }

  // ---------- UI ----------
  @override
  Widget build(BuildContext context) {
    final left = arrows.where((a) => !a.gone).length;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0B0D21), Color(0xFF1E1048)],
          ),
        ),
        child: SafeArea(
          child: Stack(children: [
            Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('LEVEL $level',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 3)),
                    Text('$left arrows left',
                        style: const TextStyle(color: Colors.white54, fontSize: 13)),
                  ]),
                  Row(children: [
                    for (var i = 0; i < max(3, lives); i++)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Icon(Icons.favorite,
                            size: 28,
                            color: i < lives ? Colors.pinkAccent : Colors.white24),
                      ),
                  ]),
                ]),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: LayoutBuilder(builder: (context, c) {
                        final cell = c.maxWidth / n;
                        return GestureDetector(
                          onTapDown: (d) => _tap(d.localPosition, cell),
                          child: CustomPaint(painter: BoardPainter(arrows, n)),
                        );
                      }),
                    ),
                  ),
                ),
              ),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _pill(Icons.refresh, 'Restart', () => _start(level), Colors.white24),
                const SizedBox(width: 14),
                _pill(Icons.ondemand_video, '+1 ❤  Watch ad', _watchAd, Colors.pinkAccent),
              ]),
              const SizedBox(height: 10),
              SizedBox(
                height: 54,
                child: _bannerReady && _banner != null ? AdWidget(ad: _banner!) : null,
              ),
            ]),
            if (won)
              _panel('Level cleared! ✨', 'Ready for level ${level + 1}?', [
                _pill(Icons.arrow_forward, 'Next level', _nextLevel,
                    Colors.greenAccent.shade700),
              ]),
            if (lost)
              _panel('Out of lives 💔', 'Watch a short ad to get a life back.', [
                _pill(Icons.ondemand_video, 'Watch ad  +1 ❤', _watchAd, Colors.pinkAccent),
                const SizedBox(height: 10),
                _pill(Icons.refresh, 'Retry level', () => _start(level), Colors.white24),
              ]),
          ]),
        ),
      ),
    );
  }

  Widget _pill(IconData icon, String label, VoidCallback onTap, Color color) =>
      ElevatedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: 20, color: Colors.white),
        label: Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
        ),
      );

  Widget _panel(String title, String sub, List<Widget> actions) => Positioned.fill(
        child: Container(
          color: Colors.black87,
          child: Center(
            child: Container(
              margin: const EdgeInsets.all(32),
              padding: const EdgeInsets.all(26),
              decoration: BoxDecoration(
                color: const Color(0xFF1B1F3B),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Text(sub,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white60, fontSize: 15)),
                const SizedBox(height: 22),
                ...actions,
              ]),
            ),
          ),
        ),
      );
}

class BoardPainter extends CustomPainter {
  final List<Arrow> arrows;
  final int n;
  BoardPainter(this.arrows, this.n);

  @override
  void paint(Canvas c, Size s) {
    final cell = s.width / n;
    final rect = Offset.zero & s;
    final rr = RRect.fromRectAndRadius(rect, const Radius.circular(24));
    c.drawRRect(
        rr,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1B1F3B), Color(0xFF12142B)],
          ).createShader(rect));
    c.drawRRect(
        rr,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white12);
    final dot = Paint()..color = Colors.white12;
    for (var x = 0; x < n; x++) {
      for (var y = 0; y < n; y++) {
        c.drawCircle(Offset((x + .5) * cell, (y + .5) * cell), cell * .05, dot);
      }
    }
    c.save();
    c.clipRRect(rr);
    for (final a in arrows) {
      if (a.gone && a.exit < 0) continue;
      final dx = _dx[a.dir].toDouble(), dy = _dy[a.dir].toDouble();
      final dist = a.exit < 0 ? 0.0 : a.exit * a.exit * (n + 6) * cell;
      final sh = sin(a.shake * 28) * a.shake * cell * .15;
      final off = Offset(dx * dist + (dy != 0 ? sh : 0), dy * dist + (dy == 0 ? sh : 0));
      final col = Color.lerp(a.color, Colors.redAccent, a.shake.clamp(0.0, 1.0).toDouble())!;
      Offset ctr(Point<int> p) => Offset((p.x + .5) * cell, (p.y + .5) * cell) + off;

      final path = Path()..moveTo(ctr(a.cells.first).dx, ctr(a.cells.first).dy);
      for (final p in a.cells.skip(1)) {
        path.lineTo(ctr(p).dx, ctr(p).dy);
      }
      final h = ctr(a.head);
      final v = Offset(dx, dy), perp = Offset(-dy, dx);
      final tri = Path()
        ..moveTo((h + v * cell * .46).dx, (h + v * cell * .46).dy)
        ..lineTo((h + v * cell * .02 + perp * cell * .27).dx, (h + v * cell * .02 + perp * cell * .27).dy)
        ..lineTo((h + v * cell * .02 - perp * cell * .27).dx, (h + v * cell * .02 - perp * cell * .27).dy)
        ..close();

      Paint line(double w, Color color, {double blur = 0}) => Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color
        ..maskFilter = blur > 0 ? MaskFilter.blur(BlurStyle.normal, blur) : null;

      c.drawPath(path, line(cell * .42, col.withAlpha(150), blur: cell * .18));
      c.drawPath(tri, Paint()..color = col.withAlpha(170)..maskFilter = MaskFilter.blur(BlurStyle.normal, cell * .16));
      c.drawPath(path, line(cell * .22, col));
      c.drawPath(tri, Paint()..color = col);
      c.drawPath(path, line(cell * .07, Colors.white.withAlpha(90)));
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant BoardPainter old) => true;
}
