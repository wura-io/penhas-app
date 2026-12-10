import 'package:flutter/material.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_svg/svg.dart';
import 'package:mobx/mobx.dart';

import '../../../../core/extension/asuka.dart';
import '../../../../core/managers/native_audio_record_services.dart';
import '../../../../shared/design_system/colors.dart';
import '../../../../shared/design_system/text_styles.dart';
import '../../../../shared/design_system/widgets/buttons/penhas_button.dart';
import '../../../authentication/presentation/shared/page_progress_indicator.dart';
import '../../../authentication/presentation/shared/snack_bar_handler.dart';
import '../../domain/entities/audio_entity.dart';
import '../../domain/entities/audio_play_tile_entity.dart';
import '../../domain/states/audio_playing.dart';
import '../../domain/states/audio_tile_action.dart';
import '../../domain/states/audios_state.dart';
import '../pages/audio/audio_play_widget.dart';
import '../pages/guardian_error_page.dart';
import 'audios_controller.dart';
import 'recovery_history_page.dart';
import 'evidence_export_page.dart';
import '../../data/services/evidence_export_service.dart';
import '../../../../core/network/api_server_configure.dart';

class AudiosPage extends StatefulWidget {
  const AudiosPage(
      {super.key,
      this.title = 'Audios',
      required this.controller,
      this.showSavedMessage = false});

  final String title;
  final AudiosController controller;
  final bool showSavedMessage;

  @override
  State<AudiosPage> createState() => _AudiosPageState();
}

class _AudiosPageState extends State<AudiosPage> with SnackBarHandler {
  List<ReactionDisposer>? _disposers;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey<RefreshIndicatorState> _refreshIndicatorKey =
      GlobalKey<RefreshIndicatorState>();
  final ValueNotifier<String?> _sheetErrorMessage = ValueNotifier(null);
  final List<AudioErrorNotice> _queuedErrors = [];

  AudiosController get controller => widget.controller;

