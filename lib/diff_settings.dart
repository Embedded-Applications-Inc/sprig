import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How diffs are shown, shared by every tab and remembered between runs (unless [prefs] is null).
class DiffSettings extends ChangeNotifier {
  static const evenSplit = 0.5;

  final SharedPreferences? prefs;
  DiffSettings([this.prefs])
    : _sideBySide = prefs?.getBool('diffSideBySide') ?? false,
      _syntax = prefs?.getBool('diffSyntax') ?? true,
      _split = (prefs?.getDouble('diffSplit') ?? evenSplit).clamp(0.0, 1.0);

  bool _sideBySide;
  bool get sideBySide => _sideBySide;
  set sideBySide(bool v) {
    if (v == _sideBySide) return;
    _sideBySide = v;
    prefs?.setBool('diffSideBySide', v);
    notifyListeners();
  }

  /// Whether code is colored by its syntax.
  bool _syntax;
  bool get syntax => _syntax;
  set syntax(bool v) {
    if (v == _syntax) return;
    _syntax = v;
    prefs?.setBool('diffSyntax', v);
    notifyListeners();
  }

  /// The part of the width that the old version gets when side by side.
  double _split;
  double get split => _split;

  /// Moves the divider. [save] is false while it is being dragged.
  void setSplit(double v, {bool save = true}) {
    if (save) prefs?.setDouble('diffSplit', v);
    if (v == _split) return;
    _split = v;
    notifyListeners();
  }
}
