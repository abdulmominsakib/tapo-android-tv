import 'package:flutter_test/flutter_test.dart';
import 'package:topo_tv/api/tapo_cloud.dart';

void main() {
  group('parseUtcOffset', () {
    test('parses positive offset with minutes', () {
      expect(parseUtcOffset('UTC+05:30'), const Duration(hours: 5, minutes: 30));
    });

    test('parses negative offset', () {
      expect(parseUtcOffset('UTC-08:00'), const Duration(hours: -8));
    });

    test('parses single-digit hour without minutes', () {
      expect(parseUtcOffset('UTC+1'), const Duration(hours: 1));
    });

    test('falls back to zero for garbage or null', () {
      expect(parseUtcOffset('garbage'), Duration.zero);
      expect(parseUtcOffset(''), Duration.zero);
      expect(parseUtcOffset(null), Duration.zero);
    });
  });

  group('parseRecordingDates', () {
    test('deduplicates, sorts descending and ignores non-map entries', () {
      final result = {
        'playback': {
          'search_results': [
            'not-a-map',
            42,
            {
              'search_results_1': {'date': '20261205'},
              'search_results_2': {'date': '20261208'},
              'bad_entry': 'ignored',
            },
            {
              'search_results_3': {'date': '20261205'},
              'search_results_4': {'date': '20261206'},
              'search_results_5': {'date': ''},
            },
          ],
        },
      };
      expect(parseRecordingDates(result), ['20261208', '20261206', '20261205']);
    });

    test('returns empty list when search_results is missing', () {
      expect(parseRecordingDates(<String, dynamic>{}), isEmpty);
    });
  });

  group('parseRecordingClips', () {
    test('parses int and string times, skips invalid spans and sorts by start', () {
      final result = {
        'playback': {
          'search_video_results': [
            'ignored',
            {
              'search_video_results_1': {
                'startTime': '1700001000',
                'endTime': '1700001120',
                'vedio_type': 2,
              },
              'search_video_results_2': {
                'startTime': 1700000500,
                'endTime': 1700000500, // end == start -> skip
                'vedio_type': 1,
              },
              'search_video_results_3': {
                'startTime': 1700000600,
                'endTime': 1700000550, // end < start -> skip
                'vedio_type': 1,
              },
              'search_video_results_4': {
                'startTime': 1700000000,
                'endTime': 1700001800,
                'vedio_type': '1',
              },
            },
          ],
        },
      };
      final clips = parseRecordingClips(result);
      expect(clips.length, 2);
      expect(clips[0].start, 1700000000);
      expect(clips[0].end, 1700001800);
      expect(clips[0].duration, 1800);
      expect(clips[0].type, 1);

      expect(clips[1].start, 1700001000);
      expect(clips[1].end, 1700001120);
      expect(clips[1].duration, 120);
      expect(clips[1].type, 2);
    });
  });
}
