import 'dart:convert';

import 'package:dartz/dartz.dart';
import '../../../../core/entities/valid_fiel.dart';
import '../../../../core/error/failures.dart';
import '../../../../core/network/api_client.dart';
import '../../../authentication/presentation/shared/map_exception_to_failure.dart';
import '../models/audio_model.dart';
import '../../domain/entities/audio_entity.dart';
import '../../../../shared/logger/log.dart';

abstract class IAudiosRepository {
  Future<Either<Failure, AudioModel>> fetch();
  Future<Either<Failure, ValidField>> delete(AudioEntity audio);
  Future<Either<Failure, ValidField>> requestAccess(AudioEntity audio);
}

class AudiosRepository implements IAudiosRepository {
  AudiosRepository({
    required IApiProvider? apiProvider,
  }) : _apiProvider = apiProvider;

  final IApiProvider? _apiProvider;

  @override
  Future<Either<Failure, AudioModel>> fetch() async {
    final endPoint = ['me', 'audios'].join('/');

    try {
      final response = await _apiProvider!.get(path: endPoint).parseAudios();
      return right(response);
    } catch (error, stack) {
      logError(error, stack);
      return left(MapExceptionToFailure.map(error));
    }
  }

  @override
  Future<Either<Failure, ValidField>> delete(AudioEntity audio) async {
    final endPoint = ['me', 'audios', audio.id].join('/');

    try {
      final response =
          await _apiProvider!.delete(path: endPoint).parseValidField();
      return right(response);
    } catch (error, stack) {
      logError(error, stack);
      return left(MapExceptionToFailure.map(error));
    }
  }

  @override
  Future<Either<Failure, ValidField>> requestAccess(AudioEntity audio) async {
    final endPoint = ['me', 'audios', audio.id, 'request-access'].join('/');

    try {
      final body = await _apiProvider!.post(path: endPoint);
      if (body.trim().isEmpty) return right(const ValidField());
      final data = jsonDecode(body) as Map<String, dynamic>;
      final message = data['message'] ?? data['text'];
      final success = data['success'];
      final confirmed = success == 1 || success == true || success == '1';
      if (success != null && !confirmed) {
        return left(ServerSideFormFieldValidationFailure(
            message: message is String && message.trim().isNotEmpty
                ? message
                : null));
      }
      if ((message is! String || message.trim().isEmpty) && !confirmed) {
        throw const FormatException('Audio access was not confirmed');
      }
      return right(ValidField.fromJson(data));
    } catch (error, stack) {
      logError(error, stack);
      return left(MapExceptionToFailure.map(error));
    }
  }
}

class AudioResponse {
  late final List<AudioEntity> audioList;
  late final String message;
}

extension _FutureExtension<T extends String> on Future<T> {
  Future<AudioModel> parseAudios() async {
    return then((data) async {
      final jsonData = jsonDecode(data) as Map<String, dynamic>?;
      return AudioModel.fromJson(jsonData);
    });
  }
}
