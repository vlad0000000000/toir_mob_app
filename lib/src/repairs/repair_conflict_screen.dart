import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../global_state.dart';
import '../../strings.dart';
import '../data/data_provider.dart';
import '../design/app_constants.dart';
import '../http/api.dart';
import '../model/pending_repair.dart';
import '../model/pending_repair_update.dart';
import '../model/repair.dart';
import '../model/repair_conflict.dart';
import '../qr/conflict_detail_widgets.dart';
import '../utils/company_time.dart';
import '../utils/quantity_format.dart';
import '../widgets/app_svg_icon.dart';
import '../widgets/component_path_text.dart';
import '../widgets/spare_part_consumption.dart';
import 'repair_delete_dialog.dart';
import 'repair_error_messages.dart';
import 'repair_status_pill.dart';

/// Детальный экран ошибки отправки ремонта: поддерживает как отклонённый
/// черновик нового ремонта ([PendingRepair]), так и отклонённую правку
/// существующего ремонта ([PendingRepairUpdate]).
///
/// Оформлен по единому шаблону макетов `detail-repair-conflict` и
/// `detail-repair-shortage`.
class RepairConflictScreen extends StatefulWidget {
  final PendingRepair? draft;
  final PendingRepairUpdate? update;

  const RepairConflictScreen.draft(PendingRepair this.draft, {super.key})
      : update = null;

  const RepairConflictScreen.update(PendingRepairUpdate this.update,
      {super.key})
      : draft = null;

  @override
  State<RepairConflictScreen> createState() => _RepairConflictScreenState();
}

class _RepairConflictScreenState extends State<RepairConflictScreen> {
  bool _busy = false;
  bool _deleting = false;
  bool _copied = false;
  Timer? _copiedTimer;
  String? _activeDraftLocalId;
  String? _activeUpdateRepairUuid;

  @override
  void initState() {
    super.initState();
    _activeDraftLocalId = widget.draft?.localId;
    _activeUpdateRepairUuid = widget.update?.repairUuid;
    final dp = GlobalState.dataProvider;
    dp.repairsRevision.addListener(_onStoreChanged);
    dp.sparePartsRevision.addListener(_onStoreChanged);
  }

