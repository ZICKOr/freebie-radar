/// English labels for the site taxonomy (`/api/taxonomy`), keyed by the stable
/// wire keys. The server returns Chinese labels; the app overlays these so menus
/// (channel tabs, category chips, kind/obtain labels) are English.
///
/// Only labels that are still Chinese get replaced, so an admin who renamed a
/// channel to English keeps their text, and unknown keys fall back to the server.
const Map<String, String> categoryLabelsEn = {
  'ai': 'AI credits',
  'cloud': 'Cloud services',
  'vps': 'VPS / servers',
  'domain': 'Domains & hosting',
  'opensource': 'Open source',
  'software': 'Software licenses',
  'dev': 'Dev & engineering',
  'design': 'Design assets',
  'security': 'Security & network',
  'hardware': 'Hardware & gadgets',
  'media': 'Media memberships',
  'game': 'Games',
  'carpool': 'Group buys',
  'trade': 'Buy & sell',
  'headline': 'China headlines',
  'world': 'World headlines',
  'finance': 'Business & economy',
  'stock': 'Markets',
  'tech': 'Tech news',
  'news': 'General news',
  'goods': 'Physical deals',
  'lottery': 'Lotteries',
  'offline': 'Physical freebies',
  'invite': 'Invite codes',
  'edu': 'Education & exams',
  'pan': 'Cloud drive files',
  'course': 'Courses & tutorials',
  'other': 'Other',
};

const Map<String, String> kindLabelsEn = {
  'freebie': 'Freebie',
  'deal': 'Deal',
  'opensource': 'Open source',
  'news': 'News',
  'info': 'Industry news',
  'noise': 'Noise',
};

const Map<String, String> obtainLabelsEn = {
  'free': 'Instant free',
  'conditional': 'Conditional',
  'lottery': 'Lottery',
  'trial': 'Trial',
  'promo': 'Promo',
  'paid': 'Paid',
};

const Map<String, String> channelLabelsEn = {
  'verified': 'True freebies',
  'free': 'All freebies',
  'offline': 'Physical freebies',
  'news': 'Headlines',
  'opensource': 'Open source',
  'deal': 'Deals',
  'info': 'Industry news',
  'pan': 'Drive & courses',
};

final RegExp _cjk = RegExp(r'[\u4e00-\u9fff]');

/// Server label if it is already non-Chinese or the key is unknown, else the English label.
String englishLabel(String key, String serverLabel, Map<String, String> en) {
  if (!_cjk.hasMatch(serverLabel)) return serverLabel;
  return en[key] ?? serverLabel;
}
