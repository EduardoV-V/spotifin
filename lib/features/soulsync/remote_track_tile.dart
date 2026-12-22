import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/soulsync/server_downloads.dart';
import '../../core/soulsync/soulsync.dart';
import '../../widgets/context_menu.dart';
import '../../widgets/net_image.dart';

/// Capa de uma faixa/mix do SoulSync (as do cache dele exigem a chave).
class RemoteCover extends StatelessWidget {
  final String? url;
  final double size;
  final double radius;
  const RemoteCover(this.url, {super.key, required this.size, this.radius = 4});

  @override
  Widget build(BuildContext context) {
    final u = url;
    final ss = SoulSync.instance;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SizedBox(
        width: size,
        height: size,
        child: u == null || u.isEmpty
            ? Container(
                color: const Color(0xFF282828),
                child: const Icon(Icons.music_note,
                    color: AppColors.textSecondary))
            : NetImage(sized(u, size),
                fit: BoxFit.cover,
                cacheWidth: (size * 3).round(),
                headers: ss.url.isNotEmpty && u.startsWith(ss.url)
                    ? ss.headers
                    : null),
      ),
    );
  }
}

/// Deezer serve a capa em vários tamanhos: pede uma perto da exibida.
String sized(String url, double size) {
  if (!url.contains('dzcdn.net')) return url;
  final px = size <= 64
      ? 250
      : size <= 200
          ? 500
          : 1000;
  return url.replaceFirst(RegExp(r'/\d+x\d+-'), '/${px}x$px-');
}

/// Linha de uma música que não está no servidor: esmaecida, com nuvem e o
/// estado do download quando já foi pedida.
class RemoteTrackTile extends StatelessWidget {
  final RemoteTrack track;
  final Widget? leadingIndex;

  /// Pedido específico (faixa pendente numa playlist): mostra o estado dele
  /// e o menu ganha "Remover da playlist".
  final ServerDownload? pending;

  /// Estado vindo de outro lugar (ex.: playlist monitorada: o próprio
  /// SoulSync está trazendo). Substitui o botão de baixar.
  final String? note;

  /// Com [note]: botão para pôr na playlist uma faixa que já está no
  /// servidor (no lugar do ícone de sincronização).
  final VoidCallback? onAdd;
  const RemoteTrackTile(this.track,
      {super.key, this.leadingIndex, this.pending, this.note, this.onAdd});

  @override
  Widget build(BuildContext context) {
    final sd = ServerDownloads.instance;
    return ListenableBuilder(
      listenable: sd,
      builder: (context, _) {
        final d = pending ?? sd.forTrack(track);
        final active = d != null && d.active;
        final sub = note != null
            ? '${track.artist} • $note'
            : d == null
                ? '${track.artist} • não está no servidor'
                : '${track.artist} • ${d.label}';
        return InkWell(
          onTap: () => _menu(context),
          onLongPress: () => _menu(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(children: [
              if (leadingIndex != null) leadingIndex!,
              Opacity(opacity: 0.55, child: RemoteCover(track.image, size: 48)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16, color: AppColors.textSecondary)),
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              color: d?.state == ServerDlState.failed
                                  ? Colors.redAccent
                                  : AppColors.textSecondary)),
                    ]),
              ),
              if (note != null && onAdd != null)
                IconButton(
                  tooltip: 'Adicionar à playlist',
                  icon: const Icon(Icons.playlist_add,
                      color: AppColors.textSecondary),
                  onPressed: onAdd,
                )
              else if (note != null)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Icon(Icons.sync,
                      size: 20, color: AppColors.textSecondary),
                )
              else if (active)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                IconButton(
                  tooltip: 'Baixar no servidor',
                  icon: Icon(
                      d?.state == ServerDlState.done
                          ? Icons.cloud_done_outlined
                          : Icons.cloud_download_outlined,
                      color: AppColors.textSecondary),
                  onPressed: d?.state == ServerDlState.done
                      ? null
                      : () {
                          if (pending != null) {
                            sd.retry(pending!);
                            return;
                          }
                          sd.request(track);
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Pedido enviado ao SoulSync')));
                        },
                ),
              IconButton(
                icon:
                    const Icon(Icons.more_vert, color: AppColors.textSecondary),
                onPressed: () => _menu(context),
              ),
            ]),
          ),
        );
      },
    );
  }

  void _menu(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    final pos = box == null
        ? Offset.zero
        : box.localToGlobal(box.size.centerRight(Offset.zero));
    showRemoteTrackMenu(context, pos, track, pending: pending);
  }
}
