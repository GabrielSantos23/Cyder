import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'confirm_dialog.dart';
import 'desktop/desktop_crop_dialog.dart';
import 'i18n.dart';

export 'desktop/desktop_crop_dialog.dart' show cleanupTempCropFile;

enum CropShape { circle, rect }

Future<String?> pickAndCrop(BuildContext context, {required CropShape shape, double aspectRatio = 1.0, int? maxWidth, int? maxHeight}) async {
  final res = await FilePicker.pickFiles(type: FileType.image);
  if (res.isEmpty) return null;
  final path = res.first.path;
  if (path == null) return null;

  if (!context.mounted) return null;
    return showDesktopCropDialog(
      context,
      sourcePath: path,
      circle: shape == CropShape.circle,
      aspectRatio: aspectRatio,
      maxWidth: maxWidth ?? 512,
      maxHeight: maxHeight ?? 512,
    );

}

Future<void> changeAvatar(BuildContext context) async {
  final m = ScaffoldMessenger.of(context);
  final hasAvatar = Api.instance.account.value?.avatarUrl != null;
  final choice = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.photo_library_rounded),
          title: Text(tr('Escolher foto')),
          onTap: () => Navigator.pop(ctx, 'pick'),
        ),
        if (hasAvatar)
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: Text(tr('Remover foto')),
            onTap: () => Navigator.pop(ctx, 'remove'),
          ),
      ]),
    ),
  );
  // The new picture shows at once; the upload runs behind it and is rolled back
  // (with a snackbar) only if the server says no.
  VoidCallback? undo;
  try {
    if (choice == 'remove') {
      if (!context.mounted) return;
      if (!await showPolyConfirmDialog(
        context,
        title: tr('Remover a foto do perfil?'),
        message: tr('O avatar atual será excluído.'),
      )) {
        return;
      }
      undo = Api.instance.showAvatarNow(null);
      await Api.instance.removeAvatar();
    } else if (choice == 'pick') {
      if (!context.mounted) return;
        final croppedPath = await pickAndCrop(context, shape: CropShape.circle, maxWidth: 512, maxHeight: 512);
        if (croppedPath == null) return;
        try {
          final bytes = await File(croppedPath).readAsBytes();
          undo = Api.instance.showAvatarNow(Uri.file(croppedPath).toString());
          await Api.instance.uploadAvatar(bytes);
        } catch (_) {
          undo?.call();
          undo = null;
          rethrow;
        } finally {
          await cleanupTempCropFile(croppedPath);
        }
    }
  } on ApiException catch (e) {
    undo?.call();
    try {
      m.showSnackBar(SnackBar(content: Text(e.message == 'network' ? tr('Não deu certo — verifique a internet') : e.message)));
    } catch (_) {}
  } catch (_) {
    undo?.call();
    try {
      m.showSnackBar(SnackBar(content: Text(tr('Não foi possível abrir a imagem'))));
    } catch (_) {}
  }
}
