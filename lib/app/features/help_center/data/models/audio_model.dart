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

    final canPlay =
        (int.tryParse(meta['download_granted'].toString()) ?? 0) == 1;
    final isRequested =
        (int.tryParse(meta['requested_by_user'].toString()) ?? 0) == 1;
    final isRequestGranted =
        (int.tryParse(meta['request_granted'].toString()) ?? 0) == 1;
    final id = data['event_id'];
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
    String utcDate = date;
    if (!RegExp(r'(Z|[+-]\d{2}:\d{2})$', caseSensitive: false)
        .hasMatch(utcDate)) {
      utcDate = '${utcDate}Z';
    }
    try {
      return DateTime.parse(utcDate).toLocal();
    } catch (e, stack) {
      logError(e, stack);
      return null;
    }
  }
}
