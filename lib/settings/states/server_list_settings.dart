import 'package:bloc/bloc.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import 'package:logging/logging.dart';

import '../../app/states/app.dart';
import '../../cloudtube/direct.dart' show ctIsDirectUrl;
import '../../globals.dart';
import '../models/db/server.dart';

part 'server_list_settings.freezed.dart';

const pingTimeout = 3;

enum PublicServerErrors { none, couldNotGetList }

final log = Logger('ManagerServerView');

class ServerListSettingsCubit extends Cubit<ServerListSettingsState> {
  final AppCubit appCubit;

  ServerListSettingsCubit(super.initialState, this.appCubit) {
    refreshServers();
  }

  upsertServer(Server server) async {
    await db.upsertServer(server);

    await refreshServers();
  }

  refreshServers() async {
    // запись «YouTube напрямую» хранит вход в аккаунт YouTube — это не сервер, в списке её не показываем
    var dbServers = (await db.getServers()).where((s) => !ctIsDirectUrl(s.url)).toList();
    var servers = state.publicServers
        .where((s) =>
            dbServers.indexWhere((element) => element.url == s.url) == -1)
        .toList();

    emit(state.copyWith(dbServers: dbServers, publicServers: servers));
  }

  bool isLoggedInToServer(String url) {
    Server server = state.dbServers.firstWhere((s) => s.url == url,
        orElse: () => const Server(url: 'notFound'));

    return (server.authToken?.isNotEmpty ?? false) ||
        (server.sidCookie?.isNotEmpty ?? false);
  }

  saveServer(Server server) async {
    await db.upsertServer(server);
    if (state.dbServers.isEmpty) {
      switchServer(server);
    }
    await refreshServers();
  }

  switchServer(Server s) async {
    await db.useServer(s);
    await refreshServers();
    appCubit.setServer(s);
  }
}

@freezed
sealed class ServerListSettingsState with _$ServerListSettingsState {
  const factory ServerListSettingsState(
      {required List<Server> dbServers,
      required List<Server> publicServers,
      @Default(0) double publicServerProgress,
      @Default(true) bool pinging,
      @Default(PublicServerErrors.none)
      PublicServerErrors publicServersError}) = _ServerListSettingsState;
}
