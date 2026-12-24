
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'desktop/desktop_crop_dialog.dart';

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

