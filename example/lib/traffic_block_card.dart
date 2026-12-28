import 'dart:async';

import 'package:flutter/material.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';
import 'package:glitch_vpn_core/vpn_traffic_block_channel.dart';

/// Turns the Windows traffic block on, with or without a keep, and can leave
/// local networks blocked. Reads 601 from [GlitchVpnCore.onTrafficBlockChanged],
/// counts `awaitingKeep` down, and sends that trial back from Keep.
class TrafficBlockCard extends StatefulWidget {
  const TrafficBlockCard({super.key});

  @override
  State<TrafficBlockCard> createState() => _TrafficBlockCardState();
}

class _TrafficBlockCardState extends State<TrafficBlockCard> {
  final _core = GlitchVpnCore.instance;
  StreamSubscription<TrafficBlockEvent>? _events;
  Timer? _tick;
  int? _left;
  int? _armedKeep;
  int? _armedTrial;
  TrafficBlockResult? _result;
  bool? _supported;
  bool _localNetworks = true;
  bool _busy = false;
  String? _callError;

  @override
  void initState() {
    super.initState();
    _events = _core.onTrafficBlockChanged.listen(_onEvent);
    _arm(_core.trafficBlock);
    unawaited(_loadCapability());
  }

  @override
  void dispose() {
    _tick?.cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  Future<void> _loadCapability() async {
    final supported = await GlitchVpnCore.trafficBlockSupported();
    if (mounted) setState(() => _supported = supported);
  }

  void _onEvent(TrafficBlockEvent event) {
    if (!mounted) return;
    _arm(event);
    setState(() {});
  }

  void _arm(TrafficBlockEvent? event) {
    final keep = event?.awaitingKeep;
    final trial = event?.trial;
    if (keep == _armedKeep && trial == _armedTrial) return;
    _armedKeep = keep;
    _armedTrial = trial;
    _tick?.cancel();
    _left = keep;
    if (keep == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        final n = _left;
        if (n == null || n <= 1) {
          _left = 0;
          _tick?.cancel();
          _tick = null;
        } else {
          _left = n - 1;
        }
      });
    });
  }

  Future<void> _call(Future<TrafficBlockResult> Function() send) async {
    setState(() {
      _busy = true;
      _callError = null;
    });
    try {
      final result = await send();
      if (mounted) setState(() => _result = result);
    } catch (e) {
      if (mounted) setState(() => _callError = e.runtimeType.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _eventText(TrafficBlockEvent event) =>
      'on: ${event.on}'
      '  localNetworks: ${event.localNetworks}'
      '  error: ${event.error ?? ''}'
      '  awaitingKeep: ${event.awaitingKeep ?? ''}'
      '  trial: ${event.trial ?? ''}'
      '  notKept: ${event.notKept}'
      '  linkRelay: ${event.linkRelay}';

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ValueListenableBuilder<TrafficBlockEvent?>(
          valueListenable: _core.trafficBlockListenable,
          builder: (context, event, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Traffic block (Windows)',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const Text(
                  'A debug build runs the core in-process, where '
                  'SetTrafficBlock answers noService and no 601 comes. '
                  'The hands-on check needs a profile or release example '
                  'against an installed service.',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
                Text(
                  _supported == null
                      ? 'trafficBlock: …'
                      : 'trafficBlock: ${_supported! ? 'yes' : 'no'}',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('localNetworks'),
                    Switch(
                      value: _localNetworks,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _localNetworks = value),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _call(
                              () => GlitchVpnCore.setTrafficBlock(
                                on: true,
                                localNetworks: _localNetworks,
                              ),
                            ),
                      child: const Text('Turn on'),
                    ),
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _call(
                              () => GlitchVpnCore.setTrafficBlock(
                                on: true,
                                localNetworks: _localNetworks,
                                keepWithinSeconds: 15,
                              ),
                            ),
                      child: const Text('Turn on (15s keep)'),
                    ),
                    FilledButton(
                      onPressed: _busy || event?.trial == null
                          ? null
                          : () => _call(
                              () => GlitchVpnCore.setTrafficBlock(
                                on: true,
                                localNetworks: event!.localNetworks,
                                keepTrial: event.trial,
                              ),
                            ),
                      child: const Text('Keep'),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => _call(
                              () => GlitchVpnCore.setTrafficBlock(
                                on: false,
                                localNetworks: _localNetworks,
                              ),
                            ),
                      child: const Text('Turn off'),
                    ),
                  ],
                ),
                if (_left != null) ...[
                  const SizedBox(height: 8),
                  Text('awaiting keep: ${_left}s'),
                ],
                const SizedBox(height: 8),
                Text(
                  'last result: ${_result?.name ?? '-'}'
                  '${_callError == null ? '' : '  $_callError'}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  event == null ? 'no 601 yet' : _eventText(event),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
