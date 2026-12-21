import 'package:flutter/widgets.dart';

/// Tira o foco do campo de texto atual antes de abrir uma folha ou diálogo.
/// Sem isso, ao fechar a folha o Navigator devolve o foco ao campo de busca e
/// o teclado reabre sozinho.
void dismissKeyboard() => FocusManager.instance.primaryFocus?.unfocus();
