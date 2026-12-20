import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../src/widgets/square_button.dart';
import '../../strings.dart';
import '../utils/photo_downscale.dart';
import '../utils/photo_validation.dart';
import 'controller_listener_mixin.dart';

class SelectImageButtonController {
  final ValueNotifier<String> _valueNotifier = ValueNotifier('');

  ValueNotifier<String> get valueNotifier => _valueNotifier;

  String get value => _valueNotifier.value;

  set value(String newValue) {
    _valueNotifier.value = newValue;
  }

  void dispose() {
    _valueNotifier.dispose();
  }
}

class SelectImageButton extends StatefulWidget {
  late final SelectImageButtonController controller;

  SelectImageButton({super.key, controller = null}) {
    if (controller == null) {
      this.controller = SelectImageButtonController();
    } else {
      this.controller = controller;
    }
  }

  @override
  State<SelectImageButton> createState() => _SelectImageButton();
}

class _SelectImageButton extends State<SelectImageButton>
    with ControllerListenerMixin {
  String imageData = '';

  @override
  Listenable get controllerListenable => widget.controller.valueNotifier;

  @override
  void onControllerChanged() {
    setState(() {
      imageData = widget.controller.value;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (imageData.length > 0) {
      Uint8List? decoded;
      try {
        decoded = base64Decode(
          imageData.contains(',') ? imageData.split(',').last : imageData,
        );
      } catch (_) {}
      var stack = Stack(
        alignment: Alignment.center,
        children: [
          if (decoded != null && decoded.isNotEmpty)
            Image.memory(
              decoded,
              errorBuilder: (_, __, ___) => Icon(
                Icons.broken_image_outlined,
                color: Theme.of(context).colorScheme.onInverseSurface,
                size: 32,
              ),
            )
          else
            Icon(
              Icons.broken_image_outlined,
              color: Theme.of(context).colorScheme.onInverseSurface,
              size: 32,
            ),
          Center(
            child: Icon(
              Icons.close,
              color: Theme.of(context).colorScheme.onInverseSurface.withValues(alpha: 0.75),
              size: 64,
            ),
          )
        ],
      );
      return Expanded(
          child: SquareButton(
              onPressed: () {
                widget.controller.value = '';
              },
              child: stack));
    } else {
      final cs = Theme.of(context).colorScheme;
      return Expanded(
          child: SquareButton(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 4,
                children: [
                  Icon(
                    Icons.camera_alt_rounded,
                    color: cs.onPrimary,
                    size: 32,
                  ),
                  Text(
                    Strings.addImage,
                    style: Theme.of(context)
                        .textTheme
                        .labelMedium
                        ?.copyWith(color: cs.onPrimary),
                    textAlign: TextAlign.center,
                  )
                ],
              ),
              onPressed: () async {
                final ImagePicker picker = ImagePicker();
                try {
                  final XFile? image = await picker.pickImage(
                    source: ImageSource.camera,
                    maxWidth: 1024,
                    maxHeight: 1024,
                    imageQuality: 80,
                  );
                  if (image == null) return;
                  final rawBytes = await image.readAsBytes();
                  final bytes = await downscalePhotoIfTooLarge(rawBytes);
                  final error = validatePhotoBytes(bytes);
                  if (error != null) {
                    if (context.mounted) {
                      final cs = Theme.of(context).colorScheme;
                      ScaffoldMessenger.of(context)
                        ..clearSnackBars()
                        ..showSnackBar(SnackBar(
                          content: Text(
                            error,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: cs.onError),
                          ),
                          backgroundColor: cs.error,
                          behavior: SnackBarBehavior.floating,
                        ));
                    }
                    return;
                  }
                  widget.controller.value = base64Encode(bytes);
                } catch (_) {
                  if (context.mounted) {
                    final cs = Theme.of(context).colorScheme;
                    ScaffoldMessenger.of(context)
                      ..clearSnackBars()
                      ..showSnackBar(SnackBar(
                        content: Text(
                          'Не удалось получить фото — проверьте доступ к камере и попробуйте снова.',
                          style: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(color: cs.onError),
                        ),
                        backgroundColor: cs.error,
                        behavior: SnackBarBehavior.floating,
                      ));
                  }
                }
              }));
    }
  }
}
