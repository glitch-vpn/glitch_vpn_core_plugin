import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glitch_vpn_core/glitch_vpn_core.dart';

import 'socks_get.dart';

/// Downloads one address past the Windows traffic block, and shows why the
/// core or the service refused.
class FetchPassCard extends StatefulWidget {
  const FetchPassCard({super.key});

  @override
  State<FetchPassCard> createState() => _FetchPassCardState();
}

class _FetchPassCardState extends State<FetchPassCard> {
  final _urlCtrl = TextEditingController(text: 'http://api.ipify.org/');
  final _serversCtrl = TextEditingController();
  bool? _supported;
  bool _busy = false;
  String? _result;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCapability());
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _serversCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCapability() async {
    final supported = await GlitchVpnCore.fetchPassSupported();
    if (mounted) setState(() => _supported = supported);
  }

  Future<void> _fetch() async {
    final url = Uri.tryParse(_urlCtrl.text.trim());
    if (url == null || url.host.isEmpty) return;
    if (url.scheme != 'http') {
      setState(() => _result = 'http URLs only');
      return;
    }
    setState(() {
      _busy = true;
      _result = null;
    });
    String result;
    try {
      final pass = await GlitchVpnCore.openFetchPass(
        url.host,
        url.port,
        servers: _serversCtrl.text
            .split(RegExp(r'[\s,]+'))
            .where((server) => server.isNotEmpty)
            .toList(),
      );
      result = await socksGet(
        port: pass.port,
        user: pass.user,
        password: pass.password,
        url: url,
        describeRefusal: (code) => FetchPassReply.fromCode(code).name,
      );
    } on PlatformException catch (e) {
      result = '${e.code}: ${e.message ?? ''}';
    } catch (e) {
      result = 'error: $e';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Fetch pass (Windows)',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const Text(
            'One download outside the tunnel while the traffic block is on and '
            'kept. It needs a profile or release example against an installed '
            'service.',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
          Text(
            _supported == null
                ? 'fetchPass: …'
                : 'fetchPass: ${_supported! ? 'yes' : 'no'}',
            style: const TextStyle(fontSize: 11, color: Colors.grey),
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'GET past the block',
                    hintText: 'http://host/path',
                    isDense: true,
                  ),
                ),
              ),
              TextButton(
                onPressed: _busy ? null : _fetch,
                child: const Text('Fetch'),
              ),
            ],
          ),
          TextField(
            controller: _serversCtrl,
            decoration: const InputDecoration(
              labelText: 'Chosen DNS servers, separated by commas',
              hintText: 'empty: nobody chose one',
              isDense: true,
            ),
          ),
          if (_result != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                _result!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
        ],
      ),
    ),
  );
}
