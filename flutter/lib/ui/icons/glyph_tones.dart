import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'app_glyphs.dart';

final _glyphTones = <Glyph, GlyphTone>{
  AppGlyphs.dataUsage: GlyphTone.data,
  AppGlyphs.backupRestore: GlyphTone.data,
  AppGlyphs.resources: GlyphTone.data,
  AppGlyphs.photos: GlyphTone.data,
  AppGlyphs.puzzle: GlyphTone.data,
  AppGlyphs.account: GlyphTone.data,
  AppGlyphs.cloudDownload: GlyphTone.data,
  AppGlyphs.cloudError: GlyphTone.data,
  AppGlyphs.paintbrush: GlyphTone.settings,
  AppGlyphs.language: GlyphTone.settings,
  AppGlyphs.keyboard: GlyphTone.settings,
  AppGlyphs.rules: GlyphTone.settings,
  AppGlyphs.filter: GlyphTone.settings,
  AppGlyphs.sliders: GlyphTone.settings,
  AppGlyphs.key: GlyphTone.settings,
  AppGlyphs.settings: GlyphTone.settings,
  AppGlyphs.onDemand: GlyphTone.settings,
  AppGlyphs.cpu: GlyphTone.settings,
  AppGlyphs.layers: GlyphTone.settings,
  AppGlyphs.eye: GlyphTone.settings,
  AppGlyphs.terminal: GlyphTone.settings,
  AppGlyphs.sparkle: GlyphTone.settings,
  AppGlyphs.logs: GlyphTone.system,
  AppGlyphs.gavel: GlyphTone.system,
  AppGlyphs.info: GlyphTone.system,
  AppGlyphs.code: GlyphTone.system,
  AppGlyphs.lockOpen: GlyphTone.system,
  AppGlyphs.close: GlyphTone.system,
  AppGlyphs.clock: GlyphTone.system,
  AppGlyphs.block: GlyphTone.system,
  AppGlyphs.eyeOff: GlyphTone.system,
  AppGlyphs.devices: GlyphTone.system,
  AppGlyphs.autoCheckUpdate: GlyphTone.system,
  AppGlyphs.updateChannel: GlyphTone.system,
};

GlyphTone glyphToneOf(Glyph glyph) =>
    _glyphTones[glyph] ?? GlyphTone.connection;
