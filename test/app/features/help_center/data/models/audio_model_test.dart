import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/features/help_center/data/models/audio_model.dart';
import 'package:penhas/app/features/help_center/domain/entities/audio_entity.dart';

import '../../../../../utils/json_util.dart';

void main() {
  setUp(() {});

  group('AudioModel', () {
    test('reads capture order and first-segment time, not the last segment',
        () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['recording_number'] = 7;
      data['capture_started_at'] = '2020-08-15T17:20:00Z';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.recordingNumber, 7);
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:20:00Z').toLocal());
    });

    test('accepts an explicit timezone on the first-segment time', () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '2020-08-15T17:20:00+00:00';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:20:00Z').toLocal());
    });

    test('invalid first-segment time falls back to legacy event time',
        () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = 'invalid';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:23:06Z').toLocal());
    });

    test('out-of-calendar date falls back instead of normalizing', () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '2020-08-32T17:20:00Z';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:23:06Z').toLocal());
    });

    for (final offset in ['-0300', '-03']) {
      test('accepts a valid timezone suffix $offset', () async {
        final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
        final data = (json['rows'] as List<dynamic>).first['data'];
        data['capture_started_at'] = '2020-08-15T17:20:00$offset';

        final audio = AudioModel.fromJson(json).audioList.first;
        expect(audio.createdAt,
            DateTime.parse('2020-08-15T17:20:00-03:00').toLocal());
      });
    }

    test('invalid compact capture date falls back to the legacy time',
        () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '20200832T17:20:00Z';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:23:06Z').toLocal());
    });

    test('invalid offset minutes cannot shift a capture time', () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '2020-08-15T17:20:00-0399';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:23:06Z').toLocal());
    });

    test('compact time with explicit offset remains supported', () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '2020-08-15T172000-03:00';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt,
          DateTime.parse('2020-08-15T17:20:00-03:00').toLocal());
    });

    for (final (input, expected) in [
      ('2020-08-15 17:20:00 -03:00', '2020-08-15T17:20:00-03:00'),
      ('2020-08-15T17Z', '2020-08-15T17:00:00Z'),
    ]) {
      test('accepts valid legacy timestamp $input', () async {
        final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
        final data = (json['rows'] as List<dynamic>).first['data'];
        data['capture_started_at'] = input;

        final audio = AudioModel.fromJson(json).audioList.first;
        expect(audio.createdAt, DateTime.parse(expected).toLocal());
      });
    }

    test('fractional hour is not interpreted as fractional seconds', () async {
      expect(() => DateTime.parse('2020-08-15T17.5Z'), throwsFormatException);
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final data = (json['rows'] as List<dynamic>).first['data'];
      data['capture_started_at'] = '2020-08-15T17.5Z';

      final audio = AudioModel.fromJson(json).audioList.first;
      expect(audio.createdAt, DateTime.parse('2020-08-15T17:23:06Z').toLocal());
    });

    for (final input in ['7', 'not-an-integer']) {
      test('optional recording number $input does not reject the audio list',
          () async {
        final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
        final data = (json['rows'] as List<dynamic>).first['data'];
        data['recording_number'] = input;

        final audios = AudioModel.fromJson(json).audioList;
        expect(audios.length, 2);
        expect(audios.first.recordingNumber, input == '7' ? 7 : isNull);
        expect(audios.last.id, isNotEmpty);
      });
    }

    test('a granted download without an event ID is not playable', () async {
      final json = await JsonUtil.getJson(from: 'audios/audios_fetch.json');
      final rows = json['rows'] as List<dynamic>;
      final first = rows.first as Map<String, dynamic>;
      (first['data'] as Map<String, dynamic>)['event_id'] = null;
      final parsed = AudioModel.fromJson(json).audioList.first;

      expect(parsed.id, isNull);
      expect(parsed.canPlay, isFalse);
      expect(
          parsed,
          AudioEntity(
            id: null,
            audioDuration: parsed.audioDuration,
            createdAt: parsed.createdAt,
            canPlay: false,
            isRequested: parsed.isRequested,
            isRequestGranted: parsed.isRequestGranted,
          ));
    });

    test('should return a valid list of AudioEntity from a valid Json',
        () async {
      // arrange
      final jsonData = await JsonUtil.getJson(from: 'audios/audios_fetch.json');

      final audioList = [
        AudioEntity(
          id: 'c6711926-0ca8-47fd-bed3-5a803c422904',
          audioDuration: '0m55s',
          createdAt: DateTime.parse('2020-08-15T17:23:06Z').toLocal(),
          canPlay: true,
          isRequested: false,
          isRequestGranted: false,
        ),
        AudioEntity(
          id: '6db0260b-9733-4610-9586-de5141d79c32',
          audioDuration: '2m18s',
          createdAt: DateTime.parse('2020-08-15T16:58:54Z').toLocal(),
          canPlay: false,
          isRequested: true,
          isRequestGranted: false,
        ),
      ];

      final actual =
          AudioModel(audioList: audioList, message: jsonData['message']);

      // act
      final matcher = AudioModel.fromJson(jsonData);
      // assert
      expect(actual.audioList, matcher.audioList);
      expect(actual.message, matcher.message);
    });
  });
}
