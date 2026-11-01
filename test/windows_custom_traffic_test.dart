import 'package:flutter_test/flutter_test.dart';
import 'package:niran/platform/windows/windows_traffic.dart';

void main() {
  test(
    'custom traffic counts application inputs once, not chained outputs',
    () {
      final value = TrafficCounters.fromXrayInboundMetrics(
        {
          'stats': {
            'inbound': {
              'app': {'uplink': 40, 'downlink': 60},
              'helper': {'uplink': 1000, 'downlink': 1000},
            },
            'outbound': {
              'proxy': {'uplink': 100, 'downlink': 100},
              'chain': {'uplink': 100, 'downlink': 100},
            },
          },
        },
        ['app', 'app'],
      );
      expect(value.upload, 40);
      expect(value.download, 60);
    },
  );
  test(
    'multiple app input ports aggregate and missing counter is unavailable',
    () {
      final data = {
        'stats': {
          'inbound': {
            'socks': {'uplink': 2, 'downlink': 3},
            'http': {'uplink': 5, 'downlink': 7},
          },
        },
      };
      final value = TrafficCounters.fromXrayInboundMetrics(data, [
        'socks',
        'http',
      ]);
      expect(value.upload, 7);
      expect(value.download, 10);
      expect(
        () => TrafficCounters.fromXrayInboundMetrics(data, ['absent']),
        throwsFormatException,
      );
      expect(
        () => TrafficCounters.fromXrayInboundMetrics(data, []),
        throwsFormatException,
      );
    },
  );
  test(
    'invalid negative/nonintegral counters cannot corrupt persisted usage',
    () {
      for (final bad in [-1, 1.5, '7', null]) {
        expect(
          () => TrafficCounters.fromXrayInboundMetrics(
            {
              'stats': {
                'inbound': {
                  'app': {'uplink': bad, 'downlink': 0},
                },
              },
            },
            ['app'],
          ),
          throwsFormatException,
        );
      }
    },
  );
}
