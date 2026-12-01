import 'models.dart';

const defaultRepoUrl =
    'https://github.com/kojima-ui/bloom-factory/releases/latest/download/bex-factory.json';

const pluginTypes = {
  'content-resolver': 'Music source',
  'content-importer': 'Playlist importer',
  'chart-provider': 'Charts',
  'lyrics-provider': 'Lyrics',
  'search-suggestion-provider': 'Search suggestions',
};

final _safeId = RegExp(r'^[A-Za-z0-9_-][A-Za-z0-9._-]{0,127}$');

bool isHttps(String? url) {
  final u = Uri.tryParse(url ?? '');
  return u != null && u.scheme == 'https' && u.host.isNotEmpty;
}

class PluginInfo {
  const PluginInfo(this.id, this.name, this.type, this.version, this.description, this.url);
  final String id, name, type, version, description, url;

  String get typeLabel => pluginTypes[type] ?? type;

  Json toJson() => {
    'id': id,
    'name': name,
    'type': type,
    'version': version,
    'description': description,
    'download_url': url,
  };
}

/// A list of plugins published at a JSON address.
class PluginRepo {
  const PluginRepo(this.url, this.name, this.description, this.date, this.plugins);
  final String url, name, description, date;
  final List<PluginInfo> plugins;

  /// Reads repository JSON, leaving out entries that are not safe to install.
  static PluginRepo parse(dynamic json, String url) {
    if (json is! Map || json['plugins'] is! List) {
      throw const FormatException('This link is not a plugin repository');
    }
    String text(dynamic v, int max) {
      final s = v is String ? v.trim() : '';
      return s.length > max ? s.substring(0, max) : s;
    }

    final seen = <String>{};
    final plugins = <PluginInfo>[];
    for (final p in (json['plugins'] as List).take(200)) {
      if (p is! Map) continue;
      final id = text(p['id'], 200), type = text(p['type'], 60);
      final link = p['download_url'];
      if (!_safeId.hasMatch(id) || id.contains('..') || !pluginTypes.containsKey(type)) continue;
      if (link is! String || !isHttps(link) || !seen.add(id)) continue;
      final name = text(p['name'], 80);
      plugins.add(
        PluginInfo(
          id,
          name.isEmpty ? id : name,
          type,
          text('${p['version'] ?? ''}', 20),
          text(p['description'], 300),
          link,
        ),
      );
    }
    if (plugins.isEmpty) throw const FormatException('No supported plugins in this repository');
    final name = text(json['name'], 80);
    return PluginRepo(
      url,
      name.isEmpty ? Uri.parse(url).host : name,
      text(json['description'], 300),
      text(json['generated_at'], 40).split('T').first,
      plugins,
    );
  }

  Json toJson() => {
    'url': url,
    'name': name,
    'description': description,
    'generated_at': date,
    'plugins': [for (final p in plugins) p.toJson()],
  };
}

/// True when [offered] is a higher whole-number version than [installed].
bool newerPlugin(String offered, String installed) {
  final a = int.tryParse(offered), b = int.tryParse(installed);
  return a != null && b != null && a > b;
}
