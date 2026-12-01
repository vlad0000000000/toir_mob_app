import 'package:flutter/material.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../design/app_constants.dart';
import '../design/app_theme.dart';

/// Плашка на главной: у вошедшей учётки на телефоне ещё нет данных.
///
/// У каждой учётки свои справочники и задачи (решение 30.11.2026). Учётка,
/// которая ни разу не синхронизировалась на этом телефоне, без связи их не
/// получит — взять неоткуда. Вместо пустых списков и молчащего сканера
/// обходчик сразу видит причину и что делать. После первой синхронизации
/// плашка пропадает сама: её перерисовывает ревизия справочника.
class AccountDataBanner extends StatelessWidget {
  const AccountDataBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final provider = GlobalState.dataProvider;
    // Оборудование и задачи — раздельно (ревью 01.12.2026): оборудование
    // могло загрузиться, а задачи — нет, и без связи список был бы пуст.
    return ListenableBuilder(
      listenable: Listenable.merge(
        [provider.inventoryRevision, provider.tasksRevision],
      ),
      builder: (context, _) {
        final equipment = provider.hasAccountData;
        if (equipment && provider.hasTaskData) {
          return const SizedBox.shrink();
        }
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        // Плашка-подсказка приложения: заливка контейнером статуса, без
        // значка, текст по центру — как у плашки поддержки версии.
        return Padding(
          padding: const EdgeInsets.only(bottom: AppConstants.spacingMD),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppConstants.spacingMD),
            decoration: BoxDecoration(
              color: cs.warningContainer,
              borderRadius: BorderRadius.circular(AppConstants.radiusMD),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  AccountDataStrings.notLoadedTitle,
                  textAlign: TextAlign.center,
                  style: tt.bodyMedium?.copyWith(
                    color: cs.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppConstants.spacingXS),
                Text(
                  !equipment
                      ? AccountDataStrings.notLoadedBody
                      : provider.taskBox.isNotEmpty
                          ? AccountDataStrings.tasksPartialBody
                          : AccountDataStrings.tasksNotLoadedBody,
                  textAlign: TextAlign.center,
                  style: tt.bodySmall?.copyWith(color: cs.onSurface),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
