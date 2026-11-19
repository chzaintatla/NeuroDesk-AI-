import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';

void main() {
  group('now playing card', () {
    test('a media result carries its state and buttons for the card', () {
      final out = mediaTaskOutput({
        'content': 'Playing: **lofi** (playing at 1:30, volume 60%).',
        'meta': {
          'kind': 'browser_media',
          'state': {'title': 'lofi', 'playing': true, 'time': 90, 'duration': 3600, 'muted': false},
          'actions': [{'label': 'Mute', 'action': 'mute'}],
        },
      })!;
      expect(out.startsWith('__media:'), isTrue);
      final data = jsonDecode(out.substring('__media:'.length).split('\n')[0]) as Map;
      expect((data['state'] as Map)['title'], 'lofi');
      expect(out.split('\n').last, contains('Playing'));
    });

    test('any other message is left alone', () {
      expect(mediaTaskOutput({'content': 'hi', 'meta': {'kind': 'browser_results'}}), isNull);
      expect(mediaTaskOutput({'content': 'hi'}), isNull);
      expect(mediaTaskOutput({'content': 'x', 'meta': {'kind': 'browser_media'}}), isNull); // no state: nothing to draw
    });
  });
}
