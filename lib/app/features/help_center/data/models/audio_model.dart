import 'package:equatable/equatable.dart';
import '../../../../shared/logger/log.dart';
import '../../domain/entities/audio_entity.dart';

class AudioModel extends Equatable {
  const AudioModel({required this.audioList, required this.message});

  factory AudioModel.fromJson(Map<String, dynamic>? json) {
    final message = json?['message'] as String? ?? '';
    final rows = json?['rows'] as List<dynamic>? ?? [];

    final audioList = rows
        .map((e) => e as Map<String, dynamic>)
        .map((e) => _AudioModelParseData.parseEntity(e))
        .toList();

    return AudioModel(audioList: audioList, message: message);
  }

  final List<AudioEntity> audioList;
  final String message;
  @override
  List<Object?> get props => [audioList, message];
}

class _AudioModelParseData {
  static AudioEntity parseEntity(Map<String, dynamic> json) {
    final meta = json['meta'] as Map<String, dynamic>;
    final data = json['data'] as Map<String, dynamic>;

    final id = data['event_id'];
    final canPlay = id is String &&
        id.trim().isNotEmpty &&
        (int.tryParse(meta['download_granted'].toString()) ?? 0) == 1;
    final isRequested =
        (int.tryParse(meta['requested_by_user'].toString()) ?? 0) == 1;
    final isRequestGranted =
        (int.tryParse(meta['request_granted'].toString()) ?? 0) == 1;
    final captureStartedAt = data['capture_started_at'];
    final lastCreatedAt = data['last_cliente_created_at'];
    final createdAt = (captureStartedAt is String
            ? _AudioModelParseData.parseDate(captureStartedAt)
            : null) ??
        (lastCreatedAt is String
            ? _AudioModelParseData.parseDate(lastCreatedAt)
            : null);
    final number = data['recording_number'];

    return AudioEntity(
      id: id as String?,
      audioDuration: data['audio_duration'] as String?,
      createdAt: createdAt,
      recordingNumber: number is int
          ? number
          : number is String
              ? int.tryParse(number)
              : null,
      canPlay: canPlay,
      isRequested: isRequested,
      isRequestGranted: isRequestGranted,
    );
  }

  static DateTime? parseDate(String date) {
    final timestamp = RegExp(
      r'^(\d{4})(?:-(\d{2})-(\d{2})|(\d{2})(\d{2}))[Tt ](\d{2})(?::?(\d{2}))?(?::?(\d{2}))?(?:[.,](\d+))? ?(Z|[+-]\d{2}(?::?\d{2})?)?$',
      caseSensitive: false,
    ).firstMatch(date);
    if (timestamp == null) return null;
    final year = int.parse(timestamp[1]!);
    final month = int.parse(timestamp[2] ?? timestamp[4]!);
    final day = int.parse(timestamp[3] ?? timestamp[5]!);
    final checked = DateTime.utc(year, month, day);
    if (checked.year != year ||
        checked.month != month ||
        checked.day != day ||
        int.parse(timestamp[6]!) > 23 ||
        (timestamp[7] != null && int.parse(timestamp[7]!) > 59) ||
        (timestamp[8] != null && int.parse(timestamp[8]!) > 59)) {
      return null;
    }
    String utcDate = date;
    final zone = timestamp[10];
    if (zone != null && zone.toUpperCase() != 'Z') {
      final offset = RegExp(r'^([+-])(\d{2})(?::?(\d{2}))?$').firstMatch(zone)!;
      if (int.parse(offset[2]!) > 23 || int.parse(offset[3] ?? '00') > 59) {
        return null;
      }
      utcDate =
          '${date.substring(0, date.length - zone.length).trimRight()}${offset[1]}${offset[2]}:${offset[3] ?? '00'}';
    } else if (zone == null) {
      utcDate = '${utcDate}Z';
    } else {
      utcDate = '${date.substring(0, date.length - zone.length).trimRight()}Z';
    }
    try {
      return DateTime.parse(utcDate).toLocal();
    } catch (e, stack) {
      logError(e, stack);
      return null;
    }
  }
}
