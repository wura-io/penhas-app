import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';

import '../../../../core/error/failures.dart';
import '../../../../core/extension/asuka.dart';
import '../../../../shared/design_system/widgets/buttons/penhas_button.dart';
import '../../domain/entities/tweet_entity.dart';
import '../../domain/usecases/feed_use_cases.dart';

abstract class ITweetController {
  Future<void> like(TweetEntity tweet);
  Future<void> reply(TweetEntity tweet);
  Future<void> delete(TweetEntity tweet);
  Future<void> report(TweetEntity tweet);
  Future<void> detail(TweetEntity tweet, {String? commentId});
  Future parent(String parentId);
}

class TweetController implements ITweetController {
  TweetController({
    required FeedUseCases useCase,
  }) : _useCase = useCase;

  final FeedUseCases _useCase;

  @override
  Future<void> like(TweetEntity tweet) async {
    if (tweet.meta.liked) {
      await _useCase.unlike(tweet);
    } else {
      await _useCase.like(tweet);
    }
  }

  @override
  Future<void> reply(TweetEntity tweet) async {
    Modular.to.pushNamed('/mainboard/reply', arguments: tweet);
  }

  @override
  Future<void> delete(TweetEntity tweet) async {
    await _useCase.delete(tweet);
  }

  @override
  Future<void> report(TweetEntity tweet) async {
    final dialogSession = await _useCase.captureReportSession();
    return Modular.to.showDialog(
      builder: (context) {
        final TextEditingController controller = TextEditingController();

        return AlertDialog(
          title: const Text('Denunciar'),
          content: TextFormField(
            maxLengthEnforcement: MaxLengthEnforcement.enforced,
            controller: controller,
            maxLength: 500,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText: 'Informe o motivo de denúncia deste post',
              filled: true,
            ),
          ),
          actions: <Widget>[
            PenhasButton.text(
              child: const Text('Fechar'),
              onPressed: () {
                Navigator.of(context).pop();
              },
            ),
            PenhasButton.text(
              child: const Text('Enviar'),
              onPressed: () async {
                if (dialogSession == null) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content:
                        Text('A sessão mudou. A denúncia não foi enviada.'),
                  ));
                  return;
                }
                final result = await _useCase.report(tweet, controller.text,
                    expectedSession: dialogSession);
                if (!context.mounted) return;
                result.fold(
                  (failure) => ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(failure is ServerSideSessionFailed ||
                              failure is SessionTransitionFailure
                          ? 'A sessão mudou. A denúncia não foi enviada.'
                          : 'Não foi possível enviar a denúncia. Tente novamente.'),
                    ),
                  ),
                  (_) => Navigator.of(context).pop(),
                );
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Future<void> detail(TweetEntity tweet, {String? commentId}) async {
    Modular.to.pushNamed(
      '/mainboard/tweet/${tweet.id}?comment_id=$commentId',
      arguments: tweet,
    );
  }

  @override
  Future parent(String parentId) async {
    return Modular.to.pushNamed('/mainboard/tweet/$parentId');
  }
}
