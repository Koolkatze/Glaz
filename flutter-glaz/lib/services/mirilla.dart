import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../frame/link.dart';
import '../frame/protocol.dart';
import '../settings.dart';

/// A picture of the phone's screen: [width] x [height] shades 0..3, a
/// byte a pixel, row by row (MirillaQuantizer.java).
class MirillaFrame {
  MirillaFrame(this.width, this.height, this.shades);
  final int width;
  final int height;
  final Uint8List shades;

  /// The bytes "glaz/mirilla/frames" carries: width, height, the shades.
  /// Null for the empty array that says the capture stopped, or for bytes
  /// that do not add up.
  static MirillaFrame? parse(Uint8List bytes) {
    if (bytes.length < 2) return null;
    final w = bytes[0];
    final h = bytes[1];
    if (w < 2 || w.isOdd || h < 1 || bytes.length != 2 + w * h) return null;
    return MirillaFrame(w, h, Uint8List.sublistView(bytes, 2));
  }
}

/// The sizes the phone sends, wide x high: both 16:9 and both drawn four
/// times as big inside what the wearer sees, 640x340.
const mirillaSizes = <String, (int, int)>{
  '128x72': (128, 72),
  '96x54': (96, 54),
};

/// Shades 1..3 are palette indices offset + 1..offset + 3 on the glasses
/// (apps/mirilla/mirilla.lua): DARKGREEN, GREEN, LIGHTGREEN; BROWN, ORANGE,
/// YELLOW; NIGHTBLUE, SEABLUE, SKYBLUE.
const mirillaPalettes = <String, int>{'green': 8, 'amber': 5, 'blue': 11};

/// The size set in Menu > Mirilla.
(int, int) mirillaSize(Settings s) =>
    mirillaSizes[s.config('mirilla', 'size')] ?? mirillaSizes['128x72']!;

/// The palette offset for the colours set in Menu > Mirilla.
int mirillaPalette(Settings s) =>
    mirillaPalettes[s.config('mirilla', 'colors')] ?? mirillaPalettes['green']!;

/// The rows of [shades] that differ from [shown], as Mirilla takes them: a
/// mask of (height + 7) ~/ 8 bytes, a bit a row, row 0 the high bit of the
/// first, then width / 2 bytes for each row whose bit is set -- two pixels
/// a byte, a nibble each, the left pixel in its high two bits. Every row
/// when [shown] is null; null when no row changed.
Uint8List? mirillaRows(
  Uint8List shades,
  Uint8List? shown,
  int width,
  int height,
) {
  final mask = Uint8List((height + 7) ~/ 8);
  final body = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    final o = y * width;
    if (shown != null) {
      var same = true;
      for (var i = 0; i < width && same; i++) {
        same = shades[o + i] == shown[o + i];
      }
      if (same) continue;
    }
    mask[y >> 3] |= 0x80 >> (y & 7);
    final row = Uint8List(width ~/ 2);
    for (var x = 0; x < width; x += 2) {
      row[x >> 1] = ((shades[o + x] & 3) << 2) | (shades[o + x + 1] & 3);
    }
    body.add(row);
  }
  if (body.isEmpty) return null;
  return Uint8List.fromList([...mask, ...body.takeBytes()]);
}

/// Android's screen capture, through "glaz/mirilla" (Mirilla.kt).
abstract class MirillaPort {
  static MirillaPort platform = _ChannelCapture();

  /// True once capturing at [width] x [height]. Android asks the user
  /// first, and only with glaz on screen.
  Future<bool> start(int width, int height);
  Future<void> resize(int width, int height);
  Future<void> stop();

  /// width, height, then the shades; an empty array when it stopped.
  Stream<Uint8List> get frames;
}

class _ChannelCapture implements MirillaPort {
  static const _calls = MethodChannel('glaz/mirilla');
  static final _events = const EventChannel(
    'glaz/mirilla/frames',
  ).receiveBroadcastStream().cast<Uint8List>();

  @override
  Stream<Uint8List> get frames => _events;

  @override
  Future<bool> start(int width, int height) async {
    if (!Platform.isAndroid) return false;
    final ok = await _calls.invokeMethod<bool>('start', {
      'width': width,
      'height': height,
    });
    return ok == true;
  }

  @override
  Future<void> resize(int width, int height) =>
      _calls.invokeMethod('resize', {'width': width, 'height': height});

  @override
  Future<void> stop() => _calls.invokeMethod('stop');
}

/// The phone's screen on the glasses (apps/mirilla/mirilla.lua,
/// apps/mirilla/README.md). The user starts the capture on the phone,
/// which Android asks about; the module asks with MIRILLA [1] when it comes
/// on screen and says [0] when it goes. Meanwhile the phone sends the rows
/// that changed, one frame at a time, as Flipper's (services/flipper.dart):
/// the next only once the glasses answer [2, seq] for the last. Frames the
/// glasses could not keep up with are skipped, never queued.
class MirillaMirror extends ChangeNotifier {
  MirillaMirror(
    this.link,
    this.settings, {
    MirillaPort? port,
    void Function(List<int>)? send,
  }) : port = port ?? MirillaPort.platform,
       _send = send ?? ((b) => link.send(moduleCall, b, log: false));

  final FrameLink link;
  final Settings settings;
  final MirillaPort port;
  final void Function(List<int>) _send;

  /// No answer from the glasses this long: they get every row again.
  static const answerWait = Duration(milliseconds: 1500);

  /// What the glasses show while the phone is not capturing.
  static const askOnPhone = 'Start Mirilla on the phone: Menu > Mirilla';