  PageProgressState _loadState = PageProgressState.initial;
  AudioEntity? _playingAudio;
  AudioEntity? _selectingAudioMenu;
  bool _deleting = false;
  bool get _isVisible =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
      controller.initUpdatesListener();
      controller.loadPage();
      if (widget.showSavedMessage && mounted) {
        showSnackBar(
          scaffoldKey: _scaffoldKey,
          message: 'Áudio gravado e salvo em Minhas gravações',
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disposers ??= [
      _showErrorMessage(),
      _showLoadProgress(),
      _showUpdateProgress(),
      _showActionSheet(),
      _showAudioPlayStatus()
    ];
    if (_queuedErrors.isNotEmpty) _scheduleQueuedErrors();
  }

  void _scheduleQueuedErrors() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushQueuedErrors());
    WidgetsBinding.instance.scheduleFrame();
  }

  void _flushQueuedErrors() {
    if (!_isVisible || _selectingAudioMenu != null) return;
    for (final error in _queuedErrors) {
      showSnackBar(scaffoldKey: _scaffoldKey, message: error.message);
    }
    _queuedErrors.clear();
  }

  @override
  void dispose() {
    for (final d in _disposers!) {
      d();
    }
    controller.dispose();
    _sheetErrorMessage.dispose();
    _playingAudio = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ScaffoldMessenger(
      child: Scaffold(
        key: _scaffoldKey,
        appBar: AppBar(
          elevation: 0.0,
          title: const Text('Minhas gravações'),
          actions: [
            IconButton(
              tooltip: 'Avisos de recuperação',
              icon: const Icon(Icons.history),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => RecoveryHistoryPage(
                  load: () =>
                      nativeRecoveryHistory(Modular.get<IApiServerConfigure>()),
                ),
              )),
            ),
          ],
          backgroundColor: DesignSystemColors.ligthPurple,
          foregroundColor: DesignSystemColors.white,
        ),
        body: PageProgressIndicator(
          progressState: _loadState,
          progressMessage: 'Carregando...',
          child: SafeArea(
            child: Observer(
              builder: (context) => _buildBody(controller.currentState),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(AudiosState state) {
    return state.when(
      initial: () => _empty(),
      loaded: (tiles, message) => _buildInputScreen(tiles, message),
      error: (message) => GuardianErrorPage(
        message: message,
        onPressed: controller.loadPage,
      ),
    );
  }

  Widget _buildInputScreen(List<AudioPlayTileEntity> tiles, String message) {
    return Container(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.only(top: 22),
        child: RefreshIndicator(
            key: _refreshIndicatorKey,
            onRefresh: () async => controller.loadPage(),
            child: Scrollbar(
              thumbVisibility: true,
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(
                      message,
                      style: const TextStyle(fontSize: 16.0),
                    ),
                  ),
                  if (tiles.any((tile) => tile.audio.canPlay))
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 10, 16, 18),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Toque no botão de play para ouvir uma gravação.',
                          style: TextStyle(fontSize: 14, color: Colors.black87),
                        ),
                      ),
                    ),
                  ..._buildListElements(tiles),
                ],
              ),
            )),
      ),
    );
  }

  Iterable<AudioPlayWidget> _buildListElements(
      List<AudioPlayTileEntity> tiles) {
    return tiles.map(
      (audio) {
        final isPlaying =
            audio.audio.id != null && audio.audio.id == _playingAudio?.id;
        final backgroundColor = _selectingAudioMenu == audio.audio
            ? DesignSystemColors.blueyGrey
            : Colors.transparent;
        return AudioPlayWidget(
          audioPlay: audio,
          isPlaying: isPlaying,
          backgroundColor: backgroundColor,
        );
      },
    );
  }

  Widget _empty() => const SizedBox(width: 0.0, height: 0.0);

  ReactionDisposer _showErrorMessage() {
    return reaction((_) => controller.lastError, (AudioErrorNotice? error) {
      if (error == null) return;
      if (_selectingAudioMenu != null) {
        if (error.fromAudio &&
            (error.audioId != null &&
                    error.audioId == _selectingAudioMenu?.id ||
                identical(error.audio, _selectingAudioMenu))) {
          _sheetErrorMessage.value = error.message;
        } else {
          _queuedErrors.add(error);
        }
        return;
      }
      if (!_isVisible && _deleting && error.fromDeletion) return;
      _queuedErrors.add(error);
      _scheduleQueuedErrors();
    });
  }

  ReactionDisposer _showLoadProgress() {
    return reaction((_) => controller.loadState, (PageProgressState status) {
      setState(() {
        _loadState = status;
      });
    });
  }

  ReactionDisposer _showUpdateProgress() {
    return reaction((_) => controller.updateState, (PageProgressState status) {
      setState(() {
        _loadState = status;
      });
    });
  }

  ReactionDisposer _showActionSheet() {
    return reaction((_) => controller.actionSheetState,
        (AudioTileAction actionSheetState) {
      actionSheetState.when(
        initial: () {},
        notice: (message) => _showActionNotice(message),
        actionSheet: (audio) {
          final error = controller.lastError;
          _sheetErrorMessage.value = error?.fromAudio == true &&
                  (error?.audioId != null && error?.audioId == audio.id ||
                      identical(error?.audio, audio))
              ? error!.message
              : null;
          setState(() {
            _selectingAudioMenu = audio;
          });
          _actionSheet(audio);
        },
      );
    });
  }

  ReactionDisposer _showAudioPlayStatus() {
    return reaction((_) => controller.playingAudioState,
        (AudioPlaying? actionSheetState) {
      actionSheetState!.when(
        none: () => setState(() {
          _playingAudio = null;
        }),
        playing: (audio) => setState(() {
          _playingAudio = audio;
        }),
      );
    });
  }

  void _showActionNotice(String? message) {
    if (message == null || message.isEmpty) return;

    Modular.to.showDialog(
      builder: (context) => AlertDialog(
        title: const Text('Informação', style: kTextStyleAlertDialogTitle),
        content: Text(
          message,
          style: kTextStyleAlertDialogDescription,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10.0),
        ),
        actions: <Widget>[
          PenhasButton.text(
            child: const Text('Ok'),
            onPressed: () {
              Navigator.of(context).pop();
            },
          )
        ],
      ),
    );
  }

  Future<void> _confirmDelete(AudioEntity audio) async {
    if (_deleting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title:
            const Text('Apagar gravação?', style: kTextStyleAlertDialogTitle),
        content: const Text(
          'Deseja apagar este áudio? Ele deixará de aparecer em Minhas gravações.',
          style: kTextStyleAlertDialogDescription,
        ),
        actions: [
          PenhasButton.text(
            child: const Text('Cancelar'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          PenhasButton.text(
            child: const Text('Apagar'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    _scheduleQueuedErrors();
    if (confirmed != true || !mounted || _deleting) return;
    _deleting = true;
    try {
      await controller.delete(audio);
      if (!_isVisible) return;
      showSnackBar(
        scaffoldKey: _scaffoldKey,
        message: 'Esse áudio foi apagado',
      );
    } on AudioDeleteRefreshFailure {
      if (_isVisible) {
        showSnackBar(
          scaffoldKey: _scaffoldKey,
          message: 'Áudio apagado, mas não foi possível atualizar a lista.',
        );
      }
    } catch (error) {
      if (_isVisible && error is! AudioDeleteFailure) {
        showSnackBar(
          scaffoldKey: _scaffoldKey,
          message: 'Não foi possível apagar o áudio. Tente novamente.',
        );
      }
    } finally {
      _deleting = false;
    }
  }

  Future<void> _actionSheet(AudioEntity audio) async {
    final BuildContext context = _scaffoldKey.currentContext!;
    await showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => ValueListenableBuilder<String?>(
          valueListenable: _sheetErrorMessage,
          builder: (context, error, child) {
            return Container(
              padding: const EdgeInsets.only(top: 5),
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(20),
                  topRight: Radius.circular(20),
                ),
              ),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      _buildDivider(),
                      if (error?.isNotEmpty == true)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          child: Semantics(
                              identifier: 'audio-options-error',
                              liveRegion: true,
                              child: Text(error!)),
                        ),
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                            'Para solicitar o download do áudio, entre em contato com o PenhaS pelo chat ou e-mail penhas@azmina.com.br.'),
                      ),
                      if (audio.id != null)
                        ListTile(
                          leading: const Icon(Icons.ios_share),
                          title: const Text('Exportar evidências'),
                          onTap: () {
                            Navigator.of(context).pop();
                            Navigator.of(this.context)
                                .push(MaterialPageRoute<void>(
                              builder: (_) => EvidenceExportPage(
                                export: (origin) => EvidenceExportService(
                                  configuration:
                                      Modular.get<IApiServerConfigure>(),
                                ).export(audio.id!, origin),
                              ),
                            ));
                          },
                        ),
                      if (audio.id?.trim().isNotEmpty == true)
                        ListTile(
                          leading: SvgPicture.asset(
                            'assets/images/svg/tweet_action/tweet_action_delete.svg',
                          ),
                          title: const Text('Apagar'),
                          onTap: () {
                            Navigator.of(context).pop();
                            _confirmDelete(audio);
                          },
                        ),
                    ],
                  ),
                ),
              ),
            );
          }),
    ).whenComplete(() {
      if (!mounted) return;
      setState(() => _selectingAudioMenu = null);
      _sheetErrorMessage.value = null;
      controller.actionSheetState = const AudioTileAction.initial();
      _scheduleQueuedErrors();
    });
  }

  double _fullWidth() {
    return MediaQuery.of(_scaffoldKey.currentContext!).size.width;
  }

  Widget _buildDivider() {
    return Container(
      width: _fullWidth() * .2,
      height: 5,
      decoration: BoxDecoration(
        color: Theme.of(context).dividerColor,
        borderRadius: const BorderRadius.all(
          Radius.circular(10),
        ),
      ),
    );
  }
}
