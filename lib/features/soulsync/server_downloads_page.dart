import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/soulsync/server_downloads.dart';
import '../../widgets/smooth_scroll.dart';
import 'remote_track_tile.dart';

/// Pedidos de download feitos ao SoulSync e o andamento de cada um.
class ServerDownloadsPage extends StatelessWidget {
  const ServerDownloadsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final sd = ServerDownloads.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('Downloads no servidor'), actions: [
        IconButton(
          tooltip: 'Limpar concluídos',
          icon: const Icon(Icons.cleaning_services_outlined),
          onPressed: sd.clearFinished,
        ),
      ]),
      body: ListenableBuilder(
        listenable: sd,
        builder: (context, _) {
          final l = sd.items.reversed.toList();
          if (l.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                    'Nada pedido ainda.\nNo menu ⋯ de uma música que não está '
                    'no servidor, use "Baixar no servidor".',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textSecondary)),
              ),
            );
          }
          return SmoothListView.builder(
            padding: EdgeInsets.only(bottom: bottomReserve(context)),
            itemCount: l.length,
            itemBuilder: (context, i) {
              final d = l[i];
              return Dismissible(
                key: ValueKey(d),
                direction: d.active
                    ? DismissDirection.none
                    : DismissDirection.endToStart,
                onDismissed: (_) => sd.remove(d),
                child: ListTile(
                  leading: RemoteCover(d.track.image, size: 48),
                  title: Text(d.track.title,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${d.track.artist} • ${d.label}',
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: d.active && d.error != null
                      ? IconButton(
                          tooltip: 'Tentar agora',
                          icon: const Icon(Icons.refresh),
                          onPressed: () => sd.retryNow(d))
                      : d.active
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : d.state == ServerDlState.failed
                          ? IconButton(
                              tooltip: 'Tentar de novo',
                              icon: const Icon(Icons.refresh),
                              onPressed: () => sd.retry(d))
                          : const Icon(Icons.check_circle,
                              color: AppColors.accent),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
