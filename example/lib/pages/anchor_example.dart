import 'package:audienzz_sdk_flutter/audienzz_sdk_flutter.dart';
import 'package:flutter/material.dart';

/// An anchor ad docked to the screen edge while this page is current.
///
/// [AudienzzAnchorBanner] takes no space in the layout: native docks the ad to
/// the window and makes room for it (iOS: the safe area grows, so the
/// [SafeArea] below keeps the list above it; Android: the Flutter view
/// shrinks). Leaving the page removes the anchor; returning docks it again.
///
/// "inline" shows the other mode: the anchor sits in the layout above the
/// app's own bottom navigation (a stand-in bar here) and takes space there.
class AnchorExample extends StatefulWidget {
  const AnchorExample({required this.configId, super.key});

  final String configId;

  @override
  State<AnchorExample> createState() => _AnchorExampleState();
}

class _AnchorExampleState extends State<AnchorExample> {
  final _controller = AudienzzAnchorController();
  AnchorControlStyle _control = AnchorControlStyle.collapse;
  AnchorPosition _position = AnchorPosition.bottom;
  bool _brandColors = false;
  bool _inline = false;
  bool _collapsed = false;
  final _log = <String>[];

  static String _format(Size? size) => size == null
      ? 'unknown size'
      : '${size.width.round()}x${size.height.round()}';

  void _add(String line) => setState(() {
        _log.insert(0, line);
        if (_log.length > 6) _log.removeLast();
      });

  Widget _anchor() => AudienzzAnchorBanner(
        adConfigId: widget.configId,
        controller: _controller,
        inline: _inline,
        position: _position,
        controlStyle: _control,
        colors: _brandColors
            ? const AnchorColors(
                background: AnchorColor(light: '#FFF4E5', dark: '#3A2A10'),
                tab: AnchorColor(light: '#E30613', dark: '#E30613'),
                icon: AnchorColor(light: '#FFFFFF', dark: '#FFFFFF'),
              )
            : null,
        onAdLoaded: (size) => _add('loaded ${_format(size)}'),
        onAdFailedToLoad: (e) => _add('failed ${e.code} ${e.message}'),
        onAdSizeChanged: (size) => _add('size ${_format(size)}'),
        onCollapseChanged: (collapsed) {
          _collapsed = collapsed;
          _add('collapsed $collapsed');
        },
        onClose: () => _add('closed for this session'),
        onInlineHeightChanged: (h) => _add('inline height ${h.round()}'),
      );

  @override
  Widget build(BuildContext context) => AudienzzPage(
        name: 'anchor',
        child: Scaffold(
          appBar: AppBar(title: const Text('Anchor ad')),
          // Inline: the anchor sits above the app's own bottom navigation.
          bottomNavigationBar: _inline
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _anchor(),
                    ColoredBox(
                      color: Colors.blueGrey.shade800,
                      child: SafeArea(
                        top: false,
                        child: SizedBox(
                          height: 56,
                          child: Center(
                            child: Text(
                              'App tab bar',
                              style:
                                  TextStyle(color: Colors.blueGrey.shade50),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : null,
          body: SafeArea(
            child: Column(
              children: [
                if (!_inline) _anchor(),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () => setState(() {
                        _control = AnchorControlStyle.values[
                            (_control.index + 1) %
                                AnchorControlStyle.values.length];
                      }),
                      child: Text('control: ${_control.name}'),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(() {
                        _position = _position == AnchorPosition.bottom
                            ? AnchorPosition.top
                            : AnchorPosition.bottom;
                      }),
                      child: Text('position: ${_position.name}'),
                    ),
                    OutlinedButton(
                      onPressed: () =>
                          setState(() => _brandColors = !_brandColors),
                      child:
                          Text(_brandColors ? 'system colors' : 'brand colors'),
                    ),
                    OutlinedButton(
                      onPressed: () => _controller.setCollapsed(!_collapsed),
                      child: const Text('toggle collapse'),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(() => _inline = !_inline),
                      child: Text(_inline ? 'mode: inline' : 'mode: docked'),
                    ),
                  ],
                ),
                for (final line in _log)
                  Text(line, style: const TextStyle(fontSize: 11)),
                Expanded(
                  child: ListView.builder(
                    itemCount: 40,
                    itemBuilder: (_, i) => ListTile(
                      title: Text('Row ${i + 1}'),
                      subtitle: i == 39 ? const Text('last row') : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