  static const _prefix = 'mirilla\n';

  /// The screen is being captured: the user said yes on the phone.
  bool capturing = false;

  /// What is going on, for the phone's screen.
  String state = 'off';

  /// Frames the glasses took in the last second, for the phone's screen.
  int fps = 0;

  bool _wanted = false;
  StreamSubscription<Uint8List>? _frames;
  Timer? _meter;
  int _taken = 0;
  (int, int)? _size;

  MirillaFrame? _latest; // the newest picture
  Uint8List? _shown; // what the glasses have
  int _shownWidth = 0;
  int _shownHeight = 0;
  int _shownPalette = -1;
  MirillaFrame? _inFlight; // sent as _seq, not answered yet
  int _inFlightPalette = -1;
  int _seq = 0;
  Timer? _answer;

  void attach() {
    link.events.listen(onEvent);
    link.addListener(() {
      if (link.state != LinkState.connected) {
        _wanted = false;
        _forget();
      }
    });
    settings.addListener(_settingsChanged);
  }

  /// A message from the glasses; only MIRILLA's are this service's.
  void onEvent(List<int> m) {
    if (m.isEmpty || m[0] != mirilla || m.length < 2) return;
    switch (m[1]) {
      case 1:
        _want();
      case 0:
        _wanted = false;
        _forget();
      case 2:
        if (m.length > 2) _takenAs(m[2]);
    }
  }

  void _want() {
    _wanted = true;
    // the glasses start blank: every row again
    _forget();
    if (!settings.serviceOn('mirilla')) {
      _say('Mirilla is off in glaz');
      return;
    }
    if (!capturing) {
      _say(askOnPhone);
      return;
    }
    _pump();
  }

  void _forget() {
    _answer?.cancel();
    _inFlight = null;
    _shown = null;
    _shownPalette = -1;
  }

  void _say(String text) {
    _send([..._prefix.codeUnits, ...'s$text'.codeUnits]);
  }

  /// Asks Android to capture the screen -- it asks the user -- and puts
  /// Mirilla on the glasses. False when there was no yes.
  Future<bool> start() async {
    if (capturing) return true;
    if (!settings.serviceOn('mirilla')) {
      state = 'Mirilla is off in More > Services';
      notifyListeners();
      return false;
    }
    final size = mirillaSize(settings);
    state = 'asking Android';
    notifyListeners();
    bool ok;
    try {
      ok = await port.start(size.$1, size.$2);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      state = 'not capturing: Android said no';
      notifyListeners();
      return false;
    }
    _size = size;
    capturing = true;
    state = 'capturing';
    _frames ??= port.frames.listen(_onBytes);
    _meter ??= Timer.periodic(const Duration(seconds: 1), (_) => _measure());
    notifyListeners();
    if (link.connected) {
      if (_wanted) {
        _forget();
        _pump();
      } else {
        await link.openModule('mirilla');
      }
    }
    return true;
  }

  Future<void> stop() async {
    try {
      await port.stop();
    } catch (_) {}
    _stopped();
  }

  void _stopped() {
    if (!capturing && _frames == null) return;
    capturing = false;
    _frames?.cancel();
    _frames = null;
    _meter?.cancel();
    _meter = null;
    _latest = null;
    fps = 0;
    _forget();
    state = 'off';
    notifyListeners();
    if (_wanted) _say(askOnPhone);
  }

  void _onBytes(Uint8List bytes) {
    final f = MirillaFrame.parse(bytes);
    if (f == null) {
      // Android stopped it: its own Stop sharing, or the notification's
      if (bytes.isEmpty) _stopped();
      return;
    }
    _latest = f;
    _pump();
  }

  /// Sends the glasses what changed, unless they still owe an answer.
  void _pump() {
    final f = _latest;
    if (!_wanted || !capturing || _inFlight != null || f == null) return;
    final palette = mirillaPalette(settings);
    final sameSize = f.width == _shownWidth && f.height == _shownHeight;
    var rows = mirillaRows(
      f.shades,
      sameSize ? _shown : null,
      f.width,
      f.height,
    );
    if (rows == null) {
      if (palette == _shownPalette) return;
      // no row changed, the colours did: a frame of no rows
      rows = Uint8List((f.height + 7) ~/ 8);
    }
    _seq = (_seq + 1) & 0xFF;
    _inFlight = f;
    _inFlightPalette = palette;
    _send([
      ..._prefix.codeUnits,
      0x66, // f
      _seq,
      f.width ~/ 2,
      f.height,
      palette,
      ...rows,
    ]);
    _answer?.cancel();
    _answer = Timer(answerWait, () {
      // lost on the way, or the glasses were busy: start over
      _forget();
      _pump();
    });
  }

  void _takenAs(int seq) {
    final f = _inFlight;
    if (f == null || seq != _seq) return;
    _answer?.cancel();
    _shown = f.shades;
    _shownWidth = f.width;
    _shownHeight = f.height;
    _shownPalette = _inFlightPalette;
    _inFlight = null;
    _taken++;
    _pump();
  }

  void _measure() {
    fps = _taken;
    _taken = 0;
    notifyListeners();
  }

  /// A new size goes to the capture; new colours go with the next frame,
  /// or at once in a frame of no rows.
  void _settingsChanged() {
    if (capturing) {
      final size = mirillaSize(settings);
      if (size != _size) {
        _size = size;
        unawaited(port.resize(size.$1, size.$2).catchError((_) {}));
      }
    }
    _pump();
  }
}
