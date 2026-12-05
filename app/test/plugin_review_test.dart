import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:beacle/api/api_client.dart';
import 'package:beacle/state/app_state.dart';
import 'package:beacle/widgets/plugins_settings.dart';

void main() {
  testWidgets('a plugin card says what the plugin can do, worst first', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState()
      ..plugins = [
        {
          'id': 'x',
          'name': 'X',
          'version': '1',
          'enabled': true,
          'review': [
            {'kind': 'agent', 'level': 'info'},
            {'kind': 'http', 'level': 'warn', 'items': ['example.com']},
            {'kind': 'exec_shell', 'level': 'danger', 'items': ['bash']},
          ],
        },
      ];
    await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
      value: state,
      child: const MaterialApp(home: Scaffold(body: PluginsSettings())),
    ));
    await tester.pump();
    final shell = find.textContaining('bash');
    final send = find.textContaining('example.com');
    expect(shell, findsOneWidget);
    expect(send, findsOneWidget);
    expect(tester.getTopLeft(shell).dy, lessThan(tester.getTopLeft(send).dy), reason: 'danger is listed first');
  });

  testWidgets('Marketplace adapts its cards and keeps the install review', (tester) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = _MarketplaceState();
    addTearDown(state.dispose);
    final catalog = state.api;
    catalog.plugins = [
      {
        'id': 'kuma',
        'name': 'Uptime Kuma',
        'version': '2.0',
        'description': 'Monitor response times and receive alerts for unavailable services.',
        'tags': ['monitoring', 'uptime'],
      },
      {'name': 'Temp', 'version': '1.0', 'installed_version': '1.0'},
      {'name': 'Unavailable', 'version': '3.0', 'compatible': false, 'min_beacle': '3.0'},
    ];
    await _openMarketplace(tester, state);

    final kuma = find.text('Uptime Kuma');
    final temp = find.text('Temp');
    expect(tester.getTopLeft(kuma).dy, tester.getTopLeft(temp).dy);
    expect(tester.getTopLeft(kuma).dx, lessThan(tester.getTopLeft(temp).dx));
    final install = find.text('Install');
    expect(install, findsOneWidget);
    expect(find.text('Installed 1.0'), findsOneWidget);
    expect(find.textContaining('Beacle 3.0'), findsOneWidget);

    tester.view.physicalSize = const Size(320, 900);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(kuma).dx, tester.getTopLeft(temp).dx);
    expect(tester.getTopLeft(kuma).dy, lessThan(tester.getTopLeft(temp).dy));
    expect(tester.takeException(), isNull);

    await tester.tap(install);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(catalog.inspected, {'catalog': 'kuma', 'ref': 'test-ref'});
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('Marketplace retries a failed load and shows an empty catalog', (tester) async {
    final state = _MarketplaceState();
    addTearDown(state.dispose);
    state.api.fail = true;
    await _openMarketplace(tester, state);
    expect(find.textContaining('catalog unavailable'), findsOneWidget);
    state.api.fail = false;
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('No plugins available in the catalog.'), findsOneWidget);
    expect(find.textContaining('catalog unavailable'), findsNothing);
  });
}

Future<void> _openMarketplace(WidgetTester tester, _MarketplaceState state) async {
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(
    value: state,
    child: const MaterialApp(home: Scaffold(body: MarketplaceScreen())),
  ));
  await tester.pumpAndSettle();
}

class _MarketplaceState extends AppState {
  @override
  _CatalogApi get api => _catalog;

  final _catalog = _CatalogApi();

  @override
  void onUserAction() {}
}

class _CatalogApi extends ApiClient {
  _CatalogApi() : super('');

  List<Map<String, dynamic>> plugins = [];
  bool fail = false;
  Object? inspected;

  @override
  Future<dynamic> get(String path) async {
    expect(Uri.parse(path).path, '/api/plugins/catalog');
    if (fail) throw ApiException('catalog unavailable', 503);
    return {'ref': 'test-ref', 'plugins': plugins};
  }

  @override
  Future<dynamic> post(String path, {Object? body}) async {
    expect(path, '/api/plugins/inspect');
    inspected = body;
    return {
      'manifest': {'name': 'Uptime Kuma', 'version': '2.0'},
    };
  }
}
