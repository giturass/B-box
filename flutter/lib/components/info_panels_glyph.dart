import 'package:prism_ui/icons/glyph.dart';

// B-box's boxy information-panels glyph, drawn on the shared 24px glyph grid.
const infoPanelsGlyph = Glyph([
  GlyphBox(3.4, 3.4, 20.6, 20.6, 2.6),
  GlyphCircle(7.8, 8.3, 1.15, role: GlyphRole.detail, solid: true),
  GlyphPolyline([
    GlyphVertex(7.8, 11.7),
    GlyphVertex(7.8, 16),
  ], role: GlyphRole.detail),
  GlyphPolyline([
    GlyphVertex(11.6, 8.4),
    GlyphVertex(16.6, 8.4),
  ], role: GlyphRole.detail),
  GlyphPolyline([
    GlyphVertex(11.6, 12.2),
    GlyphVertex(16.6, 12.2),
  ], role: GlyphRole.detail),
  GlyphPolyline([
    GlyphVertex(11.6, 16),
    GlyphVertex(15, 16),
  ], role: GlyphRole.detail),
], matchTextDirection: true);