  @override
  void didUpdateWidget(covariant RepairConflictScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draft?.localId != widget.draft?.localId ||
        oldWidget.update?.repairUuid != widget.update?.repairUuid) {
      _activeDraftLocalId = widget.draft?.localId;
      _activeUpdateRepairUuid = widget.update?.repairUuid;
    }
  }

  @override
  void dispose() {
    final dp = GlobalState.dataProvider;
    dp.repairsRevision.removeListener(_onStoreChanged);
    dp.sparePartsRevision.removeListener(_onStoreChanged);
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  PendingRepair? get _currentDraft {
    final localId = _activeDraftLocalId;
    if (localId == null) return null;
    final stored = GlobalState.dataProvider.pendingRepairBox.get(localId);
    if (stored != null) return stored;
    if (widget.draft?.localId == localId) return widget.draft;
    return null;
  }

  PendingRepairUpdate? get _currentUpdate {
    final repairUuid = _activeUpdateRepairUuid;
    if (repairUuid == null) return null;
    final stored = GlobalState.dataProvider.pendingUpdateFor(repairUuid);
    if (stored != null) return stored;
    if (widget.update?.repairUuid == repairUuid) return widget.update;
    return null;
  }

  void _popIfPossible() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Repair? _cachedRepair(String? uuid) {
    if (uuid == null || uuid.isEmpty) return null;
    final boxed = GlobalState.dataProvider.repairBox.get(uuid);
    if (boxed != null) return boxed;
    for (final repair in GlobalState.dataProvider.repairs) {
      if (repair.uuid == uuid) return repair;
    }
    return null;
  }

  static String _formatDateTime(DateTime dt) =>
      DateFormat('dd.MM · HH:mm').format(CompanyTime.of(dt));

  static String _withUnit(double qty, String? unit) {
    final q = formatQuantity(qty);
    final u = (unit ?? '').trim();
    return u.isEmpty ? q : '$q $u';
  }

  static bool _isShortageText(String? error) {
    final lower = (error ?? '').toLowerCase();
    return lower.contains('недостаточно') ||
        lower.contains('на складе') ||
        lower.contains('остаток') ||
        lower.contains('insufficient_stock');
  }

  void _showSnack(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 3),
        backgroundColor: isError ? cs.error : null,
        content: Text(
          message,
          style: isError ? tt.bodyMedium?.copyWith(color: cs.onError) : null,
        ),
      ),
    );
  }

  Future<void> _copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
    _showSnack(RejectedQueueStrings.repairCopiedSnack);
  }

  void _showPhotoFile(String path) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(AppConstants.spacingMD),
        child: Stack(
          alignment: Alignment.topRight,
          children: [
            InteractiveViewer(
              child: Image.file(
                File(path),
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(
                    Icons.broken_image_outlined,
                    color: Colors.white54,
                    size: 48,
                  ),
                ),
              ),
            ),
            IconButton(
              onPressed: () => Navigator.of(ctx).pop(),
              icon: const Icon(Icons.close_rounded, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConsumptionWidget(
    List<RepairConsumption> consumptions, {
    required bool highlightShortages,
  }) {
    if (consumptions.isEmpty) {
      return const ConflictValueText(ScanConflictStrings.noConsumption);
    }
    final dp = GlobalState.dataProvider;
    final reserved = highlightShortages
        ? dp.queuedSparePartReservations()
        : const <String, double>{};
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
        children: [
          for (var i = 0; i < consumptions.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            () {
              final line = consumptions[i];
              final part = dp.sparePartByUuid(line.sparePartUuid);
              final unit = (line.unitName ?? '').trim().isNotEmpty
                  ? line.unitName
                  : part?.unitLabel;
              String? shortageHint;
              if (highlightShortages && part != null) {
                final queued = reserved[line.sparePartUuid] ?? 0;
                final rawEffective =
                    roundConsumptionQuantity(part.quantity - queued);
                final effectiveAvailable =
                    rawEffective < 0 ? 0.0 : rawEffective;
                if (line.quantity > effectiveAvailable) {
                  shortageHint = RejectedQueueStrings.repairStockAvailable(
                    _withUnit(effectiveAvailable, unit),
                  );
                }
              }
              return ConflictSparePartTile(
                name: line.sparePartName.isNotEmpty
                    ? line.sparePartName
                    : (part?.name ?? line.sparePartUuid),
                quantityLabel: _withUnit(line.quantity, unit),
                shortageHint: shortageHint,
              );
            }(),
          ],
        ],
      ),
    );
  }

  Widget _buildPhotosWidget(
    List<String> photoPaths,
    Map<String, String> photoErrors,
  ) {
    final showStatus = photoErrors.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final path in photoPaths)
            ConflictPhotoStatusTile(
              hasError: photoErrors.containsKey(path),
              statusLabel: !showStatus
                  ? null
                  : (photoErrors.containsKey(path)
                      ? RejectedQueueStrings.repairPhotoFailed
                      : RejectedQueueStrings.repairPhotoUploaded),
              onTap: () => _showPhotoFile(path),
              image: Image.file(
                File(path),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.broken_image_outlined,
                    size: 24,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Действия для черновика (PendingRepair)
  // ─────────────────────────────────────────────────────────────────────────

  bool _hasEditableDraftPhotoErrors(PendingRepair draft) {
    if (draft.photoErrors.isEmpty) return false;
    final cached = _cachedRepair(draft.serverUuid);
    return cached == null || cached.isOpen;
  }

  RepairConflictKind _effectiveDraftKind(PendingRepair draft) =>
      resolveDraftConflictKind(
        draft,
        blockingRepair: isEquipmentBusyMessage(draft.lastError)
            ? _cachedRepair(draft.conflictRepairUuid)
            : null,
        currentUserUuid: GlobalState.authUser?.uuid,
      );

  RepairConflictKind _effectiveUpdateKind(PendingRepairUpdate update) {
    if (update.kind == RepairConflictKind.other &&
        isPermanentRepairReason(update.lastError)) {
      return RepairConflictKind.permanent;
    }
    return update.kind;
  }

  ({String title, String body}) _draftReasonCopy(PendingRepair draft) {
    final kind = _effectiveDraftKind(draft);
    final lastError = (draft.lastError ?? '').trim();
    final hasEditablePhotoErrors = _hasEditableDraftPhotoErrors(draft);
    if (kind == RepairConflictKind.permanent) {
      return (
        title: RejectedQueueStrings.repairPermanentTitle,
        body: lastError.isNotEmpty
            ? lastError
            : RejectedQueueStrings.repairPermanentHint,
      );
    }
    if (kind == RepairConflictKind.componentUnavailable) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : 'Указанный компонент отключён или удалён',
        body: 'Можно создать ремонт на всё оборудование целиком либо удалить '
            'черновик.',
      );
    }
    if (kind == RepairConflictKind.normUnavailable) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : 'Выбранная норма расхода больше недоступна',
        body: 'Можно создать ремонт без нормы расхода (комментарий, расход и '
            'фото сохранятся) либо удалить черновик.',
      );
    }
    if (hasEditablePhotoErrors &&
        (lastError.isEmpty || kind == RepairConflictKind.photosRejected)) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : draft.photoErrors.values.first,
        body: RejectedQueueStrings.repairPhotoErrorHint,
      );
    }
    if (_isShortageText(lastError)) {
      final cleanDetail = lastError
          .replaceFirst(
            RegExp(r'^На складе недостаточно ЗИП[:.\s—-]*', caseSensitive: false),
            '',
          )
          .trim();
      return (
        title: RejectedQueueStrings.repairShortageTitle,
        body: cleanDetail.isNotEmpty
            ? '$cleanDetail. ${RejectedQueueStrings.repairShortageHint}'
            : RejectedQueueStrings.repairShortageHint,
      );
    }
    if (kind == RepairConflictKind.equipmentBusyMine) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : 'Оборудование уже в вашем ремонте',
        body: 'Можно перенести данные черновика в открытый ремонт либо '
            'удалить черновик.',
      );
    }
    if (kind == RepairConflictKind.equipmentBusyOther ||
        kind == RepairConflictKind.repairClosed ||
        kind == RepairConflictKind.repairReassigned ||
        kind == RepairConflictKind.photosRejected) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : RejectedQueueStrings.repairDetailTitle,
        body: 'Повторная отправка не пройдёт. Скопируйте нужные данные и '
            'удалите черновик.',
      );
    }
    if (kind == RepairConflictKind.noRights) {
      return (
        title: 'Нет прав на это действие с ремонтом',
        body: 'Данные сохранены и отправятся автоматически, когда '
            'администратор вернёт доступ. Также можно открыть карточку или '
            'удалить черновик.',
      );
    }
    return (
      title: lastError.isNotEmpty
          ? lastError
          : RejectedQueueStrings.repairDetailTitle,
      body: 'Вернитесь к редактированию, чтобы проверить данные и отправить '
          'черновик снова, либо удалите его.',
    );
  }

  Future<void> _returnDraftToEditing(PendingRepair draft) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      if (draft.submitForReview) {
        await GlobalState.dataProvider.updatePendingRepair(
          draft.localId,
          (current) => current.copyWith(submitForReview: false),
        );
      }
      if (!mounted) return;
      final serverUuid = draft.serverUuid;
      if (serverUuid != null && serverUuid.isNotEmpty) {
        final cached = _cachedRepair(serverUuid);
        await GoRouter.of(context).push(
          '/repairs/$serverUuid',
          extra: cached,
        );
      } else {
        await GoRouter.of(context).push('/repair_draft/${draft.localId}');
      }
      if (!mounted) return;
      final remaining =
          GlobalState.dataProvider.pendingRepairBox.get(draft.localId);
      if (remaining == null || !remaining.isRejected) {
        _popAfterGoRouterReturn();
        return;
      }
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  void _handleDraftReplacement(PendingRepair? replacement) {
    final dp = GlobalState.dataProvider;
    if (dp.authExpired.value || !GlobalState.isAuthorized) {
      _popIfPossible();
      return;
    }
    if (replacement == null) {
      _popIfPossible();
      return;
    }
    final stored = dp.pendingRepairBox.get(replacement.localId);
    if (stored == null) {
      _showSnack(RejectedQueueStrings.repairDraftSentSuccess);
      _popIfPossible();
      return;
    }
    if (stored.isRejected) {
      setState(() {
        _activeDraftLocalId = stored.localId;
        _activeUpdateRepairUuid = null;
      });
      _showSnack(
        (stored.lastError ?? '').isNotEmpty
            ? stored.lastError!
            : ProblemReportStrings.retryFailed,
        isError: true,
      );
      return;
    }
    _showSnack(
      (stored.serverUuid ?? '').isNotEmpty
          ? RejectedQueueStrings.repairDraftCreatedPhotosQueued
          : RejectedQueueStrings.repairDraftDeferredOffline,
    );
    _popIfPossible();
  }

  Future<void> _recreateDraftWithoutComponent(PendingRepair draft) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      API.retryConnectionNow();
      final replacement = await GlobalState.dataProvider
          .recreateDraftWithoutComponent(draft);
      if (!mounted) return;
      _handleDraftReplacement(replacement);
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _recreateDraftWithoutNorm(PendingRepair draft) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      API.retryConnectionNow();
      final replacement =
          await GlobalState.dataProvider.recreateDraftWithoutNorm(draft);
      if (!mounted) return;
      _handleDraftReplacement(replacement);
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _transferDraftToExisting(
    PendingRepair draft,
    Repair target,
  ) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      API.retryConnectionNow();
      await GlobalState.dataProvider.transferDraftToRepair(draft, target);
      if (!mounted) return;
      final dp = GlobalState.dataProvider;
      if (dp.authExpired.value || !GlobalState.isAuthorized) {
        _popIfPossible();
        return;
      }
      final remainingDraft = dp.pendingRepairBox.get(draft.localId);
      if (remainingDraft != null) {
        if (!remainingDraft.isRejected) {
          _popIfPossible();
        } else {
          _showSnack(
            (remainingDraft.lastError ?? '').isNotEmpty
                ? remainingDraft.lastError!
                : ProblemReportStrings.retryFailed,
            isError: true,
          );
        }
        return;
      }
      final left = dp.pendingUpdateFor(target.uuid);
      if (left == null) {
        _showSnack(RejectedQueueStrings.repairTransferredSent(target.id));
        _popIfPossible();
        return;
      }
      if (!left.isRejected) {
        _showSnack(RejectedQueueStrings.repairTransferredQueued(target.id));
        _popIfPossible();
        return;
      }
      setState(() {
        _activeDraftLocalId = null;
        _activeUpdateRepairUuid = target.uuid;
      });
      _showSnack(
        (left.lastError ?? '').isNotEmpty
            ? left.lastError!
            : ProblemReportStrings.retryFailed,
        isError: true,
      );
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _deleteDraft(PendingRepair draft) async {
    if (_busy) return;
    final created = (draft.serverUuid ?? '').isNotEmpty;
    final confirmed = await confirmRepairDelete(
      context,
      title: created
          ? RepairStrings.draftDeleteCreatedTitle
          : RepairStrings.draftDeleteTitle,
      body: created
          ? RepairStrings.draftDeleteCreatedBody(draft.equipmentName)
          : RepairStrings.draftDeleteBody(draft.equipmentName),
      note: created
          ? RepairStrings.draftDeleteCreatedNote
          : RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _deleting = true;
    });
    try {
      await GlobalState.dataProvider.deletePendingRepair(draft.localId);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
        _showSnack(
          RejectedQueueStrings.repairDeleteDraftFailed,
          isError: true,
        );
      }
    }
  }

  String _draftCopyText(PendingRepair draft) {
    final lines = <String>[
      draft.equipmentName,
      if ((draft.componentPath ?? '').trim().isNotEmpty)
        '${InspectionComponentStrings.title}: ${draft.componentPath!.trim()}',
      '${RejectedQueueStrings.repairWorkDescriptionLabel}: '
          '${draft.comment.trim().isEmpty ? ScanConflictStrings.noComment : draft.comment.trim()}',
      if (draft.consumptions.isNotEmpty)
        '${ScanConflictStrings.consumptionLabel}:\n'
            '${draft.consumptions.map((c) => '• ${c.sparePartName}: ${_withUnit(c.quantity, c.unitName)}').join('\n')}',
      if ((draft.lastError ?? '').trim().isNotEmpty)
        'Причина отказа: ${draft.lastError!.trim()}',
    ];
    return lines.join('\n');
  }

  Widget _buildDraftScreen(BuildContext context, PendingRepair draft) {
    final cs = Theme.of(context).colorScheme;
    final reasonCopy = _draftReasonCopy(draft);
    final componentPath = (draft.componentPath ?? '').trim();
    final comment = draft.comment.trim();
    final kind = _effectiveDraftKind(draft);
    final transferTarget = kind.canTransfer
        ? _cachedRepair(draft.conflictRepairUuid)
        : null;
    final isShortage = _isShortageText(draft.lastError);

    final rows = <Widget>[
      if (componentPath.isNotEmpty)
        ConflictDataRow(
          label: InspectionComponentStrings.title,
          child: ComponentPathText(
            componentPath,
            style: TextStyle(
              fontSize: 14,
              height: 1.42,
              fontWeight: FontWeight.w400,
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
      ConflictDataRow(
        label: RejectedQueueStrings.repairWorkDescriptionLabel,
        child: ConflictValueText(
          comment.isEmpty ? ScanConflictStrings.noComment : comment,
        ),
      ),
      ConflictDataRow(
        label: ScanConflictStrings.consumptionLabel,
        spacing: 6,
        child: _buildConsumptionWidget(
          draft.consumptions,
          highlightShortages: isShortage,
        ),
      ),
      if (draft.photoPaths.isNotEmpty)
        ConflictDataRow(
          label: ScanConflictStrings.photosLabel,
          spacing: 6,
          child: _buildPhotosWidget(draft.photoPaths, draft.photoErrors),
        ),
    ];

    final hasEditablePhotoErrors = _hasEditableDraftPhotoErrors(draft);
    final isIrrecoverable = kind == RepairConflictKind.permanent ||
        kind == RepairConflictKind.equipmentBusyOther ||
        kind == RepairConflictKind.repairClosed ||
        kind == RepairConflictKind.repairReassigned ||
        (kind == RepairConflictKind.photosRejected && !hasEditablePhotoErrors);

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text(RejectedQueueStrings.repairDetailTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(AppConstants.radiusFull),
                ),
                child: Text(
                  RejectedQueueStrings.repairDraftBadge,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 1,
            color: cs.outlineVariant,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          20,
        ),
        children: [
          const ConflictSectionLabel(ScanConflictStrings.reasonLabel),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictReasonBox(
            title: reasonCopy.title,
            body: reasonCopy.body,
          ),
          const SizedBox(height: 18),
          const ConflictSectionLabel(ScanConflictStrings.dataLabel),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictDataCard(
            equipmentName: draft.equipmentName,
            headerSubtitle:
                '${RejectedQueueStrings.repairDraftDatePrefix} ${_formatDateTime(draft.createdAt)}',
            rows: rows,
            copyLabel: RejectedQueueStrings.repairCopyData,
            copiedLabel: ScanConflictStrings.dataCopied,
            copied: _copied,
            onCopy: () => _copyText(_draftCopyText(draft)),
          ),
        ],
      ),
      bottomNavigationBar: ConflictBottomBar(
        children: [
          if (kind.canRecreateWithoutComponent)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : InspectionComponentStrings.createWithoutComponent,
              icon: Icons.add_rounded,
              loading: _busy && !_deleting,
              onPressed:
                  _busy ? null : () => _recreateDraftWithoutComponent(draft),
            )
          else if (kind.canRecreateWithoutNorm)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : ConflictStrings.recreateWithoutNorm,
              icon: Icons.add_rounded,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : () => _recreateDraftWithoutNorm(draft),
            )
          else if (transferTarget != null)
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : ConflictStrings.transferTo(transferTarget.id),
              icon: Icons.drive_file_move_outlined,
              loading: _busy && !_deleting,
              onPressed: _busy
                  ? null
                  : () => _transferDraftToExisting(draft, transferTarget),
            )
          else if (!isIrrecoverable)
            ConflictPrimaryButton(
              label: RepairCardStrings.returnToEditing,
              icon: Icons.edit_outlined,
              iconAsset: AppSvgIcon.editSquare,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : () => _returnDraftToEditing(draft),
            ),
          ConflictDangerButton(
            label: RejectedQueueStrings.repairDeleteDraftAction,
            loading: _busy && _deleting,
            onPressed: _busy ? null : () => _deleteDraft(draft),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Действия для правки существующего ремонта (PendingRepairUpdate)
  // ─────────────────────────────────────────────────────────────────────────

  ({String? status, String? comment}) _parseServerSnapshot(
    PendingRepairUpdate update,
    Repair? cached,
  ) {
    String? status = update.serverStatus ?? cached?.status;
    String? comment = cached?.comment;
    final raw = (update.serverState ?? '').trim();
    if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final s = decoded['status'] as String?;
          if (s != null && s.isNotEmpty) status = s;
          if (decoded.containsKey('comment')) {
            comment = decoded['comment'] as String?;
          }
        }
      } catch (_) {}
    }
    return (status: status, comment: comment);
  }

  bool _hasEditableUpdatePhotoErrors(
    PendingRepairUpdate update, {
    String? serverStatus,
  }) {
    if (update.photoErrors.isEmpty) return false;
    final status = (serverStatus ?? update.serverStatus ?? '').trim();
    return status.isEmpty || status == RepairStatuses.open;
  }

  ({String title, String body}) _updateReasonCopy(
    PendingRepairUpdate update, {
    String? serverStatus,
  }) {
    final kind = _effectiveUpdateKind(update);
    final lastError = (update.lastError ?? '').trim();
    final hasEditablePhotoErrors = _hasEditableUpdatePhotoErrors(
      update,
      serverStatus: serverStatus,
    );
    if (kind == RepairConflictKind.changedOnServer) {
      return (
        title: RejectedQueueStrings.repairVersionConflictTitle,
        body: RejectedQueueStrings.repairVersionConflictHint,
      );
    }
    if (hasEditablePhotoErrors &&
        (lastError.isEmpty || kind == RepairConflictKind.photosRejected)) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : update.photoErrors.values.first,
        body: 'Откройте карточку ремонта, чтобы переснять или удалить '
            'проблемные снимки, либо отмените правку.',
      );
    }
    if (_isShortageText(lastError)) {
      final cleanDetail = lastError
          .replaceFirst(
            RegExp(r'^На складе недостаточно ЗИП[:.\s—-]*', caseSensitive: false),
            '',
          )
          .trim();
      return (
        title: RejectedQueueStrings.repairShortageTitle,
        body: cleanDetail.isNotEmpty
            ? '$cleanDetail. ${RejectedQueueStrings.repairShortageHint}'
            : RejectedQueueStrings.repairShortageHint,
      );
    }
    if (kind == RepairConflictKind.repairClosed ||
        kind == RepairConflictKind.repairReassigned ||
        kind == RepairConflictKind.photosRejected ||
        kind == RepairConflictKind.permanent) {
      return (
        title: lastError.isNotEmpty
            ? lastError
            : RejectedQueueStrings.repairDetailTitle,
        body: 'Повторная отправка не пройдёт. Скопируйте нужные данные и '
            'отмените правку.',
      );
    }
    if (kind == RepairConflictKind.noRights) {
      return (
        title: 'Нет прав на это действие с ремонтом',
        body: 'Правка сохранена и отправится автоматически, когда '
            'администратор вернёт доступ. Также можно повторить позже или '
            'отменить правку.',
      );
    }
    return (
      title: lastError.isNotEmpty
          ? lastError
          : RejectedQueueStrings.repairDetailTitle,
      body: 'Повторите отправку, когда причина отказа будет устранена, либо '
          'отмените правку.',
    );
  }

  void _handleUpdateOutcome(String repairUuid) {
    final dp = GlobalState.dataProvider;
    if (dp.authExpired.value || !GlobalState.isAuthorized) {
      _popIfPossible();
      return;
    }
    final left = dp.pendingUpdateFor(repairUuid);
    if (left == null) {
      _showSnack(RejectedQueueStrings.repairUpdateSentSuccess);
      _popIfPossible();
      return;
    }
    if (!left.isRejected) {
      _showSnack(RejectedQueueStrings.repairUpdateDeferredOffline);
      _popIfPossible();
      return;
    }
    _showSnack(
      (left.lastError ?? '').isNotEmpty
          ? left.lastError!
          : ProblemReportStrings.retryFailed,
      isError: true,
    );
  }

  Future<void> _sendUpdateOverServer(PendingRepairUpdate update) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      API.retryConnectionNow();
      await GlobalState.dataProvider
          .resendRepairUpdateOverServer(update.repairUuid);
      if (!mounted) return;
      _handleUpdateOutcome(update.repairUuid);
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _retryUpdate(PendingRepairUpdate update) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _deleting = false;
    });
    try {
      API.retryConnectionNow();
      await GlobalState.dataProvider
          .retryPendingRepairUpdate(update.repairUuid);
      if (!mounted) return;
      _handleUpdateOutcome(update.repairUuid);
    } catch (_) {
      if (mounted) _showSnack(ProblemReportStrings.retryFailed, isError: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
      }
    }
  }

  Future<void> _openRepairForEditing(PendingRepairUpdate update) async {
    if (_busy) return;
    final cached = _cachedRepair(update.repairUuid);
    await GoRouter.of(context).push(
      '/repairs/${update.repairUuid}',
      extra: cached ?? update.toRepair(),
    );
    if (!mounted) return;
    final left = GlobalState.dataProvider.pendingUpdateFor(update.repairUuid);
    if (left == null || !left.isRejected) {
      _popAfterGoRouterReturn();
    } else {
      setState(() {});
    }
  }

  /// Закрывает pageless-экран конфликта после возврата из `GoRouter.push`.
  ///
  /// `GoRouter.push` завершает Future внутри `onPopPage`, до того как
  /// `Navigator._updatePages` закончит перестройку стека. Перенос `pop()` на
  /// следующий кадр исключает столкновение двух одновременных закрытий.
  void _popAfterGoRouterReturn() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _discardUpdate(PendingRepairUpdate update) async {
    if (_busy) return;
    final confirmed = await confirmRepairDelete(
      context,
      title: RepairCardStrings.discardMine,
      body: update.hasPhotoWork
          ? RepairCardStrings.discardOfflinePhotosBody
          : RepairCardStrings.deleteUnsentBody(update.equipmentName),
      note: RepairStrings.deleteIrreversible,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _deleting = true;
    });
    try {
      final deleted = await GlobalState.dataProvider
          .deletePendingRepairUpdate(update.repairUuid);
      if (!mounted) return;
      if (!deleted) {
        _showSnack(RepairCardStrings.deleteUnsentIncomplete, isError: true);
        setState(() {
          _busy = false;
          _deleting = false;
        });
        return;
      }
      Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _deleting = false;
        });
        _showSnack(
          RejectedQueueStrings.repairDiscardUpdateFailed,
          isError: true,
        );
      }
    }
  }

  String _updateCopyText(PendingRepairUpdate update) {
    final lines = <String>[
      if (update.repairId > 0) RepairCardStrings.titleWithId(update.repairId),
      update.equipmentName,
      '${ScanConflictStrings.commentLabel}: '
          '${update.comment.trim().isEmpty ? ScanConflictStrings.noComment : update.comment.trim()}',
      if (update.consumptions.isNotEmpty)
        '${ScanConflictStrings.consumptionLabel}:\n'
            '${update.consumptions.map((c) => '• ${c.sparePartName}: ${_withUnit(c.quantity, c.unitName)}').join('\n')}',
      if ((update.lastError ?? '').trim().isNotEmpty)
        'Причина отказа: ${update.lastError!.trim()}',
    ];
    return lines.join('\n');
  }

  Widget _buildUpdateScreen(BuildContext context, PendingRepairUpdate update) {
    final cs = Theme.of(context).colorScheme;
    final cached = _cachedRepair(update.repairUuid);
    final snapshot = _parseServerSnapshot(update, cached);
    final displayStatus = snapshot.status ?? update.baseStatus;
    final reasonCopy = _updateReasonCopy(
      update,
      serverStatus: snapshot.status,
    );
    final kind = _effectiveUpdateKind(update);
    final isShortage = _isShortageText(update.lastError);
    final showServerCard = kind == RepairConflictKind.changedOnServer ||
        snapshot.status != null ||
        (snapshot.comment ?? '').trim().isNotEmpty;

    final serverRows = <Widget>[
      if (snapshot.status != null && snapshot.status!.isNotEmpty)
        ConflictDataRow(
          label: RejectedQueueStrings.repairStatusLabel,
          child: ConflictValueText(RepairStatuses.displayName(snapshot.status!)),
        ),
      ConflictDataRow(
        label: ScanConflictStrings.commentLabel,
        child: ConflictValueText(
          (snapshot.comment ?? '').trim().isEmpty
              ? ScanConflictStrings.noComment
              : snapshot.comment!.trim(),
        ),
      ),
    ];

    final yourRows = <Widget>[
      ConflictDataRow(
        label: ScanConflictStrings.commentLabel,
        child: ConflictValueText(
          update.comment.trim().isEmpty
              ? ScanConflictStrings.noComment
              : update.comment.trim(),
        ),
      ),
      ConflictDataRow(
        label: ScanConflictStrings.consumptionLabel,
        spacing: 6,
        child: _buildConsumptionWidget(
          update.consumptions,
          highlightShortages: isShortage,
        ),
      ),
      if (update.photoPaths.isNotEmpty)
        ConflictDataRow(
          label: ScanConflictStrings.photosLabel,
          spacing: 6,
          child: _buildPhotosWidget(update.photoPaths, update.photoErrors),
        ),
    ];

    final hasEditablePhotoErrors = _hasEditableUpdatePhotoErrors(
      update,
      serverStatus: snapshot.status,
    );
    final isIrrecoverable = kind == RepairConflictKind.repairClosed ||
        kind == RepairConflictKind.repairReassigned ||
        kind == RepairConflictKind.permanent ||
        (kind == RepairConflictKind.photosRejected && !hasEditablePhotoErrors);
    final canEditInCard =
        !isIrrecoverable && (isShortage || hasEditablePhotoErrors);

    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: Text(
          update.repairId > 0
              ? RepairCardStrings.titleWithId(update.repairId)
              : RejectedQueueStrings.repairDetailTitle,
        ),
        actions: [
          if (displayStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Center(
                child: RepairStatusPill(status: displayStatus, compact: true),
              ),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            thickness: 1,
            color: cs.outlineVariant,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          AppConstants.spacingMD,
          20,
        ),
        children: [
          const ConflictSectionLabel(ScanConflictStrings.reasonLabel),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictReasonBox(
            title: reasonCopy.title,
            body: reasonCopy.body,
          ),
          if (showServerCard) ...[
            const SizedBox(height: 18),
            const ConflictSectionLabel(
              RejectedQueueStrings.repairServerNowLabel,
            ),
            const SizedBox(height: AppConstants.spacingSM),
            ConflictDataCard(rows: serverRows),
          ],
          const SizedBox(height: 18),
          const ConflictSectionLabel(
            RejectedQueueStrings.repairYourEditLabel,
          ),
          const SizedBox(height: AppConstants.spacingSM),
          ConflictDataCard(
            equipmentName: update.equipmentName,
            headerSubtitle:
                '${RejectedQueueStrings.repairEditDatePrefix} ${_formatDateTime(update.createdAt)}',
            rows: yourRows,
            copyLabel: RejectedQueueStrings.repairCopyData,
            copiedLabel: ScanConflictStrings.dataCopied,
            copied: _copied,
            onCopy: () => _copyText(_updateCopyText(update)),
          ),
        ],
      ),
      bottomNavigationBar: ConflictBottomBar(
        children: [
          if (kind == RepairConflictKind.changedOnServer) ...[
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : RepairCardStrings.sendMine,
              icon: Icons.send_outlined,
              iconAsset: AppSvgIcon.sendPaperPlane,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : () => _sendUpdateOverServer(update),
            ),
            ConflictOutlineButton(
              label: RepairCardStrings.discardMine,
              icon: Icons.undo_rounded,
              iconAsset: AppSvgIcon.undoBack,
              loading: _busy && _deleting,
              onPressed: _busy ? null : () => _discardUpdate(update),
            ),
          ] else if (canEditInCard) ...[
            ConflictPrimaryButton(
              label: RepairCardStrings.returnToEditing,
              icon: Icons.edit_outlined,
              iconAsset: AppSvgIcon.editSquare,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : () => _openRepairForEditing(update),
            ),
            ConflictOutlineButton(
              label: RepairCardStrings.discardMine,
              icon: Icons.undo_rounded,
              iconAsset: AppSvgIcon.undoBack,
              loading: _busy && _deleting,
              onPressed: _busy ? null : () => _discardUpdate(update),
            ),
          ] else if (!isIrrecoverable) ...[
            ConflictPrimaryButton(
              label: _busy && !_deleting
                  ? ScanConflictStrings.sending
                  : RejectedQueueStrings.usageRetryAction,
              icon: Icons.refresh_rounded,
              loading: _busy && !_deleting,
              onPressed: _busy ? null : () => _retryUpdate(update),
            ),
            ConflictOutlineButton(
              label: RepairCardStrings.discardMine,
              icon: Icons.undo_rounded,
              iconAsset: AppSvgIcon.undoBack,
              loading: _busy && _deleting,
              onPressed: _busy ? null : () => _discardUpdate(update),
            ),
          ] else ...[
            ConflictDangerButton(
              label: RepairCardStrings.discardMine,
              icon: Icons.undo_rounded,
              iconAsset: AppSvgIcon.undoBack,
              loading: _busy && _deleting,
              onPressed: _busy ? null : () => _discardUpdate(update),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final draft = _currentDraft;
    if (draft != null) {
      return _buildDraftScreen(context, draft);
    }
    final update = _currentUpdate;
    if (update != null) {
      return _buildUpdateScreen(context, update);
    }
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text(RejectedQueueStrings.repairDetailTitle),
      ),
      body: const SizedBox.shrink(),
    );
  }
}
