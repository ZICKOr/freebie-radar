import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:freebie_radar/design/tokens.dart';
import 'package:freebie_radar/models.dart';
import 'package:freebie_radar/theme.dart';
import 'package:freebie_radar/widgets/item_thumb.dart';
import 'package:freebie_radar/widgets/item_tile.dart';

/// List thumbnail slot: with image / no image / load failed — all three states must look identical.
///
/// Before: "image present = slot reserved, no image = left-aligned, image failed = light gray box"
/// Result: left margins misaligned, looked like half-broken image. Now all three share one 48×48 slot,
/// no-image and failed both render [CategoryGlyph], here we pin "consistent size / consistent row height /
/// failed == no-image".

void main() {
  final now = DateTime(2026, 12, 11, 10);

  group('Thumbnail slot', () {
    testWidgets('With and without image: row height identical, slot always 48×48', (tester) async {
      await _pumpTiles(tester, [
        _item(id: 1, imageUrl: 'https://radar.test/a.png'),
        _item(id: 2),
      ]);
      final tiles = find.byType(ItemTile);
      expect(tiles, findsNWidgets(2));
      expect(
        tester.getSize(tiles.at(0)).height,
        tester.getSize(tiles.at(1)).height,
        reason: 'Image presence must not change row height',
      );
      final thumbs = find.byType(ItemThumb);
      expect(thumbs, findsNWidgets(2));
      expect(tester.getSize(thumbs.at(0)), const Size(ItemThumb.size, ItemThumb.size));
    });

    testWidgets('Image slot renders Image first (cover crop), size still 48×48', (tester) async {
      await _pumpTiles(tester, [_item(id: 1, imageUrl: 'https://radar.test/a.png')]);
      // First frame hasn't hit network failure yet: slot contains actual image widget.
      final image = find.descendant(of: find.byType(ItemThumb), matching: find.byType(Image));
      expect(image, findsOneWidget);
      expect(tester.getSize(image), const Size(ItemThumb.size, ItemThumb.size));
      final widget = tester.widget<Image>(image);
      expect(widget.fit, BoxFit.cover);
      expect(widget.alignment, Alignment.center);
    });

    testWidgets('No-image and load-failed render same placeholder widget, size matches image', (tester) async {
      await _pumpTiles(tester, [
        _item(id: 1),
        _item(id: 2, imageUrl: 'https://radar.test/missing.png'),
      ]);
      // Test env: all network images fail (test HttpClient returns 400 uniformly),
      // but failure callback is real async task; must let it finish then pump to reach errorBuilder.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      final glyphs = find.byType(CategoryGlyph);
      expect(glyphs, findsNWidgets(2));
      for (var index = 0; index < 2; index += 1) {
        expect(
          tester.getSize(glyphs.at(index)),
          const Size(ItemThumb.size, ItemThumb.size),
          reason: 'No-image and failed must match image slot size',
        );
      }
      // Failed row renders exact same widget as no-image (not separate gray box),
      // and no "broken image" icon appears.
      expect(
        find.descendant(of: find.byType(ItemThumb).at(1), matching: find.byType(CategoryGlyph)),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.image_not_supported_outlined), findsNothing);
      expect(find.byType(ItemThumb), findsNWidgets(2));
    });

    testWidgets('Dark mode placeholder uses dark subtle bg + ink500 icon', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            backgroundColor: AppColors.dark.surface,
            body: ItemTile(
              item: _item(id: 1, category: 'ai'),
              read: false,
              categoryLabel: 'AI Quota',
              onTap: () {},
              now: now,
            ),
          ),
        ),
      );
      final box = tester.widget<Container>(
        find.descendant(of: find.byType(CategoryGlyph), matching: find.byType(Container)).first,
      );
      final decoration = box.decoration! as BoxDecoration;
      expect(decoration.color, AppColors.dark.thumb);
      expect(decoration.color, isNot(AppColors.dark.surfaceSubtle));
      final icon = tester.widget<Icon>(find.byIcon(Icons.auto_awesome_outlined));
      expect(icon.color, AppColors.dark.ink500);
      expect(icon.size, 22);
    });
  });

  group('Category -> Icon', () {
    test('Maps by category key, missing/empty/unknown falls back', () {
      expect(iconForCategory(category: 'game'), Icons.sports_esports_outlined);
      expect(iconForCategory(category: 'ai'), Icons.auto_awesome_outlined);
      expect(iconForCategory(category: 'software'), Icons.vpn_key_outlined);
      expect(iconForCategory(category: 'opensource'), Icons.code_outlined);
      expect(iconForCategory(category: 'vps'), Icons.dns_outlined);
      expect(iconForCategory(category: 'cloud'), Icons.cloud_outlined);
      expect(iconForCategory(category: 'hardware'), Icons.memory_outlined);
      expect(iconForCategory(category: 'domain'), Icons.language_outlined);
      expect(iconForCategory(category: 'dev'), Icons.terminal_outlined);
      expect(iconForCategory(category: 'security'), Icons.shield_outlined);
      expect(iconForCategory(category: 'design'), Icons.palette_outlined);
      expect(iconForCategory(category: 'media'), Icons.play_circle_outline);
      expect(iconForCategory(category: 'tech'), Icons.article_outlined);
      expect(iconForCategory(category: 'goods'), Icons.redeem_outlined);
      expect(iconForCategory(category: 'trade'), Icons.swap_horiz_outlined);
      expect(iconForCategory(category: 'finance'), Icons.show_chart_outlined);
      expect(iconForCategory(category: 'stock'), Icons.show_chart_outlined);
      expect(iconForCategory(category: 'carpool'), Icons.directions_car_outlined);
      expect(iconForCategory(category: 'lottery'), Icons.casino_outlined);
      // Category missing / empty / unknown: no throw, falls back to kind or generic symbol.
      expect(iconForCategory(), fallbackCategoryIcon);
      expect(iconForCategory(category: ''), fallbackCategoryIcon);
      expect(iconForCategory(category: 'not-a-real-category'), fallbackCategoryIcon);
      expect(iconForCategory(category: 'not-a-real-category', kind: 'news'), Icons.article_outlined);
    });

    test('categoryIcons covers taxonomy.ts CATEGORY_KEYS full set (no manual copy)', () {
      final keys = _categoryKeysFromTaxonomy();
      expect(keys, isNot(contains('')), reason: 'CATEGORY_KEYS parsed empty string, parse failed');
      final missing = keys.where((key) => !categoryIcons.containsKey(key)).toList();
      expect(missing, isEmpty, reason: 'These categories have no dedicated icon, would fall back: $missing');
      // 'other' explicitly uses fallback icon; any other collision with fallback means "has dedicated icon" is false.
      final fallbackCollisions = keys
          .where((key) => key != 'other' && categoryIcons[key] == fallbackCategoryIcon)
          .toList();
      expect(fallbackCollisions, isEmpty, reason: 'These categories icon equals fallback sell_outlined: $fallbackCollisions');
      expect(categoryIcons['other'], fallbackCategoryIcon);
    });
  });
}

