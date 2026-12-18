import 'package:flutter_test/flutter_test.dart';
import 'package:radar/models.dart';

void main() {
  test('Taxonomy.fromJson maps Chinese server labels to English by key, keeps other text', () {
    final taxonomy = Taxonomy.fromJson({
      'categories': [
        {'key': 'ai', 'label': 'AI 额度'},
        {'key': 'custom', 'label': 'Custom label'},
        {'key': 'unknown', 'label': '未知'},
      ],
      'kinds': [
        {'key': 'freebie', 'label': '白嫖福利'},
      ],
      'obtains': [
        {'key': 'free', 'label': '直接白嫖'},
      ],
      'channels': [
        {'key': 'verified', 'label': '真福利', 'categories': ['ai'], 'exclude': [], 'visible': true, 'order': 0},
        {'key': 'custom', 'label': '自定义频道', 'categories': [], 'exclude': [], 'visible': true, 'order': 1},
      ],
    });

    expect(taxonomy.labelOfCategory('ai'), 'AI credits');
    expect(taxonomy.labelOfCategory('custom'), 'Custom label');
    expect(taxonomy.labelOfCategory('unknown'), '未知');
    expect(taxonomy.labelOfKind('freebie'), 'Freebie');
    expect(taxonomy.labelOfObtain('free'), 'Instant free');
    expect(taxonomy.channels[0].label, 'True freebies');
    expect(taxonomy.channels[1].label, '自定义频道');
  });
}
