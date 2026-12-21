import 'vpn_engine.dart';

final sessionChangeIdentifier = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final sessionEngineNames = Set<String>.unmodifiable(
  VpnEngine.values.map((engine) => engine.name),
);