/// Reads `CATEGORY_KEYS` directly from repo root `src/shared/taxonomy.ts`.
///
/// Deliberately not hand-copied: if backend adds category and Dart side misses icon, this fails
/// instead of relying on human review. `flutter test` cwd is `app/`, repo root is parent;
/// path wrong or parse yields 0 = immediate fail, prevents "file not found silently passes".
List<String> _categoryKeysFromTaxonomy() {
  const candidates = ['../src/shared/taxonomy.ts', '../../src/shared/taxonomy.ts'];
  File? source;
  for (final path in candidates) {
    final file = File(path);
    if (file.existsSync()) {
      source = file;
      break;
    }
  }
  if (source == null) {
    fail('Cannot read src/shared/taxonomy.ts (tried ${candidates.join(', ')}, '
        'cwd ${Directory.current.path}); flutter test must run from app/');
  }
  final text = source.readAsStringSync();
  const marker = 'export const CATEGORY_KEYS = [';
  final start = text.indexOf(marker);
  if (start < 0) fail('taxonomy.ts missing `$marker`, parse failed');
  final end = text.indexOf(']', start);
  if (end < 0) fail('CATEGORY_KEYS array missing closing `]`, parse failed');
  final keys = RegExp('"([^"]+)"')
      .allMatches(text.substring(start + marker.length, end))
      .map((match) => match.group(1)!)
      .toList(growable: false);
  if (keys.isEmpty) fail('CATEGORY_KEYS parsed 0 entries, parse failed');
  return keys;
}

RadarItem _item({required int id, String? category = 'game', String? kind = 'freebie', String? imageUrl}) {
  return RadarItem(
    id: id,
    title: 'ABC Bank "Winter Gift Grab"',
    sourceId: 'linuxdo-welfare',
    category: category,
    kind: kind,
    imageUrl: imageUrl,
    url: 'https://example.com/offer',
    summary: 'Limited claim.',
    publishedAt: DateTime(2026, 12, 11, 9, 30),
  );
}

Future<void> _pumpTiles(WidgetTester tester, List<RadarItem> items) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: Scaffold(
        backgroundColor: AppColors.light.surface,
        body: ListView(
          children: [
            for (final item in items)
              ItemTile(
                item: item,
                read: false,
                categoryLabel: 'game',
                onTap: () {},
                now: DateTime(2026, 12, 11, 10),
              ),
          ],
        ),
      ),
    ),
  );
  // Single pump: network images haven't failed yet, can see Image branch.
}